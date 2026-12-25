-- Бойцы: поверх родного боя игры (docs/reverse-notes.md «Бой бойцов — подробно»). Двигает и стреляет игра —
-- модуль меняет только решения, которых у неё нет или которые слабые:
--   * зрение как у человека: поле зрения дальнего взгляда юнита (+0x940) — 90° (у игры у всех ±72°); ближе 10 м игра
--     и так видит ±96°; ночь, размер цели (присел — меньше) — родные множители игры;
--   * укрытие у всех — по настоящей геометрии (игровой поиск укрытия в городе не работает: видимость узлов сетки
--     посчитана только внутри одной части уровня, между частями «всё скрыто» — боец «прячется» там, где стоит).
--     Точки в 3–15 м вокруг: лучи от глаз Сола на высоту присевшего и стоящего + «стена рядом со стороны Сола».
--     «Полуукрытие» (присевшего не видно, стоя — видно) — стрелять оттуда; «полное» (не видно и стоя) — раненым и
--     прижатым огнём. Бег — в состоянии 36 под замком (игра не перебивает); добежал до полуукрытия — «стоять и
--     стрелять» (46) HOLD с; в полном — пересидеть, потом снова в бой;
--   * подавление: пули Сола рядом (ближе SUPPRESS_NEAR от бойца) и попадания в своих рядом прижимают: прижатый
--     уходит в укрытие, даже не видя Сола, и сидит в полном, не высовываясь, пока не отпустит;
--   * раненый (торс / голова < RETREAT_HP) — в укрытие и держится там дольше;
--   * поиск там, где Сола видели (у игры — вокруг себя): начался поиск — бегом к последнему известному месту, дальше
--     игровой поиск ходит вокруг него;
--   * окрик: увидел Сола — свои рядом, кто не знает, через 0.4–1 с знают, где он (SetEnemyInfo);
--   * не стрелять в пустоту: атака игры стреляет, пока у записи врага флаг 8 («знает, где»), даже если не видит (2).
--     Не видит Сола дольше BLIND_TIME с — флаг 8 снимается: игра сама переходит к поиску (звук выстрела вернёт его).
-- Игра перебивает состояние, которое ставит мод (восприятие и сигналы зовут «атаку» каждый кадр), — поэтому бег в
-- укрытие и удержание позиции держатся «замком» ядра (ai.lock: перехват AutomatSetState). Без него (старое ядро) —
-- укрытий нет, остальное работает.
-- Мирные (сторона 7) и полиция без перестрелки (розыск < 2) — не трогаются: ими ведают мозг и мод полиции.
-- Консоль: FIGHT — что сделано; FIGHT on | off; FIGHT fov N — поле зрения бойцов (градусы, 0 — как в игре);
-- FIGHT watch — журнал смены состояний / команд бойцов рядом (для настройки).
local M = {}
local E = require("bp.entity")
local K = require("bp.known")
local N = require("bp.npc")
local KE = K.entity

local TICK = 0.25
local RANGE = 9000            -- см
local FOV = 90                -- градусов: поле зрения дальнего взгляда
local GAME_COS = 0.30         -- как у игры (±72°) — вернуть при FIGHT off
local SHOUT_RADIUS = 3500
local SHOUT_DELAY = { 0.4, 1.0 }
local COVER_DIST = 5000       -- см: ближе к Солу — искать укрытие
local HOLD = { 6, 12 }        -- с: держать позицию из укрытия
local HOLD_WOUNDED = { 12, 20 }
local COVER_AGAIN = 6         -- с после выхода из укрытия — снова не раньше
local COVER_TIMEOUT = 8       -- с: не дошёл до укрытия — бросить
local RETREAT_HP = 0.4
local BLIND_TIME = 1.5        -- с без вида Сола в атаке — перестать стрелять туда, где он был
local SEARCH_AGAIN = 10       -- с: отводить к последнему месту не чаще
local KNOWS_FLAG = 8
local SUPPRESS_NEAR = 250     -- см: пуля прошла ближе — подавление
local SUPPRESS_ADD = 0.35
local SUPPRESS_ALLY = 0.4     -- попали в своего рядом (8 м)
local SUPPRESS_DECAY = 0.25   -- в секунду
local SUPPRESSED = 0.6        -- выше — прижат: в полное укрытие, не высовываться
local PINNED = { 3, 6 }       -- с: пересидеть в полном укрытии
local SEE_FLAG = 2            -- флаг записи врага: видит сейчас
local COMBAT = { [12] = true, [13] = true, [14] = true, [15] = true, [46] = true }   -- 36 — наш бег в укрытие
local CIVIL = 7
local POLICE = 8

-- ВЫКЛЮЧЕН по умолчанию: замки состояний и перебежки в укрытия конфликтовали с другими модулями (NPC стояли и
-- «не знали», стрелять ли). Включить — FIGHT on. Переделывается в общей системе ИИ.
local on = false
local watch, watch_last = false, {}   -- FIGHT watch: журнал смены состояний / команд бойцов
local clock, acc = 0, 0
local fov_set = {}            -- [id] = true — поле зрения поставлено
local mode = {}               -- [id] = { m = "cover_go"|"hold", t, until_, wounded }
local next_cover = {}         -- [id] = не раньше
local search_seen = {}        -- [id] = значение +0x10264, на которое уже отвели к последнему месту
local shout_t, shout_q = {}, {}
local hp0 = {}
local suppress = {}           -- [id] = подавление 0..2
local unseen = {}             -- [id] = с какого времени в атаке не видит Сола
local search_t = {}           -- [id] = когда отводили к последнему месту
local function can_lock() return ai and ai.available and ai.available() end
local stats = { pinned = 0, suppressed_n = 0, blind = 0, vetoed = 0, fov = 0, covers = 0, holds = 0, wounded = 0, searches = 0, shouts = 0, told = 0 }
local function trace(fmt, ...) log.info("[fight] " .. fmt:format(...)) end
local function nav() return bp.navigator end

local function fov_cos() return FOV > 0 and math.cos(math.rad(FOV / 2)) or GAME_COS end

-- запись о Соле у юнита: флаги, x, y, z
local function sol_entry(p, sol_id)
    local n = mem.read(p + KE.enemy_count, "i32")
    if not n or n <= 0 or n > 4 then return nil end
    for i = 0, n - 1 do
        local e = p + KE.enemies + i * KE.enemy_size
        if mem.read(e, "i32") == sol_id then
            local v = mem.read(e + KE.enemy_pos, "f32", 3)
            return mem.read(e + 4, "u16"), v[1], v[2], v[3], e
        end
    end
    return nil
end

-- здоровье торса/головы (меньшее), 0..1 у NPC
local function vital_hp(p)
    local v = mem.read(p + KE.body_hp, "f32", 6)
    if not v[5] or v[5] ~= v[5] or v[5] < -1 or v[5] > 10 then return nil end
    return math.min(v[5], v[6])
end

local function program_empty(p) return mem.read(p + KE.program, "u32") == 0 end
-- код текущей команды программы (0x201 идти, 0x202 бежать, …) или 0
local function cur_cmd(p)
    local prg = mem.read(p + KE.program, "u32")
    if not prg or prg == 0 then return 0 end
    local c = mem.read(prg + 8, "u32")
    return (c and c ~= 0) and mem.read(c, "u32") or 0
end
local function moving(p) local c = cur_cmd(p); return c == K.move.walk or c == K.move.run or c == 0x207 end

local function set_state(p, st) pcall(E.set_state, p, st) end

-- укрытие по геометрии: точки вокруг бойца, которые Сол не видит (на высоте присевшего); full — не видит и стоя
local EYE_SOL, CROUCH_H, STAND_H = 160, 100, 165
local function find_cover(f, px, py, pz, full, sol_id)
    local ex, ey, ez = px, py + EYE_SOL, pz
    local tx, tz = f.x - px, f.z - pz
    local tl = math.max(1, math.sqrt(tx * tx + tz * tz))
    tx, tz = tx / tl, tz / tl                                 -- от Сола к бойцу
    local cand = {}
    for k = 0, 11 do
        local a = k * math.pi / 6
        local dx, dz = math.cos(a), math.sin(a)
        local away = dx * tx + dz * tz
        if away > -0.5 then                                   -- не навстречу Солу
            for _, dist in ipairs({ 300, 600, 1000, 1500 }) do
                local cx, cz = f.x + dx * dist, f.z + dz * dist
                local dsol = math.sqrt((cx - px) ^ 2 + (cz - pz) ^ 2)
                if dsol > 600 then
                    local okc, crouch_clear = pcall(pose.los, ex, ey, ez, cx, f.y + CROUCH_H, cz, sol_id)
                    if okc and not crouch_clear then
                        local oks, stand_clear = pcall(pose.los, ex, ey, ez, cx, f.y + STAND_H, cz, sol_id)
                        local peek = oks and stand_clear
                        if not (full and peek) then
                            local sx, sz = (px - cx) / dsol, (pz - cz) / dsol
                            local okw, wclear = pcall(pose.los, cx, f.y + CROUCH_H, cz, cx + sx * 180, f.y + CROUCH_H, cz + sz * 180)
                            local hug = okw and not wclear            -- стена / препятствие вплотную со стороны Сола
                            local sc = 3 + (hug and 2 or 0) - dist / 700 + away * 0.5
                            cand[#cand + 1] = { cx, cz, sc, peek, hug }
                        end
                    end
                end
            end
        end
    end
    table.sort(cand, function(a, b) return a[3] > b[3] end)
    return cand
end

-- в укрытие: бегом к лучшей точке, путь по сетке; состояние 36 под замком
local function take_cover(f, px, py, pz, wounded, pinned, sol_id)
    local p = f.p
    if not can_lock() or not nav() then return false end
    local full = wounded or pinned
    local cand = find_cover(f, px, py, pz, full, sol_id)
    if #cand == 0 and full then cand = find_cover(f, px, py, pz, false, sol_id) end
    if #cand == 0 then
        trace("#%d: рядом нет ничего, за чем укрыться", f.id)
        return false
    end
    pcall(bp.game.t_walkunit.prgClear, p, 0)
    ai.lock(f.id, N.STATE.move_to, COVER_TIMEOUT + 1)         -- пока бежит — игра состояние не перебьёт
    set_state(p, N.STATE.move_to)
    nav().manage(p, COVER_TIMEOUT + 1, "fighters")
    local c
    for i = 1, math.min(8, #cand) do
        if nav().go(p, cand[i][1], f.y, cand[i][2], true) then c = cand[i]; break end
    end
    if not c then
        ai.unlock(f.id)
        set_state(p, N.STATE.combat)
        trace("#%d: до укрытий нет пути", f.id)
        return false
    end
    local x, _, z = E.pos(p)
    mode[f.id] = { m = "cover_go", t = clock, wounded = wounded, pinned = pinned, peek = c[4], x0 = x, z0 = z,
                   tx = c[1], tz = c[2] }
    if nav() then nav().manage(p, COVER_TIMEOUT + 1, "fighters") end
    stats.covers = stats.covers + 1
    if wounded then stats.wounded = stats.wounded + 1 end
    trace("#%d %s — в %s укрытие%s, %.0f м (до Сола %.0f м)", f.id, wounded and "ранен" or (pinned and "прижат огнём" or "под огнём"),
        c[4] and "полу" or "полное", c[5] and " у стены" or "", math.sqrt((c[1] - x) ^ 2 + (c[2] - z) ^ 2) / 100, f.d / 100)
    return true
end

local function release(id, p)
    local md = mode[id]
    mode[id] = nil
    if can_lock() then
        local v = ai.last_veto(id)
        if v then stats.vetoed = stats.vetoed + 1 end
        ai.unlock(id)
    end
    if md and p and E.valid(p) and not E.dead(p) then
        local st = N.state(p)
        if st == N.STATE.stay_and_fire or st == N.STATE.move_to then set_state(p, N.STATE.combat) end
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
    if not pl or not bp.player.alive() then return end
    local sol_id = E.id(pl)
    local px, py, pz = E.pos(pl)
    local stars = bp.wanted and bp.wanted.stars or 0

    -- окрики, которым пришло время
    for i = #shout_q, 1, -1 do
        local s = shout_q[i]
        if clock >= s.t then
            table.remove(shout_q, i)
            local q = E.get(s.id)
            if q and not E.dead(q) and not sol_entry(q, sol_id) then
                if pcall(E.vcall, q, K.vt.set_enemy_info, "ip>v", sol_id, E.vec(s.x, s.y, s.z)) then
                    stats.told = stats.told + 1
                end
            end
        end
    end

    local units, seen = {}, {}
    for _, t in ipairs(E.HUMANS) do
        for _, p in E.each(t) do
            if not E.dead(p) and E.is_unit(p) and not E.in_vehicle(p) then
                local ok, d = pcall(E.distance, p, pl)
                if ok and d < RANGE then
                    local id = E.id(p)
                    seen[id] = true
                    local side = mem.read(p + KE.side, "u8")
                    -- зрение как у человека — всем юнитам рядом (и мирным: родная реакция игры тоже по нему)
                    if not fov_set[id] then
                        fov_set[id] = true
                        mem.write(p + KE.view_cos, "f32", fov_cos())
                        stats.fov = stats.fov + 1
                    end
                    local act_unit = bp.activities and bp.activities.is_unit(id)   -- воюет в активности — не трогать
                    if side ~= CIVIL and not (side == POLICE and stars < 2) and not act_unit then
                        local fl, ex, ey, ez, ea = sol_entry(p, sol_id)
                        units[#units + 1] = { p = p, id = id, d = d, side = side, st = N.state(p), fl = fl,
                                              ex = ex, ey = ey, ez = ez, ea = ea }
                        local u = units[#units]
                        u.x, u.y, u.z = E.pos(p)
                    end
                end
            end
        end
    end

    for _, f in ipairs(units) do
        local p, id = f.p, f.id
        if watch then
            local key = f.st .. ":" .. cur_cmd(p) .. ":" .. tostring(f.fl)
            if watch_last[id] ~= key then
                watch_last[id] = key
                trace("watch #%d сторона %d сост %d команда 0x%X Сол:%s до %.0f м патронов %d", id, f.side, f.st, cur_cmd(p),
                    f.fl and ("флаги " .. f.fl) or "не знает", f.d / 100, mem.read(p + KE.mag_ammo, "i32"))
            end
        end
        local knows = f.fl ~= nil
        local sees = knows and (f.fl & SEE_FLAG) ~= 0
        local md = mode[id]

        -- окрик своим: видит Сола
        if sees and COMBAT[f.st] and (not shout_t[id] or clock - shout_t[id] > 3) then
            shout_t[id] = clock
            local told = 0
            for _, a in ipairs(units) do
                if a ~= f and a.fl == nil and a.side == f.side and not a.queued
                    and (a.x - f.x) ^ 2 + (a.z - f.z) ^ 2 < SHOUT_RADIUS * SHOUT_RADIUS then
                    a.queued = true
                    shout_q[#shout_q + 1] = { t = clock + SHOUT_DELAY[1] + math.random() * (SHOUT_DELAY[2] - SHOUT_DELAY[1]),
                                              id = a.id, x = px, y = py, z = pz }
                    told = told + 1
                end
            end
            if told > 0 then stats.shouts = stats.shouts + 1; trace("#%d видит Сола — окрик, %d своих", id, told) end
        end

        if md and md.m == "cover_go" then
            -- бежит в укрытие: перестал бежать (дошёл) — держать позицию и стрелять
            if f.st ~= N.STATE.move_to then
                trace("#%d: по пути в укрытие состояние сменилось на %d (игра)", id, f.st)
                release(id, p); next_cover[id] = clock + COVER_AGAIN
            elseif moving(p) then
                md.ran = true                                     -- побежал (первые команды — взять оружие и т. п.)
            elseif md.ran or clock - md.t > 3 then
                pcall(bp.game.t_walkunit.prgClear, p, 0)
                if md.peek and not md.pinned and (suppress[id] or 0) < SUPPRESSED then
                    local h = md.wounded and HOLD_WOUNDED or HOLD
                    md.m = "hold"; md.until_ = clock + h[1] + math.random() * (h[2] - h[1])
                    ai.lock(id, N.STATE.stay_and_fire, md.until_ - clock + 0.5)
                    set_state(p, N.STATE.stay_and_fire)
                    stats.holds = stats.holds + 1
                    trace("#%d в полуукрытии (%.0f м за %.1f с) — стреляет оттуда %.0f с", id,
                        math.sqrt((f.x - md.x0) ^ 2 + (f.z - md.z0) ^ 2) / 100, clock - md.t, md.until_ - clock)
                else
                    md.m = "pinned"; md.until_ = clock + PINNED[1] + math.random() * (PINNED[2] - PINNED[1])
                    ai.lock(id, N.STATE.move_to, md.until_ - clock + 0.5)   -- сидит, не стреляет
                    stats.pinned = stats.pinned + 1
                    trace("#%d в полном укрытии — пересиживает %.0f с", id, md.until_ - clock)
                end
            elseif clock - md.t > COVER_TIMEOUT then
                trace("#%d не добежал до укрытия за %d с (команда 0x%X) — снова в бой", id, COVER_TIMEOUT, cur_cmd(p))
                release(id, p); next_cover[id] = clock + COVER_AGAIN
            end
        elseif md and md.m == "pinned" then
            -- пересиживает: огонь стих (подавление спало) и время вышло — снова в бой
            if f.st ~= N.STATE.move_to then
                release(id, p); next_cover[id] = clock + COVER_AGAIN
            elseif clock >= md.until_ and (suppress[id] or 0) < SUPPRESSED then
                trace("#%d высовывается из укрытия", id)
                release(id, p); next_cover[id] = clock + 2
            end
        elseif md and md.m == "hold" then
            if (suppress[id] or 0) >= SUPPRESSED * 1.5 then
                -- прижали прямо на позиции — в полное укрытие
                release(id, p)
                take_cover(f, px, py, pz, false, true, sol_id)
            elseif f.st ~= N.STATE.stay_and_fire then
                trace("#%d: позицию сменила игра (состояние %d)", id, f.st)
                release(id, p); next_cover[id] = clock + COVER_AGAIN
            elseif clock >= md.until_ then
                release(id, p); next_cover[id] = clock + COVER_AGAIN
            elseif not sees then
                -- из укрытия Сола не видно — не палить в пустоту: выйти из «стоять и стрелять»
                md.blind = md.blind or clock
                if clock - md.blind > BLIND_TIME then
                    trace("#%d: из укрытия Сола не видно — покидает позицию", id)
                    release(id, p); next_cover[id] = clock + COVER_AGAIN
                end
            else
                md.blind = nil
            end
        elseif knows and COMBAT[f.st] then
            -- в атаке не видит Сола дольше BLIND_TIME — «не знает, где он»: игра перейдёт к поиску.
            -- Только без ядра combat: оно само решает, когда стрелять (и вслепую не стреляет), а снятие флага каждые
            -- 0.25 с гоняло бойца атака <-> поиск — каждый раз новый путь, «бег на месте»
            if not (combat and combat.enabled and combat.enabled()) and f.st == N.STATE.combat and not sees and f.ea then
                unseen[id] = unseen[id] or clock
                if clock - unseen[id] > BLIND_TIME and (f.fl & KNOWS_FLAG) ~= 0 then
                    mem.write(f.ea + 4, "u16", f.fl & ~KNOWS_FLAG)
                    stats.blind = stats.blind + 1
                    trace("#%d потерял Сола из виду — не стреляет вслепую", id)
                end
            else
                unseen[id] = nil
            end
            -- ранен — в укрытие (раз в RETREAT, держится дольше)
            local hp = vital_hp(p)
            hp0[id] = math.max(hp0[id] or 0, hp or 0)
            local wounded = hp and hp0[id] > 0 and hp / hp0[id] < RETREAT_HP
            local pinned = (suppress[id] or 0) >= SUPPRESSED
            if (f.st == N.STATE.combat or (pinned and f.st == N.STATE.search)) and (sees or wounded or pinned)
                and f.d < COVER_DIST and (not next_cover[id] or clock >= next_cover[id]) then
                next_cover[id] = clock + COVER_AGAIN
                take_cover(f, px, py, pz, wounded, pinned, sol_id)
            elseif f.st == N.STATE.search and f.ex then
                -- поиск: к последнему месту, где видели (один раз на каждый поиск)
                local s0 = mem.read(p + KE.search_start, "f32")
                if search_seen[id] ~= s0 and (not search_t[id] or clock - search_t[id] > SEARCH_AGAIN) then
                    search_seen[id] = s0
                    search_t[id] = clock
                    if nav() then
                        nav().manage(p, 10, "fighters")
                        if nav().go(p, f.ex, f.ey, f.ez, true) then
                            stats.searches = stats.searches + 1
                            trace("#%d ищет Сола там, где видел (%.0f м)", id,
                                math.sqrt((f.ex - f.x) ^ 2 + (f.ez - f.z) ^ 2) / 100)
                        end
                    end
                end
            end
        end
    end

    for id in pairs(mode) do if not seen[id] then mode[id] = nil end end
    for id, v in pairs(suppress) do
        v = v - SUPPRESS_DECAY * TICK
        suppress[id] = (v > 0 and seen[id]) and v or nil
    end
    for id in pairs(fov_set) do if not seen[id] then fov_set[id] = nil end end
    for id in pairs(next_cover) do if not seen[id] then next_cover[id] = nil end end
    for id in pairs(search_seen) do if not seen[id] then search_seen[id] = nil end end
    for id in pairs(shout_t) do if not seen[id] then shout_t[id] = nil end end
    for id in pairs(hp0) do if not seen[id] then hp0[id] = nil end end
    for id in pairs(unseen) do if not seen[id] then unseen[id] = nil end end
    for id in pairs(search_t) do if not seen[id] then search_t[id] = nil end end
end)

-- подавление: пуля Сола прошла рядом с бойцом (ближе SUPPRESS_NEAR к груди) — прижимает
events.on("player_shot", function(ev)
    if not on or not ev.dx then return end
    local l = math.sqrt(ev.dx * ev.dx + ev.dy * ev.dy + ev.dz * ev.dz)
    if l < 1e-6 then return end
    local dx, dy, dz = ev.dx / l, ev.dy / l, ev.dz / l
    for _, t in ipairs(E.HUMANS) do
        for _, p in E.each(t) do
            if not E.dead(p) and mem.read(p + KE.side, "u8") ~= CIVIL then
                local x, y, z = E.pos(p)
                y = y + 120
                local rx, ry, rz = x - ev.x, y - ev.y, z - ev.z
                local along = rx * dx + ry * dy + rz * dz
                if along > 0 and along < RANGE then
                    local cx, cy, cz = rx - dx * along, ry - dy * along, rz - dz * along
                    if cx * cx + cy * cy + cz * cz < SUPPRESS_NEAR * SUPPRESS_NEAR then
                        local id = E.id(p)
                        suppress[id] = math.min(2, (suppress[id] or 0) + SUPPRESS_ADD)
                        stats.suppressed_n = stats.suppressed_n + 1
                    end
                end
            end
        end
    end
end)
-- попали в своего рядом — прижимает и остальных
events.on("hit", function(ev)
    if not on or not ev.by_player then return end
    local v = E.get(ev.victim)
    if not v or not E.valid(v) then return end
    local side = mem.read(v + KE.side, "u8")
    if side == CIVIL then return end
    local vx, _, vz = E.pos(v)
    for _, t in ipairs(E.HUMANS) do
        for _, p in E.each(t) do
            if not E.dead(p) and mem.read(p + KE.side, "u8") == side then
                local x, _, z = E.pos(p)
                if (x - vx) ^ 2 + (z - vz) ^ 2 < 800 * 800 then
                    local id = E.id(p)
                    suppress[id] = math.min(2, (suppress[id] or 0) + (id == ev.victim and SUPPRESS_ADD or SUPPRESS_ALLY))
                end
            end
        end
    end
end)

local function restore_all()
    for id in pairs(mode) do release(id, E.get(id)) end
    for id in pairs(fov_set) do
        local p = E.get(id)
        if p and E.valid(p) then mem.write(p + KE.view_cos, "f32", GAME_COS) end
    end
    mode, fov_set = {}, {}
end

events.on("game_start", function()
    mode, fov_set, next_cover, search_seen, shout_t, shout_q, hp0, suppress = {}, {}, {}, {}, {}, {}, {}, {}
end)

function M.enabled(v)
    if v ~= nil then
        on = v and true or false
        if not on then restore_all() end
    end
    return on
end

console.register("FIGHT", function(args)
    local a = {}
    for w in (args or ""):gmatch("%S+") do a[#a + 1] = w:lower() end
    if a[1] == "on" then on = true; return "бойцы: вкл"
    elseif a[1] == "off" then M.enabled(false); return "бойцы: выкл (только ИИ игры, зрение как в игре)"
    elseif a[1] == "watch" then
        watch = not watch; watch_last = {}
        return "журнал бойцов [fight] watch: " .. (watch and "вкл" or "выкл")
    elseif a[1] == "fov" then
        FOV = tonumber(a[2]) or FOV
        fov_set = {}                                          -- переставить всем в следующий тик
        return ("поле зрения бойцов: %s"):format(FOV > 0 and (FOV .. "°") or "как в игре (±72°)")
    end
    local n = 0; for _ in pairs(mode) do n = n + 1 end
    return ("FIGHT on | off | fov N | watch — %s; замок состояний: %s (игра пыталась перебить %d раз); зрение %s поставлено %d " ..
        "юнитам; в укрытие %d (раненых %d), держали позицию %d, искали там, где видели, %d, перестали стрелять вслепую %d, " ..
        "окриков %d (узнали %d); пуль рядом с бойцами %d, пересиживали в полном укрытии %d; сейчас в укрытии/бегут %d")
        :format(on and "вкл" or "выкл", can_lock() and "есть" or "НЕТ (старое ядро — укрытий нет)",
        can_lock() and ai.vetoes() or 0, FOV > 0 and (FOV .. "°") or "игры", stats.fov, stats.covers, stats.wounded,
        stats.holds, stats.searches, stats.blind, stats.shouts, stats.told, stats.suppressed_n, stats.pinned, n)
end)

-- укрытие по геометрии от угрозы (для активностей и модов): f = {x, y, z} -> { {x, z, оценка, полуукрытие, у стены}, … }
M.find_cover = find_cover

return M
