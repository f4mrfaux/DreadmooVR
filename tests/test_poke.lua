local poke = require("poke")

local O = { X = 0, Y = 0, Z = 0 }
local FWD = { X = 1, Y = 0, Z = 0 }

return {
    jab_fires = function()
        -- 5 cm straight forward in 0.15 s (0.33 m/s).
        assert(poke.is_jab(O, { X = 0.05, Y = 0, Z = 0 }, FWD, 0.15))
    end,
    measure_reports_travel_side_speed = function()
        local jab, travel, side, speed = poke.measure(O, { X = 0.05, Y = 0.02, Z = 0 }, FWD, 0.10)
        assert(jab)
        assert(math.abs(travel - 0.05) < 1e-9 and math.abs(side - 0.02) < 1e-9 and math.abs(speed - 0.5) < 1e-9)
    end,
    sideways_sweep_does_not_fire = function()
        -- 5 cm forward but 6 cm sideways: moving the arm across the panel, not a poke.
        assert(not poke.is_jab(O, { X = 0.05, Y = 0.06, Z = 0 }, FWD, 0.15))
    end,
    short_jab_does_not_fire = function()
        assert(not poke.is_jab(O, { X = 0.03, Y = 0, Z = 0 }, FWD, 0.08))
    end,
    slightly_off_axis_jab_fires = function()
        -- 5 cm forward, 2 cm sideways: a real poke is never perfectly straight.
        assert(poke.is_jab(O, { X = 0.05, Y = 0.02, Z = 0 }, FWD, 0.15))
    end,
    bad_input_does_not_fire = function()
        assert(not poke.is_jab(nil, O, FWD, 0.1))
        assert(not poke.is_jab(O, O, FWD, 0))
    end,
}
