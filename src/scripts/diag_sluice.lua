-- Read-only diagnostic for the sluice (water puzzle) panel. While the player controller's view
-- target is a BP_WaterPuzzle_RemoteController, it logs twice a second:
--   * HMD yaw in tracking space vs the rendered eye yaw (rot0) and the panel Camera's world and
--     relative rotation, world scale and actor scale -> which way head yaw reaches the view
--   * CachedCameraRotation / CameraZeroRotation / CamTiltAngles / bGamepadMode (stick tilt state)
--   * the angle between the eye's forward ray and each clickable part (ArrowBack, ArrowForward,
--     SwitchTrigger) -> whether head aim can tell them apart
--   * eye distance to the pawn (body clipping)
-- Engine calls (UE 5.6 headers): Controller.h:250 GetViewTarget; SceneComponent.h:644
-- K2_GetComponentLocation, :648 K2_GetComponentRotation, :652 K2_GetComponentScale;
-- Actor.h:1700 GetActorScale3D.
local diag = {}

local PART_NAMES = { "ArrowBack", "ArrowForward", "SwitchTrigger" }

function diag.is_puzzle_chain(chain)
    for _, n in ipairs(chain or {}) do
        if n == "BP_WaterPuzzle_RemoteController_C" then return true end
    end
    return false
end

-- Degrees between the forward of rotator r (Pitch/Yaw in degrees) from origin and target.
function diag.angle_to(origin, r, target)
    local rad = math.pi / 180
    local cp = math.cos(r.Pitch * rad)
    local f = { cp * math.cos(r.Yaw * rad), cp * math.sin(r.Yaw * rad), math.sin(r.Pitch * rad) }
    local v = { target.X - origin.X, target.Y - origin.Y, target.Z - origin.Z }
    local len = math.sqrt(v[1] * v[1] + v[2] * v[2] + v[3] * v[3])
    if len < 1e-6 then return nil, 0 end
    local c = (f[1] * v[1] + f[2] * v[2] + f[3] * v[3]) / len
    return math.deg(math.acos(math.max(-1, math.min(1, c)))), len
end

-- Yaw (degrees) of an OpenVR quaternion's forward (-Z) about the tracking up axis (+Y).
function diag.hmd_yaw(q)
    local x, y, z, w = q.x, q.y, q.z, q.w
    local fx = -(2 * (x * z + w * y))
    local fz = -(1 - 2 * (x * x + y * y))
    return math.deg(math.atan(-fx, -fz))
end

if uevr == nil or uevr.params == nil or uevr.sdk == nil then return diag end -- desk tests

local gameapi = require("lib/gameapi")
local fn = uevr.params.functions
local function log(msg) pcall(fn.log_info, "[DreadmoorVR sluice] " .. msg) end
local function v3(v) return v and { X = v.X or v.x, Y = v.Y or v.y, Z = v.Z or v.z } or nil end
local function r3(r) return r and { Pitch = r.Pitch or r.pitch, Yaw = r.Yaw or r.yaw, Roll = r.Roll or r.roll } or nil end
local function vt_(v) return v and string.format("%.1f,%.1f,%.1f", v.X, v.Y, v.Z) or "?" end
local function rt_(r) return r and string.format("%.1f,%.1f,%.1f", r.Pitch, r.Yaw, r.Roll) or "?" end
local function get(f) local ok, v = pcall(f); if ok then return v end return nil end

local eye_pos, eye_rot
uevr.sdk.callbacks.on_post_calculate_stereo_view_offset(function(_, view_index, _, position, rotation)
    if view_index ~= 0 then return end
    pcall(function()
        eye_pos = { X = position.x, Y = position.y, Z = position.z }
        -- UEVR passes the rotator as a vector: x=pitch, y=yaw, z=roll (m2 stereo diag).
        eye_rot = { Pitch = rotation.x, Yaw = rotation.y, Roll = rotation.z }
    end)
end)

local in_puzzle, acc = false, 0
local function sample()
    local pc = uevr.api:get_player_controller(0)
    local vt = pc and get(function() return pc:GetViewTarget() end)
    local now = vt ~= nil and diag.is_puzzle_chain(gameapi.class_chain(vt))
    if now ~= in_puzzle then
        in_puzzle = now
        log(now and ("entered panel view " .. tostring(get(function() return vt:get_full_name() end))) or "left panel view")
    end
    if not now then return end
    local cam = get(function() return vt.Camera end)
    local q = get(function()
        local p, rq = UEVR_Vector3f.new(), UEVR_Quaternionf.new()
        uevr.params.vr.get_pose(uevr.params.vr.get_hmd_index(), p, rq)
        return { x = rq.x, y = rq.y, z = rq.z, w = rq.w }
    end)
    local cached = r3(get(function() return vt.CachedCameraRotation end))
    local zero = r3(get(function() return vt.CameraZeroRotation end))
    local tilt = get(function() local t = vt.CamTiltAngles; return string.format("%.1f,%.1f", t.X or t.x, t.Y or t.y) end)
    log(string.format("hmd_yaw=%.1f eye_rot=(%s) cam_world=(%s) cam_rel=(%s) cam_scale=(%s) actor_scale=(%s) actor_rot=(%s) cached=(%s) zero=(%s) tilt=%s gamepad=%s wheel=%s anim=%s",
        q and diag.hmd_yaw(q) or 0/0, rt_(eye_rot),
        rt_(r3(get(function() return cam:K2_GetComponentRotation() end))),
        rt_(r3(get(function() return cam.RelativeRotation end))),
        vt_(v3(get(function() return cam:K2_GetComponentScale() end))),
        vt_(v3(get(function() return vt:GetActorScale3D() end))),
        rt_(r3(get(function() return vt:K2_GetActorRotation() end))),
        rt_(cached), rt_(zero), tostring(tilt),
        tostring(get(function() return vt.bGamepadMode end)),
        tostring(get(function() return vt.bWheelRotating end)),
        tostring(get(function() return vt.bInteractionAnimationPlaying end))))
    if eye_pos and eye_rot then
        local parts = {}
        for _, name in ipairs(PART_NAMES) do
            local loc = v3(get(function() return vt[name]:K2_GetComponentLocation() end))
            if loc then
                local a, d = diag.angle_to(eye_pos, eye_rot, loc)
                parts[#parts + 1] = string.format("%s=%.1fdeg@%.0fcm", name, a or -1, d)
            else
                parts[#parts + 1] = name .. "=?"
            end
        end
        local pawn = gameapi.local_pawn()
        local ploc = pawn and v3(get(function() return pawn:K2_GetActorLocation() end))
        local pd = ploc and math.sqrt((ploc.X - eye_pos.X) ^ 2 + (ploc.Y - eye_pos.Y) ^ 2) or -1
        log("head aim " .. table.concat(parts, " ") .. string.format(" eye=(%s) pawn_xy_dist=%.0fcm", vt_(eye_pos), pd))
    end
end

uevr.sdk.callbacks.on_pre_engine_tick(function(_, delta)
    acc = acc + (delta or 0)
    if acc < 0.5 then return end
    acc = 0
    local ok, err = pcall(sample)
    if not ok then log("sample error: " .. tostring(err)) end
end)

log("loaded")
return diag
