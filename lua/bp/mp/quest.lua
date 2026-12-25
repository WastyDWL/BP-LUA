-- Задания в кооперативе (bp.mpquest): server.cfg story = true — сюжет и миссии игры у всех клиентов, и они идут
-- одинаково.
--
-- У каждого клиента сценарии миссий игры свои. Общее у них — триггеры игры (vital.dll!TrigerSet: вид 0 — глобальные,
-- 1 — объектов): разговор «Капитан, моя дочь…» ставит 1870012 = 1, сценарий миссии на это берёт задание, меняет цели и
-- журнал; убийство, подобранный предмет, приезд на место — тоже триггеры. Здесь: изменение у себя (событие ядра
-- "trigger_set") — серверу "__trig"(вид, номер, значение); от сервера "__trig" — поставить у себя тем же TrigerSet
-- (сценарии реагируют как на своё); при входе — вся таблица сервера ("__trigs"), до неё свои изменения серверу не
-- шлются (иначе начало сюжета нового игрока сбрасывало бы общие триггеры).
-- Ресурсы сервера: onQuestTrigger(вид, номер, значение, было) — cancelEvent() отменяет; getQuestTrigger,
-- setQuestTrigger.
-- Катсцены: код миссии у одного клиента запускает катсцену (событие ядра "cutscene": имя и аргументы) — через кадр,
-- когда код миссии поставил шаг автомата сюжета, серверу "__cutscene"(имя, a, b, c, шаг, подшаг); у остальных — та же
-- катсцена (cutscene.play) и тот же шаг, где бы игрок ни был. Ресурсы сервера: onCutscene(имя) — cancelEvent().
-- Журнал заданий: триггеров мало — задание берёт действие диалога (missionTake) у того, кто разговаривал. Ядро:
-- событие "mission" {fn, a, b} (take / accomplish / failed / remove) — серверу "__mission"(fn, миссия, подзадача);
-- от сервера — mission.call (функции игры сами пропускают уже сделанное). Ресурсы: onQuestMission — cancelEvent().
-- Консоль: MPQUEST — счётчики и последние изменения.
local M = {}

M.LOG_MAX = 60            -- строк в лог об изменениях (дальше — только счётчики)

local applying = false    -- ставим значение сервера: своё событие trigger_set не пересылать
local synced = false      -- таблица сервера получена и поставлена: свои изменения — серверу
local queue = {}          -- { {вид, номер, значение}, … } — от сервера, ждут готового мира
local recent = {}         -- последние изменения (консоль)
local stats = { sent = 0, recv = 0, applied = 0, skipped = 0 }
local logged = 0
local K = require("bp.known")
local cs_applying = false -- проигрываем катсцену сервера: своё событие не пересылать
local cs_pending = nil    -- своя катсцена: { name, a, b, c, frame } — серверу в следующем кадре (с шагом автомата)
local cs_queue = {}       -- катсцены от сервера
local mis_applying = false

local function online() return bp.mp and bp.mp.state() == "online" end
local function story() local w = bp.mp and bp.mp.world and bp.mp.world() or {}; return w.story == true end
local function world_ready()
    local ok, me = pcall(bp.player.ptr)
    return ok and me and me ~= 0
end
local function note(s)
    recent[#recent + 1] = s
    if #recent > 20 then table.remove(recent, 1) end
    logged = logged + 1
    if logged <= M.LOG_MAX then log.info("[mpquest] " .. s) end
end

events.on("trigger_set", function(ev)
    if applying or not online() or not story() then return end
    if not synced then stats.skipped = stats.skipped + 1; return end
    bp.mp.trigger("__trig", ev.kind, ev.id, ev.value)
    stats.sent = stats.sent + 1
    note(("свой триггер %d:%d = %d (было %d) — серверу"):format(ev.kind, ev.id, ev.value, ev.old))
end)

-- шаг автомата сюжета: 0 — в покое; 1..7 — начало игры (интро «1b-*»: у каждого игрока своё, при входе), больше —
-- сцена миссии идёт
local function scenary_step() return mem.read(module.base("game.dll") + K.scenary.step, "i32") or 0 end
events.on("cutscene", function(ev)
    if cs_applying or not online() or not story() or not synced then return end
    -- только сцены кода миссий (автомат в покое до запуска): интро и её продолжения автомат начала игры ведёт у
    -- каждого сам — повтор у другого ставил ему шаг интро, и его автомат валил игру следующей сценой на незагруженном
    -- куске карты (2026-10-21, «Invalid smId 6534»)
    local step = scenary_step()
    if step ~= 0 then
        note(("своя катсцена «%s» при шаге автомата %d (начало игры / идёт сцена) — не другим"):format(ev.name, step))
        return
    end
    cs_pending = { name = ev.name, a = ev.a, b = ev.b, c = ev.c, wait = 1 }
    note(("своя катсцена «%s» (%d, %d, %d)"):format(ev.name, ev.a, ev.b, ev.c))
end)
local function scenary() return module.base("game.dll") end
local function send_cutscene()
    local cs = cs_pending
    if not cs then return end
    if cs.wait > 0 then cs.wait = cs.wait - 1; return end
    cs_pending = nil
    local g = scenary()
    local step, sub = mem.read(g + K.scenary.step, "i32") or 0, mem.read(g + K.scenary.sub, "i32") or 0
    bp.mp.trigger("__cutscene", cs.name, cs.a, cs.b, cs.c, step, sub)
    stats.cs_sent = (stats.cs_sent or 0) + 1
    note(("катсцена «%s» — серверу (шаг автомата %d, %d)"):format(cs.name, step, sub))
end
local function play_cutscene(r)
    if not cutscene or not cutscene.available() then log.error("[mpquest] катсцена: перехват ядра не установлен"); return end
    -- a — кусок карты сцены (SMID): игрок далеко — он не загружен; код миссии грузит его так же (mapLoadSM)
    local smid = math.tointeger(r[2]) or 0
    local function loaded() return smid > 0 and smid < 128 * 128 and (mem.read(bp.vital.data.SmPtr + smid * 4, "ptr") or 0) ~= 0 end
    if not loaded() then
        pcall(bp.game.mapLoadSM, smid)
        if not loaded() then
            log.error(("[mpquest] катсцена «%s»: кусок карты %d не загрузился — пропущена"):format(tostring(r[1]), smid))
            return
        end
        note(("кусок карты %d для катсцены загружен"):format(smid))
    end
    cs_applying = true
    local ok, err = pcall(cutscene.play, r[1], smid, math.tointeger(r[3]) or -1, math.tointeger(r[4]) or 0)
    cs_applying = false
    if not ok then log.error("[mpquest] катсцена: " .. tostring(err)); return end
    local step, sub = math.tointeger(r[5]), math.tointeger(r[6])
    local g = scenary()
    if step and step > 0 then mem.write(g + K.scenary.step, "i32", step) end
    if sub then mem.write(g + K.scenary.sub, "i32", sub) end
    stats.cs_played = (stats.cs_played or 0) + 1
    note(("катсцена сервера «%s» (шаг автомата %s, %s)"):format(tostring(r[1]), tostring(step), tostring(sub)))
end

events.on("mission", function(ev)
    if mis_applying or not online() or not story() or not synced then return end
    bp.mp.trigger("__mission", ev.fn, ev.a, ev.b)
    stats.mis_sent = (stats.mis_sent or 0) + 1
    note(("своё задание: %s %d/%d — серверу"):format(ev.fn, ev.a, ev.b))
end)
local function apply_mission(r)
    if not mission or not mission.call then return end
    mis_applying = true
    local ok, err = pcall(mission.call, r.fn, math.tointeger(r.a) or 0, math.tointeger(r.b) or 0)
    mis_applying = false
    if not ok then log.error("[mpquest] задание: " .. tostring(err)); return end
    stats.mis_applied = (stats.mis_applied or 0) + 1
    note(("задание сервера: %s %s/%s"):format(tostring(r.fn), tostring(r.a), tostring(r.b)))
end

local function apply(kind, id, value)
    kind, id, value = math.tointeger(kind), math.tointeger(id), math.tointeger(value)
    if not kind or not id or not value then return end
    local cur = bp.vital.TrigerGet(kind, id)
    if cur == value then return end
    applying = true
    local ok, err = pcall(bp.vital.TrigerSet, kind, id, value)
    applying = false
    if not ok then log.error("[mpquest] TrigerSet: " .. tostring(err)); return end
    stats.applied = stats.applied + 1
    note(("триггер сервера %d:%d = %d (было %d)"):format(kind, id, value, cur or -1))
end

local client = require("bp.mp.client")
client.on("__trig", function(kind, id, value)
    stats.recv = stats.recv + 1
    queue[#queue + 1] = { kind, id, value }
end)
client.on("__mission", function(fn, a, b)
    if type(fn) ~= "string" then return end
    queue[#queue + 1] = { mis = true, fn = fn, a = a, b = b }      -- в общей очереди: порядок с триггерами
end)
client.on("__cutscene", function(name, a, b, c, step, sub)
    if type(name) ~= "string" then return end
    cs_queue[#cs_queue + 1] = { name, a, b, c, step, sub }
end)
client.on("__trigs", function(list, last)
    if type(list) ~= "table" then return end
    for _, r in ipairs(list) do queue[#queue + 1] = { r[1], r[2], r[3] } end
    stats.recv = stats.recv + #list
    if last then queue[#queue + 1] = { sync = true } end
    log.info(("[mpquest] таблица триггеров сервера: %d%s"):format(#list, last and " (вся)" or ""))
end)

events.on("frame", function()
    if not online() or not story() then return end
    if not world_ready() then return end
    pcall(send_cutscene)
    -- чужая сцена — когда свой автомат в покое (не поверх своего интро или идущей сцены), по одной
    if #cs_queue > 0 and scenary_step() == 0 then play_cutscene(table.remove(cs_queue, 1)) end
    if #queue > 0 then
        local list = queue
        queue = {}
        for _, r in ipairs(list) do
            if r.mis then
                apply_mission(r)
            elseif r.sync then
                synced = true
                log.info("[mpquest] таблица сервера поставлена — свои изменения триггеров теперь серверу")
            else
                apply(r[1], r[2], r[3])
            end
        end
    end
end)

events.on("mp_status", function(st)
    if st ~= "online" then synced, queue, cs_queue, cs_pending = false, {}, {}, nil end
end)
events.on("game_start", function() synced = false end)

function M.stats() return stats end

console.register("MPQUEST", function()
    if not online() then return "мультиплеер не запущен" end
    local out = { ("сюжет %s, синхронизация %s; отправлено %d, принято %d, поставлено %d, до синхронизации пропущено %d; катсцен отправлено %d, показано %d")
        :format(story() and "включён" or "выключен (server.cfg story)", synced and "идёт" or "ждёт", stats.sent, stats.recv,
        stats.applied, stats.skipped, stats.cs_sent or 0, stats.cs_played or 0) }
    out[#out + 1] = ("заданий отправлено %d, поставлено %d"):format(stats.mis_sent or 0, stats.mis_applied or 0)
    for _, s in ipairs(recent) do out[#out + 1] = s end
    return table.concat(out, "\n")
end)

return M
