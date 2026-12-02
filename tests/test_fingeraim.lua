local fingeraim = require("fingeraim")

local function near(a, b) return math.abs(a - b) < 1e-6 end
local ID = { x = 0, y = 0, z = 0, w = 1 }
local ZERO_ROT = { Pitch = 0, Yaw = 0, Roll = 0 }

return {
    pointing_thresholds = function()
        assert(fingeraim.pointing({ index = 0.2, middle = 0.6, ring = 0.6, pinky = 0.6 }))
        assert(not fingeraim.pointing({ index = 0.3, middle = 0.6, ring = 0.6, pinky = 0.6 }))
        assert(not fingeraim.pointing({ index = 0.2, middle = 0.5, ring = 0.6, pinky = 0.6 }))
        assert(not fingeraim.pointing(nil))
    end,
    to_world_identity_forward = function()
        local o, d = fingeraim.to_world({ X = 0, Y = 0, Z = 0 }, ZERO_ROT,
            { X = 0, Y = 1.6, Z = 0 }, ID, { X = 0, Y = 1.6, Z = -0.3 }, ID)
        assert(near(o.X, 30) and near(o.Y, 0) and near(o.Z, 0))
        assert(near(d.X, 1) and near(d.Y, 0) and near(d.Z, 0))
    end,
    to_world_camera_yaw_90 = function()
        local o, d = fingeraim.to_world({ X = 100, Y = 0, Z = 0 }, { Pitch = 0, Yaw = 90, Roll = 0 },
            { X = 0, Y = 1.6, Z = 0 }, ID, { X = 0, Y = 1.6, Z = -0.3 }, ID)
        assert(near(o.X, 100) and near(o.Y, 30) and near(o.Z, 0))
        assert(near(d.Y, 1))
    end,
    to_world_hand_right_and_up = function()
        -- hand 0.2 m right, 0.1 m up of the HMD: UE local Y = 20, Z = 10
        local o = fingeraim.to_world({ X = 0, Y = 0, Z = 0 }, ZERO_ROT,
            { X = 0, Y = 1.6, Z = 0 }, ID, { X = 0.2, Y = 1.7, Z = 0 }, ID)
        assert(near(o.X, 0) and near(o.Y, 20) and near(o.Z, 10))
    end,
    to_world_head_turned_matches_camera = function()
        -- HMD yawed 90 deg left in tracking space (about +y), hand ahead of the face: world ray = camera forward
        local s = math.sqrt(0.5)
        local q = { x = 0, y = s, z = 0, w = s }
        local o, d = fingeraim.to_world({ X = 0, Y = 0, Z = 0 }, ZERO_ROT,
            { X = 0, Y = 1.6, Z = 0 }, q, { X = -0.3, Y = 1.6, Z = 0 }, q)
        assert(near(o.X, 30) and near(o.Y, 0), "origin " .. o.X .. "," .. o.Y)
        assert(near(d.X, 1))
    end,
    to_world_rejects_origin_hmd = function()
        assert(fingeraim.to_world({ X = 0, Y = 0, Z = 0 }, ZERO_ROT,
            { X = 0, Y = 0, Z = 0 }, ID, { X = 0, Y = 0, Z = -0.3 }, ID) == nil)
    end,
    pick_none_outside_cone = function()
        assert(fingeraim.pick({ X = 0, Y = 0, Z = 0 }, { X = 1, Y = 0, Z = 0 }, { { X = 100, Y = 30, Z = 0 } }, 10, 300) == nil)
    end,
    pick_smallest_angle_then_nearest = function()
        local c = { { X = 200, Y = 10, Z = 0 }, { X = 100, Y = 2, Z = 0 }, { X = 150, Y = 0, Z = 0 }, { X = 80, Y = 0, Z = 0 } }
        assert(fingeraim.pick({ X = 0, Y = 0, Z = 0 }, { X = 1, Y = 0, Z = 0 }, c, 10, 300) == 4)
    end,
    pick_respects_range = function()
        assert(fingeraim.pick({ X = 0, Y = 0, Z = 0 }, { X = 1, Y = 0, Z = 0 }, { { X = 400, Y = 0, Z = 0 } }, 10, 300) == nil)
    end,
}
