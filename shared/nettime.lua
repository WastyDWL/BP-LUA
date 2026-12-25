-- Часы сервера у клиента (M5 net-time, docs/multiplayer/SPEC-net-time.md). Общий модуль: в игре —
-- require("bp.mp.nettime"), у тестового клиента — lib/nettime.lua сервера.
--   local T = require("bp.mp.nettime")
--   local t = T.new()
--   if t:due(now_ms) then send(t:request(now_ms)) end     -- двоичный TIME на канале синхронизации
--   t:on_reply(data, now_ms)                               -- ответ сервера (тип T.TYPE, вид 1)
--   t:server_time(now_ms) -> мс по часам сервера | nil     t:ping() -> мс (медиана RTT) | nil
--   t:ready() — ≥ 3 образцов      t:spread() — разброс смещения в окне, мс      t:count() — образцов
-- Запрос: B 19, B 0, u32 номер, f64 время клиента (мс). Ответ: B 19, B 1, u32 номер, f64 время клиента, f64 время
-- сервера (мс). Смещение — из образца с наименьшим RTT в окне (как NTP: его меньше всего исказили очереди).
local T = {}
T.__index = T

T.TYPE = 19
T.WINDOW = 16                 -- образцов в окне
T.FAST, T.FAST_MS, T.SLOW_MS = 8, 100, 500   -- первые 8 запросов — раз в 100 мс, дальше раз в 500 мс
T.JUMP_MS = 500               -- смещение ушло дальше (сверх половины RTT) — сервер перезапущен, окно заново

local REQ, REP = "<BBI4d", "<BBI4dd"

function T.new()
    return setmetatable({ seq = 0, sent = {}, win = {}, n_req = 0, next_at = nil, offset = nil, rtt = nil }, T)
end

function T:due(now) return self.next_at == nil or now >= self.next_at end

function T:request(now)
    self.seq = (self.seq + 1) & 0xFFFFFFFF
    self.n_req = self.n_req + 1
    self.next_at = now + (self.n_req < T.FAST and T.FAST_MS or T.SLOW_MS)
    self.sent[self.seq] = now
    -- забыть совсем старые запросы (ответ потерян)
    for s in pairs(self.sent) do if self.seq - s > 64 then self.sent[s] = nil end end
    return string.pack(REQ, T.TYPE, 0, self.seq, now)
end

local function median(list)
    local s = {}
    for i, v in ipairs(list) do s[i] = v end
    table.sort(s)
    local n = #s
    if n == 0 then return nil end
    if n % 2 == 1 then return s[(n + 1) // 2] end
    return (s[n // 2] + s[n // 2 + 1]) / 2
end

function T:on_reply(data, now)
    if type(data) ~= "string" or #data < string.packsize(REP) then return false end
    local tp, kind, seq, tc, ts = string.unpack(REP, data)
    if tp ~= T.TYPE or kind ~= 1 then return false end
    local sent = self.sent[seq]
    if not sent or sent ~= tc then return false end          -- не наш запрос или повтор
    self.sent[seq] = nil
    local rtt = now - tc
    if rtt < 0 or rtt > 10000 then return false end
    local off = ts + rtt / 2 - now
    if self.offset and math.abs(off - self.offset) > T.JUMP_MS + rtt / 2 then self.win = {} end
    local w = self.win
    w[#w + 1] = { rtt = rtt, off = off }
    if #w > T.WINDOW then table.remove(w, 1) end
    local best, rtts = w[1], {}
    for i, s in ipairs(w) do
        if s.rtt < best.rtt then best = s end
        rtts[i] = s.rtt
    end
    self.offset, self.rtt = best.off, median(rtts)
    return true
end

function T:count() return #self.win end
function T:ready() return #self.win >= 3 end
function T:server_time(now) if not self:ready() then return nil end return now + self.offset end
function T:ping() if not self:ready() then return nil end return self.rtt end
function T:spread()
    if #self.win == 0 then return nil end
    local lo, hi = math.huge, -math.huge
    for _, s in ipairs(self.win) do lo = math.min(lo, s.off); hi = math.max(hi, s.off) end
    return hi - lo
end

return T
