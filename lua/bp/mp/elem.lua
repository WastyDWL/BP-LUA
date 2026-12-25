-- Элементы сервера на клиенте (как в MTA). Сервер bp-server.exe держит дерево элементов: root, корни ресурсов,
-- игроки, машины, свои элементы ресурсов (createElement) и их данные (setElementData). Клиент, загрузив мир
-- (__ready), получает снимок всех элементов, дальше — изменения (ELEM_ADD / ELEM_DEL / ELEM_DATA / ELEM_POS).
-- Номер элемента игрока = номер игрока (bp.mp.players()).
--
-- Машины сервера (createVehicle) создаются в мире этой игры локальной сущностью (номер только этой машины) в
-- точке сервера. Физику машины считает один клиент — синхронизатор (назначает сервер: водитель, у пустой —
-- ближайший игрок; событие "__vsync"): он шлёт VSYNC — состояние твёрдого тела (позиция +0xFC, кватернион +0x108,
-- скорость +0x118, угловой момент +0x124) SYNC_HZ раз в секунду, остальные записывают его в свою копию и зовут
-- t_rigidbody::UpdateDependentVars (матрица, скорости). Сел / вышел — серверу "__veh" (элемент | 0); кто в какой
-- машине — bp.mpelem.vehicle_of(игрок).
--
--   bp.mpelem.get(id) -> элемент | nil          элемент: { id, type, parent, x, y, z, a, b, c, model, strid, data }
--   bp.mpelem.each([тип]) -> итератор элементов
--   bp.mpelem.data(эл, ключ)                    bp.mpelem.set_data(эл, ключ, значение) -> на сервер (он проверяет)
--   bp.mpelem.by_strid(строка)                  bp.mpelem.entity(эл) -> сущность игры (машина) | nil
--   bp.mpelem.of_entity(указатель) -> элемент машины
-- События: mp_element_add(эл), mp_element_destroy(эл), mp_element_data(эл, ключ, старое, новое), mp_element_move(эл)
-- Консоль: MPELEM — элементы.
local P = require("bp.mp.protocol")
local K = require("bp.known")
local E = require("bp.entity")
local M = {}

local els = {}                -- [id] = элемент
local in_vehicle = {}         -- [номер игрока] = элемент машины (у других игроков: "__veh")
M.SYNC_HZ = 15
local RB = { pos = 0xFC, quat = 0x108, vel = 0x118, ang = 0x124 }   -- t_rigidbody: состояние
local VS = "<H" .. string.rep("f", 13) .. "fff" .. "fff" .. "I4I4I4I4" .. "I4"   -- элемент, тело (13 f32), позиция
                                                        -- машины +0x20, башня (3 f32), анимация (4 × u32), время мс

-- анимация техники (bp.known.vehicle_anim): поля класса | nil
local function anim_fields(p)
    if not p then return nil end
    for t, list in pairs(K.vehicle_anim) do if E.is(p, t) then return list, t end end
    return nil
end

-- башня (bp.known.turret): поле текущих углов по классу сущности | nil
local function turret_field(p)
    if not p then return nil end
    for t, off in pairs(K.turret) do if E.is(p, t) then return off end end
    return nil
end
local TWO_PI = 2 * math.pi
local function lerp_angle(a, b, k)
    local d = (b - a) % TWO_PI
    if d > math.pi then d = d - TWO_PI end
    return a + d * k
end
local by_ent = {}             -- [указатель сущности] = элемент
local Methods = {}
P.ElemMT.__index = Methods
P.ElemMT.__tostring = function(e) return ("%s(%d)"):format(e.type or "element", e.id) end
-- элемент в значениях протокола (аргументы событий): известный — сам элемент, иначе заглушка с номером
P.elem_of = function(id) return els[id] or setmetatable({ id = id, data = {} }, P.ElemMT) end

function Methods:get_data(k) return self.data[k] end

local function world_ready()
    local w = bp.mpworld
    if not (w and w.story_removed()) then return false end
    local ok, p = pcall(bp.player.ptr)
    return ok and p and p ~= 0
end

-- ---------------------------------------------------------------- сущности игры (машины)
-- [pid] = { sid, el } — машины, созданные этим модулем (переживают перезагрузку скриптов: после неё снимок сервера
-- снова привязывает их к элементам — удалять нельзя, в машине может сидеть игрок)
local created = {}
local function save_created() bp.mp.persist("mpelem_cars", created) end
local adopt = nil             -- после перезагрузки скриптов: машины прошлого запуска, ждут снимка

local function drop_entity(el)
    local p = el.ent
    el.ent, el.pid = nil, nil
    if not p then return end
    by_ent[p] = nil
    for pid, _ in pairs(created) do if E.get(pid) == p then created[pid] = nil end end
    save_created()
    if E.valid(p) then pcall(bp.vital.EN_RemoveFromScene, p) end
end

local function spawn_vehicle(el)
    local p, pid = bp.netcars.spawn(el.model, el.x, el.y, el.z, K.net.pid_local)
    if not p then
        el.fail = (el.fail or 0) + 1
        if el.fail <= 3 then log.error(("[mpelem] техника #%d (SID 0x%X) не создана: %s"):format(el.id, el.model or 0, tostring(pid))) end
        return
    end
    el.ent, el.pid, el.fail = p, pid, nil
    by_ent[p] = el
    -- машина трафика: с водителем она для игрока заперта (флаг 0x40 снимает сама игра — водитель убит / вышел);
    -- bp.netcars.spawn открывает машины сервера — копию трафика запереть, дальше замок как у синхронизатора (bp.mpcar)
    if el.data and el.data.__traffic then pcall(bp.car.lock, p) end
    -- поворот, который знает сервер (машину уже водили) — сразу
    local rb = type(el.q) == "table" and mem.read(p + K.entity.rigid, "ptr")
    if rb then
        mem.write(rb + 0x108, "f32", el.q[1], el.q[2], el.q[3], el.q[4])
        pcall(bp.vital.t_rigidbody.UpdateDependentVars, rb)
    end
    created[pid] = { sid = el.model, el = el.id }
    save_created()
end

-- машина прошлого запуска скриптов для элемента el (та же модель, жива) — взять её, не создавать новую
local function try_adopt(el)
    if not adopt then return false end
    for pid, rec in pairs(adopt) do
        if type(rec) == "table" and rec.el == el.id then
            adopt[pid] = nil
            local p = E.get(math.tointeger(pid) or -1)
            if p and bp.vehicle.is_vehicle(p) and E.sid(p) == rec.sid then
                el.ent, el.pid, el.fail = p, math.tointeger(pid), nil
                by_ent[p] = el
                created[el.pid] = { sid = rec.sid, el = el.id }
                save_created()
                return true
            end
        end
    end
    return false
end

-- снимок пришёл: машины прошлого запуска без элемента — убрать (кроме той, в которой сидит игрок)
local function drop_unadopted()
    if not adopt then return end
    local mine = bp.vehicle.current()
    if bp.mpride and bp.mpride.riding() then mine = nil end
    local n = 0
    for pid, rec in pairs(adopt) do
        local p = E.get(math.tointeger(pid) or -1)
        if p and p ~= mine and type(rec) == "table" and bp.vehicle.is_vehicle(p) and E.sid(p) == rec.sid then
            pcall(bp.vital.EN_RemoveFromScene, p)
            n = n + 1
        end
    end
    adopt = nil
    if n > 0 then log.info(("[mpelem] убрано машин без элемента сервера: %d"):format(n)) end
end

local function move_entity(el)
    local p = el.ent
    if not p or not E.valid(p) then return end
    if E.is_unit(p) then E.teleport(p, el.x, el.y, el.z) else drop_entity(el) end
end

-- ---------------------------------------------------------------- приём
local function apply_entry(v)
    local id = math.tointeger(v.id)
    if not id then return end
    local el = els[id]
    if el and el.ent and (el.model ~= v.m or el.type ~= v.t) then drop_entity(el) end
    if not el then el = setmetatable({ id = id, data = {} }, P.ElemMT); els[id] = el end
    el.type, el.parent, el.strid = v.t, v.p, v.s
    el.x, el.y, el.z, el.a, el.b, el.c, el.model = v.x, v.y, v.z, v.a, v.b, v.c, v.m
    el.data = type(v.d) == "table" and v.d or {}
    if type(v.q) == "table" then el.q = v.q end
    if el.type == "vehicle" or el.type == "ped" then
        el.syncing = (v.sy ~= nil and v.sy == bp.mp.me()) or nil   -- снимок: веду ли я
        if el.type == "vehicle" and not el.ent then try_adopt(el) end
    end
    el.stale = nil
    events.emit("mp_element_add", el)
end

local function remove(id)
    local el = els[id]
    if not el then return end
    drop_entity(el)
    els[id] = nil
    events.emit("mp_element_destroy", el)
end

function M._on(tp, v)
    if tp == P.T.ELEM_ADD then
        if v.reset then for _, el in pairs(els) do el.stale = true end end
        for _, e in ipairs(v.list or {}) do apply_entry(e) end
        if v.reset then
            for id, el in pairs(els) do if el.stale then remove(id) end end   -- на сервере их больше нет
            drop_unadopted()
        end
    elseif tp == P.T.ELEM_DEL then
        for _, id in ipairs(v.ids or {}) do remove(math.tointeger(id)) end
    elseif tp == P.T.ELEM_DATA then
        local el = els[math.tointeger(v.id) or -1]
        if not el or type(v.k) ~= "string" then return end
        local old = el.data[v.k]
        el.data[v.k] = v.v
        events.emit("mp_element_data", el, v.k, old, v.v)
    elseif tp == P.T.ELEM_POS then
        local el = els[math.tointeger(v.id) or -1]
        if not el then return end
        el.x, el.y, el.z, el.a, el.b, el.c = v.x, v.y, v.z, v.a, v.b, v.c
        move_entity(el)
        events.emit("mp_element_move", el)
    end
end

-- ---------------------------------------------------------------- синхронизация машин (VSYNC)
local function body(el)
    local p = el.ent
    if not p or not E.valid(p) then return nil end
    return mem.read(p + K.entity.rigid, "ptr")
end

-- Остов (машина уничтожена: +0x938 == 10 у своей копии или у синхронизатора — данные "__car"): игра его больше не
-- симулирует и сама не переносит позицию +0x20 и комнату мира за телом. Если продолжать ставить тело по VSYNC, тело и
-- сущность расходятся и остов мигает (отсечение по комнате — от положения камеры). Поэтому остов не синхронизируется:
-- синхронизатор его не шлёт, получатель не ставит; один раз позиция сущности сводится с телом и перепривязывается
-- комната (wldRoomLinkEntity) — дальше остов стоит, как в одиночной игре.
-- Но взрыв отбрасывает машину: пока остов летит и катится, синхронизатор шлёт его как обычно; тело сдвинулось меньше
-- M.REST_MOVE см за M.REST_TIME с — синхронизатор ставит el.wreck_rest (bp.mpcar шлёт его в "__car".rest) и перестаёт
-- слать; получатель закрепляет остов, только когда пришёл rest — в последней точке синхронизатора. По скорости тела
-- судить нельзя: у остова игра тело больше не считает, скорость +0x118 застывает на последнем значении (проверено:
-- -5704 см/с у неподвижного остова).
M.REST_MOVE, M.REST_TIME = 3, 1.5            -- см, с
local function wrecked(el)
    local p = el.ent
    if p and E.valid(p) and bp.vehicle.is_vehicle(p) and mem.read(p + K.car.state, "i32") == K.car.dead then return true end
    local st = el.data and el.data.__car
    return type(st) == "table" and st.dead == true
end
-- остов можно закреплять: у синхронизатора — тело покоится, у получателя — синхронизатор сообщил rest
local function wreck_rested(el, rb)
    if not el.syncing then
        local st = el.data and el.data.__car
        return type(st) == "table" and st.dead == true and st.rest == true
    end
    if el.wreck_rest then return true end
    local p = mem.read(rb + RB.pos, "f32", 3)
    local t = os.clock()
    local r = el.rest_pos
    if not p then return false end
    if not r or (p[1] - r[1]) ^ 2 + (p[2] - r[2]) ^ 2 + (p[3] - r[3]) ^ 2 > M.REST_MOVE ^ 2 then
        el.rest_pos, el.rest_since = p, t
        return false
    end
    if t - el.rest_since < M.REST_TIME then return false end
    el.wreck_rest = true
    return true
end
local function settle_wreck(el)
    if el.wreck_settled then return end
    el.wreck_settled = true
    el.hist = nil
    -- у получателя — последняя позиция машины (+0x20) от синхронизатора (VSYNC несёт её отдельно от центра масс);
    -- у синхронизатора своя позиция верная
    if not el.syncing and el.x and el.y and el.z then mem.write(el.ent + K.entity.origin, "f32", el.x, el.y, el.z) end
    pcall(bp.vital.wldRoomLinkEntity, E.id(el.ent))
    log.info(("[mpelem] машина #%d — остов: синхронизация положения выключена"):format(el.id))
end

-- Машины, которые ведёт другой клиент — как в MTA: получатель их НЕ симулирует сам. Каждый кадр тело ставится
-- точно в состояние, интерполированное между двумя пришедшими по времени ОТПРАВИТЕЛЯ (задержка — ~1.5 интервала
-- между пакетами), новее последнего — продолжается по скорости не дальше EXTRAPOLATE. Подтягивание к цели при своей
-- физике давало выбросы на километры (столкновения при 4–10 кадрах в секунду).
-- +0xFC — центр масс тела, не позиция машины (+0x20 выше на ~0.9 м): позицию игра выводит из тела сама.
M.DELAY_MIN, M.DELAY_MAX = 0.1, 0.5
M.EXTRAPOLATE = 0.25
local function clock() return love and love.timer and love.timer.getTime() or os.clock() end

function M._on_vsync(data)
    local n = data:byte(2) or 0
    local pos = 3
    local t = clock()
    for _ = 1, n do
        local v = { string.unpack(VS, data, pos) }
        pos = v[26]
        local el = els[v[1]]
        if el then
            el.x, el.y, el.z = v[15], v[16], v[17]       -- позиция машины (не центр масс)
            el.q = { v[5], v[6], v[7], v[8] }
            local ts = v[25] / 1000
            el.anim = { v[21], v[22], v[23], v[24] }
            local off = ts - t
            if not el.off or off > el.off or math.abs(off - el.off) > 2 then el.off = off
            else el.off = el.off * 0.995 + off * 0.005 end
            local h = el.hist or {}
            el.hist = h
            if #h > 0 and ts < h[#h].ts - 5 then for i = #h, 1, -1 do h[i] = nil end end   -- отправитель сменился
            if #h == 0 or ts > h[#h].ts then
                if #h > 0 then
                    local gap = ts - h[#h].ts
                    el.gap = el.gap and (el.gap * 0.9 + gap * 0.1) or gap
                end
                h[#h + 1] = { ts = ts, p = { v[2], v[3], v[4] }, q = { v[5], v[6], v[7], v[8] },
                              v = { v[9], v[10], v[11] }, a = { v[12], v[13], v[14] }, tr = { v[18], v[19], v[20] } }
                if #h > 30 then table.remove(h, 1) end
            end
            el.applied = (el.applied or 0) + 1
        end
    end
end

local function lerp3(a, b, k) return { a[1] + (b[1] - a[1]) * k, a[2] + (b[2] - a[2]) * k, a[3] + (b[3] - a[3]) * k } end
local function nlerp(a, b, k)
    local d = a[1] * b[1] + a[2] * b[2] + a[3] * b[3] + a[4] * b[4]
    local sg = d < 0 and -1 or 1                       -- кратчайший путь
    local q, n = {}, 0
    for i = 1, 4 do q[i] = a[i] + (b[i] * sg - a[i]) * k; n = n + q[i] * q[i] end
    n = math.sqrt(n)
    if n < 1e-6 then return b end
    for i = 1, 4 do q[i] = q[i] / n end
    return q
end

-- состояние машины в момент t (свои часы): позиция, поворот, скорость, угловой момент
local function state_at(el, t)
    local h = el.hist
    if not h or #h == 0 or not el.off then return nil end
    local delay = math.max(M.DELAY_MIN, math.min(M.DELAY_MAX, (el.gap or 0.1) * 1.5 + 0.03))
    local rt = t + el.off - delay
    if rt <= h[1].ts then return h[1].p, h[1].q, h[1].v, h[1].a, h[1].tr end
    for i = #h - 1, 1, -1 do
        local a, b = h[i], h[i + 1]
        if rt >= a.ts and rt <= b.ts then
            local k = (rt - a.ts) / (b.ts - a.ts)
            local tr = a.tr and b.tr and { lerp_angle(a.tr[1], b.tr[1], k), lerp_angle(a.tr[2], b.tr[2], k),
                                           lerp_angle(a.tr[3], b.tr[3], k) }
            return lerp3(a.p, b.p, k), nlerp(a.q, b.q, k), lerp3(a.v, b.v, k), lerp3(a.a, b.a, k), tr
        end
    end
    local last = h[#h]
    local dt = math.min(M.EXTRAPOLATE, rt - last.ts)
    return { last.p[1] + last.v[1] * dt, last.p[2] + last.v[2] * dt, last.p[3] + last.v[3] * dt }, last.q, last.v, last.a,
        last.tr
end
M._state_at = state_at

local function show_remote_vehicles()
    local t = clock()
    local mine = bp.vehicle.current()
    if bp.mpride and bp.mpride.riding() then mine = nil end   -- пассажир: фокус на машине, но ведёт её водитель
    for _, el in pairs(els) do
        local rb = el.hist and not el.syncing and el.ent ~= mine and body(el)
        if rb and wrecked(el) and wreck_rested(el, rb) then settle_wreck(el); rb = nil end
        if rb and el.wreck_settled then rb = nil end
        if rb then
            local p, q, v, a, tr = state_at(el, t)
            -- башня (Вулкан, Стрела, танк, машина с пулемётом) — углы синхронизатора; ставятся до UpdateNetTable
            -- (кадр и sv_frame), своя логика копии (без водителя) их не держит
            local tf = tr and turret_field(el.ent)
            if tf then mem.write(el.ent + tf, "f32", tr[1], tr[2], tr[3]) end
            -- анимация (винты, газ, двигатель) — значения синхронизатора, тоже до UpdateNetTable
            local af, at = anim_fields(el.ent)
            if af and el.anim then
                for i, off in ipairs(af) do mem.write(el.ent + off, "u32", el.anim[i] or 0) end
                if at == "eshp" then mem.write(el.ent + K.ship_engine_timer, "f32", 0) end
            end
            -- остов: скорости синхронизатора застывшие (игра тело не считает) — не продолжать по ним
            if p and wrecked(el) then v, a = { 0, 0, 0 }, { 0, 0, 0 } end
            if p then
                -- позиция сущности (+0x20) — со своим смещением от центра масс (иначе до следующего шага физики
                -- сетевая таблица несёт старую позицию — машина на кадр «отстаёт»)
                local cx, cy, cz = mem.read(rb + RB.pos, "f32"), mem.read(rb + RB.pos + 4, "f32"), mem.read(rb + RB.pos + 8, "f32")
                local ox, oy, oz = E.pos(el.ent)
                if cx and ox then
                    mem.write(el.ent + K.entity.origin, "f32", ox + p[1] - cx, oy + p[2] - cy, oz + p[3] - cz)
                end
                mem.write(rb + RB.pos, "f32", p[1], p[2], p[3])
                mem.write(rb + RB.quat, "f32", q[1], q[2], q[3], q[4])
                mem.write(rb + RB.vel, "f32", v[1], v[2], v[3])
                mem.write(rb + RB.ang, "f32", a[1], a[2], a[3])
                pcall(bp.vital.t_rigidbody.UpdateDependentVars, rb)
            end
        end
    end
end

local my_vehicle = 0                -- элемент машины, за рулём которой я (0 — нет)
local next_vsync = 0
local function send_vsync(t)
    if t < next_vsync then return end
    next_vsync = t + 1 / M.SYNC_HZ
    local parts, n = {}, 0
    for _, el in pairs(els) do
        local rb = el.syncing and body(el)
        if rb and wrecked(el) and wreck_rested(el, rb) then settle_wreck(el); rb = nil end
        if rb and el.wreck_settled then rb = nil end
        if rb and n < 32 then
            local x, y, z = mem.read(rb + RB.pos, "f32"), mem.read(rb + RB.pos + 4, "f32"), mem.read(rb + RB.pos + 8, "f32")
            local q = mem.read(rb + RB.quat, "f32", 4)
            local vl = mem.read(rb + RB.vel, "f32", 3)
            local an = mem.read(rb + RB.ang, "f32", 3)
            -- у остова скорости застывают на последних значениях (тело игра больше не считает): слать нули, иначе
            -- получатель продолжает по ним — остов «едет» и уходит под землю
            if wrecked(el) then vl, an = { 0, 0, 0 }, { 0, 0, 0 } end
            local ox, oy, oz = E.pos(el.ent)
            local tf = turret_field(el.ent)
            local tr = tf and mem.read(el.ent + tf, "f32", 3) or { 0, 0, 0 }
            local af = anim_fields(el.ent) or {}
            local a = {}
            for i = 1, 4 do a[i] = af[i] and (mem.read(el.ent + af[i], "u32") or 0) or 0 end
            parts[#parts + 1] = string.pack(VS, el.id, x, y, z, q[1], q[2], q[3], q[4], vl[1], vl[2], vl[3], an[1], an[2], an[3],
                ox, oy, oz, tr[1], tr[2], tr[3], a[1], a[2], a[3], a[4], math.floor(clock() * 1000) & 0xFFFFFFFF)
            el.x, el.y, el.z = ox, oy, oz
            n = n + 1
        end
    end
    if n > 0 then bp.mp._send_raw(string.pack("BB", P.T.VSYNC, n) .. table.concat(parts), P.CH_SYNC, false) end
end

-- сел / вышел из машины сервера — сказать серверу (он сделает водителя синхронизатором)
local function track_my_vehicle()
    local car = bp.vehicle.current()
    if bp.mpride and bp.mpride.riding() then car = nil end   -- пассажир: фокус на машине, но не за рулём
    local el = car and by_ent[car]
    -- машина игры, которой нет на сервере (выдал NPC, миссия): заявить — иначе её никто не видит
    if car and not el and bp.mptraffic and bp.mptraffic.claim then pcall(bp.mptraffic.claim, car) end
    local id = el and el.id or 0
    if id ~= my_vehicle then
        my_vehicle = id
        bp.mp.trigger("__veh", id)
        log.info(id ~= 0 and ("[mpelem] сел в машину сервера #%d"):format(id) or "[mpelem] вышел из машины")
    end
end

require("bp.mp.client").on("__vsync", function(id, on)
    local el = els[math.tointeger(id) or -1]
    if el then el.syncing = on and true or nil end
end)
require("bp.mp.client").on("__veh", function(pid, vid)
    pid, vid = math.tointeger(pid), math.tointeger(vid)
    if not pid then return end
    in_vehicle[pid] = (vid and vid ~= 0) and vid or nil
    events.emit("mp_vehicle", pid, in_vehicle[pid] and els[vid] or nil)
end)

-- машина, в которой сидит игрок номер id (элемент) | nil; свой — по факту, чужие — по "__veh"
function M.vehicle_of(id)
    if id == bp.mp.me() then return my_vehicle ~= 0 and els[my_vehicle] or nil end
    local vid = in_vehicle[id]
    return vid and els[vid] or nil
end

-- ---------------------------------------------------------------- API
function M.get(id) return els[id] end
function M.root() return els[0] end
function M.each(tp)
    local k
    return function()
        local el
        repeat k, el = next(els, k) until k == nil or tp == nil or el.type == tp
        return el
    end
end
function M.by_strid(s) for _, el in pairs(els) do if el.strid == s then return el end end end
function M.data(el, k) return el and el.data[k] end
function M.entity(el) return el and el.ent end
function M.of_entity(p) return by_ent[p] end
-- готовая сущность игры (машина трафика) становится копией элемента el (я синхронизатор)
function M.adopt(el, p, pid)
    if el.ent and el.ent ~= p then drop_entity(el) end
    el.ent, el.pid, el.fail = p, pid, nil
    by_ent[p] = el
end
-- данные элемента: сразу у себя и на сервер (сервер может отклонить — защищённые данные)
function M.set_data(el, k, v)
    if not el or type(k) ~= "string" then return false end
    local old = el.data[k]
    el.data[k] = v
    events.emit("mp_element_data", el, k, old, v)
    return bp.mp._send(P.T.ELEM_DATA, { id = el.id, k = k, v = v })
end

-- ---------------------------------------------------------------- кадр: машины в мир
local orphans_checked = false
-- второй раз — после физики, перед кадром серверной половины (событие ядра "sv_frame", vital.dll!svNewFrame):
-- на экран попадает ровно состояние синхронизатора, а не отскок от столкновения в своей физике (иначе машина
-- другого клиента мигала между двумя положениями — особенно при таранах и на слабых ПК)
events.on("sv_frame", function()
    if bp.mp.state() ~= "online" or not world_ready() then return end
    pcall(show_remote_vehicles)
end)

events.on("frame", function()
    if not orphans_checked then
        -- машины прошлого запуска скриптов (тот же мир): привяжет снимок сервера (try_adopt), лишние уберёт
        orphans_checked = true
        local old = bp.mp.persisted("mpelem_cars")
        if type(old) == "table" and next(old) then adopt = old end
        save_created()
    end
    if bp.mp.state() ~= "online" or not world_ready() then return end
    local t = love and love.timer and love.timer.getTime() or os.clock()
    pcall(track_my_vehicle)
    pcall(send_vsync, t)
    pcall(show_remote_vehicles)
    local made = 0
    for _, el in pairs(els) do
        -- копия машины, которую ведёт другой: свой ИИ ей не нужен (её ставит VSYNC). Посаженный водитель трафика
        -- переводит машину в патруль (+0x938 = 1) — она ехала по своему маршруту против синхронизации: рывки и
        -- мерцание. Состояние — ручное (кроме остова)
        if el.type == "vehicle" and el.ent and not el.syncing and E.valid(el.ent) and E.is(el.ent, "ecar") then
            local st = mem.read(el.ent + K.car.state, "i32")
            if st and st ~= K.car_state.manual and st ~= K.car.dead then
                mem.write(el.ent + K.car.state, "i32", K.car_state.manual)
                if not M.ai_off_logged then
                    M.ai_off_logged = true
                    log.info(("[mpelem] копия машины #%d: ИИ (состояние %d) выключен — её ставит синхронизация"):format(el.id, st))
                end
            end
        end
        -- машину трафика забрал другой игрок: моя машина игры — теперь обычная копия (убрал её трафик — создать заново)
        if el.traffic_own and not el.syncing then el.traffic_own = nil end
        if el.type == "vehicle" and made < 4 then
            if el.ent and not E.valid(el.ent) then by_ent[el.ent] = nil; el.ent = nil end   -- взорвана/убрана игрой
            if not el.ent and el.traffic_own then
                if bp.mptraffic then bp.mptraffic.gone(el) end         -- моя машина трафика убрана игрой — серверу
            elseif not el.ent and el.syncing and el.data and (el.data.__traffic or el.data.__claim) then
                -- машина трафика, которую веду я: её сущность — моя машина игры, ждём "__vehok" (не создавать копию)
            elseif not el.ent and (el.fail or 0) < 3 then spawn_vehicle(el); made = made + 1 end
        end
    end
end)

-- новый мир: сущности прошлого мира недействительны, снимок придёт после __ready
events.on("game_start", function()
    orphans_checked = true
    adopt = nil
    created = {}
    for _, el in pairs(els) do el.ent, el.pid = nil, nil end
    by_ent = {}
    save_created()
end)
events.on("mp_status", function(st)
    if st == "off" then for id in pairs(els) do remove(id) end; in_vehicle = {}; my_vehicle = 0 end
end)
events.on("mp_quit", function(id) in_vehicle[id] = nil end)

console.register("MPELEM", function(args)
    local counts, n = {}, 0
    for _, el in pairs(els) do counts[el.type or "?"] = (counts[el.type or "?"] or 0) + 1; n = n + 1 end
    local parts = {}
    for t, c in pairs(counts) do parts[#parts + 1] = ("%s %d"):format(t, c) end
    local veh = {}
    for el in M.each("vehicle") do
        veh[#veh + 1] = ("#%d SID 0x%X %s%s, принято %d"):format(el.id, el.model or 0, el.ent and "в мире" or "нет в мире",
            el.syncing and ", веду я" or "", el.applied or 0)
    end
    return ("элементов %d (%s)%s"):format(n, table.concat(parts, ", "),
        #veh > 0 and ("; машины: " .. table.concat(veh, ", ")) or "")
end)

return M
