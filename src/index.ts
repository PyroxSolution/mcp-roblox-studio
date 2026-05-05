#!/usr/bin/env node
/**
 * mcp-roblox-studio — MCP server entry point.
 *
 * Boots the stdio MCP transport (so an MCP client like Claude Code can
 * launch us as a child process) and a localhost HTTP bridge (so the Roblox
 * Studio companion plugin can poll for commands and post back results).
 */

import { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import { StdioServerTransport } from "@modelcontextprotocol/sdk/server/stdio.js";

import { StudioBridge } from "./bridge.js";
import { loadConfig, getConfigPath } from "./config.js";
import { registerTools } from "./tools.js";

async function main(): Promise<void> {
  const config = loadConfig();
  const bridge = new StudioBridge(config);
  await bridge.start();

  // Logs go to stderr — stdout is reserved for the MCP JSON-RPC stream.
  process.stderr.write(
    [
      `mcp-roblox-studio listening on http://${config.host}:${config.port}`,
      `token: ${config.token}`,
      `config file: ${getConfigPath()}`,
      "",
      "Open Roblox Studio, install the MCP plugin (see plugin/README.md),",
      "then click 'Connect' in the MCP panel. The plugin reads the token",
      "from the config file above automatically.",
      "",
    ].join("\n"),
  );

  const server = new McpServer({
    name: "roblox-studio",
    version: "1.0.0",
  });

  registerTools(server, bridge);

  const transport = new StdioServerTransport();
  await server.connect(transport);

  const shutdown = async (signal: string) => {
    process.stderr.write(`\n[mcp] received ${signal}, shutting down\n`);
    try {
      await bridge.stop();
    } finally {
      process.exit(0);
    }
  };
  process.on("SIGINT", () => shutdown("SIGINT"));
  process.on("SIGTERM", () => shutdown("SIGTERM"));
}

main().catch((err) => {
  process.stderr.write(`[mcp] fatal: ${err?.stack ?? err}\n`);
  process.exit(1);
});
