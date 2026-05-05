/**
 * HTTP bridge between the MCP server (this process) and the Roblox Studio
 * plugin. The plugin long-polls for commands and POSTs results back.
 *
 * Wire format (all JSON, all on 127.0.0.1):
 *
 *   GET  /health                          → { ok, version, hasPlugin }
 *   POST /poll      { token }             → { command? }            (long-polled)
 *   POST /response  { token, id, ok, ... }→ { ok }
 *   POST /log       { token, level, msg } → { ok }
 *   POST /hello     { token, info }       → { ok, sessionId }
 *
 * Only one plugin connection is supported at a time (one Studio instance).
 */

import http from "node:http";
import crypto from "node:crypto";
import { setTimeout as delay } from "node:timers/promises";
import type {
  CommandResult,
  PendingCommand,
  PluginInfo,
  ServerConfig,
} from "./types.js";

type Resolver = (result: CommandResult) => void;

interface Waiter {
  resolve: (cmd: PendingCommand | null) => void;
  timer: NodeJS.Timeout;
}

const SERVER_VERSION = "1.0.0";

export class StudioBridge {
  readonly config: ServerConfig;

  private server?: http.Server;
  private commandQueue: PendingCommand[] = [];
  private waiters: Waiter[] = [];
  private resolvers = new Map<string, { resolver: Resolver; timer: NodeJS.Timeout; tool: string }>();
  private plugin: PluginInfo | null = null;
  private sessionId: string | null = null;
  private lastSeen = 0;

  constructor(config: ServerConfig) {
    this.config = config;
  }

  /** Starts the HTTP listener. Resolves once bound. */
  async start(): Promise<void> {
    this.server = http.createServer((req, res) => {
      this.handle(req, res).catch((err) => {
        this.writeJson(res, 500, { ok: false, error: String(err?.message ?? err) });
      });
    });

    await new Promise<void>((resolve, reject) => {
      this.server!.once("error", reject);
      this.server!.listen(this.config.port, this.config.host, () => {
        this.server!.off("error", reject);
        resolve();
      });
    });
  }

  /** Stops the HTTP listener and rejects any in-flight commands. */
  async stop(): Promise<void> {
    for (const [, entry] of this.resolvers) {
      clearTimeout(entry.timer);
      entry.resolver({ ok: false, error: "Server shutting down" });
    }
    this.resolvers.clear();
    for (const w of this.waiters) {
      clearTimeout(w.timer);
      w.resolve(null);
    }
    this.waiters = [];
    await new Promise<void>((resolve) => this.server?.close(() => resolve()) ?? resolve());
  }

  /** True iff a plugin checked in within the last 60s. */
  isPluginConnected(): boolean {
    return this.plugin !== null && Date.now() - this.lastSeen < 60_000;
  }

  getPluginInfo(): PluginInfo | null {
    return this.plugin;
  }

  /**
   * Send a command to the connected Studio plugin and await its result.
   * Throws if no plugin connects within `connectTimeoutMs` or the command
   * itself times out.
   */
  async send<T = unknown>(
    tool: string,
    args: unknown,
    opts: { timeoutMs?: number; connectTimeoutMs?: number } = {},
  ): Promise<T> {
    const timeoutMs = opts.timeoutMs ?? this.config.commandTimeoutMs;
    const connectTimeoutMs = opts.connectTimeoutMs ?? 10_000;

    if (!this.isPluginConnected()) {
      const start = Date.now();
      while (!this.isPluginConnected()) {
        if (Date.now() - start > connectTimeoutMs) {
          throw new Error(
            "No Roblox Studio plugin is connected. Open Studio, install the MCP plugin, click Connect, and try again.",
          );
        }
        await delay(200);
      }
    }

    const id = crypto.randomUUID();
    const command: PendingCommand = { id, tool, args, createdAt: Date.now() };

    return new Promise<T>((resolve, reject) => {
      const timer = setTimeout(() => {
        this.resolvers.delete(id);
        reject(new Error(`Studio did not respond to '${tool}' within ${timeoutMs}ms`));
      }, timeoutMs);

      this.resolvers.set(id, {
        tool,
        timer,
        resolver: (result) => {
          clearTimeout(timer);
          if (result.ok) {
            resolve(result.result as T);
          } else {
            reject(new Error(result.error ?? "Unknown error from Studio"));
          }
        },
      });

      // Deliver immediately to a waiting poll, otherwise enqueue.
      const waiter = this.waiters.shift();
      if (waiter) {
        clearTimeout(waiter.timer);
        waiter.resolve(command);
      } else {
        this.commandQueue.push(command);
      }
    });
  }

  // ───────────────────────────────────────── HTTP plumbing

  private async handle(req: http.IncomingMessage, res: http.ServerResponse): Promise<void> {
    const url = new URL(req.url ?? "/", `http://${req.headers.host ?? "localhost"}`);

    if (req.method === "GET" && url.pathname === "/health") {
      return this.writeJson(res, 200, {
        ok: true,
        version: SERVER_VERSION,
        hasPlugin: this.isPluginConnected(),
        plugin: this.plugin,
      });
    }

    if (req.method !== "POST") {
      return this.writeJson(res, 405, { ok: false, error: "Method not allowed" });
    }

    const body = await this.readBody(req);
    let payload: any = {};
    try {
      payload = body ? JSON.parse(body) : {};
    } catch {
      return this.writeJson(res, 400, { ok: false, error: "Invalid JSON body" });
    }

    if (payload.token !== this.config.token) {
      return this.writeJson(res, 401, { ok: false, error: "Invalid token" });
    }

    switch (url.pathname) {
      case "/hello":
        return this.handleHello(payload, res);
      case "/poll":
        return this.handlePoll(res);
      case "/response":
        return this.handleResponse(payload, res);
      case "/log":
        return this.handleLog(payload, res);
      default:
        return this.writeJson(res, 404, { ok: false, error: "Unknown endpoint" });
    }
  }

  private handleHello(payload: any, res: http.ServerResponse): void {
    this.plugin = {
      studioVersion: payload.info?.studioVersion,
      placeName: payload.info?.placeName,
      placeId: payload.info?.placeId,
      pluginVersion: payload.info?.pluginVersion,
      connectedAt: Date.now(),
    };
    this.sessionId = crypto.randomUUID();
    this.lastSeen = Date.now();
    process.stderr.write(
      `[bridge] Plugin connected: ${this.plugin.placeName ?? "<no place>"} (Studio ${this.plugin.studioVersion ?? "?"})\n`,
    );
    this.writeJson(res, 200, { ok: true, sessionId: this.sessionId });
  }

  private handlePoll(res: http.ServerResponse): void {
    this.lastSeen = Date.now();

    const queued = this.commandQueue.shift();
    if (queued) {
      return this.writeJson(res, 200, { ok: true, command: queued });
    }

    // Long-poll: hold the connection for `longPollMs` then return empty.
    const timer = setTimeout(() => {
      const idx = this.waiters.findIndex((w) => w.timer === timer);
      if (idx >= 0) this.waiters.splice(idx, 1);
      this.writeJson(res, 200, { ok: true, command: null });
    }, this.config.longPollMs);

    this.waiters.push({
      timer,
      resolve: (cmd) => {
        if (cmd) this.writeJson(res, 200, { ok: true, command: cmd });
        else this.writeJson(res, 200, { ok: true, command: null });
      },
    });

    // If the client disconnects we clean up the waiter so we don't leak.
    res.on("close", () => {
      clearTimeout(timer);
      const idx = this.waiters.findIndex((w) => w.timer === timer);
      if (idx >= 0) this.waiters.splice(idx, 1);
    });
  }

  private handleResponse(payload: any, res: http.ServerResponse): void {
    this.lastSeen = Date.now();
    const id: string | undefined = payload.id;
    if (!id) {
      return this.writeJson(res, 400, { ok: false, error: "Missing id" });
    }
    const entry = this.resolvers.get(id);
    if (!entry) {
      // Late response after timeout — discard quietly.
      return this.writeJson(res, 200, { ok: true });
    }
    this.resolvers.delete(id);
    entry.resolver({
      ok: !!payload.ok,
      result: payload.result,
      error: payload.error,
      logs: payload.logs,
      durationMs: payload.durationMs,
    });
    this.writeJson(res, 200, { ok: true });
  }

  private handleLog(payload: any, res: http.ServerResponse): void {
    this.lastSeen = Date.now();
    const level = String(payload.level ?? "info");
    const message = String(payload.message ?? "");
    process.stderr.write(`[plugin:${level}] ${message}\n`);
    this.writeJson(res, 200, { ok: true });
  }

  // ───────────────────────────────────────── helpers

  private async readBody(req: http.IncomingMessage): Promise<string> {
    const chunks: Buffer[] = [];
    for await (const chunk of req) {
      chunks.push(Buffer.from(chunk));
      if (chunks.reduce((n, c) => n + c.length, 0) > 8 * 1024 * 1024) {
        throw new Error("Request body too large");
      }
    }
    return Buffer.concat(chunks).toString("utf8");
  }

  private writeJson(res: http.ServerResponse, status: number, body: unknown): void {
    if (res.writableEnded) return;
    const json = JSON.stringify(body);
    res.writeHead(status, {
      "content-type": "application/json; charset=utf-8",
      "content-length": Buffer.byteLength(json),
    });
    res.end(json);
  }
}
