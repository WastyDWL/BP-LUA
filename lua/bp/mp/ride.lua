-- Пассажиры мультиплеера (bp.mpride). В игре нет поездки вдвоём: посадка (t_car::UseCommand, cmd 2) пишет игрока в
-- единственное место — водителя (+0xC60). Раньше второй игрок садился за руль чужой копии и ездил у себя на машине,
-- которую никто не видел.
--
-- Здесь: «использовать» у машины сервера, за рулём которой другой игрок, — посадка игры отменяется (событие ядра
-- car_use), серверу "__pass"(машина). Сервер (до 3 пассажиров) — всем "__pass"(игрок, машина | 0). Пассажир:
--   * фокус вида и управления — на своей копии машины, как при посадке (t_player::StateGetInCar: svSetFocus(1, 0/1/4,
--     машина)), внешняя камера машины (XCameraSet(1, 1): t_car::GetViewParams берёт XCameraGetViewParams, когда
--     XCameraGet(1) ≠ 0 и машина — фокус 4) — вид от 3-го лица; машину ведёт водитель (VSYNC), ввод игре выключен
--     (kmEnable(0)), чтобы копия не управлялась;
--   * Сол под машиной (M.HIDE_DEPTH), флаги тела как у svGetInCar (0x108), скорость тела обнуляется каждый кадр
--     (иначе разгонялся и разбивался), здоровье частей тела держится не ниже, чем при посадке;
--     у остальных его куклы нет (bp.mpsync, как у водителя);
--   * выход — E или Enter: Сол рядом с машиной, фокус и камера как были. Водитель вышел — пассажир сидит дальше;
--     машины нет (взорвана, убрана) — выходит сам.
-- Пересесть за руль — выйти и сесть заново (место свободно).
-- Консоль: MPRIDE — состояние.
local E = require("bp.entity")
local K = require("bp.known")
local M = {}

M.FOCUS_KINDS = { 0, 1, 4 }   -- как t_player::StateGetInCar
M.FOCUS_MACHINE = 1           -- своя машина сети в одиночной игре
M.CAMERA_SLOT = 1             -- XCameraGet / XCameraSet: камера машины (t_car::GetViewParams)
M.HIDE_DEPTH = 600            -- см под машиной
M.EXIT_SIDE = 250             -- см вбок от машины при выходе
M.EXIT_GUARD = 0.6            -- с после посадки клавиша выхода не считается (та же E)
M.REQUEST_TIME = 3            -- с ждать ответа сервера

local riding = nil            -- { el, t, cam, sol }
local requested = nil         -- { id, t }
local passengers = {}         -- [игрок] = элемент машины
local stats = { rides = 0, refused = 0, blocked = 0 }

local function clock() return love and love.timer and love.timer.getTime() or os.clock() end
local function online() return bp.mp and bp.mp.state() == "online" and bp.mpelem end
local function me() return bp.mp.me() end

-- другой игрок за рулём элемента el | номер игрока или nil
local function driver_of(el)
    local pl = bp.mp.players() or {}
    for id in pairs(pl) do
        if id ~= me() and bp.mpelem.vehicle_of(id) == el then return id end
    end
    return nil
end

local function set_focus(id)
    for _, k in ipairs(M.FOCUS_KINDS) do pcall(bp.vital.svSetFocus, M.FOCUS_MACHINE, k, id) end
end
-- тело Сола (+0x928): флаги как при посадке игрой (svGetInCar: |= 0x108) — было только 0x8, и без обнуления скорости
-- Сол под машиной разгонялся, бился о землю и погибал (2026-10-21). Возвращает прежние флаги
local function body(p) local rb = mem.read(p + K.entity.rigid, "ptr"); return rb ~= 0 and rb or nil end
local function body_in_car(p)
    local rb = body(p)
    if not rb then return nil end
    local f = mem.read(rb + K.entity.rigid_flags, "u32") or 0
    mem.write(rb + K.entity.rigid_flags, "u32", f | K.entity.in_car_flags)
    return f
end
local function body_still(p)
    local rb = body(p)
    if rb then mem.write(rb + K.entity.rigid_vel, "f32", 0, 0, 0) end
end

local function start(el)
    local car = el and el.ent
    local sol = bp.player.ptr()
    if not car or not E.valid(car) or not sol or sol == 0 then
        bp.mp.trigger("__pass", 0)
        return
    end
    local ok, cam = pcall(bp.vital.XCameraGet, M.CAMERA_SLOT)
    riding = { el = el, t = clock(), cam = ok and cam or 0, sol = E.id(sol) }
    set_focus(E.id(car))
    pcall(bp.vital.XCameraSet, M.CAMERA_SLOT, 1)
    pcall(bp.vital.kmEnable, 0)
    riding.rbf = body_in_car(sol)
    body_still(sol)
    local ok2, hp = pcall(bp.player.body_hp)
    riding.hp = ok2 and hp or nil
    stats.rides = stats.rides + 1
    pcall(hud.message, "Вы пассажир. Выйти — E или Enter")
    log.info(("[mpride] пассажир машины #%d (за рулём %s)"):format(el.id, tostring(driver_of(el) or "никого")))
end

local function stop(why)
    local r = riding
    if not r then return end
    riding = nil
    local sol = bp.player.ptr()
    local car = r.el and r.el.ent
    if sol and sol ~= 0 then
        local rb = body(sol)
        if rb and r.rbf then mem.write(rb + K.entity.rigid_flags, "u32", r.rbf) end
        local x, y, z
        if car and E.valid(car) then
            x, y, z = E.pos(car)
            local _, yaw = E.angles(car)
            yaw = yaw or 0
            x, z = x + math.cos(yaw) * M.EXIT_SIDE, z - math.sin(yaw) * M.EXIT_SIDE
        else
            x, y, z = E.pos(sol)
            y = y + M.HIDE_DEPTH
        end
        local gy = E.ground(x, y, z, 300, 1200)
        E.teleport(sol, x, (gy or y) + 20, z)
        body_still(sol)
        set_focus(E.id(sol))
    end
    pcall(bp.vital.XCameraSet, M.CAMERA_SLOT, r.cam or 0)
    pcall(bp.vital.kmEnable, 1)
    log.info(("[mpride] вышел из машины #%d (%s)"):format(r.el and r.el.id or -1, why))
end

-- выйти самому (E / Enter)
local function leave(why)
    if not riding then return end
    bp.mp.trigger("__pass", 0)
    stop(why)
end

-- «использовать» у машины: за рулём другой игрок — пассажиром, не за руль
events.on("car_use", function(ev)
    if not online() or not ev.by_player or ev.cmd ~= 2 then return end
    if riding then ev.cancel = true; return end
    local el = bp.mpelem.of_entity(ev.car)
    if not el then return end
    local d = driver_of(el)
    if not d then return end
    ev.cancel = true
    stats.blocked = stats.blocked + 1
    if requested and clock() - requested.t < M.REQUEST_TIME then return end
    requested = { id = el.id, t = clock() }
    bp.mp.trigger("__pass", el.id)
    log.info(("[mpride] машина #%d: за рулём игрок #%d — прошусь пассажиром"):format(el.id, d))
end)

require("bp.mp.client").on("__pass", function(pid, vid)
    pid, vid = math.tointeger(pid), math.tointeger(vid) or 0
    if not pid then return end
    passengers[pid] = vid ~= 0 and vid or nil
    if pid ~= me() then return end
    local was = requested
    requested = nil
    if vid ~= 0 then
        if riding and riding.el.id == vid then return end
        if riding then stop("пересел") end
        start(bp.mpelem.get(vid))
    elseif riding then
        stop("сервер: машины нет")
    elseif was then
        stats.refused = stats.refused + 1
        pcall(hud.message, "Мест нет")
        log.info(("[mpride] машина #%d: сервер не пустил пассажиром"):format(was.id))
    end
end)

events.on("frame", function()
    if not riding then return end
    if not online() then stop("не в сети"); return end
    local el, sol = riding.el, bp.player.ptr()
    local car = el.ent
    if not sol or sol == 0 or E.dead(sol) then leave("Сол погиб"); return end
    if not car or not E.valid(car) or bp.mpelem.get(el.id) ~= el then leave("машины нет"); return end
    -- управление: фокус 4 на машине — ввод игрока шёл в неё, пассажир ездил сам (kmEnable(0) руль не выключает).
    -- Обнулить ввод героя (клиентский объект — ввод этого кадра, серверный — перенесённый) и управление машины;
    -- машину ставит VSYNC водителя
    local C = K.player_ctl
    local sid = E.id(sol)
    local cl = sid and mem.read(bp.vital.data.cl_ent + sid * 4, "ptr")
    for _, o in ipairs({ sol, cl }) do
        if o and o ~= 0 then mem.write(o + C.fwd, "f32", 0, 0); mem.write(o + C.flags, "u32", 0) end
    end
    mem.write(car + K.car.controls, "u32", 0, 0, 0)
    -- Сол под машиной, без скорости (тело «в технике», скорость обнуляется каждый кадр — не разгоняется)
    local x, y, z = E.pos(car)
    E.teleport(sol, x, y - M.HIDE_DEPTH, z)
    body_still(sol)
    -- страховка: пассажира не задевает ничто — части тела не ниже, чем при посадке
    if riding.hp then
        local ok, hp = pcall(bp.player.body_hp)
        if ok and type(hp) == "table" then
            local fixed = false
            for i, v in ipairs(riding.hp) do
                if hp[i] and hp[i] < v then pcall(bp.player.set_body_hp, i, v); fixed = true end
            end
            if fixed then
                pcall(bp.player.recalc)
                if not riding.hp_logged then riding.hp_logged = true; log.info("[mpride] пассажира задело (тело под машиной) — здоровье возвращено") end
            end
        end
    end
    -- фокус могла вернуть игра (смерть, меню) — снова на машину
    if bp.vital.clGetFocus(4) ~= E.id(car) then set_focus(E.id(car)) end
    if clock() - riding.t > M.EXIT_GUARD and input and input.pressed
        and (input.pressed(input.VK.E) or input.pressed(input.VK.ENTER)) then
        leave("E / Enter")
    end
end)

events.on("mp_status", function(st)
    if st ~= "online" then stop("не в сети"); passengers = {}; requested = nil end
end)
events.on("mp_quit", function(id) passengers[id] = nil end)
events.on("game_start", function() riding = nil; requested = nil end)

-- API
function M.riding() return riding ~= nil end
function M.vehicle() return riding and riding.el or nil end
-- машина, где игрок id пассажир (элемент) | nil
function M.passenger_of(id)
    if id == me() then return riding and riding.el or nil end
    local vid = passengers[id]
    return vid and bp.mpelem.get(vid) or nil
end
function M.stats() return stats end

console.register("MPRIDE", function()
    if not online() then return "мультиплеер не запущен" end
    local out = { ("я: %s; поездок %d, не пустили %d, посадок за чужой руль отменено %d"):format(
        riding and ("пассажир машины #" .. riding.el.id) or "не пассажир", stats.rides, stats.refused, stats.blocked) }
    for id, vid in pairs(passengers) do out[#out + 1] = ("игрок #%d — пассажир машины #%d"):format(id, vid) end
    return table.concat(out, "\n")
end)

return M
