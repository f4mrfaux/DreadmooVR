-- Fingertip aim (pure): is a hand pointing, where does its index ray run in the world, and
-- which interactable does it point at. No uevr access; m3_gestures.lua feeds it poses.
local fingeraim = {}

-- Same thresholds as the left-hand world poke (m3 step_ui_poke before 2026-12-02).
function fingeraim.pointing(curls)
    return curls ~= nil and curls.index ~= nil and curls.index <= 0.28 and curls.middle >= 0.55
        and curls.ring >= 0.55 and curls.pinky >= 0.55
end

local function rotate(q, v)   -- v' = q v q*
    local x, y, z, w = q.x, q.y, q.z, q.w
    local tx, ty, tz = 2 * (y * v.Z - z * v.Y), 2 * (z * v.X - x * v.Z), 2 * (x * v.Y - y * v.X)
    return { X = v.X + w * tx + (y * tz - z * ty), Y = v.Y + w * ty + (z * tx - x * tz), Z = v.Z + w * tz + (x * ty - y * tx) }
end
local function conj(q) return { x = -q.x, y = -q.y, z = -q.z, w = q.w } end

-- OpenVR local (x right, y up, -z forward) -> UE local (X forward, Y right, Z up).
local function to_ue(v) return -v.Z, v.X, v.Y end

-- UE rotator axes (FRotationTranslationMatrix): local (X fwd, Y right, Z up) -> world.
local function rotator_apply(r, fx, ry, uz)
    local rad = math.pi / 180
    local sp, cp = math.sin(r.Pitch * rad), math.cos(r.Pitch * rad)
    local sy, cy = math.sin(r.Yaw * rad), math.cos(r.Yaw * rad)
    local sr, cr = math.sin(r.Roll * rad), math.cos(r.Roll * rad)
    local f = { cp * cy, cp * sy, sp }
    local rt = { sr * sp * cy - cr * sy, sr * sp * sy + cr * cy, -sr * cp }
    local up = { -(cr * sp * cy + sr * sy), cy * sr - cr * sp * sy, cr * cp }
    return { X = fx * f[1] + ry * rt[1] + uz * up[1],
             Y = fx * f[2] + ry * rt[2] + uz * up[2],
             Z = fx * f[3] + ry * rt[3] + uz * up[3] }
end

-- UEVR's camera is the HMD pose in the world, so the camera frame stands in for the HMD frame:
-- express the hand relative to the HMD, then place that in the world through the camera.
function fingeraim.to_world(cam_loc, cam_rot, hmd_p, hmd_q, hand_p, hand_q)
    if cam_loc == nil or cam_rot == nil or hmd_p == nil or hmd_q == nil or hand_p == nil or hand_q == nil then return nil end
    if math.abs(hmd_p.X) < 0.05 and math.abs(hmd_p.Y) < 0.05 and math.abs(hmd_p.Z) < 0.05 then return nil end
    local inv = conj(hmd_q)
    local rel = rotate(inv, { X = hand_p.X - hmd_p.X, Y = hand_p.Y - hmd_p.Y, Z = hand_p.Z - hmd_p.Z })
    local fwd = rotate(inv, rotate(hand_q, { X = 0, Y = 0, Z = -1 }))
    local px, py, pz = to_ue(rel)
    local o = rotator_apply(cam_rot, px * 100, py * 100, pz * 100)
    local d = rotator_apply(cam_rot, to_ue(fwd))
    local len = math.sqrt(d.X * d.X + d.Y * d.Y + d.Z * d.Z)
    if len < 1e-6 then return nil end
    return { X = cam_loc.X + o.X, Y = cam_loc.Y + o.Y, Z = cam_loc.Z + o.Z },
        { X = d.X / len, Y = d.Y / len, Z = d.Z / len }
end

-- Smallest angle to the ray inside the cone and range; a tie goes to the nearer one.
function fingeraim.pick(origin, dir, candidates, cone_deg, range_cm)
    local best, best_angle, best_dist = nil, nil, nil
    local cos_limit = math.cos(cone_deg * math.pi / 180)
    for i, c in ipairs(candidates) do
        local vx, vy, vz = c.X - origin.X, c.Y - origin.Y, c.Z - origin.Z
        local dist = math.sqrt(vx * vx + vy * vy + vz * vz)
        if dist > 1e-6 and dist <= range_cm then
            local cosv = (vx * dir.X + vy * dir.Y + vz * dir.Z) / dist
            if cosv >= cos_limit then
                local angle = math.acos(math.min(1, cosv))
                if best == nil or angle < best_angle - 1e-9
                    or (math.abs(angle - best_angle) <= 1e-9 and dist < best_dist) then
                    best, best_angle, best_dist = i, angle, dist
                end
            end
        end
    end
    return best
end

return fingeraim
