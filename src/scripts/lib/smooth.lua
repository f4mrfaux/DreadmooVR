-- Pure smoothing helpers for the rendered avatar (never the HMD view).
--
-- One Euro filter (Casiez, Roussel, Vogel, CHI 2012): a low-pass whose cutoff rises with speed.
-- At rest it removes tracking jitter; during fast motion it barely lags. Positions are in
-- centimetres; speed for the cutoff is converted to metres per second so `beta` reads naturally.
local smooth = {}

local function alpha(cutoff_hz, dt)
    local tau = 1 / (2 * math.pi * cutoff_hz)
    return 1 / (1 + tau / dt)
end

-- cfg: { min_hz, beta, d_hz }. min_hz <= 0 disables filtering (output = input).
function smooth.euro_vec(cfg)
    local f = { x = nil, dx = { X = 0, Y = 0, Z = 0 } }
    function f.reset() f.x, f.dx = nil, { X = 0, Y = 0, Z = 0 } end
    function f.step(v, dt)
        if cfg.min_hz <= 0 or f.x == nil or dt <= 0 or dt > 0.25 then
            f.x, f.dx = { X = v.X, Y = v.Y, Z = v.Z }, { X = 0, Y = 0, Z = 0 }
            return f.x
        end
        local ad = alpha(cfg.d_hz or 1.0, dt)
        local d = { X = (v.X - f.x.X) / dt, Y = (v.Y - f.x.Y) / dt, Z = (v.Z - f.x.Z) / dt }
        f.dx = { X = f.dx.X + (d.X - f.dx.X) * ad, Y = f.dx.Y + (d.Y - f.dx.Y) * ad, Z = f.dx.Z + (d.Z - f.dx.Z) * ad }
        local speed_ms = math.sqrt(f.dx.X ^ 2 + f.dx.Y ^ 2 + f.dx.Z ^ 2) / 100
        local a = alpha(cfg.min_hz + cfg.beta * speed_ms, dt)
        f.x = { X = f.x.X + (v.X - f.x.X) * a, Y = f.x.Y + (v.Y - f.x.Y) * a, Z = f.x.Z + (v.Z - f.x.Z) * a }
        f.last_alpha = a
        return f.x
    end
    return f
end

-- Unreal FRotator (degrees) <-> unit quaternion, matching FRotator::Quaternion().
function smooth.rot_to_quat(p, y, r)
    local DR = math.pi / 360
    local sp, cp = math.sin(p * DR), math.cos(p * DR)
    local sy, cy = math.sin(y * DR), math.cos(y * DR)
    local sr, cr = math.sin(r * DR), math.cos(r * DR)
    return { x = cr * sp * sy - sr * cp * cy, y = -cr * sp * cy - sr * cp * sy,
             z = cr * cp * sy - sr * sp * cy, w = cr * cp * cy + sr * sp * sy }
end

function smooth.quat_to_rot(q)
    local RD = 180 / math.pi
    local sing = q.z * q.x - q.w * q.y
    local yaw_y = 2 * (q.w * q.z + q.x * q.y)
    local yaw_x = 1 - 2 * (q.y * q.y + q.z * q.z)
    local yaw = math.atan(yaw_y, yaw_x) * RD
    local p, r
    if sing < -0.4999995 then
        p = -90; r = -yaw - 2 * math.atan(q.x, q.w) * RD
    elseif sing > 0.4999995 then
        p = 90; r = yaw - 2 * math.atan(q.x, q.w) * RD
    else
        p = math.asin(2 * sing) * RD
        r = math.atan(-2 * (q.w * q.x + q.y * q.z), 1 - 2 * (q.x * q.x + q.y * q.y)) * RD
    end
    r = (r + 180) % 360 - 180
    return p, yaw, r
end

-- Shortest-path normalized lerp between unit quaternions (fine for the small per-frame steps a
-- smoothing filter takes).
function smooth.nlerp(a, b, t)
    local d = a.x * b.x + a.y * b.y + a.z * b.z + a.w * b.w
    local s = d < 0 and -1 or 1
    local q = { x = a.x + (s * b.x - a.x) * t, y = a.y + (s * b.y - a.y) * t,
                z = a.z + (s * b.z - a.z) * t, w = a.w + (s * b.w - a.w) * t }
    local n = math.sqrt(q.x * q.x + q.y * q.y + q.z * q.z + q.w * q.w)
    return { x = q.x / n, y = q.y / n, z = q.z / n, w = q.w / n }
end

return smooth
