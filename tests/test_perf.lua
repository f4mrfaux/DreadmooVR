local perf = require("perf")
local function rig()
    local now, lines = 0, {}
    local p = perf.new(function(m) lines[#lines + 1] = m end, { clock = function() return now end })
    return p, lines, function(dt) now = now + dt end
end
return {
    wrap_keeps_arguments_and_returns = function()
        local p = rig()
        local f = p:wrap("s", function(a, b) return b, nil, a end)
        local x, y, z = f(1, 2)
        assert(x == 2 and y == nil and z == 1)
        assert(select("#", f(1, 2)) == 3)
    end,
    errors_pass_through_unchanged = function()
        local p = rig()
        local ok, err = pcall(p:wrap("s", function() error("boom", 0) end))
        assert(not ok and err == "boom")
    end,
    slow_call_is_logged_at_once = function()
        local p, lines, adv = rig()
        p:wrap("scan", function() adv(0.087) end)()
        p:wrap("fast", function() adv(0.002) end)()
        assert(#lines == 1 and lines[1] == "perf slow: scan 87ms", lines[1])
    end,
    slow_lines_are_capped_and_the_drop_count_is_kept = function()
        local p, lines, adv = rig()
        local f = p:wrap("scan", function() adv(0.02) end)
        for _ = 1, 20 do f() end
        assert(#lines == 8, #lines)
        adv(6); f()
        local summary
        for _, l in ipairs(lines) do if l:find("^perf 5s") then summary = l end end
        assert(summary and summary:find("slow_dropped=12", 1, true), summary)
    end,
    summary_has_count_total_and_max_then_resets = function()
        local p, lines, adv = rig()
        local step = 0.004
        local f = p:wrap("b", function() adv(step) end)
        f(); step = 0.006; f(); adv(5); step = 0; f()
        assert(lines[1] == "perf 5s: b=3/10/6 slow_dropped=0", lines[1])
        adv(5); f()
        assert(lines[2] == "perf 5s: b=1/0/0 slow_dropped=0", lines[2])
    end,
    no_clock_means_no_timing_and_the_same_function = function()
        local p = perf.new(function() error("must not log") end, { clock = false })
        local f = function() end
        assert(p:wrap("x", f) == f)
    end,
}
