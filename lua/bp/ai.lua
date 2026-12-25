-- Диспетчер NPC: у каждого NPC — один хозяин. Модули (навигатор, мозг мирных, полиция, бойцы, сценки) больше не
-- ведут одного NPC одновременно, перебивая друг друга (состояния, пути, цели — каждые доли секунды): прежде чем
-- двигать NPC / менять ему состояние, модуль его ЗАХВАТЫВАЕТ на время. Захватить можно свободного, своего или
-- чужого с более низким приоритетом; иначе — отказ, NPC остаётся у прежнего хозяина.
--
--   bp.ai.claim(p, имя, секунд) -> true | false   — взять (продлить) на столько секунд
--   bp.ai.release(p, имя)                          — отпустить (только свой)
--   bp.ai.owner(p) -> имя | nil                    — кто ведёт сейчас (nil — игра)
--   bp.ai.can(p, имя) -> true | false              — можно ли этому модулю взять NPC
--   bp.ai.go(p, имя, x, y, z, бегом, секунд)       — взять и отправить по общей сетке (bp.npc.run_to)
--   bp.ai.set_state(p, имя, состояние)             — взять и сменить состояние
-- Приоритеты — bp.ai.PRIORITY (свои имена модулей можно добавлять).
-- Консоль: AI — кто кого ведёт и сколько отказов.
local M = {}
local E = require("bp.entity")

M.PRIORITY = {
    navigator = 5,     -- починка путей (застрял, двери, «сидит на воздухе»)
    brain = 20,        -- мозг мирных (страх, бегство, свои места)
    police = 30,       -- мод полиции (погоня, арест, поиск)
    fighters = 35,     -- бойцы (укрытия, окрики)
    activity = 40,     -- сценки (перестрелки в переулках)
    script = 50,       -- миссии / моды, которым NPC нужен целиком
}
local DEFAULT_PRIO = 25

local owners = {}      -- [id] = { name, prio, until_, sid }
local stats = { claims = 0, denied = 0, taken = 0 }
local denied_by = {}   -- ["кто<-кого"] = сколько раз

local function now() return love and love.timer and love.timer.getTime() or os.clock() end
local function prio(name) return M.PRIORITY[name] or DEFAULT_PRIO end

-- запись хозяина (просроченная / номер отдан другому — нет хозяина)
local function rec(p)
    if not p or not E.valid(p) then return nil end
    local id = E.id(p)
    local o = owners[id]
    if not o then return nil end
    if now() > o.until_ or o.sid ~= E.sid(p) then owners[id] = nil; return nil end
    return o, id
end

function M.owner(p) local o = rec(p); return o and o.name or nil end

function M.can(p, name)
    local o = rec(p)
    return not o or o.name == name or prio(name) > o.prio
end

function M.claim(p, name, seconds)
    if not p or not E.valid(p) then return false end
    local o = rec(p)
    stats.claims = stats.claims + 1
    if o and o.name ~= name and prio(name) <= o.prio then
        stats.denied = stats.denied + 1
        local k = name .. "<-" .. o.name
        denied_by[k] = (denied_by[k] or 0) + 1
        return false
    end
    if o and o.name ~= name then stats.taken = stats.taken + 1 end
    owners[E.id(p)] = { name = name, prio = prio(name), until_ = now() + (seconds or 2), sid = E.sid(p) }
    return true
end

function M.release(p, name)
    local o, id = rec(p)
    if o and (not name or o.name == name) then owners[id] = nil end
end

-- исполнение — только хозяином
function M.go(p, name, x, y, z, run, seconds)
    if not M.claim(p, name, seconds or 4) then return false end
    local ok, res = pcall(bp.npc.run_to, p, x, y, z, { run = run })
    return ok and res
end
function M.set_state(p, name, st, seconds)
    if not M.claim(p, name, seconds or 2) then return false end
    return pcall(E.set_state, p, st)
end

events.on("game_start", function() owners = {} end)

console.register("AI", function()
    local by, n = {}, 0
    local t = now()
    for id, o in pairs(owners) do
        if t <= o.until_ then by[o.name] = (by[o.name] or 0) + 1; n = n + 1 end
    end
    local parts = {}
    for name, c in pairs(by) do parts[#parts + 1] = ("%s %d"):format(name, c) end
    local dn = {}
    for k, c in pairs(denied_by) do dn[#dn + 1] = ("%s ×%d"):format(k, c) end
    return ("ведут сейчас %d NPC (%s); захватов %d, отказов %d (%s), перехватов более важным %d")
        :format(n, #parts > 0 and table.concat(parts, ", ") or "никто — всех ведёт игра", stats.claims, stats.denied,
        #dn > 0 and table.concat(dn, ", ") or "—", stats.taken)
end)

return M
