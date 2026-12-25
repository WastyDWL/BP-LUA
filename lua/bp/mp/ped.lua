-- NPC сервера (bp.mpped, этап M3 по GDD): элементы "ped" (createPed в ресурсе) — как машины, по образцу MTA.
--
--   Синхронизатор (ближайший игрок, решает сервер — событие "__vsync"): создаёт настоящего NPC (bp.npc.spawn: сущность
--   с серверной половиной, ИИ игры ведёт его сам) и M.SYNC_HZ раз в секунду шлёт PSYNC: позиция, поворот и снимок
--   сетевой таблицы NPC (bp.clent.nvt_snapshot — значения полей, которые заполняет t_walkunit::UpdateNetTable: углы,
--   анимации, флаги) — без разбора полей.
--   Остальные: клиентская кукла (bp.clent, класс 'enpc' — только клиентский объект, как чужой игрок): начальное
--   сообщение пешего (t_walkunit::writemsg(1)), затем каждый кадр — снимок в свою таблицу того же класса
--   (bp.clent.nvt_load), позиция — интерполированная между снимками (M.DELAY), -> readmsg(2) родным кодом.
--   Сменился синхронизатор: у нового кукла заменяется настоящим NPC в той же точке, у старого — наоборот.
--
-- Урон: стрелок проверяет пулю и по куклам NPC (bp.mpcombat) -> HIT { pd } -> сервер (onPedDamage) -> DAMAGE { pd }
-- синхронизатору -> M.apply_damage: родной shot настоящего NPC (vtable +0x90, как t_player::shot). Смерть: у
-- синхронизатора NPC стал мёртвым (+0x938 == 10) — данные "__ped" { dead = true } -> сервер onPedWasted; остальные
-- видят тело по снимку (анимации смерти — в таблице). Мёртвого заново не создаём.
-- Разговор: диалог игры есть только у настоящего NPC. Игрок нажал «использовать» (E — бит 0x4 флагов управления героя
-- +0x1022C; или правая кнопка мыши — взаимодействие с наведённым), глядя на куклу NPC ближе M.TALK_RANGE, — серверу "__pedtake": ведение NPC переходит к нему, кукла
-- сменяется настоящим NPC в той же точке; следующее «использовать» — родной диалог.
-- Заселение (server.cfg population): систему прохожих игры bp.mpworld не блокирует — она сама выбирает точку на
-- тропинке, модель и маршрут и создаёт прохожего. Здесь он перехватывается (событие ядра "entity_created", 'enpc'):
-- серверу заявка "__pedreq"(номер, SID, x, y, z, поворот, Init State), прохожий ждёт ответа (M.PENDING_TIME).
-- "__pedok"(номер, элемент) — он и есть настоящий NPC элемента (я синхронизатор), "__pedno" — убрать. Когда система
-- игры уберёт его сама (далеко, 10–70 с жизни), — "__peddrop"(элемент): сервер убирает элемент у всех.
-- Жителей карты мультиплеер убирает (bp.mpworld) — NPC сервера он не трогает (M.of_entity).
-- NPC карты (server.cfg map_npcs): игра ставит их при загрузке уровня у всех одинаково. Здесь они запоминаются по
-- ключу (SID, тип, точка постановки — из буфера создания), после загрузки — "__mapreg" серверу (один элемент на ключ
-- на весь мир). Ведущий «усыновляет» своего NPC карты (родной ИИ, диалоги), у остальных свой заменяется куклой, как
-- только идут снимки ведущего; никто не ведёт (все далеко) — у каждого свой. Класс NPC — данные __pclass (enpc, mhtm).
-- Снимок неподвижного NPC шлётся раз в M.IDLE_SEND с (иначе десятки NPC карты забивали бы канал).
-- Консоль: MPPED — NPC сервера: кто ведёт, настоящий NPC / кукла, позиции, снимков отправлено / принято.
local E = require("bp.entity")
local K = require("bp.known")
local P = require("bp.mp.protocol")
local CL = require("bp.mp.clent")
local M = {}

M.SYNC_HZ = 20
-- Кукла показывает NPC в прошлом: по времени ОТПРАВИТЕЛЯ (смещение часов — как у машин), задержка — 1.5 интервала
-- между снимками (не меньше DELAY_MIN), новее последнего — по скорости не дальше EXTRAPOLATE. По времени приёма были
-- рывки (пакеты приходят неровно).
M.DELAY_MIN, M.DELAY_MAX, M.EXTRAPOLATE = 0.08, 0.4, 0.2
M.SIZE = { 30, 100, 30 }   -- см: размер пешего для начального сообщения (как у игрока, t_player init)
M.SPAWN_STATE = 5          -- Init State настоящего NPC: прохожий (bp.npc.STATE.passer) — ходит сам

local by_ent = {}          -- [указатель настоящего NPC] = элемент
local map_spawn = {}       -- [номер] = { k, sid, x, y, z, t, st } — NPC карты этого мира (поставлены при загрузке)
local map_by_key = {}      -- [ключ] = номер
local map_sent = false
local cell_loading = false -- идёт подгрузка клетки карты (событие ядра map_cell): её NPC — NPC карты
local cell_new = {}        -- номера NPC карты из подгрузок после регистрации — серверу по концу подгрузки
local cell_before = nil    -- [номер] = объект: люди до начала подгрузки клетки
local cell_born = {}       -- [номер] = объект: появились во время подгрузки клетки — NPC карты
local not_map_logged = 0
M.IDLE_SEND = 1.0
M.MAP_TYPES = { enpc = true, mhtm = true }
local function class_of(el) local c = el.data and el.data.__pclass; return (type(c) == "string" and #c == 4) and c or "enpc" end
local pending = {}         -- [номер прохожего игры] = { p, t } — ждёт ответа сервера на заявку
M.PENDING_TIME = 5
M.DRIVER_STATE = 30        -- Init State водителя машины трафика (game.dll 0x620A8405)
local creating = false     -- создаём сами (spawn_real) — не заявка
local stats = { sent = 0, recv = 0, spawned = 0, puppets = 0, bad = 0 }
local PS = "<HffffI4"      -- элемент, x, y, z, поворот, время отправителя (мс); дальше u8 n и n байт

M.TALK_RANGE = 400        -- см: кукла NPC ближе (и не под прицелом) — «использовать» забирает его ведение
M.TALK_CONE = 0.8          -- cos угла между взглядом и направлением на NPC
local USE_BIT = 0x4
local DEAD = 10           -- +0x938: состояние «мёртв» (как у машин и игрока)
local function is_dead(el) local st = el.data and el.data.__ped; return type(st) == "table" and st.dead == true end
local function online() return bp.mp and bp.mp.state() == "online" and bp.mpelem end
local function clock() return love and love.timer and love.timer.getTime() or os.clock() end

-- ---------------------------------------------------------------- настоящий NPC (у синхронизатора)
local function real(el)
    local p = el.ped_pid and E.get(el.ped_pid)
    if p and E.valid(p) and E.sid(p) == el.model then return p end
    return nil
end

local function drop_real(el)
    local p = real(el)
    if p then by_ent[p] = nil; pcall(bp.vital.EN_RemoveFromScene, p) end
    el.ped_pid = nil
end

local function spawn_real(el)
    local x, y, z = el.px or el.x, el.py or el.y, el.pz or el.z
    creating = true
    local st = math.tointeger(el.data and el.data.__pinit) or M.SPAWN_STATE
    local ok, pid = pcall(bp.npc.spawn, { sid = el.model, x = x, y = y, z = z, state = st, type = class_of(el) })
    creating = false
    if not ok then pid = nil end
    local p = pid and E.get(pid)
    if not p then
        el.ped_fail = (el.ped_fail or 0) + 1
        if el.ped_fail <= 3 then log.error(("[mpped] NPC #%d (SID 0x%X) не создан"):format(el.id, el.model or 0)) end
        return
    end
    el.ped_pid, el.ped_fail = pid, nil
    by_ent[p] = el
    local yaw = el.pyaw or el.b
    if yaw then
        local a, _, c = E.angles(p)
        mem.write(p + K.entity.angles, "f32", a, yaw, c)
    end
    stats.spawned = stats.spawned + 1
    log.info(("[mpped] NPC #%d (SID 0x%X): веду я — настоящий NPC #%d в %.0f %.0f %.0f"):format(el.id, el.model, pid, x, y, z))
end

-- ---------------------------------------------------------------- кукла (у остальных)
-- ---------------------------------------------------------------- водитель машины трафика (у не-синхронизатора)
-- Кукла в машину не садится (только клиентский объект) — висела на крыше. Поэтому у остальных водитель — свой
-- настоящий NPC (Init State 30), посаженный в свою копию машины родным кодом (K.unit_use_vehicle, как система
-- трафика): поза и анимации водителя — игры. Машину по-прежнему ставит VSYNC; маршрута у копии нет — не едет сам.
local function drop_local_driver(el)
    local p = el.drv_pid and E.get(el.drv_pid)
    if p and E.valid(p) then by_ent[p] = nil; pcall(bp.vital.EN_RemoveFromScene, p) end
    el.drv_pid, el.drv_car = nil, nil
end
local use_vehicle
local function local_driver(el, t)
    local car_el = bp.mpelem.get(math.tointeger(type(el.data.__pveh) == "table" and el.data.__pveh.id or el.data.__pveh) or -1)
    local car = car_el and car_el.ent
    if not car or not E.valid(car) then drop_local_driver(el); return end
    local p = el.drv_pid and E.get(el.drv_pid)
    if p and E.valid(p) and el.drv_car == car then
        -- водитель — пеший юнит, рисуется в своей точке +0x20; за машиной, которая едет сама, его переносит игра,
        -- а нашу копию двигает синхронизация — водитель оставался там, где сел (машина уезжала пустой). Ставим его
        -- в машину так же, как у синхронизатора: смещение (водитель − машина) из последних PSYNC и VSYNC
        local cx, cy, cz = E.pos(car)
        local h = el.phist and el.phist[#el.phist]
        local ox, oy, oz = 0, 0, 0
        if h and car_el.x then ox, oy, oz = h.x - car_el.x, h.y - car_el.y, h.z - car_el.z end
        if ox * ox + oy * oy + oz * oz > 400 * 400 then ox, oy, oz = 0, 0, 0 end    -- снимки разного времени
        mem.write(p + K.entity.origin, "f32", cx + ox, cy + oy, cz + oz)
        el.drv_off = math.sqrt(ox * ox + oy * oy + oz * oz)
        return
    end
    drop_local_driver(el)
    if (el.drv_try or 0) + 2 > t then return end
    el.drv_try = t
    local x, y, z = E.pos(car)
    creating = true
    local ok, pid = pcall(bp.npc.spawn, { sid = el.model, x = x, y = y + 50, z = z, state = M.DRIVER_STATE })
    creating = false
    p = ok and pid and E.get(pid)
    if not p then return end
    use_vehicle = use_vehicle or native.fn(module.base("game.dll") + K.unit_init_in_car, "thiscall", "pi>v")
    -- слот водителя машины (+0xC60) — сначала: t_car::svRcvMsg(0x80DC) только ставит флаг «водитель на месте»
    -- (+0xC78 |= 0x2000000), если водитель уже в слоте (0x6202C30A); без слота копия считалась пустой (в неё садился
    -- игрок), флаг не ставился — водителя не было видно
    mem.write(car + K.car.driver, "i16", pid)
    local sok, serr = pcall(use_vehicle, p, E.id(car))
    if not sok then log.error("[mpped] посадка водителя: " .. tostring(serr)) end
    el.drv_pid, el.drv_car = pid, car
    by_ent[p] = el
    log.info(("[mpped] водитель машины трафика #%d: свой NPC #%d посажен в копию машины #%d (в машине: %s)"):format(el.id,
        pid, car_el.id, tostring(mem.read(p + K.entity.car_id, "i16") == E.id(car) and mem.read(car + K.car.driver, "i16") == pid
        and (mem.read(car + K.car.door_state, "u32") or 0) & 0x2000000 ~= 0)))
end

local function drop_puppet(el)
    if el.pup and CL.valid(el.pup, el.pup_pid) then pcall(CL.delete, el.pup, el.pup_pid) end
    el.pup, el.pup_pid = nil, nil
end

local function spawn_puppet(el, s)
    local pid = CL.free_pid()
    if not pid then return end
    local sid = el.model or 0
    local model = (bp.vital.sidGetModelID(sid) or 0) & 0xFF
    local cls = class_of(el)
    local obj, err = CL.create(cls, pid, function(w)        -- как t_walkunit::writemsg(1), без типа
        w:origin(s.x, s.y, s.z)
        for i = 1, 3 do w:word(M.SIZE[i]) end
        w:byte(model)
        w:bit(sid > 0)
        if sid > 0 then w:short(sid) end
        w:byte(0)
        w:byte(0)
        w:bit(false)
    end)
    if not obj then
        log.error(("[mpped] кукла NPC #%d не создана: %s"):format(el.id, tostring(err)))
        return
    end
    el.pup, el.pup_pid = obj, pid
    el.pup_src = el.pup_src or CL.new_nvt(cls)
    stats.puppets = stats.puppets + 1
    log.info(("[mpped] NPC #%d (SID 0x%X): кукла #%d (ведёт другой игрок)"):format(el.id, sid, pid))
end

local vec
-- позиция и снимок NPC в момент t (свои часы)
local function sample(el, t)
    local h = el.phist
    local delay = math.max(M.DELAY_MIN, math.min(M.DELAY_MAX, (el.pgap or 0.05) * 1.5 + 0.03))
    local rt = t + (el.poff or 0) - delay
    if rt <= h[1].ts then return h[1].x, h[1].y, h[1].z, h[1] end
    for i = #h - 1, 1, -1 do
        local a, b = h[i], h[i + 1]
        if rt >= a.ts and rt <= b.ts then
            local k = (rt - a.ts) / (b.ts - a.ts)
            return a.x + (b.x - a.x) * k, a.y + (b.y - a.y) * k, a.z + (b.z - a.z) * k, (k < 0.5) and a or b
        end
    end
    local b, a = h[#h], h[#h - 1]
    if not a or b.ts - a.ts < 0.01 then return b.x, b.y, b.z, b end
    local k = math.min(M.EXTRAPOLATE, rt - b.ts) / (b.ts - a.ts)
    return b.x + (b.x - a.x) * k, b.y + (b.y - a.y) * k, b.z + (b.z - a.z) * k, b
end

local function update_puppet(el, t)
    local h = el.phist
    if not h or #h == 0 then return end
    local x, y, z, b = sample(el, t)
    if not el.pup or not CL.valid(el.pup, el.pup_pid) then
        el.pup = nil
        spawn_puppet(el, { x = x, y = y, z = z })
        if not el.pup then return end
    end
    local src = el.pup_src
    if not CL.nvt_load(src, b.vals) then
        stats.bad = stats.bad + 1
        if stats.bad <= 5 then log.error(("[mpped] NPC #%d: снимок не подходит к таблице куклы (%d байт)"):format(el.id, #b.vals)) end
        return
    end
    vec = vec or mem.alloc(16)
    mem.write(vec, "f32", x, y, z)
    local cw = CL.begin_set()
    bp.vital.nvtSetOrigin(src, 0, vec)
    CL.end_set(cw)
    CL.update(el.pup, src)
    el.px, el.py, el.pz, el.pyaw = x, y, z, b.yaw
end

-- ---------------------------------------------------------------- приём / отправка
function M._on_psync(data)
    local n = data:byte(2) or 0
    local pos = 3
    local t = clock()
    for _ = 1, n do
        local id, x, y, z, yaw, ms, p2 = string.unpack(PS, data, pos)
        local len = data:byte(p2) or 0
        local vals = data:sub(p2 + 1, p2 + len)
        pos = p2 + 1 + len
        local el = bp.mpelem.get(id)
        if el and el.type == "ped" and not el.syncing then
            local ts = ms / 1000
            local off = ts - t
            if not el.poff or off > el.poff or math.abs(off - el.poff) > 2 then el.poff = off
            else el.poff = el.poff * 0.995 + off * 0.005 end
            el.phist = el.phist or {}
            local h = el.phist
            if #h > 0 and ts < h[#h].ts - 5 then for i = #h, 1, -1 do h[i] = nil end end   -- отправитель сменился
            if #h == 0 or ts > h[#h].ts then
                if #h > 0 then
                    local gap = ts - h[#h].ts
                    el.pgap = el.pgap and (el.pgap * 0.9 + gap * 0.1) or gap
                end
                h[#h + 1] = { t = t, ts = ts, x = x, y = y, z = z, yaw = yaw, vals = vals }
                if #h > 30 then table.remove(h, 1) end
            end
            stats.recv = stats.recv + 1
        end
    end
end

local next_send = 0
local function send(t)
    if t < next_send then return end
    next_send = t + 1 / M.SYNC_HZ
    local parts, n = {}, 0
    for el in bp.mpelem.each("ped") do
        local p = el.syncing and real(el)
        if p and n < 32 then
            local tbl = mem.read(p + 0x10, "ptr")
            if tbl and tbl ~= 0 then
                local vals = CL.nvt_snapshot(tbl)
                local x, y, z = E.pos(p)
                local _, yaw = E.angles(p)
                local same = el.sent_vals == vals and el.px and math.abs(el.px - x) + math.abs(el.py - y) + math.abs(el.pz - z) < 1
                if #vals <= 255 and (not same or t - (el.sent_t or 0) >= M.IDLE_SEND) then
                    parts[#parts + 1] = string.pack(PS, el.id, x, y, z, yaw or 0, math.floor(t * 1000) & 0xFFFFFFFF)
                        .. string.char(#vals) .. vals
                    el.px, el.py, el.pz, el.pyaw, el.plen = x, y, z, yaw, #vals
                    el.sent_vals, el.sent_t = vals, t
                    n = n + 1
                end
            end
        end
    end
    if n > 0 then
        bp.mp._send_raw(string.pack("BB", P.T.PSYNC, n) .. table.concat(parts), P.CH_SYNC, false)
        stats.sent = stats.sent + n
    end
end

-- «использовать» у куклы NPC — забрать ведение (для разговора)
local use_was = false
local function check_use()
    local me = bp.player.ptr()
    if not me or me == 0 then return end
    -- флаги управления: клиентский объект героя (cl_ent, ввод этого кадра — до StateManual, который переносит их в
    -- серверный и обнуляет источник) и серверный (перенесённые в прошлом кадре)
    local pid = E.id(me)
    local cl = pid and mem.read(bp.vital.data.cl_ent + pid * 4, "ptr")
    local f = (mem.read(me + K.player_ctl.flags, "u32") or 0)
    if cl and cl ~= 0 then f = f | (mem.read(cl + K.player_ctl.flags, "u32") or 0) end
    local on = f & USE_BIT ~= 0
    local edge = on and not use_was
    use_was = on
    -- правая кнопка мыши — взаимодействие с тем, на что наведён прицел («Поговорить»)
    local rmb = input and input.pressed and input.pressed(input.VK.RBUTTON)
    if not edge and not rmb then return end
    M.use_presses = (M.use_presses or 0) + 1
    if M.use_presses <= 10 then log.info(("[mpped] «использовать» нажато (флаги 0x%X)"):format(f)) end
    local x, y, z = E.pos(me)
    local yaw = bp.camera_yaw and bp.camera_yaw() or select(2, E.angles(me)) or 0
    local fx, fz = math.sin(yaw), math.cos(yaw)
    local best, bd
    -- кукла под прицелом (как «Поговорить» игры: K.player_ctl.infocus) — на любом расстоянии
    local fid = mem.read(me + K.player_ctl.infocus, "i16") or -1
    if M.use_presses <= 10 then log.info(("[mpped] под прицелом #%d"):format(fid)) end
    if fid > 0 then
        for el in bp.mpelem.each("ped") do
            if el.pup and el.pup_pid == fid and CL.valid(el.pup, el.pup_pid) then
                local px, py, pz = mem.read(el.pup + 0x20, "f32"), mem.read(el.pup + 0x24, "f32"), mem.read(el.pup + 0x28, "f32")
                best, bd = el.id, math.sqrt((px - x) ^ 2 + (py - y) ^ 2 + (pz - z) ^ 2)
            end
        end
    end
    for elid, obj in (best and function() end or M.each_puppet()) do
        local px, py, pz = mem.read(obj + 0x20, "f32"), mem.read(obj + 0x24, "f32"), mem.read(obj + 0x28, "f32")
        local dx, dz = px - x, pz - z
        local d = math.sqrt(dx * dx + dz * dz)
        if d < M.TALK_RANGE and math.abs(py - y) < 200 and (d < 60 or (dx * fx + dz * fz) / d > M.TALK_CONE)
            and (not bd or d < bd) then best, bd = elid, d end
    end
    if best then
        bp.mp.trigger("__pedtake", best)
        log.info(("[mpped] «использовать» у куклы NPC #%d (%.1f м) — прошу ведение для разговора"):format(best, bd / 100))
    end
end

-- ---------------------------------------------------------------- кадр
events.on("frame", function()
    if not online() then return end
    local t = clock()
    for el in bp.mpelem.each("ped") do
        local ok, err = pcall(function()
            local lp = el.data and el.data.__pkey and M.map_local(el)
            if lp and not el.syncing and (is_dead(el) or (el.phist and #el.phist > 0 and clock() - el.phist[#el.phist].t < 2)) then
                -- NPC карты ведёт другой (идут снимки) или он мёртв — свой убрать, показывать куклу
                by_ent[lp] = nil
                pcall(bp.vital.EN_RemoveFromScene, lp)
                map_by_key[el.data.__pkey] = nil
            elseif lp and not el.syncing then
                return                                      -- никто не ведёт (все далеко) — свой NPC карты как есть
            elseif lp and el.syncing and not real(el) then
                el.ped_pid = E.id(lp)                       -- веду я — мой NPC карты и есть настоящий
                by_ent[lp] = el
                log.info(("[mpped] NPC карты #%d (SID 0x%X): веду я — свой NPC карты #%d"):format(el.id, el.model or 0, el.ped_pid))
            end
            if is_dead(el) or el.ped_dead_sent then
                -- мёртв: тело у синхронизатора лежит, пока игра его не уберёт; куклы — по последнему снимку. Водитель
                -- машины трафика у остальных — свой NPC в копии: убрать, показать куклу (поза смерти — из снимка)
                if not el.syncing then
                    if el.drv_pid then
                        drop_local_driver(el)
                        log.info(("[mpped] водитель #%d погиб у синхронизатора — свой водитель убран, кукла"):format(el.id))
                    end
                    update_puppet(el, t)
                end
            elseif el.syncing then
                drop_puppet(el)
                -- водитель машины трафика перешёл ко мне (угон): мой водитель в моей копии и есть настоящий NPC
                if el.drv_pid and not el.ped_pid then
                    el.ped_pid, el.drv_pid, el.drv_car = el.drv_pid, nil, nil
                    log.info(("[mpped] водитель #%d: веду я — мой водитель в машине стал настоящим NPC"):format(el.id))
                end
                local p = real(el)
                -- водитель вышел из машины (угон, остов): дальше он обычный NPC — у остальных кукла, не водитель
                if p and el.data and el.data.__pveh and mem.read(p + K.entity.car_id, "i16") <= 0 and not el.pveh_cleared then
                    el.pveh_cleared = true
                    bp.mpelem.set_data(el, "__pveh", false)
                    log.info(("[mpped] водитель #%d вышел из машины — теперь обычный NPC"):format(el.id))
                end
                if not p and el.ped_managed then
                    -- прохожего заселения убрала система игры (далеко) — элемент убрать у всех
                    if not el.ped_dropped then
                        el.ped_dropped = true
                        bp.mp.trigger("__peddrop", el.id)
                        log.info(("[mpped] прохожий #%d убран игрой (далеко) — серверу"):format(el.id))
                    end
                elseif not p and (el.ped_try or 0) + 2 <= t then el.ped_try = t; spawn_real(el) end
                if p and mem.read(p + K.entity.state, "i32") == DEAD then
                    el.ped_dead_sent = true
                    bp.mpelem.set_data(el, "__ped", { dead = true })
                    log.info(("[mpped] NPC #%d погиб — сообщаю серверу"):format(el.id))
                end
            elseif el.data and el.data.__pveh then
                -- водитель машины трафика у не-синхронизатора: свой NPC за рулём своей копии машины
                drop_puppet(el)
                if el.ped_pid then drop_real(el) end          -- вёл я раньше (машину забрали)
                local_driver(el, t)
            else
                if el.ped_pid then
                    log.info(("[mpped] NPC #%d: ведёт другой игрок — настоящий NPC убран"):format(el.id))
                    drop_real(el)
                end
                if el.drv_pid then drop_local_driver(el) end  -- был водителем, вышел — теперь кукла
                update_puppet(el, t)
            end
        end)
        if not ok and not el.ped_err then el.ped_err = true; log.error("[mpped] " .. tostring(err)) end
    end
    pcall(send, t)
    pcall(M.prune_pending, t)
    pcall(M.register_map)
    pcall(M.flush_map, t)
    local ok, err = pcall(check_use)
    if not ok and not M.use_err then M.use_err = true; log.error("[mpped] использовать: " .. tostring(err)) end
end)

events.on("mp_element_destroy", function(el)
    if el.type ~= "ped" then return end
    drop_real(el)
    drop_puppet(el)
    drop_local_driver(el)
end)
events.on("mp_status", function(st)
    if st == "online" or not bp.mpelem then return end
    for el in bp.mpelem.each("ped") do drop_real(el); drop_puppet(el) end
end)
events.on("game_start", function()                 -- мир пересоздан — объекты прошлого мира недействительны
    by_ent = {}
    map_spawn, map_by_key, map_sent = {}, {}, false
    cell_before, cell_born, not_map_logged = nil, {}, 0
    if not bp.mpelem then return end
    for el in bp.mpelem.each("ped") do el.ped_pid, el.pup, el.pup_pid, el.pup_src = nil, nil, nil, nil end
end)

-- ---------------------------------------------------------------- заселение: заявки на прохожих игры
-- мир готов давно (bp.mpworld.population_ready — те же часы, что включают систему прохожих): NPC, которых игра создаёт при загрузке карты, — не
-- прохожие заселения (их убирает bp.mpworld); заявки во время загрузки клали клиента (серый экран, 2026-10-20)
local function world_ready()
    local ok, me = pcall(bp.player.ptr)
    return ok and me and me ~= 0 and bp.mpworld and bp.mpworld.population_ready() or false
end

events.on("entity_created", function(ev)
    if creating or not M.MAP_TYPES[ev.type] or not online() then return end
    if not world_ready() or cell_loading then return end   -- NPC карты (загрузка, подгрузка клетки) — M.capture_map
    local w = bp.mp.world and bp.mp.world() or {}
    if w.population ~= true then return end
    local st = bp.npc.prop(ev.buf, "Init State")
    -- от систем игры: прохожие (pb), патрули (patrol), бродяги (rambler); водитель машины трафика (Init State 30) —
    -- с её номером (машина создаётся сразу перед ним)
    local car = st == M.DRIVER_STATE and bp.mptraffic and bp.mptraffic.last_car() or nil
    if st == M.DRIVER_STATE and not car then return end
    -- с сюжетом (кооператив) NPC сценариев миссий — не заявки: только прохожие и водители трафика
    if w.story == true and st ~= M.SPAWN_STATE and not car then return end
    local p = E.get(ev.id)
    if not p then return end
    local x, y, z = E.pos(p)
    local _, yaw = E.angles(p)
    pending[ev.id] = { p = p, t = clock() }
    bp.mp.trigger("__pedreq", ev.id, E.sid(p), x, y, z, yaw or 0, st or M.SPAWN_STATE, car or false, ev.type)
    stats.requests = (stats.requests or 0) + 1
end)

require("bp.mp.client").on("__pedok", function(pid, elid)
    pid = math.tointeger(pid)
    local w = pid and pending[pid]
    pending[pid or -1] = nil
    local el = bp.mpelem.get(math.tointeger(type(elid) == "table" and elid.id or elid) or -1)
    if not w or not el or E.get(pid) ~= w.p then
        if w and E.valid(w.p) then pcall(bp.vital.EN_RemoveFromScene, w.p) end
        return
    end
    el.ped_pid, el.ped_managed = pid, true
    by_ent[w.p] = el
    stats.adopted = (stats.adopted or 0) + 1
    if stats.adopted <= 20 then log.info(("[mpped] прохожий игры #%d стал NPC сервера #%d"):format(pid, el.id)) end
end)
require("bp.mp.client").on("__pedno", function(pid)
    pid = math.tointeger(pid)
    local w = pid and pending[pid]
    pending[pid or -1] = nil
    if w and E.get(pid) == w.p then pcall(bp.vital.EN_RemoveFromScene, w.p) end
    stats.refused = (stats.refused or 0) + 1
end)

-- NPC карты этого мира — серверу (после загрузки, один раз за мир, пачками)
function M.register_map()
    if map_sent or not world_ready() then return end
    local w = bp.mp.world and bp.mp.world() or {}
    if w.map_npcs ~= true then return end
    map_sent = true
    local batch, total = {}, 0
    for pid, r in pairs(map_spawn) do
        local p = E.get(pid)
        if p and E.valid(p) and E.sid(p) == r.sid then
            map_by_key[r.k] = pid
            batch[#batch + 1] = { k = r.k, sid = r.sid, x = r.x, y = r.y, z = r.z, t = r.t, st = r.st }
            total = total + 1
            if #batch == 32 then bp.mp.trigger("__mapreg", batch); batch = {} end
        else
            map_spawn[pid] = nil
        end
    end
    if #batch > 0 then bp.mp.trigger("__mapreg", batch) end
    log.info(("[mpped] NPC карты этого мира: %d — серверу"):format(total))
end
-- подгрузка клетки карты (ядро: хук mapLoadDone): её NPC — не заявки заселения (их ловит M.capture_map)
-- Кто появился между началом и концом подгрузки — NPC карты этой клетки. После регистрации только они становятся
-- NPC карты: спаунеры игры (полицейский у участка — каждые 10 с, когда его копию убрали в пользу куклы) ставили
-- новых, и каждый становился новым NPC сервера — дубли (2026-10-21).
local function people()
    local set = {}
    for tp in pairs(M.MAP_TYPES) do for id, p in E.each(tp) do set[id] = p end end
    return set
end
events.on("map_cell", function(ev)
    cell_loading = ev.phase == "begin"
    if not map_sent then cell_before = nil; return end
    if cell_loading then cell_before = people(); return end
    if not cell_before then return end
    for id, p in pairs(people()) do
        if cell_before[id] ~= p then cell_born[id] = p end
    end
    cell_before = nil
end)

-- NPC карты: bp.mpworld убирает жителей карты — горожан и бойцов отдаёт сюда (true — не убирать). Ключ — тип, SID и
-- номер сущности: у NPC карты номер из файлов уровня (у всех клиентов одинаков), точка же к этому времени уже другая
-- (ходит). Ловить в entity_created не вышло: NPC загрузки уровня создаются не через stCreateEntity (лог 2026-10-20:
-- «NPC карты этого мира: 0»). Новые после регистрации — серверу пачкой раз в секунду (M.flush_map).
function M.capture_map(p, tp)
    if not M.MAP_TYPES[tp] or not bp.mp then return false end
    local w = bp.mp.world and bp.mp.world() or {}
    if w.map_npcs ~= true then return false end
    local pid, sid = E.id(p), E.sid(p)
    if not pid or not sid or sid <= 0 then return false end
    if map_sent and not (map_spawn[pid] and map_spawn[pid].sid == sid) and cell_born[pid] ~= p then
        -- после загрузки мира и не из подгрузки клетки: поставил спаунер или сценарий миссии — не NPC карты. Без сюжета
        -- bp.mpworld его уберёт; с сюжетом (кооператив, bp.mpquest) — остаётся у клиента: цели и враги миссий сценарий
        -- каждого клиента ставит сам по общим триггерам
        local keep = w.story == true
        not_map_logged = not_map_logged + 1
        if not_map_logged <= 20 then
            log.info(("[mpped] %s #%d (SID 0x%X) — не из загрузки карты (спаунер / миссия), не NPC карты%s"):format(tp, pid, sid,
                keep and ", остаётся (сюжет)" or ""))
        end
        return keep
    end
    cell_born[pid] = nil
    if map_spawn[pid] and map_spawn[pid].sid == sid then
        -- игра поставила его снова (мы убирали его в пользу куклы) — снова к своему элементу: кадр уберёт, если ведёт другой
        if map_sent then map_by_key[map_spawn[pid].k] = pid end
        return true
    end
    local x, y, z = E.pos(p)
    local st = mem.read(p + K.entity.state, "i32") or 1
    local r = { k = ("%s:%X:%d"):format(tp, sid, pid), sid = sid, x = x, y = y, z = z, t = tp, st = st }
    map_spawn[pid] = r
    if map_sent then cell_new[#cell_new + 1] = pid end
    return true
end
local next_flush = 0
function M.flush_map(t)
    if t < next_flush or #cell_new == 0 or not map_sent then return end
    next_flush = t + 1
    local batch = {}
    for _, pid in ipairs(cell_new) do
        local r, p = map_spawn[pid], E.get(pid)
        if r and p and E.sid(p) == r.sid then
            map_by_key[r.k] = pid
            batch[#batch + 1] = { k = r.k, sid = r.sid, x = r.x, y = r.y, z = r.z, t = r.t, st = r.st }
            if #batch == 32 then bp.mp.trigger("__mapreg", batch); batch = {} end
        end
    end
    if #batch > 0 then bp.mp.trigger("__mapreg", batch) end
    log.info(("[mpped] новых NPC карты: %d — серверу"):format(#cell_new))
    cell_new = {}
end

-- свой NPC карты элемента (по ключу) | nil
function M.map_local(el)
    local pid = map_by_key[el.data.__pkey]
    local p = pid and E.get(pid)
    local r = pid and map_spawn[pid]
    if p and r and E.valid(p) and E.sid(p) == r.sid then return p end
    return nil
end

-- без ответа — убрать (сервер недоступен)
function M.prune_pending(t)
    for pid, w in pairs(pending) do
        if t - w.t > M.PENDING_TIME then
            pending[pid] = nil
            if E.get(pid) == w.p then pcall(bp.vital.EN_RemoveFromScene, w.p) end
        end
    end
end

-- ---------------------------------------------------------------- урон (DAMAGE { pd } от сервера — я синхронизатор)
local vfrom, vdir
function M.apply_damage(v)
    local el = bp.mpelem.get(math.tointeger(v.pd) or -1)
    local p = el and real(el)
    if not p then return end
    vfrom = vfrom or mem.alloc(16)
    vdir = vdir or mem.alloc(16)
    mem.write(vfrom, "f32", v.x or 0, v.y or 0, v.z or 0)
    mem.write(vdir, "f32", v.dx or 0, v.dy or 0, v.dz or 0)
    local shooter = (bp.mpsync and bp.mpsync.pid(v.a)) or 0
    local me = bp.player.ptr()
    if v.a == bp.mp.me() and me then shooter = E.id(me) end
    local shot = native.fn(mem.read(mem.read(p, "ptr") + 0x90, "ptr"), "thiscall", "piippfiii>v")
    local before = mem.read(p + K.entity.state, "i32")
    shot(p, (math.tointeger(v.w) or 0) & 0xFFFF, 0, vfrom, vdir, v.d or 0, math.tointeger(v.part) or 4, 0, shooter)
    stats.damage = (stats.damage or 0) + 1
    local pl = bp.mp.players()[v.a]
    log.info(("[mpped] урон по NPC #%d от %s: часть %s%s"):format(el.id, pl and pl.name or "?", tostring(v.part),
        (before ~= DEAD and mem.read(p + K.entity.state, "i32") == DEAD) and ", погиб" or ""))
end

-- ---------------------------------------------------------------- журнал разговоров (диагностика)
-- С кем начат разговор (NPC карты / свой клон / прохожий), реплики и варианты: видно, отвечает ли NPC и где обрыв.
local function who(id)
    local p = E.get(id)
    if not p then return "нет сущности" end
    local el = by_ent[p]
    if type(el) == "table" then
        return ("NPC сервера #%d%s, веду %s"):format(el.id, el.data and el.data.__pkey and " (карты)" or "", el.syncing and "я" or "не я")
    end
    local r = map_spawn[id]
    if r then return "свой NPC карты, " .. r.k end
    return "не NPC сервера"
end
events.on("dialog_start", function(ev)
    if not online() then return end
    log.info(("[mpdlg] разговор: SID 0x%X, сущность #%d (%s), вид %d"):format(ev.sid or 0, ev.id or -1, who(ev.id or -1), ev.kind or -1))
end)
events.on("dialog_line", function(text, sid)
    if not online() or not text or text == "" then return end
    log.info(("[mpdlg] реплика SID 0x%X: %s"):format(sid or 0, text:sub(1, 80)))
end)
events.on("dialog_choices", function(list, sid)
    if not online() or type(list) ~= "table" or #list == 0 then return end
    log.info(("[mpdlg] вариантов %d (SID 0x%X): %s"):format(#list, sid or 0, tostring(list[1]):sub(1, 60)))
end)

-- ---------------------------------------------------------------- API
-- куклы NPC сервера (у меня — не синхронизатора): for elid, obj in bp.mpped.each_puppet() do … end
function M.each_puppet()
    local list = {}
    if bp.mpelem then
        for el in bp.mpelem.each("ped") do
            if el.pup and CL.valid(el.pup, el.pup_pid) then list[#list + 1] = { el.id, el.pup } end
        end
    end
    local i = 0
    return function()
        i = i + 1
        if list[i] then return list[i][1], list[i][2] end
    end
end
-- элемент NPC сервера для настоящего NPC p | nil (bp.mpworld их не убирает)
function M.of_entity(p)
    if by_ent[p] then return by_ent[p] end
    local w = bp.mp and bp.mp.world and bp.mp.world() or {}
    if w.map_npcs == true then
        local pid = E.id(p)
        local r = pid and map_spawn[pid]
        if r and E.sid(p) == r.sid then return true end
    end
    for _, w in pairs(pending) do if w.p == p then return true end end
    return nil
end
function M.stats() return stats end

console.register("MPPED", function()
    if not bp.mpelem then return "мультиплеер не запущен" end
    local out = {}
    for el in bp.mpelem.each("ped") do
        local p = real(el)
        local line
        if el.syncing then
            local x, y, z = p and E.pos(p)
            line = ("#%d SID 0x%X: веду я, NPC %s%s, таблица %s байт"):format(el.id, el.model or 0,
                p and ("#" .. el.ped_pid) or "нет", x and (" в %.0f %.0f %.0f"):format(x, y, z) or "", tostring(el.plen))
        elseif el.data and el.data.__pveh then
            local dp = el.drv_pid and E.get(el.drv_pid)
            local car_el = bp.mpelem.get(math.tointeger(type(el.data.__pveh) == "table" and el.data.__pveh.id or el.data.__pveh) or -1)
            local car = car_el and car_el.ent
            local dist
            if dp and car and E.valid(car) then
                local x1, y1, z1 = E.pos(dp)
                local x2, y2, z2 = E.pos(car)
                dist = math.sqrt((x1 - x2) ^ 2 + (y1 - y2) ^ 2 + (z1 - z2) ^ 2)
            end
            line = ("#%d водитель машины #%s: свой NPC %s, в машине %s, до машины %s см (смещение от ведущего %s)"):format(el.id,
                car_el and car_el.id or "?", el.drv_pid and ("#" .. el.drv_pid) or "нет",
                tostring(dp and car and mem.read(dp + K.entity.car_id, "i16") == E.id(car)),
                dist and ("%.0f"):format(dist) or "?", el.drv_off and ("%.0f"):format(el.drv_off) or "?")
        else
            local h = el.phist and el.phist[#el.phist]
            local ox, oy, oz
            if el.pup and CL.valid(el.pup, el.pup_pid) then ox, oy, oz = E.pos(el.pup) end
            line = ("#%d SID 0x%X: кукла %s%s, последний снимок %s"):format(el.id, el.model or 0,
                el.pup and ("#" .. el.pup_pid) or "нет", ox and (" в %.0f %.0f %.0f"):format(ox, oy, oz) or "",
                h and ("%.0f %.0f %.0f, %d байт, %.1f с назад"):format(h.x, h.y, h.z, #h.vals, clock() - h.t) or "нет")
        end
        out[#out + 1] = line
    end
    out[#out + 1] = ("снимков отправлено %d, принято %d, NPC создано %d, кукол %d, ошибок снимка %d; заселение: заявок %d,"
        .. " принято %d, отказов %d"):format(stats.sent, stats.recv, stats.spawned, stats.puppets, stats.bad,
        stats.requests or 0, stats.adopted or 0, stats.refused or 0)
    return table.concat(out, "; ")
end)

return M
