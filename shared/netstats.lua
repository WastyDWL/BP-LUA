-- Счёт трафика (M5 net-stats, docs/multiplayer/SPEC-net-stats.md). Общий модуль: в игре — require("bp.mp.netstats"),
-- у тестов — lib/netstats.lua сервера.
--   local N = require("bp.mp.netstats")
--   local n = N.new(5)                              -- окно, с
--   n:add("in" | "out", "SYNC", байт, сейчас_с)
--   n:rate("in", [вид], сейчас_с) -> пакетов/с, байт/с — среднее по ПОЛНЫМ секундам окна (текущая не входит)
--   n:totals("in") -> пакетов, байт с начала
--   n:kinds("in", сейчас_с) -> { {вид, пакетов/с, байт/с}, … } по убыванию байт
-- Корзины по целым секундам; старше окна — выбрасываются.
local N = {}
N.__index = N

function N.new(window)
    return setmetatable({ window = window or 5, b = { ["in"] = {}, out = {} },
        tot = { ["in"] = { 0, 0 }, out = { 0, 0 } } }, N)
end

function N:add(dir, kind, bytes, now)
    local sec = math.floor(now)
    local per = self.b[dir]
    local c = per[sec]
    if not c then
        c = { p = 0, n = 0, k = {} }
        per[sec] = c
        for s in pairs(per) do if s < sec - self.window - 1 then per[s] = nil end end
    end
    c.p, c.n = c.p + 1, c.n + bytes
    local k = c.k[kind]
    if not k then k = { 0, 0 }; c.k[kind] = k end
    k[1], k[2] = k[1] + 1, k[2] + bytes
    local t = self.tot[dir]
    t[1], t[2] = t[1] + 1, t[2] + bytes
end

-- секунды окна: [floor(now) - window, floor(now) - 1]
local function each(self, dir, now, fn)
    local top = math.floor(now) - 1
    for s = top - self.window + 1, top do
        local c = self.b[dir][s]
        if c then fn(c) end
    end
end

function N:rate(dir, kind, now)
    local p, n = 0, 0
    each(self, dir, now, function(c)
        if kind then
            local k = c.k[kind]
            if k then p, n = p + k[1], n + k[2] end
        else
            p, n = p + c.p, n + c.n
        end
    end)
    return p / self.window, n / self.window
end

function N:totals(dir) local t = self.tot[dir]; return t[1], t[2] end

function N:kinds(dir, now)
    local sum = {}
    each(self, dir, now, function(c)
        for kind, k in pairs(c.k) do
            local s = sum[kind] or { 0, 0 }
            s[1], s[2] = s[1] + k[1], s[2] + k[2]
            sum[kind] = s
        end
    end)
    local out = {}
    for kind, s in pairs(sum) do out[#out + 1] = { kind, s[1] / self.window, s[2] / self.window } end
    table.sort(out, function(a, b) return a[3] > b[3] end)
    return out
end

return N
