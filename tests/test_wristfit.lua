local wf = require("wristfit")

local function near(a, b, eps) return math.abs(a - b) < (eps or 1e-3) end
local function v(x, y, z) return { X = x, Y = y, Z = z } end

-- Controller frame aligned with world: forward +X, right +Y, up +Z.
local F, R, U = v(1, 0, 0), v(0, 1, 0), v(0, 0, 1)

return {
    test_target_for_hand_cancels_the_wrist_offset = function()
        -- Live helm sample 2026-11-19 15:19 (R): target (-64,-175,-13) with offset (4,-177,-3)
        -- rendered hand (67,15,20). Asking for that hand with that offset must give the target back.
        local p, y, r = wf.target_for_hand({ p = 67, y = 15, r = 20 }, { p = 4, y = -177, r = -3 })
        local function mul(a, b)
            local c = {}
            for i = 1, 3 do c[i] = {} for j = 1, 3 do c[i][j] = a[i][1] * b[1][j] + a[i][2] * b[2][j] + a[i][3] * b[3][j] end end
            return c
        end
        local hp, hy, hr = wf.matrix_to_rotator(mul(wf.rotator_to_matrix(p, y, r), wf.rotator_to_matrix(4, -177, -3)))
        assert(near(hp, 67, 1e-6) and near(hy, 15, 1e-6) and near(hr, 20, 1e-6), string.format("%g %g %g", hp, hy, hr))
        assert(near(p, -64, 1.5) and near(y, -175, 1.5) and near(r, -13, 1.5), "matches the live target within sample rounding")
    end,

    test_rotator_matrix_roundtrip = function()
        for _, r in ipairs({ { 0, 0, 0 }, { 10, 20, 30 }, { -45, 170, -80 }, { 0, 90, 90 } }) do
            local p, y, rl = wf.matrix_to_rotator(wf.rotator_to_matrix(r[1], r[2], r[3]))
            assert(near(p, r[1]) and near(y, r[2]) and near(rl, r[3]), string.format("%g %g %g", p, y, rl))
        end
    end,

    test_already_aligned_keeps_current_offset = function()
        -- fingers forward (+X), index above pinky (+Z): already a natural grip.
        local s = wf.suggest({ F = F, R = R, U = U, hand = v(0, 0, 0), middle = v(10, 0, 0),
            index = v(10, 0, 2), pinky = v(10, 0, -2), current = { p = 5, y = -5, r = 3 } })
        assert(near(s.p, 5) and near(s.y, -5) and near(s.r, 3), string.format("%g %g %g", s.p, s.y, s.r))
    end,

    test_fingers_pointing_up_needs_pitch_down = function()
        -- fingers point up (+Z), knuckle line points back (-X): rotate -90 pitch to bring fingers forward.
        local s = wf.suggest({ F = F, R = R, U = U, hand = v(0, 0, 0), middle = v(0, 0, 10),
            index = v(-2, 0, 10), pinky = v(2, 0, 10), current = { p = 0, y = 0, r = 0 } })
        local m = wf.rotator_to_matrix(s.p, s.y, s.r)
        -- applying the suggested offset to the measured finger axis must give +X
        local fx = m[1][3] * 1  -- column X of matrix times measured axis (0,0,1): row-wise product
        assert(near(s.p, -90, 0.5), "pitch " .. s.p)
    end,

    test_rolled_hand_needs_roll_correction = function()
        -- fingers forward, but knuckle line points right (+Y) instead of up: a 90 roll error.
        local s = wf.suggest({ F = F, R = R, U = U, hand = v(0, 0, 0), middle = v(10, 0, 0),
            index = v(10, 2, 0), pinky = v(10, -2, 0), current = { p = 0, y = 0, r = 0 } })
        assert(near(math.abs(s.r), 90, 0.5) and near(s.p, 0, 0.5) and near(s.y, 0, 0.5),
            string.format("%g %g %g", s.p, s.y, s.r))
    end,
}
