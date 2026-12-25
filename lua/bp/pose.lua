-- Поза персонажей (разведка для рагдолла): обёртка над глобалом pose ядра (перехват clGetEntityAnimParams).
-- Консоль (клавиша «/»):
--   POSE watch        — следить за NPC под прицелом (иначе — ближайшим)
--   POSE dump         — записи tMorphParams этой сущности: слова +0..+0xE и углы +0x10..+0x18
--   POSE set N x y z  — подставлять углы записи N (с 0), в радианах
--   POSE sweep        — по очереди качать углы каждой записи (по 3 с): видно, какая кость двигается
--   POSE clear        — убрать подмены
local M = {}
if type(pose) ~= "table" then return M end

local E = require("bp.entity")
local watched = nil       -- id сущности
local sweep = nil         -- { entry, t, count }

local function target()
    local ok, t = pcall(function() return bp.player.aim_target() end)
    if ok and t then return t end
    local pl = bp.player.ptr()
    if not pl then return nil end
    local best, bd
    for _, u in E.each("enpc") do
        local okd, d = pcall(E.distance, u, pl)
        if okd and (not bd or d < bd) then best, bd = u, d end
    end
    return best
end

function M.watch(id) watched = id; pose.watch(id) end
function M.dump()
    local s = pose.last()
    if not s then return "нет данных (POSE watch и подождите кадр)" end
    local out = { ("сущность #%d: записей %d, вызовов %d, ret %d, pos %.0f %.0f %.0f, rot %.2f %.2f %.2f"):format(
        s.id, s.count, s.calls, s.ret, s.pos[1], s.pos[2], s.pos[3], s.rot[1], s.rot[2], s.rot[3]) }
    for i, e in ipairs(s.entries) do
        out[#out + 1] = ("  %2d: %s | %.3f %.3f %.3f"):format(i - 1, table.concat(e.w, " "), e.f[1], e.f[2], e.f[3])
    end
    return table.concat(out, "\n")
end

events.on("frame", function()
    if not sweep or not watched then return end
    local now = love and love.timer and love.timer.getTime() or os.clock()
    if now - sweep.t >= 3 then
        pose.clear(watched)
        sweep.entry, sweep.t = sweep.entry + 1, now
        if sweep.entry >= sweep.count then sweep = nil; console.print("POSE sweep: готово\n"); return end
        console.print(("POSE sweep: запись %d\n"):format(sweep.entry))
        log.info(("[pose] sweep: запись %d"):format(sweep.entry))
    end
    local a = math.sin((now - sweep.t) * 3) * 0.8
    pose.set(watched, sweep.entry, a, a, a)
end)

console.register("POSE", function(args)
    local a = {}
    for w in (args or ""):gmatch("%S+") do a[#a + 1] = w end
    local cmd = (a[1] or ""):lower()
    if cmd == "watch" then
        local t = target()
        if not t then return "нет NPC рядом" end
        M.watch(E.id(t))
        return ("слежу за #%d (%s)"):format(E.id(t), tostring(E.name(t)))
    elseif cmd == "dump" then
        local txt = M.dump()
        if love and love.filesystem then love.filesystem.write("pose_dump.txt", txt .. "\n") end   -- save/pose_dump.txt
        return txt
    elseif cmd == "set" then
        if not watched then return "сначала POSE watch" end
        pose.set(watched, tonumber(a[2]) or 0, tonumber(a[3]) or 0, tonumber(a[4]) or 0, tonumber(a[5]) or 0)
        return "ок"
    elseif cmd == "sweep" then
        if not watched then return "сначала POSE watch" end
        local s = pose.last()
        if not s then return "нет данных" end
        sweep = { entry = -1, t = -100, count = s.count }
        return ("перебираю %d записей по 3 с"):format(s.count)
    elseif cmd == "clear" then
        sweep = nil; pose.clear(); return "подмены убраны"
    end
    return ("POSE watch | dump | set N x y z | sweep | clear  (хук: %s, вызовов %d)"):format(
        tostring(pose.available()), pose.calls())
end)

return M
