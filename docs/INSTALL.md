# Instalación detallada

Guía larga. Si solo quieres lo básico, el README principal te alcanza. Esto es para
configuraciones específicas, variables de entorno y cuando algo falla.

## Requisitos

- **Node.js 18+**, corre `node --version`. Si te dice menos de 18 o "comando no
  encontrado", instálalo desde [nodejs.org](https://nodejs.org). Versión LTS está bien.
- **Roblox Studio**, cualquier versión razonablemente reciente (2024 en adelante).
- **Un cliente MCP**, Claude Desktop, Claude Code, Cursor, Continue, o cualquier
  cosa que implemente el protocolo. Si no estás seguro, Claude Desktop es lo más
  rápido de configurar.

---

## 1. El servidor MCP

```bash
git clone https://github.com/PyroxSolution/mcp-roblox-studio.git
cd mcp-roblox-studio
npm install
npm run build:all
```

`build:all` hace dos cosas:

- Compila el TypeScript a `dist/` con `tsc`.
- Empaqueta el plugin Lua en `plugin/build/MCPRobloxStudio.rbxmx` con `node plugin/build.mjs`.

Para verificar que el servidor arranca a mano (útil para diagnóstico, no es
necesario para uso normal):

```bash
node dist/index.js
```

Vas a ver algo así en stderr:

```
mcp-roblox-studio listening on http://127.0.0.1:44755
token: a1b2c3d4e5f6...
config file: /Users/tu/.mcp-roblox-studio/config.json
```

`Ctrl+C` para detenerlo. En uso normal no lo arrancas tú; lo arranca tu cliente MCP
como proceso hijo cuando lo necesita.

---

## 2. El plugin de Studio

Dos formas de instalar. Cualquiera funciona.

### Opción A: copiar el `.rbxmx` (lo más rápido)

Después de `npm run build:all` tienes el archivo construido. Copialo a la carpeta
local de plugins:

| SO | Carpeta |
|---|---|
| Windows | `%LOCALAPPDATA%\Roblox\Plugins\` |
| macOS | `~/Documents/Roblox/Plugins/` |

```powershell
# Windows
copy plugin\build\MCPRobloxStudio.rbxmx "$env:LOCALAPPDATA\Roblox\Plugins\"
```

```bash
# macOS
mkdir -p ~/Documents/Roblox/Plugins
cp plugin/build/MCPRobloxStudio.rbxmx ~/Documents/Roblox/Plugins/
```

Reinicia Studio. Aparece el botón **MCP** en la pestaña Plugins.

### Opción B: pegar el código en Studio

Útil si no quieres correr el build, o si vas a modificar el plugin:

1. Abre `plugin/src/MCPRobloxStudio.server.lua` en cualquier editor.
2. Copia todo el contenido.
3. En Studio, en cualquier place, inserta un `Script` (en ServerScriptService o donde sea).
4. Pega el contenido en el Script.
5. Click derecho al Script → **Save as Local Plugin...**, dale el nombre que quieras.

Studio lo instala como plugin local. Puedes borrar el Script original del place;
el plugin ya es una copia independiente en tu carpeta de Plugins.

---

## 3. Conectar con tu cliente MCP

### Claude Desktop

Lo más amigable para empezar. Tiene UI propia para gestionar MCPs.

1. Abre Claude Desktop.
2. Click en el menú Claude → **Settings** (o `Ctrl + ,`).
3. Panel izquierdo → **Developer**.
4. Botón **Editar configuración**.

Se abre tu editor por defecto con `claude_desktop_config.json`. Si está vacío
contendrá `{}`. Reemplaza con:

```json
{
  "mcpServers": {
    "roblox-studio": {
      "command": "node",
      "args": ["C:\\ruta\\absoluta\\al\\repo\\dist\\index.js"]
    }
  }
}
```

Notas:
- En Windows, las rutas en JSON requieren **doble barra invertida** (`\\`). En macOS/Linux
  usa `/` normal.
- Puedes agregar otros MCPs al mismo bloque, no estás limitado a uno.

Guarda. **Cierra Claude Desktop completamente** (importante: incluyendo el ícono de
la bandeja del sistema, no solo la ventana). Vuelve a abrirlo.

Vuelve a Settings → Developer. Debe aparecer `roblox-studio` con punto verde y
status **running**. Si aparece rojo o no aparece, ver
[problemas comunes](#problemas-comunes) abajo.

### Claude Code (CLI)

```bash
claude mcp add -s user roblox-studio -- node /ruta/absoluta/al/repo/dist/index.js
```

El `-s user` es crítico. Sin él, el servidor queda registrado solo para el
directorio donde estás cuando lo registras. Después intentas usar `claude` desde
otro lado y te dice "Failed to connect".

Para verificar:

```bash
claude mcp list
```

Debe aparecer `roblox-studio: ... - ✓ Connected`.

### Cursor

`File → Preferences → Cursor Settings → MCP → Add new MCP Server`:

```json
{
  "name": "roblox-studio",
  "command": "node",
  "args": ["/ruta/absoluta/al/repo/dist/index.js"]
}
```

### Continue (extensión de VS Code)

Edita `~/.continue/config.json`:

```json
{
  "experimental": {
    "modelContextProtocolServers": [
      {
        "transport": {
          "type": "stdio",
          "command": "node",
          "args": ["/ruta/absoluta/al/repo/dist/index.js"]
        }
      }
    ]
  }
}
```

### Otros clientes MCP

Cualquier cliente que pueda lanzar un proceso hijo por stdio funciona. La invocación
siempre es la misma: `node /ruta/al/dist/index.js`. Pásale eso.

---

## 4. Conectar el plugin

1. Asegúrate de que tu cliente MCP esté abierto. Eso garantiza que el servidor MCP
   esté corriendo (lo arranca como proceso hijo cuando se conecta).
2. Si nunca arrancó, dispara una primera tool call para forzarlo. Por ejemplo, en el
   chat: *"Llama studio_status del MCP roblox-studio"*. Esto provoca el arranque.
3. El servidor genera/lee el token y lo guarda en `~/.mcp-roblox-studio/config.json`.
4. Abre ese archivo, copia el valor del campo `token`.
5. En Studio, panel **MCP** (botón en pestaña Plugins).
6. Pega el token, deja host y port en defaults.
7. Click **Connect**. Pastilla verde.

El token queda persistido en los settings del plugin. Próxima vez que abras Studio
solo le das **Connect** otra vez (o autoconnect, según el flag).

---

## Variables de entorno

El servidor lee, en orden:

1. Variables de entorno (sobrescriben todo).
2. `~/.mcp-roblox-studio/config.json` (lo que el servidor guardó la última vez).
3. Defaults.

Lista completa:

| Variable | Default | Para qué |
|---|---|---|
| `MCP_ROBLOX_PORT` | `44755` | Puerto del bridge HTTP. Cámbialo si chocas con otro servicio. |
| `MCP_ROBLOX_HOST` | `127.0.0.1` | Host de bind. **No cambies** salvo que sepas exactamente lo que haces. Cambiarlo a `0.0.0.0` expone el bridge a tu red local, peligroso. |
| `MCP_ROBLOX_TOKEN` | (random) | Forzar un token específico. Útil si tienes scripts que necesitan saber el token de antemano. |
| `MCP_ROBLOX_LONG_POLL_MS` | `25000` | Cuánto tiempo el servidor mantiene abierta la conexión de poll del plugin antes de devolver vacío. 25s es seguro contra timeouts intermedios. |
| `MCP_ROBLOX_TIMEOUT_MS` | `30000` | Tiempo máximo de espera por la respuesta del plugin a un comando. Subelo si vas a hacer operaciones muy pesadas con `run_lua`. |

Para configurarlas en Claude Desktop (ejemplo cambiando puerto y forzando token):

```json
{
  "mcpServers": {
    "roblox-studio": {
      "command": "node",
      "args": ["/ruta/al/dist/index.js"],
      "env": {
        "MCP_ROBLOX_PORT": "55555",
        "MCP_ROBLOX_TOKEN": "mi-token-fijo"
      }
    }
  }
}
```

Acuérdate de pegar el mismo token en el plugin.

---

## Problemas comunes

### "EADDRINUSE: address already in use 127.0.0.1:44755"

Hay otro proceso con el puerto. Casi siempre es un servidor MCP anterior que quedó
colgado.

```powershell
# Windows: encontrar y matar el proceso
$conn = Get-NetTCPConnection -LocalPort 44755 -ErrorAction SilentlyContinue
$conn | ForEach-Object { Stop-Process -Id $_.OwningProcess -Force }
```

```bash
# macOS / Linux
lsof -i :44755
kill <pid>
```

O cambia el puerto con `MCP_ROBLOX_PORT`.

### El plugin dice "HTTP 401 Unauthorized"

El token del plugin no coincide con el del servidor. Vuelve a copiarlo de
`~/.mcp-roblox-studio/config.json`. Asegúrate de no copiar las comillas.

### El plugin dice "request failed" o similar

El servidor no está corriendo. Tu cliente MCP debe estar abierto. Si lo cerraste
después de conectar el plugin, el plugin perdió la conexión y necesita que arranques
el servidor otra vez (puedes simplemente pedirle a la IA que llame `studio_status`).

### Claude Code: "Failed to connect"

Probablemente registraste el servidor con scope local en lugar de user. Verifica con
`claude mcp list`. Si no aparece desde el directorio actual, vuelve a registrar:

```bash
claude mcp remove roblox-studio
claude mcp add -s user roblox-studio -- node /ruta/absoluta/al/repo/dist/index.js
```

### Claude Desktop no detecta el servidor

1. Verifica que el JSON sea válido (un coma faltante o de más basta para que falle).
2. Asegúrate de que la ruta sea **absoluta** y use `\\` en Windows.
3. Cierra Claude Desktop **completamente** incluyendo bandeja del sistema. No basta
   con cerrar la ventana.
4. Reabre. Ve a Settings → Developer. Si aparece roblox-studio en rojo, click sobre
   él para ver el error.

### "No Roblox Studio plugin is connected"

El plugin no está conectado al bridge. Abre Studio, ve al panel MCP, dale Connect.
La pastilla debe estar verde antes de hacer cualquier llamada desde la IA.

### Tools no aparecen en el cliente MCP

Reinicia el cliente. Algunos no recargan en caliente cuando agregas/quitas servidores.

### El servidor se cierra solo

Es por diseño. El servidor vive como proceso hijo del cliente MCP. Cuando cierras
el cliente, el servidor también cierra. Si quieres que viva independiente, arráncalo
a mano con `node dist/index.js` y deja la terminal abierta.

---

## Desinstalar

```powershell
# Windows: borrar plugin
Remove-Item "$env:LOCALAPPDATA\Roblox\Plugins\MCPRobloxStudio.rbxmx"

# Borrar config
Remove-Item -Recurse $env:USERPROFILE\.mcp-roblox-studio
```

```bash
# macOS / Linux: borrar plugin
rm ~/Documents/Roblox/Plugins/MCPRobloxStudio.rbxmx

# Borrar config
rm -rf ~/.mcp-roblox-studio
```

Y quita el bloque del config de tu cliente MCP. Si clonaste el repo y ya no lo
quieres, también `rm -rf` la carpeta del proyecto.
