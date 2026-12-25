-- Мир мультиплеера bp на клиенте: без сюжета и с точками появления от сервера.
--
-- Сюжет. Клиент запускает остров как новую игру (map\world.map) — её ведёт автомат начала game.dll scenaryNewFrame
-- (0x620C2350, шаг — game+0x7F585C): шаг 1 ждёт 200 кадров (управление выключено), шлёт «загрузка окончена»,
-- включает управление и переходит к сюжету (шаги 3–7: части карты, missionTake(0x2540), missionSetActive, обучение).
-- Здесь: как только шаг 1 закончился — автомат в покой (шаг 0: обработчика нет) и missionDeleteAllScenary
-- (game.dll 0x620BAD90) — сюжетные сценарии убраны.
-- Появление. Сервер шлёт событие "__spawn" {x, y, z, угол|false, метка} (при входе — точка из server.cfg spawns,
-- ресурсы — spawnPlayer; "__setpos" — setElementPosition). Клиент ставит Сола туда, когда мир готов (игрок есть,
-- сюжет снят), и берёт метку времени синхронизации (bp.mp.set_ctx).
-- Консоль: MPWORLD — состояние.
local K = require("bp.known")
local E = require("bp.entity")
local M = {}

M.SCENARY_STEP = 0x7F585C          -- i32, game.dll + это: шаг автомата начала
M.DELETE_SCENARY = 0xBAD90         -- game.dll + это: missionDeleteAllScenary()

local story_off = false
local ready_sent = false
local story_t = nil                -- когда сняли сюжет (минуту после этого гасим сюжетные диалоги)
local player_talk = false          -- идёт разговор, который начал игрок (его страховка сюжета не обрывает)
local pending_spawn                -- { x, y, z, a }
local initial_applied = false      -- точка из WELCOME подставлена при создании героя (entity_create)
local create_seen                  -- счётчики entity_create до героя (ниже)
local spawn_guard                  -- { s = точка, t } — проверка провала после появления
M.SPAWN_GUARD_TIME = 8             -- секунд после появления
M.FALL_DIST = 60                   -- ниже точки появления (уже на земле) больше чем на это — провалился
M.LIFT = 100                       -- при повторной постановке — выше на столько (каждый раз)
M.GROUND_MAX_WAIT = 60             -- секунд держать героя над точкой, пока под ней не загрузится земля
M.HOLD_DROP = 30                   -- см: опустился ниже точки удержания на столько — вернуть
M.MOVED_AWAY = 2000                -- см: дальше от точки появления в первые секунды — перенесла игра, вернуть
local delete_fn

local function game() return module.base("game.dll") end
local function active() return bp.mp and bp.mp.state() ~= "off" and bp.netgame.mode_num() == K.net.mode.single end

local function player()
    local ok, p = pcall(bp.player.ptr)
    if ok and p and p ~= 0 then return p end
end

-- Шаг 1 автомата начала на 200-м кадре (game.dll 0x620C23C3): sndDisable(4), kmEnable(1), 0x620C2FF0 (выбор сюжета:
-- в точке начала игры — ролик-интро 0x620C49E0 и шаг 3, иначе шаг 4), «загрузка окончена» 0x80FC и т.д.
-- Кадр ядра идёт ДО gameNewFrame — успеваем раньше автомата: делаем то же самое без 0x620C2FF0 (ролик не
-- запускается) и ставим автомат в покой. Опоздали (шаг уже не 1) — автомат в покой, сценарии убраны.
local function finish_without_story(g, step)
    mem.write(g + M.SCENARY_STEP, "i32", 0)
    delete_fn = delete_fn or native.fn(g + M.DELETE_SCENARY, "cdecl", ">v")
    pcall(delete_fn)
    pcall(bp.vital.kmEnable, 1)
    story_t = os.clock()
    log.info(("[mpworld] сюжет снят (шаг автомата был %d), сценарии миссий убраны"):format(step))
end

local function kill_story()
    local g = game()
    local step = mem.read(g + M.SCENARY_STEP, "i32")
    if step == 1 then
        local frame = mem.read(bp.vital.data.lFrameNumber, "i32") or 0
        if frame < 200 then return false end         -- ещё грузится (управление выключено самой игрой)
        pcall(bp.vital.sndDisable__i, 4)              -- как шаг 1: звук загрузки, управление, «загрузка окончена»
        pcall(bp.vital.kmEnable, 1)
        bp.vital.msgSendOutside(3, K.net.msg_loaded, 0, 0)
        finish_without_story(g, step)
        return true
    end
    if step == 0 then                                 -- автомат в покое: ещё не запущен или сюжета нет (сохранение)
        local frame = mem.read(bp.vital.data.lFrameNumber, "i32") or 0
        if frame < 200 or not player() then return false end
        story_t = os.clock()
        return true
    end
    finish_without_story(g, step)
    return true
end

-- Поставить Сола на землю: точка из конфига / ресурса — только приблизительная высота (сдвиг на 2 м уже может быть
-- ниже рельефа — игрок оказывался в земле). Луч вниз ищет землю: есть — ставим на неё. Мира вокруг ещё нет (луч
-- пуст) — не ждём (раньше ждали до 4 с, появление запаздывало): ставим сразу на M.NOGROUND_LIFT выше точки, а
-- страховка (spawn_guard.ground) ставит на землю, как только она догрузится.
M.NOGROUND_LIFT = 150             -- см: над точкой, пока земли под ней нет
-- земля для появления — с объектами карты (пандус, ступени, крыльцо): по одному рельефу герой оказывался внутри
-- пандуса у участка (2026-10-18: второй игрок на 20 см в «земле»)
M.GROUND_FLAGS = K.trace.skip_soft
M.GROUND_GAP = 10                 -- см: над землёй (поверх роста таза K.player_pelvis)
local function do_spawn(s)
    local p = player()
    if not p then return false end
    -- возрождение решает сервер: мёртвого не ставим — ждём, пока игра его оживит (после смерти она переносит
    -- героя в больницу), и сразу переносим в точку сервера
    if s.spawn and not bp.player.alive() then
        if not s.wait_logged then s.wait_logged = true; log.info("[mpworld] появление от сервера: жду, пока игра оживит героя") end
        return false
    end
    local gy = E.ground(s.x, s.y, s.z, 400, 3000, E.id(p), M.GROUND_FLAGS)
    if gy then s.y = gy + K.player_pelvis + M.GROUND_GAP end
    E.teleport(p, s.x, gy and s.y or s.y + M.NOGROUND_LIFT, s.z)
    s.need_ground = not gy
    if s.a then
        local a, b, c = E.angles(p)
        mem.write(p + K.entity.angles, "f32", a, s.a, c)
    end
    if s.ctx then bp.mp.set_ctx(s.ctx) end          -- поставлен: SYNC с новой меткой (старые сервер выбросит)
    if s.spawn then
        pcall(bp.player.full_heal)                  -- появление — с полным здоровьем (как spawnPlayer в MTA)
        log.info(("[mpworld] появление: %.0f, %.0f, %.0f (земля %s)"):format(s.x, s.y, s.z, gy and ("%.0f"):format(gy) or "не найдена"))
        events.emit("mp_spawn", s.x, s.y, s.z)
    end
    return true
end

-- Мир клиента мультиплеера — как в родной сети: системы одиночной игры, которые заселяют мир случайно у каждой
-- копии (прохожие, трафик, патрули, животные, техника), выключены (gameblock). Мир наполняет сервер (элементы).
local systems_done = false
local function block_systems()
    if systems_done or not gameblock or not bp.mp.client() then return end
    systems_done = true
    -- без фокуса игра стоит: второй клиент на этом ПК (и свёрнутый) не шлёт и не принимает синхронизацию
    if input and input.background then input.background(true) end
    local g = game()
    local n = 0
    for _, name in ipairs(K.mp_blocked_systems) do
        local ok, err = gameblock.set(g + K.game_systems[name], true)
        if ok then n = n + 1 else log.error(("[mpworld] %s не выключена: %s"):format(name, tostring(err))) end
    end
    log.info(("[mpworld] системы одиночной игры выключены: %d (%s)"):format(n, table.concat(K.mp_blocked_systems, ", ")))
end
function M.systems_blocked() return systems_done end

-- Жители карты (как в MTA: в мире только то, что создал сервер). У каждой копии они живут сами — ходят, говорят,
-- затевают диалоги по-разному, миры расходились. Клиент мультиплеера убирает людей, бойцов и роботов карты (машины
-- карты стоят одинаково — остаются, у машины с водителем уходит только водитель). Своих NPC ставит сервер.
M.WORLD_NPC_TYPES = { "enpc", "mhtm", "robo" }
local next_clear = 0
-- EN_RemoveFromScene убирает со сцены, но сущность остаётся в списке (E.each) — без памяти тех же считали заново
-- каждые 2 с (P-08: «убрано жителей карты: 16» по кругу). Ключ — объект и номер (номер переиспользуется).
local removed, removed_total = {}, 0
local function clear_world_npcs()
    local t = os.clock()
    if t < next_clear then return end
    next_clear = t + 2
    local n = 0
    for _, tp in ipairs(M.WORLD_NPC_TYPES) do
        for _, p in E.each(tp) do
            local key = tostring(p) .. ":" .. tostring(E.id(p))
            if not removed[key] and not (bp.mpsync and bp.mpsync.is_puppet(p)) and not (bp.mpelem and bp.mpelem.of_entity(p))
                and not (bp.mpped and bp.mpped.of_entity(p)) then
                -- NPC карты (server.cfg map_npcs): не убирать — bp.mpped регистрирует его на сервере (общий для всех)
                if bp.mpped and bp.mpped.capture_map(p, tp) then
                    removed[key] = true
                else
                    pcall(bp.vital.EN_RemoveFromScene, p)
                    removed[key] = true
                    n = n + 1
                end
            end
        end
    end
    if n > 0 then
        removed_total = removed_total + n
        log.info(("[mpworld] убрано жителей карты: %d, всего %d (мир наполняет сервер)"):format(n, removed_total))
    end
end


-- Больница после смерти (одиночная игра, t_deathcamera::svAdjustCamera — K.hospital): игра отнимает деньги и
-- вещи и показывает подсказку. Возрождение решает сервер, штрафы — его ресурсы: по настройкам мира от сервера
-- (hospital_penalty / hospital_hint, по умолчанию выключены) код игры правится; вне мультиплеера — как было.
local hosp_saved = {}            -- [адрес] = исходные байты
local hosp_state = {}            -- [имя] = выключено ли сейчас
local function hosp_patch(name, at, want_off, orig_check, bytes)
    if hosp_state[name] == want_off then return end
    if want_off then
        local cur = mem.bytes(at, #bytes)
        if not orig_check(cur) then
            log.error(("[mpworld] больница: байты %s по game+0x%X не те — не правлю"):format(name, at - module.base("game.dll")))
            hosp_state[name] = want_off
            return
        end
        hosp_saved[at] = cur
        mem.patch(at, bytes)
    elseif hosp_saved[at] then
        mem.patch(at, hosp_saved[at])
        hosp_saved[at] = nil
    end
    hosp_state[name] = want_off
    log.info(("[mpworld] больница после смерти: %s %s"):format(name, want_off and "выключено" or "как в игре"))
end
local function apply_hospital(in_mp)
    local g = module.base("game.dll")
    if not g then return end
    local w = in_mp and bp.mp.world() or {}
    local H = K.hospital
    local nop6 = string.rep("\x90", 6)
    local function call_to(imp) return function(cur) return cur == "\xFF\x15" .. string.pack("<I4", g + imp) end end
    local penalty_off = in_mp and w.hospital_penalty ~= true
    -- штраф деньгами: запись +0x1014C -> nop
    hosp_patch("штраф деньгами", g + H.money_write, penalty_off, function(cur) return cur == H.money_bytes end, nop6)
    -- вещи: вызов «убрать вещь» -> nop
    hosp_patch("потеря вещей", g + H.items_call, penalty_off, call_to(H.items_import), nop6)
    -- подсказка «очнулись в больнице» — окно tutorialShow('deth'); 0x806B (hint_call) не трогать — это выход экрана
    -- из черноты после возрождения
    local hint_off = in_mp and w.hospital_hint ~= true
    if hosp_state.hint ~= hint_off and hud and hud.block_tutorial then
        hud.block_tutorial(H.hint_tutorial, hint_off)
        hosp_state.hint = hint_off
        log.info(("[mpworld] больница после смерти: подсказка %s"):format(hint_off and "выключено" or "как в игре"))
    end
    -- заселение (M3): система прохожих игры (pb) работает, если сервер разрешил (server.cfg population); её прохожих
    -- перехватывает bp.mpped — заявка серверу, он создаёт элемент "ped" (иначе прохожий убирается)
    -- только в готовом мире (сюжет снят + 3 с): во время загрузки система прохожих не нужна (серый экран, 2026-10-20)
    local pop = in_mp and w.population == true and M.population_ready()
    if hosp_state.population ~= pop and gameblock and systems_done then
        -- прохожие, патрули, бродяги — системы игры; их NPC перехватывает bp.mpped (заявки серверу)
        for _, name in ipairs({ "patrol", "rambler" }) do pcall(gameblock.set, g + K.game_systems[name], not pop) end
        local ok, err = gameblock.set(g + K.game_systems.pb, not pop)
        if ok then
            hosp_state.population = pop
            log.info(("[mpworld] заселение (прохожие игры -> сервер): %s"):format(pop and "включено" or "выключено"))
        else log.error("[mpworld] прохожие: " .. tostring(err)) end
    end
    -- трафик: система машин игры (car) — тоже через сервер (bp.mptraffic), если он разрешил (server.cfg traffic)
    local traffic = in_mp and w.traffic == true and M.population_ready()
    if hosp_state.traffic ~= traffic and gameblock and systems_done then
        local ok, err = gameblock.set(g + K.game_systems.car, not traffic)
        if ok then
            hosp_state.traffic = traffic
            log.info(("[mpworld] трафик (машины игры -> сервер): %s"):format(traffic and "включён" or "выключен"))
        else log.error("[mpworld] трафик: " .. tostring(err)) end
    end
    -- все подсказки игры (окно «Подсказка»: вертолёт, катер…) — в мультиплеере выключены, если сервер не разрешил
    -- (server.cfg tutorials = true)
    local tut_off = in_mp and w.tutorials ~= true
    if hosp_state.tutorials ~= tut_off and hud and hud.block_all_tutorials then
        hud.block_all_tutorials(tut_off)
        hosp_state.tutorials = tut_off
        log.info(("[mpworld] подсказки игры: %s"):format(tut_off and "выключены" or "как в игре"))
    end
end
M.apply_hospital = apply_hospital

events.on("dialog_start", function(ev)
    if ev.kind == 0 then player_talk = true end      -- 0 — «Поговорить» игрока, 1/2 — NPC (звонок сюжета) сам
end)

events.on("frame", function()
    block_systems()
    pcall(apply_hospital, active() and bp.mp.state() == "online")
    if not active() then return end
    if story_off and bp.mp.client() then pcall(clear_world_npcs) end
    -- сюжет выключает сервер (server.cfg story = false): клиент только выполняет его настройку
    local want_story = bp.mp.world().story == true
    if want_story and not story_off then story_off, story_t = true, nil end
    if not story_off then story_off = kill_story() end    -- раньше автомата начала (игрок может ещё не быть)
    -- сюжетные разговоры, которые успели начаться (звонок и т.п.) — оборвать (минуту после снятия сюжета)
    -- (разговор, начатый игроком — «Поговорить», dialog_start вид 0, — не трогать: обрывался разговор с капитаном,
    -- 2026-10-21 «диалог полностью сломался»)
    if story_off and story_t and os.clock() - story_t < 60 then
        local ok, talking = pcall(bp.game.dlgIsTalking)
        if not (ok and talking and talking ~= 0) then player_talk = false end
        if ok and talking and talking ~= 0 and not player_talk then
            pcall(bp.game.dlgStop)
            pcall(bp.vital.kmEnable, 1)
            log.info("[mpworld] сюжетный диалог остановлен")
        end
    end
    -- запасной путь: точка из WELCOME не подставилась при создании героя (entity_create не пришёл для 'play') —
    -- сервер уже считает игрока поставленным и __spawn не шлёт, поэтому переносим сами, с меткой из WELCOME
    local init = bp.mp.initial_spawn()
    if story_off and init and init.x and not pending_spawn and player() then
        bp.mp.clear_initial_spawn()
        initial_applied = true
        pending_spawn = { x = init.x, y = init.y, z = init.z, a = init.a, ctx = init.ctx, spawn = true }
        log.info(("[mpworld] точка входа не подставлена при создании героя (событий entity_create: %d, 'play': %d, типы: %s)"
            .. " — переношу в точку сервера %.0f, %.0f, %.0f"):format(create_seen.n, create_seen.play,
            create_seen.types_str(), init.x, init.y, init.z))
    end
    -- мир готов — сказать серверу (он поставит в точку появления: onPlayerReady / spawnPlayer)
    if story_off and not ready_sent and bp.mp.state() == "online" and player() then
        -- тот же мир, что и до перезагрузки скриптов (игрок тот же) — сервер не переставляет, только шлёт снимок
        local p = player()
        local reload = p ~= nil and bp.mp.persisted("world_player") == p
        ready_sent = bp.mp.trigger("__ready", reload) and true or false
        bp.mp.persist("world_player", p)
        if ready_sent then log.info("[mpworld] сервер: мир готов") end
    end
    if story_off and pending_spawn then
        local s = pending_spawn
        if do_spawn(s) then pending_spawn = nil; spawn_guard = { s = s, t = os.clock(), ground = s.need_ground } end
    end
    -- Страховка появления. Пока земли под точкой нет (мир вокруг ещё грузится — у второй копии на этом ПК бывает
    -- 15–20 с), героя держим на M.NOGROUND_LIFT над точкой: иначе он падает сквозь ещё не загруженную землю.
    -- Земля нашлась — ставим на неё и ещё M.SPAWN_GUARD_TIME с смотрим, не провалился ли.
    if spawn_guard then
        local g = spawn_guard
        local p = player()
        local _, y
        if p then _, y = E.pos(p) end
        if g.ground and p then
            local gy = E.ground(g.s.x, g.s.y + M.NOGROUND_LIFT, g.s.z, 400, 3000, E.id(p), M.GROUND_FLAGS)
            if gy then
                g.ground = nil
                g.s.y = gy + K.player_pelvis + M.GROUND_GAP
                if math.abs(y - g.s.y) > 50 then E.teleport(p, g.s.x, g.s.y, g.s.z) end
                log.info(("[mpworld] земля под точкой появления: %.0f (через %.1f с, удерживали %d раз)"):format(
                    gy, os.clock() - g.t, g.holds or 0))
                g.t = os.clock()                       -- окно проверки провала — с момента постановки на землю
            elseif os.clock() - g.t > M.GROUND_MAX_WAIT then
                log.info(("[mpworld] земли под точкой появления нет за %d с — героя больше не держим"):format(M.GROUND_MAX_WAIT))
                spawn_guard = nil
            elseif y < g.s.y + M.NOGROUND_LIFT - M.HOLD_DROP then
                E.teleport(p, g.s.x, g.s.y + M.NOGROUND_LIFT, g.s.z)
                g.holds = (g.holds or 0) + 1
            end
        elseif not g.ground then
            local x, z
            if p then x, _, z = E.pos(p) end
            if os.clock() - g.t > M.SPAWN_GUARD_TIME then spawn_guard = nil
            elseif x and ((x - g.s.x) ^ 2 + (z - g.s.z) ^ 2) > M.MOVED_AWAY ^ 2 then
                -- игра сама перенесла героя (возрождение в больнице после смерти) — точку решает сервер
                E.teleport(p, g.s.x, g.s.y, g.s.z)
                log.info(("[mpworld] игра перенесла героя (%.0f м от точки появления) — обратно в точку сервера"):format(
                    math.sqrt((x - g.s.x) ^ 2 + (z - g.s.z) ^ 2) / 100))
            elseif y and y < g.s.y - M.FALL_DIST then
                -- снова в точку, чуть выше (точка в рельефе)
                g.lift = (g.lift or 0) + M.LIFT
                E.teleport(p, g.s.x, g.s.y + g.lift, g.s.z)
                log.info(("[mpworld] провалился под землю после появления (y %.0f) — снова в точку, +%d"):format(y, g.lift))
            end
        end
    end
end)

events.on("game_start", function()
    story_off, ready_sent, story_t, spawn_guard = false, false, nil, nil
    initial_applied = false
    create_seen.n, create_seen.play, create_seen.types = 0, 0, {}
    removed, removed_total = {}, 0
    bp.mp.persist("world_player", nil)            -- новый мир: появиться заново
end)
events.on("mp_status", function(st)
    if st == "off" then pending_spawn = nil end
    if st == "online" then ready_sent = false end      -- (пере)подключились — снова «готов»
end)

-- глобальной bp при загрузке модуля ещё нет — только require
-- (x, y, z, угол|false, метка времени): __spawn — появление (spawnPlayer), __setpos — перенос (setElementPosition)
require("bp.mp.client").on("__spawn", function(x, y, z, a, ctx)
    pending_spawn = { x = x, y = y, z = z, a = a or nil, ctx = ctx, spawn = true }
end)
require("bp.mp.client").on("__setpos", function(x, y, z, a, ctx)
    pending_spawn = { x = x, y = y, z = z, a = a or nil, ctx = ctx }
end)

function M.story_removed() return story_off end
-- Заселение и трафик: система игры включается через POPULATION_DELAY с после снятия сюжета (apply_hospital), заявки
-- bp.mpped / bp.mptraffic — по этой же отметке (одни часы): иначе первая машина трафика после включения не
-- заявлялась и оставалась только у одного клиента (2026-10-20)
M.POPULATION_DELAY = 3
function M.population_ready()
    return story_off and story_t ~= nil and os.clock() - story_t > M.POPULATION_DELAY or false
end

-- Появление сразу в точке сервера (как spawnPlayer в MTA): точку сервер шлёт при входе (WELCOME), клиент ещё грузит
-- мир. Когда игра создаёт героя ('play' из карты — перехват stCreateEntity, событие entity_create), в буфере
-- создания подменяются "the origin" и "the angles": герой появляется там, без переноса. Не успели (точки нет / герой
-- создан не так) — остаётся перенос после загрузки (__spawn).
M.SPAWN_LIFT = 150                 -- над точкой: точная высота земли станет известна после загрузки
-- что видел перехват создания до героя (для журнала запасного пути)
create_seen = { n = 0, play = 0, types = {} }
function create_seen.types_str()
    local t = {}
    for k, v in pairs(create_seen.types) do t[#t + 1] = ("%s=%d"):format(k, v) end
    table.sort(t)
    return #t > 0 and table.concat(t, " ", 1, math.min(#t, 12)) or "нет"
end
events.on("entity_create", function(ev)
    if not initial_applied then
        create_seen.n = create_seen.n + 1
        local tp = tostring(ev.type)
        create_seen.types[tp] = (create_seen.types[tp] or 0) + 1
        if ev.type == "play" then create_seen.play = create_seen.play + 1 end
    end
    if ev.type ~= "play" or initial_applied then return end
    local s = pending_spawn or (bp.mp and bp.mp.initial_spawn())
    if not s or not s.x then return end
    initial_applied = true
    local V = bp.vital
    V.pwSetBufferVector(ev.buf, "the origin", E.vec(s.x, s.y + M.SPAWN_LIFT, s.z))
    if s.a then
        local ang = mem.alloc(16)
        mem.write(ang, "f32", 0, s.a, 0)
        pcall(V.pwSetBufferVector, ev.buf, "the angles", ang)
        mem.free(ang)
    end
    if s.ctx then bp.mp.set_ctx(s.ctx) end
    if pending_spawn == s then pending_spawn = nil end
    bp.mp.clear_initial_spawn()
    spawn_guard = { s = { x = s.x, y = s.y, z = s.z }, t = os.clock(), ground = true }
    log.info(("[mpworld] герой создан сразу в точке сервера: %.0f, %.0f, %.0f"):format(s.x, s.y, s.z))
    events.emit("mp_spawn", s.x, s.y, s.z)
end)

-- ---------------------------------------------------------------- время и погода от сервера
-- Сервер ведёт часы и погоду (setTime / setWeather). Клиент останавливает свои часы (скорость времени 0) и ставит
-- присланные время, долю минуты и дату; погоду — принудительной погодой игры (текущая и следующая пара, переход
-- внутри часа и дождь игра считает сама по минуте — у всех одинаково).
local saved_scale
local world_logged = false
local function exe() return module.base("Xenus.exe") end
-- Дождь — переключатель игры: включённый при дождливой погоде остаётся и при сухой паре (игра снимает его только на
-- переходе с дождливой). Привести к правилу игры: дождливые 1 и 6; текущая и следующая разные — до rain_minute по
-- текущей, после — по следующей; одинаковые — по ней. Не так — то же сообщение, что шлёт игра.
local rain_buf
local function rainy(k) return k == 1 or k == 6 end
function M.fix_rain(x, kind, nxt)
    local W = K.net.weather
    local minute = mem.read(x + W.minute, "u16")
    local want
    if kind == nxt then want = rainy(kind)
    elseif minute <= W.rain_minute then want = rainy(kind)
    else want = rainy(nxt) end
    local cur = mem.read(x + W.rain, "u8") ~= 0
    if want == cur then return end
    if want and mem.read(x + W.rain_allow, "i32") == 0 then return end   -- игра включает только при разрешении
    rain_buf = rain_buf or mem.alloc(8)
    mem.write(rain_buf, "u16", mem.read(x + W.rain_sound, "u16"), 0)
    bp.vital.msgSendOutside(3, want and W.rain_on or W.rain_off, rain_buf, 3)
    mem.write(x + W.rain, "u8", want and 1 or 0)
    log.info(("[mpworld] дождь %s (погода %d -> %d, минута %d)"):format(want and "включён" or "выключен", kind, nxt, minute))
end

function M._on_world(v)
    if not v.h then return end
    local vb = module.base("vital.dll")
    if not saved_scale then
        saved_scale = mem.read(vb + K.net.time_scale, "f32")
        if saved_scale <= 0 then saved_scale = 0.96 / 60 end      -- Lua перезагружали при стоящих часах: как ставит игра
    end
    mem.write(vb + K.net.time_scale, "f32", 0)
    local h, m, d, mo, y = bp.time.get()
    if d ~= v.d or mo ~= v.mo or y ~= v.y then bp.time.set_date(v.d, v.mo, v.y) end
    if h ~= v.h or m ~= v.m then bp.time.set(v.h, v.m) end
    mem.write(vb + bp.time.RVA.frac, "f32", v.f or 0)
    local x = exe()
    local W = K.net.weather
    if x and v.wk then
        mem.write(x + W.force_kind, "i32", v.wk)
        mem.write(x + W.force_next, "i32", v.wn or v.wk)
        mem.write(x + W.force, "u8", 1)
    end
    if x and v.wk then pcall(M.fix_rain, x, v.wk, v.wn or v.wk) end
    if not world_logged then
        world_logged = true
        log.info(("[mpworld] время и погода от сервера: %02d:%02d %d.%d.%d, погода %d -> %d%s"):format(
            v.h, v.m, v.d, v.mo, v.y, v.wk or -1, v.wn or -1, v.auto and " (выбирает сервер)" or ""))
    end
end

-- отключились — свои часы и погода снова идут сами
events.on("mp_status", function(st)
    if st ~= "off" then return end
    if saved_scale then mem.write(module.base("vital.dll") + K.net.time_scale, "f32", saved_scale); saved_scale = nil end
    local x = exe()
    if x then mem.write(x + K.net.weather.force, "u8", 0) end
    world_logged = false
end)

console.register("MPWORLD", function()
    local g = game()
    return ("сюжет %s (шаг автомата %d), игрок %s, ждёт появления: %s"):format(story_off and "снят" or "идёт",
        g and mem.read(g + M.SCENARY_STEP, "i32") or -1, player() and "есть" or "нет",
        pending_spawn and ("%.0f,%.0f,%.0f"):format(pending_spawn.x, pending_spawn.y, pending_spawn.z) or "нет")
end)

return M
