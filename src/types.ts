/**
 * Shared types between the MCP server and the Roblox Studio plugin.
 * The wire format used between them is JSON over HTTP on 127.0.0.1.
 */

export interface ServerConfig {
  /** Port the internal HTTP bridge listens on. Default: 44755. */
  port: number;
  /** Shared secret the plugin must present to authenticate. */
  token: string;
  /** Bind host. Always 127.0.0.1 unless explicitly overridden. */
  host: string;
  /** Long-poll hold duration (ms). */
  longPollMs: number;
  /** Default per-command timeout (ms). */
  commandTimeoutMs: number;
}

export interface PendingCommand<TArgs = unknown> {
  id: string;
  tool: string;
  args: TArgs;
  createdAt: number;
}

export interface CommandResult<T = unknown> {
  ok: boolean;
  result?: T;
  error?: string;
  /** Optional structured logs collected during command execution in Studio. */
  logs?: Array<{ level: "info" | "warn" | "error"; message: string }>;
  /** Wall-clock execution time in Studio (ms). */
  durationMs?: number;
}

export interface PluginInfo {
  studioVersion?: string;
  placeName?: string;
  placeId?: number;
  pluginVersion?: string;
  connectedAt: number;
}
