-- DIAGNOSTIC (2026-12-02): intro right-eye black + gas can never prompts. Remove after the run.
-- Output: <persistent dir>/dreadmoorvr_diag.log
--
-- Intro: LS_StartGame_SecondPass4 cuts to a spawnable CineCameraActor whose CineCameraComponent
-- carries the screen-space post-process material PPI_Screen_Droplets plus animated vignette and
-- fringe. Hypothesis: that camera's post-process breaks the second eye in UEVR native stereo
-- (UI/subtitles fine in both eyes, world black in the right, fixed once the pawn camera returns).
-- FIX_CINE_PP: the post-process fix moved to intro_stereo_fix.lua (headset-verified); keep false here.
-- UE 5.6 checked: CameraComponent.h:317 PostProcessBlendWeight (Interp, BlueprintReadWrite);
-- CineCameraActor.h:86 GetCineCameraComponent; Controller.h:250 GetViewTarget;
-- Actor.h K2_GetActorLocation; ActorComponent.h GetOwner, IsActive.
--
-- Gas can: logs the game's interaction state (CurrentInteractableTarget, InteractablesInRange)
-- and every DrdInteractableComponent within NEAR_CM of the player, with its owner class.
-- If the can's owner never appears, it has no interactable component the player can find.

local FIX_CINE_PP = false -- the fix now lives in intro_stereo_fix.lua; this script only logs
local NEAR_CM = 600
local SCAN_S = 1.0

local diag = {}

-- Pure helpers (desk-tested in tests/test_diag_intro_pickup.lua).
function diag.is_cine_chain(chain)
    for _, n in ipairs(chain or {}) do
        if n == "CineCameraActor" then return true end
    end
    return false
end

function diag.dist(a, b)
    if a == nil or b == nil then return math.huge end
    local dx, dy, dz = a.X - b.X, a.Y - b.Y, a.Z - b.Z
    return math.sqrt(dx * dx + dy * dy + dz * dz)
end

-- rows: { {name=, loc=}, ... } -> sorted "name@dist" list of rows within limit, as one string.
function diag.near_summary(rows, origin, limit)
    local keep = {}
    for _, r in ipairs(rows) do
        local d = diag.dist(r.loc, origin)
        if d <= limit then keep[#keep + 1] = { r.name, d } end
    end
    table.sort(keep, function(x, y) return x[2] < y[2] end)
    local parts = {}
    for _, k in ipairs(keep) do parts[#parts + 1] = string.format("%s@%dcm", k[1], math.floor(k[2])) end
    return table.concat(parts, " | ")
end

if uevr == nil or uevr.params == nil or uevr.sdk == nil then return diag end -- desk tests

local api = uevr.api
local fn = uevr.params.functions

local log_file
do
    local ok, dir = pcall(fn.get_persistent_dir)
    if ok and dir then
        local ok2, f = pcall(io.open, dir .. "\\dreadmoorvr_diag.log", "a")
        if ok2 and f then
            log_file = f
            f:write("\n===== diag session " .. os.date("%Y-%m-%d %H:%M:%S") .. " fix_cine_pp=" .. tostring(FIX_CINE_PP) .. " =====\n")
        end
    end
end
local t0 = os.clock()
local function log(msg)
    local line = string.format("t=%.2f %s", os.clock() - t0, msg)
    pcall(fn.log_info, "[DreadmoorVR diag] " .. line)
    if log_file then log_file:write(line, "\n"); log_file:flush() end
end

local function full(o)
    if o == nil then return "nil" end
    local ok, n = pcall(function() return o:get_full_name() end)
    return ok and tostring(n) or "?"
end
local function short_class(o)
    if o == nil then return "nil" end
    local ok, n = pcall(function() return o:get_class():get_fname():to_string() end)
    return ok and tostring(n) or "?"
end
local function chain_of(o)
    local out = {}
    local ok, cls = pcall(function() return o:get_class() end)
    while ok and cls ~= nil and #out < 32 do
        local okn, n = pcall(function() return cls:get_fname():to_string() end)
        out[#out + 1] = okn and n or "?"
        local oks, s = pcall(function() return cls:get_super_struct() end)
        if not oks then break end
        cls = s
    end
    return out
end
local function xyz(v)
    if v == nil then return nil end
    local ok, t = pcall(function() return { X = v.X or v.x, Y = v.Y or v.y, Z = v.Z or v.z } end)
    if ok and type(t.X) == "number" then return t end
    return nil
end

-- ---- intro view target ----
local last_vt, cine_seen = nil, {}
local function check_view_target()
    local pc = api:get_player_controller(0)
    if pc == nil then return end
    local ok, vt = pcall(function() return pc:GetViewTarget() end)
    if not ok then return end
    local name = full(vt)
    if name ~= last_vt then
        last_vt = name
        log("viewtarget " .. name .. " chain=" .. table.concat(chain_of(vt), ">"))
    end
    if vt == nil or not diag.is_cine_chain(chain_of(vt)) then return end
    local ok_c, cam = pcall(function() return vt:GetCineCameraComponent() end)
    if not ok_c or cam == nil then return end
    local ok_w, w = pcall(function() return cam.PostProcessBlendWeight end)
    if not cine_seen[name] then
        cine_seen[name] = true
        log("cine " .. name .. " PostProcessBlendWeight=" .. tostring(ok_w and w))
    end
    if FIX_CINE_PP and ok_w and w ~= 0 then
        local ok_s, err = pcall(function() cam.PostProcessBlendWeight = 0.0 end)
        if not ok_s then log("cine weight write failed: " .. tostring(err)) end
    end
end

-- ---- gas can (BP_Fuel_Cane_C) state ----
-- The can is a hand tool: GA_HandTool_Pickup sets SetForceDisableInteraction(true) on it and only
-- the tool's own events turn it back on, and InteractionBox collision is switched off while held.
-- Dump every bool/number property on its DrdInteractable (names unknown, so walk reflection),
-- plus the can's own state, whenever it changes.
local CANE_CLASS = "BlueprintGeneratedClass /Game/Dreadmoor/Core/Features/FuelStation/BP_Fuel_Cane.BP_Fuel_Cane_C"
local cane_class, last_cane = nil, {}
local ACTIVATE_CM = nil -- off: the can was inactive because of a quest gate, not a bug; never bypass it
local activated = false
local function scalar_props(obj)
    local parts = {}
    pcall(function()
        local cls = obj:get_class()
        while cls ~= nil do
            local p = cls:get_child_properties()
            while p ~= nil do
                local n = p:get_fname():to_string()
                local okv, v = pcall(function() return obj[n] end)
                if okv and (type(v) == "boolean" or type(v) == "number") then
                    parts[#parts + 1] = n .. "=" .. tostring(v)
                end
                p = p:get_next()
            end
            cls = cls:get_super_struct()
            if cls ~= nil and cls:get_fname():to_string() == "ActorComponent" then break end
        end
    end)
    return table.concat(parts, " ")
end
local function check_fuel_canes(here)
    cane_class = cane_class or api:find_uobject(CANE_CLASS)
    if cane_class == nil or here == nil then return end
    local ok, all = pcall(function() return cane_class:get_objects_matching(false) end)
    if not ok or all == nil then return end
    for _, a in ipairs(all) do
        local loc; pcall(function() loc = xyz(a:K2_GetActorLocation()) end)
        local d = diag.dist(loc, here)
        if d <= NEAR_CM then
            local f = {}
            pcall(function() f[#f + 1] = "CurrentFuel=" .. tostring(a.CurrentFuel) end)
            pcall(function() f[#f + 1] = "bIsHeld=" .. tostring(a.bIsHeld) end)
            pcall(function() f[#f + 1] = "bAttachedToHook=" .. tostring(a.bAttachedToHook) end)
            pcall(function() f[#f + 1] = "boxColl=" .. tostring(a.InteractionBox:GetCollisionEnabled()) end)
            pcall(function() f[#f + 1] = "meshColl=" .. tostring(a.RootMesh:GetCollisionEnabled()) end)
            pcall(function() f[#f + 1] = "hidden=" .. tostring(a.bHidden) end)
            local ia; pcall(function() ia = a.DrdInteractable end)
            local s = table.concat(f, " ") .. " | DrdInteractable " .. (ia and scalar_props(ia) or "nil")
            local key = full(a)
            -- One-shot test (run 2): the native TryToStartInteraction returned false at 144 cm and the
            -- component reports IsActive()=false. Activate it (ActorComponent.h:547 SetActive) and let
            -- Bob use X normally. No pickup is triggered by the mod.
            if ACTIVATE_CM and d <= ACTIVATE_CM and not activated and ia ~= nil then
                activated = true
                local before; pcall(function() before = ia:IsActive() end)
                local oka, err = pcall(function() ia:SetActive(true, false) end)
                local after; pcall(function() after = ia:IsActive() end)
                log(string.format("cane activate @%dcm: before=%s call_ok=%s err=%s after=%s",
                    math.floor(d), tostring(before), tostring(oka), tostring(err), tostring(after)))
            end
            if last_cane[key] ~= s then
                last_cane[key] = s
                log(string.format("cane %s @%dcm %s", key, math.floor(d), s))
            end
        end
    end
end

-- ---- interaction state ----
local ic_class, ia_class
local last_target, last_range, last_near = nil, nil, nil
local census_done = false
local function check_interaction()
    local pawn = api:get_local_pawn(0)
    if pawn == nil then return end
    ic_class = ic_class or api:find_uobject("Class /Script/Dreadmoor.DrdPlayerInteractionComponent")
    ia_class = ia_class or api:find_uobject("Class /Script/Dreadmoor.DrdInteractableComponent")
    local comp
    if ic_class then pcall(function() comp = pawn:GetComponentByClass(ic_class) end) end
    if comp ~= nil then
        local target
        pcall(function() target = comp.CurrentInteractableTarget end)
        local tdesc = target and (full(target) .. " owner=" .. short_class(target:GetOwner())) or "nil"
        if tdesc ~= last_target then last_target = tdesc; log("target " .. tdesc) end
        local names = {}
        pcall(function()
            for _, e in ipairs(comp.InteractablesInRange) do
                local o; pcall(function() o = e:GetOwner() end)
                names[#names + 1] = short_class(o)
            end
        end)
        local r = table.concat(names, ",")
        if r ~= last_range then
            last_range = r
            local sr, ti, ts
            pcall(function() sr, ti, ts = comp.SearchRange, comp.TraceInterval, comp.TraceSphereRadius end)
            log(string.format("inrange [%s] SearchRange=%s TraceInterval=%s TraceSphereRadius=%s",
                r, tostring(sr), tostring(ti), tostring(ts)))
        end
    elseif last_target ~= "no-component" then
        last_target = "no-component"; log("pawn has no DrdPlayerInteractionComponent: " .. full(pawn))
    end
    local here = xyz(pawn:K2_GetActorLocation())
    pcall(check_fuel_canes, here)
    if ia_class == nil then return end
    local ok, all = pcall(function() return ia_class:get_objects_matching(false) end)
    if not ok or all == nil or here == nil then return end
    local rows = {}
    for _, c in ipairs(all) do
        local o, loc, active
        pcall(function() o = c:GetOwner() end)
        -- DrdInteractableComponent is not a SceneComponent: use the owner's location.
        pcall(function() loc = xyz(o:K2_GetActorLocation()) end)
        pcall(function() active = c:IsActive() end)
        if o ~= nil and loc ~= nil then
            rows[#rows + 1] = { name = short_class(o) .. (active == false and "(inactive)" or ""), loc = loc }
        end
    end
    if not census_done then
        census_done = true
        local on, off, on_names = 0, 0, {}
        for _, c in ipairs(all) do
            local a; pcall(function() a = c:IsActive() end)
            if a then
                on = on + 1
                if #on_names < 8 then local o; pcall(function() o = c:GetOwner() end); on_names[#on_names + 1] = short_class(o) end
            else off = off + 1 end
        end
        log(string.format("census DrdInteractable active=%d inactive=%d e.g. %s", on, off, table.concat(on_names, ",")))
    end
    local s = diag.near_summary(rows, here, NEAR_CM)
    if s ~= last_near then last_near = s; log("near " .. s) end
end

local acc = 0
uevr.sdk.callbacks.on_pre_engine_tick(function(_, delta)
    pcall(check_view_target)
    acc = acc + (delta or 0)
    if acc >= SCAN_S then
        acc = 0
        local ok, err = pcall(check_interaction)
        if not ok then log("interaction check error: " .. tostring(err)) end
    end
end)

log("loaded")
return diag
