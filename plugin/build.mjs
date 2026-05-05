#!/usr/bin/env node
/**
 * Wraps plugin/src/MCPRobloxStudio.server.lua into a Roblox model file
 * (.rbxmx) that can be dropped into Studio's local Plugins folder for a
 * one-step install.
 *
 * Usage: node plugin/build.mjs
 * Output: plugin/build/MCPRobloxStudio.rbxmx
 */

import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const SRC = path.join(__dirname, "src", "MCPRobloxStudio.server.lua");
const OUT_DIR = path.join(__dirname, "build");
const OUT = path.join(OUT_DIR, "MCPRobloxStudio.rbxmx");

const source = fs.readFileSync(SRC, "utf8");

// CDATA can't contain "]]>", so split it if present (rare in Lua).
const safeSource = source.replace(/]]>/g, "]]]]><![CDATA[>");

const xml = `<?xml version="1.0" encoding="utf-8"?>
<roblox xmlns:xmime="http://www.w3.org/2005/05/xmlmime" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance" xsi:noNamespaceSchemaLocation="http://www.roblox.com/roblox.xsd" version="4">
  <Item class="Script" referent="RBX0">
    <Properties>
      <bool name="Disabled">false</bool>
      <string name="Name">MCPRobloxStudio</string>
      <token name="RunContext">0</token>
      <ProtectedString name="Source"><![CDATA[${safeSource}]]></ProtectedString>
    </Properties>
  </Item>
</roblox>
`;

fs.mkdirSync(OUT_DIR, { recursive: true });
fs.writeFileSync(OUT, xml, "utf8");

const sizeKb = (Buffer.byteLength(xml) / 1024).toFixed(1);
console.log(`Wrote ${OUT} (${sizeKb} KB)`);
console.log("");
console.log("To install:");
const localAppData = process.env.LOCALAPPDATA;
if (localAppData) {
    console.log(`  Windows: copy to %LOCALAPPDATA%\\Roblox\\Plugins\\`);
    console.log(`           ${path.join(localAppData, "Roblox", "Plugins")}`);
} else {
    console.log("  macOS:   copy to ~/Documents/Roblox/Plugins/");
    console.log("  Linux:   not officially supported (no Studio for Linux)");
}
console.log("Then restart Roblox Studio.");
