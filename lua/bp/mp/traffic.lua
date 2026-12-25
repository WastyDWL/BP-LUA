-- Трафик мультиплеера (bp.mptraffic, этап M3 по GDD): машины трафика игры через сервер.
--
-- Систему трафика игры (car, game.dll 0xA7740) bp.mpworld не блокирует, если сервер разрешил (server.cfg traffic).
-- Она сама выбирает дорогу, модель и маршрут: создаёт машину ('ecar', Init State 1, Init WpPID — точка маршрута),
-- сразу за ней водителя ('enpc', Init State 30) и сажает его за руль (0x620A82F7..0x620A8429). Здесь машина
-- перехватывается (событие ядра "entity_created"): серверу "__vehreq"(номер, SID, x, y, z), машина ждёт ответа;
-- водителя заявляет bp.mpped с номером машины (M.last_car). "__vehok"(номер, элемент) — машина становится копией
-- элемента "vehicle" (bp.mpelem.adopt): ведёт её только этот клиент (ИИ водителя есть только у него), остальные
-- видят её по VSYNC и водителя-куклу; "__vehno" — машина убирается. Систему игры убрала машину (далеко) —
-- "__vehdrop"(элемент): сервер убирает её у всех вместе с водителем.
local E = require("bp.entity")
local M = {}

M.PENDING_TIME = 5
M.DRIVER_WINDOW = 0.5      -- с: водитель создаётся сразу за машиной

local pending = {}         -- [номер машины] = { p, t }
local last = nil           -- { pid, t } — последняя заявленная машина (для её водителя)
local stats = { requests = 0, adopted = 0, refused = 0, dropped = 0 }

local function clock() return love and love.timer and love.timer.getTime() or os.clock() end
local function online() return bp.mp and bp.mp.state() == "online" and bp.mpelem end

-- мир готов давно (как у bp.mpped): машины загрузки карты — не трафик
local function world_ready()
    local ok, me = pcall(bp.player.ptr)
    return ok and me and me ~= 0 and bp.mpworld and bp.mpworld.population_ready() or false
end

events.on("entity_created", function(ev)
    if ev.type ~= "ecar" or not online() or not world_ready() then return end
    if bp.netcars and bp.netcars.creating then return end                -- своя машина (элемент сервера)
    local w = bp.mp.world and bp.mp.world() or {}
    if w.traffic ~= true then return end
    -- машины трафика — Init State 1 (маршрут Init WpPID); машины миссий — не трафик (отказ убирал бы их)
    if bp.npc.prop(ev.buf, "Init State") ~= 1 then return end
    local p = E.get(ev.id)
    if not p then return end
    local x, y, z = E.pos(p)
    pending[ev.id] = { p = p, t = clock() }
    last = { pid = ev.id, t = clock() }
    bp.mp.trigger("__vehreq", ev.id, E.sid(p), x, y, z)
    stats.requests = stats.requests + 1
end)

-- Игрок сел в машину игры, которой нет на сервере (выдал NPC / миссия, стояла на карте): серверу заявку — элемент
-- (ведёт он, у остальных копия). Отказ — машину не трогать (в ней сидит игрок).
local claim_refused = {}
function M.claim(p)
    local pid = E.id(p)
    if not pid or pending[pid] or claim_refused[pid] == p then return end
    local x, y, z = E.pos(p)
    pending[pid] = { p = p, t = clock(), claim = true }
    bp.mp.trigger("__vehreq", pid, E.sid(p), x, y, z, true)
    log.info(("[mptraffic] сел в машину игры #%d (SID 0x%X), её нет на сервере — заявка"):format(pid, E.sid(p) or 0))
end

-- машина, заявленная другим (__cpid — её номер у него): своя с тем же номером и SID рядом — та же машина карты /
-- миссии; убрать, иначе рядом с копией стоял бы двойник
events.on("mp_element_add", function(el)
    if el.type ~= "vehicle" or not el.data or not el.data.__claim or el.syncing then return end
    local pid = math.tointeger(el.data.__cpid)
    local p = pid and E.get(pid)
    if not p or not E.valid(p) or not E.is(p, "ecar") and not bp.vehicle.is_vehicle(p) then return end
    if E.sid(p) ~= el.model or bp.mpelem.of_entity(p) then return end
    local x, y, z = E.pos(p)
    if math.abs(x - el.x) + math.abs(z - el.z) > 3000 then return end
    pcall(bp.vital.EN_RemoveFromScene, p)
    log.info(("[mptraffic] машина #%d заявлена другим игроком — своя такая же (#%d) убрана"):format(el.id, pid))
end)

-- номер машины, к которой относится только что созданный водитель | nil
function M.last_car()
    if last and clock() - last.t <= M.DRIVER_WINDOW then return last.pid end
    return nil
end

require("bp.mp.client").on("__vehok", function(pid, elid)
    pid = math.tointeger(pid)
    local w = pid and pending[pid]
    pending[pid or -1] = nil
    local el = bp.mpelem.get(math.tointeger(type(elid) == "table" and elid.id or elid) or -1)
    if not w or not el or E.get(pid) ~= w.p then
        if w and not w.claim and E.valid(w.p) then pcall(bp.vital.EN_RemoveFromScene, w.p) end
        if el then bp.mp.trigger("__vehdrop", el.id) end      -- машины уже нет — элемент не нужен
        return
    end
    bp.mpelem.adopt(el, w.p, pid)
    el.traffic_own = true
    if w.claim then log.info(("[mptraffic] машина игры #%d стала элементом сервера #%d"):format(pid, el.id)) end
    stats.adopted = stats.adopted + 1
    if stats.adopted <= 20 then log.info(("[mptraffic] машина трафика игры #%d стала элементом сервера #%d"):format(pid, el.id)) end
end)
require("bp.mp.client").on("__vehno", function(pid)
    pid = math.tointeger(pid)
    local w = pid and pending[pid]
    pending[pid or -1] = nil
    if w and w.claim then claim_refused[pid] = w.p; log.info(("[mptraffic] машина игры #%d: сервер отказал"):format(pid)); return end
    if w and E.get(pid) == w.p then pcall(bp.vital.EN_RemoveFromScene, w.p) end
    stats.refused = stats.refused + 1
end)

-- моя машина трафика убрана игрой — серверу (один раз)
function M.gone(el)
    if el.traffic_dropped then return end
    el.traffic_dropped = true
    bp.mp.trigger("__vehdrop", el.id)
    stats.dropped = stats.dropped + 1
    log.info(("[mptraffic] машина трафика #%d убрана игрой (далеко) — серверу"):format(el.id))
end

events.on("frame", function()
    local t = clock()
    for pid, w in pairs(pending) do
        if t - w.t > M.PENDING_TIME then
            pending[pid] = nil
            if E.get(pid) == w.p then pcall(bp.vital.EN_RemoveFromScene, w.p) end
        end
    end
end)

-- Машины трафика, которые веду я: ИИ водителя тормозит перед людьми (t_car::CheckProximity), но кукол других игроков и
-- NPC сервера не видит (их нет в sv_ent) — сбивал их, не останавливаясь. После его проверки (событие ядра
-- "car_proximity") — та же зона впереди по куклам: кто-то есть — стоять (K.car_ai.stop = 1), как сделала бы игра.
M.SIDE_PAD = 120           -- см к полуширине корпуса
local K = require("bp.known")
M.STOP_HOLD = 1.5          -- с: после остановки держать «стоять» (без дрожания «стоп — поехали»)
local last_fwd, stop_until = {}, {}   -- [машина] = { x, z } последнее направление на ходу; [машина] = до какого времени стоять
local function blocked(car)
    local x, y, z = E.pos(car)
    local _, yaw = E.angles(car)
    local fx, fz = math.sin(yaw or 0), math.cos(yaw or 0)
    -- на ходу «вперёд» — по скорости тела (углы машины с ИИ могут не обновляться)
    local rb = mem.read(car + K.entity.rigid, "ptr")
    local v = rb and rb ~= 0 and mem.read(rb + 0x118, "f32", 3)
    if v then
        local sp = math.sqrt(v[1] * v[1] + v[3] * v[3])
        if sp > 100 then
            fx, fz = v[1] / sp, v[3] / sp
            last_fwd[car] = { fx, fz }
        elseif last_fwd[car] then
            fx, fz = last_fwd[car][1], last_fwd[car][2]   -- стоит: углы машины с ИИ не обновляются — последнее направление
        end
    end
    local half_w = (mem.read(car + 0x1F0, "f32") or 200) / 2 + M.SIDE_PAD
    local reach = (mem.read(car + 0x1F8, "f32") or 450) / 2 + K.car_ai.obstacle_dist
    local function test(obj)
        local px, py, pz = mem.read(obj + 0x20, "f32"), mem.read(obj + 0x24, "f32"), mem.read(obj + 0x28, "f32")
        if not px or math.abs(py - y) > 300 then return false end
        local dx, dz = px - x, pz - z
        local ahead = dx * fx + dz * fz
        local side = math.abs(dx * fz - dz * fx)
        return ahead > 0 and ahead < reach and side < half_w
    end
    if bp.mpsync then for _, obj in bp.mpsync.each() do if test(obj) then return true end end end
    if bp.mpped then for _, obj in bp.mpped.each_puppet() do if test(obj) then return true end end end
    return false
end
events.on("car_proximity", function(ev)
    if not online() then return end
    local el = bp.mpelem.of_entity(ev.car)
    if not el or not el.traffic_own then return end
    if (mem.read(ev.car + K.car_ai.no_stop, "i32") or 0) ~= 0 then return end
    local t = clock()
    if blocked(ev.car) then stop_until[ev.car] = t + M.STOP_HOLD end
    if (stop_until[ev.car] or 0) > t then mem.write(ev.car + K.car_ai.stop, "i32", 1) end
end)

function M.stats() return stats end

console.register("MPTRAFFIC", function()
    local own, lines = 0, {}
    if bp.mpelem then
        for el in bp.mpelem.each("vehicle") do
            if el.traffic_own and el.ent then own = own + 1 end
            if el.data and el.data.__traffic then
                local x, y, z
                if el.ent and E.valid(el.ent) then x, y, z = E.pos(el.ent) end
                lines[#lines + 1] = ("#%d %s: копия %s, сервер %.0f %.0f %.0f, пакетов движения %d"):format(el.id,
                    el.syncing and "веду я" or "ведёт другой", x and ("в %.0f %.0f %.0f"):format(x, y, z) or "НЕТ",
                    el.x or 0, el.y or 0, el.z or 0, el.applied or 0)
            end
        end
    end
    lines[#lines + 1] = ("заявок %d, принято %d, отказов %d, убрано игрой %d; веду машин трафика сейчас: %d"):format(
        stats.requests, stats.adopted, stats.refused, stats.dropped, own)
    return table.concat(lines, "; ")
end)

return M
