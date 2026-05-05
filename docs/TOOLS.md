# Referencia de herramientas

Las 15 herramientas que el plugin expone a la IA, con su esquema de argumentos, lo
que devuelven, y ejemplos. Si solo vas a usar la IA en lenguaje natural no necesitas
leer esto; es para entender qué está pasando bajo el capó o para pedir cosas
específicas.

> **Nota sobre paths.** Los argumentos `path` son rutas con punto desde el
> `DataModel`. Ejemplos: `Workspace`, `game.Workspace.Baseplate`,
> `ServerScriptService.MyScript`, `StarterPlayer.StarterPlayerScripts.LocalHandler`.
> Los nombres de servicios top-level se resuelven solos: `ReplicatedStorage` y
> `game.ReplicatedStorage` son equivalentes.

## Cómo se codifican los tipos de Roblox

JSON no tiene Vector3 ni CFrame. El plugin convierte automáticamente entre la
representación JSON y el tipo nativo, basándose en el tipo de la propiedad existente.

| Tipo Roblox | JSON aceptado |
|---|---|
| `Vector3` | `[x, y, z]` o `{ "x": 1, "y": 2, "z": 3 }` |
| `Vector2` | `[x, y]` o `{ "x": 0, "y": 0 }` |
| `Color3` | `[r, g, b]` (0..1) o `{ "r": 1, "g": 0, "b": 0 }` |
| `CFrame` | `{ "position": [x,y,z], "orientation": [pitch,yaw,roll] }` (en grados), o `{ "position": [...], "rotation": [9 numeros] }` para matriz completa |
| `UDim` | `[scale, offset]` |
| `UDim2` | `[[xs, xo], [ys, yo]]` |
| `EnumItem` | `"Material.Plastic"` o solo `"Plastic"` si el tipo es inequívoco |
| `BrickColor` | `"Bright red"` (nombre del color) |
| `NumberRange` | `[min, max]` |
| Referencia a Instance | string con el path |

Números, strings y booleanos pasan tal cual.

---

## Herramientas

### `studio_status`

Verifica si el plugin está conectado y devuelve datos básicos del place.

```json
{}
```

Respuesta:
```json
{
  "connected": true,
  "plugin": {
    "studioVersion": "0.638.0",
    "placeName": "Untitled Place",
    "placeId": 0,
    "pluginVersion": "1.0.0",
    "connectedAt": 1735780800000
  }
}
```

Si `connected` es `false`, el plugin no está conectado al bridge. Abre Studio, dale
Connect en el panel MCP, vuelve a llamar.

---

### `run_lua`

Ejecuta Lua arbitrario dentro de Studio. **La herramienta más poderosa.** La IA la
usa cuando ninguna otra herramienta encaja: generación procedural compleja, edits
en lote, queries derivadas.

```json
{
  "code": "local p = Instance.new('Part'); p.Parent = workspace; return p:GetFullName()",
  "timeout_ms": 30000
}
```

- El código corre como una función fresca con todos los globals de Studio (`game`,
  `workspace`, `script`, todos los services).
- Usa `return X` para devolver un valor. Múltiples returns soportados. Se serializan
  con las mismas reglas de la tabla de tipos.
- `print` y `warn` durante la ejecución se capturan y vienen en el campo `prints`.
- Va envuelto en `ChangeHistoryService`, así que Ctrl+Z deshace lo que hizo.

Respuesta:
```json
{
  "returns": ["Workspace.Part"],
  "prints": []
}
```

---

### `get_tree`

Vuelca un árbol de la jerarquía de instancias.

```json
{
  "path": "Workspace",
  "max_depth": 3,
  "include_properties": false
}
```

- `max_depth: 1` lista solo hijos directos.
- Más allá de `max_depth` los nodos aparecen como hojas con `childCount`, así sabes
  si hay más para profundizar.
- `include_properties: true` agrega un set pequeño de propiedades comunes a cada nodo
  (Position, Size, Color, etc. dependiendo de la clase).

Respuesta: nodos anidados `{ name, class, path, children?, childCount?, properties? }`.

---

### `get_instance`

Lee todas las propiedades legibles de una instancia, sus atributos, y sus hijos
inmediatos.

```json
{ "path": "Workspace.Baseplate" }
```

Respuesta:
```json
{
  "path": "Workspace.Baseplate",
  "class": "Part",
  "properties": {
    "Position": {"x":0,"y":0,"z":0},
    "Size": {"x":512,"y":1,"z":512},
    "Color": {"r":0.4,"g":0.4,"b":0.4}
  },
  "attributes": {},
  "children": []
}
```

---

### `search_instances`

Busca por nombre (substring case-insensitive) y/o ClassName.

```json
{
  "name": "spawn",
  "class_name": "SpawnLocation",
  "root": "Workspace",
  "limit": 50
}
```

Respuesta:
```json
{
  "matches": [
    { "name": "SpawnLocation", "class": "SpawnLocation", "path": "Workspace.SpawnLocation" }
  ],
  "truncated": false
}
```

---

### `create_instance`

Constructor genérico.

```json
{
  "class_name": "Part",
  "parent": "Workspace",
  "name": "Cube",
  "properties": {
    "Position": [0, 10, 0],
    "Size": [4, 4, 4],
    "Color": [1, 0, 0],
    "Material": "Neon",
    "Anchored": true
  }
}
```

Respuesta:
```json
{
  "path": "Workspace.Cube",
  "class": "Part",
  "applied": { "Position": {"x":0,"y":10,"z":0}, "Size": {"x":4,"y":4,"z":4}, "Color": {"r":1,"g":0,"b":0}, "Material": "Neon", "Anchored": true },
  "failed": {}
}
```

`failed` lista propiedades que no se pudieron aplicar (con la razón). El resto se
aplica igual; un typo en una propiedad no aborta las demás.

---

### `set_properties`

Actualiza propiedades de una instancia que ya existe.

```json
{
  "path": "Workspace.Cube",
  "properties": { "Transparency": 0.5, "Color": [0, 1, 0] }
}
```

Respuesta: `{ path, applied, failed }`.

---

### `delete_instance`

```json
{ "path": "Workspace.Cube" }
```

Respuesta: `{ "deleted": "Workspace.Cube" }`. Va envuelto en undo.

---

### `get_selection` / `select`

```json
// get_selection
{}
// → [{path, class, name}, ...]

// select
{ "paths": ["Workspace.Baseplate", "Workspace.Cube"] }
// → { "selected": 2 }
```

---

### `create_script`

Crea un Script, LocalScript o ModuleScript con código.

```json
{
  "script_type": "LocalScript",
  "name": "DoubleSpeed",
  "parent": "StarterPlayer.StarterPlayerScripts",
  "source": "local UIS = game:GetService('UserInputService')\n-- ..."
}
```

Respuesta: `{ path, class }`. `script_type` solo acepta los tres valores literales.

---

### `get_script_source` / `set_script_source`

```json
// leer
{ "path": "ServerScriptService.GameLoop" }
// → { path, source: "..." }

// escribir
{ "path": "ServerScriptService.GameLoop", "source": "print('rewritten')" }
// → { path, bytes: 18 }
```

---

### `create_part`

Atajo cómodo sobre `create_instance` para el caso común de spawnear un Part.

```json
{
  "name": "Lava",
  "parent": "Workspace",
  "shape": "Block",
  "position": [0, 5, 0],
  "size": [10, 1, 10],
  "color": [1, 0.2, 0],
  "material": "Neon",
  "anchored": true,
  "transparency": 0,
  "can_collide": true
}
```

`shape` ∈ `Block | Ball | Cylinder | Wedge | CornerWedge`. Devuelve `{ path }`.

---

### `insert_asset`

Inserta por asset id usando `InsertService:LoadAsset`. El plugin re-parentea los
hijos del Model al parent que indiques y descarta el wrapper.

```json
{ "asset_id": 1234567, "parent": "Workspace" }
```

Respuesta: `{ "inserted": [path, ...] }`. El asset tiene que estar disponible para
InsertService (tuyo, público, o del grupo del place).

---

### `get_console`

Lee las últimas N entradas capturadas de `LogService.MessageOut`.

```json
{ "limit": 100 }
```

Respuesta:
```json
{
  "entries": [
    { "timestamp": 1735780800, "level": "info", "message": "..." }
  ],
  "total": 423
}
```

---

## Recetas

### Construir un obby pequeño

```json
{
  "code": "local f = Instance.new('Folder'); f.Name='Obby'; f.Parent=workspace; for i=0,9 do local p=Instance.new('Part'); p.Anchored=true; p.Size=Vector3.new(6,1,6); p.Position=Vector3.new(i*10, 5+i*2, 0); p.Color=Color3.new(0.2,0.4,0.8); p.Material=Enum.Material.Neon; p.Parent=f end; local lava=Instance.new('Part'); lava.Anchored=true; lava.Size=Vector3.new(120,1,120); lava.Position=Vector3.new(50,0,0); lava.Color=Color3.new(1,0.2,0); lava.Material=Enum.Material.Neon; lava.Parent=f; return f:GetFullName()"
}
```

Llamando `run_lua` con esto en una sola pasada.

### Auditar todos los scripts

```json
// 1. search_instances
{ "class_name": "Script" }
// 2. para cada path devuelto, get_script_source
{ "path": "..." }
```

### LocalScript de sprint con Shift

```json
// create_script
{
  "script_type": "LocalScript",
  "name": "Sprint",
  "parent": "StarterPlayer.StarterPlayerScripts",
  "source": "local UIS = game:GetService('UserInputService')\nlocal plr = game.Players.LocalPlayer\nUIS.InputBegan:Connect(function(i) if i.KeyCode == Enum.KeyCode.LeftShift then plr.Character.Humanoid.WalkSpeed = 32 end end)\nUIS.InputEnded:Connect(function(i) if i.KeyCode == Enum.KeyCode.LeftShift then plr.Character.Humanoid.WalkSpeed = 16 end end)"
}
```

### Inspeccionar un mapa que no construiste tú

```json
// 1. get_tree para ver la estructura general
{ "path": "Workspace", "max_depth": 4 }

// 2. get_instance en cosas específicas
{ "path": "Workspace.AlgunaCosa" }

// 3. get_console para ver errores en runtime
{ "limit": 50 }
```

---

## Tip de uso

Cuando le pidas a la IA construir algo grande, **dile explícitamente "usa run_lua"**.
Es muchísimo más eficiente que hacer 50 llamadas separadas a `create_part`. La
diferencia entre 1 segundo y 30 segundos.

Mal:
> "Crea 30 árboles aleatorios alrededor del mapa"

Mejor:
> "Usa run_lua para crear 30 árboles aleatorios alrededor del mapa en una sola operación"
