-- Навигатор: NPC не топчутся на месте.
--
-- Игра ведёт пешего по программе ходьбы (t_walkunit::MakeGoProgram — точки пути). Если он упёрся (угол, столб,
-- другой NPC), программа не кончается, и прохожий не перепланирует — шагает на месте. Навигатор следит за людьми
-- рядом с Солом: идёт (команда 0x201 / 0x202), а за STUCK_TIME сдвинулся меньше STUCK_DIST — застрял. Тогда:
--   1) новый путь к той же цели по навигационной сетке меша (A*, bp.npc.run_to — как ищет путь сама игра);
--   2) снова упёрся — обходной шаг в сторону (по очереди вправо / влево) по сетке и опять к цели;
--   3) не выходит за MAX_FIXES попыток — отдаём NPC игре (сброс программы: ИИ выберет занятие сам).
-- Ещё: сидячая поза (таз над ступнями ниже SIT_HEIGHT), а под тазом пусто — NPC «сел на воздух» (игра сажает
-- любителей лавочек где угодно, например после испуга): встаёт и идёт дальше прохожим.
-- Пути: игра часто даёт прохожему путь из 1–2 точек — прямую к цели (поиск в городе не нашёл), и он упирается в
-- углы и ограды. Такой путь длиннее PREPLAN_MIN навигатор в следующем кадре заменяет путём по сетке (A*) к той же цели.
-- Встречные: два идущих лоб в лоб ближе AVOID_DIST — оба берут вправо (как на тротуаре) и идут дальше к цели.
-- Испуг: родное «Afraid» (22) бежит от угрозы по прямой — в стены; «спрятаться» (35) — в укрытие в паре метров. Навигатор даёт испуганному путь по сетке (A*)
-- в сторону от Сола (12 направлений, дальние от Сола — первыми); через комнаты путь идёт через двери.
-- Двери: идущий NPC у закрытой двери (t_rotdoor) открывает её (svSignal(2)).
-- Дорога (bp.roads — где ездят машины): идущий по проезжей части, к которому едет машина, — бегом; стоящий без дела на
-- дороге дольше ROAD_IDLE с — уходит на тротуар.
-- Телепортов нет. Цель берётся из события ядра "walk_goal" (последняя точка пути, который строила игра).
-- Консоль: NAV — статистика, NAV on | off.
local M = {}
local E = require("bp.entity")
local K = require("bp.known")
local N = require("bp.npc")

local RANGE = 7000            -- 70 м от Сола
local TICK = 0.25             -- с: как часто проверять
local STUCK_TIME = 2.0        -- с без движения при команде «идти» — застрял
local STUCK_DIST = 40         -- см
local DETOUR_SIDE, DETOUR_FWD = 250, 120   -- обходной шаг: вбок и вперёд (см)
local DETOUR_TIME = 2.2       -- с на обход, затем — снова к цели
local MAX_FIXES, FIX_WINDOW = 4, 20        -- столько попыток за столько секунд — дальше решает игра
local HUMANS = E.HUMANS              -- enpc, mhtm, robo (солдаты)
local PREPLAN_MIN = 600       -- см: путь игры из 1–2 точек длиннее этого — заменить путём по сетке
local PREPLAN_MAXPTS = 2
local AVOID_DIST = 150        -- см: встречные ближе — разойтись
local AVOID_SIDE, AVOID_FWD = 90, 120   -- шаг вправо и вперёд (см)
local AVOID_TIME = 1.2        -- с на манёвр, затем снова к цели
local FLEE_DISTS = { 1500, 900 }   -- см: куда бежать испуганному (пробуем дальше, потом ближе)
local FLEE_REPLAN = 4.0       -- с: путь бегства пересчитывать, пока боится
local FLEE_NEAR = 2000        -- см: бежать, пока Сол ближе (дальше — пусть прячется на месте)
local DOOR_RANGE = 180        -- см: идущий ближе к закрытой двери — открыть
local DOOR_SCAN = 5.0         -- с: список дверей обновлять
local DOOR_VTABLE = 0x620F7090   -- game.dll ??_7t_rotdoor@@6B@ — дверь
local ROAD_CAR_DIST = 2000    -- см: машина ближе и едет на пешехода — перебегать
local ROAD_CAR_SPEED = 300    -- см/с
local ROAD_IDLE = 3.0         -- с: стоит на дороге без дела — уйти на тротуар
local SIT_HEIGHT = 55         -- см: таз над ступнями ниже — сидит (стоящий — ~90)
local SIT_SUPPORT = 35        -- см: опора под тазом не глубже — есть на чём сидеть (лавочка, стул, земля)
local SIT_CONFIRM = 0.6       -- с подряд «сидит на воздухе» — встать
local SIT_COOLDOWN = 15       -- с: того же NPC снова не трогать

local on = true
local clock, acc = 0, 0
local goals = {}              -- [id] = { x, y, z, legs, t } — куда шёл (по пути игры)
local track = {}              -- [id] = { ax, az, at, fixes = {время…}, side, detour_until }
local own = false             -- наш собственный MakeGoProgram (run_to) — цель не переписывать
local managed = {}            -- [id] = до какого времени юнитом управляет мод (навигатор не вмешивается)
local stats = { stuck = 0, replan = 0, detour = 0, gave_up = 0, failed = 0, stood_up = 0,
                paths = 0, short = 0, preplanned = 0, avoided = 0 }
local pending = {}            -- [id] = цель, путь которой надо заменить путём по сетке (в следующем кадре)
local flee_next = {}          -- [id] = когда пересчитать путь бегства
local doors, doors_t = {}, -100   -- двери рядом: { p, x, z }
stats.fled, stats.doors = 0, 0
stats.road_hurry, stats.road_clear = 0, 0
local road_idle = {}          -- [id] = с какого времени стоит на дороге
local hurry_t = {}            -- [id] = когда последний раз подгоняли (не чаще раза в 3 с)

-- едущие машины рядом: { x, z, vx, vz }
local function moving_cars()
    local list = {}
    if not bp.car or not bp.car.velocity then return list end
    for _, c in E.each("ecar") do
        local ok, vx, vy, vz = pcall(bp.car.velocity, c)
        if ok and vx and vx * vx + vz * vz > ROAD_CAR_SPEED * ROAD_CAR_SPEED then
            local x, _, z = E.pos(c)
            list[#list + 1] = { x = x, z = z, vx = vx, vz = vz }
        end
    end
    return list
end
local function car_coming(cars, x, z)
    for _, c in ipairs(cars) do
        local dx, dz = x - c.x, z - c.z
        local d = math.sqrt(dx * dx + dz * dz)
        if d < ROAD_CAR_DIST then
            local sp = math.sqrt(c.vx * c.vx + c.vz * c.vz)
            if (dx * c.vx + dz * c.vz) / (d * sp + 1e-3) > 0.6 then return true end   -- едет в его сторону
        end
    end
    return false
end

-- двери (t_rotdoor) в RANGE от Сола
local function scan_doors(pl)
    doors = {}
    local px, _, pz = E.pos(pl)
    for _, p in E.each() do
        local ok, vt = pcall(mem.read, p, "u32")
        if ok and vt == DOOR_VTABLE then
            local x, _, z = E.pos(p)
            if (x - px) ^ 2 + (z - pz) ^ 2 < RANGE * RANGE then doors[#doors + 1] = { p = p, x = x, z = z } end
        end
    end
end
local function door_closed(d)
    local ok, st = pcall(mem.read, d + 0x960, "u8")          -- 2 — открывается/открыта, 1 — закрывается
    local ok2, f = pcall(mem.read, d + 0x954, "f32")         -- насколько открыта (0..1)
    return ok and ok2 and st ~= 2 and f < 0.6
end
local function open_doors_near(x, z)
    for _, d in ipairs(doors) do
        if (d.x - x) ^ 2 + (d.z - z) ^ 2 < DOOR_RANGE * DOOR_RANGE and door_closed(d.p) then
            if pcall(bp.game.t_rotdoor.svSignal, d.p, 2) then stats.doors = stats.doors + 1 end
        end
    end
end


local air_sit = {}            -- [id] = с какого времени сидит на воздухе
-- «Водитель без машины»: состояние 30 («за рулём») или 44 («выходит») у того, кто не в технике, — сидячая поза на
-- асфальте (так бывает, когда игра после боя / поиска возвращает бывшего водителя в исходное состояние). Такого —
-- в прохожие (и исходное состояние — прохожий). Бывшие водители — «сироты»: менеджер прохожих их не ведёт и не
-- убирает; навигатор удаляет сироту, когда он спокоен и далеко от Сола (дальше ORPHAN_FAR).
local DRIVER_STATES = { [30] = true, [44] = true }
local CARLESS_CONFIRM = { [30] = 2, [44] = 6 }   -- с без машины — точно не переходная поза
local ORPHAN_FAR = 7000       -- см
local COMBAT_STATES = { [12] = true, [13] = true, [14] = true, [15] = true, [19] = true, [46] = true }
local carless = {}            -- [id] = с какого времени водитель без машины
local orphans = {}            -- [id] = { sid } — бывшие водители, их удалить, когда не нужны
local orphan_t = 0
local stood = {}              -- [id] = когда подняли (не трогать SIT_COOLDOWN)

-- сидит на воздухе? (кости последней отрисовки: высота таза над ступнями, опора под тазом)
local function sits_on_air(id)
    if not pose or not pose.sit_check then return false end
    local ok, h, support = pcall(pose.sit_check, id)
    if not ok or not h then return false end
    return h < SIT_HEIGHT and (not support or support > SIT_SUPPORT)
end
local function stand_up(p, id)
    stood[id] = clock
    stats.stood_up = stats.stood_up + 1
    bp.game.t_walkunit.prgClear(p, 0)
    if E.is(p, "enpc") then E.set_state(p, N.STATE.passer) end   -- прохожий: пойдёт по своим делам
    log.info(("[nav] #%d сидел на воздухе — встал"):format(id))
end

events.on("walk_goal", function(ev)
    if own or not ev.id then return end
    local g = { x = ev.x, y = ev.y, z = ev.z, legs = ev.legs, t = clock }
    goals[ev.id] = g
    stats.paths = stats.paths + 1
    -- прямая (1–2 точки) — подменить путём по сетке, но не внутри функции игры: в следующем кадре
    if (ev.points or 0) <= PREPLAN_MAXPTS and (ev.legs == K.move.walk or ev.legs == K.move.run) then
        stats.short = stats.short + 1
        pending[ev.id] = g
    end
end)

-- код первой команды программы ходьбы (список +0xACC, узел +8 — команда, +0 — код) или nil
local function walk_cmd(p)
    local head = mem.read(p + K.entity.program, "ptr")
    if not head or head == 0 then return nil end
    local data = mem.read(head + 8, "ptr")
    if not data or data == 0 then return nil end
    return mem.read(data, "i32")
end

local function go(p, x, y, z, run)
    own = true
    -- боевая стойка — только у тех, кто в бою (боевые состояния); убегающий прохожий в тревоге — без оружия наготове
    local ready = N.alert(p) == 2 and (N.state(p) == 12 or E.is(p, "mhtm") or E.is(p, "robo"))
    local ok, res = pcall(N.run_to, p, x, y, z, { run = run, ready = ready })
    own = false
    return ok and res
end

-- испуганный: путь по сетке в сторону от Сола
local function flee_path(p, x, y, z, pl)
    local sx, _, sz = E.pos(pl)
    local ax, az = x - sx, z - sz
    local al = math.sqrt(ax * ax + az * az)
    if al < 1 then ax, az, al = 1, 0, 1 end
    ax, az = ax / al, az / al
    local dirs = {}
    for k = 0, 11 do
        local a = k * math.pi / 6
        local dx, dz = math.cos(a), math.sin(a)
        dirs[#dirs + 1] = { dx, dz, dx * ax + dz * az }
    end
    table.sort(dirs, function(a, b) return a[3] > b[3] end)   -- от Сола — первыми
    for _, dist in ipairs(FLEE_DISTS) do
        for i = 1, 6 do                                        -- только «от Сола» и вбок, не к нему
            local d = dirs[i]
            if go(p, x + d[1] * dist, y, z + d[2] * dist, true) then return true end
        end
    end
    return false
end

local function fix(p, id, t, cmd, x, y, z)
    stats.stuck = stats.stuck + 1
    local now = clock
    local recent = {}
    for _, ft in ipairs(t.fixes) do if now - ft < FIX_WINDOW then recent[#recent + 1] = ft end end
    t.fixes = recent
    if #recent >= MAX_FIXES then                    -- не выходит — пусть игра выберет занятие заново
        bp.game.t_walkunit.prgClear(p, 0)
        stats.gave_up = stats.gave_up + 1
        t.fixes = {}
        return
    end
    t.fixes[#t.fixes + 1] = now
    local g = goals[id]
    local run = cmd == K.move.run
    if not g or (g.x - x) ^ 2 + (g.z - z) ^ 2 < 80 * 80 then   -- цели не знаем / почти дошёл — перепланирует игра
        bp.game.t_walkunit.prgClear(p, 0)
        stats.replan = stats.replan + 1
        return
    end
    if #t.fixes == 1 then                           -- 1) новый путь по сетке к той же цели
        if go(p, g.x, g.y, g.z, run) then stats.replan = stats.replan + 1; return end
    end
    -- 2) обход: шаг вбок (по очереди) и чуть вперёд, по сетке; потом снова к цели
    local dx, dz = g.x - x, g.z - z
    local l = math.sqrt(dx * dx + dz * dz)
    dx, dz = dx / l, dz / l
    t.side = -(t.side or -1)
    local tx, tz = x - dz * DETOUR_SIDE * t.side + dx * DETOUR_FWD, z + dx * DETOUR_SIDE * t.side + dz * DETOUR_FWD
    if go(p, tx, y, tz, run) or go(p, x + dz * DETOUR_SIDE * t.side, y, z - dx * DETOUR_SIDE * t.side, run) then
        t.detour_until = clock + DETOUR_TIME
        stats.detour = stats.detour + 1
    else
        stats.failed = stats.failed + 1
        bp.game.t_walkunit.prgClear(p, 0)
    end
end

events.on("frame", function(dt)
    dt = dt or 0
    clock = clock + dt
    if not on then return end
    acc = acc + dt
    if acc < TICK then return end
    acc = 0
    local pl = bp.player.ptr()
    if not pl then return end
    local seen = {}
    local walkers = {}
    local cars                    -- едущие машины — считаются один раз за тик, если понадобятся
    if clock - doors_t > DOOR_SCAN then doors_t = clock; pcall(scan_doors, pl) end
    if clock - orphan_t > 2 then
        orphan_t = clock
        for oid, o in pairs(orphans) do
            local q = E.get(oid)
            if not q or not E.valid(q) or E.sid(q) ~= o.sid then
                orphans[oid] = nil                                -- номер уже у другого — не наш
            elseif E.dead(q) then
                orphans[oid] = nil                                -- труп убирает игра / рагдолл
            else
                local okd, dd = pcall(E.distance, q, pl)
                if okd and dd > ORPHAN_FAR and not COMBAT_STATES[N.state(q)] and not E.in_vehicle(q) then
                    orphans[oid] = nil
                    stats.orphans_removed = (stats.orphans_removed or 0) + 1
                    log.info(("[nav] #%d: бывший водитель больше не нужен (%.0f м от Сола) — удалён"):format(oid, dd / 100))
                    pcall(N.remove, q)
                end
            end
        end
    end
    for _, ty in ipairs(HUMANS) do
        for id, p in E.each(ty) do
            local ok, d = pcall(E.distance, p, pl)
            local is_managed = (managed[id] and clock < managed[id]) or (bp.ai and bp.ai.owner(p) ~= nil)
            if ok and d < RANGE and not E.dead(p) and not E.in_vehicle(p) and N.state(p) ~= 17 then
                seen[id] = true
                local x, y, z = E.pos(p)
                -- водитель без машины — в прохожие
                local st_d = N.state(p)
                if DRIVER_STATES[st_d] then
                    carless[id] = carless[id] or clock
                    if clock - carless[id] >= CARLESS_CONFIRM[st_d] then
                        carless[id] = nil
                        bp.game.t_walkunit.prgClear(p, 0)
                        mem.write(p + K.entity.init_state, "i32", N.STATE.passer)
                        mem.write(p + K.entity.prev_state, "i32", N.STATE.passer)
                        E.set_state(p, N.STATE.passer)
                        orphans[id] = { sid = E.sid(p) }
                        stats.carless = (stats.carless or 0) + 1
                        log.info(("[nav] #%d: водитель без машины (состояние %d) — теперь пешеход"):format(id, st_d))
                    end
                else
                    carless[id] = nil
                end
                local t = track[id]
                -- сидит на воздухе — встать (не сразу: поза могла быть переходной)
                local st0 = N.state(p)
                local crouch_ok = st0 == N.STATE.hide or st0 == N.STATE.afraid   -- присел, прячась, — это не «сидит»
                if not crouch_ok and not (stood[id] and clock - stood[id] < SIT_COOLDOWN) and sits_on_air(id) then
                    air_sit[id] = air_sit[id] or clock
                    if clock - air_sit[id] >= SIT_CONFIRM then air_sit[id] = nil; stand_up(p, id) end
                else
                    air_sit[id] = nil
                end
                if is_managed then goto continue end           -- дальше — пути: ими сейчас управляет мод / мозг
                if t and t.detour_until and clock > t.detour_until then      -- обход сделан — снова к цели
                    t.detour_until = nil
                    local g = goals[id]
                    if g then go(p, g.x, g.y, g.z, (g.legs or 0) == K.move.run) end
                    t.ax, t.az, t.at = x, z, clock
                end
                -- путь игры — прямая: заменить путём по сетке к той же цели
                local pg = pending[id]
                if pg then
                    pending[id] = nil
                    local c0 = walk_cmd(p)
                    if (c0 == K.move.walk or c0 == K.move.run) and goals[id] == pg
                        and (pg.x - x) ^ 2 + (pg.z - z) ^ 2 > PREPLAN_MIN * PREPLAN_MIN then
                        if go(p, pg.x, pg.y, pg.z, c0 == K.move.run) then stats.preplanned = stats.preplanned + 1 end
                    end
                end
                -- испуганный: путь бегства по сетке (не в стену)
                -- «испуг» (22) и «спрятаться» (35: игра выбирает укрытие в паре метров — побежал и встал)
                local st = N.state(p)
                local brain_on = bp.brain and bp.brain.enabled and bp.brain.enabled()   -- испуганных ведёт мозг
                if not brain_on and E.is(p, "enpc") and (st == N.STATE.afraid or st == N.STATE.hide) and d < FLEE_NEAR then
                    if not flee_next[id] or clock >= flee_next[id] then
                        flee_next[id] = clock + FLEE_REPLAN
                        -- «спрятаться» само перевыдаёт путь к своему укрытию — с нашим путём дёргался туда-сюда;
                        -- «испуг» выданный путь не трогает (StateAfraid действует, только когда программа пуста)
                        if st == N.STATE.hide then E.set_state(p, N.STATE.afraid) end
                        if flee_path(p, x, y, z, pl) then stats.fled = stats.fled + 1 end
                    end
                else
                    flee_next[id] = nil
                end
                local cmd = walk_cmd(p)
                if cmd == K.move.walk or cmd == K.move.run then open_doors_near(x, z) end
                -- дорога: машина едет — перебегать бегом; стоит без дела — на тротуар
                local on_road = bp.roads and bp.roads.is_road(x, z)
                if on_road and cmd == K.move.walk and goals[id] and (not hurry_t[id] or clock - hurry_t[id] > 3) then
                    cars = cars or moving_cars()
                    if car_coming(cars, x, z) then
                        hurry_t[id] = clock
                        local g = goals[id]
                        if go(p, g.x, g.y, g.z, true) then stats.road_hurry = stats.road_hurry + 1 end
                    end
                end
                if on_road and cmd ~= K.move.walk and cmd ~= K.move.run and E.is(p, "enpc")
                    and (N.state(p) == N.STATE.passer or N.state(p) == N.STATE.hide) then
                    road_idle[id] = road_idle[id] or clock
                    if clock - road_idle[id] > ROAD_IDLE then
                        road_idle[id] = nil
                        local ox, oz = bp.roads.off_road(x, z, 1500)
                        if ox and go(p, ox, y, oz, false) then stats.road_clear = stats.road_clear + 1 end
                    end
                else
                    road_idle[id] = nil
                end
                if cmd == K.move.walk or cmd == K.move.run then walkers[#walkers + 1] = { p = p, id = id, x = x, y = y, z = z, cmd = cmd } end
                if cmd == K.move.walk or cmd == K.move.run then
                    if not t then t = { ax = x, az = z, at = clock, fixes = {} }; track[id] = t end
                    if (x - t.ax) ^ 2 + (z - t.az) ^ 2 > STUCK_DIST * STUCK_DIST then
                        t.ax, t.az, t.at = x, z, clock
                    elseif clock - t.at > STUCK_TIME then
                        t.ax, t.az, t.at = x, z, clock
                        fix(p, id, t, cmd, x, y, z)
                    end
                elseif t and not t.detour_until then
                    t.ax, t.az, t.at = x, z, clock                           -- стоит по своей воле — не застрял
                end
                ::continue::
            end
        end
    end
    -- встречные: идут друг на друга ближе AVOID_DIST — оба вправо (по ходу каждого), потом к цели
    for i = 1, #walkers do
        local a = walkers[i]
        local ta = track[a.id]
        for k = i + 1, #walkers do
            local b = walkers[k]
            local dx, dz = b.x - a.x, b.z - a.z
            local d2 = dx * dx + dz * dz
            local tb = track[b.id]
            if d2 < AVOID_DIST * AVOID_DIST and ta and tb and not ta.detour_until and not tb.detour_until then
                local ga, gb = goals[a.id], goals[b.id]
                if ga and gb then
                    local ax, az = ga.x - a.x, ga.z - a.z
                    local bx, bz = gb.x - b.x, gb.z - b.z
                    local la, lb = math.sqrt(ax * ax + az * az), math.sqrt(bx * bx + bz * bz)
                    if la > 1 and lb > 1 and (ax * bx + az * bz) / (la * lb) < -0.5 and (ax * dx + az * dz) > 0 then
                        for _, w in ipairs({ { a, ax / la, az / la, ta }, { b, bx / lb, bz / lb, tb } }) do
                            local u, fx, fz, t = w[1], w[2], w[3], w[4]
                            -- вправо от направления (fx, fz): (fz, -fx)
                            if go(u.p, u.x + fz * AVOID_SIDE + fx * AVOID_FWD, u.y, u.z - fx * AVOID_SIDE + fz * AVOID_FWD,
                                  u.cmd == K.move.run) then
                                t.detour_until = clock + AVOID_TIME
                            end
                        end
                        stats.avoided = stats.avoided + 1
                    end
                end
            end
        end
    end
    for id in pairs(track) do if not seen[id] then track[id] = nil end end
    for id in pairs(pending) do if not seen[id] then pending[id] = nil end end
    for id in pairs(flee_next) do if not seen[id] then flee_next[id] = nil end end
    for id in pairs(road_idle) do if not seen[id] then road_idle[id] = nil end end
    for id in pairs(hurry_t) do if not seen[id] then hurry_t[id] = nil end end
    for id in pairs(carless) do if not seen[id] then carless[id] = nil end end
    for id in pairs(air_sit) do if not seen[id] then air_sit[id] = nil end end
    for id, g in pairs(goals) do if clock - g.t > 120 and not seen[id] then goals[id] = nil end end
end)
events.on("game_start", function()
    goals = {}; track = {}; managed = {}; air_sit = {}; stood = {}; pending = {}; flee_next = {}; doors = {}; doors_t = -100
end)

-- для других модулей ядра (bp.brain): путь по сетке к точке, код первой команды ходьбы
M.go = function(p, x, y, z, run) return go(p, x, y, z, run) end
-- бывший водитель (угнали машину и т. п.): исходное состояние — прохожий; удалить, когда станет не нужен
function M.adopt_orphan(p)
    if not p or not E.valid(p) then return end
    mem.write(p + K.entity.init_state, "i32", N.STATE.passer)
    mem.write(p + K.entity.prev_state, "i32", N.STATE.passer)
    orphans[E.id(p)] = { sid = E.sid(p) }
end
M.walk_cmd = function(p) return walk_cmd(p) end

-- Мод сам ведёт юнита (погоня, арест, сопровождение) — навигатор его не трогает seconds секунд (продлевать)
-- Взять NPC под модуль name (bp.ai — диспетчер: один хозяин у NPC); навигатор его не трогает, пока хозяин есть
function M.manage(p, seconds, name)
    if not (p and E.valid(p)) then return false end
    if bp.ai then return bp.ai.claim(p, name or "mod", seconds or 2) end
    managed[E.id(p)] = clock + (seconds or 2)
    return true
end

function M.enabled(v) if v ~= nil then on = v and true or false end return on end
function M.stats() return stats end

console.register("NAV", function(args)
    local cmd = (args or ""):lower():match("%S+") or ""
    if cmd == "on" then on = true; return "навигатор включён"
    elseif cmd == "off" then on = false; return "навигатор выключен" end
    if cmd == "mesh" or cmd == "rebuild" then
        if not nav then return "общей сетки нет (старое ядро)" end
        if cmd == "rebuild" then nav.rebuild() end
        local st = nav.stats()
        return ("общая сетка: частей уровня %d, узлов %d, связей %d (через границы частей %d), собрана %d раз (%.0f мс); " ..
            "путей %d, не нашлось %d"):format(st.meshes, st.nodes, st.links, st.cross, st.builds, st.build_ms, st.paths, st.failed)
    end
    local n = 0; for _ in pairs(track) do n = n + 1 end
    return ("NAV on | off — %s; идут сейчас %d; застреваний %d: новый путь %d, обход %d, не вышло %d, отдано игре %d; " ..
        "встали с «воздуха» %d; путей игры %d, из них прямых %d — заменено путём по сетке %d; разошлись встречных %d; испуганным путь бегства %d; дверей открыто %d; " ..
        "перебежали дорогу перед машиной %d, ушли с дороги %d")
        :format(on and "вкл" or "выкл", n, stats.stuck, stats.replan, stats.detour, stats.failed,
        stats.gave_up, stats.stood_up, stats.paths, stats.short, stats.preplanned, stats.avoided, stats.fled, stats.doors, stats.road_hurry, stats.road_clear)
end)

return M
