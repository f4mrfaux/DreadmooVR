local smooth = require("smooth")

local function near(a, b, eps) return math.abs(a - b) < (eps or 1e-6) end
local DT = 1 / 90

return {
    test_rotator_quaternion_roundtrip = function()
        for _, r in ipairs({ { 0, 0, 0 }, { 10, 20, 30 }, { -45, 170, -80 }, { 60, -120, 150 }, { -5, 274, 84 } }) do
            local p, y, rl = smooth.quat_to_rot(smooth.rot_to_quat(r[1], r[2], r[3]))
            local yw = (r[2] + 180) % 360 - 180
            assert(near(p, r[1], 1e-6) and near((y - yw + 180) % 360 - 180, 0, 1e-6) and near(rl, r[3], 1e-6),
                string.format("%g %g %g -> %g %g %g", r[1], r[2], r[3], p, y, rl))
        end
    end,

    test_euro_removes_jitter_at_rest = function()
        local f = smooth.euro_vec({ min_hz = 4, beta = 4, d_hz = 1 })
        local worst = 0
        for i = 1, 400 do
            local n = (i % 2 == 0) and 0.4 or -0.4 -- 4 mm peak-to-peak tracking noise at 45 Hz
            local out = f.step({ X = 100 + n, Y = 0, Z = 0 }, DT)
            if i > 90 then worst = math.max(worst, math.abs(out.X - 100)) end
        end
        assert(worst < 0.15, "rest jitter cut to under 1.5 mm (got " .. worst .. " cm)")
    end,

    test_euro_follows_fast_motion_closely = function()
        local f = smooth.euro_vec({ min_hz = 4, beta = 4, d_hz = 1 })
        local x, lag = 0, 0
        for _ = 1, 90 do
            x = x + 150 * DT -- a brisk 1.5 m/s hand sweep
            lag = x - f.step({ X = x, Y = 0, Z = 0 }, DT).X
        end
        assert(lag < 3.0, "at 1.5 m/s the hand trails by under 3 cm (about 20 ms) (got " .. lag .. " cm)")
    end,

    test_euro_disabled_and_gap_reset_pass_through = function()
        local off = smooth.euro_vec({ min_hz = 0, beta = 0 })
        off.step({ X = 0, Y = 0, Z = 0 }, DT)
        assert(off.step({ X = 50, Y = 0, Z = 0 }, DT).X == 50, "min_hz 0 disables the filter")
        local f = smooth.euro_vec({ min_hz = 4, beta = 4 })
        f.step({ X = 0, Y = 0, Z = 0 }, DT)
        assert(f.step({ X = 80, Y = 0, Z = 0 }, 0.5).X == 80, "a long gap (pause, hitch) snaps instead of sliding")
    end,

    test_nlerp_takes_the_short_way = function()
        local a = smooth.rot_to_quat(0, 179, 0)
        local b = smooth.rot_to_quat(0, -179, 0)
        local _, y = smooth.quat_to_rot(smooth.nlerp(a, b, 0.5))
        assert(math.abs(math.abs(y) - 180) < 1e-6, "halfway across the seam is 180, not 0 (got " .. y .. ")")
    end,
}
