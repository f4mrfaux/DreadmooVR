-- Index-finger poke detector shared by the UI, world and sluice pokes. Pure: positions in metres
-- (raw SteamVR pose), forward a unit vector (controller -Z at the start of the motion).
local poke = {}

poke.MIN_TRAVEL = 0.04     -- m along forward (unchanged from the inline check, 2026-12-03)
poke.MIN_SPEED = 0.10      -- m/s average along forward (unchanged)
-- New 2026-12-03: sideways travel may be at most this fraction of the forward travel, so sweeping
-- the arm across a panel while pointing is not a poke.
poke.MAX_SIDE_RATIO = 0.6

-- Returns jab (bool), forward travel (m), sideways travel (m), speed (m/s).
function poke.measure(start, now, forward, dt)
    if start == nil or now == nil or forward == nil or dt == nil or dt <= 0 then return false, 0, 0, 0 end
    local dx, dy, dz = now.X - start.X, now.Y - start.Y, now.Z - start.Z
    local travel = dx * forward.X + dy * forward.Y + dz * forward.Z
    local sx, sy, sz = dx - travel * forward.X, dy - travel * forward.Y, dz - travel * forward.Z
    local side = math.sqrt(sx * sx + sy * sy + sz * sz)
    local speed = travel / dt
    local jab = travel >= poke.MIN_TRAVEL and speed >= poke.MIN_SPEED and side <= poke.MAX_SIDE_RATIO * travel
    return jab, travel, side, speed
end

function poke.is_jab(start, now, forward, dt)
    return (poke.measure(start, now, forward, dt))
end

return poke
