-- Угонщик: NPC, который даёт Солу работу по угону машин и продаёт отмычки.
--
-- Где стоит: встаньте на место и введите в консоли CARTHIEF here — точка и внешность (ближайший бандит рядом,
-- иначе прохожий) запомнятся. NPC появляется, когда Сол ближе SPAWN_DIST, и числится бандитом.
-- Внешность — как у взятого за образец персонажа, но это свой персонаж: bp.sid.clone даёт ему новый SID с именем
-- NAME, так что квестовые диалоги образца (например, Главаря Грыжи) на него не действуют.
-- Поговорить — подойти и нажать E, глядя на него. Разговор идёт в окне диалогов игры (bp.dialog: его рисует
-- gta_hud, как разговоры игры): 1–9 / мышь — ответ, Пробел — пропустить реплику, Esc — уйти.
--   * «Есть работа?» — если отношения с бандитами > 0, одно из двух:
--     - пригнать машину нужной модели (любую с таким названием, откуда угодно, хоть отобрать у водителя);
--     - угнать запертую машину, которую он покажет на карте (где угодно, не ближе STEAL_MIN): вскрыть отмычкой,
--       пригнать ему; чем дальше она стоит от угонщика, тем больше платит;
--   * «Пригнал машину» — машина стоит рядом, Сол вышел: угонщик её забирает, платит, растут отношения с бандитами;
--   * «Продай отмычки» — отмычки (предмет мода, нужны моду lockpick: 15 с на взлом, одна попытка — одна).
-- Пока идёт разговор, угонщик стоит лицом к Солу (родное состояние «разговор с игроком», bp.npc.talk).
-- Консоль: CARTHIEF — состояние; CARTHIEF here — поставить угонщика сюда; CARTHIEF sid N — внешность (SID образца);
--          CARTHIEF job — бросить задание; CARTHIEF picks N — дать отмычек (проверка).
if bp.mp and bp.mp.client() then log.info("[car_thief] мультиплеер: мир наполняет сервер — мод выключен"); return end
local ent, npc, car, side = bp.entity, bp.npc, bp.car, bp.side
local g = love.graphics

-- ---------------------------------------------------------------- настройки
local NAME          = "Угонщик"
local SPAWN_DIST    = 15000      -- ближе — угонщик стоит на месте (150 м)
local KEEP_RADIUS   = 300        -- отошёл дальше (3 м) — идёт обратно
local TALK_DIST     = 350        -- поговорить можно ближе 3.5 м
local DELIVER_DIST  = 2500       -- пригнанная машина должна стоять ближе 25 м
local BANDITS       = 4          -- фракция бандитов (bp.side)
local PICK_PRICE    = 100        -- ₱ за отмычку
local PICK_PACK     = { 5, 450 } -- набор: штук, цена
local PAY_DELIVER   = { 500, 900 }   -- ₱ за машину нужной модели
local PAY_STEAL     = { 300, 3000 }  -- угон с карты: от 300 ₱ + PAY_PER_KM за километр от угонщика, не больше 3000
local PAY_PER_KM    = 1200
local REL_DELIVER   = 5          -- отношения с бандитами за пригнанную машину нужной модели
local REL_STEAL     = 6          -- за угнанную с карты
local STEAL_MIN     = 20000      -- машина для угона — не ближе 200 м к угонщику
-- машины, которые не заказывать: в них нельзя сесть (такси — только поездка через окно такси)
local NO_JOB_MODELS = { ["Такси"] = true }
local SAVE          = "car_thief.lua"

-- ---------------------------------------------------------------- состояние (сохраняется)
-- место и внешность угонщика — общие для всех игр (car_thief.lua); задание — у каждого сохранения своё (bp.state)
local data = { spot = nil, sid = nil, job = nil }
-- job: { kind = "deliver", model = "Гелиос" } | { kind = "steal", car_pid, x, z, name, pay, driving }
local function save()
    local p = { "return {" }
    if data.spot then p[#p + 1] = (" spot = { %.1f, %.1f, %.1f },"):format(data.spot[1], data.spot[2], data.spot[3]) end
    if data.sid then p[#p + 1] = (" sid = %d,"):format(data.sid) end
    p[#p + 1] = " }\n"
    love.filesystem.write(SAVE, table.concat(p))
    bp.state.get("car_thief").job = data.job
end
local function load_data()
    local chunk = love.filesystem.load(SAVE)
    if chunk then
        local ok, t = pcall(chunk)
        if ok and type(t) == "table" then data.spot, data.sid = t.spot, t.sid end
    end
    data.job = bp.state.get("car_thief").job
end

local function say(t) bp.message(t, false) end
local function rnd(a, b) return love.math.random(a, b) end
local function rel() local ok, r = pcall(side.rank, BANDITS); return ok and r or 0 end

-- ---------------------------------------------------------------- NPC
local thief = nil          -- указатель на NPC
local thief_id = nil
local back_at = 0

local function spot_dist(p)
    if not data.spot or not p then return math.huge end
    local x, _, z = ent.pos(p)
    return math.sqrt((x - data.spot[1]) ^ 2 + (z - data.spot[3]) ^ 2)
end

-- SID для внешности: ближайший бандит, иначе ближайший прохожий-человек
local function pick_sid(pl)
    local best, bd, any, ad
    for _, u in ent.each("enpc") do
        pcall(function()
            if ent.dead(u) then return end
            local d = ent.distance(u, pl)
            local s = mem.read(u + bp.known.entity.side, "u8")
            if s == BANDITS and (not bd or d < bd) then best, bd = u, d end
            if s ~= 8 and (not ad or d < ad) then any, ad = u, d end
        end)
    end
    local u = best or any
    return u and ent.sid(u)
end

local thief_sid = nil       -- свой SID угонщика: клон образца data.sid с именем NAME
local function spawn_thief()
    if not data.spot or not data.sid then return end
    local okc, sid = pcall(bp.sid.clone, data.sid, { name = NAME })
    if not okc then log.warn("[car_thief] клон SID " .. tostring(data.sid) .. ": " .. tostring(sid)); return end
    thief_sid = sid
    bp.custom_spawn = true                                 -- мод police не превратит его в полицейского
    local ok, id = pcall(npc.spawn, { sid = sid, x = data.spot[1], y = data.spot[2], z = data.spot[3],
                                      state = npc.STATE.passer })
    bp.custom_spawn = nil
    if not ok or not id then log.warn("[car_thief] не удалось создать NPC: " .. tostring(id)); return end
    thief_id, thief = id, ent.get(id)
    pcall(bp.entity.set_side, thief, BANDITS)
    log.info(("[car_thief] угонщик создан: #%d, SID %d (внешность SID %d)"):format(id, sid, data.sid))
end
local function remove_thief()
    if thief and ent.valid(thief) then pcall(npc.remove, thief) end
    thief, thief_id = nil, nil
end
local function thief_alive()
    return thief and thief_id and ent.get(thief_id) == thief and not ent.dead(thief)
end

-- ---------------------------------------------------------------- задания
local function car_name(p) local ok, n = pcall(ent.sid_name, ent.sid(p)); return ok and n or nil end
local function job_car(c)                       -- годится для задания (не такси и т.п.)
    local n = car_name(c)
    return n ~= nil and n ~= "" and not NO_JOB_MODELS[n]
end


local function new_deliver()
    local names, seen = {}, {}
    for _, c in car.each() do
        local n = car_name(c)
        if job_car(c) and not seen[n] then seen[n] = true; names[#names + 1] = n end
    end
    if #names == 0 then return nil end
    return { kind = "deliver", model = names[rnd(1, #names)] }
end
-- запертая машина где угодно на карте (не ближе STEAL_MIN к угонщику, не та, что в прошлый раз)
local function new_steal()
    if not data.spot then return nil end
    local sx, sz = data.spot[1], data.spot[3]
    local last = bp.state.get("car_thief").last_car
    local cands = {}
    for _, c in car.each() do
        local ok, d = pcall(function()
            if not car.locked(c) or car.driver(c) or ent.dead(c) or not job_car(c) then return nil end
            local x, _, z = ent.pos(c)
            return math.sqrt((x - sx) ^ 2 + (z - sz) ^ 2)
        end)
        if ok and d and d >= STEAL_MIN and ent.id(c) ~= last then cands[#cands + 1] = { c = c, d = d } end
    end
    if #cands == 0 then return nil end
    local pick = cands[rnd(1, #cands)]
    local x, _, z = ent.pos(pick.c)
    local pay = math.min(PAY_STEAL[2], math.floor(PAY_STEAL[1] + pick.d / 100000 * PAY_PER_KM + 0.5))
    pay = math.floor(pay / 10 + 0.5) * 10
    return { kind = "steal", car_pid = ent.id(pick.c), x = x, z = z, name = car_name(pick.c) or "машина", pay = pay }
end
local function job_text(j)
    if not j then return "" end
    if j.kind == "deliver" then return ("пригнать «%s»"):format(j.model) end
    return ("угнать «%s» с отмеченного места и пригнать мне — ₱%d"):format(j.name, j.pay or PAY_STEAL[1])
end
-- задание — в списке миссий (bp.missions: задания модов; modern_ui показывает их среди побочных)
local MISSION = "car_thief"
local function job_mission(j)
    if j.kind == "deliver" then
        return { title = NAME, text = ("Пригнать угонщику «%s» — любую машину с таким названием, откуда угодно. "
            .. "Поставить рядом с ним и поговорить."):format(j.model),
            x = data.spot and data.spot[1], z = data.spot and data.spot[3], track = false }
    end
    if j.driving then
        return { title = NAME, text = ("Пригнать «%s» угонщику, поставить рядом с ним и поговорить. Заплатит ₱%d.")
            :format(j.name, j.pay or PAY_STEAL[1]), x = data.spot and data.spot[1], z = data.spot and data.spot[3], track = true }
    end
    return { title = NAME, text = ("Угнать запертую «%s» (вскрыть отмычкой — мод lockpick) и пригнать угонщику. "
        .. "Место отмечено. Заплатит ₱%d."):format(j.name, j.pay or PAY_STEAL[1]), x = j.x, z = j.z, track = true }
end
local function job_start(j)
    data.job = j
    save()
    pcall(bp.missions.mod_add, MISSION, job_mission(j))
end
local function job_end(msg)
    data.job = nil
    save()
    pcall(bp.missions.mod_remove, MISSION, msg)
end
local function finish_job(money, relation, text)
    pcall(bp.player.add_money, money)
    local ok = pcall(side.add, BANDITS, relation)
    say(("%s +₱%d%s"):format(text, money, ok and (", бандиты: отношения +" .. relation) or ""))
    job_end("Задание угонщика выполнено")
end

-- пригнанная машина рядом с угонщиком (Сол вышел): нужной модели или та самая, с карты
local function delivered_car()
    local j = data.job
    if not j or not thief_alive() then return nil end
    local function near(c)
        return ent.distance(c, thief) <= DELIVER_DIST and not ent.dead(c) and car.driver(c) == nil
    end
    if j.kind == "steal" then
        local c = ent.get(j.car_pid)
        local ok, good = pcall(function() return c and car.is_car(c) and near(c) end)
        return ok and good and c or nil
    end
    for _, c in car.each() do
        local ok, good = pcall(function() return car_name(c) == j.model and near(c) end)
        if ok and good then return c end
    end
end

-- ---------------------------------------------------------------- диалог
-- окно — bp.dialog (то же, что у разговоров игры); talking — открыт именно наш разговор
local talking = false
local open_root

local function close_dialog()
    if not talking then return end
    talking = false
    bp.dialog.close()
    if thief and ent.valid(thief) then pcall(npc.talk, thief, false) end
end
local function show(line, options)
    talking = true
    if thief_alive() then pcall(npc.talk, thief, true) end
    bp.dialog.show(thief_sid or data.sid or 0, line, options)
end
local function in_dialog()
    if talking and not bp.dialog.active() then
        talking = false
        if thief and ent.valid(thief) then pcall(npc.talk, thief, false) end
    end
    return talking
end

local function buy(n, price)
    local money = bp.player.money()
    if money < price then show("Денег у тебя маловато.", { { "Назад", function() open_root() end, silent = true } }); return end
    bp.player.add_money(-price)
    bp.moditems.add("lockpick", n)
    show(("Держи, %d %s. Сломаешь — приходи ещё."):format(n, n == 1 and "отмычка" or "отмычек"),
        { { "Ещё отмычек", function() open_root("shop") end }, { "Хватит", function() open_root() end } })
end

function open_root(page)
    if page == "shop" then
        show(("Отмычки по ₱%d. Есть набор: %d за ₱%d. У тебя: %d."):format(PICK_PRICE, PICK_PACK[1], PICK_PACK[2],
            bp.moditems.count("lockpick")), {
            { ("Одну — ₱%d"):format(PICK_PRICE), function() buy(1, PICK_PRICE) end, silent = true },
            { ("Набор, %d штук — ₱%d"):format(PICK_PACK[1], PICK_PACK[2]), function() buy(PICK_PACK[1], PICK_PACK[2]) end, silent = true },
            { "Назад", function() open_root() end, silent = true },
        })
        return
    end
    local opts = {}
    local j = data.job
    if not j then
        opts[#opts + 1] = { "Есть работа?", function()
            if rel() <= 0 then
                show("С чужими дел не веду. Сначала стань своим для наших ребят.", { { "Понял", function() open_root() end } })
                return
            end
            local job = love.math.random() < 0.35 and new_deliver() or new_steal()
            job = job or new_steal() or new_deliver()
            if not job then show("Сейчас ничего нет. Загляни позже.", { { "Ладно", function() open_root() end } }); return end
            local line = job.kind == "deliver"
                and ("Нужна «%s». Откуда возьмёшь — твоё дело, хоть у водителя забери. Пригони сюда. Дам ₱%d–%d.")
                    :format(job.model, PAY_DELIVER[1], PAY_DELIVER[2])
                or ("Есть заказ: «%s», стоит запертая — отмечу на карте. Вскроешь, пригонишь сюда — плачу ₱%d. "
                    .. "Отмычки не забудь."):format(job.name, job.pay)
            show(line, {
                { "Берусь", function()
                    job_start(job)
                    close_dialog()
                end },
                { "Не сейчас", function() open_root() end },
            })
        end }
    else
        opts[#opts + 1] = { "Пригнал машину", function()
            local c = delivered_car()
            local what = j.kind == "deliver" and j.model or j.name
            if not c then
                show(("Где «%s»? Поставь её рядом со мной и вылезай."):format(what), { { "Сейчас", function() open_root() end } })
                return
            end
            local money = j.kind == "deliver" and rnd(PAY_DELIVER[1], PAY_DELIVER[2]) or (j.pay or PAY_STEAL[1])
            local relation = j.kind == "deliver" and REL_DELIVER or REL_STEAL
            if j.kind == "steal" then bp.state.get("car_thief").last_car = j.car_pid end
            show(("Отличная тачка. Держи ₱%d — заслужил. Наши ребята о тебе узнают."):format(money), {
                { "Будь здоров", function()
                    pcall(npc.remove, c)
                    finish_job(money, relation, "Угонщик забрал машину:")
                    close_dialog()
                end },
            })
        end }
        opts[#opts + 1] = { "Насчёт дела…", function()
            show("Дело: " .. job_text(j) .. ".", {
                { "Отказаться от дела", function()
                    job_end("Задание угонщика отменено")
                    show("Жаль. Будет настроение — заходи.", { { "Пока", close_dialog } })
                end },
                { "Назад", function() open_root() end, silent = true },
            })
        end }
    end
    opts[#opts + 1] = { "Продай отмычки", function() open_root("shop") end }
    opts[#opts + 1] = { "Пока", close_dialog }
    local greet = j and "Ну что, как наше дело?" or (rel() > 0 and "Здорово. Чего надо?" or "Чего уставился? Иди куда шёл.")
    show(greet, opts)
end

-- ---------------------------------------------------------------- кадр
-- значок угонщика на карте и радаре (bp.map.markers: рисуют modern_ui и gta_hud)
local function place_marker()
    if data.spot then
        bp.map.set_marker(MISSION, { x = data.spot[1], z = data.spot[3], icon = "thief_marker.png", label = NAME })
    else
        bp.map.remove_marker(MISSION)
    end
end

function love.load()
    load_data()
    pcall(place_marker)
    if data.job and data.job.kind == "breakin" then data.job.kind = "steal"; data.job.pay = data.job.pay or PAY_STEAL[1] end
    if data.job and NO_JOB_MODELS[data.job.name or data.job.model or ""] then      -- выдано раньше: такси не угнать
        data.job = nil; save()
        pcall(bp.missions.mod_remove, MISSION, "Задание угонщика снято: такси угнать нельзя")
    end
    if data.job and not bp.is_sandbox() then
        local ok, m = pcall(bp.missions.mod_get, MISSION)
        if ok and not m then pcall(bp.missions.mod_add, MISSION, job_mission(data.job)) end
    elseif not data.job then
        pcall(bp.missions.mod_remove, MISSION)
    end
end
events.on("game_start", function() thief, thief_id = nil, nil end)

local track_restored = false     -- метка задания поставлена после загрузки
events.on("game_start", function() track_restored = false end)
local open_pending = false       -- E / «Поговорить» игры: открыть разговор в следующем кадре
local tick = 0
function love.update(dt)
    if bp.is_sandbox() then return end
    if open_pending then
        open_pending = false
        if not in_dialog() and not bp.dialog.active() and thief_alive() then
            log.info("[car_thief] разговор")
            open_root()
        end
    end
    local pl = player.ptr()
    if not pl or not data.spot then return end
    if not track_restored then                              -- после загрузки: метка задания на взлом — снова
        track_restored = true
        if data.job and data.job.kind == "steal" then
            pcall(function()
                for _, m in ipairs(bp.missions.list()) do
                    if m.mod == MISSION then bp.missions.set_active(m.id, 0) end
                end
            end)
        end
    end
    tick = tick + dt
    if tick < 0.5 then return end
    tick = 0
    local d = spot_dist(pl)
    if d <= SPAWN_DIST then
        if not thief_alive() then
            if thief and ent.valid(thief) and ent.dead(thief) then return end   -- убит: до ухода Сола не воскресает
            spawn_thief()
        elseif spot_dist(thief) > KEEP_RADIUS and love.timer.getTime() - back_at > 4 then
            back_at = love.timer.getTime()
            pcall(npc.go_to, thief, data.spot[1], data.spot[2], data.spot[3], false)
        end
    elseif thief then
        remove_thief()
    end
    if in_dialog() and (not thief_alive() or ent.distance(pl, thief) > TALK_DIST * 2) then close_dialog() end
    -- задание на взлом: машина пропала — задание сорвано
    if in_dialog() and thief_alive() then pcall(npc.talk, thief, true) end    -- продлить «разговор» (иначе 15 с)
    local j = data.job
    if j and j.kind == "steal" then
        local c = ent.get(j.car_pid)
        local cur = bp.vehicle.current()
        if c and car.is_car(c) and not j.driving and (cur == c or car.driver(c) == pl) then   -- Сол угнал её
            j.driving = true
            save()
            local m = job_mission(j)                     -- следующий шаг: пригнать угонщику, метка — на нём
            pcall(bp.missions.mod_step, MISSION, { text = m.text, x = m.x, z = m.z, track = true })
        end
        if not c or not car.is_car(c) then
            job_end("Задание угонщика сорвано: машины больше нет")
        end
    end
end

local function can_talk()
    local pl = player.ptr()
    if not pl or not thief_alive() or in_dialog() or bp.dialog.active() then return false end
    if ent.distance(pl, thief) > TALK_DIST then return false end
    return true
end

-- «Поговорить» игры (E на угонщике): разговор игры не начинаем — открываем свой (ядро: событие dialog_start)
events.on("dialog_start", function(ev)
    if thief_id and ev.id == thief_id then
        ev.cancel = true
        log.info(("[car_thief] «Поговорить» игры (вид %d) — свой разговор"):format(ev.kind))
        if ev.kind == 0 then open_pending = true end          -- 0 — заговорил Сол; 1, 2 — NPC сам (не надо)
    end
end)
function love.keypressed(key)
    if key == "e" and can_talk() then open_pending = true end
end

-- подсказка «E — поговорить»
local fonts = {}
local function font(size)
    size = math.floor(size + 0.5)
    if not fonts[size] then
        local ok, f = pcall(g.newFont, "segoeuib.ttf", size)
        fonts[size] = ok and f or g.newFont(size)
    end
    return fonts[size]
end
function love.draw()
    if bp.is_sandbox() or not can_talk() then return end
    local W, H = g.getDimensions()
    local s = H / 1080
    local f = font(20 * s)
    g.setFont(f)
    local t = "E — поговорить: " .. NAME
    local w = f:getWidth(t) + 32 * s
    g.setColor(0, 0, 0, 0.7); g.rectangle("fill", (W - w) / 2, H * 0.62, w, 40 * s, 4 * s, 4 * s)
    g.setColor(1, 1, 1, 1); g.printf(t, 0, H * 0.62 + 8 * s, W, "center")
end
love.draw_in_menus = false

function love.quit()
    close_dialog()
    remove_thief()
end

-- песочница: окно разговора
function love.preview()
    show("Здорово. Чего надо?", { { "Есть работа?", function() end }, { "Продай отмычки", function() end }, { "Пока", function() end } })
end

-- ---------------------------------------------------------------- консоль
console.register("CARTHIEF", function(args)
    args = (args or ""):lower()
    local pl = player.ptr()
    if args:find("^here") then
        if not pl then return "нет игрока" end
        local x, y, z = ent.pos(pl)
        data.spot = { x, y, z }
        data.sid = pick_sid(pl) or data.sid
        save()
        pcall(place_marker)
        remove_thief()
        return ("угонщик будет стоять здесь (%.0f, %.0f, %.0f), SID %s"):format(x, y, z, tostring(data.sid))
    elseif args:find("^sid") then
        data.sid = tonumber(args:match("(%d+)")) or data.sid
        save(); remove_thief()
        return "SID угонщика: " .. tostring(data.sid)
    elseif args:find("^job") then
        job_end("Задание угонщика отменено")
        return "задание сброшено"
    elseif args:find("^picks") then
        bp.moditems.add("lockpick", tonumber(args:match("(%d+)")) or 1)
        return "отмычек: " .. bp.moditems.count("lockpick")
    end
    return ("место %s, SID %s, NPC %s, задание: %s, отмычек %d, отношения с бандитами %.0f"):format(
        data.spot and "задано" or "не задано (CARTHIEF here)", tostring(data.sid), thief_alive() and "есть" or "нет",
        data.job and job_text(data.job) or "нет", bp.moditems.count("lockpick"), rel())
end)

log.info("[car_thief] загружен: угонщик (CARTHIEF here — поставить его на место Сола)")
