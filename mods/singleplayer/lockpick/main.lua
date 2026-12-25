-- Взлом машин как в Mafia II.
--
-- Подойдите к запертой машине и нажмите «использовать» (как обычно, чтобы сесть). Вместо сообщения «заперто»
-- откроется замок с тремя штифтами: активный штифт ходит вверх-вниз, нажмите ПРОБЕЛ / ЛКМ / E, когда его
-- верх совпадёт с линией среза (зелёная полоса) — щелчок, штифт встаёт и горит зелёным. Промах сбрасывает
-- предыдущий поставленный штифт (он краснеет и падает) — продолжать придётся с него. Все три штифта на
-- месте — замок открыт: машина больше не требует ключа, двери открываются, можно садиться.
-- Машина чужая: отношения с фракцией-владельцем (официалы, партизаны, мирные жители…) падают на 1 единицу.
-- Машину, угнанную с авторынка, торговец автомобилями обратно не купит (остальные — как обычно).
-- ESC / ПКМ — бросить взлом.
-- Нужна отмычка (предмет мода «Отмычка», bp.moditems; видна в инвентаре modern_ui, продаёт угонщик — мод car_thief).
-- На взлом TIME_LIMIT секунд: не успел — отмычка ломается; вскрыл — отмычка тоже расходуется. Брошенный взлом
-- (ESC) отмычку не тратит. Успешный взлом прокачивает «Опыт работы руками» и шлёт событие "car_lockpicked" {car}.
--
-- Работает через ядро: событие "car_use" (перехват t_car::UseCommand) и bp.car (замок, ключ, двери).
-- Консоль: LOCKPICK — взломать ближайшую машину, LOCKPICK info — что держит её замок,
--          LOCKPICK demo — замок без машины (потренироваться).
local car = bp.car
local ent = bp.entity
local side = bp.side

-- ---------------------------------------------------------------- настройки
local PINS        = 3
local SPEEDS      = { 0.32, 0.40, 0.48 }  -- колебаний штифта в секунду (каждый следующий быстрее)
local TOLERANCE   = { 0.20, 0.17, 0.14 }  -- допуск попадания, доля хода штифта
local RELATION_PENALTY = 1                -- на столько единиц ухудшаются отношения с фракцией-владельцем
                                          -- (как за убийство человека; 0 — не трогать). Неизвестных не трогаем.
local SPEED_JITTER = 0.15                 -- случайный разброс скорости на каждой попытке
local BREAK_AFTER = 0                     -- сломать отмычку после стольких промахов подряд (0 — никогда)
local WALK_AWAY   = 1.6                   -- взлом прерван, если расстояние до машины выросло в столько раз
                                          -- (плюс запас WALK_SLACK); масштаб единиц мира неизвестен, поэтому
local WALK_SLACK  = 1.0                   -- считаем от расстояния в момент начала взлома
local AUTO_ENTER  = false                 -- сразу сажать Сола в машину после взлома
local MARKET_RADIUS = 5000                -- машина с авторынка: в этом радиусе от неё стоит торговец автомобилями
                                          -- (≈50 м — столько же игра берёт для продажи машины торговцу)
local DEALER_NAMES = { "автомобил", "car dealer", "car seller" }   -- часть имени торговца (UTF-8, без регистра
                                          -- для латиницы); кроме того, мод запоминает того, с кем говорил Сол,
                                          -- когда открылся диалог продажи машины
local PICK_KEYS   = { space = true, e = true, ["return"] = true, kpenter = true }
local ITEM        = "lockpick"            -- предмет мода (bp.moditems)
local NEED_ITEM   = true                  -- без отмычки замок не вскрыть
local TIME_LIMIT  = 15                    -- секунд на взлом; 0 — без ограничения
local SKILL_GAIN  = 2                     -- столько «Опыта работы руками» за вскрытый замок (0..100)
bp.moditems.register(ITEM, { name = "Отмычка", icon = "lockpick.png", price = 100,
    desc = "Набор отмычек для автомобильных замков. Одна попытка взлома — одна отмычка: не успел за "
        .. TIME_LIMIT .. " с — сломается. Продаёт угонщик." })

-- ---------------------------------------------------------------- состояние
local S = nil          -- текущий взлом: { car, car_id, pins, active, ... }
local fx = {}          -- вспышки «щелчка»
local stats = { opened = 0, fails = 0 }

local function say(text, sound) bp.message(text, sound) end

local function new_pin(i)
    return {
        phase  = love.math.random() * math.pi * 2,
        speed  = SPEEDS[i] * (1 + (love.math.random() * 2 - 1) * SPEED_JITTER),
        offset = 1,            -- -1 верх хода, 0 линия среза, +1 низ
        set    = false,
        red    = 0,            -- красная вспышка (сек)
        green  = 0,            -- зелёная вспышка (сек)
        drop   = 0,            -- анимация падения
    }
end

-- p = nil — демо-режим: замок без машины (потренироваться, проверить интерфейс)
local function start(p)
    if S then return end
    S = { car = p, car_id = p and ent.id(p), pins = {}, active = 1, t = 0, shake = 0, misses = 0,
          done = nil, pick_x = 1, demo = p == nil, left = TIME_LIMIT > 0 and TIME_LIMIT or nil }
    for i = 1, PINS do S.pins[i] = new_pin(i) end
    ui.capture(true)
    if p then
        local pl = player.ptr()
        S.dist0 = pl and ent.distance(pl, p) or 0
        log.info(("[lockpick] взлом машины #%d (ключ %d, флаги 0x%X, расстояние %.2f, экран %s, маска 0x%X)"):format(
            S.car_id, car.key_sid(p), car.flags(p), S.dist0, ui.screen(), hud and hud.mask and hud.mask() or 0))
    end
end

-- ---------------------------------------------------------------- авторынок
-- Хранилище (bp-lua/save/lockpick_market.lua): SID торговцев и машины, угнанные с рынка. Машина опознаётся
-- по PID из уровня (+0x18), если он есть, иначе по индексу в sv_ent.
local market = { dealers = {}, stolen = {} }
local SAVE = "lockpick_market.lua"

local function car_key(p)
    local pid = mem.read(p + bp.known.entity.init_pid, "i16")
    return pid > 0 and ("pid" .. pid) or ("id" .. ent.id(p))
end

local function save_market()
    local parts = { "return { dealers = {" }
    for sid in pairs(market.dealers) do parts[#parts + 1] = ("[%d]=true,"):format(sid) end
    parts[#parts + 1] = "}, stolen = {"
    for k in pairs(market.stolen) do parts[#parts + 1] = ("[%q]=true,"):format(k) end
    parts[#parts + 1] = "} }\n"
    love.filesystem.write(SAVE, table.concat(parts))
end

local function load_market()
    local chunk = love.filesystem.load(SAVE)
    if not chunk then return end
    local ok, t = pcall(chunk)
    if ok and type(t) == "table" then
        market.dealers = t.dealers or {}
        market.stolen = t.stolen or {}
    end
end

local function is_dealer(p)
    if not ent.is_unit(p) or ent.dead(p) then return false end
    local sid = ent.sid(p)
    if sid and market.dealers[sid] then return true end
    local name = ent.name(p)
    if not name then return false end
    name = name:lower()
    for _, part in ipairs(DEALER_NAMES) do if name:find(part, 1, true) then return true end end
    return false
end

-- Стоит ли машина на авторынке: рядом есть торговец автомобилями
local function at_market(p)
    for _, u in ent.each() do
        local ok, yes = pcall(function()
            return u ~= p and ent.type(u) ~= "ecar" and is_dealer(u) and ent.distance(u, p) <= MARKET_RADIUS
        end)
        if ok and yes then return true, u end
    end
    return false
end

-- Пометить машины, угнанные с рынка, после загрузки/перезагрузки скриптов
local applied_for
local function apply_marks()
    local pl = player.ptr()
    if not pl or applied_for == pl then return end
    applied_for = pl
    local n = 0
    for _, p in car.each() do
        if market.stolen[car_key(p)] then car.set_sellable(p, false); n = n + 1 end
    end
    if n > 0 then log.info(("[lockpick] машин с авторынка, которые торговец не купит: %d"):format(n)) end
end

-- Диалог продажи: запомнить торговца (ближайший к Солу юнит) и сказать, если краденую машину он не берёт
events.on("car_dealer", function(ev)
    local pl = player.ptr()
    if not pl then return end
    local best, best_d
    for _, u in ent.each() do
        if u ~= pl and ent.is_unit(u) and ent.type(u) ~= "ecar" and not ent.dead(u) then
            local d = ent.distance(u, pl)
            if d < 400 and (not best_d or d < best_d) then best, best_d = u, d end
        end
    end
    local sid = best and ent.sid(best)
    if sid and sid > 0 and not market.dealers[sid] then
        market.dealers[sid] = true
        save_market()
        log.info(("[lockpick] торговец автомобилями запомнен: SID %d (%s)"):format(sid, tostring(ent.name(best))))
    end
    if #ev.hidden > 0 and not ev.car then
        say("Торговец: «Эта машина с моей стоянки. Не куплю.»", false)
    end
end)

local function finish(ok, why, spend)
    if not S then return end
    local p = S.car
    S = nil
    ui.capture(false)
    if not p then return end                                -- демо
    if NEED_ITEM and (ok or spend) then
        bp.moditems.take(ITEM)
        local left = bp.moditems.count(ITEM)
        if not ok then say(("%s. Отмычек осталось: %d"):format(why or "Отмычка сломалась", left), false); why = nil
        else say(("Отмычек осталось: %d"):format(left), false) end
    end
    if ok then
        if SKILL_GAIN ~= 0 then
            local ok2, v = pcall(bp.player.add_skill, "handy", SKILL_GAIN)
            if ok2 then say(("Опыт работы руками: %d"):format(math.floor(v + 0.5)), false) end
        end
        events.emit("car_lockpicked", { car = p })
        car.unlock(p)
        car.open_doors(p)
        stats.opened = stats.opened + 1
        say("Замок вскрыт", true)
        events.emit("crime", { kind = "lockpick", car = p })      -- для мода police (розыск)
        -- угнал чужую машину: владелец (официалы, партизаны, мирные жители…) это запомнит
        local owner = car.owner_side(p)
        if RELATION_PENALTY ~= 0 and side.known(owner) then
            local before = side.rank(owner)
            local after = side.add(owner, -RELATION_PENALTY)
            say(("%s: отношения %+d"):format(side.name(owner), -RELATION_PENALTY), false)
            log.info(("[lockpick] машина фракции %s: отношения %.1f -> %.1f"):format(side.name(owner), before, after))
        else
            log.info(("[lockpick] машина открыта (фракция %s — отношения не меняются)"):format(tostring(owner)))
        end
        -- с авторынка: торговец её обратно не купит
        local market_car, dealer = at_market(p)
        if market_car then
            market.stolen[car_key(p)] = true
            car.set_sellable(p, false)
            save_market()
            log.info(("[lockpick] машина с авторынка (торговец %s): продать её торговцу нельзя"):format(
                tostring(ent.name(dealer) or ent.sid(dealer))))
        end
        if AUTO_ENTER then car.get_in(p) end
    elseif why then
        say(why, false)
    end
end

local function pick()
    if not S or S.done then return end
    local pin = S.pins[S.active]
    if math.abs(pin.offset) <= TOLERANCE[S.active] then
        pin.set, pin.offset, pin.green = true, 0, 0.35
        fx[#fx + 1] = { slot = S.active, t = 0 }
        S.misses = 0
        S.active = S.active + 1
        if S.active > PINS then S.done = 0.8 end            -- небольшая пауза, чтобы увидеть результат
    else
        stats.fails = stats.fails + 1
        S.misses = S.misses + 1
        S.shake = 0.25
        pin.red = 0.35
        if S.active > 1 then                               -- предыдущий зелёный краснеет и падает
            S.active = S.active - 1
            local prev = S.pins[S.active]
            local fresh = new_pin(S.active)
            fresh.red, fresh.drop, fresh.offset = 0.6, 1, 1
            S.pins[S.active] = fresh
            prev.set = false
        end
        if BREAK_AFTER > 0 and S.misses >= BREAK_AFTER then finish(false, "Отмычка сломалась", true) end
    end
end

-- ---------------------------------------------------------------- ядро: перехват «использовать»
local logged = 0
events.on("car_use", function(ev)
    if logged < 30 then                                     -- журнал: почему взлом начался или нет
        logged = logged + 1
        local ok, reason = pcall(car.lock_reason, ev.car)
        log.info(("[lockpick] car_use: машина #%d, место %d, кто %d (игрок %s), cmd %d, ключ %d, флаги 0x%X, фракция %s -> %s"):format(
            ev.car_id, ev.seat, ev.user, tostring(ev.by_player), ev.cmd, ev.key_sid, car.flags(ev.car), tostring(car.owner_side(ev.car)),
            ok and tostring(reason or "открыта") or ("ошибка: " .. tostring(reason))))
    end
    if not ev.by_player then return end
    if S then ev.cancel = true; return end                  -- во время взлома машина не реагирует
    if ev.cmd ~= bp.known.use_cmd.get_in then return end
    if car.occupied(ev.car) then return end                 -- внутри люди — это угон (мод carjack), не взлом
    if car.locked(ev.car) then
        ev.cancel = true
        if NEED_ITEM and bp.moditems.count(ITEM) < 1 then
            say("Заперто. Нужна отмычка — их продаёт угонщик", false)
            return
        end
        start(ev.car)
    end
end)

-- ---------------------------------------------------------------- логика
function love.load() load_market() end

function love.update(dt)
    apply_marks()
    for i = #fx, 1, -1 do fx[i].t = fx[i].t + dt; if fx[i].t > 0.5 then table.remove(fx, i) end end
    if not S then return end

    -- машина пропала / игрок умер / ушёл / началась загрузка — прервать. Окна игры не мешают: при «использовать»
    -- игра сама включает биты окон в маске HUD, а ввод на время взлома всё равно наш (ui.capture).
    if not S.demo then
        local pl = player.ptr()
        local why = (not pl or not bp.player.alive()) and "нет игрока"
            or ent.get(S.car_id) ~= S.car and "машина пропала"
            or ent.dead(S.car) and "машина уничтожена"
            or ui.screen() == "loading" and "загрузка"
        if why then
            log.info("[lockpick] прерван: " .. why)
            return finish(false)
        end
        local d = ent.distance(pl, S.car)
        if d > S.dist0 * WALK_AWAY + WALK_SLACK then
            log.info(("[lockpick] прерван: расстояние %.2f, в начале %.2f"):format(d, S.dist0))
            return finish(false, "Взлом прерван")
        end
    end

    S.t = S.t + dt
    if S.left and not S.done then
        S.left = S.left - dt
        if S.left <= 0 then return finish(false, "Не успел — отмычка сломалась", not S.demo) end
    end
    S.shake = math.max(0, S.shake - dt)
    for i, pin in ipairs(S.pins) do
        pin.red = math.max(0, pin.red - dt)
        pin.green = math.max(0, pin.green - dt)
        pin.drop = math.max(0, pin.drop - dt * 3)
        if not pin.set then
            if i == S.active and pin.drop == 0 then
                pin.phase = pin.phase + dt * pin.speed * math.pi * 2
                pin.offset = math.cos(pin.phase)              -- плавно вверх-вниз, у краёв замедляется
            elseif i ~= S.active then
                pin.offset = 1
            end
        end
    end
    local want = math.min(S.active, PINS)
    S.pick_x = S.pick_x + (want - S.pick_x) * math.min(1, dt * 10)

    if S.done then
        S.done = S.done - dt
        if S.done <= 0 then finish(true) end
    end
end

function love.keypressed(key)
    if not S then return end
    if key == "escape" then finish(false, "Взлом брошен")
    elseif PICK_KEYS[key] then pick() end
end

function love.mousepressed(x, y, button)
    if not S then return end
    if button == 1 then pick() elseif button == 2 then finish(false, "Взлом брошен") end
end

-- ---------------------------------------------------------------- отрисовка
-- В стиле modern_ui: белая шапка, тёмные панели, янтарный акцент, шрифты Segoe UI. Замок — текстуры lp_*.png
-- из папки мода (шлифованная латунь корпуса и цилиндра, штифты, пружины, отмычка; их рисует
-- tools/gen_lockpick_textures.py). Без текстур — заливка цветом.
local g = love.graphics

local C = {
    text = { 1, 1, 1 }, mute = { 0.66, 0.68, 0.70 }, dim = { 0.42, 0.44, 0.46 },
    panel = { 0.03, 0.035, 0.04 }, card = { 0.07, 0.075, 0.085 },
    accent = { 0.93, 0.66, 0.24 }, green = { 0.45, 0.80, 0.38 }, red = { 0.88, 0.27, 0.24 },
    brass = { 0.70, 0.53, 0.25 }, steel = { 0.66, 0.68, 0.72 }, bore = { 0.025, 0.022, 0.02 },
}
local function col(c, a) g.setColor(c[1], c[2], c[3], a or 1) end
local function mix(a, b, k) return { a[1] + (b[1] - a[1]) * k, a[2] + (b[2] - a[2]) * k, a[3] + (b[3] - a[3]) * k } end

local fonts = {}
local function font(kind, size)
    size = math.max(8, math.floor(size + 0.5))
    local key = kind .. size
    if fonts[key] then return fonts[key] end
    local names = kind == "bold" and { "segoeuib.ttf", "arialbd.ttf" } or { "segoeui.ttf", "arial.ttf" }
    local f
    for _, n in ipairs(names) do
        local ok, r = pcall(g.newFont, n, size)
        if ok then f = r; break end
    end
    fonts[key] = f or g.newFont(size)
    return fonts[key]
end

local tex = nil
local function textures()
    if tex then return tex end
    tex = {}
    for _, n in ipairs({ "housing", "plug", "key_pin", "driver_pin", "spring", "pick", "wrench" }) do
        local ok, img = pcall(g.newImage, "lp_" .. n .. ".png")
        tex[n] = ok and img or false
        if not ok then log.warn("[lockpick] текстура lp_" .. n .. ".png: " .. tostring(img)) end
    end
    return tex
end
-- картинка, растянутая в прямоугольник; нет картинки — заливка
local function pic(img, x, y, w, h, fallback)
    if img then
        local iw, ih = img:getDimensions()
        g.draw(img, x, y, 0, w / iw, h / ih)
    else
        col(fallback); g.rectangle("fill", x, y, w, h)
    end
end

-- подсказка клавиши как в modern_ui: белая плашка с клавишей и подпись; measure — только ширина
local function key_hint(x, y, s, key, label, measure)
    local fk, fl = font("bold", 14 * s), font("regular", 15 * s)
    local kw = math.max(28 * s, fk:getWidth(key) + 14 * s)
    local w = kw + 8 * s + fl:getWidth(label)
    if measure then return w end
    col(C.text, 0.92); g.rectangle("fill", x, y, kw, 26 * s, 3 * s, 3 * s)
    g.setFont(fk); col(C.panel); g.printf(key, x, y + (26 * s - fk:getHeight()) / 2, kw, "center")
    g.setFont(fl); col(C.text, 0.85); g.print(label, x + kw + 8 * s, y + (26 * s - fl:getHeight()) / 2)
    return w
end

-- геометрия замка (px при 1080p)
local VW, VH = 520, 330          -- окно с замком
local SLOT_W, SLOT_GAP = 50, 76  -- канал штифта и промежуток
local SHEAR = 168                -- линия среза от верха окна замка
local TRAVEL = 44                -- ход штифта от линии среза
local KP_H, DP_H = 84, 58        -- кодовый (латунь) и верхний (сталь) штифты
local KEYWAY = { 96, 134 }       -- замочная скважина в цилиндре (от линии среза)

local function car_title()
    if S.title == nil then
        local ok, n = pcall(function() return ent.sid_name(ent.sid(S.car)) end)
        S.title = S.car and ok and n or (S.demo and "Тренировка" or "")
    end
    return S.title
end

local function draw_lock(vx, vy, s, T)
    local shear = vy + SHEAR * s
    local slots_w = (PINS * SLOT_W + (PINS - 1) * SLOT_GAP) * s
    local lx = vx + (VW * s - slots_w) / 2
    local plug_bot = vy + VH * s - 22 * s
    -- корпус и цилиндр (вращающаяся часть ниже линии среза)
    col(C.text); pic(T.housing, vx, vy, VW * s, VH * s, C.brass)
    col(C.text); pic(T.plug, vx + 18 * s, shear, VW * s - 36 * s, plug_bot - shear, mix(C.brass, C.text, 0.15))
    col({ 0, 0, 0 }, 0.35); g.rectangle("line", vx + 18 * s, shear, VW * s - 36 * s, plug_bot - shear)
    -- замочная скважина
    local kw0, kw1 = shear + KEYWAY[1] * s, shear + KEYWAY[2] * s
    col(C.bore, 0.95); g.rectangle("fill", vx, kw0, VW * s - 60 * s, kw1 - kw0, 4 * s, 4 * s)
    col({ 0, 0, 0 }, 0.6); g.rectangle("fill", vx, kw0, VW * s - 60 * s, 4 * s)
    -- каналы штифтов: тёмное сверление с тенью по краям
    for i = 1, PINS do
        local x = lx + (i - 1) * (SLOT_W + SLOT_GAP) * s
        col(C.bore); g.rectangle("fill", x, vy + 14 * s, SLOT_W * s, kw0 - vy - 14 * s + 2 * s)
        col({ 0, 0, 0 }, 0.5); g.rectangle("fill", x, vy + 14 * s, 5 * s, kw0 - vy - 14 * s)
        col(C.text, 0.10); g.rectangle("fill", x + SLOT_W * s - 3 * s, vy + 14 * s, 3 * s, kw0 - vy - 14 * s)
    end
    -- допуск активного штифта: полоса и янтарные метки у краёв канала
    if not S.done and S.pins[S.active] then
        local x = lx + (S.active - 1) * (SLOT_W + SLOT_GAP) * s
        local tol = TOLERANCE[S.active] * TRAVEL * s
        col(C.accent, 0.12 + 0.06 * math.sin(S.t * 6)); g.rectangle("fill", x - 8 * s, shear - tol, SLOT_W * s + 16 * s, tol * 2)
        col(C.accent, 0.95); g.setLineWidth(2 * s)
        for _, side in ipairs({ { x - 4 * s, -1 }, { x + SLOT_W * s + 4 * s, 1 } }) do
            local ex, d = side[1], side[2] * 6 * s
            g.line(ex + d, shear - tol, ex, shear - tol, ex, shear + tol, ex + d, shear + tol)
        end
    end
    -- штифты: пружина, стальной верхний, латунный кодовый
    for i = 1, PINS do
        local pin = S.pins[i]
        local x = lx + (i - 1) * (SLOT_W + SLOT_GAP) * s
        local pw = (SLOT_W - 8) * s
        local px = x + 4 * s
        local y = shear + (pin.set and 0 or pin.offset) * TRAVEL * s + pin.drop * 20 * s     -- верх кодового
        local dtop = y - DP_H * s
        col(C.text, 0.9); pic(T.spring, px + 2 * s, vy + 14 * s, pw - 4 * s, math.max(6 * s, dtop - vy - 14 * s), C.steel)
        col(C.text); pic(T.driver_pin, px, dtop, pw, DP_H * s, C.steel)
        local tint = { 0.78, 0.78, 0.78 }
        if i == S.active and not pin.set then tint = { 1, 1, 1 } end
        if pin.set then tint = { 0.80, 1, 0.78 } end
        if pin.red > 0 then tint = mix(tint, { 1, 0.45, 0.40 }, math.min(1, pin.red / 0.25)) end
        if pin.green > 0 then tint = mix(tint, { 0.7, 1, 0.65 }, pin.green / 0.35) end
        col(tint); pic(T.key_pin, px, y, pw, KP_H * s, C.brass)
    end
    -- линия среза: щель между корпусом и цилиндром
    col({ 0, 0, 0 }, 0.7); g.rectangle("fill", vx + 18 * s, shear - 1 * s, VW * s - 36 * s, 2 * s)
    col({ 1, 0.92, 0.75 }, 0.28); g.rectangle("fill", vx + 18 * s, shear + 1 * s, VW * s - 36 * s, 1 * s)
    -- щелчок: расходящееся кольцо
    for _, f in ipairs(fx) do
        local x = lx + (f.slot - 1) * (SLOT_W + SLOT_GAP) * s + SLOT_W * s / 2
        g.setLineWidth(3 * s); col(C.green, 1 - f.t / 0.5); g.circle("line", x, shear, (10 + f.t * 90) * s)
    end
    return lx, shear, kw0, kw1
end

function love.draw()
    if not S then return end
    local W, H = g.getDimensions()
    local s = math.max(0.7, H / 1080)
    local T = textures()
    col({ 0, 0, 0 }, 0.55); g.rectangle("fill", 0, 0, W, H)

    local PW, PH = 600 * s, 600 * s
    local shake = S.shake > 0 and (love.math.random() * 2 - 1) * 8 * s * S.shake / 0.25 or 0
    local px, py = math.floor((W - PW) / 2 + shake), math.floor((H - PH) / 2)
    col(C.panel, 0.96); g.rectangle("fill", px, py, PW, PH)
    col(C.text, 0.12); g.setLineWidth(1); g.rectangle("line", px, py, PW, PH)

    -- шапка: белая, как у окон modern_ui
    col(C.text, 0.95); g.rectangle("fill", px, py, PW, 64 * s)
    local ft = font("bold", 24 * s)
    g.setFont(ft); col(C.panel); g.print("ВЗЛОМ ЗАМКА", px + 24 * s, py + (64 * s - ft:getHeight()) / 2)
    local fs = font("regular", 15 * s)
    g.setFont(fs); col(C.panel, 0.7)
    local who = car_title()
    g.printf((who ~= "" and ("«" .. who .. "»   ·   ") or "") .. ("Отмычек: %d"):format(bp.moditems.count(ITEM)),
        px, py + (64 * s - fs:getHeight()) / 2, PW - 24 * s, "right")

    -- время
    local y = py + 82 * s
    local fl = font("bold", 13 * s)
    g.setFont(fl); col(C.accent); g.print("ВРЕМЯ", px + 24 * s, y)
    if S.left then
        local k = math.max(0, S.left / TIME_LIMIT)
        local c = k > 0.5 and C.accent or (k > 0.25 and mix(C.accent, C.red, 0.5) or C.red)
        local fn = font("bold", 18 * s)
        g.setFont(fn); col(k > 0.25 and C.text or C.red)
        g.printf(("%.1f с"):format(math.max(0, S.left)), px, y - 4 * s, PW - 24 * s, "right")
        col(C.card); g.rectangle("fill", px + 24 * s, y + 24 * s, PW - 48 * s, 6 * s)
        col(c); g.rectangle("fill", px + 24 * s, y + 24 * s, (PW - 48 * s) * k, 6 * s)
    else
        g.setFont(fs); col(C.mute); g.printf("без ограничения", px, y, PW - 24 * s, "right")
    end

    -- штифты: «чипы» — поставлен (зелёный), текущий (янтарная рамка), сорвался (красный)
    y = py + 128 * s
    g.setFont(fl); col(C.accent); g.print("ШТИФТЫ", px + 24 * s, y + 6 * s)
    local chip = 28 * s
    for i = 1, PINS do
        local pin = S.pins[i]
        local cx = px + PW - 24 * s - (PINS - i + 1) * (chip + 8 * s) + 8 * s
        local fill, tc = C.card, C.mute
        if pin.set then fill, tc = C.green, C.panel elseif pin.red > 0 then fill, tc = C.red, C.text end
        col(fill); g.rectangle("fill", cx, y, chip, chip, 3 * s, 3 * s)
        if i == S.active and not pin.set and not S.done then
            col(C.accent); g.setLineWidth(2 * s); g.rectangle("line", cx, y, chip, chip, 3 * s, 3 * s); tc = C.accent
        end
        g.setFont(fl); col(tc); g.printf(tostring(i), cx, y + (chip - fl:getHeight()) / 2, chip, "center")
    end

    -- замок
    local vx, vy = px + (PW - VW * s) / 2, py + 176 * s
    g.setScissor(vx, vy, VW * s, VH * s)
    local lx, _, kw0, kw1 = draw_lock(vx, vy, s, T)
    g.setScissor()
    col(C.text, 0.15); g.setLineWidth(1); g.rectangle("line", vx, vy, VW * s, VH * s)

    -- инструменты (выходят за окно замка влево — до края панели): натяжитель внизу скважины, крючок — под активным
    g.setScissor(px, vy, PW, VH * s)
    if T.wrench then
        local k = 150 * s / 300
        col(C.text); g.draw(T.wrench, vx + 40 * s - 300 * k, kw1 - 22 * k - 2 * s, 0, k, k)
    end
    local ap = S.pins[math.min(S.active, PINS)]
    local ax = lx + (S.pick_x - 1) * (SLOT_W + SLOT_GAP) * s + SLOT_W * s / 2
    local ay = vy + SHEAR * s + ((ap.set and 0 or ap.offset) * TRAVEL + KP_H - 4) * s
    ay = math.min(ay, kw1 - 6 * s)
    if T.pick then
        -- стержень лежит в скважине (вход слева), кончик крючка — под активным штифтом: отмычка чуть
        -- поворачивается вокруг входа (у картинки 560×72 стержень на y 48, кончик крючка в (546, 22))
        local k = 380 * s / 560
        local ex, ey = vx, (kw0 + kw1) / 2 + 4 * s
        local tx, ty = 546, 22
        local L = math.max(1, ax - ex)
        local r = math.atan(ay - ey, L) - math.atan((ty - 48) * k, L)
        col(C.text); g.draw(T.pick, ax, ay, r, k, k, tx, ty)
    else
        col(C.steel); g.setLineWidth(4 * s); g.line(px, (kw0 + kw1) / 2, ax - 14 * s, (kw0 + kw1) / 2, ax, ay)
    end
    g.setScissor()

    -- низ: результат или подсказки
    y = py + PH - 54 * s
    if S.done then
        local fb = font("bold", 22 * s)
        g.setFont(fb); col(C.green); g.printf("ЗАМОК ОТКРЫТ", px, y, PW, "center")
    else
        local a = { "Пробел / ЛКМ", "Поставить штифт" }
        local b = { "Esc / ПКМ", "Бросить" }
        local total = key_hint(0, 0, s, a[1], a[2], true) + 30 * s + key_hint(0, 0, s, b[1], b[2], true)
        local hx = px + (PW - total) / 2
        hx = hx + key_hint(hx, y, s, a[1], a[2]) + 30 * s
        key_hint(hx, y, s, b[1], b[2])
    end
end

function love.quit() if S then ui.capture(false); S = nil end end

-- песочница (и кто угодно) может показать замок без машины
function love.preview() if not S then start(nil) end end

love.draw_in_menus = true      -- рисуем только во время взлома (love.draw сразу выходит без S), а он идёт поверх окон игры

-- ---------------------------------------------------------------- консоль
local REASONS = { key = "нужен ключ", locked = "заперта (нет флага «можно брать»)", occupied = "в машине водитель",
                  wrecked = "машина уничтожена" }
console.register("LOCKPICK", function(args)
    if args and args:lower():find("demo") then start(nil); return end
    local p, d = car.nearest(math.huge)
    if not p then console.print("[lockpick] рядом нет машины\n"); return end
    if args and args:lower():find("info") then
        local reason = car.lock_reason(p)
        local owner = car.owner_side(p)
        local mk, dealer = at_market(p)
        console.print(("[lockpick] авторынок: %s, торговец купит: %s\n"):format(
            mk and ("да (торговец " .. tostring(ent.name(dealer) or ent.sid(dealer)) .. ")") or "нет",
            car.sellable(p) and "да" or "нет (угнана с рынка)"))
        console.print(("[lockpick] машина #%d в %.1f: ключ %d (%s), есть ключ: %s, флаги 0x%X, водитель %s, владелец %s%s -> %s\n"):format(
            ent.id(p), d, car.key_sid(p), car.key_name(p) or "-", tostring(car.has_key(p)), car.flags(p),
            tostring(car.driver(p) and ent.id(car.driver(p))), side.name(owner),
            side.known(owner) and (" (отношения %.0f)"):format(side.rank(owner)) or "", reason and REASONS[reason] or "открыта"))
        return
    end
    if not car.locked(p) then console.print("[lockpick] машина и так открыта\n"); return end
    start(p)
end, "взломать ближайшую машину; LOCKPICK info — состояние её замка; LOCKPICK demo — потренироваться")
events.on("lockpick_demo", function() start(nil) end)

log.info("[lockpick] загружен: «использовать» у запертой машины — взлом")
