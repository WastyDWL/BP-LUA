-- Рагдолл: убитые персонажи падают по физике, а не анимацией смерти (ядро: pose.ragdoll, src/ragdoll.cpp).
--
-- Автоматически: каждый кадр — персонажи в радиусе RANGE от Сола; кто только что умер, тому — рагдолл
-- с толчком от Сола (FORCE см/с вбок, LIFT — вверх).
--   bp.ragdoll.start(p [, vx, vy, vz])  — сделать тело рагдоллом вручную; bp.ragdoll.enabled(true | false)
-- Консоль: RAGDOLL on | off | test (ближайшему, хоть живому — проверка) | stop (всех) | decor on|off
--          | detach <кость…> | detach off (кости, которые при смерти слетают как шляпа)
local M = {}
if type(pose) ~= "table" or not pose.ragdoll then return M end

local E = require("bp.entity")
local K = require("bp.known")
-- трассировка мира для тел: геометрия и все объекты, включая декор (лавочки, урны)
if pose.ragdoll_trace_flags then pose.ragdoll_trace_flags(K.trace.skip_soft | K.trace.decor) end
local RANGE = 6000          -- 60 м
-- люди: прохожие и сюжетные (enpc), бойцы фракций и солдаты (mhtm), сам Сол (play — если камера смерти его рисует)
local TYPES = { "enpc", "mhtm", "robo", "play" }   -- robo — солдаты
local function each_human()          -- id, указатель по всем типам TYPES подряд
    local ti, it = 0, nil
    return function()
        while true do
            if it then
                local id, u = it()
                if id then return id, u end
            end
            ti = ti + 1
            if not TYPES[ti] then return nil end
            it = E.each(TYPES[ti])
        end
    end
end
local FORCE, LIFT = 400, 0    -- от стрелка, по ходу пули; вверх не толкаем (иначе подпрыгивает)
-- сила удара (см/с) по типу оружия последнего попадания (K.entity.hit_weapon); нет в таблице — FORCE.
-- Направление и часть тела ядро берёт само из попадания (pose.last_hit): луч пули и номер части от игры.
M.force = {
    [3]  = 360,     -- пистолеты
    [11] = 780,     -- дробовики (несколько дробин сразу)
    [20] = 580,
}

local SAVE = "ragdoll.lua"
local on = false -- экспериментальная механика: включается вручную
do
    local chunk = love and love.filesystem and love.filesystem.load(SAVE)
    local ok, t = false, nil
    if chunk then ok, t = pcall(chunk) end
    if ok and type(t) == "table" and type(t.enabled) == "boolean" then on = t.enabled end
end
local function save() if love and love.filesystem then love.filesystem.write(SAVE, ("return { enabled = %s }\n"):format(tostring(on))) end end

-- ядру: рагдолл сразу в момент смертельного попадания (перехват t_*::shot) и сила по оружию
local function push_config()
    if pose.ragdoll_config then pose.ragdoll_config({ auto = on, default = FORCE, force = M.force }) end
end

function M.enabled(v)
    if v ~= nil then on = v and true or false; save(); push_config() end
    return on
end

local bodies = {}           -- [id] = true — тела-рагдоллы (номера сущностей игра переиспользует)
-- под номером всё ещё человек? (номер могли отдать бутылке, машине… — тогда тело забыть, сущность не трогать)
local function still_human(p)
    if not p or not E.valid(p) or not E.is_unit(p) then return false end
    for _, t in ipairs(TYPES) do if E.is(p, t) then return true end end
    return false
end
local function push_from(p, from)
    local x, _, z = E.pos(p)
    local fx, _, fz = E.pos(from)
    local dx, dz = x - fx, z - fz
    local l = math.sqrt(dx * dx + dz * dz)
    if l < 1 then return 0, LIFT, 0 end
    return dx / l * FORCE, LIFT, dz / l * FORCE
end

-- сбила машина? Ближайшая быстрая машина рядом с телом -> её скорость (см/с) или nil
local CAR_RANGE, CAR_MIN_SPEED, CAR_MEMORY = 500, 300, 1.5     -- 5 м, от ~11 км/ч, помнить 1.5 с
-- наезд: машина вплотную и едет на человека — рагдолл сразу, до анимации сбивания игры
local CAR_CONTACT, CAR_HIT_SPEED, CAR_ALIVE_MAX = 260, 500, 4.0  -- 2.6 м от центра машины, от ~18 км/ч; живой — 4 с
local car_started = {}      -- [id] = время старта рагдолла от наезда
local clock = 0
local near_car = {}         -- [id человека] = { t, vx, vy, vz, speed } — быстрая машина недавно была рядом
-- раз в кадр: быстрые машины -> кто из людей рядом с ними (смерть от удара игра засчитывает позже,
-- машина к тому времени уже проехала мимо)
local function track_cars(humans)
    local C = require("bp.car")
    local fast = {}
    for _, c in C.each() do
        local ok, vx, vy, vz = pcall(C.velocity, c)
        if ok then
            local sp = math.sqrt(vx * vx + vy * vy + vz * vz)
            if sp > CAR_MIN_SPEED then fast[#fast + 1] = { c, vx, vy, vz, sp } end
        end
    end
    if #fast == 0 then return end
    for _, u in ipairs(humans) do
        for _, f in ipairs(fast) do
            local ok, d = pcall(E.distance, f[1], u)
            -- ближе 1.1 м к центру — сидит в машине (водитель, пассажир), не сбит
            if ok and d > 110 and d < CAR_CONTACT and f[5] > CAR_HIT_SPEED and u ~= bp.player.ptr() then
                local id = E.id(u)
                local cx, _, cz = E.pos(f[1])
                local ux, _, uz = E.pos(u)
                local ahead = (ux - cx) * f[2] + (uz - cz) * f[4] > 0     -- человек по ходу машины
                if ahead and not bodies[id] then
                    -- полная скорость машины; машина в физике — едущий ящик (тело не проходит сквозь неё)
                    local cy = select(2, E.pos(f[1]))
                    pose.ragdoll(id, f[2], math.min(450, f[5] * 0.3), f[4], -1, "car", cx, cy, cz, f[2], f[3], f[4])
                    bodies[id] = "car"; car_started[id] = clock
                end
            end
            if ok and d < CAR_RANGE then
                local id = E.id(u)
                local old = near_car[id]
                if not old or clock - old.t > 0.3 or f[5] >= old.speed then
                    near_car[id] = { t = clock, vx = f[2], vy = f[3], vz = f[4], speed = f[5] }
                end
            end
        end
    end
end
local function car_hit(p)
    local id = E.id(p)
    local hit = pose.last_hit and pose.last_hit(id)
    if hit and hit.age < 1.5 then return nil end           -- убит выстрелом
    local c = near_car[id]
    if not c or clock - c.t > CAR_MEMORY then return nil end
    return { c.vx, c.vy, c.vz, c.speed }
end

function M.start(p, vx, vy, vz)
    if not p or not E.valid(p) then return false end
    if bodies[E.id(p)] and vx == nil then return true end   -- уже рагдолл (наезд) — не перезапускать
    local car = vx == nil and car_hit(p)
    if car then                                       -- сбит: скорость машины, подброс вверх по скорости
        pose.ragdoll(E.id(p), car[1] * 0.8, math.min(450, car[4] * 0.3), car[3] * 0.8, -1, "car")
        bodies[E.id(p)] = true
        return true
    end
    if vx == nil then
        local pl = bp.player.ptr()
        if pl then vx, vy, vz = push_from(p, pl) else vx, vy, vz = 0, 0, 0 end
        -- сила — по оружию последнего попадания (направление по лучу пули ядро поправит само)
        local ok, w = pcall(mem.read, p + K.entity.hit_weapon, "u8")
        local f = ok and M.force[w]
        if f then
            local l = math.sqrt(vx * vx + vz * vz)
            if l > 0 then vx, vz = vx / l * f, vz / l * f else vx = f end
        end
    end
    pose.ragdoll(E.id(p), vx, vy, vz)
    bodies[E.id(p)] = true
    return true
end

push_config()

local alive = {}            -- [id] = true — был жив на прошлой проверке
local check = 0
events.on("frame", function(dt)
    -- каждый кадр: смерть надо застать до анимации смерти игры (иначе сидящий уже «встаёт» со скамьи)
    if not on then return end
    local pl = bp.player.ptr()
    if not pl then return end
    clock = clock + (dt or 0)
    local seen, living = {}, {}
    for _, u in each_human() do
        local ok, d = pcall(E.distance, u, pl)
        if ok and d < RANGE then
            local id = E.id(u)
            seen[id] = true
            local dead = E.dead(u)
            if not dead then living[#living + 1] = u end
            if dead and alive[id] then M.start(u) end
            if not dead and bodies[id] == true then pose.ragdoll_stop(id); bodies[id] = nil end   -- номер у живого
            if bodies[id] == "car" then                  -- сбит: умер — обычное тело; жив дольше 4 с — встаёт сам
                if dead then bodies[id] = true
                elseif clock - (car_started[id] or 0) > CAR_ALIVE_MAX then pose.ragdoll_stop(id); bodies[id] = nil end
            end
            alive[id] = not dead
        end
    end
    for id in pairs(alive) do if not seen[id] then alive[id] = nil end end
    track_cars(living)
    -- сущность — за телом: коллизия, тень, «обыскать», попадания пуль считаются от неё, а не от меша
    for id in pairs(bodies) do
        local info = pose.ragdoll_info(id)
        local p = info and info.stage >= 2 and E.get(id)
        if p and not still_human(p) then pose.ragdoll_stop(id); bodies[id] = nil; p = nil end
        if p and E.valid(p) and info.pelvis then
            local x, y, z = E.pos(p)
            local px, py, pz = info.pelvis[1], info.pelvis[2], info.pelvis[3]
            local ny = math.min(y, py - 15)          -- упал с уступа — ниже; иначе на прежней высоте
            if (px - x) ^ 2 + (pz - z) ^ 2 + (ny - y) ^ 2 > 4 then pcall(E.teleport, p, px, ny, pz) end
        end
    end
    check = check + (dt or 0)
    if check > 2 then                                 -- тела, которых больше нет, — убрать
        check = 0
        for id, c in pairs(near_car) do if clock - c.t > CAR_MEMORY then near_car[id] = nil end end
        for id, kind in pairs(bodies) do
            local p = E.get(id)
            if kind == "test" then p = p and E.valid(p) and p or nil; if p then goto next end end
            if p and not still_human(p) then pose.ragdoll_stop(id); bodies[id] = nil
            elseif kind ~= "car" and (not p or not E.valid(p) or not E.dead(p)) then pose.ragdoll_stop(id); bodies[id] = nil end
            if kind == "car" and (not p or not E.valid(p)) then pose.ragdoll_stop(id); bodies[id] = nil end
            ::next::
        end
    end
end)
events.on("game_start", function() alive = {}; bodies = {}; near_car = {}; car_started = {}; pcall(pose.ragdoll_stop) end)

-- ---------------------------------------------------------------- GRAB: унести человека (проверка)
-- GRAB — схватить ближайшего человека перед собой (до 4 м); ещё раз GRAB — отпустить. Мёртвый висит перед Солом
-- (рагдолл: грудь тянется к точке, остальное болтается), живой переносится целиком.
local GRAB_RANGE, GRAB_DIST, GRAB_HEIGHT = 400, 130, 115
local grabbed = nil          -- { id, dead }
local function view_forward()
    local yaw = bp.camera_yaw and bp.camera_yaw()
    if not yaw then return nil end
    return -math.sin(yaw), math.cos(yaw)   -- куда смотрит камера (по тому, как компас ставит метку прямо по курсу)
end
local function hold_point(pl)
    local fx, fz = view_forward()
    if not fx then return nil end
    local x, y, z = E.pos(pl)
    return x + fx * GRAB_DIST, y + GRAB_HEIGHT, z + fz * GRAB_DIST
end
local function grab_pick(pl)
    local fx, fz = view_forward()
    if not fx then return nil end
    local px, _, pz = E.pos(pl)
    local best, bd
    for _, u in each_human() do
        if u ~= pl then
            local x, _, z = E.pos(u)
            local dx, dz = x - px, z - pz
            local d = math.sqrt(dx * dx + dz * dz)
            if d < GRAB_RANGE and d > 1 and (dx * fx + dz * fz) / d > 0.6 and (not bd or d < bd) then best, bd = u, d end
        end
    end
    return best
end
events.on("frame", function()
    if not grabbed then return end
    local pl = bp.player.ptr()
    local p = E.get(grabbed.id)
    if not pl or not p or not E.valid(p) then grabbed = nil; return end
    local x, y, z = hold_point(pl)
    if not x then return end
    if E.dead(p) then
        if not pose.ragdoll_grab(grabbed.id, x, y, z) then          -- ещё не рагдолл (только умер / не рисовался)
            if not bodies[grabbed.id] then M.start(p, 0, 0, 0) end
        end
    else
        local _, py = E.pos(pl)
        pcall(E.teleport, p, x, py, z)
    end
end)
events.on("game_start", function() grabbed = nil end)
console.register("GRAB", function()
    local pl = bp.player.ptr()
    if not pl then return "нет игрока" end
    if grabbed then
        pcall(pose.ragdoll_grab, grabbed.id)
        local id = grabbed.id; grabbed = nil
        return ("отпущен #%d"):format(id)
    end
    local u = grab_pick(pl)
    if not u then return "перед собой (до 4 м) никого нет" end
    grabbed = { id = E.id(u) }
    if E.dead(u) and not bodies[grabbed.id] then M.start(u, 0, 0, 0) end
    return ("схвачен #%d (%s, %s) — GRAB ещё раз, чтобы отпустить"):format(grabbed.id, tostring(E.name(u)),
        E.dead(u) and "тело" or "живой")
end)

console.register("RAGDOLL", function(args)
    local cmd = (args or ""):lower():match("%S+") or ""
    if cmd == "on" then M.enabled(true); return "рагдолл включён"
    elseif cmd == "off" then M.enabled(false); return "рагдолл выключен"
    elseif cmd == "decor" then                         -- RAGDOLL decor on|off — тела видят лавочки, урны (и прочий декор)
        local v = (args or ""):lower():match("decor%s+(%S+)")
        local f = pose.ragdoll_trace_flags()
        if v == "off" then f = f & ~K.trace.decor elseif v == "on" then f = f | K.trace.decor end
        f = pose.ragdoll_trace_flags(f)
        return ("декор для тел: %s (флаги 0x%X)"):format((f & K.trace.decor) ~= 0 and "вкл" or "выкл", f)
    elseif cmd == "detach" then                        -- RAGDOLL detach <кость> [кость…] | off — проба: эти кости слетают как шляпа
        local rest = (args or ""):match("^%s*%S+%s*(.*)$") or ""
        local list = {}
        if rest:lower() ~= "off" then for w in rest:gmatch("%S+") do list[#list + 1] = w end end
        local cur = pose.ragdoll_detach and pose.ragdoll_detach(list) or {}
        return #cur > 0 and ("при смерти отцепляются: " .. table.concat(cur, ", ")) or "отцепление костей выключено"
    elseif cmd == "stop" then pose.ragdoll_stop(); bodies = {}; return "все тела убраны"
    elseif cmd == "test" then
        local pl = bp.player.ptr()
        if not pl then return "нет игрока" end
        local best, bd
        for _, u in each_human() do
            local ok, d = pcall(E.distance, u, pl)
            if ok and u ~= pl and (not bd or d < bd) then best, bd = u, d end
        end
        if not best then return "нет NPC рядом" end
        M.start(best)
        bodies[E.id(best)] = "test"                   -- живой «для проверки»: очистка его не снимает
        return ("рагдолл: #%d (%s), %.1f м"):format(E.id(best), tostring(E.name(best)), bd / 100)
    end
    return ("RAGDOLL on | off | test | stop | decor on|off — сейчас %s, тел %d"):format(on and "вкл" or "выкл", pose.ragdolls())
end)

return M
