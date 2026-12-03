local panelaim = require("panelaim")

-- Eye at the origin looking down +X. Parts about 95 cm away, as in the 2026-12-03 sluice log.
local EYE = { X = 0, Y = 0, Z = 0 }
local FWD = { Pitch = 0, Yaw = 0, Roll = 0 }
local function at_deg(yaw_deg)
    local r = math.rad(yaw_deg)
    return { X = 95 * math.cos(r), Y = 95 * math.sin(r), Z = 0 }
end
local PARTS = {
    { name = "ArrowBack", loc = at_deg(1) },
    { name = "ArrowForward", loc = at_deg(20) },
    { name = "SwitchTrigger", loc = at_deg(-18) },
}

return {
    pick_closest_inside_cone = function()
        assert(panelaim.pick(EYE, FWD, PARTS, nil) == "ArrowBack")
        assert(panelaim.pick(EYE, { Pitch = 0, Yaw = 19, Roll = 0 }, PARTS, nil) == "ArrowForward")
    end,
    pick_nil_outside_cone = function()
        assert(panelaim.pick(EYE, { Pitch = 0, Yaw = 10, Roll = 0 }, PARTS, nil) == nil)
        assert(panelaim.pick(EYE, { Pitch = 40, Yaw = 0, Roll = 0 }, PARTS, nil) == nil)
    end,
    pick_keeps_previous_a_little_longer = function()
        -- 9 deg from ArrowBack: outside the 8 deg cone, inside the 11 deg keep.
        local r = { Pitch = 0, Yaw = 10, Roll = 0 }
        assert(panelaim.pick(EYE, r, PARTS, nil) == nil)
        assert(panelaim.pick(EYE, r, PARTS, "ArrowBack") == "ArrowBack")
    end,
    pick_ignores_missing_locations = function()
        assert(panelaim.pick(EYE, FWD, { { name = "ArrowBack", loc = nil } }, nil) == nil)
        assert(panelaim.pick(nil, FWD, PARTS, nil) == nil)
    end,
    ray_pick_closest_inside_finger_cone = function()
        -- Hand 40 cm below the eye, pointing straight at ArrowForward.
        local o = { X = 0, Y = 0, Z = -40 }
        local t = at_deg(20)
        local dx, dy, dz = t.X - o.X, t.Y - o.Y, t.Z - o.Z
        local len = math.sqrt(dx * dx + dy * dy + dz * dz)
        assert(panelaim.pick_ray(o, { X = dx / len, Y = dy / len, Z = dz / len }, PARTS, nil) == "ArrowForward")
    end,
    ray_pick_nil_outside_and_keeps_previous = function()
        -- Straight down +X from the eye: 12 deg off ArrowBack's neighbours is the test below.
        local d = { X = math.cos(math.rad(12)), Y = math.sin(math.rad(12)), Z = 0 }
        -- ArrowBack (1 deg) is 11 deg away, ArrowForward (20 deg) 8 deg: picks ArrowForward.
        assert(panelaim.pick_ray(EYE, d, PARTS, nil) == "ArrowForward")
        local d2 = { X = math.cos(math.rad(-6)), Y = math.sin(math.rad(-6)), Z = 0 }
        -- ArrowBack 7, SwitchTrigger 12: inside the 10 deg cone only ArrowBack.
        assert(panelaim.pick_ray(EYE, d2, PARTS, nil) == "ArrowBack")
        local d3 = { X = math.cos(math.rad(13)), Y = math.sin(math.rad(13)), Z = 0 }
        -- ArrowBack 12 (outside 10, inside the 14 keep), ArrowForward 7: nearest wins anyway.
        assert(panelaim.pick_ray(EYE, d3, PARTS, "ArrowBack") == "ArrowForward")
        local up = { X = math.cos(math.rad(12)), Y = 0, Z = math.sin(math.rad(12)) }
        -- 12 deg above ArrowBack only: nil fresh, held when it was the pick.
        assert(panelaim.pick_ray(EYE, up, PARTS, nil) == nil)
        assert(panelaim.pick_ray(EYE, up, PARTS, "ArrowBack") == "ArrowBack")
        assert(panelaim.pick_ray(nil, up, PARTS, nil) == nil)
    end,
    describe_ray_reports_angles = function()
        local d = { X = math.cos(math.rad(20)), Y = math.sin(math.rad(20)), Z = 0 }
        local s = panelaim.describe_ray(EYE, d, PARTS, { X = 0, Y = 0, Z = 10 })
        assert(s:find("yaw=20.0 pitch=0.0", 1, true), s)
        assert(s:find("from_eye=10cm", 1, true), s)
        assert(s:find("ArrowForward=0.0(y20,p0)", 1, true), s)
        assert(s:find("ArrowBack=19.0", 1, true), s)
        assert(panelaim.describe_ray(nil, d, PARTS, nil) == "no ray")
    end,
    click_function_per_part = function()
        assert(panelaim.click_function("ArrowBack") == "ArrowBack_Clicked")
        assert(panelaim.click_function("ArrowForward") == "ArrowForward_Clicked")
        assert(panelaim.click_function("SwitchTrigger") == "Switch_Clicked")
        assert(panelaim.click_function("Other") == nil)
    end,
    click_on_rising_edge_only = function()
        local e = panelaim.edge()
        assert(e:press(false) == false)
        assert(e:press(true) == true)
        assert(e:press(true) == false)
        assert(e:press(false) == false)
        assert(e:press(true) == true)
    end,
    click_blocked_while_panel_busy = function()
        assert(panelaim.can_click(false, false))
        assert(not panelaim.can_click(true, false))
        assert(not panelaim.can_click(false, true))
        assert(not panelaim.can_click(nil, nil)) -- unreadable: fail closed
    end,
}
