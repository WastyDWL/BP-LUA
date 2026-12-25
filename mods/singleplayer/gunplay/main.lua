-- «Стрельба»: отзывчивая и точная стрельба Сола, как в современных шутерах.
--
--   * точный первый выстрел: после паузы пуля летит почти точно в прицел;
--   * разброс зависит от движения: стоя — меньше, на бегу — больше;
--   * отдача-«раскрытие»: при зажатом курке разброс растёт с каждым выстрелом и быстро сходится, когда отпустил;
--   * хит-маркер у прицела: попадание — белый, в голову — жёлтый, убийство — красный, крупнее;
--   * «магнетизм» пули: пуля, прошедшая в паре сантиметров от тела человека, доводится до ближайшей кости
--     (допуск растёт с дистанцией, но не больше ASSIST_MAX см) — попадания по телу засчитываются, как видно глазами.
--
-- Ядро: событие "player_shot" (перехват t_weapon::DoCreateBullet, выстрелы Сола): ev.spread — разброс игры
-- (Accuracy оружия × навык; его можно изменить), ev.dx/dy/dz — направление; pose.gun_assist(градусы, см).
-- Событие ядра "hit" (после t_*::shot): victim, part (5 голова), by_player, killed — для хит-маркера.
-- Консоль: GUNPLAY — состояние, GUNPLAY on | off, GUNPLAY assist <градусы> (0 — без магнетизма).

if bp.netgame and bp.netgame.singleplayer_only("gunplay") then return end
local E = require("bp.entity")

local SPREAD_BASE = 0.55     -- общий множитель разброса игры
local FIRST_SHOT = 0.2       -- первый выстрел после паузы: доля разброса
local FIRST_PAUSE = 0.35     -- пауза (с), после которой выстрел снова «первый»
local BLOOM_STEP = 0.2       -- +20% разброса за каждый выстрел подряд
local BLOOM_MAX = 1.2        -- раскрытие не больше +120%
local BLOOM_DECAY = 3.0      -- раскрытие сходится: единиц в секунду
local STILL_SPEED, RUN_SPEED = 30, 350    -- см/с: стоит / бежит
local MOVE_STILL, MOVE_WALK, MOVE_RUN = 0.6, 1.0, 1.5
local ASSIST_DEG, ASSIST_MAX = 0.6, 22    -- магнетизм: угол допуска (градусы), не больше (см)

local SAVE = "gunplay.lua"
local on, assist = true, ASSIST_DEG
do
    local chunk = love and love.filesystem and love.filesystem.load(SAVE)
    local ok, t = false, nil
    if chunk then ok, t = pcall(chunk) end
    if ok and type(t) == "table" then
        if type(t.enabled) == "boolean" then on = t.enabled end
        if type(t.assist) == "number" then assist = t.assist end
    end
end
local function save()
    if love and love.filesystem then
        love.filesystem.write(SAVE, ("return { enabled = %s, assist = %s }\n"):format(tostring(on), tostring(assist)))
    end
end
local function apply_assist() if pose and pose.gun_assist then pose.gun_assist(on and assist or 0, ASSIST_MAX) end end
apply_assist()

local clock, last_shot, bloom = 0, -10, 0
local speed = 0                          -- скорость Сола, см/с (сглаженная)
local last_x, last_z

events.on("frame", function(dt)
    dt = dt or 0
    clock = clock + dt
    bloom = math.max(0, bloom - BLOOM_DECAY * dt)
    local pl = bp.player.ptr()
    if not pl or dt <= 0 then return end
    local ok, x, _, z = pcall(E.pos, pl)
    if not ok then return end
    if last_x then
        local v = math.sqrt((x - last_x) ^ 2 + (z - last_z) ^ 2) / dt
        if v < 3000 then speed = speed + (v - speed) * math.min(1, dt * 8) end   -- телепорт / загрузка — не в счёт
    end
    last_x, last_z = x, z
end)

local stats = { shots = 0 }
local recent = {}                        -- последние выстрелы: разброс игры -> наш, скорость, первый ли
events.on("player_shot", function(ev)
    if not on then return end
    stats.shots = stats.shots + 1
    local move
    if speed < STILL_SPEED then move = MOVE_STILL
    elseif speed > RUN_SPEED then move = MOVE_RUN
    else move = MOVE_WALK end
    local first = clock - last_shot > FIRST_PAUSE
    local k = SPREAD_BASE * move * (first and FIRST_SHOT or (1 + bloom))
    local was = ev.spread
    ev.spread = ev.spread * k
    recent[#recent + 1] = ("%.4f->%.4f v%.0f%s"):format(was, ev.spread, speed, first and " первый" or "")
    if #recent > 8 then table.remove(recent, 1) end
    if not first then bloom = math.min(BLOOM_MAX, bloom + BLOOM_STEP) else bloom = 0 end
    last_shot = clock
end)

-- ---------------------------------------------------------------- хит-маркер
local MARK_TIME, MARK_KILL_TIME = 0.16, 0.35
local mark = nil                         -- { t, kind = "hit" | "head" | "kill" }
events.on("hit", function(ev)
    if not on or not ev.by_player then return end
    local kind = ev.killed and "kill" or (ev.part == 5 and "head" or "hit")
    -- дробины одного выстрела приходят разом: «сильнее» побеждает (убийство > голова > попадание)
    local rank = { hit = 1, head = 2, kill = 3 }
    if mark and clock - mark.t < 0.05 and rank[mark.kind] >= rank[kind] then return end
    mark = { t = clock, kind = kind }
end)

local COLORS = { hit = { 1, 1, 1 }, head = { 1, 0.85, 0.2 }, kill = { 1, 0.2, 0.15 } }
function love.draw()
    if not on or not mark then return end
    local life = mark.kind == "kill" and MARK_KILL_TIME or MARK_TIME
    local age = clock - mark.t
    if age > life then mark = nil; return end
    if ui and ui.gameplay and not ui.gameplay() then return end
    local g = love.graphics
    local W, H = g.getDimensions()
    local s = H / 1080
    local cx, cy = W / 2, H / 2
    local k = 1 - age / life
    local big = mark.kind == "kill" and 1.35 or 1
    local pop = 1 + 0.25 * k                          -- «выстреливает» и сжимается
    local r0, r1 = 7 * s * big * pop, 15 * s * big * pop
    local c = COLORS[mark.kind]
    g.setLineWidth(math.max(1.5, 2.2 * s * big))
    for _, sx in ipairs({ -1, 1 }) do
        for _, sy in ipairs({ -1, 1 }) do
            local dx, dy = sx * 0.7071, sy * 0.7071
            g.setColor(0, 0, 0, 0.55 * k)
            g.line(cx + dx * r0 + 1, cy + dy * r0 + 1, cx + dx * r1 + 1, cy + dy * r1 + 1)
            g.setColor(c[1], c[2], c[3], k)
            g.line(cx + dx * r0, cy + dy * r0, cx + dx * r1, cy + dy * r1)
        end
    end
    g.setColor(1, 1, 1, 1)
end

events.on("game_start", function() bloom = 0; last_shot = -10; last_x = nil; speed = 0; apply_assist() end)

console.register("GUNPLAY", function(args)
    local cmd, val = (args or ""):lower():match("(%S*)%s*(%S*)")
    if cmd == "on" then on = true; save(); apply_assist(); return "стрельба: мод включён"
    elseif cmd == "off" then on = false; save(); apply_assist(); return "стрельба: как в игре"
    elseif cmd == "last" then
        return "выстрелы (разброс игры -> мод, скорость см/с): " .. table.concat(recent, " | ")
    elseif cmd == "assist" then
        local v = tonumber(val)
        if not v then return ("магнетизм пуль: %.2f°"):format(assist) end
        assist = math.max(0, math.min(3, v)); save(); apply_assist()
        return ("магнетизм пуль: %.2f°%s"):format(assist, assist == 0 and " (выкл)" or "")
    end
    return ("GUNPLAY on | off | assist <градусы> — %s, магнетизм %.2f°, выстрелов %d, скорость %.0f см/с, раскрытие %.2f")
        :format(on and "вкл" or "выкл", assist, stats.shots, speed, bloom)
end)
