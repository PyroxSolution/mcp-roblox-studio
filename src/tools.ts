/**
 * MCP tool definitions exposed to Claude. Each tool forwards its arguments
 * to the Roblox Studio plugin over the bridge and returns the plugin's
 * result as a `text` content block (JSON-encoded for structured payloads).
 */

import { z } from "zod";
import type { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import type { StudioBridge } from "./bridge.js";

type TextContent = { type: "text"; text: string };
type ToolResult = { content: TextContent[]; isError?: boolean };

function ok(value: unknown): ToolResult {
  const text = typeof value === "string" ? value : JSON.stringify(value, null, 2);
  return { content: [{ type: "text", text }] };
}

function fail(err: unknown): ToolResult {
  const message = err instanceof Error ? err.message : String(err);
  return { content: [{ type: "text", text: `Error: ${message}` }], isError: true };
}

/**
 * Wrap a plugin call so any thrown error becomes an isError ToolResult
 * instead of bubbling out and tearing the MCP session down.
 */
async function call<T>(fn: () => Promise<T>): Promise<ToolResult> {
  try {
    return ok(await fn());
  } catch (err) {
    return fail(err);
  }
}

export function registerTools(server: McpServer, bridge: StudioBridge): void {
  // ─────────────────────────────────────── Status

  server.tool(
    "studio_status",
    "Check whether the Roblox Studio plugin is connected and report basic info (place name, Studio version, plugin version).",
    {},
    async () =>
      ok({
        connected: bridge.isPluginConnected(),
        plugin: bridge.getPluginInfo(),
      }),
  );

  // ─────────────────────────────────────── The powerhouse

  server.tool(
    "run_lua",
    [
      "Execute arbitrary Lua code inside Roblox Studio with full plugin permissions and return its result.",
      "The code runs in a fresh function scope; use `return value` to send a value back (it will be JSON-serialized).",
      "Globals available: game, workspace, script, plus all standard Roblox services. Prints during execution are captured.",
      "Use this when no specialized tool fits — e.g. complex world generation, batch edits, querying derived data.",
    ].join(" "),
    {
      code: z.string().describe("Lua source. Use `return X` to get a value back. Has access to all Studio APIs."),
      timeout_ms: z.number().int().min(100).max(120_000).optional()
        .describe("How long to wait for the script (default 30s)."),
    },
    async ({ code, timeout_ms }) =>
      call(() => bridge.send("run_lua", { code }, { timeoutMs: timeout_ms })),
  );

  // ─────────────────────────────────────── Tree / inspection

  server.tool(
    "get_tree",
    "Get a JSON tree of a service or instance and its descendants. Use this to discover what already exists.",
    {
      path: z.string().optional()
        .describe("Instance path like 'Workspace' or 'game.ServerScriptService.MyScript'. Default: 'game'."),
      max_depth: z.number().int().min(1).max(20).optional()
        .describe("How deep to recurse. Default 3. Use 1 for shallow, 10+ for deep dumps."),
      include_properties: z.boolean().optional()
        .describe("If true, include a small set of common properties for each node. Default false."),
    },
    async (args) => call(() => bridge.send("get_tree", args)),
  );

  server.tool(
    "get_instance",
    "Read every readable property of a single instance plus its class, name, and full path.",
    {
      path: z.string().describe("Instance path, e.g. 'Workspace.Baseplate'."),
    },
    async (args) => call(() => bridge.send("get_instance", args)),
  );

  server.tool(
    "search_instances",
    "Search the data model for instances by name (case-insensitive substring) and/or ClassName.",
    {
      name: z.string().optional().describe("Name substring to match. Omit to match any name."),
      class_name: z.string().optional().describe("Exact ClassName to filter by, e.g. 'Script'."),
      root: z.string().optional().describe("Where to search from. Default 'game'."),
      limit: z.number().int().min(1).max(500).optional().describe("Max results. Default 50."),
    },
    async (args) => call(() => bridge.send("search_instances", args)),
  );

  // ─────────────────────────────────────── Mutation

  server.tool(
    "create_instance",
    "Create a new Instance and parent it. Returns the full path of the newly created instance.",
    {
      class_name: z.string().describe("ClassName, e.g. 'Part', 'Folder', 'Script', 'PointLight'."),
      parent: z.string().describe("Path of the parent instance, e.g. 'Workspace' or 'game.ServerScriptService'."),
      name: z.string().optional().describe("Name for the new instance. Defaults to ClassName."),
      properties: z.record(z.any()).optional()
        .describe("Property table. Vector3/Color3/CFrame/UDim2 should be passed as objects (see TOOLS.md)."),
    },
    async (args) => call(() => bridge.send("create_instance", args)),
  );

  server.tool(
    "set_properties",
    "Set one or more properties on an existing instance.",
    {
      path: z.string().describe("Instance path."),
      properties: z.record(z.any())
        .describe("Property table. Same value encoding rules as create_instance."),
    },
    async (args) => call(() => bridge.send("set_properties", args)),
  );

  server.tool(
    "delete_instance",
    "Destroy an instance (and all its descendants).",
    {
      path: z.string().describe("Instance path to delete."),
    },
    async (args) => call(() => bridge.send("delete_instance", args)),
  );

  // ─────────────────────────────────────── Selection

  server.tool(
    "get_selection",
    "Get the user's current Studio selection as a list of full paths.",
    {},
    async () => call(() => bridge.send("get_selection", {})),
  );

  server.tool(
    "select",
    "Set the user's Studio selection. Pass an empty array to clear it.",
    {
      paths: z.array(z.string()).describe("List of instance paths to select."),
    },
    async (args) => call(() => bridge.send("select", args)),
  );

  // ─────────────────────────────────────── Scripts

  server.tool(
    "create_script",
    "Create a Script, LocalScript, or ModuleScript with source code, parented to a chosen instance.",
    {
      script_type: z.enum(["Script", "LocalScript", "ModuleScript"])
        .describe("Which script class to create."),
      name: z.string().describe("Name for the script."),
      parent: z.string().describe("Parent path. Common: 'ServerScriptService', 'StarterPlayer.StarterPlayerScripts', 'ReplicatedStorage'."),
      source: z.string().describe("The Lua source code."),
      disabled: z.boolean().optional().describe("Set Disabled=true on creation. Default false."),
    },
    async (args) => call(() => bridge.send("create_script", args)),
  );

  server.tool(
    "get_script_source",
    "Read the Source of a Script/LocalScript/ModuleScript.",
    {
      path: z.string().describe("Path to the script."),
    },
    async (args) => call(() => bridge.send("get_script_source", args)),
  );

  server.tool(
    "set_script_source",
    "Replace the Source of an existing Script/LocalScript/ModuleScript.",
    {
      path: z.string().describe("Path to the script."),
      source: z.string().describe("New Lua source."),
    },
    async (args) => call(() => bridge.send("set_script_source", args)),
  );

  // ─────────────────────────────────────── Building helpers

  server.tool(
    "create_part",
    "Convenience: create a Part with common properties in one call. Returns the new path.",
    {
      name: z.string().optional().describe("Name. Default 'Part'."),
      parent: z.string().optional().describe("Parent path. Default 'Workspace'."),
      shape: z.enum(["Block", "Ball", "Cylinder", "Wedge", "CornerWedge"]).optional()
        .describe("Part shape. Default Block."),
      position: z.tuple([z.number(), z.number(), z.number()]).optional()
        .describe("[x, y, z] world position. Default [0, 5, 0]."),
      size: z.tuple([z.number(), z.number(), z.number()]).optional()
        .describe("[x, y, z] size in studs. Default [4, 1, 4]."),
      color: z.tuple([z.number(), z.number(), z.number()]).optional()
        .describe("[r, g, b] each in 0..1. Default [0.6, 0.6, 0.6]."),
      material: z.string().optional()
        .describe("Material name, e.g. 'Plastic', 'Wood', 'Neon', 'Concrete'."),
      anchored: z.boolean().optional().describe("Default true."),
      transparency: z.number().min(0).max(1).optional(),
      can_collide: z.boolean().optional().describe("Default true."),
    },
    async (args) => call(() => bridge.send("create_part", args)),
  );

  server.tool(
    "insert_asset",
    "Insert a Roblox asset by its asset id using InsertService. Returns the path of the inserted instance.",
    {
      asset_id: z.number().int().positive().describe("Numeric Roblox asset id."),
      parent: z.string().optional().describe("Parent path. Default 'Workspace'."),
    },
    async (args) => call(() => bridge.send("insert_asset", args)),
  );

  // ─────────────────────────────────────── Console / runtime

  server.tool(
    "get_console",
    "Read recent Studio output (the last N log entries from LogService).",
    {
      limit: z.number().int().min(1).max(500).optional().describe("Max entries. Default 100."),
    },
    async (args) => call(() => bridge.send("get_console", args)),
  );
}
