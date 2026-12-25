-- Блокнот игры (вкладка «Блокнот»): записи о событиях и разговорах.
-- game.dll!logGetPointer() — кольцо из 0x2000 записей по 8 байт {char* текст cp1251, i16 SID персонажа},
-- logGetLastMsgID() — номер последней записи. Родное окно показывает записи от новых к старым, перед текстом —
-- имя персонажа (sidGetName); слева — список персонажей с иконками, по которым можно отфильтровать записи.
--
--   for _, e in ipairs(bp.journal.entries(50)) do print(e.who, e.text) end
local E = require("bp.entity")
local J = {}
local RING = 0x2000

-- Записи от новых к старым: { {text, sid, who, index}, … }; sid — только этого персонажа (nil — все)
function J.entries(max, sid)
    local base = bp.game.logGetPointer()
    local last = bp.game.logGetLastMsgID()
    local out = {}
    if not base or base == 0 or not last then return out end
    max = max or 200
    local i = last % RING
    for _ = 1, RING do
        local tp = mem.read(base + i * 8, "u32")
        if tp == 0 then break end
        local who = mem.read(base + i * 8 + 4, "i16")
        if not sid or who == sid then
            local ok, s = pcall(mem.read_string, tp, 1000)
            if ok and s ~= "" then
                out[#out + 1] = { text = console.decode(s), sid = who, who = who > 0 and E.sid_name(who) or nil, index = i }
                if #out >= max then break end
            end
        end
        i = (i - 1) % RING
    end
    return out
end

-- Персонажи, о которых есть записи: { {sid, name, count}, … } по убыванию числа записей
function J.speakers(max)
    local by, list = {}, {}
    for _, e in ipairs(J.entries(max or 2000)) do
        if e.sid > 0 then
            if not by[e.sid] then by[e.sid] = { sid = e.sid, name = e.who or ("#" .. e.sid), count = 0 }; list[#list + 1] = by[e.sid] end
            by[e.sid].count = by[e.sid].count + 1
        end
    end
    table.sort(list, function(a, b) return a.count > b.count end)
    return list
end

return J
