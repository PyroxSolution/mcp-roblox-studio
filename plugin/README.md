# Plugin de Studio

El componente Lua que corre dentro de Roblox Studio. Es lo que de hecho ejecuta los
comandos que la IA reenvía a través del servidor MCP.

Un único archivo: [`src/MCPRobloxStudio.server.lua`](src/MCPRobloxStudio.server.lua).
~1000 líneas, sin dependencias externas, sin requisitos de Rojo.

## Instalar

Dos formas. Ambas funcionan igual de bien.

### Con el `.rbxmx` precompilado

```bash
# Desde la raíz del repo
npm install
npm run build:plugin
```

Eso te deja `plugin/build/MCPRobloxStudio.rbxmx`. Cópialo a la carpeta local de
plugins de Studio:

| SO | Carpeta |
|---|---|
| Windows | `%LOCALAPPDATA%\Roblox\Plugins\` |
| macOS | `~/Documents/Roblox/Plugins/` |

Reinicia Studio.

### Pegando el código a mano

1. Abre `src/MCPRobloxStudio.server.lua`, copia todo.
2. En Studio, inserta un Script en cualquier place.
3. Pega el código.
4. Click derecho al Script → **Save as Local Plugin...**.

Studio lo instala. Borra el Script original del place; el plugin ya es una copia
independiente.

## Usar

Después de instalar, aparece un botón **MCP** en la pestaña Plugins de Studio.
Click. Se abre el panel:

- **Server URL** y **Port**, la dirección del bridge. Defaults: `http://127.0.0.1`
  y `44755`. Solo cámbialos si pasaste `MCP_ROBLOX_HOST` o `MCP_ROBLOX_PORT` al
  servidor.
- **Token**, pega el que el servidor imprimió al arrancar (también está en
  `~/.mcp-roblox-studio/config.json`).
- **Connect**, empieza el polling. La pastilla se vuelve verde y el log dice
  `Connected. Session ...`.
- **Disconnect**, para el polling.

Los settings se guardan en el plugin (`plugin:SetSetting`), así que el token solo
lo pegas la primera vez. La autoconexión se activa la primera vez que conectas
exitosamente.

## Lo que el plugin sabe hacer

Ver [`../docs/TOOLS.md`](../docs/TOOLS.md) para la referencia completa. Resumen:

- **`run_lua`**, ejecutar Lua arbitrario con permisos de plugin.
- **Inspección:** `get_tree`, `get_instance`, `search_instances`, `get_selection`, `get_console`.
- **Mutación:** `create_instance`, `set_properties`, `delete_instance`, `select`, `create_script`, `set_script_source`, `create_part`, `insert_asset`.

Cada acción que muta va envuelta en `ChangeHistoryService:TryBeginRecording`. Eso
significa que **Ctrl+Z deshace lo que el plugin hizo** igual que tus propias
acciones.

## Build desde fuente

```bash
node plugin/build.mjs
# → plugin/build/MCPRobloxStudio.rbxmx
```

El builder es ~30 líneas: lee el `.lua`, lo envuelve en XML rbxmx, escribe el
archivo. No hace trampa.

Si prefieres trabajar con Rojo (recomendado si vas a iterar en el código del
plugin con live reload):

```bash
rojo build plugin/default.project.json -o MCPRobloxStudio.rbxm
# o para watch mode con sync a Studio:
rojo serve plugin/default.project.json
```

## Estructura

```
plugin/
├── src/MCPRobloxStudio.server.lua   ← El plugin entero
├── build.mjs                        ← Wrapper .lua → .rbxmx
├── default.project.json             ← Para Rojo (opcional)
└── build/                           ← .rbxmx generado (gitignored)
```

## Modificar el plugin

Si quieres agregar un comando nuevo:

1. Agrega un handler: `function Handlers.mi_comando(args) ... end`. Si muta cosas,
   envuélvelo en `withUndo("MCP mi_comando", function() ... end)`.
2. Si necesita un nuevo tipo de input/output, ajusta los helpers
   `valueToJson` / `coerceForExisting`.
3. Define el lado del servidor en `../src/tools.ts` para que la IA sepa que
   existe.
4. Rebuild + reinstalar.

Si quieres cambiar la UI: todo el código de la UI está al final del archivo, después
del comentario `══ UI ══`. Es Roblox UI puro (Frame + TextLabel + TextButton), nada
de librerías.
