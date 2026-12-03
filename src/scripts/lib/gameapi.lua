-- The only place game names appear. Everything returns nil (or an empty table) when something
-- is missing, so a game update degrades the mod instead of crashing it.
local gameapi = {}

-- Base classes that identify each mode. The first match walking down the class chain wins.
gameapi.MODE_CLASSES = {
    { "DrdFishingControllerBase", "fishing" },
    { "BP_CraftController_C", "crafting" },
    { "DrdShipBase", "boat" },
    { "BP_DiverCharacter_C", "diving" },
    { "DrdPlayerCharacter", "walking" },
}

local function name_of(cls)
    local ok, n = pcall(function() return cls:get_fname():to_string() end)
    if ok and n then return n end
    ok, n = pcall(function() return cls:get_short_name() end)
    return ok and n or "?"
end

local function super_of(cls)
    for _, m in ipairs({ "get_super_struct", "get_super" }) do
        local f = cls[m]
        if f then
            local ok, s = pcall(f, cls)
            if ok then return s end
        end
    end
    return nil
end

-- Short class names of obj, most-derived first.
function gameapi.class_chain(obj)
    local out = {}
    if obj == nil then return out end
    local ok, cls = pcall(function() return obj:get_class() end)
    if not ok then return out end
    while cls ~= nil and #out < 32 do
        out[#out + 1] = name_of(cls)
        cls = super_of(cls)
    end
    return out
end

-- The sluice (water puzzle) panel actor when the player controller is viewing through it
-- (AController::GetViewTarget, Controller.h:250), else nil. Its camera ignores control rotation.
function gameapi.puzzle_panel_view(pc)
    if pc == nil then return nil end
    local ok, vt = pcall(function() return pc:GetViewTarget() end)
    if not ok or vt == nil then return nil end
    for _, name in ipairs(gameapi.class_chain(vt)) do
        if name == "BP_WaterPuzzle_RemoteController_C" then return vt end
    end
    return nil
end

function gameapi.local_pawn()
    if not uevr then return nil end
    local ok, p = pcall(function() return uevr.api:get_local_pawn(0) end)
    return ok and p or nil
end

function gameapi.world()
    if not uevr then return nil end
    local ok, w = pcall(function()
        local engine = uevr.api:get_engine()
        return engine.GameViewport.World
    end)
    return ok and w or nil
end

-- Resolve the native target already selected by the game's player interaction component.
-- Returning nil is intentional: gesture interaction must fail closed when reflection changes.
function gameapi.current_interactable(pawn)
    if pawn == nil or not uevr or not uevr.api then return nil end
    local ok_class, component_class = pcall(function()
        return uevr.api:find_uobject("Class /Script/Dreadmoor.DrdPlayerInteractionComponent")
    end)
    if not ok_class or component_class == nil then return nil end
    local ok_component, component = pcall(function()
        return pawn:GetComponentByClass(component_class)
    end)
    if not ok_component or component == nil then return nil end
    local ok_target, target = pcall(function() return component:GetCurrentInteractable() end)
    if ok_target then return target end
    -- Some UEVR reflection versions expose the reflected UPROPERTY more reliably than UFunction.
    local ok_property, property_target = pcall(function() return component.CurrentInteractableTarget end)
    if ok_property then return property_target end
    return nil
end

local function interaction_component(pawn)
    if pawn == nil or not uevr or not uevr.api then return nil end
    local ok, component = pcall(function()
        local cls = uevr.api:find_uobject("Class /Script/Dreadmoor.DrdPlayerInteractionComponent")
        if cls == nil then return nil end
        return pawn:GetComponentByClass(cls)
    end)
    return ok and component or nil
end

-- The game's own candidate list (UDrdPlayerInteractionComponent.InteractablesInRange) with each
-- entry's world location (K2_GetComponentLocation, SceneComponent.h:644). Unreadable entries are
-- skipped; any other failure gives an empty list, so finger aim fails closed to head aim.
function gameapi.interactables_in_range(pawn)
    local component = interaction_component(pawn)
    if component == nil then return {} end
    local ok_list, list = pcall(function() return component.InteractablesInRange end)
    if not ok_list or type(list) ~= "table" and type(list) ~= "userdata" then return {} end
    local out = {}
    pcall(function()
        for _, entry in ipairs(list) do
            local ok, loc = pcall(function()
                local l = entry:K2_GetComponentLocation()
                return { X = l.X or l.x, Y = l.Y or l.y, Z = l.Z or l.z }
            end)
            if ok and loc ~= nil and type(loc.X) == "number" and type(loc.Y) == "number" and type(loc.Z) == "number" then
                out[#out + 1] = { comp = entry, loc = loc }
            end
        end
    end)
    return out
end

-- Write the game's selected target (CurrentInteractableTarget), which drives its highlight/glyph.
function gameapi.set_current_interactable(pawn, comp)
    local component = interaction_component(pawn)
    if component == nil or comp == nil then return false end
    return (pcall(function() component.CurrentInteractableTarget = comp end))
end

function gameapi.search_range(pawn)
    local component = interaction_component(pawn)
    if component == nil then return nil end
    local ok, range = pcall(function() return component.SearchRange end)
    if ok and type(range) == "number" and range > 0 then return range end
    return nil
end

function gameapi.object_key(obj)
    if obj == nil then return nil end
    local ok_address, address = pcall(function() return obj:get_address() end)
    if ok_address and address ~= nil then return tostring(address) end
    local ok_name, full_name = pcall(function() return obj:get_full_name() end)
    if ok_name and full_name ~= nil then return tostring(full_name) end
    return nil
end

-- Use the same UDrdInteractableComponent entry point called by game Blueprints, so the
-- interactable's own configured ability and start guards remain authoritative.
function gameapi.try_start_interaction(target, pawn)
    if target == nil or pawn == nil then return false, "target or pawn missing" end
    local chain = gameapi.class_chain(target)
    local is_interactable_component = false
    for _, name in ipairs(chain) do
        if name == "DrdInteractableComponent" then is_interactable_component = true; break end
    end
    if not is_interactable_component then return false, "current target is not a DrdInteractableComponent" end
    local ok_hold, hold_time = pcall(function() return target.InteractHoldTime end)
    if not ok_hold or type(hold_time) ~= "number" then return false, "interaction hold time unavailable" end
    if hold_time > 0 then return false, "hold interaction needs a paired release and is not triggered by a tap" end
    local ok, accepted = pcall(function() return target:TryToStartInteraction(pawn) end)
    if not ok then return false, tostring(accepted) end
    if accepted ~= true then return false, "native interaction rejected" end
    return true
end

-- The hook gun's visible Hook static mesh (hidden while the hook is out). The Blueprint's SCS
-- template is "Hook_GEN_VARIABLE", but the runtime instance is named "Hook"; match the exact
-- last path segment so HookUpdate_1/_2 never match. Searches attach children, then all
-- StaticMeshComponents (K2_GetComponentsByClass, Actor.h).
local HOOK_NAMES = { Hook = true, Hook_GEN_VARIABLE = true }
local function is_hook(child)
    local ok, full = pcall(function() return child:get_full_name() end)
    return ok and type(full) == "string" and HOOK_NAMES[full:match("[%.:]([%w_]+)$") or ""] == true
end

function gameapi.hook_component(gun)
    if gun == nil then return nil end
    local ok_direct, direct = pcall(function() return gun.Hook end)
    if ok_direct and direct ~= nil then return direct end
    local function scan(parent, depth)
        if parent == nil or depth > 4 then return nil end
        local ok, children = pcall(function() return parent.AttachChildren end)
        for _, child in ipairs(ok and children or {}) do
            if is_hook(child) then return child end
            local found = scan(child, depth + 1)
            if found ~= nil then return found end
        end
        return nil
    end
    local ok_root, root = pcall(function() return gun.RootComponent end)
    local found = ok_root and scan(root, 1) or nil
    if found ~= nil then return found end
    if not uevr or not uevr.api then return nil end
    local ok, components = pcall(function()
        local cls = uevr.api:find_uobject("Class /Script/Engine.StaticMeshComponent")
        if cls == nil then return nil end
        return gun:K2_GetComponentsByClass(cls)
    end)
    if ok and components ~= nil then
        for _, child in ipairs(components) do
            if is_hook(child) then return child end
        end
    end
    return nil
end

return gameapi
