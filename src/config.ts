/**
 * Resolves runtime configuration. Order of precedence:
 *   1. Environment variables (MCP_ROBLOX_PORT, MCP_ROBLOX_TOKEN, ...).
 *   2. Persisted config file at ~/.mcp-roblox-studio/config.json.
 *   3. Defaults (random token, port 44755).
 *
 * The resolved config is always written back to the config file so the
 * Studio plugin can read it without the user having to copy/paste a token.
 */

import fs from "node:fs";
import path from "node:path";
import os from "node:os";
import crypto from "node:crypto";
import type { ServerConfig } from "./types.js";

const DEFAULT_PORT = 44755;
const DEFAULT_HOST = "127.0.0.1";
const DEFAULT_LONG_POLL_MS = 25_000;
const DEFAULT_COMMAND_TIMEOUT_MS = 30_000;

export function getConfigDir(): string {
  return path.join(os.homedir(), ".mcp-roblox-studio");
}

export function getConfigPath(): string {
  return path.join(getConfigDir(), "config.json");
}

interface PersistedConfig {
  port?: number;
  token?: string;
  host?: string;
  longPollMs?: number;
  commandTimeoutMs?: number;
}

function readPersisted(): PersistedConfig {
  const file = getConfigPath();
  try {
    if (fs.existsSync(file)) {
      return JSON.parse(fs.readFileSync(file, "utf8")) as PersistedConfig;
    }
  } catch {
    // Corrupt or unreadable — fall through and overwrite.
  }
  return {};
}

function writePersisted(cfg: ServerConfig): void {
  const dir = getConfigDir();
  fs.mkdirSync(dir, { recursive: true });
  const data: PersistedConfig = {
    port: cfg.port,
    token: cfg.token,
    host: cfg.host,
    longPollMs: cfg.longPollMs,
    commandTimeoutMs: cfg.commandTimeoutMs,
  };
  fs.writeFileSync(getConfigPath(), JSON.stringify(data, null, 2), "utf8");
  // Tighten perms on POSIX; on Windows this is a no-op.
  try {
    fs.chmodSync(getConfigPath(), 0o600);
  } catch {
    /* ignore */
  }
}

export function loadConfig(): ServerConfig {
  const persisted = readPersisted();

  const port = num(process.env.MCP_ROBLOX_PORT) ?? persisted.port ?? DEFAULT_PORT;
  const host = process.env.MCP_ROBLOX_HOST ?? persisted.host ?? DEFAULT_HOST;
  const longPollMs =
    num(process.env.MCP_ROBLOX_LONG_POLL_MS) ?? persisted.longPollMs ?? DEFAULT_LONG_POLL_MS;
  const commandTimeoutMs =
    num(process.env.MCP_ROBLOX_TIMEOUT_MS) ?? persisted.commandTimeoutMs ?? DEFAULT_COMMAND_TIMEOUT_MS;
  const token =
    process.env.MCP_ROBLOX_TOKEN ?? persisted.token ?? crypto.randomBytes(24).toString("hex");

  const config: ServerConfig = { port, host, token, longPollMs, commandTimeoutMs };
  writePersisted(config);
  return config;
}

function num(v: string | undefined): number | undefined {
  if (v === undefined) return undefined;
  const n = Number(v);
  return Number.isFinite(n) ? n : undefined;
}
