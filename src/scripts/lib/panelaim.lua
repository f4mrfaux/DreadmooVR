-- Head aim for the sluice (water puzzle) panel. The panel's own hover and click trace straight
-- out of its Camera component's forward (BP_WaterPuzzle_RemoteController.TraceLineFromCamera),
-- which ignores the HMD, so in VR it never hits a button. This picks the part the eye ray points
-- at instead; m3 highlights it and calls the panel's own *_Clicked function.
local panelaim = {}

panelaim.PARTS = { "ArrowBack", "ArrowForward", "SwitchTrigger" }
-- 2026-12-03 log: the looked-at part sat 0.3-2.4 deg off the eye ray, the others 16-25 deg.
panelaim.CONE_DEG = 8
panelaim.KEEP_DEG = 11 -- the current pick holds a little longer, so it does not flicker at the edge
-- Finger ray: the world-interactable finger cone (cfg.finger_cone_deg default), held a bit longer.
panelaim.FINGER_CONE_DEG = 10
panelaim.FINGER_KEEP_DEG = 14

local CLICK = {
    ArrowBack = "ArrowBack_Clicked",
    ArrowForward = "ArrowForward_Clicked",
    SwitchTrigger = "Switch_Clicked",
}

local function forward_of(r)
    local rad = math.pi / 180
    local cp = math.cos(r.Pitch * rad)
    return { X = cp * math.cos(r.Yaw * rad), Y = cp * math.sin(r.Yaw * rad), Z = math.sin(r.Pitch * rad) }
end

-- Degrees between unit direction d from origin and target.
local function angle_to(origin, d, target)
    local fx, fy, fz = d.X, d.Y, d.Z
    local vx, vy, vz = target.X - origin.X, target.Y - origin.Y, target.Z - origin.Z
    local len = math.sqrt(vx * vx + vy * vy + vz * vz)
    if len < 1e-6 then return nil end
    local c = (fx * vx + fy * vy + fz * vz) / len
    return math.deg(math.acos(math.max(-1, math.min(1, c))))
end

-- parts: { { name = string, loc = {X,Y,Z} or nil }, ... }. Returns the name of the part closest
-- to the eye ray within CONE_DEG (KEEP_DEG for prev), or nil.
local function closest(origin, d, parts, prev, cone, keep)
    local best, best_a
    for _, p in ipairs(parts or {}) do
        local a = p.loc and angle_to(origin, d, p.loc)
        if a ~= nil and a <= (p.name == prev and keep or cone) and (best_a == nil or a < best_a) then
            best, best_a = p.name, a
        end
    end
    return best
end

function panelaim.pick(eye_pos, eye_rot, parts, prev)
    if eye_pos == nil or eye_rot == nil then return nil end
    return closest(eye_pos, forward_of(eye_rot), parts, prev, panelaim.CONE_DEG, panelaim.KEEP_DEG)
end

-- Same for the index finger's ray (origin in cm, dir a unit vector, from fingeraim.to_world).
function panelaim.pick_ray(origin, dir, parts, prev)
    if origin == nil or dir == nil then return nil end
    return closest(origin, dir, parts, prev, panelaim.FINGER_CONE_DEG, panelaim.FINGER_KEEP_DEG)
end

function panelaim.click_function(name) return CLICK[name] end

-- IA_PanelElementClick's own guard (ubergraph 755). Unreadable flags fail closed.
function panelaim.can_click(wheel_rotating, animation_playing)
    return wheel_rotating == false and animation_playing == false
end

-- Rising-edge detector: press(down) is true only on the first poll the button is down.
function panelaim.edge()
    return {
        was = false,
        press = function(self, down)
            local rose = down and not self.was
            self.was = down and true or false
            return rose and true or false
        end,
    }
end

return panelaim
