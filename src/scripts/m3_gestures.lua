-- M3 gestures (NOT VALIDATED in headset): left-hand crank reels in the hook gun, a right-hand
-- swing attacks with the sickle or knife. Both press the right trigger (primary use) on UEVR's
-- emulated gamepad, which is what the game's own abilities listen for:
--   - GA_HookGun: while the hook is out, each primary-use press adds DragForcePercentPerClick
--     to the drag force (bp-dumps/GA_HookGun.txt L0060..L00C5).
--   - GA_Sickle_Attack / GA_Knife: primary use starts the attack; the hit sphere follows control
--     rotation, not the blade (docs/research/2026-11-17-remaining-hooks.md).
-- The crank only presses while the hook is out. GA_HookGun hides the gun's Hook mesh when it
-- fires and shows it again after DetachHook (L0488, L0D51), and fire and reel share the button.
-- Engine calls (UE 5.6, validated): AttachChildren SceneComponent.h:116, GetAttachSocketName :687,
-- IsVisible :834, GetOwner ActorComponent.h:490. UEVR: get_pose (ScriptContext.cpp:456),
-- XINPUT_GAMEPAD.bRightTrigger writable (lua-api datatypes/XInput.cpp:11).
local function log(msg)
    pcall(function() uevr.params.functions.log_info("[DreadmoorVR M3] " .. msg) end)
end

local function lib_dir()
    if package and package.path then
        for entry in package.path:gmatch("[^;]+") do
            local base = entry:match("^(.-[/\\]scripts)[/\\]%?%.lua$")
            if base then return base .. "\\lib\\" end
        end
    end
    return ".\\scripts\\lib\\"
end
-- UEVR's Lua has no working require, so modules get the already-loaded ones (as in m2_arms).
local loaded = {}
local function load_module(name)
    local chunk, err = loadfile(lib_dir() .. name .. ".lua")
    if not chunk then error("cannot load " .. name .. ": " .. tostring(err)) end
    loaded[name] = chunk(loaded)
    return loaded[name]
end

local gameapi = load_module("gameapi")
local modes = load_module("modes")
local gestures = load_module("gestures")
local reticle = load_module("reticle")
local armsloader = load_module("armsloader")
log("loaded")

local TUNING_FILE = (lib_dir():gsub("scripts[/\\]lib[/\\]$", "")) .. "dreadmoorvr_arms_tuning.lua"
-- Defaults; the tuning file's `gestures = { ... }` table overrides any of them live.
local DEFAULTS = {
    enabled = true,
    reticle = true,
    hide_game_dot = true,
    crank_offset = { x = -0.06, y = 0.0, z = 0.04 },   -- m, in the gun hand's frame (OpenVR: x right, y up, z back)
    crank_r_min = 0.04, crank_r_max = 0.25, crank_radius_hysteresis_m = 0.025,
    crank_min_deg_s = 110, crank_step_deg = 90,
    swing_min_m_s = 2.0, swing_frames = 3, swing_cooldown_s = 0.4,
    tap_hold = 0.06, tap_gap = 0.06,
    guard_enabled = true, guard_enter_z = -0.65, guard_exit_z = -0.50,
    guard_front_z = -0.05, guard_min_y = -0.65, guard_max_y = 0.10, guard_max_x = 0.45,
    fishing_fight_deadzone_m = 0.08, fishing_fight_range_m = 0.28,
    fishing_cast_ear_side_m = 0.12, fishing_cast_release_forward_m = 0.22,
    fishing_cast_load_confirm_s = 0.12,
    fishing_hook_set_rise_m = 0.07,
    craft_cursor_span_m = 0.40, boat_steer_range_m = 0.22, boat_steer_deadzone_m = 0.02,
    boat_steer_curve = 1.25, boat_steer_smoothing_s = 0.08, boat_steer_drop_enter_m = 0.025,
    boat_steer_drop_exit_m = 0.008,
    boat_throttle_enter_m = 0.05, boat_throttle_release_m = 0.025, boat_throttle_turnaround_s = 0.30,
    boat_throttle_min_forward = 0.25,
    boat_grab_enter = 0.55, boat_grab_release = 0.30,
    boat_throttle_reverse_enter_m = 0.15,
    boat_throttle_full_m = 0.22,
    aim_method = 2,
    finger_cone_deg = 10,   -- fingertip targeting cone (lib/fingeraim.lua pick)
}
local cfg = DEFAULTS
local clock, last_cfg = 0, -1
local native_pose_valid = { L = nil, R = nil }
local native_pose_received_at = { L = nil, R = nil }
local native_pose_source_seen = false
uevr.sdk.callbacks.on_lua_event(function(name, data)
    if name ~= "dreadmoorvr_pose_validity" or type(data) ~= "string" then return end
    local side, valid = data:match("^([LR])|([01])$")
    if side == nil then return end
    local was_seen, previous, current = native_pose_source_seen, native_pose_valid[side], valid == "1"
    native_pose_source_seen = true
    native_pose_valid[side] = current
    native_pose_received_at[side] = clock
    if not was_seen then log("native SteamVR pose-validity stream connected") end
    if previous == nil or previous ~= current then
        log("native SteamVR pose " .. side .. "=" .. (current and "valid" or "invalid"))
    end
end)

-- Analogue grip squeeze per hand from DreadmoorVR.dll (0 open .. 1 squeezed, ~30 Hz). Once the
-- stream is seen the helm uses grab-to-engage; without the plugin it keeps the home-pose calibration.
local grip = { seen = false, value = { L = nil, R = nil }, at = { L = nil, R = nil }, held = { L = false, R = false } }
uevr.sdk.callbacks.on_lua_event(function(name, data)
    if name ~= "dreadmoorvr_squeeze" or type(data) ~= "string" then return end
    local side, value = data:match("^([LR])|(.+)$")
    if side == nil then return end
    grip.value[side], grip.at[side] = tonumber(value), clock -- "inactive" -> nil (released)
    -- Switch modes only on a real reading: a binding without the squeeze action reports it
    -- inactive forever, and grab mode would then leave a helm nothing can ever grab.
    if not grip.seen and grip.value[side] ~= nil then
        grip.seen = true
        log("native grip squeeze stream connected; helm uses grab-to-engage")
    end
end)
-- Hysteresis: grab at boat_grab_enter, let go below boat_grab_release. A stale (>0.5 s) or
-- inactive grip counts as released so a dead stream can never hold a control.
function grip.is_held(side)
    local v, at = grip.value[side], grip.at[side]
    local fresh = v ~= nil and at ~= nil and clock - at <= 0.5
    local held = fresh and (grip.held[side] and v > cfg.boat_grab_release or v >= cfg.boat_grab_enter)
    grip.held[side] = held
    return held
end

local function native_poses_valid(required_sides)
    if not native_pose_source_seen then return true end -- plugin unavailable; use UEVR's validated positions
    for _, side in ipairs(required_sides) do
        local received = native_pose_received_at[side]
        if native_pose_valid[side] ~= true or received == nil or clock - received > 0.5 then return false end
    end
    return true
end
local function native_boat_poses_valid() return native_poses_valid({ "L", "R" }) end
local function num(v, lo, hi, d) return (type(v) == "number" and v == v and v >= lo and v <= hi) and v or d end
local function read_cfg()
    local chunk = loadfile(TUNING_FILE, "t", {})
    local ok, u = false, nil
    if chunk then ok, u = pcall(chunk) end
    local g = (ok and type(u) == "table" and type(u.gestures) == "table") and u.gestures or {}
    local off = type(g.crank_offset) == "table" and g.crank_offset or {}
    local d = DEFAULTS
    return {
        enabled = g.enabled ~= false,
        reticle = g.reticle ~= false,
        hide_game_dot = g.hide_game_dot ~= false,
        crank_offset = { x = num(off.x, -0.5, 0.5, d.crank_offset.x), y = num(off.y, -0.5, 0.5, d.crank_offset.y), z = num(off.z, -0.5, 0.5, d.crank_offset.z) },
        crank_r_min = num(g.crank_r_min, 0, 0.5, d.crank_r_min), crank_r_max = num(g.crank_r_max, 0.01, 1, d.crank_r_max),
        crank_radius_hysteresis_m = num(g.crank_radius_hysteresis_m, 0, 0.1, d.crank_radius_hysteresis_m),
        crank_min_deg_s = num(g.crank_min_deg_s, 0, 2000, d.crank_min_deg_s), crank_step_deg = num(g.crank_step_deg, 10, 360, d.crank_step_deg),
        swing_min_m_s = num(g.swing_min_m_s, 0.5, 10, d.swing_min_m_s), swing_frames = num(g.swing_frames, 1, 30, d.swing_frames),
        swing_cooldown_s = num(g.swing_cooldown_s, 0, 5, d.swing_cooldown_s),
        tap_hold = num(g.tap_hold, 0.01, 0.5, d.tap_hold), tap_gap = num(g.tap_gap, 0.01, 0.5, d.tap_gap),
        guard_enabled = g.guard_enabled ~= false,
        guard_enter_z = num(g.guard_enter_z, -1, -0.1, d.guard_enter_z),
        guard_exit_z = num(g.guard_exit_z, -1, -0.1, d.guard_exit_z),
        guard_front_z = num(g.guard_front_z, -0.5, 0.5, d.guard_front_z),
        guard_min_y = num(g.guard_min_y, -1.5, 0, d.guard_min_y),
        guard_max_y = num(g.guard_max_y, -0.5, 0.5, d.guard_max_y),
        guard_max_x = num(g.guard_max_x, 0.1, 1.5, d.guard_max_x),
        fishing_fight_deadzone_m = num(g.fishing_fight_deadzone_m, 0.02, 0.3, d.fishing_fight_deadzone_m),
        fishing_fight_range_m = num(g.fishing_fight_range_m, 0.08, 0.8, d.fishing_fight_range_m),
        fishing_cast_ear_side_m = num(g.fishing_cast_ear_side_m, 0.05, 0.5, d.fishing_cast_ear_side_m),
        fishing_cast_release_forward_m = num(g.fishing_cast_release_forward_m, 0.08, 0.7, d.fishing_cast_release_forward_m),
        fishing_cast_load_confirm_s = num(g.fishing_cast_load_confirm_s, 0.05, 0.5, d.fishing_cast_load_confirm_s),
        fishing_hook_set_rise_m = num(g.fishing_hook_set_rise_m, 0.03, 0.25, d.fishing_hook_set_rise_m),
        craft_cursor_span_m = num(g.craft_cursor_span_m, 0.1, 1.5, d.craft_cursor_span_m),
        boat_steer_range_m = num(g.boat_steer_range_m, 0.05, 0.8, d.boat_steer_range_m),
        boat_steer_deadzone_m = num(g.boat_steer_deadzone_m, 0, 0.1, d.boat_steer_deadzone_m),
        boat_steer_curve = num(g.boat_steer_curve, 0.75, 2.5, d.boat_steer_curve),
        boat_steer_smoothing_s = num(g.boat_steer_smoothing_s, 0, 0.5, d.boat_steer_smoothing_s),
        boat_steer_drop_enter_m = num(g.boat_steer_drop_enter_m, 0, 0.15, d.boat_steer_drop_enter_m),
        boat_steer_drop_exit_m = num(g.boat_steer_drop_exit_m, 0, 0.15, d.boat_steer_drop_exit_m),
        boat_throttle_enter_m = num(g.boat_throttle_enter_m, 0.04, 0.4, d.boat_throttle_enter_m),
        boat_throttle_release_m = num(g.boat_throttle_release_m, 0.01, 0.15, d.boat_throttle_release_m),
        boat_throttle_turnaround_s = num(g.boat_throttle_turnaround_s, 0, 1.5, d.boat_throttle_turnaround_s),
        boat_throttle_min_forward = num(g.boat_throttle_min_forward, 0, 0.6, d.boat_throttle_min_forward),
        boat_grab_enter = num(g.boat_grab_enter, 0.2, 0.95, d.boat_grab_enter),
        boat_grab_release = num(g.boat_grab_release, 0.05, 0.9, d.boat_grab_release),
        boat_throttle_reverse_enter_m = num(g.boat_throttle_reverse_enter_m, 0.08, 0.4, d.boat_throttle_reverse_enter_m),
        boat_throttle_full_m = num(g.boat_throttle_full_m, 0.12, 0.8, d.boat_throttle_full_m),
        aim_method = num(u.aim_method, 0, 5, d.aim_method),
    }
end

local crank, swing, tapper
local function rebuild()
    crank = gestures.crank({ r_min = cfg.crank_r_min, r_max = cfg.crank_r_max,
        radius_hysteresis_m = cfg.crank_radius_hysteresis_m,
        min_deg_s = cfg.crank_min_deg_s, step_deg = cfg.crank_step_deg })
    swing = gestures.swing({ min_m_s = cfg.swing_min_m_s, frames = cfg.swing_frames, cooldown_s = cfg.swing_cooldown_s })
    tapper = gestures.tapper({ hold = cfg.tap_hold, gap = cfg.tap_gap })
end
rebuild()

local function refresh_cfg()
    if clock - last_cfg < 1.0 then return end
    last_cfg = clock
    local ok, c = pcall(read_cfg)
    if not ok then return end
    local changed = false
    for k, v in pairs(c) do if type(v) ~= "table" and cfg[k] ~= v then changed = true end end
    cfg = c
    if changed then rebuild() end
end

-- Raw SteamVR pose (metres, quaternion). Rotate a local vector by the pose's rotation.
local function raw_pose(index)
    local p, q = UEVR_Vector3f.new(), UEVR_Quaternionf.new()
    uevr.params.vr.get_pose(index, p, q)
    return { X = p.x, Y = p.y, Z = p.z }, { x = q.x, y = q.y, z = q.z, w = q.w }
end
local function finite_number(v)
    return type(v) == "number" and v == v and v > -math.huge and v < math.huge
end
local function validated_pose(index_getter)
    local ok, p, q = pcall(function()
        local index = index_getter()
        local pos, rot = UEVR_Vector3f.new(), UEVR_Quaternionf.new()
        uevr.params.vr.get_pose(index, pos, rot)
        return { X = pos.x, Y = pos.y, Z = pos.z }, { x = rot.x, y = rot.y, z = rot.z, w = rot.w }
    end)
    if not ok or p == nil or q == nil then return nil, nil, "pose read failed" end
    local qn = q.x * q.x + q.y * q.y + q.z * q.z + q.w * q.w
    if not (finite_number(p.X) and finite_number(p.Y) and finite_number(p.Z)
        and finite_number(q.x) and finite_number(q.y) and finite_number(q.z) and finite_number(q.w)
        and finite_number(qn) and qn > 0.5 and qn < 1.5
        and math.abs(p.X) < 10 and math.abs(p.Y) < 10 and math.abs(p.Z) < 10) then
        return nil, nil, "pose values out of range"
    end
    local inv_qn = 1 / math.sqrt(qn)
    q.x, q.y, q.z, q.w = q.x * inv_qn, q.y * inv_qn, q.z * inv_qn, q.w * inv_qn
    return p, q
end
local function validated_hmd_pose()
    local h, q, err = validated_pose(uevr.params.vr.get_hmd_index)
    -- A zero identity pose can follow HMD tracking loss while controller samples remain
    -- frozen-but-finite. Fail closed for every gesture that uses an HMD-relative frame.
    if h ~= nil and math.abs(h.X) < 0.05 and math.abs(h.Y) < 0.05 and math.abs(h.Z) < 0.05 then
        return nil, nil, "HMD pose at tracking origin"
    end
    return h, q, err
end
local function rotate(q, v)   -- v' = q v q*
    local x, y, z, w = q.x, q.y, q.z, q.w
    local tx, ty, tz = 2 * (y * v.Z - z * v.Y), 2 * (z * v.X - x * v.Z), 2 * (x * v.Y - y * v.X)
    return { X = v.X + w * tx + (y * tz - z * ty), Y = v.Y + w * ty + (z * tx - x * tz), Z = v.Z + w * tz + (x * ty - y * tx) }
end
-- Shared vector helpers for tracking-space deltas and projections. Keep these local to M3:
-- M2's helpers are file-local and are not visible from this independently loaded Lua script.
local function vsub(a, b) return { X = a.X - b.X, Y = a.Y - b.Y, Z = a.Z - b.Z } end
local function vdot(a, b) return a.X * b.X + a.Y * b.Y + a.Z * b.Z end
-- Heading of a tracking-space rotation about +Y (OpenVR: Y up, -Z forward), taken from the
-- rotated forward axis so head pitch and roll cannot leak into it. Equal to the old
-- atan2(2(wy+xz), 1-2(y^2+z^2)) only when level; looking 70 deg down at 45 deg yaw that read 19 deg.
local function head_yaw(q)
    return math.atan(2 * (q.x * q.z + q.w * q.y), 1 - 2 * (q.x * q.x + q.y * q.y))
end

-- Which tool is in hand: the game attaches it to CharacterMesh0 at HookSimple / KnifeSocket; with
-- items_follow_hands it sits one level down, on the VR arms' Body (itself a child of the mesh).
-- Knife and sickle share KnifeSocket; the runtime component class distinguishes them so the
-- block gesture only runs with the sickle, which is the only one with GA_Sickle_Block.
local TOOL_BY_SOCKET = { HookSimple = "hookgun", Harpoon_Socket = "harpoon", KnifeSocket = "melee" }
local function name_str(n)
    if type(n) == "string" then return n end
    local ok, s = pcall(function() return n:to_string() end)
    return ok and s or tostring(n)
end
local function find_tool(mesh)
    local function scan(comp, depth)
        for _, c in ipairs(comp.AttachChildren or {}) do
            local ok, socket = pcall(function() return name_str(c:GetAttachSocketName()) end)
            local kind = ok and TOOL_BY_SOCKET[socket]
            if kind then
                if kind == "melee" then
                    local ok_full, full = pcall(function() return c:get_full_name() end)
                    if ok_full and type(full) == "string" and full:find("BP_Sickle_Equipment_C", 1, true) then
                        kind = "sickle"
                    end
                end
                return kind, c
            end
            if depth < 2 then
                local k2, c2 = scan(c, depth + 1)
                if k2 then return k2, c2 end
            end
        end
        return nil
    end
    return scan(mesh, 1)
end

local tool, tool_comp, hook_out = nil, nil, false
local pawn_id, tool_id, input_active, active_mode = nil, nil, false, nil
local last_hook_diag = -math.huge
local tapper_trigger_down = false
local ui_finger_curls, ui_finger_received_at = {}, {}
local ui_poke_start_hand, ui_poke_start_time, ui_poke_start_forward, ui_poke_origin, ui_poke_forward
local ui_poke_armed = true
local ui_click_serial, ui_click_pending = 0, nil
local ui_scan = {}
-- Read-only timing (lib/perf.lua). It lives in ui_scan because this file is near Lua's local limit.
ui_scan.perf = load_module("perf").new(log)
-- Fingertip targeting (lib/fingeraim.lua); in ui_scan for the same local-limit reason.
ui_scan.fingeraim = load_module("fingeraim")
ui_scan.finger = { comp = nil, side = nil }
-- Sluice panel head aim (lib/panelaim.lua): eye pose from the stereo callback, X edge from xinput.
ui_scan.panelaim = load_module("panelaim")
ui_scan.poke = load_module("poke")
ui_scan.panel = { edge = ui_scan.panelaim.edge(), pick = nil, x_down = false, eye_pos = nil, eye_rot = nil,
    finger_pick = nil, finger_side = nil, shown = nil }
-- Click a panel part through its own *_Clicked behind IA_PanelElementClick's guard. how = "X" or
-- "poke" (log text). Returns ok, err; refusals are logged here and return false, nil.
function ui_scan.panel_click(vt, part, how)
    local pa = ui_scan.panelaim
    local fn_name = part and pa.click_function(part)
    if vt == nil or fn_name == nil then log("sluice " .. how .. ": no part aimed"); return false, nil end
    local wheel, anim -- stay nil (fail closed) when unreadable
    pcall(function() wheel = vt.bWheelRotating end)
    pcall(function() anim = vt.bInteractionAnimationPlaying end)
    if not pa.can_click(wheel, anim) then
        log("sluice " .. how .. " on " .. part .. " ignored: wheel=" .. tostring(wheel) .. " anim=" .. tostring(anim))
        return false, nil
    end
    local ok, err = pcall(function() vt[fn_name](vt) end)
    log("sluice " .. how .. " -> " .. fn_name .. (ok and " ok" or (" FAILED: " .. tostring(err))))
    return ok, (not ok) and tostring(err) or nil
end
-- Diag (2026-12-03): the visible VR arms (m2's BP_VRArms) finger ray, hand bone -> index_01,
-- to compare with the controller-pose ray. Cached; re-found when the actor goes stale.
local ARMS_CLASS = "BlueprintGeneratedClass /Game/DreadmoorVR/BP_VRArms.BP_VRArms_C"
function ui_scan.arms_body()
    local st = ui_scan.panel
    if st.arms_body ~= nil then
        local ok = pcall(function() return st.arms_body:GetSocketLocation("hand_l") end)
        if ok then return st.arms_body end
        st.arms_body = nil
    end
    if clock - (st.arms_looked_at or -10) < 2 then return nil end
    st.arms_looked_at = clock
    pcall(function()
        local cls = uevr.api:find_uobject(ARMS_CLASS)
        for _, a in ipairs(cls and cls:get_objects_matching(false) or {}) do
            if not a:get_full_name():find("Default__") and a.Body ~= nil then
                st.arms_body, st.arms_actor = a.Body, a; return
            end
        end
    end)
    return st.arms_body
end
function ui_scan.bone_ray(side)
    local body = ui_scan.arms_body()
    if body == nil then return nil end
    local sfx = side == "L" and "_l" or "_r"
    local ok, h, i = pcall(function()
        return body:GetSocketLocation("hand" .. sfx), body:GetSocketLocation("index_01" .. sfx)
    end)
    if not ok or h == nil or i == nil then return nil end
    local dx, dy, dz = i.X - h.X, i.Y - h.Y, i.Z - h.Z
    local len = math.sqrt(dx * dx + dy * dy + dz * dz)
    if len < 1e-3 then return nil end
    return { X = i.X, Y = i.Y, Z = i.Z }, { X = dx / len, Y = dy / len, Z = dz / len }
end
-- Diag (2026-12-03): UEVR's own hand transform. UObjectHook attaches the arms actor's
-- Left/RightHandTarget to the controllers (m2_arms), so its world pose is where the hand renders.
-- Which local axis points along the finger is unknown (wrist-fit offsets), so return all three.
function ui_scan.target_axes(side)
    if ui_scan.arms_body() == nil then return nil end
    local a = ui_scan.panel.arms_actor
    local ok, o, f, r, u = pcall(function()
        local t = side == "L" and a.LeftHandTarget or a.RightHandTarget
        return t:K2_GetComponentLocation(), t:GetForwardVector(), t:GetRightVector(), t:GetUpVector()
    end)
    if not ok or o == nil or f == nil or r == nil or u == nil then return nil end
    local function v(x) return { X = x.X, Y = x.Y, Z = x.Z } end
    return v(o), { X = v(f), Y = v(r), Z = v(u) }
end
-- The pointing hand's index ray against the parts. The panel camera (PCM) carries no head
-- rotation in panel view, so the rendered eye pose stands in for the HMD in fingeraim.to_world.
function ui_scan.panel_finger(parts)
    local st, fa, vr = ui_scan.panel, ui_scan.fingeraim, uevr.params.vr
    local log_now = clock - (st.ray_logged_at or -1) >= 0.5
    if log_now then st.ray_logged_at = clock end
    local best, best_side
    -- Diag (2026-12-03): the lever is to be grabbed and pulled, not poked. Log where each hand
    -- target sits relative to each part (cm, world), pointing or not, to size the grab reach and
    -- see the pull direction.
    if log_now then
        for _, side in ipairs({ "L", "R" }) do
            local to = ui_scan.target_axes(side)
            if to ~= nil then
                local s = "sluice hand " .. side .. ":"
                for _, p in ipairs(parts) do
                    if p.loc ~= nil then
                        local dx, dy, dz = to.X - p.loc.X, to.Y - p.loc.Y, to.Z - p.loc.Z
                        s = s .. string.format(" %s=%.0fcm(%.0f,%.0f,%.0f)", p.name,
                            math.sqrt(dx * dx + dy * dy + dz * dz), dx, dy, dz)
                    end
                end
                log(s)
            end
        end
    end
    for _, side in ipairs({ "L", "R" }) do
        local curls, received = ui_finger_curls[side], ui_finger_received_at[side]
        if received ~= nil and clock - received <= 0.20 and fa.pointing(curls) then
            local hand_p, hand_q = validated_pose(side == "L" and vr.get_left_controller_index
                or vr.get_right_controller_index)
            local hmd_p, hmd_q = validated_hmd_pose()
            local origin, dir = fa.to_world(st.eye_pos, st.eye_rot, hmd_p, hmd_q, hand_p, hand_q)
            if origin ~= nil then
                -- Diag (2026-12-03): the finger ray rarely lands inside the cone; log both hands, 2 Hz.
                if log_now then
                    log("sluice finger ray " .. side .. ": " .. ui_scan.panelaim.describe_ray(origin, dir, parts, st.eye_pos)
                        .. string.format(" eye_rot=%.1f,%.1f", st.eye_rot.Pitch, st.eye_rot.Yaw))
                    local bo, bd = ui_scan.bone_ray(side)
                    log("sluice bone ray " .. side .. ": " .. ui_scan.panelaim.describe_ray(bo, bd, parts, st.eye_pos))
                    local to, tax = ui_scan.target_axes(side)
                    if to == nil then log("sluice target ray " .. side .. ": no target")
                    else
                        for _, k in ipairs({ "X", "Y", "Z" }) do
                            local d = tax[k]
                            for _, s in ipairs({ 1, -1 }) do
                                log("sluice target ray " .. side .. " " .. (s > 0 and "+" or "-") .. k .. ": "
                                    .. ui_scan.panelaim.describe_ray(to, { X = s * d.X, Y = s * d.Y, Z = s * d.Z }, parts, st.eye_pos))
                            end
                        end
                    end
                end
                if best_side == nil then
                    best = ui_scan.panelaim.pick_ray(origin, dir, parts, st.finger_side == side and st.finger_pick or nil)
                    best_side = side
                end
            end
        end
    end
    return best, best_side
end
-- Each tick in panel view: highlight the looked-at part (SetRenderCustomDepth, PrimitiveComponent.h
-- :2008, which PP_Outliner draws) and, on X's rising edge, call the panel's own ArrowBack_Clicked /
-- ArrowForward_Clicked / Switch_Clicked (BlueprintCallable, no params) behind the same guard as
-- IA_PanelElementClick. HighlightedObject is left alone: the game only clears what it set.
-- vt == nil clears our highlight.
function ui_scan.step_panel(vt)
    local st, pa = ui_scan.panel, ui_scan.panelaim
    local parts = {}
    if vt ~= nil then
        -- The 12-03 log never head-picked ArrowForward: its pivot may sit far from the visible
        -- arrow. Aim at the bounds centre instead (KismetSystemLibrary.h:1730 GetComponentBounds,
        -- BlueprintPure; UEVR fills out-params passed as tables into t.result, ScriptUtility.cpp:744).
        if st.ksl == nil then
            pcall(function()
                st.ksl = uevr.api:find_uobject("Class /Script/Engine.KismetSystemLibrary"):get_class_default_object()
            end)
        end
        local log_now = st.bounds_logged_for ~= vt
        st.bounds_logged_for = vt
        for _, name in ipairs(pa.PARTS) do
            local ok, loc = pcall(function()
                local l = vt[name]:K2_GetComponentLocation()
                return { X = l.X or l.x, Y = l.Y or l.y, Z = l.Z or l.z }
            end)
            local okb, centre = pcall(function()
                local o, e, r = {}, {}, {}
                st.ksl:GetComponentBounds(vt[name], o, e, r)
                local c = o.result
                return { X = c.X or c.x, Y = c.Y or c.y, Z = c.Z or c.z }
            end)
            if log_now then
                log(string.format("sluice part %s pivot=%s bounds=%s%s", name,
                    ok and string.format("(%.0f,%.0f,%.0f)", loc.X, loc.Y, loc.Z) or "?",
                    okb and string.format("(%.0f,%.0f,%.0f)", centre.X, centre.Y, centre.Z) or ("err " .. tostring(centre)),
                    (ok and okb) and string.format(" apart=%.1fcm", math.sqrt((loc.X - centre.X) ^ 2
                        + (loc.Y - centre.Y) ^ 2 + (loc.Z - centre.Z) ^ 2)) or ""))
            end
            if okb then loc, ok = centre, true end
            parts[#parts + 1] = { name = name, loc = ok and loc or nil }
        end
    end
    -- Head (HMD) selection is off (Bob 12-03): the finger alone picks, so the two do not fight.
    -- pa.pick stays in panelaim for a later toggle.
    local pick = nil
    local fpick, fside = nil, nil
    if vt ~= nil then fpick, fside = ui_scan.panel_finger(parts) end
    if fpick ~= nil then st.last_finger_pick, st.last_finger_pick_at = fpick, clock end
    if fpick ~= st.finger_pick or fside ~= st.finger_side then
        log("sluice finger aim: " .. tostring(fpick) .. (fside and (" " .. fside) or ""))
        st.finger_pick, st.finger_side = fpick, fside
    end
    -- A pointing finger owns the outline; otherwise the head does.
    local shown = fpick or pick
    if shown ~= st.shown then
        if st.shown ~= nil and st.actor ~= nil then
            local prev = st.shown
            pcall(function() st.actor[prev]:SetRenderCustomDepth(false) end)
        end
        st.shown = shown
    end
    if vt == nil then st.edge:press(false); st.x_down = false; return end
    -- Re-assert every tick: ClearHighliths turns all three off after a click.
    if shown ~= nil then pcall(function() vt[shown]:SetRenderCustomDepth(true) end) end
    if st.edge:press(st.x_down) then ui_scan.panel_click(vt, shown, "X") end
end
-- find_uobject on a widget class that is not loaded walks the whole object table: Run A
-- (2026-12-01) measured 23 ms per miss, Run B 117 ms (98% of its 263 stalls). A widget can only
-- be open while an instance of its class is live, so classes are never looked up by name: they
-- are learned from live widgets. While a wanted class is unknown, one
-- GetAllWidgetsOfClass(UserWidget) runs at most every DISCOVER_S and each instance's class full
-- name is matched against the wanted names. A learned class is kept while UObjectHook::exists
-- says it is still live (ScriptContext.cpp:992); an unloaded one is learned again.
ui_scan.classes, ui_scan.discover_at, ui_scan.DISCOVER_S = {}, -math.huge, 0.5
ui_scan.discover = ui_scan.perf:wrap("discover", function(wbl, pawn)
    local base = uevr.api:find_uobject("Class /Script/UMG.UserWidget")
    if base == nil then return end
    local found = {}
    wbl:get_class_default_object():GetAllWidgetsOfClass(pawn, found, base, false)
    for _, widget in ipairs(found) do
        local ok, cls = pcall(function() return widget:get_class() end)
        local ok_name, full = false, nil
        if ok and cls ~= nil then ok_name, full = pcall(function() return cls:get_full_name() end) end
        local c = ok_name and ui_scan.classes[full] or nil
        if c ~= nil and c.cls == nil then c.cls = cls end
    end
end)
ui_scan.find_class = function(name)
    local c = ui_scan.classes[name]
    if c == nil then c = {}; ui_scan.classes[name] = c end
    if c.cls ~= nil then
        local ok, live = pcall(UEVR_UObjectHook.exists, c.cls)
        if ok and live then return c.cls end
        c.cls = nil -- unloaded (level change): learn it again from live widgets
    end
    if clock - ui_scan.discover_at < ui_scan.DISCOVER_S then return nil end
    ui_scan.discover_at = clock
    local wbl, pawn = ui_scan.find_wbl(), uevr.api:get_local_pawn(0)
    if wbl ~= nil and pawn ~= nil then ui_scan.discover(wbl, pawn) end
    return c.cls
end
ui_scan.find_wbl = ui_scan.perf:wrap("find_wbl", function() return uevr.api:find_uobject("Class /Script/UMG.WidgetBlueprintLibrary") end)
ui_scan.get_widgets = ui_scan.perf:wrap("get_widgets", function(wbl, pawn, found, cls)
    wbl:get_class_default_object():GetAllWidgetsOfClass(pawn, found, cls, false)
end)
local water_pump_ui_active, lockpick_ui_active, interact_qte_ui_active = false, false, false
local ui_gesture_active = false
local ui_scan_error_last_log = -math.huge
local ui_qte_interact_until = 0
local world_interact_target, world_interact_target_since = nil, nil
local world_interact_api_warned = false
local lockpick_controls_active, lockpick_axis, lockpick_interact_held = false, 0, false
local lockpick_reference_inv, lockpick_reference_pos, lockpick_neutral_x
local lockpick_axis_filtered, lockpick_last_update = 0, nil
local water_pump_reference_inv, water_pump_reference_pos
local harpoon_aiming, harpoon_fire_until, harpoon_fire_armed = false, 0, true
local harpoon_point_since = nil
local function reset_ui_poke()
    ui_poke_start_hand, ui_poke_start_time, ui_poke_start_forward = nil, nil, nil
    ui_poke_origin, ui_poke_forward = nil, nil
    ui_poke_armed = true
end

local guarding, guard_since, guard_release_until = false, nil, -math.huge

-- One owner for UEVR's aim method while M3 runs walking mode and the gesture UIs. The HMD owns
-- the view (1). Right-hand aim (cfg.aim_method) only while an aimed tool is out and no UI or
-- guard needs the hand: UEVR's controller aim turns the whole view by the controller's flattened
-- yaw (UEVR IXRTrackingSystemHook.cpp:1965), so wrist curls and twists moved the camera.
-- Reads the live value each tick because M2's mode transitions also write it.
-- docs/research/2026-12-01-camera-vs-hand-aim.md
-- State lives in ui_scan: this file is at Lua's 200-local limit.
ui_scan.AIMED_TOOLS, ui_scan.aim_error_logged, ui_scan.aim_written = { hookgun = true, harpoon = true }, false, nil
local function wanted_aim(ui_active)
    -- Sluice panel: its camera ignores control rotation, so head aim's control-rotation
    -- compensation cancelled head yaw there (diag_sluice 2026-12-03). Game aim (0) in that view only.
    if ui_scan.panel_view then return 0 end
    if ui_active or guarding or not ui_scan.AIMED_TOOLS[tool] then return 1 end
    return math.floor(cfg.aim_method)
end
local function apply_aim(want)
    local vr = uevr.params.vr
    local ok, wrote = pcall(function()
        -- An unreadable value falls back to our last write, so it cannot rewrite every tick.
        local current = tonumber(vr:get_mod_value("VR_AimMethod")) or ui_scan.aim_written
        if current == want then return false end
        vr.set_mod_value("VR_AimMethod", string.format("%d", want))
        ui_scan.aim_written = want
        return true
    end)
    if not ok then
        if not ui_scan.aim_error_logged then ui_scan.aim_error_logged = true; log("aim method FAILED: " .. tostring(wrote)) end
        return
    end
    ui_scan.aim_error_logged = false
    if wrote then
        log(want == 1 and "aim method: head (HMD owns the view)"
            or string.format("aim method: %d for %s (hand aims the tool)", want, tostring(tool)))
    end
end
local fishing_reeling = false
local fishing_cast_held, fishing_cast_armed, fishing_cast_load_since = false, true, nil
local fishing_bite_qte_active, fishing_bite_start_y, fishing_bite_start_time = false, nil, nil
local fishing_bite_fired = false
local fishing_hook_set_until = 0
local fishing_fish_id, fishing_neutral_x, fishing_neutral_y = nil, nil, nil
local fishing_reference_pos, fishing_reference_inv = nil, nil
local fishing_qte_tag, fishing_qte_neutral_x, fishing_qte_neutral_y = nil, nil, nil
local fishing_camera_qte_tag
local fishing_axis_x, fishing_axis_y = 0, 0
local fishing_last_pose_sample
-- Boat controls are driven by hand travel from a neutral pose captured on entering the boat.
-- IA_BoatMove consumes X for wheel steering and Y as three throttle detents (reverse/neutral/fwd).
local boat_axis_x, boat_axis_y = 0, 0
local boat_neutral_lx, boat_neutral_ly, boat_neutral_ry, boat_neutral_rz
-- Throttle uses a room-tracking hand anchor and a yaw-only forward/back axis locked at neutral.
-- Vertical hand travel and head pitch/roll are excluded from throttle magnitude and sign.
local boat_throttle_neutral_hand
local boat_reference_inv, boat_reference_pos, boat_camera_state
local boat_calibration_yaw
local boat_throttle = nil
local boat_throttle_last_direction = 0
local boat_calibration_started, boat_stable_since, boat_calibration_sample
local boat_home_pose_notified = false
local boat_throttle_candidate, boat_throttle_candidate_since
local boat_last_motion_sample
local boat_neutral_check_since, boat_neutral_check_notified
local boat_steer_filtered, boat_steer_last_update = 0, nil
local boat_steer_detent = 0
-- Turnaround timing and wheel-feel flags share one table: the chunk is near Lua's 200-local cap.
local boat_feel = { neutral_since = nil, at_lock = false, steering = false }
local boat_steer_arc_active = false
local boat_controls_active = false
local boat_pose_error_last_log = -math.huge
local boat_gesture_error_last_log = -math.huge
local boat_calibration_log_last = -math.huge
local boat_cosmetic_error_last_log = -math.huge
local fishing_pose_error_last_log = -math.huge
local fishing_gesture_error_last_log = -math.huge
local boat_anchor_retry_ticks, boat_anchor_attempt = 0, 0
local boat_anchors_logged = false
local boat_pose_sample_ticks = 0
local boat_camera_look_suppressed = false
local last_log = 0
local function identity(obj)
    if obj == nil then return nil end
    local ok, a = pcall(function() return obj:get_address() end)
    return ok and a or tostring(obj)
end

-- BP_HookGunEquipment's dump names the static mesh component Hook_GEN_VARIABLE, but neither its
-- short name nor generated property is reflected on the live actor. Find the named component under
-- the actor root instead of depending on a Blueprint field alias.
local function hook_mesh(gun) return gameapi.hook_component(gun) end
local function hook_is_out()
    if tool ~= "hookgun" or tool_comp == nil then return false, "hook gun unavailable" end
    local ok_owner, gun = pcall(function() return tool_comp:GetOwner() end)
    if not ok_owner or gun == nil then return false, "owner unavailable" end
    local ok_hook, hook = pcall(function() return hook_mesh(gun) end)
    if not ok_hook or hook == nil then return false, "Hook component unresolved" end
    local ok_visible, visible = pcall(function() return hook:IsVisible() end)
    if not ok_visible then return false, "Hook visibility read failed" end
    return not visible, visible and "Hook visible" or "Hook hidden"
end

-- Hook gun reticle: a small glowing sphere on the point the hook will fly to. Same trace as the
-- game (GA_HookGun.CalculateLaunchTransform): from the camera, along the camera rotation, for
-- GA_HookGun's TraceLength, Visibility channel, ignoring the player. Shown while the gun is in
-- hand and the hook is home. Calls (UE 5.6): PlayerController.PlayerCameraManager
-- PlayerController.h:285, GetCameraLocation/Rotation PlayerCameraManager.h:706/702,
-- LineTraceSingle KismetSystemLibrary.h:1243 (OutHit via StructObject, UEVR ScriptUtility.cpp:720),
-- StaticMeshActor.StaticMeshComponent StaticMeshActor.h:29, SetStaticMesh StaticMeshComponent.h:426,
-- SetMaterial / SetCollisionEnabled / SetCastShadow PrimitiveComponent.h:1516/1942/1881,
-- SetWorldScale3D SceneComponent.h:565, K2_SetActorLocation Actor.h:1575.
local GA_HOOKGUN = "BlueprintGeneratedClass /Game/Dreadmoor/Core/Features/Hook/GAS/GA_HookGun.GA_HookGun_C"
local SPHERE = "StaticMesh /Engine/BasicShapes/Sphere.Sphere"
local GLOW = "Material /Engine/EngineMaterials/EmissiveMeshMaterial.EmissiveMeshMaterial"
local FALLBACK_TRACE_LENGTH = 5000
local dot = { actor = nil, comp = nil, shown = false, failed = false, trace_length = nil, hit = nil, ksl = nil }

local function dot_setup(pawn)
    if dot.actor ~= nil or dot.failed then return dot.actor ~= nil end
    local cls = uevr.api:find_uobject("Class /Script/Engine.StaticMeshActor")
    local mesh = uevr.api:find_uobject(SPHERE)
    local mat = uevr.api:find_uobject(GLOW)
    local hit_struct = uevr.api:find_uobject("ScriptStruct /Script/Engine.HitResult")
    local ksl_cls = uevr.api:find_uobject("Class /Script/Engine.KismetSystemLibrary")
    if not (cls and mesh and hit_struct and ksl_cls) then
        dot.failed = true
        log(string.format("reticle off: missing %s%s%s%s", cls and "" or "StaticMeshActor ", mesh and "" or "Sphere ",
            hit_struct and "" or "HitResult ", ksl_cls and "" or "KismetSystemLibrary"))
        return false
    end
    local a = armsloader.spawn(cls, pawn:GetTransform())
    if a == nil then dot.failed = true; log("reticle off: spawn failed"); return false end
    local c = a.StaticMeshComponent
    c:SetStaticMesh(mesh)
    if mat then c:SetMaterial(0, mat) else log("reticle: glow material not loaded, using the sphere's own") end
    c:SetCollisionEnabled(0)    -- ECollisionEnabled::NoCollision
    c:SetCastShadow(false)
    a:SetActorHiddenInGame(true)
    dot.actor, dot.comp, dot.hit, dot.ksl = a, c, StructObject.new(hit_struct), ksl_cls:get_class_default_object()
    local ga = uevr.api:find_uobject(GA_HOOKGUN)
    local cdo = ga and ga:get_class_default_object()
    local len = cdo and cdo.TraceLength
    dot.trace_length = (type(len) == "number" and len > 0) and len or FALLBACK_TRACE_LENGTH
    log(string.format("reticle ready (TraceLength %.0f%s)", dot.trace_length, (type(len) == "number" and len > 0) and "" or ", fallback"))
    return true
end

-- The game's own 2D crosshair (WBP_Cross: a Dot image plus hook-state icons, bp WBP_Cross L0582..
-- L0632) points where the head looks, so it is faded out while our dot is up and restored after.
-- Render opacity is never touched by the game. GetAllWidgetsOfClass WidgetBlueprintLibrary.h:302
-- (array out-param into an empty table, UEVR ScriptUtility.cpp:748), SetRenderOpacity Widget.h.
local WBP_CROSS = "WidgetBlueprintGeneratedClass /Game/Dreadmoor/UI/HUD/WBP_Cross.WBP_Cross_C"
local function set_game_dot(opacity)
    pcall(function()
        local cls = uevr.api:find_uobject(WBP_CROSS)
        local wbl = uevr.api:find_uobject("Class /Script/UMG.WidgetBlueprintLibrary")
        if cls == nil or wbl == nil then return end
        local found = {}
        wbl:get_class_default_object():GetAllWidgetsOfClass(uevr.api:get_local_pawn(0), found, cls, false)
        for _, w in ipairs(found) do w:SetRenderOpacity(opacity) end
    end)
end

local game_dot_hidden = false
local function dot_show(on)
    if dot.actor ~= nil and on ~= dot.shown then
        dot.actor:SetActorHiddenInGame(not on)
        dot.shown = on
    end
    local hide = on and dot.shown and cfg.hide_game_dot
    if hide ~= game_dot_hidden then
        set_game_dot(hide and 0 or 1)
        game_dot_hidden = hide
    end
end

local function deactivate()
    reset_ui_poke()
    ui_gesture_active = false
    input_active = false
    harpoon_aiming, harpoon_fire_until, harpoon_fire_armed = false, 0, true
    harpoon_point_since = nil
    lockpick_controls_active, lockpick_axis, lockpick_interact_held = false, 0, false
    lockpick_reference_inv, lockpick_reference_pos, lockpick_neutral_x = nil, nil, nil
    lockpick_axis_filtered, lockpick_last_update = 0, nil
    water_pump_reference_inv, water_pump_reference_pos = nil, nil
    ui_qte_interact_until = 0
    world_interact_target, world_interact_target_since = nil, nil
    fishing_reeling = false
    fishing_cast_held, fishing_cast_armed, fishing_cast_load_since = false, true, nil
    fishing_bite_qte_active, fishing_bite_start_y, fishing_bite_start_time = false, nil, nil
    fishing_bite_fired = false
    fishing_hook_set_until = 0
    fishing_fish_id, fishing_neutral_x, fishing_neutral_y = nil, nil, nil
    fishing_reference_pos, fishing_reference_inv = nil, nil
    fishing_qte_tag, fishing_qte_neutral_x, fishing_qte_neutral_y = nil, nil, nil
    fishing_camera_qte_tag = nil
    fishing_axis_x, fishing_axis_y = 0, 0
    fishing_last_pose_sample = nil
    boat_axis_x, boat_axis_y = 0, 0
    boat_controls_active = false
    boat_neutral_lx, boat_neutral_ly, boat_neutral_ry, boat_neutral_rz, boat_throttle = nil, nil, nil, nil, nil
    boat_throttle_neutral_hand = nil
    boat_throttle_last_direction = 0
    boat_reference_inv, boat_reference_pos, boat_camera_state = nil, nil, nil
    boat_calibration_yaw = nil
    boat_calibration_started, boat_stable_since, boat_calibration_sample = nil, nil, nil
    boat_home_pose_notified = false
    boat_throttle_candidate, boat_throttle_candidate_since = nil, nil
    boat_last_motion_sample = nil
    boat_steer_filtered, boat_steer_last_update = 0, nil
    boat_steer_detent, boat_steer_arc_active = 0, false
    boat_neutral_check_since, boat_neutral_check_notified = nil, false
    boat_feel.neutral_since, boat_feel.at_lock, boat_feel.steering = nil, false, false
    boat_feel.lever_m, boat_feel.wheel_m, boat_feel.last_hands = 0, 0, nil
    boat_feel.l_anchor, boat_feel.r_anchor = nil, nil
    if guarding then guard_release_until = clock + 0.1 end
    guarding, guard_since = false, nil
    rebuild()
    tool, tool_comp, tool_id, hook_out = nil, nil, nil, false
    dot_show(false)
end

-- BP_CraftController traces from DeprojectMousePositionToWorld and already maps face buttons
-- to IA_Crafting_Click. Move only the cursor so its native hover/click path stays authoritative.
local function step_crafting(hold_frame)
    local pc = uevr.api:get_player_controller(0)
    local wbl = uevr.api:find_uobject("Class /Script/UMG.WidgetLayoutLibrary")
    if pc == nil or wbl == nil then return end
    local size = wbl:get_class_default_object():GetViewportSize(pc)
    if size == nil then return end
    local width, height = size.X or size.x, size.Y or size.y
    if not width or not height or width < 1 or height < 1 then return end
    local vr = uevr.params.vr
    local l = validated_pose(vr.get_left_controller_index)
    local h, hq = validated_hmd_pose()
    if l == nil or h == nil or hq == nil then return end
    local inv, origin
    if hold_frame then
        if water_pump_reference_inv == nil then
            local yaw = head_yaw(hq)
            water_pump_reference_inv = { x = 0, y = -math.sin(yaw * 0.5), z = 0, w = math.cos(yaw * 0.5) }
            water_pump_reference_pos = { X = h.X, Y = h.Y, Z = h.Z }
            log("water-pump cursor frame locked; vertical hand movement drives mouse pull")
        end
        inv, origin = water_pump_reference_inv, water_pump_reference_pos
    else
        inv, origin = { x = -hq.x, y = -hq.y, z = -hq.z, w = hq.w }, h
    end
    local rel = rotate(inv, { X = l.X - origin.X, Y = l.Y - origin.Y, Z = l.Z - origin.Z })
    -- A 40 cm hand workspace spans the viewport. Keeping this absolute to the head makes the
    -- cursor predictable when entering a bench; stock game input still performs hover and click.
    local x = math.floor(width * 0.5 + rel.X / cfg.craft_cursor_span_m * width)
    local y = math.floor(height * 0.5 - rel.Y / cfg.craft_cursor_span_m * height)
    x, y = math.max(0, math.min(width - 1, x)), math.max(0, math.min(height - 1, y))
    pc:SetMouseLocation(x, y)
end

local DAM_QTE_WIDGET = "WidgetBlueprintGeneratedClass /Game/Dreadmoor/Core/Features/QTE/QuickTap/WBP_QTE_QuickTap_Damb.WBP_QTE_QuickTap_Damb_C"
local SHIP_UPGRADE_WIDGET = "WidgetBlueprintGeneratedClass /Game/Dreadmoor/UI/Crafting/Ship/WBP_ShipUpgradesTable.WBP_ShipUpgradesTable_C"
local EXTRA_UI_WIDGETS = {
    water_pump = "WidgetBlueprintGeneratedClass /Game/Dreadmoor/Core/Features/QTE/WaterPump/WBP_QTE_WaterPump.WBP_QTE_WaterPump_C",
    lockpick = "WidgetBlueprintGeneratedClass /Game/Dreadmoor/Core/Features/QTE/Lockpicking/WBP_QTE_Lockpicking.WBP_QTE_Lockpicking_C",
    interact = "WidgetBlueprintGeneratedClass /Game/Dreadmoor/Core/Features/QTE/Interact/WBP_QTE_Interact.WBP_QTE_Interact_C",
    dam = DAM_QTE_WIDGET,
    ship = SHIP_UPGRADE_WIDGET,
}
-- Register every wanted class up front so one widget listing can learn them all at once.
for _, path in pairs(EXTRA_UI_WIDGETS) do ui_scan.classes[path] = {} end
local extra_ui_widget_cache = {}
local function is_extra_ui_widget_open(name, force_scan)
    local entry = extra_ui_widget_cache[name]
    if entry == nil then entry = { active = false, scan_ok = false, scan_at = -math.huge }; extra_ui_widget_cache[name] = entry end
    if not force_scan and clock - entry.scan_at < 0.25 then return entry.active, entry.scan_ok end
    entry.scan_at, entry.active, entry.scan_ok = clock, false, false
    local ok = pcall(function()
        local cls = ui_scan.find_class(EXTRA_UI_WIDGETS[name])
        local wbl = ui_scan.find_wbl()
        local pawn = uevr.api:get_local_pawn(0)
        if wbl == nil or pawn == nil then return end
        if cls == nil then entry.scan_ok = true; return end
        local found = {}
        ui_scan.get_widgets(wbl, pawn, found, cls)
        entry.scan_ok = true
        for _, widget in ipairs(found) do
            local visible_ok, visible = pcall(function() return widget:IsVisible() end)
            if not visible_ok then entry.scan_ok = false
            elseif visible then entry.active = true; return end
        end
    end)
    if not ok then entry.active, entry.scan_ok = false, false end
    return entry.active, entry.scan_ok
end
local function is_dam_qte_open(force_scan) return is_extra_ui_widget_open("dam", force_scan) end
local function is_ship_upgrade_ui_open(force_scan) return is_extra_ui_widget_open("ship", force_scan) end

local function is_world_ui_open_now()
    local scans = {
        function() return is_dam_qte_open(true) end,
        function() return is_ship_upgrade_ui_open(true) end,
        function() return is_extra_ui_widget_open("water_pump", true) end,
        function() return is_extra_ui_widget_open("lockpick", true) end,
        function() return is_extra_ui_widget_open("interact", true) end,
    }
    for _, scan in ipairs(scans) do
        local active, scan_ok = scan()
        if not scan_ok then return true, "scan_failed" end
        if active then return true, "open" end
    end
    return false, "closed"
end

local function clear_lockpick_controls()
    lockpick_controls_active, lockpick_axis, lockpick_interact_held = false, 0, false
    lockpick_reference_inv, lockpick_reference_pos, lockpick_neutral_x = nil, nil, nil
    lockpick_axis_filtered, lockpick_last_update = 0, nil
end

local function step_lockpick()
    lockpick_controls_active = true
    local vr = uevr.params.vr
    local hand = validated_pose(vr.get_left_controller_index)
    local head, head_q = validated_hmd_pose()
    local curls, received = ui_finger_curls.R, ui_finger_received_at.R
    local fresh = curls ~= nil and received ~= nil and clock - received <= 0.20
    local pinch = fresh and curls.thumb >= 0.55 and curls.index >= 0.60
        and curls.middle <= 0.45 and curls.ring <= 0.45 and curls.pinky <= 0.45
    if hand == nil or head == nil or head_q == nil then
        lockpick_axis, lockpick_interact_held = 0, false
        lockpick_axis_filtered, lockpick_last_update = 0, nil
        return
    end
    if lockpick_reference_inv == nil then
        local yaw = head_yaw(head_q)
        lockpick_reference_inv = { x = 0, y = -math.sin(yaw * 0.5), z = 0, w = math.cos(yaw * 0.5) }
        lockpick_reference_pos = { X = head.X, Y = head.Y, Z = head.Z }
        local rel = rotate(lockpick_reference_inv, vsub(hand, lockpick_reference_pos))
        lockpick_neutral_x = rel.X
        log("lockpick gesture frame captured; move left hand sideways to turn pick, right thumb-index pinch to rotate lock")
    end
    local rel = rotate(lockpick_reference_inv, vsub(hand, lockpick_reference_pos))
    local travel = rel.X - lockpick_neutral_x
    local deadzone, full = 0.018, 0.16
    local amount = math.abs(travel) <= deadzone and 0
        or math.min(1, (math.abs(travel) - deadzone) / (full - deadzone))
    local target = (travel < 0 and -1 or 1) * amount
    local dt = lockpick_last_update and math.max(0, clock - lockpick_last_update) or 0
    lockpick_last_update = clock
    if amount == 0 then
        lockpick_axis_filtered = 0
    elseif dt > 0 then
        local alpha = 1 - math.exp(-dt / 0.07)
        lockpick_axis_filtered = lockpick_axis_filtered + (target - lockpick_axis_filtered) * alpha
    else
        lockpick_axis_filtered = target
    end
    lockpick_axis = math.max(-1, math.min(1, lockpick_axis_filtered))
    if pinch ~= lockpick_interact_held then
        lockpick_interact_held = pinch
        log(pinch and "lockpick rotate held" or "lockpick rotate released")
        if pinch then
            pcall(function()
                local source = vr.get_right_joystick_source()
                vr.trigger_haptic_vibration(0, 0.018, 135, 0.28, source)
            end)
        end
    end
end

local function step_ui_poke(action)
    -- The sluice panel pokes with whichever hand is pointing at a part; everything else is left-hand.
    local side = action == "panel" and ui_scan.panel.finger_side or "L"
    local curls, received = ui_finger_curls[side], ui_finger_received_at[side]
    local fresh = curls ~= nil and received ~= nil and clock - received <= 0.20
    local pointing = fresh and curls.index <= 0.28 and curls.middle >= 0.55
        and curls.ring >= 0.55 and curls.pinky >= 0.55
    local vr = uevr.params.vr
    local hand, q = validated_pose(side == "R" and vr.get_right_controller_index or vr.get_left_controller_index)
    if hand == nil then
        reset_ui_poke()
        return
    elseif not pointing then
        ui_poke_start_hand, ui_poke_start_time, ui_poke_start_forward = nil, nil, nil
        ui_poke_armed, ui_poke_origin, ui_poke_forward = true, nil, nil
        return
    end
    local world_target_key = nil
    if action == "world_interact" then
        local target = ui_scan.finger.comp or gameapi.current_interactable(gameapi.local_pawn())
        world_target_key = gameapi.object_key(target)
        if world_target_key == nil then
            world_interact_target, world_interact_target_since = nil, nil
        elseif world_interact_target ~= world_target_key then
            world_interact_target, world_interact_target_since = world_target_key, clock
        end
    end
    local forward = rotate(q, { X = 0, Y = 0, Z = -1 })
    if not ui_poke_armed and ui_poke_origin ~= nil and ui_poke_forward ~= nil then
        local retracted = vdot(vsub(hand, ui_poke_origin), ui_poke_forward)
        if retracted <= -0.035 then
            ui_poke_armed, ui_poke_origin, ui_poke_forward = true, nil, nil
            ui_poke_start_hand, ui_poke_start_time, ui_poke_start_forward = hand, clock, forward
        end
    end
    if ui_poke_armed then
        if ui_poke_start_hand == nil or ui_poke_start_time == nil then
            ui_poke_start_hand, ui_poke_start_time, ui_poke_start_forward = hand, clock, forward
        else
            local dt = clock - ui_poke_start_time
            if dt > 0.005 and dt <= 0.40 then
                local jab, travel, sideways, speed = ui_scan.poke.measure(ui_poke_start_hand, hand, ui_poke_start_forward, dt)
                if jab then
                    local ok, err
                    if action == "qte_interact" then
                        ui_qte_interact_until = clock + 0.085
                        ok = true
                    elseif action == "panel" then
                        -- The jab swings the ray off the part (12-03 log: aim went nil 0.2-0.4 s
                        -- after landing on the lever), so take the part aimed just before it.
                        local pst = ui_scan.panel
                        local part = pst.finger_pick
                        if part == nil and pst.last_finger_pick_at ~= nil and clock - pst.last_finger_pick_at <= 0.5 then
                            part = pst.last_finger_pick
                        end
                        log(string.format("sluice poke %s: travel=%.1fcm side=%.1fcm speed=%.2fm/s dt=%.2fs part=%s",
                            side, travel * 100, sideways * 100, speed, dt, tostring(part)))
                        ok, err = ui_scan.panel_click(ui_scan.panel.actor, part, "poke")
                        -- A missed poke still uses up the gesture: before 12-03 it re-fired every
                        -- frame while the hand moved (six "no part aimed" in 0.7 s at 13:01:08).
                        if not ok then ui_poke_armed, ui_poke_origin, ui_poke_forward = false, hand, forward end
                    elseif action == "world_interact" then
                        local target_stable = world_target_key ~= nil and world_interact_target == world_target_key
                            and world_interact_target_since ~= nil and clock - world_interact_target_since >= 0.18
                        local ui_open = target_stable and is_world_ui_open_now()
                        if target_stable and not ui_open then
                            local pawn = gameapi.local_pawn()
                            local current_target = ui_scan.finger.comp or gameapi.current_interactable(pawn)
                            if gameapi.object_key(current_target) == world_target_key then
                                ok, err = gameapi.try_start_interaction(current_target, pawn)
                            else
                                ok, err = false, "selected interactable changed during poke"
                            end
                        else
                            ok = false
                            if target_stable and ui_open then
                                log("World index poke suppressed: gesture UI is active or could not be verified closed")
                            end
                        end
                    else
                        ui_click_serial = ui_click_serial + 1
                        ui_click_pending = { id = ui_click_serial, time = clock }
                        ok, err = pcall(function()
                            uevr.api:dispatch_custom_event("dreadmoorvr_ui_poke", tostring(ui_click_serial))
                        end)
                        if not ok then ui_click_pending = nil end
                    end
                    if ok then
                        ui_poke_armed, ui_poke_origin, ui_poke_forward = false, hand, forward
                        local action_log = action == "qte_interact" and "UI index poke: QTE interact pulse requested"
                            or action == "panel" and ("Sluice index poke (" .. side .. ")")
                            or action == "world_interact" and "World index poke: native TryToStartInteraction accepted for stable game target"
                            or ("UI index poke: mouse-left click queued id=" .. tostring(ui_click_serial))
                        log(action_log)
                        if action ~= "mouse" then
                            pcall(function()
                                local source = side == "R" and vr.get_right_joystick_source() or vr.get_left_joystick_source()
                                vr.trigger_haptic_vibration(0, 0.018, 140, 0.30, source)
                            end)
                        end
                    elseif err ~= nil then
                        log((action == "world_interact" and "World index poke rejected: " or "UI index poke FAILED: ") .. tostring(err))
                    elseif action == "world_interact" and world_target_key == nil and not world_interact_api_warned then
                        world_interact_api_warned = true
                        log("World index poke not sent: no current native interactable target (or target reflection unavailable)")
                    end
                    ui_poke_start_hand, ui_poke_start_time, ui_poke_start_forward = nil, nil, nil
                end
            elseif dt > 0.40 then
                ui_poke_start_hand, ui_poke_start_time, ui_poke_start_forward = hand, clock, forward
            end
        end
    end
end

uevr.sdk.callbacks.on_lua_event(function(name, data)
    if name == "dreadmoorvr_ui_poke_result" and type(data) == "string" then
        local id, foreground, sent = data:match("^(%d+)|([%a]+)|(%d+)$")
        id, sent = tonumber(id), tonumber(sent)
        if id ~= nil and ui_click_pending ~= nil and id == ui_click_pending.id then
            ui_click_pending = nil
            if foreground == "foreground" and sent == 2 then
                log("UI mouse click confirmed by native SendInput: id=" .. tostring(id))
                pcall(function()
                    local source = uevr.params.vr.get_left_joystick_source()
                    uevr.params.vr.trigger_haptic_vibration(0, 0.018, 140, 0.30, source)
                end)
            else
                log(string.format("UI mouse click not delivered: id=%d foreground=%s sent=%d; no success haptic",
                    id, tostring(foreground), sent or 0))
            end
        end
        return
    end
    if name ~= "dreadmoorvr_finger_curls" or type(data) ~= "string" then return end
    local side, values = data:match("^([LR])|(.+)$")
    if side == nil then return end
    if values == "inactive" then
        ui_finger_curls[side], ui_finger_received_at[side] = nil, nil
        return
    end
    local thumb, index, middle, ring, pinky = values:match("^([%d%.%-]+),([%d%.%-]+),([%d%.%-]+),([%d%.%-]+),([%d%.%-]+)$")
    thumb, index, middle, ring, pinky = tonumber(thumb), tonumber(index), tonumber(middle), tonumber(ring), tonumber(pinky)
    if thumb and index and middle and ring and pinky and thumb >= 0 and thumb <= 1
        and index >= 0 and index <= 1 and middle >= 0 and middle <= 1
        and ring >= 0 and ring <= 1 and pinky >= 0 and pinky <= 1 then
        ui_finger_curls[side] = { thumb = thumb, index = index, middle = middle, ring = ring, pinky = pinky }
        ui_finger_received_at[side] = clock
    end
end)

local function boat_wheel_actor(pawn)
    local component = pawn.BP_ShipSteeringWheel
    if component == nil then return nil end
    local child = component.ChildActor
    if child == nil then child = component:GetChildActor() end
    return child
end

local function log_boat_anchors(pawn)
    if boat_anchors_logged then return end
    boat_anchor_retry_ticks = boat_anchor_retry_ticks + 1
    if boat_anchor_attempt > 0 and boat_anchor_retry_ticks < 120 then return end
    boat_anchor_retry_ticks = 0
    boat_anchor_attempt = boat_anchor_attempt + 1
    local ok, wheel, lever = pcall(function()
        local child = boat_wheel_actor(pawn)
        if child == nil then error("BP_ShipSteeringWheel child actor is not spawned yet") end
        local wheel_component = child.Small_Boat_Steerwheel
        if wheel_component == nil then error("wheel mesh component is nil") end
        local lever_component = pawn.Throttle_lever
        if lever_component == nil then error("Throttle_lever component is nil") end
        return wheel_component:K2_GetComponentLocation(), lever_component:K2_GetComponentLocation()
    end)
    local err
    if not ok then err, wheel, lever = wheel, nil, nil end
    if ok and wheel ~= nil and lever ~= nil then
        -- FVector members exposed by UEVR use uppercase names; tolerate Vector3f lowercase too.
        local wx, wy, wz = wheel.X or wheel.x, wheel.Y or wheel.y, wheel.Z or wheel.z
        local lx, ly, lz = lever.X or lever.x, lever.Y or lever.y, lever.Z or lever.z
        if wx ~= nil and wy ~= nil and wz ~= nil and lx ~= nil and ly ~= nil and lz ~= nil then
            log(string.format("boat mesh anchors: wheel=(%.1f,%.1f,%.1f) throttle=(%.1f,%.1f,%.1f)",
                wx, wy, wz, lx, ly, lz))
            boat_anchors_logged = true
            return
        end
        err = "component location returned an unreadable vector"
    end
    log("boat mesh anchor lookup attempt " .. boat_anchor_attempt .. " failed: " .. tostring(err or "component location unavailable"))
end

local function sync_cosmetic_wheel(pawn)
    local ok, err = pcall(function()
        local child = boat_wheel_actor(pawn)
        if child == nil then return end
        local cosmetic_module = child.CurrentActiveWheelCosmetic
        if cosmetic_module == nil then return end
        -- The Blueprint property is a modular-object wrapper; its Actor member is the spawned
        -- cosmetic actor that actually receives SetActorRotation (BP_ShipSteeringWheel L0D9E).
        -- Some game versions may expose the actor directly, so retain that safe fallback.
        local cosmetic = cosmetic_module.Actor
        if cosmetic == nil then cosmetic = cosmetic_module end
        -- Match BP_ShipSteeringWheel.ReceiveTick: it copies the steering-wheel ACTOR's
        -- world rotation to the cosmetic module. The mesh component may have its own
        -- relative rotation, so using its world rotation adds that offset a second time.
        local wheel_rotation = child:K2_GetActorRotation()
        cosmetic:K2_SetActorRotation(wheel_rotation, false)
    end)
    if not ok and clock - boat_cosmetic_error_last_log >= 2 then
        boat_cosmetic_error_last_log = clock
        log("boat cosmetic wheel sync FAILED: " .. tostring(err))
    end
end

local function supports_wheel_boat(pawn)
    for _, class_name in ipairs(gameapi.class_chain(pawn)) do
        if class_name == "BP_SmallBoat_V2_C" then return true end
    end
    return false
end

local function boat_rotation_string(object, getter)
    local ok, rotation = pcall(function() return object[getter](object) end)
    if not ok or rotation == nil then return "unavailable" end
    local pitch, yaw, roll = rotation.Pitch, rotation.Yaw, rotation.Roll
    if type(pitch) ~= "number" or type(yaw) ~= "number" or type(roll) ~= "number" then
        return "unavailable"
    end
    return string.format("(%.1f,%.1f,%.1f)", pitch, yaw, roll)
end

-- Helm haptics. trigger_haptic_vibration(delay_s, duration_s, frequency_hz, amplitude, source):
-- the first argument is a start delay, so one call site can schedule a two-part clunk.
function boat_feel.haptic(hand, pulses)
    pcall(function()
        local vr = uevr.params.vr
        local source = hand == "left" and vr.get_left_joystick_source() or vr.get_right_joystick_source()
        for _, p in ipairs(pulses) do vr.trigger_haptic_vibration(p[1], p[2], p[3], p[4], source) end
    end)
end
-- Gear change: a low, heavy knock then, 45 ms later, a lighter, higher latch, like a lever
-- dropping into a gate. Neutral is softer so it feels different from a gear.
boat_feel.GEAR_CLUNK = { { 0, 0.022, 60, 0.75 }, { 0.045, 0.016, 140, 0.40 } }
boat_feel.NEUTRAL_CLUNK = { { 0, 0.018, 70, 0.45 }, { 0.040, 0.012, 150, 0.25 } }
boat_feel.WHEEL_LOCK_BUMP = { { 0, 0.035, 55, 0.70 } }
boat_feel.WHEEL_CENTER_NOTCH = { { 0, 0.020, 90, 0.40 } }
boat_feel.WHEEL_TICK_SPACING_M = 0.018 -- one tick per ~1.8 cm of hand travel along the wheel

-- Grab-to-engage helm (VR convention: MSFS/DCS levers, UEVR wheel plugins). Squeezing a grip
-- takes hold of that control; while held, input follows the hand relative to where it grabbed,
-- along axes from the head's yaw at that moment. Every grab is a fresh reference, so body turns,
-- steps and glances between grabs cannot drift anything. The lever keeps its position when
-- released (the gear stays engaged) and continues from there on the next grab, so it cannot
-- snap. The wheel re-centres on release. Returns steer metres, lever metres, wheel-held flag;
-- nil when a tracking jump was rejected this frame.
function boat_feel.grab_inputs(vr, l, r, hq)
    local g = boat_feel
    local last = g.last_hands
    if last ~= nil and clock > last.t then
        local dt = clock - last.t
        local dl = math.sqrt((l.X - last.l.X) ^ 2 + (l.Y - last.l.Y) ^ 2 + (l.Z - last.l.Z) ^ 2) / dt
        local dr = math.sqrt((r.X - last.r.X) ^ 2 + (r.Y - last.r.Y) ^ 2 + (r.Z - last.r.Z) ^ 2) / dt
        if (dl > 4 and g.l_anchor ~= nil) or (dr > 4 and g.r_anchor ~= nil) then
            -- Tracking-origin jump while holding: let go instead of applying it. Lever stays put.
            g.l_anchor, g.r_anchor, g.wheel_m, g.last_hands = nil, nil, 0, nil
            log(string.format("boat grab released: implausible pose jump (left %.1f m/s, right %.1f m/s)", dl, dr))
            return nil
        end
    end
    g.last_hands = { t = clock, l = { X = l.X, Y = l.Y, Z = l.Z }, r = { X = r.X, Y = r.Y, Z = r.Z } }
    local yaw = head_yaw(hq)
    local function yaw_inv() return { x = 0, y = -math.sin(yaw * 0.5), z = 0, w = math.cos(yaw * 0.5) } end

    local right_held = grip.is_held("R")
    if right_held and g.r_anchor == nil then
        g.r_anchor, g.r_inv, g.r_start = { X = r.X, Y = r.Y, Z = r.Z }, yaw_inv(), g.lever_m
        boat_feel.haptic("right", boat_feel.GRAB_PULSE)
        log(string.format("boat throttle grabbed at lever %.2f m", g.lever_m))
    elseif not right_held and g.r_anchor ~= nil then
        g.r_anchor = nil
        log(string.format("boat throttle released; lever stays at %.2f m", g.lever_m))
    end
    if g.r_anchor ~= nil then
        local d = rotate(g.r_inv, vsub(r, g.r_anchor))
        local reach = g.r_start - d.Z -- OpenVR forward is -Z; height is ignored
        g.lever_m = math.max(-(cfg.boat_throttle_reverse_enter_m + 0.05), math.min(cfg.boat_throttle_full_m + 0.05, reach))
    end

    local left_held = grip.is_held("L")
    if left_held and g.l_anchor == nil then
        g.l_anchor, g.l_inv, g.l_start = { X = l.X, Y = l.Y, Z = l.Z }, yaw_inv(), g.wheel_m
        boat_feel.haptic("left", boat_feel.GRAB_PULSE)
        log("boat wheel grabbed")
    elseif not left_held and g.l_anchor ~= nil then
        g.l_anchor, g.wheel_m = nil, 0
        log("boat wheel released; centring")
    end
    if g.l_anchor ~= nil then
        local d = rotate(g.l_inv, vsub(l, g.l_anchor))
        g.wheel_m = math.max(-cfg.boat_steer_range_m, math.min(cfg.boat_steer_range_m, g.l_start + d.X))
    end
    return g.wheel_m, g.lever_m, g.l_anchor ~= nil
end
boat_feel.GRAB_PULSE = { { 0, 0.012, 120, 0.30 } }
boat_feel.lever_m, boat_feel.wheel_m = 0, 0

-- Drop every piece of helm calibration and hold both axes neutral. Shared by the tracking-loss,
-- pose-jump and exception paths: a partial reset kept the old locked frame, so the next neutral
-- was measured in that stale frame and then paired with a new one (steady drift at rest).
local function reset_boat_calibration()
    boat_axis_x, boat_axis_y, boat_throttle = 0, 0, 0
    boat_neutral_lx, boat_neutral_ly, boat_neutral_ry, boat_neutral_rz = nil, nil, nil, nil
    boat_throttle_neutral_hand = nil
    boat_throttle_last_direction = 0
    boat_reference_inv, boat_reference_pos = nil, nil
    boat_calibration_yaw = nil
    boat_calibration_started, boat_stable_since, boat_calibration_sample = nil, nil, nil
    boat_home_pose_notified = false
    boat_throttle_candidate, boat_throttle_candidate_since = nil, nil
    boat_last_motion_sample = nil
    boat_neutral_check_since, boat_neutral_check_notified = nil, false
    boat_steer_filtered, boat_steer_last_update = 0, nil
    boat_steer_detent, boat_steer_arc_active = 0, false
    boat_feel.neutral_since, boat_feel.at_lock, boat_feel.steering = nil, false, false
    boat_feel.lever_m, boat_feel.wheel_m, boat_feel.last_hands = 0, 0, nil
    boat_feel.l_anchor, boat_feel.r_anchor = nil, nil
end

local function step_boat(pawn)
    -- BP_SmallBoat_V2 sets this flag when it switches to its helm camera. Preserve the game's
    -- physical/gamepad steering in third-person; only claim IA_BoatMove axes in first-person.
    local ok_camera, first_person = pcall(function() return pawn.bFirstPersonCameraEnabled end)
    local camera_state = ok_camera and (first_person == true and "first_person" or "third_person")
        or (boat_camera_state == "first_person" and "first_person" or "unknown")
    if camera_state ~= boat_camera_state then
        boat_camera_state = camera_state
        log(camera_state == "first_person" and "boat first-person gesture steering active"
            or camera_state == "third_person" and "boat third-person native axes active"
            or "boat camera flag unavailable; native axes active")
    end
    if camera_state ~= "first_person" then
        boat_controls_active = false
        boat_camera_look_suppressed = false
        if boat_neutral_lx ~= nil then log("boat gestures paused; native axes restored") end
        reset_boat_calibration()
        boat_throttle = nil
        boat_anchor_retry_ticks, boat_anchor_attempt, boat_anchors_logged = 0, 0, false
        boat_pose_sample_ticks = 0
        return
    end

    -- Claim the axes for the whole first-person helm session, including calibration and
    -- tracking-error frames. Those paths must hold neutral, not leak physical stick input through.
    boat_controls_active = true
    local vr = uevr.params.vr
    -- Some runtimes (including Steam Frame hand tracking through UEVR) report
    -- is_using_controllers=false while get_pose still returns live hand poses.
    -- Treat validated pose reads as the authority; the boolean is only a runtime
    -- hint and must not disable the controls by itself.
    local ok_tracking, tracking = pcall(vr.is_using_controllers)
    local l, _, left_error = validated_pose(vr.get_left_controller_index)
    local r, _, right_error = validated_pose(vr.get_right_controller_index)
    local h, hq, head_error = validated_hmd_pose()
    local native_valid = native_boat_poses_valid()
    if l == nil or r == nil or h == nil or not native_valid then
        reset_boat_calibration()
        if clock - boat_pose_error_last_log >= 1 then
            boat_pose_error_last_log = clock
            log("boat controls fail-safe: controller tracking=" .. tostring(ok_tracking and tracking)
                .. " L=" .. tostring(left_error) .. " R=" .. tostring(right_error) .. " HMD=" .. tostring(head_error)
                .. " native_pose_valid=" .. tostring(native_valid))
        end
        return
    end
    -- Before a recognized driving home pose, inspect controller positions relative to the live
    -- head so the detector works even if the player's room-scale origin differs at helm entry.
    -- Once home is held stable, calibration locks that exact head origin/yaw; active controls then
    -- use the fixed frame so leaning or looking cannot move the throttle reference.
    local live_yaw = head_yaw(hq)
    local live_reference_inv = { x = 0, y = -math.sin(live_yaw * 0.5), z = 0, w = math.cos(live_yaw * 0.5) }
    local frame_inv = boat_reference_inv or live_reference_inv
    local frame_pos = boat_reference_pos or h
    local offset_l = { X = l.X - frame_pos.X, Y = l.Y - frame_pos.Y, Z = l.Z - frame_pos.Z }
    local offset_r = { X = r.X - frame_pos.X, Y = r.Y - frame_pos.Y, Z = r.Z - frame_pos.Z }
    local lp = rotate(frame_inv, offset_l)
    local rp = rotate(frame_inv, offset_r)
    local motion = boat_reference_inv ~= nil and boat_last_motion_sample or nil
    if motion ~= nil then
        local dt = clock - motion.time
        if dt > 0 then
            local dl = math.sqrt((lp.X - motion.lx) ^ 2 + (lp.Y - motion.ly) ^ 2 + (lp.Z - motion.lz) ^ 2) / dt
            local dr = math.sqrt((rp.X - motion.rx) ^ 2 + (rp.Y - motion.ry) ^ 2 + (rp.Z - motion.rz) ^ 2) / dt
            -- Reject controller tracking-origin jumps before they can cross the reverse
            -- threshold. Ordinary deliberate hand strokes are far below this rate.
            if dl > 4 or dr > 4 then
                reset_boat_calibration()
                if clock - boat_pose_error_last_log >= 1 then
                    boat_pose_error_last_log = clock
                    log(string.format("boat controls fail-safe: implausible pose jump (left %.1f m/s, right %.1f m/s)", dl, dr))
                end
                return
            end
        end
    end
    if boat_reference_inv ~= nil then
        boat_last_motion_sample = { time = clock, lx = lp.X, ly = lp.Y, lz = lp.Z, rx = rp.X, ry = rp.Y, rz = rp.Z }
    else
        boat_last_motion_sample = nil
    end
    local lx, ly, ry = lp.X, lp.Y, rp.Y
    local grab_steer, grab_travel, grab_wheel_held
    if grip.seen then
        grab_steer, grab_travel, grab_wheel_held = boat_feel.grab_inputs(vr, l, r, hq)
        if grab_steer == nil then return end
    end
    if boat_neutral_lx == nil and not grip.seen then
        boat_axis_x, boat_axis_y, boat_throttle = 0, 0, 0
        -- Do not bless whatever pose the player happens to have when the helm activates.
        -- Require a recognizable driving home: left hand on the upper-left wheel arc (about
        -- 120 o'clock), and right hand at the hip-fire neutral reach. Bounds are broad in the
        -- fixed, head-yaw-aligned tracking frame; the stability check below filters noise.
        -- Video telemetry showed the intended wheel home around ly=-0.77 m; the old -0.75
        -- cutoff made calibration flicker on only 2 cm of natural pose variation.
        local left_home = lx >= -0.70 and lx <= 0.12 and ly >= -0.90 and ly <= -0.05
            and lp.Z >= -0.80 and lp.Z <= 0.12
        local right_home = rp.X >= 0.02 and rp.X <= 0.70 and ry >= -0.95 and ry <= -0.10
            and rp.Z >= -0.75 and rp.Z <= 0.15
        if not (left_home and right_home) then
            boat_calibration_started, boat_stable_since, boat_calibration_sample = nil, nil, nil
            boat_home_pose_notified = false
            if clock - boat_calibration_log_last >= 1 then
                boat_calibration_log_last = clock
                log(string.format("boat home pose not recognized; place left hand at wheel 120 o'clock and right hand in hip-fire neutral; L=(%.2f,%.2f,%.2f) R=(%.2f,%.2f,%.2f)",
                    lx, ly, lp.Z, rp.X, ry, rp.Z))
            end
            return
        end
        if not boat_home_pose_notified then
            boat_home_pose_notified = true
            log("boat home pose recognized; hold both hands still to calibrate neutral")
            pcall(function()
                local source = vr.get_right_joystick_source()
                vr.trigger_haptic_vibration(0, 0.025, 170, 0.35, source)
            end)
        end
        boat_calibration_started = boat_calibration_started or clock
        -- Stillness is measured against the pose where the hold began, not the previous frame:
        -- at 60-90 Hz a hand still travelling to the hip moves well under 2.5 cm per frame, and a
        -- frame-to-frame check would lock neutral mid-motion. Any 2.5 cm excursion restarts the hold.
        local anchor = boat_calibration_sample
        local stable = anchor ~= nil and math.abs(lx - anchor.lx) < 0.025 and math.abs(ly - anchor.ly) < 0.025
            and math.abs(ry - anchor.ry) < 0.025
            and math.abs(rp.Z - anchor.rz) < 0.025
        if not stable then
            boat_calibration_sample = { lx = lx, ly = ly, ry = ry, rz = rp.Z }
            boat_stable_since = clock
        end
        -- The home pose itself defines neutral. Require a brief stable hold after recognition.
        if clock - boat_calibration_started >= 0.20 and boat_stable_since ~= nil and clock - boat_stable_since >= 0.25 then
            boat_reference_inv = live_reference_inv
            boat_reference_pos = { X = h.X, Y = h.Y, Z = h.Z }
            boat_calibration_yaw = live_yaw
            boat_neutral_lx, boat_neutral_ly, boat_neutral_ry, boat_neutral_rz = lx, ly, ry, rp.Z
            boat_throttle_neutral_hand = { X = r.X, Y = r.Y, Z = r.Z }
            boat_throttle_last_direction = 0
            boat_calibration_started, boat_stable_since, boat_calibration_sample = nil, nil, nil
            boat_throttle_candidate, boat_throttle_candidate_since = 0, clock
            boat_feel.neutral_since = clock
            boat_last_motion_sample = nil
            boat_neutral_check_since, boat_neutral_check_notified = nil, false
            log(string.format("boat control frame locked from home pose: head_origin=(%.3f,%.3f,%.3f)m yaw=%.1f",
                h.X, h.Y, h.Z, math.deg(live_yaw)))
            log(string.format("boat gestures calibrated from recognized home; left hand at 120 o'clock=straight, arc left/right slightly down to steer; right hand hip-fire=neutral, pull back to reverse, move forward at hip height for throttle (full range %.2fm)", cfg.boat_throttle_full_m))
            log_boat_anchors(pawn)
        elseif clock - boat_calibration_log_last >= 1 then
            boat_calibration_log_last = clock
            log("boat home pose accepted; hold still while neutral calibration settles")
        end
        return
    end
    sync_cosmetic_wheel(pawn)
    log_boat_anchors(pawn)
    -- Model the wheel as a top-center neutral point with a shallow lower arc: the left hand
    -- must drop slightly before horizontal travel steers, so lateral noise at the top stays straight.
    local steer = grab_steer or (lx - boat_neutral_lx)
    local left_drop = grip.seen and 0 or (boat_neutral_ly - ly)
    local steer_magnitude = math.abs(steer)
    local steer_span = math.max(0.001, cfg.boat_steer_range_m - cfg.boat_steer_deadzone_m)
    local steer_amount = 0
    if grip.seen then
        -- Holding the grip is the explicit intent to steer; no wheel-top arc gate is needed.
        boat_steer_arc_active = grab_wheel_held
    elseif not boat_steer_arc_active and left_drop >= cfg.boat_steer_drop_enter_m then
        boat_steer_arc_active = true
    elseif boat_steer_arc_active and left_drop <= cfg.boat_steer_drop_exit_m then
        boat_steer_arc_active = false
    end
    if boat_steer_arc_active and steer_magnitude > cfg.boat_steer_deadzone_m then
        steer_amount = math.min(1, (steer_magnitude - cfg.boat_steer_deadzone_m) / steer_span)
    end
    local steer_target = (steer < 0 and -1 or 1) * (steer_amount ^ cfg.boat_steer_curve)
    local dt = boat_steer_last_update and math.max(0, clock - boat_steer_last_update) or 0
    boat_steer_last_update = clock
    if steer_amount == 0 then
        boat_steer_filtered = 0
    elseif cfg.boat_steer_smoothing_s > 0 and dt > 0 then
        local alpha = 1 - math.exp(-dt / cfg.boat_steer_smoothing_s)
        boat_steer_filtered = boat_steer_filtered + (steer_target - boat_steer_filtered) * alpha
    else
        boat_steer_filtered = steer_target
    end
    boat_axis_x = boat_steer_filtered
    -- Wheel feel on the left controller: a short tick every WHEEL_TICK_SPACING_M of hand travel
    -- while steering, stronger toward full lock, one heavier bump at full lock, and a notch when
    -- the wheel returns to centre. Ticks need 0.6 spacing of travel past the last tick, so
    -- tracking noise sitting on a boundary cannot buzz.
    if steer_amount > 0 then
        local position = steer / boat_feel.WHEEL_TICK_SPACING_M
        if not boat_feel.steering then
            boat_feel.steering = true
            boat_steer_detent = math.floor(position + 0.5)
        elseif math.abs(position - boat_steer_detent) >= 0.6 then
            boat_steer_detent = math.floor(position + 0.5)
            boat_feel.haptic("left", { { 0, 0.008, 180, 0.15 + 0.30 * math.abs(boat_axis_x) } })
        end
        if not boat_feel.at_lock and steer_amount >= 1 then
            boat_feel.at_lock = true
            boat_feel.haptic("left", boat_feel.WHEEL_LOCK_BUMP)
        elseif boat_feel.at_lock and steer_amount < 0.9 then
            boat_feel.at_lock = false
        end
    elseif boat_feel.steering then
        boat_feel.steering, boat_feel.at_lock = false, false
        boat_feel.haptic("left", boat_feel.WHEEL_CENTER_NOTCH)
    end
    -- The throttle stays on the hip-level plane: use only fore/aft travel in the yaw-locked
    -- calibration frame. Ignore vertical hand travel and HMD pitch/roll so looking up/down or
    -- dipping the hand cannot change the gear sign. The forward reach is tuned to the left-hand
    -- full-rudder travel (about 22 cm); looking around never rotates this axis or moves neutral.
    local throttle_delta = boat_throttle_neutral_hand and vsub(r, boat_throttle_neutral_hand)
        or { X = 0, Y = 0, Z = 0 }
    local throttle_delta_local = boat_reference_inv and rotate(boat_reference_inv, throttle_delta) or throttle_delta
    local throttle_travel = grab_travel or -throttle_delta_local.Z -- OpenVR forward is -Z; vertical Y is ignored.
    local throttle_drop = grip.seen and 0 or (boat_neutral_ry - ry) -- positive when below hip-fire home height.
    -- Periodic neutral check-in: recognize wheel-top + hip-fire neutral after a steady hold,
    -- confirm the input is near zero, then report that references remain locked. Never learn a
    -- new neutral during play; gradual adaptation can migrate until looking/reaching selects reverse.
    local neutral_home = math.abs(steer) <= 0.06 and math.abs(left_drop) <= 0.06
        and math.abs(throttle_travel) <= 0.04
    if neutral_home then
        boat_neutral_check_since = boat_neutral_check_since or clock
        if not boat_neutral_check_notified and clock - boat_neutral_check_since >= 0.60 then
            boat_neutral_check_notified = true
            log(string.format("boat neutral check-in passed: steer=%.3f throttle_reach=%.3f hand_drop=%.3f; calibration locked",
                steer, throttle_travel, throttle_drop))
        end
    else
        boat_neutral_check_since, boat_neutral_check_notified = nil, false
    end
    local previous = boat_throttle or 0
    local candidate = previous
    if previous == 0 then
        if throttle_travel >= cfg.boat_throttle_enter_m then candidate = 1
        elseif throttle_travel <= -cfg.boat_throttle_reverse_enter_m then candidate = -1 end
        -- Turnaround: like a real marine control, forward->reverse (or back) must rest in neutral
        -- for boat_throttle_turnaround_s first. Re-engaging the same direction is immediate.
        if candidate ~= 0 and candidate == -boat_throttle_last_direction
            and clock - (boat_feel.neutral_since or -math.huge) < cfg.boat_throttle_turnaround_s then
            candidate = 0
        end
    elseif previous == 1 and throttle_travel < cfg.boat_throttle_release_m then
        candidate = 0
    elseif previous == -1 and throttle_travel > -cfg.boat_throttle_release_m then
        candidate = 0
    end
    if candidate ~= previous then
        if boat_throttle_candidate ~= candidate then
            boat_throttle_candidate, boat_throttle_candidate_since = candidate, clock
        -- The hand can briefly cross a detent during tracking jitter or a quick elbow movement.
        -- Require a steady candidate before changing the boat input; reverse has an additional
        -- larger travel threshold so an accidental pull cannot kick the boat backward.
        elseif clock - (boat_throttle_candidate_since or clock) >= 0.25 then
            boat_throttle = candidate
            if candidate ~= 0 then boat_throttle_last_direction = candidate
            elseif previous ~= 0 then boat_throttle_last_direction = previous end
            boat_feel.neutral_since = candidate == 0 and clock or nil
            boat_throttle_candidate, boat_throttle_candidate_since = candidate, clock
            log("boat throttle detent: " .. (candidate == 1 and "forward" or candidate == -1 and "reverse" or "neutral"))
            boat_feel.haptic("right", candidate == 0 and boat_feel.NEUTRAL_CLUNK or boat_feel.GEAR_CLUNK)
        end
    else
        boat_throttle_candidate, boat_throttle_candidate_since = previous, clock
    end
    if boat_throttle == 1 then
        boat_axis_y = math.max(cfg.boat_throttle_min_forward, math.min(1, throttle_travel / cfg.boat_throttle_full_m))
    elseif boat_throttle == -1 then
        boat_axis_y = -1
    else
        boat_axis_y = 0
    end
    -- Low-rate live telemetry makes helm alignment and room-scale drift diagnosable from an
    -- ordinary playtest log without recording every VR frame.
    boat_pose_sample_ticks = boat_pose_sample_ticks + 1
    if boat_pose_sample_ticks >= 90 then
        boat_pose_sample_ticks = 0
        local look_yaw_delta = boat_calibration_yaw and
            ((live_yaw - boat_calibration_yaw + math.pi) % (2 * math.pi) - math.pi) or 0
        log(string.format("boat pose: L=(%.3f,%.3f,%.3f) R=(%.3f,%.3f,%.3f) head=(%.3f,%.3f,%.3f) steer=%.2f throttle=%d input=%.2f reach=%.2f hand_drop=%.2f neutral_check=%s",
            lp.X, lp.Y, lp.Z, rp.X, rp.Y, rp.Z, h.X, h.Y, h.Z, boat_axis_x, boat_throttle or 0,
            boat_axis_y, throttle_travel, throttle_drop, tostring(neutral_home)))
        -- Keep view and gesture diagnostics together. The earlier pose line only recorded HMD
        -- translation, which cannot distinguish a physical head turn from game camera rotation.
        -- The blueprint's `CameraComp` property resolves to its default object in some UEVR
        -- builds; prefer the live first-person components (the spring arm is what applies the
        -- boat's view rotation) and use the camera property only as a last fallback.
        local ok_camera_component, camera_component = pcall(function() return pawn.FirstPersonCamera_GEN_VARIABLE end)
        if not ok_camera_component or camera_component == nil then
            ok_camera_component, camera_component = pcall(function() return pawn.FirstPersonSpringArm_GEN_VARIABLE end)
        end
        if not ok_camera_component or camera_component == nil then
            ok_camera_component, camera_component = pcall(function() return pawn.FirstPersonSpringArm end)
        end
        if not ok_camera_component or camera_component == nil then
            ok_camera_component, camera_component = pcall(function() return pawn.CameraComp end)
        end
        local camera_rotation = ok_camera_component and boat_rotation_string(camera_component, "K2_GetComponentRotation")
            or "unavailable"
        local boat_rotation = boat_rotation_string(pawn, "K2_GetActorRotation")
        log(string.format("boat view: uevr_controllers=%s poses_valid=L%s,R%s,H%s native_valid=%s hmd_q=(%.3f,%.3f,%.3f,%.3f) look_yaw_delta=%.1fdeg throttle_basis=%s camera_rot=%s boat_rot=%s",
            tostring(ok_tracking and tracking), tostring(l ~= nil), tostring(r ~= nil), tostring(h ~= nil),
            tostring(native_valid), hq.x, hq.y, hq.z, hq.w, math.deg(look_yaw_delta),
            grip.seen and "grab_relative" or "yaw_locked_flat", camera_rotation, boat_rotation))
        log(string.format("boat gesture deltas: steer_x=%.3f wheel_drop=%.3f neutral_x=%.3f neutral_y=%.3f neutral_reach=%.3f throttle_hand_drop=%.3f",
            steer, left_drop, boat_neutral_lx or 0, boat_neutral_ly or 0, throttle_travel, throttle_drop))
    end
end

local function value_name(v)
    if v == nil then return "None" end
    local ok, s = pcall(function() return v:to_string() end)
    if ok and type(s) == "string" then return s end
    return tostring(v)
end

local function fishing_fish(pawn)
    local ok, fish = pcall(function() return pawn.StrugglingFish end)
    if not ok or fish == nil or fish == false or value_name(fish) == "None" then return nil end
    local ok_name, full = pcall(function() return fish:get_full_name() end)
    return ok_name and type(full) == "string" and full ~= "" and full ~= "None" and fish or nil
end

local function fishing_qte(pawn)
    local ok, qte = pcall(function() return pawn.CurrentQTE end)
    if not ok or qte == nil then return "Unknown" end
    -- UEVR exposes FGameplayTag as a temporary StructObject. tostring() on that wrapper gives
    -- its allocation address, which changes each frame and makes every QTE look active forever.
    -- FGameplayTag.TagName is a reflected FName (GameplayTagContainer.h); stringify that value.
    if type(qte) == "string" then return qte end -- supports test/fallback sources
    local ok_name, name = pcall(function() return qte.TagName:to_string() end)
    if ok_name and type(name) == "string" and name ~= "" then return name end
    return "Unknown" -- fail closed: never reel while the tag cannot be read
end

local function lean_axis(delta)
    local amount = math.abs(delta)
    if amount <= cfg.fishing_fight_deadzone_m then return 0 end
    local span = math.max(0.001, cfg.fishing_fight_range_m - cfg.fishing_fight_deadzone_m)
    local value = math.min(1, (amount - cfg.fishing_fight_deadzone_m) / span)
    return delta < 0 and -value or value
end

local function clear_fishing_gestures(reason)
    if fishing_reeling then log("fishing crank: released (" .. reason .. ")") end
    fishing_reeling = false
    fishing_cast_held, fishing_cast_armed, fishing_cast_load_since = false, false, nil
    input_active = false
    fishing_fish_id, fishing_neutral_x, fishing_neutral_y = nil, nil, nil
    fishing_reference_pos, fishing_reference_inv = nil, nil
    fishing_qte_tag, fishing_qte_neutral_x, fishing_qte_neutral_y = nil, nil, nil
    fishing_axis_x, fishing_axis_y = 0, 0
    fishing_last_pose_sample = nil
    fishing_hook_set_until = 0
    crank:reset()
end

-- Cast is the game's charge/release action: load the right hand by the ear, hold IA_Fishing_Cast,
-- then release it on a forward extension. The gesture intentionally never writes look axes.
local function step_fishing_cast(pawn)
    if fishing_qte(pawn) ~= "None" then
        fishing_cast_held, fishing_cast_armed, fishing_cast_load_since = false, false, nil
        return
    end
    local vr = uevr.params.vr
    local ok_tracking, tracking = pcall(vr.is_using_controllers)
    local hand, _, hand_error = validated_pose(vr.get_right_controller_index)
    local head, head_q, head_error = validated_hmd_pose()
    local native_valid = native_poses_valid({ "R" })
    if hand == nil or head == nil or not native_valid then
        if fishing_cast_held then log("fishing cast gesture: released (tracking unavailable)") end
        fishing_cast_held, fishing_cast_armed, fishing_cast_load_since = false, false, nil
        if clock - fishing_pose_error_last_log >= 1 then
            fishing_pose_error_last_log = clock
            log("fishing cast fail-safe: tracking=" .. tostring(ok_tracking and tracking)
                .. " R=" .. tostring(hand_error) .. " HMD=" .. tostring(head_error)
                .. " native_pose_valid=" .. tostring(native_valid))
        end
        return
    end
    local d = { X = hand.X - head.X, Y = hand.Y - head.Y, Z = hand.Z - head.Z }
    local right, up, forward_axis = rotate(head_q, { X = 1, Y = 0, Z = 0 }),
        rotate(head_q, { X = 0, Y = 1, Z = 0 }), rotate(head_q, { X = 0, Y = 0, Z = -1 })
    local function dot(a, b) return a.X * b.X + a.Y * b.Y + a.Z * b.Z end
    local side = dot(d, right)
    local height = dot(d, up)
    local forward = dot(d, forward_axis)
    local at_ear = side >= cfg.fishing_cast_ear_side_m and height >= -0.30 and height <= 0.25 and forward <= 0.08
    local extended = side >= cfg.fishing_cast_ear_side_m * 0.5 and forward >= cfg.fishing_cast_release_forward_m
    if fishing_cast_held then
        if extended then
            fishing_cast_held, fishing_cast_armed, fishing_cast_load_since = false, false, nil
            log(string.format("fishing cast gesture: released at forward reach %.2fm", forward))
        end
    elseif not fishing_cast_armed then
        if not at_ear then fishing_cast_armed = true end
    elseif at_ear then
        fishing_cast_load_since = fishing_cast_load_since or clock
        if clock - fishing_cast_load_since >= cfg.fishing_cast_load_confirm_s then
            fishing_cast_held, fishing_cast_armed = true, false
            log("fishing cast gesture: charging from right-ear load")
        end
    else
        fishing_cast_load_since = nil
    end
end

-- The FishingBite widget listens to IA_Fishing_Cast and succeeds on a press. Detect a quick
-- upward right-hand twitch during that QTE and send one short trigger pulse to set the hook.
local function step_fishing_hook_set(pawn, qte)
    if qte ~= "QTE.Type.FishingBite" then
        fishing_bite_qte_active, fishing_bite_start_y, fishing_bite_start_time = false, nil, nil
        fishing_bite_fired = false
        return
    end
    local vr = uevr.params.vr
    local ok_tracking, tracking = pcall(vr.is_using_controllers)
    local hand, _, hand_error = validated_pose(vr.get_right_controller_index)
    local head, head_q, head_error = validated_hmd_pose()
    local native_valid = native_poses_valid({ "R" })
    if hand == nil or head == nil or not native_valid then
        fishing_bite_qte_active, fishing_bite_start_y, fishing_bite_start_time = true, nil, nil
        -- Keep the one-hook-set-per-QTE latch through brief tracking loss. It is reset only
        -- when the bite QTE tag exits above, so reacquisition cannot submit a second hook set.
        fishing_hook_set_until = 0
        if clock - fishing_pose_error_last_log >= 1 then
            fishing_pose_error_last_log = clock
            log("fishing hook-set fail-safe: tracking=" .. tostring(ok_tracking and tracking)
                .. " R=" .. tostring(hand_error) .. " HMD=" .. tostring(head_error)
                .. " native_pose_valid=" .. tostring(native_valid))
        end
        return
    end
    local d = { X = hand.X - head.X, Y = hand.Y - head.Y, Z = hand.Z - head.Z }
    local up = rotate(head_q, { X = 0, Y = 1, Z = 0 })
    local height = d.X * up.X + d.Y * up.Y + d.Z * up.Z
    if not fishing_bite_qte_active then
        fishing_bite_qte_active, fishing_bite_start_y, fishing_bite_start_time = true, height, clock
        fishing_bite_fired = false
        log("fishing hook-set gesture: ready; quick right-hand twitch up")
        return
    end
    if fishing_bite_fired then return end
    if fishing_bite_start_y == nil then
        fishing_bite_start_y, fishing_bite_start_time = height, clock
        return
    end
    local elapsed = clock - fishing_bite_start_time
    local rise = height - fishing_bite_start_y
    if elapsed > 0 and elapsed <= 0.24 and rise >= cfg.fishing_hook_set_rise_m and rise / elapsed >= 0.45 then
        fishing_bite_fired, fishing_bite_start_y, fishing_bite_start_time = true, nil, nil
        fishing_hook_set_until = clock + 0.08
        log(string.format("fishing hook-set gesture: upward twitch %.2fm in %.2fs", rise, elapsed))
        return
    end
    if elapsed > 0.24 or rise < -0.04 then
        fishing_bite_start_y, fishing_bite_start_time = height, clock
    end
end

-- Config reload and the disabled check happen in the tick before this is called.
local function step_fishing(pawn)
    local qte = fishing_qte(pawn)
    if qte ~= fishing_camera_qte_tag then
        local previous_qte = fishing_camera_qte_tag
        fishing_camera_qte_tag = qte
        if qte ~= "None" and qte ~= "Unknown" then
            -- M2 also selects HMD aim for fishing mode. Reassert on QTE entry so any game-side
            -- aim-mode transition cannot make the casting/reeling hand steer the view.
            apply_aim(1)
            log("fishing QTE camera: HMD aim retained for " .. tostring(qte) .. "; hand gestures affect input only")
        elseif previous_qte ~= nil and previous_qte ~= "None" then
            log("fishing QTE ended: HMD look remains active until fishing mode exits")
        end
    end
    step_fishing_hook_set(pawn, qte)
    if qte == "QTE.Type.FishingBite" then
        fishing_cast_held, fishing_cast_armed, fishing_cast_load_since = false, false, nil
        fishing_reeling, input_active = false, false
        fishing_axis_x, fishing_axis_y = 0, 0
        return
    end
    local fish = fishing_fish(pawn)
    if fish == nil then
        step_fishing_cast(pawn)
        if fishing_reeling then log("fishing crank: released (no fish)") end
        fishing_reeling = false
        input_active = false
        fishing_fish_id, fishing_neutral_x, fishing_neutral_y = nil, nil, nil
        fishing_reference_pos, fishing_reference_inv = nil, nil
        fishing_qte_tag, fishing_qte_neutral_x, fishing_qte_neutral_y = nil, nil, nil
        fishing_axis_x, fishing_axis_y = 0, 0
        fishing_last_pose_sample = nil
        crank:reset()
        return
    end

    if fishing_cast_held then
        fishing_cast_held, fishing_cast_armed, fishing_cast_load_since = false, false, nil
        log("fishing cast gesture: released (fish fight started)")
    end

    local vr = uevr.params.vr
    local ok_tracking, tracking = pcall(vr.is_using_controllers)
    local lpos, _, left_error = validated_pose(vr.get_left_controller_index)
    local rpos, rq, right_error = validated_pose(vr.get_right_controller_index)
    local hmd, hmd_q, head_error = validated_hmd_pose()
    local native_valid = native_poses_valid({ "L", "R" })
    if lpos == nil or rpos == nil or hmd == nil or not native_valid then
        local errors = "controller tracking=" .. tostring(ok_tracking and tracking)
            .. " L=" .. tostring(left_error) .. " R=" .. tostring(right_error) .. " HMD=" .. tostring(head_error)
            .. " native_pose_valid=" .. tostring(native_valid)
        clear_fishing_gestures("pose unavailable")
        if clock - fishing_pose_error_last_log >= 1 then
            fishing_pose_error_last_log = clock
            log("fishing controls fail-safe: " .. errors .. "; gesture input released and neutral reference cleared")
        end
        return
    end
    local prior_pose = fishing_last_pose_sample
    if prior_pose ~= nil then
        local dt = clock - prior_pose.time
        if dt > 0 then
            local function speed(pos, x, y, z)
                return math.sqrt((pos.X - x) ^ 2 + (pos.Y - y) ^ 2 + (pos.Z - z) ^ 2) / dt
            end
            local left_speed = speed(lpos, prior_pose.lx, prior_pose.ly, prior_pose.lz)
            local right_speed = speed(rpos, prior_pose.rx, prior_pose.ry, prior_pose.rz)
            local head_speed = speed(hmd, prior_pose.hx, prior_pose.hy, prior_pose.hz)
            if left_speed > 8 or right_speed > 8 or head_speed > 8 then
                clear_fishing_gestures("tracking discontinuity")
                if clock - fishing_pose_error_last_log >= 1 then
                    fishing_pose_error_last_log = clock
                    log(string.format("fishing controls fail-safe: implausible pose jump (L %.1f, R %.1f, HMD %.1f m/s); recalibrating",
                        left_speed, right_speed, head_speed))
                end
                return
            end
        end
    end
    fishing_last_pose_sample = {
        time = clock,
        lx = lpos.X, ly = lpos.Y, lz = lpos.Z,
        rx = rpos.X, ry = rpos.Y, rz = rpos.Z,
        hx = hmd.X, hy = hmd.Y, hz = hmd.Z,
    }
    local id = identity(fish)
    if id ~= fishing_fish_id then
        fishing_fish_id = id
        -- Lock a gesture frame for this fish. The HMD continues to own the view during fishing,
        -- but head turns and the game's moving fishing camera must not rotate hand-control axes
        -- underneath the player's rod motion.
        fishing_reference_pos = { X = hmd.X, Y = hmd.Y, Z = hmd.Z }
        fishing_reference_inv = { x = -hmd_q.x, y = -hmd_q.y, z = -hmd_q.z, w = hmd_q.w }
        fishing_last_pose_sample = {
            time = clock,
            lx = lpos.X, ly = lpos.Y, lz = lpos.Z,
            rx = rpos.X, ry = rpos.Y, rz = rpos.Z,
            hx = hmd.X, hy = hmd.Y, hz = hmd.Z,
        }
        fishing_neutral_x, fishing_neutral_y = nil, nil
        fishing_qte_tag, fishing_qte_neutral_x, fishing_qte_neutral_y = nil, nil, nil
        log("fishing fight gesture: calibrated")
    end

    local hand_from_reference = vsub(rpos, fishing_reference_pos or hmd)
    local fish_local = rotate(fishing_reference_inv or { x = -hmd_q.x, y = -hmd_q.y, z = -hmd_q.z, w = hmd_q.w }, hand_from_reference)
    local relative_x, relative_y = fish_local.X, fish_local.Y
    if fishing_neutral_x == nil then fishing_neutral_x, fishing_neutral_y = relative_x, relative_y end

    local qte = fishing_qte(pawn)
    local directional_drag = qte == "QTE.Type.DirectionalDrag"
    if qte ~= fishing_qte_tag then
        fishing_qte_tag = qte
        if directional_drag then
            fishing_qte_neutral_x, fishing_qte_neutral_y = relative_x, relative_y
            log("fishing QTE: directional drag")
        elseif qte ~= "None" then
            log("fishing QTE: physical input " .. qte)
        end
    end

    fishing_axis_x, fishing_axis_y = 0, 0
    if qte == "None" then
        fishing_axis_x = lean_axis(relative_x - fishing_neutral_x)
    elseif directional_drag then
        fishing_axis_x = lean_axis(relative_x - fishing_qte_neutral_x)
        fishing_axis_y = lean_axis(relative_y - fishing_qte_neutral_y)
    end

    if qte ~= "None" then
        if fishing_reeling then log("fishing crank: released (QTE active)") end
        fishing_reeling = false
        crank:reset()
        input_active = false
        return
    end

    local o = cfg.crank_offset
    local off = rotate(rq, { X = o.x, Y = o.y, Z = o.z })
    local pivot = { X = rpos.X + off.X, Y = rpos.Y + off.Y, Z = rpos.Z + off.Z }
    local _, active = crank:update(clock, lpos, pivot,
        rotate(rq, { X = 1, Y = 0, Z = 0 }), rotate(rq, { X = 0, Y = 1, Z = 0 }))
    if active ~= fishing_reeling then
        fishing_reeling = active
        log(active and "fishing crank: reel held" or "fishing crank: reel released")
    end
    input_active = active
end

-- Thumb-down proxy: controller forward points toward the floor while the hand is low and
-- in front of the torso. UEVR exposes controller orientation, not individual finger curls.
local function step_guard(pawn)
    if not cfg.guard_enabled or tool ~= "sickle" then
        guard_since = nil
        return false
    end
    local hand, hand_q = validated_pose(uevr.params.vr.get_right_controller_index)
    local head = validated_hmd_pose()
    if not hand or not head then
        -- Lost or stale tracking: never hold the block on a frozen pose.
        guard_since = nil
        return false
    end
    local forward = rotate(hand_q, { X = 0, Y = 0, Z = -1 })
    local dx, dy, dz = hand.X - head.X, hand.Y - head.Y, hand.Z - head.Z
    local positioned = dz < cfg.guard_front_z and dy >= cfg.guard_min_y and dy <= cfg.guard_max_y
        and math.abs(dx) <= cfg.guard_max_x
    local threshold = guarding and cfg.guard_exit_z or cfg.guard_enter_z
    local candidate = positioned and forward.Y <= threshold
    if candidate then
        guard_since = guard_since or clock
    else
        guard_since = nil
    end
    return candidate and clock - guard_since >= 0.10
end

local function dot_update(pawn)
    if not dot_setup(pawn) then return end
    local pcm = pawn.Controller.PlayerCameraManager
    local loc, rot = pcm:GetCameraLocation(), pcm:GetCameraRotation()
    local start = { X = loc.x, Y = loc.y, Z = loc.z }
    local finish = reticle.trace_end(start, rot.x, rot.y, dot.trace_length)
    local clear = { R = 0, G = 0, B = 0, A = 0 }
    local blocked = dot.ksl:LineTraceSingle(pawn, start, finish, 0, false, { pawn }, 0, dot.hit, true, clear, clear, 0)
    dot.last_launch_target = finish
    if blocked then
        local impact = dot.hit.ImpactPoint
        dot.last_launch_target = { X = impact.X or impact.x, Y = impact.Y or impact.y, Z = impact.Z or impact.z }
    end
    if not blocked then dot_show(false); return end   -- nothing to hook onto
    -- ImpactPoint is FVector_NetQuantize: UEVR returns it as a struct with X/Y/Z, not the
    -- x/y/z of a plain FVector (in game 17:51 this crashed the reticle). Accept either.
    local p = dot.hit.ImpactPoint
    local point = { X = p.X or p.x, Y = p.Y or p.y, Z = p.Z or p.z }
    local d = math.sqrt((point.X - start.X) ^ 2 + (point.Y - start.Y) ^ 2 + (point.Z - start.Z) ^ 2)
    dot.actor:K2_SetActorLocation(point, false, {}, true)
    local sc = reticle.dot_scale(d)
    dot.comp:SetWorldScale3D({ X = sc, Y = sc, Z = sc })
    dot_show(true)
end

-- Harpoon mirrors the grapple gun's hand-aim convention: point to hold SecondaryUse/aim,
-- curl the index once to tap PrimaryUse/fire. It remains a one-shot projectile, not a reel tool.
local function step_harpoon()
    local curls, received = ui_finger_curls.R, ui_finger_received_at.R
    local fresh = curls ~= nil and received ~= nil and clock - received <= 0.20
    local pose = validated_pose(uevr.params.vr.get_right_controller_index)
    local native_valid = native_poses_valid({ "R" })
    if not fresh or pose == nil or not native_valid then
        harpoon_aiming, harpoon_point_since, harpoon_fire_until = false, nil, 0
        harpoon_fire_armed = false
        return
    end
    local supporting_curl = curls.middle >= 0.55 and curls.ring >= 0.55 and curls.pinky >= 0.55
    local pointing = curls.index <= 0.28 and supporting_curl
    local index_trigger = curls.index >= 0.72 and supporting_curl
    if pointing then
        harpoon_point_since = harpoon_point_since or clock
        harpoon_fire_armed = true
        harpoon_aiming = true
    elseif index_trigger and harpoon_fire_armed and harpoon_point_since ~= nil
        and clock - harpoon_point_since >= 0.12 then
        harpoon_fire_until = clock + 0.10
        harpoon_aiming = true
        harpoon_fire_armed = false
        harpoon_point_since = nil
        log("harpoon gesture: index-trigger shot")
        pcall(function()
            local source = uevr.params.vr.get_right_joystick_source()
            uevr.params.vr.trigger_haptic_vibration(0, 0.035, 175, 0.50, source)
        end)
    else
        harpoon_point_since = nil
        harpoon_aiming = clock < harpoon_fire_until
    end
end

-- Hook shots trace from PlayerController.GetPlayerViewPoint but launch at BP_HookGunEquipment's
-- Hook component. Compare the camera ray with the expected muzzle-to-trace-point launch vector.
-- GetControlRotation Controller.h:159; GetCameraRotation PlayerCameraManager.h:702;
-- K2_GetComponentLocation/Rotation SceneComponent.h:644/648; K2_GetComponentsByClass Actor.h:3762.
local last_aim_log = -1
local aim_err_logged = false
local function log_gun_aim(pawn)
    if clock - last_aim_log < 1.0 or tool_comp == nil then return end
    last_aim_log = clock
    local ok_rot, cr, vr = pcall(function()
        return pawn.Controller:GetControlRotation(), pawn.Controller.PlayerCameraManager:GetCameraRotation()
    end)
    if not ok_rot or cr == nil or vr == nil then return end -- mocks/actors without the player view
    local hook = hook_mesh(tool_comp:GetOwner())
    local ok_muzzle, muzzle = pcall(function() return hook and hook:K2_GetComponentLocation() end)
    if not ok_muzzle then muzzle = nil end
    local ctrl_yaw, ctrl_pitch = cr.Yaw or cr.y, cr.Pitch or cr.x
    local view_yaw, view_pitch = vr.Yaw or vr.y, vr.Pitch or vr.x
    if ctrl_yaw == nil or ctrl_pitch == nil or view_yaw == nil or view_pitch == nil then
        error("control or view rotation has no yaw/pitch fields")
    end
    local function wrap(a) a = (a + 180) % 360; return a - 180 end
    if muzzle ~= nil and dot.last_launch_target ~= nil then
        local mx, my, mz = muzzle.X or muzzle.x, muzzle.Y or muzzle.y, muzzle.Z or muzzle.z
        local target = dot.last_launch_target
        local dx, dy, dz = target.X - mx, target.Y - my, target.Z - mz
        local launch_yaw = math.deg(math.atan(dy, dx))
        local launch_pitch = math.deg(math.atan(dz, math.sqrt(dx * dx + dy * dy)))
        log(string.format("hook aim: ctrl=%.0f/%.0f view=%.0f/%.0f view_minus_ctrl=%.0f/%.0f launch_minus_view=%.0f/%.0f",
            wrap(ctrl_yaw), wrap(ctrl_pitch), wrap(view_yaw), wrap(view_pitch),
            wrap(view_yaw - ctrl_yaw), wrap(view_pitch - ctrl_pitch),
            wrap(launch_yaw - view_yaw), wrap(launch_pitch - view_pitch)))
    else
        log(string.format("hook aim: ctrl=%.0f/%.0f view=%.0f/%.0f view_minus_ctrl=%.0f/%.0f muzzle=%s target=%s",
            wrap(ctrl_yaw), wrap(ctrl_pitch), wrap(view_yaw), wrap(view_pitch),
            wrap(view_yaw - ctrl_yaw), wrap(view_pitch - ctrl_pitch), tostring(muzzle ~= nil),
            tostring(dot.last_launch_target ~= nil)))
    end
end

-- Config reload and the disabled check happen in the tick before this is called.
local function step(pawn)
    -- Scan each engine tick: a queued press must not transfer to a newly equipped tool.
    local kind, comp = find_tool(pawn.Mesh)
    local id = identity(comp)
    if kind ~= tool or id ~= tool_id then
        log("tool in hand: " .. tostring(kind))
        rebuild()
    end
    tool, tool_comp, tool_id = kind, comp, id
    if tool == "harpoon" then
        step_harpoon()
    else
        harpoon_aiming, harpoon_point_since, harpoon_fire_until = false, nil, 0
        harpoon_fire_armed = true
    end
    local out, hook_state = hook_is_out()
    if tool == "hookgun" and clock - last_hook_diag >= 1.0 then
        last_hook_diag = clock
        log(string.format("hook crank gate: out=%s state=%s tapper=%s queued=%d",
            tostring(out), tostring(hook_state), tapper.phase, tapper.queue))
    end
    if out ~= hook_out then hook_out = out; log(out and "hook out: crank live" or "hook home: crank off"); rebuild() end
    input_active = tool == "melee" or tool == "sickle" or (tool == "hookgun" and hook_out)

    if tool == "hookgun" then
        local oka, erra = pcall(log_gun_aim, pawn)
        if not oka and not aim_err_logged then
            aim_err_logged = true
            log("gun aim diagnostic FAILED: " .. tostring(erra))
        end
    end
    if tool == "hookgun" and not hook_out and cfg.reticle then
        local okd, errd = pcall(dot_update, pawn)
        if not okd then dot_show(false); if not dot.err_logged then dot.err_logged = true; log("reticle FAILED: " .. tostring(errd)) end end
    else
        dot_show(false)
    end

    local vr = uevr.params.vr
    if tool == "hookgun" and hook_out then
        local lpos = raw_pose(vr.get_left_controller_index())
        local rpos, rq = raw_pose(vr.get_right_controller_index())
        local o = cfg.crank_offset
        local off = rotate(rq, { X = o.x, Y = o.y, Z = o.z })
        local pivot = { X = rpos.X + off.X, Y = rpos.Y + off.Y, Z = rpos.Z + off.Z }
        local clicks = crank:update(clock, lpos, pivot, rotate(rq, { X = 1, Y = 0, Z = 0 }), rotate(rq, { X = 0, Y = 1, Z = 0 }))
        if clicks > 0 then tapper:add(clicks); log("crank click x" .. clicks) end
        if clock - last_log >= 1.0 then
            last_log = clock
            local d = { X = lpos.X - pivot.X, Y = lpos.Y - pivot.Y, Z = lpos.Z - pivot.Z }
            log(string.format("crank hand_from_point=%.3fm", math.sqrt(d.X * d.X + d.Y * d.Y + d.Z * d.Z)))
        end
    elseif tool == "melee" or tool == "sickle" then
        local rpos = raw_pose(vr.get_right_controller_index())
        if swing:update(clock, rpos) then tapper:add(1); log("swing -> attack") end
    end
end

uevr.sdk.callbacks.on_pre_engine_tick(ui_scan.perf:wrap("tick", function(_, delta)
    clock = clock + (delta or 0)
    if ui_click_pending ~= nil and clock - ui_click_pending.time > 0.75 then
        log("UI mouse click confirmation timed out: id=" .. tostring(ui_click_pending.id)
            .. "; gesture consumed, no success haptic")
        ui_click_pending = nil
    end
    local pawn = gameapi.local_pawn()
    local mode = pawn and modes.classify(gameapi.class_chain(pawn)) or nil
    local id = identity(pawn)
    if id ~= pawn_id then deactivate(); pawn_id = id end
    if mode ~= active_mode then deactivate(); active_mode = mode end
    refresh_cfg()
    if not cfg.enabled then deactivate(); return end
    if mode == "fishing" then
        local ok, err = pcall(step_fishing, pawn)
        if not ok then
            deactivate()
            if clock - fishing_gesture_error_last_log >= 1 then
                fishing_gesture_error_last_log = clock
                log("fishing gesture FAILED: " .. tostring(err) .. "; gesture input released")
            end
        end
        return
    end
    if mode == "boat" then
        if not supports_wheel_boat(pawn) then
            boat_controls_active = false
            if boat_neutral_lx ~= nil or boat_camera_state ~= nil then deactivate() end
            return
        end
        local ok, err = pcall(step_boat, pawn)
        if not ok then
            reset_boat_calibration()
            boat_controls_active = boat_camera_state == "first_person"
            if clock - boat_gesture_error_last_log >= 1 then
                boat_gesture_error_last_log = clock
                log("boat gesture FAILED: " .. tostring(err) .. "; first-person axes held neutral")
            end
        end
        return
    end
    -- These exact widgets can be open while the game's pawn classifier reports a
    -- non-walking mode. Scan at the helpers' 250 ms cadence in every non-driving mode.
    local dam_ui, dam_scan_ok = is_dam_qte_open()
    local ship_upgrade_ui, ship_scan_ok = is_ship_upgrade_ui_open()
    local water_pump_scan_ok, lockpick_scan_ok, interact_scan_ok
    water_pump_ui_active, water_pump_scan_ok = is_extra_ui_widget_open("water_pump")
    lockpick_ui_active, lockpick_scan_ok = is_extra_ui_widget_open("lockpick")
    interact_qte_ui_active, interact_scan_ok = is_extra_ui_widget_open("interact")
    if not water_pump_ui_active then water_pump_reference_inv, water_pump_reference_pos = nil, nil end
    local ui_scan_unknown = not dam_scan_ok or not ship_scan_ok or not water_pump_scan_ok
        or not lockpick_scan_ok or not interact_scan_ok
    local ui_active = mode == "crafting" or dam_ui or ship_upgrade_ui or water_pump_ui_active
        or lockpick_ui_active or interact_qte_ui_active or ui_scan_unknown
    if ui_active then apply_aim(1) end
    if ui_active ~= ui_gesture_active then
        ui_gesture_active = ui_active
        log(ui_active and string.format("UI gesture active (mode=%s, dam=%s, ship=%s, water_pump=%s, lockpick=%s, interact=%s, scan_unknown=%s)",
            tostring(mode), tostring(dam_ui), tostring(ship_upgrade_ui), tostring(water_pump_ui_active),
            tostring(lockpick_ui_active), tostring(interact_qte_ui_active), tostring(ui_scan_unknown)) or "UI gesture inactive")
    end
    if ui_scan_unknown and not (mode == "crafting" or dam_ui or ship_upgrade_ui or water_pump_ui_active
        or lockpick_ui_active or interact_qte_ui_active) then
        reset_ui_poke()
        clear_lockpick_controls()
        if clock - ui_scan_error_last_log >= 1.0 then
            ui_scan_error_last_log = clock
            log("gesture UI scan uncertain: widget state could not be verified closed; gameplay gestures fail closed until it is readable")
        end
        return
    end
    if lockpick_ui_active then
        reset_ui_poke()
        local ok, err = pcall(step_lockpick)
        if not ok then
            clear_lockpick_controls()
            log("lockpick gesture FAILED: " .. tostring(err) .. "; input neutral")
        end
        return
    end
    clear_lockpick_controls()
    if ui_active then
        if mode == "crafting" or dam_ui or ship_upgrade_ui or water_pump_ui_active then
            local ok, err = pcall(step_crafting, water_pump_ui_active)
            if not ok then log("UI hand cursor FAILED: " .. tostring(err)) end
        end
        if dam_ui or ship_upgrade_ui then
            local poke_ok, poke_err = pcall(step_ui_poke, "mouse")
            if not poke_ok then log("UI index poke FAILED: " .. tostring(poke_err)) end
        elseif interact_qte_ui_active then
            local poke_ok, poke_err = pcall(step_ui_poke, "qte_interact")
            if not poke_ok then log("QTE interact poke FAILED: " .. tostring(poke_err)) end
        end
        return
    end
    ui_gesture_active = false
    if mode ~= "walking" then
        reset_ui_poke()
        if tool ~= nil then log("tool in hand: nil (left walking mode)") end
        deactivate()
        -- Diving, unknown pawns and no pawn: nothing aims with the hand, but M2's transition
        -- write is the hand-aim tuning value. Fishing and boat returned above (M2/boatcontrols own them).
        apply_aim(1)
        return
    end
    -- In the sluice panel view the poke clicks the panel part under the finger instead.
    local world_poke_ok, world_poke_err = pcall(step_ui_poke, ui_scan.panel_view and "panel" or "world_interact")
    if not world_poke_ok then log("World interaction poke FAILED: " .. tostring(world_poke_err)) end
    local ok, err = pcall(step, pawn)
    if not ok then deactivate(); log("FAILED: " .. tostring(err)) end
    if ok then
        local okg, blocked = pcall(step_guard, pawn)
        if okg then
            local was_guarding = guarding
            if blocked ~= was_guarding then
                log(blocked and "guard held" or "guard released")
                rebuild()
                if was_guarding then guard_release_until = clock + 0.1 end
            end
            guarding = blocked
            input_active = input_active or blocked
        else
            guarding = false
            log("guard gesture FAILED: " .. tostring(blocked))
        end
    end
    if clock - (ui_scan.panel_checked or -math.huge) >= 0.25 then
        ui_scan.panel_checked = clock
        local okpc, pc = pcall(function() return uevr.api:get_player_controller(0) end)
        local actor = okpc and gameapi.puzzle_panel_view(pc) or nil
        local panel = actor ~= nil
        if panel ~= (ui_scan.panel_view or false) then log(panel and "sluice panel view: game aim" or "sluice panel view left") end
        if not panel then ui_scan.step_panel(nil) end -- drop our highlight on the way out
        -- The X press that opened the panel may still be held: wait for its release first.
        if panel and not ui_scan.panel_view then ui_scan.panel.edge.was = true end
        ui_scan.panel_view = panel
        ui_scan.panel.actor = actor
    end
    if ui_scan.panel_view then ui_scan.step_panel(ui_scan.panel.actor) end
    apply_aim(wanted_aim(false))
end))

-- Copy the steering-wheel actor's post-game rotation to its separately spawned cosmetic,
-- matching BP_ShipSteeringWheel.ReceiveTick.
-- Run after the boat Blueprint tick so its cosmetic tick cannot leave the overlay behind.
-- Fingertip targeting. Runs after the game's tick so its own trace (TraceInterval) can't
-- overwrite our pick before the next pre-tick reads it. Walking mode, no aimed tool only.
ui_scan.step_finger = function(pawn)
    local fa, finger = ui_scan.fingeraim, ui_scan.finger
    local vr = uevr.params.vr
    local picked, side_picked
    for _, side in ipairs({ "L", "R" }) do
        local curls, received = ui_finger_curls[side], ui_finger_received_at[side]
        if picked == nil and received ~= nil and clock - received <= 0.20 and fa.pointing(curls) then
            local hand_p, hand_q = validated_pose(side == "L" and vr.get_left_controller_index
                or vr.get_right_controller_index)
            local hmd_p, hmd_q = validated_hmd_pose()
            local pcm = pawn.Controller.PlayerCameraManager
            local l, r = pcm:GetCameraLocation(), pcm:GetCameraRotation()
            if hand_p ~= nil and hmd_p ~= nil and l ~= nil and r ~= nil then
                local origin, dir = fa.to_world({ X = l.x, Y = l.y, Z = l.z },
                    { Pitch = r.x, Yaw = r.y, Roll = r.z }, hmd_p, hmd_q, hand_p, hand_q)
                if origin ~= nil then
                    local list, locs = gameapi.interactables_in_range(pawn), {}
                    for i, e in ipairs(list) do locs[i] = e.loc end
                    local i = fa.pick(origin, dir, locs, cfg.finger_cone_deg or 10,
                        gameapi.search_range(pawn) or 300)
                    if i ~= nil then picked, side_picked = list[i].comp, side end
                end
            end
        end
    end
    if picked ~= nil and gameapi.set_current_interactable(pawn, picked) then
        if picked ~= finger.comp or side_picked ~= finger.side then
            local ok, name = pcall(function() return picked:get_full_name() end)
            log("finger pick " .. side_picked .. " " .. (ok and tostring(name) or "?"))
        end
        finger.comp, finger.side = picked, side_picked
    else
        finger.comp, finger.side = nil, nil
    end
end
uevr.sdk.callbacks.on_post_engine_tick(ui_scan.perf:wrap("finger", function()
    -- Panel view: the PCM is the panel camera, and the panel's own finger aim takes over.
    if not cfg.enabled or active_mode ~= "walking" or ui_scan.AIMED_TOOLS[tool] or ui_scan.panel_view then
        ui_scan.finger.comp, ui_scan.finger.side = nil, nil
        return
    end
    local pawn = gameapi.local_pawn()
    if pawn == nil then ui_scan.finger.comp = nil; return end
    local ok, err = pcall(ui_scan.step_finger, pawn)
    if not ok then
        ui_scan.finger.comp, ui_scan.finger.side = nil, nil
        if clock - (ui_scan.finger_err_at or -math.huge) >= 1 then
            ui_scan.finger_err_at = clock
            log("finger pick FAILED: " .. tostring(err))
        end
    end
end))

uevr.sdk.callbacks.on_post_calculate_stereo_view_offset(ui_scan.perf:wrap("stereo", function(_, view_index, _, position, rotation)
    if view_index == 0 and ui_scan.panel_view and position ~= nil and rotation ~= nil then
        -- UEVR passes the rotator as a vector: x=pitch, y=yaw, z=roll (diag_sluice, live 2026-12-03).
        ui_scan.panel.eye_pos = { X = position.x, Y = position.y, Z = position.z }
        ui_scan.panel.eye_rot = { Pitch = rotation.x, Yaw = rotation.y, Roll = rotation.z }
    end
    if view_index ~= 0 or active_mode ~= "boat" then return end
    local pawn = gameapi.local_pawn()
    if pawn ~= nil and supports_wheel_boat(pawn) then sync_cosmetic_wheel(pawn) end
end))

-- The virtual press: while a tap is down the right trigger reads fully pressed; during the gap
-- between taps it reads released, so taps stay distinct even over a held trigger. Otherwise the
-- player's own trigger passes through untouched.
uevr.sdk.callbacks.on_xinput_get_state(function(retval, user_index, state)
    if user_index ~= 0 or state == nil then return end
    -- Frame X reaches the game as Xbox X (0x4000, frame-plugin-phase2). Read only; the press
    -- still passes through, and step_panel acts on its rising edge in the tick.
    if ui_scan.panel_view then ui_scan.panel.x_down = ((state.Gamepad.wButtons or 0) & 0x4000) ~= 0 end
    -- BP_SmallBoat_V2 routes IA_BoatLook straight into AddControllerYawInput/PitchInput.
    -- In the tracked first-person helm, right-stick camera rotation turns the boat-relative
    -- controller frame underneath the hands. Keep HMD look active and suppress only this
    -- gamepad look axis until the player returns to third-person.
    if active_mode == "boat" and boat_camera_state == "first_person" then
        state.Gamepad.sThumbRX, state.Gamepad.sThumbRY = 0, 0
        if not boat_camera_look_suppressed then
            boat_camera_look_suppressed = true
            log("boat first-person right-stick look suppressed; use head tracking to look")
        end
    else
        boat_camera_look_suppressed = false
    end
    if fishing_fish_id ~= nil then
        local gamepad = state.Gamepad
        if fishing_axis_x ~= 0 then gamepad.sThumbLX = math.floor(fishing_axis_x * 32767) end
        if fishing_qte_tag == "QTE.Type.DirectionalDrag" and (fishing_axis_x ~= 0 or fishing_axis_y ~= 0) then
            gamepad.sThumbLX = math.floor(fishing_axis_x * 32767)
            gamepad.sThumbLY = math.floor(fishing_axis_y * 32767)
        end
    end
    if boat_controls_active then
        state.Gamepad.sThumbLX = math.floor(boat_axis_x * 32767)
        state.Gamepad.sThumbLY = math.floor(boat_axis_y * 32767)
        return
    end
    if lockpick_controls_active then
        state.Gamepad.sThumbLX = math.floor(lockpick_axis * 32767)
        state.Gamepad.sThumbLY = 0
        if lockpick_interact_held then
            -- IA_QTE_Interact is the lock's hold-to-turn action; A is the existing QTE
            -- confirmation input. Preserve any physical buttons already present.
            state.Gamepad.wButtons = (state.Gamepad.wButtons or 0) | 0x1000
        end
        return
    end
    if clock < ui_qte_interact_until then
        state.Gamepad.wButtons = (state.Gamepad.wButtons or 0) | 0x1000
    end
    if harpoon_aiming then
        -- Character mapping: left trigger holds aim, right trigger fires a short primary-use tap.
        state.Gamepad.bLeftTrigger = 255
        if clock < harpoon_fire_until then state.Gamepad.bRightTrigger = 255 end
        return
    end
    if guarding then
        -- IMC_CharacterMapping: SecondaryUse is the left trigger. The sickle block ability
        -- waits for input release; do not send PrimaryUse here or this gesture attacks instead.
        state.Gamepad.bLeftTrigger = 255
        return
    end
    if fishing_reeling then
        state.Gamepad.bRightTrigger = 255
        return
    end
    if fishing_cast_held then
        state.Gamepad.bRightTrigger = 255
        return
    end
    if clock < fishing_hook_set_until then
        state.Gamepad.bRightTrigger = 255
        return
    end
    if clock < guard_release_until then state.Gamepad.bLeftTrigger = 0; return end
    if not input_active then
        if tapper_trigger_down then
            state.Gamepad.bRightTrigger = 0
            tapper_trigger_down = false
            log("crank trigger released (gesture inactive)")
        end
        return
    end
    local down = tapper:pressed(clock)
    if down then
        state.Gamepad.bRightTrigger = 255
        if not tapper_trigger_down then log("crank trigger down"); tapper_trigger_down = true end
    else
        if tapper_trigger_down or tapper.phase == "gap" then state.Gamepad.bRightTrigger = 0 end
        if tapper_trigger_down then log("crank trigger released"); tapper_trigger_down = false end
    end
end)

uevr.sdk.callbacks.on_script_reset(function()
    deactivate()
    if dot.actor ~= nil then pcall(function() dot.actor:K2_DestroyActor() end) end
    tool, tool_comp, hook_out = nil, nil, false
end)
