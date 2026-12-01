-- Read-only section timer. wrap(name, fn) returns fn with its wall time added to a 5 s summary
-- ("name=calls/total_ms/max_ms"), and logs any single call of 10 ms or more at once (8 lines a
-- second at most). Errors and return values pass through untouched; a call that throws is not
-- timed. os.clock on Windows counts wall time in 1 ms steps, enough for the stalls it looks for.
local perf = {}
perf.__index = perf

local SLOW_S, SLOW_PER_S, REPORT_S = 0.010, 8, 5

function perf.new(log, opts)
    local clock = opts and opts.clock
    if clock == nil then clock = os and os.clock end
    return setmetatable({ log = log, clock = clock or nil, stats = {}, names = {}, dropped = 0,
        slow_n = 0, slow_at = -math.huge, report_at = clock and clock() or 0 }, perf)
end

function perf:record(name, t0)
    local now = self.clock()
    local dt = now - t0
    local s = self.stats[name]
    s.n, s.total = s.n + 1, s.total + dt
    if dt > s.max then s.max = dt end
    if dt >= SLOW_S then
        if now - self.slow_at >= 1 then self.slow_at, self.slow_n = now, 0 end
        if self.slow_n < SLOW_PER_S then
            self.slow_n = self.slow_n + 1
            self.log(string.format("perf slow: %s %.0fms", name, dt * 1000))
        else
            self.dropped = self.dropped + 1
        end
    end
    if now - self.report_at >= REPORT_S then
        self.report_at = now
        local parts = {}
        for _, key in ipairs(self.names) do
            local e = self.stats[key]
            parts[#parts + 1] = string.format("%s=%d/%.0f/%.0f", key, e.n, e.total * 1000, e.max * 1000)
            e.n, e.total, e.max = 0, 0, 0
        end
        self.log("perf 5s: " .. table.concat(parts, " ") .. " slow_dropped=" .. self.dropped)
        self.dropped = 0
    end
end

local function finish(self, name, t0, ...)
    self:record(name, t0)
    return ...
end

function perf:wrap(name, fn)
    if not self.clock then return fn end
    if self.stats[name] == nil then
        self.stats[name] = { n = 0, total = 0, max = 0 }
        self.names[#self.names + 1] = name
    end
    local clock = self.clock
    return function(...) return finish(self, name, clock(), fn(...)) end
end

return perf
