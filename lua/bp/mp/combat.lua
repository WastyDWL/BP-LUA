-- Бой мультиплеера (bp.mpcombat): попадания по чужим игрокам решает сервер (как в MTA).
--
--   Стрелок: каждая своя пуля (событие ядра "player_shot": откуда, углы камеры, оружие) проверяется по куклам чужих
--   игроков — тело куклы — вертикальная капсула, часть тела — по высоте попадания, стена между — луч по миру
--   (E.trace). Если игра сама засчитала попадание по кукле (событие "hit" с жертвой-куклой — t_player::shot), берётся
--   её часть тела. Факт уходит серверу: HIT { t, part, w, d, x, y, z, dx, dy, dz, n }.
--   Сервер проверяет, зовёт onPlayerDamage (ресурс может отменить) и шлёт цели DAMAGE.
--   Цель: DAMAGE -> родной t_player::shot по своему герою (оружие, откуда, направление, расстояние, часть тела) —
--   урон, анимацию, кровь и смерть считает игра. Здоровье и смерть уходят серверу в SYNC (onPlayerWasted).
--
--   Техника: пули её оружия (событие ядра "vehicle_shot" — t_virtualweapon::DoCreateBullet, стрелок — моя техника)
--   проверяются так же, HIT { …, src = "v" }. Взрывы (ракеты, снаряды, гранаты — событие "explosion",
--   doCreateExplosion; снаряд есть только у стрелка) — HIT { e = вид, x, y, z }: сервер рассылает остальным, каждый
--   повторяет взрыв у себя (carshot.explosion) — эффект у всех, урон своему герою считает игра; повтор по машинам
--   сервера отменяется (их урон — свой путь, "car_explode"). Таран: водитель своей техники сближается с куклой на
--   скорости — HIT { t, r = скорость }, цель получает родной t_player::ExplodeEx (урон и толчок) силой от сервера.
--
-- Только клиент своего сервера (bp.mp.client()). Журнал: [mpcombat] … (попадания, принятый урон).
local E = require("bp.entity")
local P = require("bp.mp.protocol")
local M = {}

M.RANGE = 15000            -- см: дальше пуля куклу не ищет
M.RADIUS = 32              -- см: радиус тела куклы
M.FEET = 118.5             -- см: от позиции куклы (таз) вниз до ступней (K.player_pelvis)
M.HEAD_TOP = 102           -- см: от позиции куклы вверх до макушки (глаза — +90, по замеру выстрелов)
M.HEAD_FROM = 180          -- см над ступнями: выше — голова (часть 5)
M.TORSO_FROM = 100         -- см над ступнями: выше — торс (4), ниже — ноги (2)
M.WALL_SLACK = 25          -- см: препятствие ближе попадания на столько — пуля в стену
M.NATIVE_WAIT = 0.25       -- с: попадание игры по кукле относится к выстрелу не старше этого
M.MELEE_RANGE = 160        -- см: досягаемость удара ножом (от точки удара игры — глаз героя)
M.MELEE_RADIUS = 45        -- см: удар ножом — шире пули (взмах)

local shots = {}           -- выстрелы и удары этого кадра (разбор — в следующем кадре: игра успевает засчитать попадание)
local native = {}          -- попадания игры по куклам: { pid, part, dist, t }
local stats = { shots = 0, hits = 0, native = 0, walls = 0, damage = 0, melee = 0, car_hits = 0, car_damage = 0,
                vshots = 0, explosions = 0, replays = 0, rams = 0 }
M.RAM_RADIUS = { car = 260, tank = 420, sam = 380, vulcan = 300, heli = 600, plane = 500, boat = 380 }   -- см от центра
M.RAM_HEIGHT = 250         -- см: по высоте
M.RAM_MIN_SPEED = 500      -- см/с (18 км/ч): медленнее — не таран (сервер проверяет сам: ram_min_speed)
M.RAM_COOLDOWN = 1.0       -- с: одну цель — не чаще
M.EXPLOSION_LOG = 30       -- первых взрывов — в журнал с аргументами (разведка видов и стрелков)
local replaying = false    -- идёт повтор чужого взрыва (carshot.explosion)

local function online() return bp.mp and bp.mp.client() and bp.mp.state() == "online" end

local function my_pid()
    local ok, p = pcall(bp.player.ptr)
    return ok and p and p ~= 0 and E.id(p) or nil
end
-- техника, в которой я сижу (любая: своя копия машины сервера) — номер сущности | nil
local function my_vehicle()
    local ok, v = pcall(bp.vehicle.current)
    return ok and v and E.id(v) or nil, ok and v or nil
end
-- стрелок — я или моя техника
local function mine(shooter)
    if not shooter or shooter < 0 then return false end
    return shooter == my_pid() or shooter == my_vehicle()
end

-- луч (o, d) против вертикальной капсулы куклы с центром c: расстояние вдоль луча и высота над ступнями | nil
local function ray_body(ox, oy, oz, dx, dy, dz, cx, cy, cz, range, radius)
    range, radius = range or M.RANGE, radius or M.RADIUS
    local hx, hz = dx, dz
    local hl = hx * hx + hz * hz
    if hl < 1e-6 then return nil end                        -- выстрел строго вверх/вниз
    local t = ((cx - ox) * hx + (cz - oz) * hz) / hl         -- ближайшая к оси тела точка луча (по горизонтали)
    if t <= 0 or t > range + radius then return nil end
    local px, pz = ox + dx * t - cx, oz + dz * t - cz
    local side = math.sqrt(px * px + pz * pz)
    if side > radius then return nil end
    t = math.max(t - math.sqrt(radius * radius - side * side) / math.sqrt(hl), 0.01)   -- вход в цилиндр
    if t > range then return nil end
    local y = oy + dy * t
    local h = y - (cy - M.FEET)
    if h < 0 or h > M.FEET + M.HEAD_TOP then return nil end
    return t, h
end

local function part_of(h)
    if h >= M.HEAD_FROM then return 5 end
    if h >= M.TORSO_FROM then return 4 end
    return 2
end

-- Событие ядра "player_shot" отдаёт в dx, dy, dz не направление, а углы камеры (тангаж a — вниз положительный,
-- рыскание b, крен): t_weapon::DoCreateBullet передаёт их в MatrixForCamera (0x620244FE), направление пули —
-- столбец 2 матрицы (плюс случайный разброс). Проверено: углы = углы героя +0x2C, столбец 2 = формула ниже.
function M.shot_dir(a, b)
    local ca = math.cos(a)
    return math.sin(b) * ca, -math.sin(a), math.cos(b) * ca
end

events.on("player_shot", function(ev)
    if not online() then return end
    local dx, dy, dz = M.shot_dir(ev.dx, ev.dy)
    shots[#shots + 1] = { x = ev.x, y = ev.y, z = ev.z, dx = dx, dy = dy, dz = dz, w = ev.weapon, t = os.clock() }
    stats.shots = stats.shots + 1
end)

-- пуля оружия техники (t_virtualweapon::DoCreateBullet): стреляет моя техника — как своя пуля
events.on("vehicle_shot", function(ev)
    if not online() then return end
    local vid = my_vehicle()
    if not vid or ev.owner ~= vid then return end
    local dx, dy, dz = M.shot_dir(ev.a, ev.b)
    shots[#shots + 1] = { x = ev.x, y = ev.y, z = ev.z, dx = dx, dy = dy, dz = dz, w = ev.weapon, t = os.clock(),
                          veh = vid }
    stats.vshots = stats.vshots + 1
end)

-- оружие ножа для t_player::shot у цели: номер в таблице оружия игры (game.dll 0x627EF1B2, шаг 4), чей тип 5 —
-- так его ищет t_hitweapon::svHit перед bmAdd
local knife_word
local function knife()
    if knife_word then return knife_word end
    local tab = module.base("game.dll") + 0x7EF1B2
    for i = 0, 31 do
        if mem.read(tab + i * 4, "i16") == 5 then knife_word = i; return i end
    end
    return 0
end
M.knife_word = knife

-- удар ножом Сола (событие ядра "player_melee" из t_hitweapon::svHit: откуда, углы камеры)
events.on("player_melee", function(ev)
    if not online() then return end
    local dx, dy, dz = M.shot_dir(ev.a, ev.b)
    shots[#shots + 1] = { x = ev.x, y = ev.y, z = ev.z, dx = dx, dy = dy, dz = dz, w = knife(), t = os.clock(),
                          melee = true }
    stats.melee = stats.melee + 1
end)

-- попадание, которое засчитала сама игра (t_player::shot по объекту куклы)
events.on("hit", function(ev)
    if not online() or not ev.by_player then return end
    local id = bp.mpsync and bp.mpsync.player_of_pid(ev.victim)
    if not id then return end
    native[#native + 1] = { id = id, part = ev.part, dist = ev.distance, t = os.clock() }
end)

-- попадание по кукле NPC сервера: серверу HIT { pd } — применит синхронизатор NPC
local function send_hit_ped(elid, part, s, dist, h)
    bp.mp._send(P.T.HIT, { pd = elid, part = part, w = s.w, d = dist, x = s.x, y = s.y, z = s.z,
                           dx = s.dx, dy = s.dy, dz = s.dz, m = s.melee or nil, src = s.veh and "v" or nil })
    stats.ped_hits = (stats.ped_hits or 0) + 1
    log.info(("[mpcombat] %s NPC #%d: часть %d (%.0f см над ступнями), %.1f м"):format(s.melee and "удар ножом по" or "попадание по",
        elid, part, h or -1, dist / 100))
end

local function send_hit(id, part, s, dist, by_game)
    bp.mp._send(P.T.HIT, { t = id, part = part, w = s.w, d = dist, x = s.x, y = s.y, z = s.z,
                           dx = s.dx, dy = s.dy, dz = s.dz, n = by_game or nil, m = s.melee or nil,
                           src = s.veh and "v" or nil })
    stats.hits = stats.hits + 1
    if by_game then stats.native = stats.native + 1 end
    local pl = bp.mp.players()[id]
    log.info(("[mpcombat] %s %s: часть %d, %.1f м%s"):format(s.melee and "удар ножом по" or s.veh and "попадание из техники по" or "попадание по",
        pl and pl.name or ("#" .. id), part, dist / 100, by_game and " (засчитала игра)" or ""))
end

local function resolve(s, me)
    -- игра засчитала попадание по кукле после этого выстрела — её часть тела
    for i, h in ipairs(native) do
        if not s.melee and not s.veh and h.t >= s.t - 0.01 and h.t - s.t <= M.NATIVE_WAIT then
            table.remove(native, i)
            return send_hit(h.id, h.part, s, h.dist or 0, true)
        end
    end
    local best, best_t, best_h, best_ped
    local function check(id, obj, ped)
        local cx, cy, cz = mem.read(obj + 0x20, "f32"), mem.read(obj + 0x24, "f32"), mem.read(obj + 0x28, "f32")
        local t, h
        if s.melee then t, h = ray_body(s.x, s.y, s.z, s.dx, s.dy, s.dz, cx, cy, cz, M.MELEE_RANGE, M.MELEE_RADIUS)
        else t, h = ray_body(s.x, s.y, s.z, s.dx, s.dy, s.dz, cx, cy, cz) end
        if t and (not best_t or t < best_t) then best, best_t, best_h, best_ped = id, t, h, ped end
    end
    for id, obj in bp.mpsync.each() do check(id, obj, false) end
    if bp.mpped then for elid, obj in bp.mpped.each_puppet() do check(elid, obj, true) end end
    if not best then return end
    local wall = E.trace(s.x, s.y, s.z, s.dx, s.dy, s.dz, best_t, s.veh or me)
    if wall and wall < best_t - M.WALL_SLACK then stats.walls = stats.walls + 1; return end
    if best_ped then return send_hit_ped(best, part_of(best_h), s, best_t, best_h) end
    send_hit(best, part_of(best_h), s, best_t, false)
end

events.on("frame", function()
    if #shots == 0 then
        if #native > 0 and os.clock() - native[#native].t > 1 then native = {} end
        return
    end
    local list = shots
    shots = {}
    if not online() or not bp.mpsync then return end
    local me = my_pid()
    for _, s in ipairs(list) do
        local ok, err = pcall(resolve, s, me)
        if not ok then log.error("[mpcombat] выстрел: " .. tostring(err)) end
    end
end)

-- ---------------------------------------------------------------- машины сервера
-- Своя пуля попала в машину сервера (событие ядра "car_shot" — t_car::shot ДО попадания): у себя не применяем,
-- сообщаем серверу. Он рассылает DAMAGE { v } всем (и нам) — каждый применяет родной t_car::shot с теми же
-- аргументами (carshot.apply): урон по машине в игре без случайности, прочность и пожар у всех одинаковые.
events.on("car_shot", function(ev)
    if not online() or not bp.mpelem then return end
    local car = E.get(ev.car)
    local el = car and bp.mpelem.of_entity(car)
    if not el then return end                         -- машина не сервера (карты) — как в игре
    if not mine(ev.shooter) then return end           -- не моя пуля и не моей техники — как в игре
    ev.cancel = true
    bp.mp._send(P.T.HIT, { v = el.id, w = ev.weapon, a2 = ev.a2, part = ev.part, d = ev.dist, x = ev.x, y = ev.y,
                           z = ev.z, dx = ev.dx, dy = ev.dy, dz = ev.dz })
    stats.car_hits = stats.car_hits + 1
    if stats.car_hits <= 20 or stats.car_hits % 50 == 0 then
        log.info(("[mpcombat] попадание по машине #%d (%.1f м) — серверу"):format(el.id, (ev.dist or 0) / 100))
    end
end)

-- Взрыв (ракета, граната) у своей машины сервера — событие ядра "car_explode" (t_car::Explode ДО урона). Снаряд
-- есть только у стрелка, поэтому взрыв, как и пулю, рассылает сервер.
events.on("car_explode", function(ev)
    if not online() or not bp.mpelem then return end
    local car = E.get(ev.car)
    local el = car and bp.mpelem.of_entity(car)
    if not el then return end
    if replaying then ev.cancel = true; return end    -- повтор чужого взрыва: урон машине уже прислал сервер
    if not mine(ev.shooter) then return end
    ev.cancel = true
    bp.mp._send(P.T.HIT, { v = el.id, ex = true, x = ev.x, y = ev.y, z = ev.z, pw = ev.power, fl = ev.flag, d = 0 })
    stats.car_hits = stats.car_hits + 1
    log.info(("[mpcombat] взрыв у машины #%d (сила %.1f) — серверу"):format(el.id, ev.power or 0))
end)

local function apply_car_damage(v)
    local el = bp.mpelem and bp.mpelem.get(v.v)
    local car = el and bp.mpelem.entity(el)
    if not car then return end
    local me = my_pid()
    local mine = v.a == bp.mp.me()
    -- стрелок для игры: я — мой номер и «стрелял игрок»; другой — объект его куклы (стороны нет), «не игрок»
    local shooter = mine and me or (bp.mpsync and bp.mpsync.pid(v.a)) or 0
    local before = mem.read(car + 0x934, "f32")
    if v.ex then
        carshot.explode(car, v.x or 0, v.y or 0, v.z or 0, v.pw or 0, mine and 1 or 0, shooter, math.tointeger(v.fl) or 0,
            not mine)
        log.info(("[mpcombat] взрыв у машины #%d: прочность %.2f -> %.2f"):format(v.v, before or -1,
            mem.read(car + 0x934, "f32") or -1))
        return
    end
    carshot.apply(car, (math.tointeger(v.w) or 0) & 0xFFFF, math.tointeger(v.a2) or 0, v.x or 0, v.y or 0, v.z or 0,
        v.dx or 0, v.dy or 0, v.dz or 0, v.d or 0, math.tointeger(v.part) or 0, mine and 1 or 0, shooter, not mine)
    stats.car_damage = stats.car_damage + 1
    if stats.car_damage <= 20 or stats.car_damage % 50 == 0 then
        local pl = bp.mp.players()[v.a]
        log.info(("[mpcombat] урон по машине #%d от %s: прочность %.2f -> %.2f"):format(v.v, pl and pl.name or "?",
            before or -1, mem.read(car + 0x934, "f32") or -1))
    end
end

-- ---------------------------------------------------------------- урон по мне (DAMAGE от сервера)
local vec_from, vec_dir
-- чужой взрыв (DAMAGE { e }): повторить у себя — эффект, урон своему герою (игра), машины сервера — не трогать
local function replay_explosion(v)
    local shooter = (bp.mpsync and bp.mpsync.pid(v.a)) or 0
    replaying = true
    local ok, err = pcall(carshot.explosion, v.x or 0, v.y or 0, v.z or 0, math.tointeger(v.e) or 0, 0, shooter)
    replaying = false
    if not ok then log.error("[mpcombat] повтор взрыва: " .. tostring(err)) end
    stats.replays = stats.replays + 1
    if stats.replays <= 20 or stats.replays % 50 == 0 then
        local pl = bp.mp.players()[v.a]
        log.info(("[mpcombat] взрыв (вид %s) от %s повторён у себя"):format(tostring(v.e), pl and pl.name or "?"))
    end
end

function M._on_damage(v)
    if v.v then return apply_car_damage(v) end
    if v.pd then return bp.mpped and bp.mpped.apply_damage(v) end
    if v.e then return replay_explosion(v) end
    local p = bp.player.ptr()
    if not p or p == 0 or not bp.player.alive() then return end
    vec_from = vec_from or mem.alloc(16)
    vec_dir = vec_dir or mem.alloc(16)
    mem.write(vec_from, "f32", v.x or 0, v.y or 0, v.z or 0)
    mem.write(vec_dir, "f32", v.dx or 0, v.dy or 0, v.dz or 0)
    -- стрелок для игры — объект его куклы (номер в 0..4095, серверной половины нет: сторона 0); куклы нет — сам
    local shooter = (bp.mpsync and bp.mpsync.pid(v.a)) or E.id(p)
    local before = bp.player.hp_total()
    if v.r then
        -- таран: удар как от взрыва в точке техники (урон и толчок — игра), сила — от сервера
        local pt = vec_from
        bp.game.t_player.ExplodeEx(p, p + 0x20, pt, v.pw or 0)
        stats.damage = stats.damage + 1
        local pl = bp.mp.players()[v.a]
        log.info(("[mpcombat] таран от %s: %.0f км/ч, сила %.0f, здоровье %.2f -> %.2f%s"):format(pl and pl.name or "?",
            (v.r or 0) * 0.036, v.pw or 0, before, bp.player.hp_total(), bp.player.alive() and "" or ", погиб"))
        return
    end
    -- смертельно (решил сервер: пуля в голову) — здоровье частей тела почти до нуля, затем родной shot: смерть,
    -- анимацию и звук делает игра (сама по себе одиночная игра голову сразу не убивает — урон по параметрам оружия)
    if v.k then for i = 1, 6 do bp.player.set_body_hp(i, 0.001) end end
    -- как попадание от NPC (7-й аргумент 0): обычный путь одиночной игры
    bp.game.t_player.shot(p, (math.tointeger(v.w) or 0) & 0xFFFF, 0, vec_from, vec_dir, v.d or 0,
        math.tointeger(v.part) or 4, 0, shooter)
    stats.damage = stats.damage + 1
    local pl = bp.mp.players()[v.a]
    log.info(("[mpcombat] %s от %s: часть %s, здоровье %.2f -> %.2f%s%s"):format(v.m and "удар ножом" or "урон",
        pl and pl.name or ("#" .. tostring(v.a)), tostring(v.part), before, bp.player.hp_total(),
        v.k and ", смертельно (сервер)" or "", bp.player.alive() and "" or ", погиб"))
end

-- взрыв у меня: мой снаряд (я или моя техника — стрелок) — серверу; повтор чужого — не пересылать
events.on("explosion", function(ev)
    if replaying or not online() then return end
    stats.explosions = stats.explosions + 1
    if stats.explosions <= M.EXPLOSION_LOG then
        log.info(("[mpcombat] взрыв: вид %d, by_player %d, стрелок %d (я %s, техника %s) в %.0f %.0f %.0f"):format(
            ev.kind, ev.by_player, ev.shooter, tostring(my_pid()), tostring(my_vehicle()), ev.x, ev.y, ev.z))
    end
    if not (mine(ev.shooter) or mine(ev.by_player)) then return end
    bp.mp._send(P.T.HIT, { e = ev.kind, x = ev.x, y = ev.y, z = ev.z, b = ev.by_player, s = ev.shooter })
end)

-- таран: водитель своей техники на скорости рядом с куклой чужого игрока (куклы — только клиентские, игра их не
-- сбивает) — серверу; цель решает он
local ram_next = {}        -- [игрок] = когда можно снова
local ram_t = 0
events.on("frame", function()
    if not online() or not bp.mpsync then return end
    local t = os.clock()
    if t < ram_t then return end
    ram_t = t + 0.05
    local vid, veh = my_vehicle()
    if not veh then return end
    local rb = mem.read(veh + bp.known.entity.rigid, "ptr")
    local vel = rb and rb ~= 0 and mem.read(rb + 0x118, "f32", 3)
    if not vel then return end
    local speed = math.sqrt(vel[1] * vel[1] + vel[2] * vel[2] + vel[3] * vel[3])
    if speed < M.RAM_MIN_SPEED then return end
    local kind = bp.vehicle.kind(veh)
    local radius = M.RAM_RADIUS[kind] or M.RAM_RADIUS.car
    local vx, vy, vz = E.pos(veh)
    for id, obj in bp.mpsync.each() do
        if (ram_next[id] or 0) <= t and not (bp.mpelem and bp.mpelem.vehicle_of(id)) then
            local cx, cy, cz = mem.read(obj + 0x20, "f32"), mem.read(obj + 0x24, "f32"), mem.read(obj + 0x28, "f32")
            local dx, dy, dz = cx - vx, cy - vy, cz - vz
            local h = math.sqrt(dx * dx + dz * dz)
            -- рядом и техника едет к цели (а не от неё)
            if h < radius and math.abs(dy) < M.RAM_HEIGHT and (dx * vel[1] + dz * vel[3]) > 0 then
                ram_next[id] = t + M.RAM_COOLDOWN
                bp.mp._send(P.T.HIT, { t = id, r = speed, x = vx, y = vy, z = vz, d = h, part = 4,
                                       dx = vel[1] / speed, dy = vel[2] / speed, dz = vel[3] / speed })
                stats.rams = stats.rams + 1
                local pl = bp.mp.players()[id]
                log.info(("[mpcombat] таран %s: %.0f км/ч, %.1f м"):format(pl and pl.name or ("#" .. id), speed * 0.036, h / 100))
            end
        end
    end
end)

function M.stats() return stats end

console.register("MPCOMBAT", function()
    return ("выстрелов %d, ударов ножом %d, попаданий %d (игра %d), в стену %d, урона по мне %d; по машинам: попаданий %d,"
        .. " урона %d; техника: выстрелов %d, таранов %d; взрывов %d, повторено чужих %d"):format(stats.shots, stats.melee,
        stats.hits, stats.native, stats.walls, stats.damage, stats.car_hits, stats.car_damage, stats.vshots, stats.rams,
        stats.explosions, stats.replays)
end)

return M
