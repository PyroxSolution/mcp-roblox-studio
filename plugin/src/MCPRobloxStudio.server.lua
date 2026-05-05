--!nocheck
--[[
    MCP Roblox Studio — companion plugin
    ====================================

    Long-polls a local MCP server (default http://127.0.0.1:44755) for
    commands issued by an MCP client (e.g. Claude), executes them inside
    Studio with full plugin permissions, and POSTs the results back.

    See the project README for install/usage instructions.

    Architecture in one screen:

        ┌────────────┐  stdio  ┌─────────────┐  HTTP   ┌──────────────┐
        │ MCP client │◄───────►│ MCP server  │◄───────►│ Studio plug. │
        │  (Claude)  │ JSON-RPC│  (Node.js)  │ JSON    │   (this)     │
        └────────────┘         └─────────────┘         └──────────────┘
                                       127.0.0.1
]]

local PLUGIN_VERSION = "1.0.0"
local DEFAULT_HOST = "http://127.0.0.1"
local DEFAULT_PORT = 44755
local SETTING_PORT = "MCP_Port"
local SETTING_TOKEN = "MCP_Token"
local SETTING_HOST = "MCP_Host"
local SETTING_AUTOCONNECT = "MCP_AutoConnect"
local POLL_TIMEOUT_SECONDS = 30
local RECONNECT_BACKOFF_SECONDS = 2
local MAX_LOG_LINES = 200

local HttpService = game:GetService("HttpService")
local Selection = game:GetService("Selection")
local ChangeHistoryService = game:GetService("ChangeHistoryService")
local InsertService = game:GetService("InsertService")
local LogService = game:GetService("LogService")
local RunService = game:GetService("RunService")
local StudioService = game:GetService("StudioService")

-- ════════════════════════════════════════════════════════════════════════
-- State
-- ════════════════════════════════════════════════════════════════════════

local State = {
    connected = false,
    sessionId = nil,
    pollThread = nil,
    consoleBuffer = {},
    consoleConnection = nil,
    logListeners = {},
}

local function pushConsole(message, messageType)
    local entry = {
        timestamp = os.time(),
        level = ({
            [Enum.MessageType.MessageOutput] = "info",
            [Enum.MessageType.MessageInfo] = "info",
            [Enum.MessageType.MessageWarning] = "warn",
            [Enum.MessageType.MessageError] = "error",
        })[messageType] or "info",
        message = tostring(message),
    }
    table.insert(State.consoleBuffer, entry)
    if #State.consoleBuffer > 500 then
        table.remove(State.consoleBuffer, 1)
    end
end

State.consoleConnection = LogService.MessageOut:Connect(pushConsole)

-- ════════════════════════════════════════════════════════════════════════
-- Path resolution
-- ════════════════════════════════════════════════════════════════════════
-- Accepts paths like "game.Workspace.Baseplate", "Workspace.Baseplate",
-- "ServerScriptService.MyScript". Top-level service names are resolved on
-- the DataModel.

local function splitPath(path)
    local parts = {}
    for segment in string.gmatch(path, "([^%.]+)") do
        table.insert(parts, segment)
    end
    return parts
end

local function resolvePath(path)
    if path == nil or path == "" or path == "game" or path == "DataModel" then
        return game
    end
    local parts = splitPath(path)
    local root
    local startIdx = 1
    if parts[1] == "game" or parts[1] == "DataModel" then
        root = game
        startIdx = 2
    elseif parts[1] == "workspace" or parts[1] == "Workspace" then
        root = workspace
        startIdx = 2
    else
        -- Try as a service name first.
        local ok, svc = pcall(function() return game:GetService(parts[1]) end)
        if ok and svc then
            root = svc
            startIdx = 2
        else
            root = game
        end
    end
    local node = root
    for i = startIdx, #parts do
        local child = node:FindFirstChild(parts[i])
        if not child then
            error(string.format("Instance not found at '%s' (no child '%s' under %s)", path, parts[i], node:GetFullName()), 0)
        end
        node = child
    end
    return node
end

local function fullName(instance)
    return instance:GetFullName()
end

-- ════════════════════════════════════════════════════════════════════════
-- Value (de)serialization
-- ════════════════════════════════════════════════════════════════════════
-- Roblox value types ↔ JSON-friendly representations.
--   Vector3      → { x, y, z }            (array)  or { x = .., y = .., z = .. }
--   Vector2      → { x, y }
--   Color3       → { r, g, b }            in 0..1
--   CFrame       → { position = {..}, orientation = {..} } (degrees)
--   UDim         → { scale, offset }
--   UDim2        → { { sX, oX }, { sY, oY } }
--   EnumItem     → "EnumName.Value"  e.g. "Material.Plastic"
--   BrickColor   → "Bright red"      (color name)
--   Instance     → { ref = "path" }   on output, "path" string on input
--   NumberRange  → { min, max }
--   NumberSequence → array of {time, value, envelope}
--   ColorSequence  → array of {time, color={r,g,b}}

local function vec3ToJson(v)
    return { x = v.X, y = v.Y, z = v.Z }
end
local function vec2ToJson(v)
    return { x = v.X, y = v.Y }
end
local function color3ToJson(c)
    return { r = c.R, g = c.G, b = c.B }
end
local function cframeToJson(cf)
    local x, y, z, r00, r01, r02, r10, r11, r12, r20, r21, r22 = cf:GetComponents()
    return {
        position = { x, y, z },
        rotation = { r00, r01, r02, r10, r11, r12, r20, r21, r22 },
    }
end
local function udimToJson(u) return { u.Scale, u.Offset } end
local function udim2ToJson(u)
    return { { u.X.Scale, u.X.Offset }, { u.Y.Scale, u.Y.Offset } }
end

local function valueToJson(v)
    local t = typeof(v)
    if t == "Vector3" then return vec3ToJson(v) end
    if t == "Vector2" then return vec2ToJson(v) end
    if t == "Color3" then return color3ToJson(v) end
    if t == "CFrame" then return cframeToJson(v) end
    if t == "UDim" then return udimToJson(v) end
    if t == "UDim2" then return udim2ToJson(v) end
    if t == "EnumItem" then return tostring(v):gsub("^Enum%.", "") end
    if t == "BrickColor" then return v.Name end
    if t == "Instance" then return { ref = fullName(v) } end
    if t == "NumberRange" then return { v.Min, v.Max } end
    if t == "Rect" then
        return { min = vec2ToJson(v.Min), max = vec2ToJson(v.Max) }
    end
    if t == "Ray" then
        return { origin = vec3ToJson(v.Origin), direction = vec3ToJson(v.Direction) }
    end
    if t == "Faces" then
        return { Top = v.Top, Bottom = v.Bottom, Left = v.Left, Right = v.Right, Front = v.Front, Back = v.Back }
    end
    if t == "table" then
        local out = {}
        for k, vv in pairs(v) do out[k] = valueToJson(vv) end
        return out
    end
    return v
end

-- Heuristics for parsing back JSON into the right Roblox type. We use the
-- *current* property value's typeof to decide what type to construct.
local function jsonToVec3(input)
    if typeof(input) == "Vector3" then return input end
    if type(input) == "table" then
        if input.x ~= nil then return Vector3.new(input.x, input.y, input.z) end
        if input[1] ~= nil then return Vector3.new(input[1], input[2], input[3]) end
    end
    error("Expected Vector3-shaped value", 0)
end

local function jsonToVec2(input)
    if typeof(input) == "Vector2" then return input end
    if type(input) == "table" then
        if input.x ~= nil then return Vector2.new(input.x, input.y) end
        if input[1] ~= nil then return Vector2.new(input[1], input[2]) end
    end
    error("Expected Vector2-shaped value", 0)
end

local function jsonToColor3(input)
    if typeof(input) == "Color3" then return input end
    if type(input) == "string" then
        return BrickColor.new(input).Color
    end
    if type(input) == "table" then
        if input.r ~= nil then return Color3.new(input.r, input.g, input.b) end
        if input[1] ~= nil then return Color3.new(input[1], input[2], input[3]) end
    end
    error("Expected Color3-shaped value", 0)
end

local function jsonToCFrame(input)
    if typeof(input) == "CFrame" then return input end
    if type(input) == "table" then
        if input.position and input.rotation and #input.rotation == 9 then
            local p, r = input.position, input.rotation
            return CFrame.new(p[1], p[2], p[3], r[1], r[2], r[3], r[4], r[5], r[6], r[7], r[8], r[9])
        end
        if input.position and input.orientation then
            local p, o = input.position, input.orientation
            return CFrame.new(p[1] or p.x, p[2] or p.y, p[3] or p.z) *
                CFrame.fromOrientation(math.rad(o[1] or o.x or 0), math.rad(o[2] or o.y or 0), math.rad(o[3] or o.z or 0))
        end
        if #input == 12 then
            return CFrame.new(unpack(input))
        end
        if #input == 3 then
            return CFrame.new(input[1], input[2], input[3])
        end
    end
    error("Expected CFrame-shaped value", 0)
end

local function jsonToUDim(input)
    if typeof(input) == "UDim" then return input end
    if type(input) == "table" then
        return UDim.new(input[1] or input.scale or 0, input[2] or input.offset or 0)
    end
    error("Expected UDim-shaped value", 0)
end

local function jsonToUDim2(input)
    if typeof(input) == "UDim2" then return input end
    if type(input) == "table" then
        local x = input[1] or input.x
        local y = input[2] or input.y
        if type(x) == "table" and type(y) == "table" then
            return UDim2.new(x[1] or x.scale or 0, x[2] or x.offset or 0, y[1] or y.scale or 0, y[2] or y.offset or 0)
        end
        if input.xs ~= nil then
            return UDim2.new(input.xs, input.xo, input.ys, input.yo)
        end
    end
    error("Expected UDim2-shaped value", 0)
end

local function jsonToEnum(input, enumType)
    if typeof(input) == "EnumItem" then return input end
    if type(input) ~= "string" then
        error("Expected enum value as string", 0)
    end
    local enumName, valueName = string.match(input, "^([^%.]+)%.(.+)$")
    if not enumName then
        valueName = input
        enumName = enumType and tostring(enumType):gsub("^Enum%.", "") or nil
    end
    if not enumName then
        error("Cannot resolve enum: provide 'EnumName.Value'", 0)
    end
    local enum = Enum[enumName]
    if not enum then error("Unknown enum: " .. enumName, 0) end
    for _, item in ipairs(enum:GetEnumItems()) do
        if item.Name == valueName then return item end
    end
    error(string.format("Unknown enum value '%s' on Enum.%s", valueName, enumName), 0)
end

local function coerceForExisting(currentValue, input)
    local t = typeof(currentValue)
    if t == "Vector3" then return jsonToVec3(input) end
    if t == "Vector2" then return jsonToVec2(input) end
    if t == "Color3" then return jsonToColor3(input) end
    if t == "CFrame" then return jsonToCFrame(input) end
    if t == "UDim" then return jsonToUDim(input) end
    if t == "UDim2" then return jsonToUDim2(input) end
    if t == "EnumItem" then return jsonToEnum(input, currentValue.EnumType) end
    if t == "BrickColor" then return BrickColor.new(input) end
    if t == "NumberRange" and type(input) == "table" then
        return NumberRange.new(input[1] or input.min, input[2] or input.max)
    end
    if t == "Instance" then
        if type(input) == "string" then return resolvePath(input) end
        if type(input) == "table" and input.ref then return resolvePath(input.ref) end
        if input == nil then return nil end
    end
    return input
end

-- Apply property table to an instance, coercing types based on the existing
-- property value. Errors collected per-property, never aborting the rest.
local function applyProperties(instance, properties)
    local applied, failed = {}, {}
    for key, raw in pairs(properties) do
        local okGet, current = pcall(function() return instance[key] end)
        if not okGet then
            failed[key] = "Property does not exist on " .. instance.ClassName
        else
            local ok, coerced = pcall(coerceForExisting, current, raw)
            if not ok then
                failed[key] = "Coerce failed: " .. tostring(coerced)
            else
                local setOk, setErr = pcall(function() instance[key] = coerced end)
                if setOk then
                    applied[key] = valueToJson(coerced)
                else
                    failed[key] = tostring(setErr)
                end
            end
        end
    end
    return applied, failed
end

-- ════════════════════════════════════════════════════════════════════════
-- Tree dumper
-- ════════════════════════════════════════════════════════════════════════

local COMMON_PROPS = {
    Part = { "Position", "Size", "Color", "Material", "Anchored", "CanCollide", "Transparency" },
    Script = { "Disabled", "RunContext" },
    LocalScript = { "Disabled" },
    ModuleScript = {},
    Folder = {},
    Model = { "PrimaryPart" },
}

local function dumpTree(root, maxDepth, includeProps)
    local function visit(instance, depth)
        local node = {
            name = instance.Name,
            class = instance.ClassName,
            path = fullName(instance),
        }
        if includeProps then
            local props = {}
            local keys = COMMON_PROPS[instance.ClassName]
            if keys then
                for _, key in ipairs(keys) do
                    local ok, val = pcall(function() return instance[key] end)
                    if ok then props[key] = valueToJson(val) end
                end
            end
            if next(props) then node.properties = props end
        end
        if depth < maxDepth then
            local children = instance:GetChildren()
            if #children > 0 then
                local childList = {}
                for _, child in ipairs(children) do
                    table.insert(childList, visit(child, depth + 1))
                end
                node.children = childList
            else
                node.childCount = 0
            end
        else
            node.childCount = #instance:GetChildren()
        end
        return node
    end
    return visit(root, 0)
end

-- ════════════════════════════════════════════════════════════════════════
-- Undo/redo wrapper
-- ════════════════════════════════════════════════════════════════════════
-- ChangeHistoryService:TryBeginRecording can return nil if a recording is
-- already in progress (e.g. nested call). Always finish only if we own the
-- recording id we got back.

-- ChangeHistoryService API differs between recent Studio versions.
-- Modern API: TryBeginRecording / FinishRecording with Enum.FinalizedHistoryRecordingState.
-- Older API: SetWaypoint(label) before/after.
-- We probe at load time and pick whichever exists, then fall back to a no-op.

local FINALIZE_ENUM
do
    local ok, e = pcall(function() return Enum.FinalizedHistoryRecordingState end)
    if ok then FINALIZE_ENUM = e end
end

local function withUndo(label, fn)
    -- Modern API: TryBeginRecording/FinishRecording.
    if FINALIZE_ENUM and ChangeHistoryService.TryBeginRecording then
        local okBegin, id = pcall(ChangeHistoryService.TryBeginRecording, ChangeHistoryService, label)
        local ok, err = pcall(fn)
        if okBegin and id then
            pcall(
                ChangeHistoryService.FinishRecording,
                ChangeHistoryService,
                id,
                ok and FINALIZE_ENUM.Commit or FINALIZE_ENUM.Cancel
            )
        end
        if not ok then error(err, 0) end
        return
    end
    -- Legacy API: SetWaypoint.
    pcall(function() ChangeHistoryService:SetWaypoint("Before " .. label) end)
    local ok, err = pcall(fn)
    pcall(function() ChangeHistoryService:SetWaypoint("After " .. label) end)
    if not ok then error(err, 0) end
end

-- ════════════════════════════════════════════════════════════════════════
-- Command handlers
-- ════════════════════════════════════════════════════════════════════════

local Handlers = {}

function Handlers.studio_status()
    return {
        connected = State.connected,
        sessionId = State.sessionId,
        pluginVersion = PLUGIN_VERSION,
        place = { name = game.Name, placeId = game.PlaceId },
    }
end

function Handlers.run_lua(args)
    local code = assert(args.code, "missing 'code'")
    local prints = {}
    local env = setmetatable({
        print = function(...)
            local parts = {}
            for i = 1, select("#", ...) do parts[i] = tostring(select(i, ...)) end
            table.insert(prints, table.concat(parts, "\t"))
        end,
        warn = function(...)
            local parts = {}
            for i = 1, select("#", ...) do parts[i] = tostring(select(i, ...)) end
            table.insert(prints, "[warn] " .. table.concat(parts, "\t"))
        end,
        resolvePath = resolvePath,
    }, { __index = getfenv() })

    local fn, err = loadstring(code, "mcp_run_lua")
    if not fn then error("Compile error: " .. tostring(err), 0) end
    setfenv(fn, env)

    local results
    withUndo("MCP run_lua", function()
        results = { pcall(fn) }
    end)

    local ok = table.remove(results, 1)
    if not ok then error(tostring(results[1]), 0) end

    local serialized = {}
    for i, v in ipairs(results) do
        serialized[i] = valueToJson(v)
    end
    return { returns = serialized, prints = prints }
end

function Handlers.get_tree(args)
    local rootPath = args.path or "game"
    local maxDepth = args.max_depth or 3
    local includeProps = args.include_properties == true
    local root = resolvePath(rootPath)
    return dumpTree(root, maxDepth, includeProps)
end

function Handlers.get_instance(args)
    local instance = resolvePath(assert(args.path, "missing 'path'"))
    local props = {}
    local attribs = {}
    -- We can't enumerate all properties at runtime, so we read the union of
    -- everything reflectable via `instance[name]` by checking known props
    -- per class. For unknown classes we still report Name/Parent/ClassName.
    local function tryRead(name)
        local ok, val = pcall(function() return instance[name] end)
        if ok then props[name] = valueToJson(val) end
    end
    for _, name in ipairs({
        "Name", "ClassName", "Archivable", "Parent",
        -- BasePart-ish
        "Position", "Size", "CFrame", "Orientation", "Color", "Material", "Transparency",
        "Anchored", "CanCollide", "CanTouch", "CanQuery", "Massless", "Reflectance",
        "BrickColor", "Shape", "TopSurface", "BottomSurface",
        -- Scripts
        "Source", "Disabled", "RunContext",
        -- GUI
        "Text", "TextColor3", "BackgroundColor3", "BackgroundTransparency", "Visible",
        "Position", "Size", "AnchorPoint", "ZIndex",
        -- Lighting / Camera
        "Brightness", "Ambient", "OutdoorAmbient", "ClockTime", "FieldOfView",
        -- Models
        "PrimaryPart",
    }) do tryRead(name) end

    for name, value in pairs(instance:GetAttributes()) do
        attribs[name] = valueToJson(value)
    end

    local children = {}
    for _, child in ipairs(instance:GetChildren()) do
        table.insert(children, { name = child.Name, class = child.ClassName, path = fullName(child) })
    end

    return {
        path = fullName(instance),
        class = instance.ClassName,
        properties = props,
        attributes = attribs,
        children = children,
    }
end

function Handlers.search_instances(args)
    local namePart = args.name and string.lower(args.name) or nil
    local className = args.class_name
    local rootPath = args.root or "game"
    local limit = args.limit or 50
    local root = resolvePath(rootPath)

    local results = {}
    local function visit(instance)
        if #results >= limit then return end
        local nameOk = not namePart or string.find(string.lower(instance.Name), namePart, 1, true)
        local classOk = not className or instance.ClassName == className
        if nameOk and classOk then
            table.insert(results, { name = instance.Name, class = instance.ClassName, path = fullName(instance) })
        end
        for _, child in ipairs(instance:GetChildren()) do
            visit(child)
            if #results >= limit then return end
        end
    end
    visit(root)
    return { matches = results, truncated = #results >= limit }
end

function Handlers.create_instance(args)
    local className = assert(args.class_name, "missing 'class_name'")
    local parentPath = assert(args.parent, "missing 'parent'")
    local parent = resolvePath(parentPath)

    local instance, applied, failed
    withUndo("MCP create " .. className, function()
        instance = Instance.new(className)
        if args.name then instance.Name = args.name end
        if args.properties then
            applied, failed = applyProperties(instance, args.properties)
        end
        instance.Parent = parent
    end)

    return {
        path = fullName(instance),
        class = instance.ClassName,
        applied = applied or {},
        failed = failed or {},
    }
end

function Handlers.set_properties(args)
    local instance = resolvePath(assert(args.path, "missing 'path'"))
    local applied, failed
    withUndo("MCP set_properties", function()
        applied, failed = applyProperties(instance, assert(args.properties, "missing 'properties'"))
    end)
    return { path = fullName(instance), applied = applied, failed = failed }
end

function Handlers.delete_instance(args)
    local instance = resolvePath(assert(args.path, "missing 'path'"))
    local path = fullName(instance)
    withUndo("MCP delete", function() instance:Destroy() end)
    return { deleted = path }
end

function Handlers.get_selection()
    local out = {}
    for _, inst in ipairs(Selection:Get()) do
        table.insert(out, { path = fullName(inst), class = inst.ClassName, name = inst.Name })
    end
    return out
end

function Handlers.select(args)
    local paths = args.paths or {}
    local instances = {}
    for _, p in ipairs(paths) do
        table.insert(instances, resolvePath(p))
    end
    Selection:Set(instances)
    return { selected = #instances }
end

function Handlers.create_script(args)
    local scriptType = assert(args.script_type, "missing 'script_type'")
    if scriptType ~= "Script" and scriptType ~= "LocalScript" and scriptType ~= "ModuleScript" then
        error("script_type must be Script, LocalScript, or ModuleScript", 0)
    end
    local parent = resolvePath(assert(args.parent, "missing 'parent'"))
    local instance
    withUndo("MCP create " .. scriptType, function()
        instance = Instance.new(scriptType)
        instance.Name = assert(args.name, "missing 'name'")
        instance.Source = assert(args.source, "missing 'source'")
        if args.disabled and instance:IsA("BaseScript") then
            instance.Disabled = true
        end
        instance.Parent = parent
    end)
    return { path = fullName(instance), class = scriptType }
end

function Handlers.get_script_source(args)
    local script = resolvePath(assert(args.path, "missing 'path'"))
    if not script:IsA("LuaSourceContainer") then
        error("Instance is not a Script/LocalScript/ModuleScript", 0)
    end
    return { path = fullName(script), source = script.Source }
end

function Handlers.set_script_source(args)
    local script = resolvePath(assert(args.path, "missing 'path'"))
    if not script:IsA("LuaSourceContainer") then
        error("Instance is not a Script/LocalScript/ModuleScript", 0)
    end
    withUndo("MCP set_script_source", function()
        script.Source = assert(args.source, "missing 'source'")
    end)
    return { path = fullName(script), bytes = #args.source }
end

function Handlers.create_part(args)
    local parent = resolvePath(args.parent or "Workspace")
    local shapeName = args.shape or "Block"

    local part
    withUndo("MCP create_part", function()
        if shapeName == "Wedge" then
            part = Instance.new("WedgePart")
        elseif shapeName == "CornerWedge" then
            part = Instance.new("CornerWedgePart")
        else
            part = Instance.new("Part")
            part.Shape = Enum.PartType[shapeName] or Enum.PartType.Block
        end
        part.Name = args.name or "Part"

        local pos = args.position or { 0, 5, 0 }
        part.Position = Vector3.new(pos[1] or pos.x or 0, pos[2] or pos.y or 5, pos[3] or pos.z or 0)
        local size = args.size or { 4, 1, 4 }
        part.Size = Vector3.new(size[1] or size.x or 4, size[2] or size.y or 1, size[3] or size.z or 4)
        local color = args.color or { 0.6, 0.6, 0.6 }
        part.Color = Color3.new(color[1] or color.r or 0.6, color[2] or color.g or 0.6, color[3] or color.b or 0.6)
        if args.material then
            part.Material = jsonToEnum(args.material, Enum.Material)
        end
        part.Anchored = args.anchored ~= false
        part.CanCollide = args.can_collide ~= false
        if args.transparency ~= nil then part.Transparency = args.transparency end
        part.Parent = parent
    end)
    return { path = fullName(part) }
end

function Handlers.insert_asset(args)
    local assetId = assert(tonumber(args.asset_id), "asset_id must be a number")
    local parent = resolvePath(args.parent or "Workspace")
    local inserted = {}
    withUndo("MCP insert_asset", function()
        local model = InsertService:LoadAsset(assetId)
        for _, child in ipairs(model:GetChildren()) do
            child.Parent = parent
            table.insert(inserted, fullName(child))
        end
        model:Destroy()
    end)
    return { inserted = inserted }
end

function Handlers.get_console(args)
    local limit = args.limit or 100
    local out = {}
    local total = #State.consoleBuffer
    for i = math.max(1, total - limit + 1), total do
        table.insert(out, State.consoleBuffer[i])
    end
    return { entries = out, total = total }
end

-- ════════════════════════════════════════════════════════════════════════
-- HTTP client
-- ════════════════════════════════════════════════════════════════════════

local function getSetting(key, default)
    local ok, value = pcall(function() return plugin:GetSetting(key) end)
    if ok and value ~= nil then return value end
    return default
end

local function setSetting(key, value)
    pcall(function() plugin:SetSetting(key, value) end)
end

local function baseUrl()
    local host = getSetting(SETTING_HOST, DEFAULT_HOST)
    local port = getSetting(SETTING_PORT, DEFAULT_PORT)
    return string.format("%s:%s", host, port)
end

local function token()
    return getSetting(SETTING_TOKEN, "")
end

local function httpRequest(method, urlPath, body)
    local req = {
        Url = baseUrl() .. urlPath,
        Method = method,
        Headers = { ["Content-Type"] = "application/json" },
    }
    if body ~= nil then
        req.Body = HttpService:JSONEncode(body)
    end
    local ok, response = pcall(HttpService.RequestAsync, HttpService, req)
    if not ok then
        return nil, tostring(response)
    end
    if not response.Success then
        return nil, string.format("HTTP %d %s: %s", response.StatusCode, response.StatusMessage, response.Body or "")
    end
    local decoded = nil
    if response.Body and response.Body ~= "" then
        local okDecode, value = pcall(HttpService.JSONDecode, HttpService, response.Body)
        if okDecode then decoded = value end
    end
    return decoded, nil
end

-- ════════════════════════════════════════════════════════════════════════
-- Logging (UI-facing)
-- ════════════════════════════════════════════════════════════════════════

local UILog = { lines = {} }

function UILog:push(text)
    table.insert(self.lines, string.format("[%s] %s", os.date("%H:%M:%S"), text))
    if #self.lines > MAX_LOG_LINES then table.remove(self.lines, 1) end
    for _, listener in ipairs(State.logListeners) do
        pcall(listener, self.lines)
    end
end

-- ════════════════════════════════════════════════════════════════════════
-- Command dispatch
-- ════════════════════════════════════════════════════════════════════════

local function executeCommand(cmd)
    local handler = Handlers[cmd.tool]
    if not handler then
        return { ok = false, id = cmd.id, error = "Unknown tool: " .. tostring(cmd.tool) }
    end
    local started = os.clock()
    local ok, result = pcall(handler, cmd.args or {})
    local duration = math.floor((os.clock() - started) * 1000)
    if ok then
        return { ok = true, id = cmd.id, result = result, durationMs = duration }
    else
        return { ok = false, id = cmd.id, error = tostring(result), durationMs = duration }
    end
end

local function postResponse(payload)
    payload.token = token()
    local _, err = httpRequest("POST", "/response", payload)
    if err then UILog:push("response post failed: " .. err) end
end

-- ════════════════════════════════════════════════════════════════════════
-- Connection lifecycle
-- ════════════════════════════════════════════════════════════════════════

local function disconnect()
    State.connected = false
    State.sessionId = nil
    if State.pollThread then
        task.cancel(State.pollThread)
        State.pollThread = nil
    end
    UILog:push("Disconnected.")
end

local function pollLoop()
    UILog:push("Poll loop started.")
    while State.connected do
        local resp, err = httpRequest("POST", "/poll", { token = token() })
        if err then
            UILog:push("poll error: " .. err)
            task.wait(RECONNECT_BACKOFF_SECONDS)
        else
            if resp and resp.command then
                local cmd = resp.command
                UILog:push("← " .. cmd.tool .. " (" .. (cmd.id or "?"):sub(1, 8) .. ")")
                task.spawn(function()
                    local result = executeCommand(cmd)
                    postResponse(result)
                end)
            end
        end
    end
    UILog:push("Poll loop stopped.")
end

local function connect()
    if State.connected then return end
    UILog:push("Connecting to " .. baseUrl() .. " ...")
    local hello, err = httpRequest("POST", "/hello", {
        token = token(),
        info = {
            studioVersion = version(),
            placeName = game.Name,
            placeId = game.PlaceId,
            pluginVersion = PLUGIN_VERSION,
        },
    })
    if err then
        UILog:push("Connection failed: " .. err)
        if string.find(err, "Http requests are not enabled") or string.find(err, "HttpEnabled") then
            UILog:push("Tip: Game Settings → Security → Allow HTTP Requests = ON.")
        end
        return false
    end
    State.connected = true
    State.sessionId = hello and hello.sessionId or nil
    UILog:push("Connected. Session " .. tostring(State.sessionId))
    State.pollThread = task.spawn(pollLoop)
    return true
end

-- ════════════════════════════════════════════════════════════════════════
-- UI
-- ════════════════════════════════════════════════════════════════════════

local toolbar = plugin:CreateToolbar("MCP")
local connectButton = toolbar:CreateButton("MCP", "Open the MCP control panel", "rbxasset://textures/ui/Settings/MenuBarIcons/PluginsTab.png")
connectButton.ClickableWhenViewportHidden = true

local widgetInfo = DockWidgetPluginGuiInfo.new(
    Enum.InitialDockState.Float,
    false,
    false,
    420,
    520,
    320,
    400
)
local widget = plugin:CreateDockWidgetPluginGui("MCPRobloxStudio", widgetInfo)
widget.Title = "MCP for Roblox Studio"
widget.Name = "MCPRobloxStudio"

local function makeLabel(parent, text, y, height)
    local lbl = Instance.new("TextLabel")
    lbl.BackgroundTransparency = 1
    lbl.TextXAlignment = Enum.TextXAlignment.Left
    lbl.TextYAlignment = Enum.TextYAlignment.Top
    lbl.Font = Enum.Font.SourceSans
    lbl.TextSize = 14
    lbl.TextColor3 = Color3.fromRGB(220, 220, 220)
    lbl.Text = text
    lbl.Position = UDim2.new(0, 12, 0, y)
    lbl.Size = UDim2.new(1, -24, 0, height or 18)
    lbl.Parent = parent
    return lbl
end

local function makeBox(parent, placeholder, y)
    local box = Instance.new("TextBox")
    box.PlaceholderText = placeholder
    box.Font = Enum.Font.Code
    box.TextSize = 14
    box.TextColor3 = Color3.fromRGB(230, 230, 230)
    box.PlaceholderColor3 = Color3.fromRGB(120, 120, 120)
    box.BackgroundColor3 = Color3.fromRGB(45, 45, 48)
    box.BorderSizePixel = 0
    box.TextXAlignment = Enum.TextXAlignment.Left
    box.Position = UDim2.new(0, 12, 0, y)
    box.Size = UDim2.new(1, -24, 0, 28)
    box.ClearTextOnFocus = false
    box.Parent = parent
    local pad = Instance.new("UIPadding", box)
    pad.PaddingLeft = UDim.new(0, 8)
    pad.PaddingRight = UDim.new(0, 8)
    return box
end

local function makeButton(parent, text, y)
    local btn = Instance.new("TextButton")
    btn.Text = text
    btn.Font = Enum.Font.SourceSansSemibold
    btn.TextSize = 14
    btn.TextColor3 = Color3.fromRGB(245, 245, 245)
    btn.BackgroundColor3 = Color3.fromRGB(0, 122, 204)
    btn.BorderSizePixel = 0
    btn.AutoButtonColor = true
    btn.Position = UDim2.new(0, 12, 0, y)
    btn.Size = UDim2.new(1, -24, 0, 32)
    btn.Parent = parent
    return btn
end

local root = Instance.new("Frame")
root.BackgroundColor3 = Color3.fromRGB(30, 30, 30)
root.BorderSizePixel = 0
root.Size = UDim2.new(1, 0, 1, 0)
root.Parent = widget

local title = Instance.new("TextLabel")
title.BackgroundTransparency = 1
title.Font = Enum.Font.SourceSansBold
title.TextSize = 18
title.TextColor3 = Color3.fromRGB(255, 255, 255)
title.TextXAlignment = Enum.TextXAlignment.Left
title.Text = "MCP for Roblox Studio  v" .. PLUGIN_VERSION
title.Position = UDim2.new(0, 12, 0, 8)
title.Size = UDim2.new(1, -24, 0, 24)
title.Parent = root

makeLabel(root, "Server URL", 38)
local hostBox = makeBox(root, "http://127.0.0.1", 56)
hostBox.Text = getSetting(SETTING_HOST, DEFAULT_HOST)

makeLabel(root, "Port", 92)
local portBox = makeBox(root, tostring(DEFAULT_PORT), 110)
portBox.Text = tostring(getSetting(SETTING_PORT, DEFAULT_PORT))

makeLabel(root, "Token  (printed by the MCP server on startup)", 146)
local tokenBox = makeBox(root, "paste your token here", 164)
tokenBox.Text = tostring(getSetting(SETTING_TOKEN, ""))

local statusLabel = makeLabel(root, "● Disconnected", 200, 22)
statusLabel.Font = Enum.Font.SourceSansSemibold
statusLabel.TextColor3 = Color3.fromRGB(220, 100, 100)

local connectBtn = makeButton(root, "Connect", 228)
local disconnectBtn = makeButton(root, "Disconnect", 268)
disconnectBtn.BackgroundColor3 = Color3.fromRGB(80, 80, 84)

makeLabel(root, "Activity", 314)
local logFrame = Instance.new("ScrollingFrame")
logFrame.BackgroundColor3 = Color3.fromRGB(20, 20, 20)
logFrame.BorderSizePixel = 0
logFrame.Position = UDim2.new(0, 12, 0, 332)
logFrame.Size = UDim2.new(1, -24, 1, -344)
logFrame.CanvasSize = UDim2.new(0, 0, 0, 0)
logFrame.AutomaticCanvasSize = Enum.AutomaticSize.Y
logFrame.ScrollBarThickness = 6
logFrame.Parent = root

local logLayout = Instance.new("UIListLayout", logFrame)
logLayout.SortOrder = Enum.SortOrder.LayoutOrder
logLayout.Padding = UDim.new(0, 2)

local function refreshLog(lines)
    -- Clear only the label children; keep the UIListLayout intact (its
    -- Parent gets locked once the layout is in place).
    for _, child in ipairs(logFrame:GetChildren()) do
        if child:IsA("TextLabel") then child:Destroy() end
    end
    for i, line in ipairs(lines) do
        local lbl = Instance.new("TextLabel")
        lbl.LayoutOrder = i
        lbl.BackgroundTransparency = 1
        lbl.Font = Enum.Font.Code
        lbl.TextSize = 12
        lbl.TextColor3 = Color3.fromRGB(200, 200, 200)
        lbl.TextXAlignment = Enum.TextXAlignment.Left
        lbl.TextWrapped = true
        lbl.AutomaticSize = Enum.AutomaticSize.Y
        lbl.Size = UDim2.new(1, -8, 0, 0)
        lbl.Text = line
        lbl.Parent = logFrame
    end
end

table.insert(State.logListeners, refreshLog)

local function persistFromUI()
    setSetting(SETTING_HOST, hostBox.Text ~= "" and hostBox.Text or DEFAULT_HOST)
    setSetting(SETTING_PORT, tonumber(portBox.Text) or DEFAULT_PORT)
    setSetting(SETTING_TOKEN, tokenBox.Text)
end

local function refreshStatus()
    if State.connected then
        statusLabel.Text = "● Connected"
        statusLabel.TextColor3 = Color3.fromRGB(120, 220, 120)
    else
        statusLabel.Text = "● Disconnected"
        statusLabel.TextColor3 = Color3.fromRGB(220, 100, 100)
    end
end

connectBtn.MouseButton1Click:Connect(function()
    persistFromUI()
    if connect() then
        setSetting(SETTING_AUTOCONNECT, true)
    end
    refreshStatus()
end)

disconnectBtn.MouseButton1Click:Connect(function()
    setSetting(SETTING_AUTOCONNECT, false)
    disconnect()
    refreshStatus()
end)

connectButton.Click:Connect(function()
    widget.Enabled = not widget.Enabled
end)

-- Refresh status periodically (poll loop may end on its own).
task.spawn(function()
    while plugin do
        refreshStatus()
        task.wait(2)
    end
end)

UILog:push("MCP plugin loaded (v" .. PLUGIN_VERSION .. ").")
refreshLog(UILog.lines)

-- Auto-connect if previously connected and we have a token.
if getSetting(SETTING_AUTOCONNECT, false) and tokenBox.Text ~= "" then
    task.defer(function()
        connect()
        refreshStatus()
    end)
end

plugin.Unloading:Connect(function()
    disconnect()
    if State.consoleConnection then State.consoleConnection:Disconnect() end
end)
