-- Угон машины с водителем, как в GTA.
--
-- Подойдите к машине, за рулём которой сидит NPC, и нажмите «использовать». Водитель решает:
--   * 65% — выйти: машина тормозит, водитель вылезает и лично становится врагом Сола (как будто Сол его
--     ранил; остальные NPC не вмешиваются), а Сол садится за руль;
--   * 35% — уехать: как после выстрела по машине — водитель жмёт газ и уезжает быстрее, петляя.
-- Отношения с фракцией водителя −1.
-- Оба исхода — родная логика игры (состояние «остановиться и выйти», сигнал «в машину стреляли»).
--
-- Работает через ядро: событие "car_use" и bp.car (npc_driver, stop_and_exit, alarm, unlock, get_in),
-- bp.entity.set_enemy. Консоль: CARJACK info — что за машина рядом; CARJACK exit / flee — проверить исход.
local car = bp.car
local ent = bp.entity
local side = bp.side

-- ---------------------------------------------------------------- настройки
local EXIT_CHANCE      = 0.65    -- вероятность, что водитель выйдет (иначе — 35% — даст по газам)
local EXIT_TIMEOUT     = 8.0     -- сек: водитель так и не вышел — сдаёмся
local LEFT_DISTANCE    = 150     -- водитель дальше стольких единиц от машины — значит, вышел (≈1.5 м)
local SETTLE_TIME      = 0.6     -- сек после выхода: даём доиграть анимацию вылезания, потом — в бой и Сол за руль
                                 -- (раньше водитель становился врагом посреди выхода и «сидел» на асфальте)
local MAX_DISTANCE     = 1500    -- Сол ушёл дальше от машины — Сол не садится (≈15 м)
local FLEE_COOLDOWN    = 4.0     -- сек: пока машина «уезжает», повторное «использовать» ничего не меняет
local RELATION_PENALTY = 1       -- отношения с фракцией водителя/машины (0 — не трогать)
local SAY              = true    -- сообщения на экране

-- ---------------------------------------------------------------- состояние
local jacks = {}      -- [машина] = { driver, driver_id, t, phase = "exit" }
local fled = {}       -- [машина] = время, до которого повторное «использовать» игнорируется

local function say(text) if SAY then bp.message(text, false) end end

local function penalty(p, driver)
    if RELATION_PENALTY == 0 then return end
    local owner = side.of(driver)
    if not side.known(owner) then owner = car.owner_side(p) end
    if side.known(owner) then
        side.add(owner, -RELATION_PENALTY)
        say(("%s: отношения %+d"):format(side.name(owner), -RELATION_PENALTY))
    end
end

local function begin_exit(p, d)
    jacks[p] = { driver = d, driver_id = ent.id(d), t = 0, car_id = ent.id(p) }
    car.stop_and_exit(p)
    log.info(("[carjack] машина #%d: водитель #%d (%s) выходит, скорость %.1f, состояние %d"):format(
        ent.id(p), ent.id(d), tostring(ent.name(d)), car.speed(p), car.state(p)))
end

local function begin_flee(p, d)
    fled[p] = love.timer.getTime() + FLEE_COOLDOWN
    car.alarm(p)
    say("Водитель дал по газам")
    log.info(("[carjack] машина #%d: водитель #%d уезжает (состояние %d)"):format(ent.id(p), ent.id(d), car.state(p)))
end

-- ---------------------------------------------------------------- «использовать» у машины с водителем
events.on("car_use", function(ev)
    if not ev.by_player or ev.cmd ~= bp.known.use_cmd.get_in then return end
    local p = ev.car
    if jacks[p] then ev.cancel = true; return end                   -- уже высаживаем
    local d = car.npc_driver(p)
    if not d then return end                                       -- водителя нет — пусть решают игра и lockpick
    ev.cancel = true
    if fled[p] and love.timer.getTime() < fled[p] then return end
    events.emit("crime", { kind = "carjack", car = p })            -- для мода police (розыск)
    if love.math.random() < EXIT_CHANCE then begin_exit(p, d) else begin_flee(p, d) end
end)

-- ---------------------------------------------------------------- водитель вышел — Сол за руль
local function finish(p, j, ok, why)
    jacks[p] = nil
    if not ok then
        log.info("[carjack] не вышло: " .. why)
        return
    end
    local pl = player.ptr()
    local d = j.driver
    if ent.get(j.driver_id) == d and not ent.dead(d) then
        -- только водитель против Сола (как будто Сол его ранил); остальные в городе его врагом не считают
        local ok, res, s, loc = pcall(side.provoke, d, "personal")
        -- «личная обида» только меняет сторону — сам он об этом не знает: сразу враг и бой (иначе мозг мирных
        -- подхватывает его как прохожего, и он «дружелюбно» смотрит на Сола)
        pcall(bp.npc.fight, d, pl)
        -- после боя / поиска игра возвращает юнита в исходное состояние — у водителя это «за рулём» (30): без машины
        -- он садился на асфальт. Исходное — прохожий; навигатор потом уберёт его, когда он станет не нужен
        mem.write(d + bp.known.entity.init_state, "i32", bp.npc.STATE.passer)
        mem.write(d + bp.known.entity.prev_state, "i32", bp.npc.STATE.passer)
        if bp.navigator and bp.navigator.adopt_orphan then bp.navigator.adopt_orphan(d) end
        log.info(("[carjack] водитель #%d враждебен: %s (фракция %s, локация %s), в бою"):format(
            j.driver_id, ok and tostring(res) or ("ошибка: " .. tostring(res)), tostring(s), tostring(loc)))
    end
    penalty(p, d)
    car.unlock(p)                                                   -- ключ и флаг «можно брать»
    car.get_in(p)
    log.info(("[carjack] Сол сел в машину #%d"):format(ent.id(p)))
end

function love.update(dt)
    local now = love.timer.getTime()
    for p, t in pairs(fled) do if now > t + 30 then fled[p] = nil end end
    for p, j in pairs(jacks) do
        j.t = j.t + dt
        local pl = player.ptr()
        if not pl or not bp.player.alive() then finish(p, j, false, "нет игрока")
        elseif ent.get(j.car_id) ~= p or ent.dead(p) then finish(p, j, false, "машины больше нет")
        elseif ent.distance(pl, p) > MAX_DISTANCE then finish(p, j, false, "Сол ушёл")
        else
            local d = j.driver
            local gone = ent.get(j.driver_id) ~= d                  -- сущность водителя исчезла/сменилась
            -- вышел — только когда игра сняла «сидит в технике» (svGetOutCar); до того у водителя сидячая анимация
            local out = gone or (not ent.in_vehicle(d) and (car.driver(p) ~= d or ent.distance(d, p) > LEFT_DISTANCE))
            if out then j.out_t = j.out_t or j.t else j.out_t = nil end
            if out and j.t - j.out_t >= SETTLE_TIME then finish(p, j, true)
            elseif j.t > EXIT_TIMEOUT then
                finish(p, j, false, ("водитель не вышел за %.0f с (состояние машины %d, скорость %.1f)"):format(
                    EXIT_TIMEOUT, car.state(p), car.speed(p)))
            end
        end
    end
end

-- ---------------------------------------------------------------- консоль
console.register("CARJACK", function(args)
    local p, dist = car.nearest(math.huge)
    if not p then console.print("[carjack] рядом нет машины\n"); return end
    local d = car.driver(p)
    args = (args or ""):lower()
    if args:find("exit") or args:find("flee") then
        local npc = car.npc_driver(p)
        if not npc then console.print("[carjack] в ближайшей машине нет живого водителя\n"); return end
        if args:find("exit") then begin_exit(p, npc) else begin_flee(p, npc) end
        return
    end
    console.print(("[carjack] машина #%d в %.0f: состояние %d, скорость %.1f, тревога %d, водитель %s%s, фракция %s\n"):format(
        ent.id(p), dist, car.state(p), car.speed(p), mem.read(p + bp.known.car.alarm, "i32"),
        d and ("#" .. ent.id(d) .. " " .. ent.type(d) .. " " .. tostring(ent.name(d))) or "нет",
        d and (ent.dead(d) and " (мёртв)" or " (жив)") or "", side.name(car.owner_side(p))))
end, "CARJACK info — ближайшая машина и водитель; CARJACK exit / flee — высадить водителя / спугнуть")

log.info("[carjack] загружен: «использовать» у машины с водителем — угон")
