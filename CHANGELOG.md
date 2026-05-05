# Changelog

Sigue el formato de [Keep a Changelog](https://keepachangelog.com/es-ES/1.1.0/).
Versionado [SemVer](https://semver.org/lang/es/).

## [1.0.0] - 2026-05-04

Primera versión pública.

### Agregado

- Servidor MCP en TypeScript con transport stdio (`@modelcontextprotocol/sdk`).
- Bridge HTTP en localhost con long-poll para comunicación con el plugin.
- Token aleatorio persistido en `~/.mcp-roblox-studio/config.json` con permisos 600 en POSIX.
- Plugin de Studio en un solo archivo Lua (~1000 líneas), sin dependencias.
- UI del plugin con DockWidget: host, port, token, connect/disconnect, log de actividad.
- Auto-detección entre API moderna (`TryBeginRecording`) y legacy (`SetWaypoint`) de `ChangeHistoryService`.
- 15 herramientas expuestas a la IA:
  - `studio_status`, `run_lua`, `get_console`
  - `get_tree`, `get_instance`, `search_instances`
  - `create_instance`, `set_properties`, `delete_instance`
  - `get_selection`, `select`
  - `create_script`, `get_script_source`, `set_script_source`
  - `create_part`, `insert_asset`
- Coerción automática de tipos JSON ↔ Vector3, Vector2, Color3, CFrame, UDim, UDim2, EnumItem, BrickColor, NumberRange, Instance reference.
- Builder `plugin/build.mjs` que empaqueta el `.lua` en `.rbxmx` listo para drop-in install.
- Documentación completa: README, INSTALL, TOOLS, ARCHITECTURE, CONTRIBUTING.

### Probado con

- Claude Desktop (Windows + macOS).
- Claude Code (CLI).
- Cursor (configuración manual).
- Roblox Studio 0.638+ y 0.719+.
