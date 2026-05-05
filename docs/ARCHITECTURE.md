# Arquitectura

```
                stdio                          HTTP (127.0.0.1:44755)
   ┌──────────┐  ↕   ┌──────────────────────┐  ↕   ┌────────────────────┐
   │ Cliente  │◄────►│   Servidor MCP       │◄────►│  Plugin Studio     │
   │   MCP    │ JSON │   src/index.ts       │ JSON │  plugin/src/       │
   │ (la IA)  │ RPC  │   src/bridge.ts      │      │   MCPRobloxStudio  │
   └──────────┘      │   src/tools.ts       │      │   .server.lua      │
                    └──────────────────────┘      └────────────────────┘
```

Tres procesos independientes, cada uno con su propio rol.

## Por qué esta arquitectura

La restricción dura: **los plugins de Roblox Studio no pueden abrir sockets
entrantes**. Pueden hacer requests HTTP salientes con `HttpService:RequestAsync`,
pero nadie de fuera puede iniciar una conexión hacia ellos.

Esto significa que la única forma de que el servidor MCP "empuje" trabajo a Studio
es que Studio haga long-poll. El plugin manda un `POST /poll` y el servidor mantiene
la conexión abierta hasta 25 segundos. Si llega un comando antes, lo entrega; si no,
devuelve vacío y el plugin re-pollea inmediatamente.

Funciona razonablemente bien:
- Latencia añadida cero la mayor parte del tiempo (el comando llega y se entrega al
  poll abierto en el mismo tick).
- Sin WebSockets en Studio (innecesarios).
- Si algo falla, peor caso: el comando espera hasta 25s para el siguiente ciclo de
  poll.

Otras opciones que consideré:

- **Plugin como servidor HTTP via `HttpService`**: no se puede, Roblox no expone API.
- **Disco compartido (poll de archivos)**: más fácil pero peor en latencia.
- **WebSockets via librería de terceros**: existe `Tarp` y similares pero rompen
  la promesa de "single self-contained Lua file".

Long-poll fue el balance correcto.

## Las tres piezas

### 1. Cliente MCP

Cualquier cosa que hable Model Context Protocol. Yo lo probé en Claude Desktop
(la app), Claude Code (el CLI), y Cursor. El cliente lanza al servidor MCP como
proceso hijo y se comunica por stdio (JSON-RPC).

### 2. Servidor MCP (este repo, `src/`)

Proceso Node.js. Tiene dos jobs:

- Hablar MCP por stdio usando `@modelcontextprotocol/sdk`.
- Tener un servidor HTTP en localhost para el plugin.

Cuando el cliente le pide a la IA que use una tool, el servidor MCP recibe la
llamada, la traduce en una request al bridge, espera respuesta del plugin, y la
devuelve al cliente. Toda esa orquestación pasa en `src/tools.ts` y `src/bridge.ts`.

### 3. Plugin de Studio (`plugin/src/MCPRobloxStudio.server.lua`)

Un único archivo Lua. Corre dentro de Studio con permisos completos de plugin:
HttpService, ChangeHistoryService, InsertService, todo. Long-pollea al bridge,
ejecuta comandos, postea resultados.

UI del plugin: un DockWidget con campo de host, port, token, botón Connect, y un
log de actividad para debug.

## Ciclo de vida de una llamada

Te pones en el chat: *"crea un Part rojo en posición 0, 10, 0"*.

1. La IA decide usar `create_part` con esos argumentos.
2. Cliente MCP → servidor MCP por stdio: `tools/call { name: "create_part", arguments: {...} }`.
3. El handler en `src/tools.ts` llama `bridge.send("create_part", args)`.
4. El bridge genera un UUID, mete una entrada en `resolvers[id]` con un Promise, y
   entrega el comando al `POST /poll` que el plugin tenga abierto en ese momento
   (o lo encola si no hay poll activo).
5. El plugin recibe `{ id, tool: "create_part", args }`, despacha al handler
   `Handlers.create_part`, lo envuelve en `ChangeHistoryService`, construye el part.
6. Plugin → bridge: `POST /response { id, ok: true, result: {path: "Workspace.Part"} }`.
7. Bridge resuelve `resolvers[id]`, lo elimina del map.
8. Tool handler recibe el resultado, lo serializa como `{ content: [{type:"text", text:"..."}] }`,
   responde al servidor MCP.
9. Servidor MCP → cliente por stdio.
10. La IA le cuenta al usuario lo que pasó.

Latencia típica end-to-end: 50-200ms para comandos simples, dependiendo de cuánto
tarde Studio en ejecutar.

## Protocolo del bridge (servidor ↔ plugin)

Todos los endpoints son JSON sobre HTTP en 127.0.0.1. Todos requieren `{ token }`
en el body excepto `/health`.

| Endpoint | Body | Respuesta | Notas |
|---|---|---|---|
| `GET /health` | (vacío) | `{ ok, version, hasPlugin, plugin }` | Sin auth, para diagnóstico. |
| `POST /hello` | `{ token, info }` | `{ ok, sessionId }` | Handshake del plugin al arrancar. |
| `POST /poll` | `{ token }` | `{ ok, command? }` | Long-poll hasta `longPollMs`. |
| `POST /response` | `{ token, id, ok, result?, error?, durationMs? }` | `{ ok }` | Una por comando ejecutado. |
| `POST /log` | `{ token, level, message }` | `{ ok }` | Plugin → server, para debug. |

Forma de un `command`: `{ id: string, tool: string, args: object, createdAt: number }`.

## Estructura del repo

```
.
├── src/                              ← Servidor MCP (TypeScript)
│   ├── index.ts                      Entry stdio, registra tools, arranca bridge.
│   ├── bridge.ts                     HTTP server, cola de comandos, long-poll.
│   ├── tools.ts                      Definiciones MCP (zod schemas + handlers).
│   ├── config.ts                     Carga / persiste ~/.mcp-roblox-studio/config.json.
│   └── types.ts                      Tipos compartidos.
├── plugin/
│   ├── src/MCPRobloxStudio.server.lua  ← Plugin completo (un solo archivo).
│   ├── build.mjs                     .lua → .rbxmx para drop-in install.
│   └── default.project.json          Proyecto Rojo (opcional, para devs).
├── docs/                             INSTALL · TOOLS · ARCHITECTURE.
└── README.md
```

## Por qué el plugin es un solo archivo

Para que el usuario pueda instalarlo de dos formas sin requisitos:

1. Copiar el `.rbxmx` a la carpeta de plugins.
2. Pegar el `.lua` en un Script en Studio y "Save as Local Plugin".

Si el plugin estuviera dividido en múltiples archivos requeriría Rojo (o sync manual
tedioso). Un solo archivo lo hace accesible para cualquiera.

El costo es que el archivo es grande (~1000 líneas). Para mí vale la pena, pero si
quieres iterar en el código del plugin con live reload sí te conviene Rojo -
hay un `default.project.json` listo en `plugin/`.

## Modelo de seguridad

El bridge bindea `127.0.0.1`. Esto es defensa fuerte: nada en tu red local puede
hablarle. El token es defensa adicional, principalmente para evitar que dos
servidores MCP en la misma máquina se confundan, y como protección razonable contra
otros procesos locales que estén fuzzing puertos.

`run_lua` ejecuta con permisos completos de plugin. Eso es por diseño, sin esa
herramienta el sistema sería bastante limitado. Pero significa que conectar un
cliente MCP malicioso es equivalente a darle command bar access. Confía en el
cliente que conectas.

## Cómo agregar una nueva herramienta

1. **Definir en el servidor** (`src/tools.ts`): schema de zod, descripción, llamada
   a `bridge.send("tool_name", args)`.
2. **Implementar en el plugin** (`plugin/src/MCPRobloxStudio.server.lua`): agregar
   `Handlers.tool_name = function(args) ... end`. Si muta el data model, envolverlo
   en `withUndo("MCP tool_name", function() ... end)`.
3. **Rebuild**: `npm run build:all`.
4. **Reinstalar plugin**: copiar el nuevo `.rbxmx` a la carpeta de plugins (o hacer
   "Save as Local Plugin" otra vez si usaste la opción manual).

## Limitaciones conocidas

- **Una sola Studio a la vez.** El bridge solo trackea un plugin conectado. Si abres
  dos Studios y conectas ambos, la última conexión gana.
- **Long-poll de 25s.** Si tu red local tiene un firewall agresivo que mata
  conexiones inactivas a menos de 25s, podrías tener glitches. Bájalo con
  `MCP_ROBLOX_LONG_POLL_MS`.
- **Sin streaming.** Cada comando es request/response completo. No hay forma
  de que un comando devuelva datos incrementales.
- **Sin cancelación.** Una vez que un comando está en el plugin, no se puede
  cancelar desde el cliente. Si el plugin se cuelga, el comando timeout-ea
  (default 30s) y la IA recibe un error.
