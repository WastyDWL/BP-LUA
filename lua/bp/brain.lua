-- «Мозг» мирных: восприятие, страх, решения. Исполняет игра (ходьба, анимации, состояния) — мозг решает, что делать.
--
-- Кого ведёт: людей (enpc) рядом с Солом в «бытовых» состояниях игры — прохожий, сидит/читает/работает/танцует,
-- испуг, «спрятаться». Полицию, бойцов, собеседников Сола, заложников, водителей и тех, кем управляют моды, — нет.
--
-- Восприятие (ВИДИТ — луч глаза→цель без препятствий, pose.los):
--   * выстрел Сола: слышит в HEAR_RADIUS (сквозь стены — вдвое ближе); видит стрелка — страх сильнее;
--   * попадание / убийство рядом: жертва — максимум, свидетель (видит) — почти максимум;
--   * труп рядом, который видит, — испуг (один раз на труп);
--   * Сол целится в него с оружием (прицел игры на нём, ближе AIM_RADIUS) — замирает («жертва»: стоит, ждёт);
--     прицел отвели на AIM_RELEASE с — убегает в укрытие; выстрел — сразу паника.
-- Память: страх 0..1 (проходит со временем, если всё тихо), где угроза, что делал до испуга (состояние, место).
-- Решения:
--   * страх высокий и угроза близко — БЕЖАТЬ: точку 12–25 м от угрозы, лучше всего такую, которую угроза НЕ ВИДИТ
--     (за стеной, в другой комнате, за машиной), путь по сетке (A*), через двери;
--   * добежал, страх ещё есть — ПРЯТАТЬСЯ на месте (присесть: родное «спрятаться»);
--   * снова видит угрозу рядом — бежать дальше;
--   * видел убийство / ранение — СВИДЕТЕЛЬ: отбежав, ищет полицейского (до REPORT_RADIUS), бежит к нему и сообщает
--     (событие "crime" {kind = "report", witnessed = true} — мод полиции добавит розыск); убит по дороге — не донёс;
--   * свои места: кто сидит за своим занятием (газета, лавочка) НА ЧЁМ-ТО (опора под тазом), — место запоминается
--     (по SID: номер могут отдать другому). Сел не там / на воздух — встаёт и идёт к своей лавочке, там садится;
--   * характер: храбрость 0..1 (постоянная, по SID) — трус пугается сильнее и бежит дальше, смелый — наоборот;
--   * паника заразна: видит рядом бегущего в ужасе — пугается сам (угроза — та же), толпа разбегается волной;
--   * личное пространство: Сол вплотную дольше секунды — отходит на пару шагов от него;
--   * память о Соле: видел, как Сол стрелял в людей (или в него), — помнит MEMORY_TIME с: сторонится, оружие — страх;
--   * любопытство: всё стихло — смелые идут посмотреть на тело, стоят рядом и расходятся (зеваки);
--   * машина: летит прямо на него (быстрее DODGE_SPEED, по курсу, до удара < DODGE_TTC с) — отпрыгнуть в сторону;
--   * ступени тревоги, а не сразу паника: страх ALERT_FEAR — НАСТОРОЖИЛСЯ (остановился, повернулся к угрозе, смотрит);
--     WARY_FEAR — ОТХОДИТ шагом, оглядываясь; FLEE_FEAR — БЕЖИТ. Насторожённый видит Сола с оружием — страх растёт;
--   * замечает не сразу: от 0.2 с (близко, прямо перед глазами) до 1.5 с (далеко, краем глаза); слух — рефлекс,
--     0.15..0.6 с. Насторожённый замечает вдвое быстрее. Труп / бегущего в панике / прицел — надо видеть это время;
--   * темнота: видно не дальше SIGHT × освещённость точки (день 1; ночь на улице 0.3; под крышей — лампы — 0.8;
--     рассвет 5–7 ч, закат 19–21 ч), ночью и замечает дольше. Вспышку выстрела видно всегда; слух — как днём;
--   * взгляд: насторожённый / прячущийся / отходящий / сдающийся поворачивает голову к угрозе, зевака — к телу (bp.look);
--   * слух разной громкости: выстрел — по оружию (глушитель тише, дробовик / автомат громче), сквозь стены — глуше
--     (как будто в 1.8 раза дальше); далёкий выстрел — только насторожиться. Крик: кто запаниковал или ранен — кричит,
--     слышащие настораживаются и смотрят туда. Шаги: Сол бежит / идёт вплотную за спиной — оглянуться;
--   * пары и компании: кто идёт рядом и в ту же сторону несколько секунд — вместе; один бежит — второй за ним
--     (к тому же укрытию), один насторожился — и второй;
--   * укрытие: прячущегося Сол видит дольше 1.5 с (и рядом) — перебежать в другое укрытие;
--   * звонок в полицию: свидетель (видел, как Сол стрелял / попал в человека) спрятался, полицейского рядом нет —
--     звонит CALL_TIME с (сидит в укрытии), потом событие "police_call" {id, x, y, z} — полиция (мод police)
--     узнаёт через 20–40 с. Пока звонит — Сол рядом и видит — бросает звонок и бежит;
--   * оружие на виду: спокойный видит у Сола в руках оружие ближе GUN_SEEN — насторожится (заметить — время);
--   * ночь страшнее: страх ×(1 + 0.3 × темнота), зевак ночью нет, тесно — с вдвое большего расстояния;
--   * ранения: ранен в ногу — хромает: бегом не может, уходит шагом (WOUND_TIME с, по SID); ранен — вскрикивает;
--   * толчок: Сол бегом налетел (ближе BUMP_DIST) — отшатнулся на шаг назад, насторожился и смотрит на Сола;
--   * всё стихло (страх прошёл) — ВЕРНУТЬСЯ: шагом к своему месту и к прежнему занятию (лавочка, газета, работа).
-- Консоль: BRAIN — статистика, BRAIN on | off, BRAIN who — кто сейчас чем занят, BRAIN fov — вкл/выкл поле зрения 90°.
local M = {}
local E = require("bp.entity")
local T = require("bp.time")
local K = require("bp.known")
local N = require("bp.npc")

local RANGE = 6000            -- 60 м от Сола: дальше мозг не думает (и игра не рисует подробно)
local TICK = 0.25
local HEAR_RADIUS = 4500      -- выстрел слышно (на открытом месте); сквозь стены — вдвое ближе
local SEE_SHOT_RADIUS = 3500  -- видит стрелка в момент выстрела — страх сильнее
local WITNESS_RADIUS = 3000   -- видит попадание / убийство
local CORPSE_RADIUS = 1200    -- видит труп
local FLEE_FEAR = 0.55        -- страх выше — бежать
local CALM_FEAR = 0.15        -- ниже (и тихо CALM_QUIET с) — возвращаться к делам
local CALM_QUIET = 12
local FEAR_DECAY = 0.03       -- в секунду, когда тихо
local FLEE_DISTS = { 2500, 1800, 1200, 900, 600 }   -- см: дальние точки часто вне сетки — пробуем и ближе
local FLEE_REPLAN = 5.0       -- с: бегство пересчитать (или раньше — если застрял / угроза видна рядом)
local FLEE_STUCK = 1.5        -- с без движения при беге — новый путь
local EYE = 150               -- высота глаз
local REPORT_RADIUS = 6000    -- см: ищет полицейского не дальше
local REPORT_DIST = 400       -- см: подбежал — рассказал
local REPORT_WINDOW = 90      -- с: позже уже не идёт доносить
local AIM_RADIUS = 1200       -- см: целятся ближе — замереть
local AIM_TIME = 0.4          -- с под прицелом — замер
local AIM_RELEASE = 2.5       -- с без прицела — бежать
local ALERT_FEAR = 0.2        -- страх выше — насторожился: стоит, смотрит на угрозу
local WARY_FEAR = 0.35        -- выше — отходит шагом
local ALERT_QUIET = 6         -- с тишины — насторожённый возвращается к делам
local WARY_SCALE = 0.45       -- отходит на такую долю расстояния бегства
local NOTICE_MIN, NOTICE_MAX = 0.2, 1.5   -- с: заметить увиденное (близко и прямо .. далеко и краем глаза)
local HEAR_REACT = { 0.15, 0.6 }          -- с: реакция на звук
local SIGHT = 6000            -- см: дальше не видно и днём
local WALL_MUFFLE = 1.8       -- сквозь стены звук — как с такого множителя расстояния
local SCREAM_RADIUS = 2500    -- см: крик слышно
local STEP_RUN, STEP_WALK = 600, 180      -- см: шаги Сола за спиной слышно (бегом / шагом)
local PAIR_DIST = 250         -- см: идут рядом
local PAIR_TIME = 4           -- с вместе — пара
local EXPOSED_TIME = 1.5      -- с: прячущегося видят — перебежать
local CALL_TIME = { 6, 11 }   -- с: звонит в полицию
local WOUND_TIME = 300        -- с: хромает после ранения в ногу
local BUMP_DIST = 75          -- см: Сол бегом ближе — толкнул
local BUMP_SPEED = 300        -- см/с: «бегом»
local GUN_SEEN = 1000         -- см: оружие в руках у Сола видно и пугает
local NIGHT_OUT = 0.3         -- освещённость ночью на улице
local NIGHT_ROOF = 0.8        -- ночью под крышей (в доме, под навесом — лампы)
local ROUTINE = {             -- «бытовые» состояния: ими мозг может управлять
    [5] = true,  [22] = true, [35] = true, [49] = true, [38] = true, [39] = true, [23] = true, [48] = true,
    [41] = true,                                                       -- «жертва»: замер под прицелом
}
local RETURN_STATES = { [49] = true, [38] = true, [39] = true, [23] = true }   -- к этим занятиям — вернуться на место
local PANIC_STATES = { [22] = true, [35] = true, [41] = true }   -- испуг, «спрятаться», «жертва» — игра сама не выпускает
local function trace_log(fmt, ...) log.info("[brain] " .. fmt:format(...)) end

local on = true
local clock, acc = 0, 0
local minds = {}              -- [id] = { fear, tx, ty, tz, t_threat, mode, home = {x,y,z,state}, … }
local corpses_seen = {}       -- [id NPC] = { [id трупа] = true }
local CONTAGION_DIST = 1200   -- см: видит бегущего в панике ближе — пугается сам
local CONTAGION_FEAR = 0.4
local SPACE_DIST = 100        -- см: Сол ближе — тесно
local SPACE_TIME = 2.0        -- с тесноты — отойти (успеть заговорить)
local SPACE_STEP = 250        -- см: на сколько отойти
local MEMORY_TIME = 300       -- с: помнит, что Сол опасен
local MEMORY_DIST = 600       -- см: помнящий сторонится Сола ближе этого
local LOOK_TIME = { 6, 12 }   -- с: зевака смотрит на тело
local LOOK_BRAVERY = 0.5      -- смелее этого — пойдёт смотреть
local DODGE_SPEED = 600       -- см/с (~22 км/ч)
local DODGE_TTC = 1.5         -- с до удара
local DODGE_LANE = 220        -- см: в стольких от линии движения машины — на пути
local DODGE_STEP = 350        -- см: отпрыгнуть вбок
local HOME_NEAR = 150         -- см: в стольких от своего места — «дома»
local HOME_MAX = 6000         -- см: дальше — не тащить (ушёл далеко — забыть место)
local homes = {}              -- [id] = { sid, x, y, z, state } — где сидит по своему занятию
local remembers = {}          -- [sid] = когда последний раз видел Сола опасным
local close_t = {}            -- [id] = с какого времени Сол вплотную
local last_corpse = {}        -- [id] = { x, y, z } — последний увиденный труп (для зевак)

-- храбрость 0..1 — постоянная для человека (по SID и номеру)
local function bravery(p)
    local sid = E.sid(p) or 0
    local h = (sid * 2654435761 + E.id(p) * 40503) % 1000
    return h / 999
end
local dodged_t = {}           -- [id] = когда отпрыгивал (не чаще раза в 2 с)
local screams = {}            -- кто закричал в этот тик: { id, x, y, z, tx, ty, tz }
local screamed_t = {}         -- [id] = когда кричал
local partner = {}            -- [id] = id напарника (идут вместе)
local together = {}           -- [ключ пары] = с сколько секунд рядом
local lastpos = {}            -- [id] = { x, z } в прошлом тике
local glance = {}             -- [id] = до какого времени оглядывается на шаги
local sol_last, sol_speed = nil, 0
local pending = {}            -- отложенные реакции: { t, id, sid, amount, x, y, z, after }
local noticing = {}           -- [id] = { [ключ] = 0..1 — насколько «заметил» то, что видит сейчас; true — заметил }
local wounded = {}            -- [SID] = когда ранен в ногу
local bumped_t = {}           -- [id] = когда толкнули
local stats = { limping = 0, bumped = 0, called = 0, gun_seen = 0, screams = 0, glances = 0, pairs = 0, followed = 0, recover = 0, alerted = 0, wary = 0, dodged = 0, contagion = 0, stepped = 0, lookers = 0, homing = 0, panics = 0, fled = 0, hidden = 0, returned = 0, heard = 0, witnessed = 0, corpses = 0, surrendered = 0,
                reported = 0 }

-- ближайший живой полицейский (фракция 8) к точке — указатель или nil
local function nearest_cop(x, z, max)
    local best, bd
    for _, c in E.each("enpc") do
        if not E.dead(c) and mem.read(c + K.entity.side, "u8") == 8 then
            local cx, _, cz = E.pos(c)
            local d = (cx - x) ^ 2 + (cz - z) ^ 2
            if d < max * max and (not bd or d < bd) then best, bd = c, d end
        end
    end
    return best
end
local aimed = {}              -- [id] = сколько секунд под прицелом подряд

local function nav() return bp.navigator end

local function mind(id, p)
    local m = minds[id]
    if not m then
        m = { fear = 0, mode = "calm", t_threat = -100 }
        minds[id] = m
    end
    return m
end

-- ---------------------------------------------------------------- свет
local light_t, daylight = -100, 1
local function day_light()
    if clock - light_t > 5 then
        light_t = clock
        local ok, h, mi = pcall(T.get)
        if ok and h then
            local t = h + (mi or 0) / 60
            if t >= 7 and t <= 19 then daylight = 1
            elseif t > 19 and t < 21 then daylight = 1 - (t - 19) / 2
            elseif t > 5 and t < 7 then daylight = (t - 5) / 2
            else daylight = 0 end
        end
    end
    return daylight
end
local roof, roof_n = {}, 0    -- [клетка 2 м] = { t, c } — есть ли крыша над точкой
local function covered(x, y, z)
    local k = math.floor(x / 200) * 65536 + math.floor(z / 200)
    local r = roof[k]
    if r and clock - r.t < 30 then return r.c end
    if roof_n > 4000 then roof, roof_n = {}, 0 end
    local ok, clear = pcall(pose.los, x, y + EYE, z, x, y + EYE + 2500, z)
    local c = ok and not clear
    if not r then roof_n = roof_n + 1 end
    roof[k] = { t = clock, c = c }
    return c
end
-- освещённость точки 0..1
local function light_at(x, y, z)
    local d = day_light()
    if d >= 1 then return 1 end
    local base = covered(x, y, z) and NIGHT_ROOF or NIGHT_OUT
    return base + (1 - base) * d
end

-- Поле зрения: как у человека — 90° (±45° от того, куда смотрит корпус). Слух — во все стороны (отдельно).
-- Куда смотрит — по скелету (pose.facing: вверх × (левое бедро − правое)); знак этой оси сверяется сам:
-- у идущих NPC «вперёд» должно совпадать с направлением шага (голосование facing_votes).
local FOV_COS = math.cos(math.rad(45))
local facing_votes = 0                -- > 0: ось как есть, < 0: перевёрнута
local fov_on = true

local function facing(p)
    local ok, fx, fz = pcall(pose.facing, E.id(p))
    if not ok or not fx then return nil end
    if facing_votes < 0 then fx, fz = -fx, -fz end
    return fx, fz
end

-- видит ли точку: в поле зрения (wide — уже знает об угрозе и оглядывается: без конуса) + ничего не загораживает
local function sees(p, x, y, z, wide, lit)
    local nx, ny, nz = E.pos(p)
    if not lit then                                           -- темно — видно ближе (lit — вспышка, свет: видно всегда)
        local d2 = (x - nx) ^ 2 + (z - nz) ^ 2
        local r = SIGHT * light_at(x, y, z)
        if d2 > r * r then return false end
    end
    if fov_on and not wide then
        local fx, fz = facing(p)
        if fx then
            local dx, dz = x - nx, z - nz
            local l = math.sqrt(dx * dx + dz * dz)
            if l > 60 and (dx * fx + dz * fz) / l < FOV_COS then return false end   -- вне 90° — не видит
        end
    end
    local ok, clear = pcall(pose.los, nx, ny + EYE, nz, x, y + EYE, z, E.id(p))
    return ok and clear
end

-- сверка оси взгляда: идёт — смотрит туда, куда шагает
local step_from = {}
local function vote_facing(p, id, x, z)
    local s0 = step_from[id]
    if not s0 then step_from[id] = { x = x, z = z }; return end
    local dx, dz = x - s0.x, z - s0.z
    local l = math.sqrt(dx * dx + dz * dz)
    if l < 80 then return end
    step_from[id] = { x = x, z = z }
    if l > 600 then return end                                -- телепорт / пересадка — не в счёт
    local ok, fx, fz = pcall(pose.facing, id)
    if not ok or not fx then return end
    local c = (dx * fx + dz * fz) / l
    if c > 0.7 then facing_votes = math.min(facing_votes + 1, 50)
    elseif c < -0.7 then facing_votes = math.max(facing_votes - 1, -50) end
end
function M.facing_sign() return facing_votes end
-- Видит ли NPC точку: поле зрения 90° (wide — без конуса), темнота, загораживает ли что-то. Для модов (полиция).
function M.sees(p, x, y, z, wide) return sees(p, x, y, z, wide) end

-- сколько секунд нужно, чтобы заметить увиденное в точке (дальше и краем глаза — дольше; насторожён — вдвое быстрее)
local function notice_delay(p, x, z, maxd)
    local nx, _, nz = E.pos(p)
    local dx, dz = x - nx, z - nz
    local d = math.sqrt(dx * dx + dz * dz)
    local far = math.min(1, d / maxd)
    local periph = 0
    local fx, fz = facing(p)
    if fx and d > 60 then
        periph = math.max(0, math.min(1, (1 - (dx * fx + dz * fz) / d) / (1 - FOV_COS)))
    end
    local k = NOTICE_MIN + (NOTICE_MAX - NOTICE_MIN) * math.min(1, far * 0.65 + periph * 0.35 + far * periph * 0.3)
    local m = minds[E.id(p)]
    if m and m.mode ~= "calm" then k = k * 0.5 end
    local _, ny = E.pos(p)
    k = k * (1 + (1 - light_at(x, ny, z)) * 0.8)                -- в темноте — дольше
    return k
end

-- реакция на звук: рефлекс, у каждого свой (по номеру), дальше — чуть дольше
local function hear_delay(p, d)
    local r = (E.id(p) * 0.6180339) % 1
    return HEAR_REACT[1] + (HEAR_REACT[2] - HEAR_REACT[1]) * (0.6 * r + 0.4 * math.min(1, d / HEAR_RADIUS))
end

-- видит это непрерывно delay с — заметил (true один раз); перестал видеть — прогресс забыт
local function noticed(id, key, visible, step, delay)
    local t = noticing[id]
    if not t then t = {}; noticing[id] = t end
    if not visible then t[key] = nil; return false end
    if t[key] == true then return false end
    t[key] = (t[key] or 0) + step / math.max(0.05, delay)
    if t[key] >= 1 then t[key] = true; return true end
    return false
end

local function owns(p)
    if not E.valid(p) or E.dead(p) or not E.is(p, "enpc") then return false end
    if E.in_vehicle(p) then return false end
    local st = N.state(p)
    if not ROUTINE[st] then return false end
    local s = mem.read(p + K.entity.side, "u8")
    if s == 8 then return false end                          -- полиция (фракция 8) — у мода полиции
    if bp.side and bp.side.grudged and bp.side.grudged(p) then return false end   -- личная обида на Сола — боец
    if bp.ai and not bp.ai.can(p, "brain") then return false end   -- ведёт другой модуль (полиция, сценка …)
    local pl = bp.player.ptr()
    if pl and N.has_enemy(p, E.id(pl)) and N.alert(p) == 2 then return false end -- воюет с Солом
    return true
end
M.owns = function(p) return on and owns(p) end

-- напугать: страх, где угроза
local function scare(p, amount, x, y, z)
    local id = E.id(p)
    local m = mind(id, p)
    m.brave = m.brave or bravery(p)
    amount = amount * (1.35 - 0.7 * m.brave)          -- трус — сильнее, смелый — слабее
    amount = amount * (1 + 0.3 * (1 - day_light()))   -- в темноте страшнее
    if m.fear < FLEE_FEAR and m.fear + amount >= FLEE_FEAR then
        stats.panics = stats.panics + 1
        if not screamed_t[id] or clock - screamed_t[id] > 5 then  -- запаниковал — вскрикнул
            screamed_t[id] = clock
            local sx, sy, sz = E.pos(p)
            screams[#screams + 1] = { id = id, x = sx, y = sy, z = sz }
        end
    end
    if m.mode == "surrender" and amount >= 0.45 then m.mode = "calm" end   -- выстрел/попадание — сдача кончилась, бежать
    m.fear = math.min(1, m.fear + amount)
    m.tx, m.ty, m.tz, m.t_threat = x, y, z, clock
    if not m.home and not m.no_home then
        local st = N.state(p)
        if PANIC_STATES[st] then
            m.no_home = true                                  -- уже в панике — места не знаем: потом просто прохожий
        else
            local hx, hy, hz = E.pos(p)
            m.home = { x = hx, y = hy, z = hz, state = st }
        end
    end
end

-- испугаться через delay с (заметил / среагировал не мгновенно); after(p, id) — после испуга
local function react(p, delay, amount, x, y, z, after)
    pending[#pending + 1] = { t = clock + delay, id = E.id(p), sid = E.sid(p), amount = amount, x = x, y = y, z = z,
        after = after }
end

-- точка бегства: далеко от угрозы, лучше — вне её видимости; путь по сетке
local function flee(p, m, walk)
    local x, y, z = E.pos(p)
    local w = wounded[E.sid(p) or -1]
    local limp = w and clock - w < WOUND_TIME             -- ранен в ногу — бегом не может
    local ax, az = x - m.tx, z - m.tz
    local al = math.sqrt(ax * ax + az * az)
    if al < 1 then ax, az, al = 1, 0, 1 end
    ax, az = ax / al, az / al
    local cand = {}
    for k = 0, 15 do
        local a = k * math.pi / 8
        local dx, dz = math.cos(a), math.sin(a)
        local away = dx * ax + dz * az
        if away > -0.2 then                                   -- не к угрозе
            for _, dist0 in ipairs(FLEE_DISTS) do
                local dist = dist0 * (1.25 - 0.5 * (m.brave or 0.5))   -- трус — дальше, смелый — ближе
                if walk then dist = dist * WARY_SCALE end      -- отходит — недалеко
                local cx, cz = x + dx * dist, z + dz * dist
                local ok, clear = pcall(pose.los, m.tx, m.ty + EYE, m.tz, cx, y + 100, cz)
                local hidden = ok and not clear
                local road = bp.roads and bp.roads.is_road(cx, cz)        -- прятаться на проезжей части — нет
                cand[#cand + 1] = { cx, cz, (hidden and 2 or 0) + away + dist / 2500 - (road and 3 or 0) }
            end
        end
    end
    table.sort(cand, function(a, b) return a[3] > b[3] end)
    nav().manage(p, FLEE_REPLAN + 1, "brain")
    local h = m.goal_hint
    if h and clock - h.t < 3 then                             -- напарник бежит туда — рядом с ним
        m.goal_hint = nil
        local side = (E.id(p) % 2 == 0) and 1 or -1
        if nav().go(p, h.x + side * 120, y, h.z + side * 80, not walk and not limp) then
            m.goal = { x = h.x, z = h.z, hidden = h.hidden }
            trace_log("#%d бежит за напарником", E.id(p))
            return true
        end
    end
    for i = 1, math.min(14, #cand) do
        if nav().go(p, cand[i][1], y, cand[i][2], not walk and not limp) then
            m.goal = { x = cand[i][1], z = cand[i][2], hidden = cand[i][3] >= 2 }
            trace_log("#%d %s %s, %.0f м от себя%s", E.id(p), walk and "отходит" or (limp and "ковыляет" or "бежит"), m.goal.hidden and "в укрытие" or "прочь",
                math.sqrt((cand[i][1] - x) ^ 2 + (cand[i][2] - z) ^ 2) / 100, m.goal.hidden and " (угроза не видит)" or "")
            return true
        end
    end
    return false
end

-- насторожиться: остановиться и смотреть на угрозу. Угроза — Сол: «разговор с игроком» (17) — игра сама
-- поворачивает к нему и держит на месте; иначе — шаг в сторону угрозы (повернуться). Сидящий — остаётся сидеть.
local function start_alert(p, m, px, pz)
    local id = E.id(p)
    m.mode = "alert"; m.t_mode = clock; m.t_talk = nil
    stats.alerted = stats.alerted + 1
    local x, y, z = E.pos(p)
    if RETURN_STATES[N.state(p)] then
        m.seated = true
        trace_log("#%d насторожился (сидит, смотрит)", id)
        return
    end
    m.seated = nil
    if px and (m.tx - px) ^ 2 + (m.tz - pz) ^ 2 < 500 * 500 then
        m.talking = true
        N.talk(p, true); m.t_talk = clock
        trace_log("#%d насторожился — смотрит на Сола", id)
    else
        local dx, dz = m.tx - x, m.tz - z
        local l = math.max(1, math.sqrt(dx * dx + dz * dz))
        nav().manage(p, 3, "brain")
        nav().go(p, x + dx / l * 60, y, z + dz / l * 60, false)
        trace_log("#%d насторожился — повернулся к угрозе", id)
    end
end

-- напарник (идут вместе) — тот же человек ещё рядом и наш
local function partner_of(id)
    local pid = partner[id]
    if not pid then return nil end
    local q = E.get(pid)
    if not q or not owns(q) or partner[pid] ~= id then partner[id] = nil; return nil end
    return q, pid
end

-- лидер побежал — напарник за ним (к тому же укрытию); насторожился — и напарник насторожится
local function tell_partner(id, m, what)
    local q, pid = partner_of(id)
    if not q then return end
    local pm = minds[pid]
    if pm and (pm.mode == "flee" or pm.mode == "hide" or pm.mode == "surrender") then return end
    if what == "flee" then
        scare(q, math.max(0, FLEE_FEAR + 0.05 - (pm and pm.fear or 0)) / (1.35 - 0.7 * bravery(q)), m.tx, m.ty, m.tz)
        pm = minds[pid]
        if m.goal then pm.goal_hint = { x = m.goal.x, z = m.goal.z, hidden = m.goal.hidden, t = clock } end
        stats.followed = stats.followed + 1
    elseif what == "alert" and (not pm or pm.mode == "calm") then
        scare(q, 0.25, m.tx, m.ty, m.tz)
    end
end

-- снять «разговор» насторожённости (если состояние уже сменили — N.talk только забудет его)
local function end_alert(p, m)
    if m and m.talking then
        m.talking = nil
        pcall(N.talk, p, false)
    end
end

-- забыть NPC: если он в состоянии паники — вернуть прохожим (иначе «испуг» игры гоняет его по прямой бесконечно)
local function release(p, id)
    end_alert(p, minds[id])
    if bp.ai and p then bp.ai.release(p, "brain") end
    if bp.look and p then bp.look.stop(p) end
    minds[id] = nil
    if p and E.valid(p) and E.is(p, "enpc") and E.is_unit(p) and not E.dead(p) and PANIC_STATES[N.state(p)] then
        bp.game.t_walkunit.prgClear(p, 0)
        E.set_state(p, N.STATE.passer)
    end
end

-- своё место из памяти (тот же человек — по SID)
local function home_of(p, id)
    local h = homes[id]
    if h and h.sid == E.sid(p) then return h end
    homes[id] = nil
    return nil
end

local function calm_down(p, m)
    -- вернуться к своим делам: к прежнему занятию — шагом на своё место, иначе — просто прохожий
    local home = home_of(p, E.id(p)) or m.home
    end_alert(p, m)
    m.mode = "return"
    if home and RETURN_STATES[home.state] then
        nav().manage(p, 30, "brain")
        if nav().go(p, home.x, home.y, home.z, false) then return end
    end
    release(p, E.id(p))
    stats.returned = stats.returned + 1
    trace_log("#%d успокоился — снова прохожий", E.id(p))
end

-- ---------------------------------------------------------------- восприятие: события
-- громкость выстрела по названию оружия в руках (1 — пистолет)
local loud_cache = {}
local function shot_loudness()
    local okw, sid = pcall(bp.player.weapon_sid)
    if not okw or not sid or sid <= 0 then return 1 end
    if loud_cache[sid] then return loud_cache[sid] end
    local okn, name = pcall(E.sid_name, sid)
    name = okn and name or ""
    local k = 1
    if name:find("лушит") or name:find("ilenc") or name:find("ILENC") then k = 0.3
    elseif name:find("робов") or name:find("hotgun") then k = 1.25
    elseif name:find("втомат") or name:find("интовк") or name:find("улем") or name:find("AK") or name:find("M16") then k = 1.2 end
    loud_cache[sid] = k
    return k
end

-- слышно ли звук: громкость loud — во сколько раз дальше обычного; стены глушат. -> слышно, «расстояние для уха»
local function hears(p, sx, sy, sz, radius, loud)
    local x, y, z = E.pos(p)
    local d = math.sqrt((x - sx) ^ 2 + (z - sz) ^ 2)
    if d > radius * loud * 1.0 then return false end
    local ok, clear = pcall(pose.los, sx, sy + EYE, sz, x, y + EYE, z, E.id(p))
    local eff = (ok and not clear) and d * WALL_MUFFLE or d
    if eff > radius * loud then return false end
    return true, eff / loud
end

events.on("player_shot", function(ev)
    if not on then return end
    local pl = bp.player.ptr()
    if not pl then return end
    local sx, sy, sz = E.pos(pl)
    for _, p in E.each("enpc") do
        if owns(p) then
            local x, y, z = E.pos(p)
            local d = math.sqrt((x - sx) ^ 2 + (z - sz) ^ 2)
            local loud = shot_loudness()
            if d < HEAR_RADIUS * loud or d < SEE_SHOT_RADIUS then
                local see = d < SEE_SHOT_RADIUS and sees(p, sx, sy, sz, false, true)   -- вспышку видно и ночью
                local hear, eff = hears(p, sx, sy, sz, HEAR_RADIUS, loud)
                if see or hear then stats.heard = stats.heard + 1 end
                if hear then                                                     -- услышал — вздрогнул
                    react(p, hear_delay(p, eff), eff < HEAR_RADIUS / 2 and 0.45 or 0.25, sx, sy, sz)   -- далеко — насторожиться
                end
                if see then                                                      -- увидел, кто стрелял, — позже
                    react(p, notice_delay(p, sx, sz, SEE_SHOT_RADIUS), hear and 0.35 or 0.8, sx, sy, sz,
                        function(q, qid)
                            remembers[E.sid(q) or -1] = clock
                            if minds[qid] then minds[qid].report = clock end   -- видел стрельбу — позвонит
                        end)
                end
            end
        end
    end
end)

-- перестрелка NPC (ядро: "npc_shot") — мирные слышат и видят так же, но стрелок — не Сол: без «помнит Сола»
local npc_heard = {}          -- [id мирного] = когда последний раз реагировал на чужой выстрел (очередь — одна реакция)
events.on("npc_shot", function(ev)
    if not on then return end
    local sx, sy, sz = ev.x, ev.y - 140, ev.z                 -- точка вылета пули — на уровне глаз; стрелок ниже
    for _, p in E.each("enpc") do
        if owns(p) and E.id(p) ~= ev.shooter then
            local id = E.id(p)
            if not npc_heard[id] or clock - npc_heard[id] > 1.5 then
                local x, y, z = E.pos(p)
                local d = math.sqrt((x - sx) ^ 2 + (z - sz) ^ 2)
                if d < HEAR_RADIUS * 1.2 then
                    local see = d < SEE_SHOT_RADIUS and sees(p, sx, sy, sz, false, true)
                    local hear, eff = hears(p, sx, sy, sz, HEAR_RADIUS, 1.1)
                    if see or hear then
                        npc_heard[id] = clock
                        stats.heard = stats.heard + 1
                        if hear then react(p, hear_delay(p, eff), eff < HEAR_RADIUS / 2 and 0.45 or 0.25, sx, sy, sz) end
                        if see then react(p, notice_delay(p, sx, sz, SEE_SHOT_RADIUS), hear and 0.35 or 0.8, sx, sy, sz) end
                    end
                end
            end
        end
    end
end)

events.on("hit", function(ev)
    if not on then return end
    local victim = E.get(ev.victim)
    local shooter = E.get(ev.shooter)
    local sx, sy, sz
    if shooter and E.valid(shooter) then sx, sy, sz = E.pos(shooter) end
    if victim and not ev.killed and E.valid(victim) and E.is(victim, "enpc") then
        local vid = E.id(victim)
        if not screamed_t[vid] or clock - screamed_t[vid] > 3 then
            screamed_t[vid] = clock
            local qx, qy, qz = E.pos(victim)
            screams[#screams + 1] = { id = vid, x = qx, y = qy, z = qz }
        end
    end
    if victim and not ev.killed and (ev.part == 0 or ev.part == 1) and E.valid(victim) and E.is(victim, "enpc") then
        wounded[E.sid(victim) or -1] = clock
        stats.limping = stats.limping + 1
        trace_log("#%d ранен в ногу — хромает", ev.victim)
    end
    if victim and owns(victim) and sx then
        scare(victim, 1, sx, sy, sz)
        if ev.by_player then remembers[E.sid(victim) or -1] = clock end
    end
    if not victim or not sx then return end
    local vx, vy, vz = E.pos(victim)
    for _, p in E.each("enpc") do
        if p ~= victim and owns(p) then
            local x, _, z = E.pos(p)
            if (x - vx) ^ 2 + (z - vz) ^ 2 < WITNESS_RADIUS * WITNESS_RADIUS and sees(p, vx, vy, vz) then
                stats.witnessed = stats.witnessed + 1
                local by_player = ev.by_player
                react(p, notice_delay(p, vx, vz, WITNESS_RADIUS), ev.killed and 0.95 or 0.7, sx, sy, sz, function(q, qid)
                    if by_player and minds[qid] then
                        minds[qid].report = clock                   -- видел, как Сол стрелял в человека
                        remembers[E.sid(q) or -1] = clock
                    end
                end)
            end
        end
    end
end)

-- ---------------------------------------------------------------- думать
events.on("frame", function(dt)
    dt = dt or 0
    clock = clock + dt
    if not on or not pose or not pose.los or not nav() then return end
    acc = acc + dt
    if acc < TICK then return end
    local step = acc
    acc = 0
    local pl = bp.player.ptr()
    if not pl then return end
    local px, py, pz = E.pos(pl)
    -- отложенные реакции: пришло время — испугаться (если это всё ещё тот же человек и он наш)
    for i = #pending, 1, -1 do
        local r = pending[i]
        if clock >= r.t then
            table.remove(pending, i)
            local q = E.get(r.id)
            if q and owns(q) and E.sid(q) == r.sid then
                scare(q, r.amount, r.x, r.y, r.z)
                if r.after then r.after(q, r.id) end
            end
        end
    end
    local okg, gsid = pcall(bp.player.weapon_sid)
    local gun_out = okg and gsid and gsid > 0
    -- скорость Сола (для шагов за спиной)
    if sol_last then
        sol_speed = math.sqrt((px - sol_last.x) ^ 2 + (pz - sol_last.z) ^ 2) / math.max(0.05, step)
        if sol_speed > 3000 then sol_speed = 0 end                -- телепорт / машина
    end
    sol_last = { x = px, z = pz }
    -- крики: слышащие настораживаются (смотрят туда, откуда крик)
    if #screams > 0 then
        local list = screams
        screams = {}
        for _, sc in ipairs(list) do
            stats.screams = stats.screams + 1
            for _, q in E.each("enpc") do
                if E.id(q) ~= sc.id and owns(q) then
                    local hq, eff = hears(q, sc.x, sc.y, sc.z, SCREAM_RADIUS, 1)
                    if hq then react(q, hear_delay(q, eff) + 0.2, eff < SCREAM_RADIUS / 2 and 0.3 or 0.22, sc.x, sc.y, sc.z) end
                end
            end
        end
    end
    -- трупы рядом с Солом (для «увидел труп»)
    local dead = {}
    for _, p in E.each("enpc") do
        if E.dead(p) then
            local x, y, z = E.pos(p)
            if (x - px) ^ 2 + (z - pz) ^ 2 < RANGE * RANGE then dead[#dead + 1] = { id = E.id(p), x = x, y = y, z = z } end
        end
    end
    -- на кого целится Сол с оружием в руках
    local target_id
    do
        local okw, wsid = pcall(bp.player.weapon_sid)
        local t = okw and wsid and wsid > 0 and bp.player.aim_target() or nil
        if t and E.valid(t) and owns(t) then
            local okd, d = pcall(E.distance, t, pl)
            if okd and d < AIM_RADIUS then target_id = E.id(t) end
        end
    end
    for id in pairs(aimed) do if id ~= target_id then aimed[id] = nil end end
    if target_id then aimed[target_id] = (aimed[target_id] or 0) + step end
    -- быстрые машины (для уклонения)
    local fast_cars = {}
    if bp.car and bp.car.velocity then
        for _, c in E.each("ecar") do
            local okv, vx, vy, vz = pcall(bp.car.velocity, c)
            if okv and vx and vx * vx + vz * vz > DODGE_SPEED * DODGE_SPEED then
                local cx, cy, cz = E.pos(c)
                fast_cars[#fast_cars + 1] = { x = cx, y = cy, z = cz, vx = vx, vz = vz }
            end
        end
    end
    -- кто сейчас бежит в панике (для заразной паники)
    local fleeing = {}
    for fid, fm in pairs(minds) do
        if fm.mode == "flee" and fm.fx then
            fleeing[#fleeing + 1] = { id = fid, x = fm.fx, y = fm.fy, z = fm.fz, tx = fm.tx, ty = fm.ty, tz = fm.tz }
        end
    end
    local seen = {}
    for _, p in E.each("enpc") do
        local ok, d = pcall(E.distance, p, pl)
        if ok and d < RANGE and owns(p) then
            local id = E.id(p)
            seen[id] = true
            local x, y, z = E.pos(p)
            vote_facing(p, id, x, z)
            -- оружие у Сола в руках на виду — насторожиться (если спокоен)
            if not minds[id] and gun_out and (x - px) ^ 2 + (z - pz) ^ 2 < GUN_SEEN * GUN_SEEN then
                if noticed(id, "gun", sees(p, px, py, pz), step, notice_delay(p, px, pz, GUN_SEEN) * 1.5) then
                    stats.gun_seen = stats.gun_seen + 1
                    trace_log("#%d заметил оружие у Сола", id)
                    scare(p, 0.25, px, py, pz)
                end
            elseif noticing[id] and noticing[id].gun and not gun_out then
                noticing[id].gun = nil                            -- убрал оружие — снова «заметит» в следующий раз
            end
            -- толчок: Сол бегом налетел — отшатнуться назад, насторожиться
            if sol_speed > BUMP_SPEED and not E.in_vehicle(pl) and (x - px) ^ 2 + (z - pz) ^ 2 < BUMP_DIST * BUMP_DIST
                and (not bumped_t[id] or clock - bumped_t[id] > 3)
                and (not minds[id] or minds[id].mode == "calm" or minds[id].mode == "alert") then
                bumped_t[id] = clock
                stats.bumped = stats.bumped + 1
                local ax, az = x - px, z - pz
                local l = math.max(1, math.sqrt(ax * ax + az * az))
                if not RETURN_STATES[N.state(p)] then
                    bp.game.t_walkunit.prgClear(p, 0)
                    nav().manage(p, 1.5, "brain")
                    nav().go(p, x + ax / l * 110, y, z + az / l * 110, false)
                end
                scare(p, 0.22, px, py, pz)
                if bp.look then bp.look.at(p, px, py, pz) end
                trace_log("#%d: Сол толкнул — отшатнулся", id)
            end
            -- шаги Сола за спиной: не видит, но слышит — оглянуться (помнит, что Сол опасен, — испугаться)
            if not minds[id] and sol_speed > 80 and bp.player.ptr() and not E.in_vehicle(pl) then
                local r = sol_speed > 300 and STEP_RUN or STEP_WALK
                local d2 = (x - px) ^ 2 + (z - pz) ^ 2
                if d2 < r * r and (not glance[id] or clock > glance[id] + 3) and not sees(p, px, py, pz) then
                    glance[id] = clock + 2
                    stats.glances = stats.glances + 1
                    if bp.look then bp.look.at(p, px, py, pz) end
                    local rem = remembers[E.sid(p) or -1]
                    if rem and clock - rem < MEMORY_TIME then react(p, 0.3, 0.3, px, py, pz) end
                end
            end
            if glance[id] and clock > glance[id] then
                glance[id] = nil
                if bp.look and not minds[id] then bp.look.stop(p) end
            end
            -- пары: идут рядом в ту же сторону — запомнить скорость для сверки
            local lp = lastpos[id]
            local vx, vz = 0, 0
            if lp then vx, vz = (x - lp.x) / math.max(0.05, step), (z - lp.z) / math.max(0.05, step) end
            lastpos[id] = { x = x, z = z, vx = vx, vz = vz, free = not minds[id] }
            -- увидел труп
            if #dead > 0 then
                local cs = corpses_seen[id] or {}
                corpses_seen[id] = cs
                for _, c in ipairs(dead) do
                    if not cs[c.id] and noticed(id, "c" .. c.id,
                        (c.x - x) ^ 2 + (c.z - z) ^ 2 < CORPSE_RADIUS * CORPSE_RADIUS and sees(p, c.x, c.y - EYE + 30, c.z),
                        step, notice_delay(p, c.x, c.z, CORPSE_RADIUS)) then
                        cs[c.id] = true
                        last_corpse[id] = { x = c.x, y = c.y, z = c.z }
                        stats.corpses = stats.corpses + 1
                        scare(p, 0.6, c.x, c.y, c.z)
                    end
                end
            end
            -- под прицелом дольше AIM_TIME — замереть (если ещё не бежит)
            if aimed[id] and aimed[id] >= math.max(AIM_TIME, notice_delay(p, px, pz, AIM_RADIUS))
                and (minds[id] and minds[id].mode == "surrender" or sees(p, px, py, pz)) then
                local mm = minds[id]
                if not mm or (mm.mode ~= "flee" and mm.mode ~= "surrender") then
                    scare(p, 0.5, px, py, pz)
                    mm = minds[id]
                    mm.mode = "surrender"; mm.t_aim = clock
                    stats.surrendered = stats.surrendered + 1
                    bp.game.t_walkunit.prgClear(p, 0)
                    E.set_state(p, 41)
                end
            end
            -- напуган игрой (испуг / «спрятаться»), а мозг его не ведёт — подхватить: угроза там, где Сол
            if not minds[id] and (N.state(p) == N.STATE.afraid or N.state(p) == N.STATE.hide) then
                scare(p, 0.7, px, py, pz)
                trace_log("#%d напуган игрой (состояние %d) — веду", id, N.state(p))
            end
            -- машина летит прямо на него — отпрыгнуть в сторону от её линии
            if #fast_cars > 0 and (not dodged_t[id] or clock - dodged_t[id] > 2) then
                for _, c in ipairs(fast_cars) do
                    local sp = math.sqrt(c.vx * c.vx + c.vz * c.vz)
                    local fx, fz = c.vx / sp, c.vz / sp
                    local rx, rz = x - c.x, z - c.z
                    local lon = rx * fx + rz * fz                     -- впереди машины на столько
                    local lat = rx * (-fz) + rz * fx                  -- сбоку от её линии
                    if lon > 0 and lon / sp < DODGE_TTC and math.abs(lat) < DODGE_LANE then
                        dodged_t[id] = clock
                        local side = lat >= 0 and 1 or -1             -- в ту сторону, где он уже есть
                        nav().manage(p, 2, "brain")
                        if nav().go(p, x + (-fz) * side * DODGE_STEP, y, z + fx * side * DODGE_STEP, true) then
                            stats.dodged = stats.dodged + 1
                            trace_log("#%d отпрыгнул от машины (%.0f км/ч, до удара %.1f с)", id, sp * 0.036, lon / sp)
                        end
                        scare(p, 0.3, c.x, c.y, c.z)
                        break
                    end
                end
            end
            -- паника заразна: рядом бежит в ужасе (и видно) — испугаться самому
            if not minds[id] or minds[id].mode == "calm" or minds[id].mode == "alert" then
                for _, f in ipairs(fleeing) do
                    if f.id ~= id and noticed(id, "f" .. f.id, (f.x - x) ^ 2 + (f.z - z) ^ 2 < CONTAGION_DIST * CONTAGION_DIST
                        and sees(p, f.x, f.y, f.z), step, notice_delay(p, f.x, f.z, CONTAGION_DIST)) then
                        local mm = minds[id]
                        if not mm or clock - (mm.t_contagion or -100) > 3 then
                            scare(p, CONTAGION_FEAR, f.tx, f.ty, f.tz)
                            minds[id].t_contagion = clock
                            stats.contagion = stats.contagion + 1
                        end
                        noticing[id]["f" .. f.id] = 0                -- бежит дальше на виду — снова «заметит» через время
                        break
                    end
                end
            end
            -- Сол вплотную / помнит, что Сол опасен — отойти от него
            if not minds[id] and N.state(p) == N.STATE.passer then   -- сидящие и занятые делом — не вскакивают
                local dpl = math.sqrt((x - px) ^ 2 + (z - pz) ^ 2)
                local afraid_of_sol = remembers[E.sid(p) or -1] and clock - remembers[E.sid(p) or -1] < MEMORY_TIME
                local space = SPACE_DIST * (2 - day_light())       -- ночью незнакомец вплотную — неуютнее
                if dpl < space or (afraid_of_sol and dpl < MEMORY_DIST) then
                    close_t[id] = close_t[id] or clock
                    if clock - close_t[id] > (afraid_of_sol and 0.3 or SPACE_TIME) then
                        close_t[id] = clock + 4                    -- не чаще раза в ~5 с
                        local ax, az = x - px, z - pz
                        local l = math.max(1, math.sqrt(ax * ax + az * az))
                        local step = afraid_of_sol and SPACE_STEP * 2.5 or SPACE_STEP
                        nav().manage(p, 4, "brain")
                        if nav().go(p, x + ax / l * step, y, z + az / l * step, afraid_of_sol) then
                            stats.stepped = stats.stepped + 1
                            if afraid_of_sol then trace_log("#%d помнит Сола — сторонится", id) end
                        end
                    end
                else
                    close_t[id] = nil
                end
            end
            -- свои места: сидит за занятием на опоре — запомнить; сидит не там — домой
            local st = N.state(p)
            if not minds[id] and RETURN_STATES[st] then
                local okc, h, support = pcall(pose.sit_check, id)
                local on_seat = okc and h and h < 60 and support and support < 35
                local home = home_of(p, id)
                if on_seat and (not home or (home.x - x) ^ 2 + (home.z - z) ^ 2 < HOME_NEAR * HOME_NEAR) then
                    if not home then trace_log("#%d запомнил своё место (состояние %d)", id, st) end
                    homes[id] = { sid = E.sid(p), x = x, y = y, z = z, state = st, tries = 0 }
                elseif home and (home.x - x) ^ 2 + (home.z - z) ^ 2 > HOME_NEAR * HOME_NEAR
                    and (home.x - x) ^ 2 + (home.z - z) ^ 2 < HOME_MAX * HOME_MAX then
                    -- сидит/занят не на своём месте — встать и идти домой
                    minds[id] = { fear = 0, mode = "return", t_threat = -100, home = home }
                    bp.game.t_walkunit.prgClear(p, 0)
                    E.set_state(p, N.STATE.passer)
                    nav().manage(p, 30, "brain")
                    home.tries = (home.tries or 0) + 1
                    if home.tries > 3 then homes[id] = nil; minds[id] = nil
                        trace_log("#%d не может дойти до своего места — забыл его", id)
                    elseif nav().go(p, home.x, home.y, home.z, false) then
                        stats.homing = stats.homing + 1
                        trace_log("#%d сел не на своё место — идёт к своей лавочке (%.0f м)", id,
                            math.sqrt((home.x - x) ^ 2 + (home.z - z) ^ 2) / 100)
                    end
                end
            elseif not minds[id] and st == N.STATE.passer then
                -- стал прохожим (подняли с «воздуха», испуг прошёл), а место своё знает — домой
                local home = home_of(p, id)
                if home and (home.x - x) ^ 2 + (home.z - z) ^ 2 > HOME_NEAR * HOME_NEAR
                    and (home.x - x) ^ 2 + (home.z - z) ^ 2 < HOME_MAX * HOME_MAX then
                    minds[id] = { fear = 0, mode = "return", t_threat = -100, home = home }
                    nav().manage(p, 30, "brain")
                    home.tries = (home.tries or 0) + 1
                    if home.tries > 3 then homes[id] = nil; minds[id] = nil
                        trace_log("#%d не может дойти до своего места — забыл его", id)
                    elseif nav().go(p, home.x, home.y, home.z, false) then
                        stats.homing = stats.homing + 1
                        trace_log("#%d идёт обратно к своему месту (%.0f м)", id, math.sqrt((home.x - x) ^ 2 + (home.z - z) ^ 2) / 100)
                    end
                end
            end
            local m = minds[id]
            if m then
                -- страх проходит, если тихо
                if clock - m.t_threat > 3 then m.fear = math.max(0, m.fear - FEAR_DECAY * step) end
                local dthreat = math.sqrt((x - m.tx) ^ 2 + (z - m.tz) ^ 2)
                if m.talking and m.mode ~= "alert" then end_alert(p, m) end
                -- взгляд: голова — к угрозе (к Солу — где он сейчас), зевака — к телу; бежит — смотрит вперёд
                if bp.look then
                    local md = m.mode
                    if md == "alert" or md == "wary" or md == "hide" or md == "surrender" then
                        if m.talking or md == "surrender" then bp.look.at(p, px, py, pz)
                        else bp.look.at(p, m.tx, m.ty, m.tz) end
                    elseif md == "look" and last_corpse[id] then
                        local c = last_corpse[id]
                        bp.look.at(p, c.x, c.y, c.z)
                    else
                        bp.look.stop(p)
                    end
                end
                if m.mode ~= "flee" and m.mode ~= "hide" and m.mode ~= "call" and m.fear >= FLEE_FEAR and dthreat < 3000 then
                    end_alert(p, m)
                    if N.state(p) ~= N.STATE.afraid then E.set_state(p, N.STATE.afraid) end   -- игра не перебивает путь
                    if flee(p, m) then m.mode = "flee"; m.t_mode = clock; m.ax, m.az, m.at = x, z, clock; stats.fled = stats.fled + 1
                        tell_partner(id, m, "flee")
                    elseif not m.no_path_logged then m.no_path_logged = true; trace_log("#%d: путь бегства не найден", id) end
                elseif (m.mode == "calm" or m.mode == "alert") and m.fear >= WARY_FEAR and dthreat < 3000 then
                    -- страшновато: отойти шагом подальше (дойдёт — обернётся и снова посмотрит)
                    end_alert(p, m)
                    if RETURN_STATES[N.state(p)] or N.state(p) == N.STATE.plr_talk then
                        bp.game.t_walkunit.prgClear(p, 0)
                        E.set_state(p, N.STATE.passer)
                    end
                    if flee(p, m, true) then
                        m.mode = "wary"; m.t_mode = clock; m.ax, m.az, m.at = x, z, clock; m.seated = nil
                        stats.wary = stats.wary + 1
                    elseif m.mode == "calm" then
                        start_alert(p, m, px, pz)
                    end
                elseif m.mode == "calm" and m.fear >= ALERT_FEAR and dthreat < 4500 then
                    start_alert(p, m, px, pz)
                    tell_partner(id, m, "alert")
                elseif m.mode == "alert" then
                    nav().manage(p, 2, "brain")
                    if m.talking and clock - (m.t_talk or 0) > 3 then N.talk(p, true); m.t_talk = clock end
                    -- насторожённый видит Сола с оружием в руках — страшнее
                    local okw, wsid = pcall(bp.player.weapon_sid)
                    if okw and wsid and wsid > 0 and (x - px) ^ 2 + (z - pz) ^ 2 < 2000 * 2000 and sees(p, px, py, pz) then
                        scare(p, 0.06 * step / TICK, px, py, pz)
                    end
                    if m.fear < CALM_FEAR and clock - m.t_threat > ALERT_QUIET then
                        trace_log("#%d ничего не случилось — к своим делам", id)
                        if m.seated then
                            if bp.look then bp.look.stop(p) end
                            minds[id] = nil; stats.returned = stats.returned + 1
                        else
                            calm_down(p, m)
                        end
                    end
                elseif m.mode == "wary" then
                    nav().manage(p, 2, "brain")
                    local cmd = nav().walk_cmd(p)
                    local moved = (x - m.ax) ^ 2 + (z - m.az) ^ 2 > 40 * 40
                    if moved then m.ax, m.az, m.at = x, z, clock end
                    if (cmd ~= K.move.walk and cmd ~= K.move.run) or clock - m.at > FLEE_STUCK * 2 then
                        start_alert(p, m, px, pz)                 -- отошёл — обернуться и посмотреть
                    end
                elseif m.mode == "flee" then
                    nav().manage(p, 2, "brain")
                    m.fx, m.fy, m.fz = x, y, z
                    local cmd = nav().walk_cmd(p)
                    local moved = (x - m.ax) ^ 2 + (z - m.az) ^ 2 > 40 * 40
                    if moved then m.ax, m.az, m.at = x, z, clock end
                    local arrived = cmd ~= K.move.run and cmd ~= K.move.walk
                    local threat_sees = dthreat < 1500 and sees(p, m.tx, m.ty, m.tz, true)
                    if (not moved and clock - m.at > FLEE_STUCK) or (clock - m.t_mode > FLEE_REPLAN and threat_sees) then
                        if flee(p, m) then m.t_mode = clock; m.ax, m.az, m.at = x, z, clock end
                    elseif arrived and bp.roads and bp.roads.is_road(x, z) then
                        -- добежал, а это дорога — на тротуар, там прятаться
                        local ox, oz = bp.roads.off_road(x, z, 1500)
                        if ox and nav().go(p, ox, y, oz, true) then m.ax, m.az, m.at = x, z, clock end
                    elseif arrived then
                        m.mode = "hide"                       -- добежал: присесть, где не видно
                        m.t_hide = clock
                        stats.hidden = stats.hidden + 1
                        trace_log("#%d добежал — прячется", id)
                        bp.game.t_walkunit.prgClear(p, 0)
                        E.set_state(p, N.STATE.hide)
                    end
                elseif m.mode == "surrender" then
                    nav().manage(p, 2, "brain")
                    if aimed[id] then
                        m.t_aim = clock; m.t_threat = clock
                        if N.state(p) ~= 41 then bp.game.t_walkunit.prgClear(p, 0); E.set_state(p, 41) end
                    elseif clock - m.t_aim > AIM_RELEASE then
                        m.fear = math.max(m.fear, 0.8)        -- отвели прицел — бежать (в следующий тик)
                        m.tx, m.ty, m.tz = px, py, pz
                        m.mode = "calm"
                    end
                elseif m.mode == "report" then
                    nav().manage(p, 2, "brain")
                    local cop = m.cop
                    if not cop or not E.valid(cop) or E.dead(cop) or clock - m.report > REPORT_WINDOW then
                        m.report, m.cop, m.mode = nil, nil, "hide"
                    else
                        local cx, cy, cz = E.pos(cop)
                        if (cx - x) ^ 2 + (cz - z) ^ 2 < REPORT_DIST * REPORT_DIST then
                            events.emit("crime", { kind = "report", witnessed = true, pos = cop })
                            stats.reported = stats.reported + 1
                            log.info(("[brain] свидетель #%d сообщил полицейскому #%d"):format(id, E.id(cop)))
                            m.report, m.cop, m.mode = nil, nil, "hide"
                        elseif not m.next_go or clock >= m.next_go then
                            m.next_go = clock + 2
                            nav().go(p, cx, cy, cz, true)
                        end
                    end
                elseif m.mode == "call" then
                    nav().manage(p, 2, "brain")
                    if m.fear >= FLEE_FEAR and dthreat < 1500 and sees(p, m.tx, m.ty, m.tz, true) then
                        m.mode = "calm"                           -- угроза рядом — бросил звонок, бежать
                        trace_log("#%d бросил звонок — угроза рядом", id)
                    elseif clock - m.t_call >= m.call_for then
                        m.called = true; m.report = nil; m.mode = "hide"
                        stats.called = stats.called + 1
                        events.emit("police_call", { id = id, x = m.tx, y = m.ty, z = m.tz, witnessed = true })
                        trace_log("#%d дозвонился до полиции", id)
                    end
                elseif m.mode == "hide" then
                    nav().manage(p, 2, "brain")
                    -- угроза — Сол, он рядом и видит прячущегося (на высоте присевшего) — укрытие плохое
                    if (m.tx - px) ^ 2 + (m.tz - pz) ^ 2 < 800 * 800 and dthreat < 2500 then
                        local okv, vis = pcall(pose.los, px, py + EYE, pz, x, y + 90, z, E.id(p))
                        if okv and vis then
                            m.exposed = (m.exposed or 0) + step
                            if m.exposed > EXPOSED_TIME and clock - (m.t_hide or 0) > 2 then
                                m.exposed = 0
                                m.tx, m.ty, m.tz = px, py, pz
                                m.fear = math.max(m.fear, FLEE_FEAR + 0.05)
                                m.mode = "calm"                   -- следующий тик — бегство в новое укрытие
                                stats.recover = stats.recover + 1
                                trace_log("#%d: укрытие видно — перебегает", id)
                            end
                        else
                            m.exposed = 0
                        end
                    end
                    if m.report and clock - m.report < REPORT_WINDOW and not (dthreat < 1500 and sees(p, m.tx, m.ty, m.tz, true)) then
                        local cop = nearest_cop(x, z, REPORT_RADIUS)
                        if cop then
                            m.cop = cop; m.mode = "report"; m.next_go = nil
                            E.set_state(p, N.STATE.afraid)        -- «спрятаться» перебивал бы путь своим
                        elseif not m.called and clock - (m.t_hide or 0) > 2 then
                            -- полицейского рядом нет — позвонить из укрытия
                            m.mode = "call"; m.t_call = clock
                            m.call_for = CALL_TIME[1] + (CALL_TIME[2] - CALL_TIME[1]) * ((id * 0.37) % 1)
                            trace_log("#%d звонит в полицию из укрытия", id)
                        end
                    end
                    if m.fear >= FLEE_FEAR and dthreat < 1000 and clock - (m.t_hide or 0) > 3
                        and sees(p, m.tx, m.ty, m.tz, true) then
                        m.mode = "calm"                       -- угроза совсем рядом и видна — бежать дальше
                    elseif m.fear < CALM_FEAR and clock - m.t_threat > CALM_QUIET then
                        local c = last_corpse[id]
                        if c and (m.brave or 0) > LOOK_BRAVERY and not m.looked and day_light() > 0.5 then
                            -- зевака: подойти к телу (не вплотную) и посмотреть
                            m.looked = true
                            local ax, az = x - c.x, z - c.z
                            local l = math.max(1, math.sqrt(ax * ax + az * az))
                            nav().manage(p, 30, "brain")
                            bp.game.t_walkunit.prgClear(p, 0)
                            E.set_state(p, N.STATE.passer)
                            if nav().go(p, c.x + ax / l * 250, c.y, c.z + az / l * 250, false) then
                                m.mode = "look"; m.t_mode = clock
                                m.look_for = LOOK_TIME[1] + (LOOK_TIME[2] - LOOK_TIME[1]) * (m.brave or 0.5)
                                stats.lookers = stats.lookers + 1
                                trace_log("#%d идёт посмотреть на тело", id)
                            else
                                calm_down(p, m)
                            end
                        else
                            calm_down(p, m)
                        end
                    end
                elseif m.mode == "look" then
                    nav().manage(p, 2, "brain")
                    local cmd = nav().walk_cmd(p)
                    if cmd ~= K.move.walk and cmd ~= K.move.run then
                        m.look_at = m.look_at or clock                -- дошёл: стоит, смотрит
                        if clock - m.look_at > m.look_for then calm_down(p, m) end
                    end
                    if m.fear >= FLEE_FEAR then m.mode = "calm" end   -- снова страшно — бежать
                elseif m.mode == "return" then
                    local h = home_of(p, id) or m.home
                    local cmd = nav().walk_cmd(p)
                    if h and cmd ~= K.move.walk and cmd ~= K.move.run then
                        -- дошёл до своего места — к прежнему занятию
                        if (h.x - x) ^ 2 + (h.z - z) ^ 2 < 150 * 150 then
                            E.set_state(p, h.state)               -- «сидит на воздухе» поправит навигатор, если что
                        else
                            E.set_state(p, N.STATE.passer)
                        end
                        minds[id] = nil
                        stats.returned = stats.returned + 1
                    elseif m.fear >= FLEE_FEAR then
                        m.mode = "calm"                       -- снова страшно
                    end
                elseif m.fear < 0.01 and clock - m.t_threat > CALM_QUIET then
                    release(p, id)
                end
            end
        end
    end
    for id in pairs(minds) do if not seen[id] then release(E.get(id), id) end end
    for id in pairs(close_t) do if not seen[id] then close_t[id] = nil end end
    for id in pairs(dodged_t) do if not seen[id] then dodged_t[id] = nil end end
    for id in pairs(step_from) do if not seen[id] then step_from[id] = nil end end
    for id in pairs(noticing) do if not seen[id] then noticing[id] = nil end end
    for id in pairs(lastpos) do if not seen[id] then lastpos[id] = nil end end
    for id, t0 in pairs(npc_heard) do if clock - t0 > 10 then npc_heard[id] = nil end end
    for id in pairs(bumped_t) do if clock - bumped_t[id] > 10 then bumped_t[id] = nil end end
    for sid in pairs(wounded) do if clock - wounded[sid] > WOUND_TIME then wounded[sid] = nil end end
    for id in pairs(glance) do if not seen[id] then glance[id] = nil end end
    for id in pairs(screamed_t) do if clock - screamed_t[id] > 10 then screamed_t[id] = nil end end
    -- пары: рядом (PAIR_DIST) и в одну сторону (оба идут) PAIR_TIME с — вместе; разошлись далеко — врозь
    local movers = {}
    for id, lp in pairs(lastpos) do
        if lp.free and lp.vx * lp.vx + lp.vz * lp.vz > 50 * 50 then movers[#movers + 1] = id end
    end
    local near_now = {}
    for i = 1, #movers do
        local a = lastpos[movers[i]]
        for j = i + 1, #movers do
            local b = lastpos[movers[j]]
            if (a.x - b.x) ^ 2 + (a.z - b.z) ^ 2 < PAIR_DIST * PAIR_DIST then
                local la = math.sqrt(a.vx * a.vx + a.vz * a.vz)
                local lb = math.sqrt(b.vx * b.vx + b.vz * b.vz)
                if (a.vx * b.vx + a.vz * b.vz) / (la * lb) > 0.85 then
                    local k = math.min(movers[i], movers[j]) * 65536 + math.max(movers[i], movers[j])
                    near_now[k] = true
                    together[k] = (together[k] or 0) + step
                    if together[k] >= PAIR_TIME and partner[movers[i]] ~= movers[j] then
                        partner[movers[i]], partner[movers[j]] = movers[j], movers[i]
                        stats.pairs = stats.pairs + 1
                        trace_log("#%d и #%d идут вместе", movers[i], movers[j])
                    end
                end
            end
        end
    end
    for k in pairs(together) do if not near_now[k] then together[k] = nil end end
    for id, pid in pairs(partner) do
        local a, b = lastpos[id], lastpos[pid]
        if not a or not b or (a.x - b.x) ^ 2 + (a.z - b.z) ^ 2 > 2500 * 2500 then partner[id] = nil end
    end
    for id in pairs(last_corpse) do if not seen[id] then last_corpse[id] = nil end end
    for id in pairs(corpses_seen) do if not seen[id] then corpses_seen[id] = nil end end
end)
events.on("game_start", function()
    minds = {}; corpses_seen = {}; aimed = {}; homes = {}; remembers = {}; close_t = {}; last_corpse = {}
    pending = {}; noticing = {}; roof, roof_n = {}, 0
    wounded = {}; bumped_t = {}
    screams = {}; screamed_t = {}; partner = {}; together = {}; lastpos = {}; glance = {}; sol_last = nil
end)

function M.enabled(v) if v ~= nil then on = v and true or false end return on end

console.register("BRAIN", function(args)
    local cmd = (args or ""):lower():match("%S+") or ""
    if cmd == "on" then on = true; return "мозг мирных включён"
    elseif cmd == "off" then on = false; minds = {}; return "мозг мирных выключен (решает игра)" end
    if cmd == "fov" then
        fov_on = not fov_on
        return ("поле зрения 90°: %s (сверка оси: %+d)"):format(fov_on and "вкл" or "выкл", facing_votes)
    end
    if cmd == "who" then
        local out = {}
        for id, m in pairs(minds) do
            out[#out + 1] = ("#%d %s страх %.2f%s"):format(id, m.mode, m.fear, m.goal and (m.goal.hidden and " (в укрытие)" or "") or "")
        end
        return #out > 0 and table.concat(out, "; ") or "никто не напуган"
    end
    local n = 0; for _ in pairs(minds) do n = n + 1 end
    return ("BRAIN on | off | who | fov — %s; взгляд 90° %s (ось %+d); свет %.2f; думают сейчас %d; ранены в ногу %d, толкнул Сол %d; позвонили в полицию %d, заметили оружие %d; насторожились %d, отходили %d; криков %d, оглянулись на шаги %d, пар %d, бежали за напарником %d, " ..
        "сменили укрытие %d; паник %d: бежали %d, спрятались %d, вернулись к делам %d; " ..
        "слышали выстрел %d, видели попадание %d, видели труп %d, замирали под прицелом %d, донесли полиции %d; вернулись к своему месту %d; " ..
        "паника передалась %d, отошли от Сола %d, зевак %d, отпрыгнули от машины %d")
        :format(on and "вкл" or "выкл", fov_on and "вкл" or "выкл", facing_votes, day_light(), n, stats.limping, stats.bumped, stats.called, stats.gun_seen, stats.alerted, stats.wary, stats.screams, stats.glances, stats.pairs,
        stats.followed, stats.recover, stats.panics, stats.fled, stats.hidden, stats.returned, stats.heard,
        stats.witnessed, stats.corpses, stats.surrendered, stats.reported, stats.homing, stats.contagion, stats.stepped,
        stats.lookers, stats.dodged)
end)

return M
