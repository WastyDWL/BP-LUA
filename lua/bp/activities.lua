-- Активности: сценки в мире, которые игрок расставляет сам (мод activity_editor, F7) — например, перестрелка бандитов
-- с полицией в переулке. Ядро хранит их (save/activities.lua), само запускает по условиям и убирает за собой.
--
-- Активность:
--   { id, name, enabled, kind = "war",
--     x, y, z, radius          — место (центр) и радиус: дальше от центра бойцы не ставятся;
--     hours = { from, to }     — время суток (часы игры, from > to — через полночь); nil — в любое время;
--     chance                   — вероятность запуска за проверку (раз в минуту), 0..1;
--     cooldown                 — с: после окончания не запускать снова;
--     duration                 — с: дольше — закончить (бойцов убрать, когда Сол не видит);
--     near                     — запускать, когда Сол ближе стольких см к центру (и дальше min_near — не на голову);
--     hidden                   — ставить бойцов только там, где Сол их не видит;
--     no_wanted                — только без розыска;
--     groups = { { name, side, count, points = {{x,y,z},…}, sids = {{sid, type},…}, hostile_player }, … } }
-- Группы — настоящие фракции (бандиты, полиция …): на время активности их фракции — враги друг другу
-- (bp.side.make_enemies, после — убирается; отношения фракций к Солу не меняются). Воюют ТОЛЬКО друг с другом:
-- таблица врагов бойца каждые REFRESH с чистится от всех, кроме живых противников (Сол — только если у группы
-- «враги и Солу»); враг — ближайший из чужой группы. Кончилась, когда в живых одна группа / вышло время / Сол ушёл далеко.
-- Уцелевшие — «сироты» навигатора (станут пешеходами, удалятся, когда далеко). Виды (SID) для групп ядро запоминает
-- само: какие SID оно видело у каждой фракции (save/activities.lua, sid_pool).
--
--   bp.activities.list(), .get(id), .add(a), .remove(id), .save(), .start(id), .stop(id), .running(id)
--   bp.activities.sids(side) -> { {sid, type, name}, … }
-- Консоль: ACT — состояние; ACT start <id> / stop <id>.
local M = {}
local E = require("bp.entity")
local K = require("bp.known")
local N = require("bp.npc")
local T = require("bp.time")

local FILE = "activities.lua"
local CHECK = 60              -- с: проверка условий запуска
local TICK = 1.0
local units_of = {}           -- [id бойца] = id активности (для других модулей: bp.activities.is_unit)
local MIN_NEAR = 1500         -- см: ближе к Солу бойцов не ставить
local CLEANUP_FAR = 9000      -- см: Сол дальше от места — убрать всех
local REFRESH = 0.25          -- с: чистка таблиц врагов и выбор цели
local SEE_DIST = 7000         -- см: дальше противника «не видно» (своё восприятие перестрелки)
local SEEN_FLAGS = 2 | 4 | 8  -- флаги записи врага: видит сейчас, обновлено, знает, где (без 8 атака игры уходит в поиск)
local BLIND_MOVE = 2.5        -- с: стоит и не видит противника (столб, угол) — перебежать туда, откуда видно
local SPOT_DISTS = { 250, 450, 700 }
local SPOT_TIMEOUT = 6        -- с: не добежал — снова атака
-- бой «как люди»: под огнём (пули противника рядом) — в укрытие (по геометрии: противник не видит присевшего),
-- пересидеть, высунуться пострелять (PEEK), под огнём — снова в укрытие
local SUPPRESS_NEAR = 250     -- см: пуля прошла ближе — подавление
local SUPPRESS_ADD = 0.4
local SUPPRESS_DECAY = 0.3    -- в секунду
local SUPPRESSED = 0.6
local HIDE_TIME = { 2, 4 }    -- с: пересидеть в укрытии (прижат — дольше)
local PEEK_TIME = { 4, 7 }    -- с: высунуться и стрелять
local FIRST_COVER = 0.6       -- вероятность сразу искать укрытие, увидев противника
local EYE = 160

local data = { list = {}, sid_pool = {} }   -- сохраняется
local runs = {}               -- [id] = { t, groups = { { units = { {id, sid} } } }, sides = {…} }
local last_end = {}           -- [id] = когда закончилась (перезарядка)
local clock, acc, check_acc = 0, 0, 0
local stats = { started = 0, finished = 0, spawned = 0 }
local function trace(fmt, ...) log.info("[act] " .. fmt:format(...)) end

-- ---------------------------------------------------------------- хранение
local function ser(v, ind)
    ind = ind or ""
    local t = type(v)
    if t == "number" then return (math.type and math.type(v) == "integer") and tostring(v) or ("%.3f"):format(v) end
    if t == "string" then return ("%q"):format(v) end
    if t == "boolean" then return tostring(v) end
    if t ~= "table" then return "nil" end
    local out, n = {}, #v
    for i = 1, n do out[#out + 1] = ind .. "  " .. ser(v[i], ind .. "  ") end
    for k, x in pairs(v) do
        if not (type(k) == "number" and k >= 1 and k <= n and math.type(k) == "integer") then
            local key = type(k) == "string" and k:match("^[%a_][%w_]*$") and k or ("[" .. ser(k) .. "]")
            out[#out + 1] = ind .. "  " .. key .. " = " .. ser(x, ind .. "  ")
        end
    end
    return "{\n" .. table.concat(out, ",\n") .. "\n" .. ind .. "}"
end
-- Чтение — при первом кадре (при загрузке ядра папка сохранений ещё не готова: чтение «не удавалось», и первое же
-- сохранение затирало активности пустым списком). Пока файл не прочитан — не сохранять; перед записью — копия .bak.
local loaded = false
local BAK = "activities.bak.lua"
local LIVE = "activities_live.lua"   -- бойцы идущих активностей: после перезагрузки скриптов — не бросать без управления
local function ensure_loaded()
    if loaded or not (love and love.filesystem) then return loaded end
    local info = love.filesystem.getInfo and love.filesystem.getInfo(FILE)
    local chunk, err = love.filesystem.load(FILE)
    if not chunk and info then
        log.warn("[act] " .. FILE .. " не читается: " .. tostring(err) .. " — пробую копию")
        chunk = love.filesystem.load(BAK)
    end
    local ok, t = false, nil
    if chunk then ok, t = pcall(chunk) end
    if ok and type(t) == "table" then
        data.list = t.list or {}
        data.sid_pool = t.sid_pool or {}
    elseif info then
        log.warn("[act] файл активностей есть, но не прочитан — сохранения отключены, чтобы не затереть его")
        return false
    end
    loaded = true
    log.info(("[act] активностей загружено: %d"):format(#data.list))
    -- бойцы активностей, которые шли до перезагрузки скриптов: никто их больше не ведёт — успокоить и в пешеходы
    local lc = love.filesystem.load(LIVE)
    local okl, live = false, nil
    if lc then okl, live = pcall(lc) end
    if okl and type(live) == "table" then
        local n = 0
        for _, u in ipairs(live) do
            local p = E.get(u[1])
            if p and E.valid(p) and E.sid(p) == u[2] and not E.dead(p) then
                pcall(N.calm, p)
                if bp.navigator and bp.navigator.adopt_orphan then bp.navigator.adopt_orphan(p) end
                n = n + 1
            end
        end
        if n > 0 then log.info(("[act] бойцов прошлых активностей без управления: %d — в пешеходы (уберутся, когда далеко)"):format(n)) end
    end
    love.filesystem.write(LIVE, "return {}\n")
    return true
end
function M.save()
    if not (love and love.filesystem) or not ensure_loaded() then return end
    local text = "return " .. ser(data) .. "\n"
    if not load(text) then log.warn("[act] сохранение: собранный файл не разбирается — не пишу"); return end
    local old = love.filesystem.read and love.filesystem.read(FILE)
    if old and #old > 0 then love.filesystem.write(BAK, old) end
    love.filesystem.write(FILE, text)
end

-- ---------------------------------------------------------------- виды (SID) по фракциям — запоминаются сами
local pool_t = 0
local function learn_sids()
    local changed = false
    for _, ty in ipairs(E.HUMANS) do
        for _, p in E.each(ty) do
            if not E.dead(p) and E.is_unit(p) then
                local side = mem.read(p + K.entity.side, "u8")
                local sid = E.sid(p)
                if sid and sid > 0 and side and side > 0 and side ~= 7 and side ~= 9 then
                    local key = tostring(side)
                    local list = data.sid_pool[key] or {}
                    data.sid_pool[key] = list
                    local have = false
                    for _, s in ipairs(list) do if s.sid == sid then have = true; break end end
                    if not have and #list < 24 then
                        local wk = mem.read(p + K.entity.weapon_kind, "u8")
                        if wk ~= 9 then                           -- без оружия — не боец
                            list[#list + 1] = { sid = sid, type = ty, name = E.name(p) or "?" }
                            changed = true
                        end
                    end
                end
            end
        end
    end
    if changed then M.save() end
end
function M.sids(side) return data.sid_pool[tostring(side)] or {} end

-- ---------------------------------------------------------------- условия
local function in_hours(h)
    if not h or not h.from or not h.to then return true end
    local ok, hour = pcall(T.get)
    if not ok or not hour then return true end
    if h.from == h.to then return true end
    if h.from < h.to then return hour >= h.from and hour < h.to end
    return hour >= h.from or hour < h.to                  -- через полночь
end

local function sol_pos()
    local pl = bp.player.ptr()
    if not pl then return nil end
    return E.pos(pl)
end

local function seen_by_sol(x, y, z)
    local px, py, pz = sol_pos()
    if not px then return false end
    local ok, clear = pcall(pose.los, px, py + EYE, pz, x, y + 120, z, E.id(bp.player.ptr()))
    return ok and clear
end

-- записать, кто сейчас воюет в активностях (номер, SID)
local function save_live()
    if not (love and love.filesystem) then return end
    local out = {}
    for _, run in pairs(runs) do
        for _, gr in ipairs(run.groups) do
            for _, u in ipairs(gr.units) do out[#out + 1] = ("{%d,%d}"):format(u.id, u.sid or 0) end
        end
    end
    love.filesystem.write(LIVE, "return {" .. table.concat(out, ",") .. "}\n")
end

local function can_start(a, why_only)
    if not a.enabled and not why_only then return false, "выключена" end
    if runs[a.id] then return false, "уже идёт" end
    local px, _, pz = sol_pos()
    if not px then return false, "нет Сола" end
    if a.no_wanted and bp.wanted and (bp.wanted.stars or 0) > 0 then return false, "розыск" end
    if not in_hours(a.hours) then return false, "не то время суток" end
    if last_end[a.id] and clock - last_end[a.id] < (a.cooldown or 600) then return false, "перезарядка" end
    local d = math.sqrt((px - a.x) ^ 2 + (pz - a.z) ^ 2)
    if d > (a.near or 6000) then return false, ("Сол далеко (%.0f м)"):format(d / 100) end
    for gi, g in ipairs(a.groups or {}) do
        if not g.points or #g.points == 0 then return false, ("у группы %d нет точек"):format(gi) end
        if #(g.sids or {}) == 0 and #M.sids(g.side) == 0 then return false, ("у группы %d нет видов бойцов"):format(gi) end
    end
    if #(a.groups or {}) < 2 then return false, "нужно две группы" end
    return true
end

-- ---------------------------------------------------------------- запуск / ход / конец
local function pick_sid(g, i)
    local list = (g.sids and #g.sids > 0) and g.sids or M.sids(g.side)
    if #list == 0 then return nil end
    return list[((i - 1) % #list) + 1]
end

local function spawn_group(a, g, gi, run, ai_side)
    local px, _, pz = sol_pos()
    local units = {}
    local pts = {}
    for _, pt in ipairs(g.points) do
        local d = px and math.sqrt((pt[1] - px) ^ 2 + (pt[3] - pz) ^ 2) or 1e9
        if d >= MIN_NEAR and not (a.hidden and seen_by_sol(pt[1], pt[2], pt[3])) then pts[#pts + 1] = pt end
    end
    if #pts == 0 then pts = g.points end                  -- все на виду — всё равно (запуск вручную)
    if #pts == 0 then                                     -- у группы нет точек появления
        trace("%s: у группы %d нет точек появления — никого не создаю", a.name or a.id, gi)
        return units
    end
    for i = 1, g.count or 3 do
        local s = pick_sid(g, i)
        if not s then break end
        local pt = pts[((i - 1) % #pts) + 1]
        local ang = i * 2.399
        local jx, jz = math.cos(ang) * 120 * ((i - 1) // #pts), math.sin(ang) * 120 * ((i - 1) // #pts)
        bp.custom_spawn = true                            -- мод police не превращает их в патрульных
        local ok, pid = pcall(N.spawn, { sid = s.sid, type = s.type or "mhtm", x = pt[1] + jx, y = pt[2] + 20, z = pt[3] + jz,
                                         state = N.STATE.stay })
        bp.custom_spawn = nil
        if ok and pid then
            local p = E.get(pid)
            if p then
                E.set_side(p, ai_side or g.side)            -- и в реестр фракции: иначе враги его не видят
                mem.write(p + K.entity.init_state, "i32", N.STATE.stay)
                mem.write(p + K.entity.alert, "u8", 2)            -- тревога и оружие в руках сразу (иначе достаёт долго)
                pcall(bp.game.t_walkunit.SetWpnInHandFlag, p)
                units[#units + 1] = { id = pid, sid = E.sid(p) }
                if bp.ai then bp.ai.claim(p, "activity", (a.duration or 300) + 120) end   -- весь бой — у сценки
                stats.spawned = stats.spawned + 1
            end
        else
            trace("%s: группа %d — не создан SID %s (%s)", a.name or a.id, gi, tostring(s.sid), tostring(pid))
        end
    end
    return units
end

local function alive_units(run, gi)
    local out = {}
    for _, u in ipairs(run.groups[gi].units) do
        local p = E.get(u.id)
        if p and E.valid(p) and E.sid(p) == u.sid and not E.dead(p) then out[#out + 1] = p end
    end
    return out
end

function M.start(id, forced)
    local a = M.get(id)
    if not a then return false, "нет такой активности" end
    if runs[id] then return false, "уже идёт" end
    if not forced then
        local ok, why = can_start(a)
        if not ok then return false, why end
    end
    local run = { t = clock, groups = {}, sides = {}, id = id }
    runs[id] = run                                        -- сразу: free_side видит занятые
    for gi, g in ipairs(a.groups) do
        run.groups[gi] = { units = {}, side = g.side, ai_side = g.side, hostile_player = g.hostile_player }
        run.groups[gi].units = spawn_group(a, g, gi, run, g.side)
        for _, u in ipairs(run.groups[gi].units) do units_of[u.id] = id end
    end
    -- фракции групп — враги друг другу (на время активности)
    for i = 1, #run.groups do
        for j = i + 1, #run.groups do
            local si, sj = run.groups[i].ai_side, run.groups[j].ai_side
            if si ~= sj then
                pcall(bp.side.make_enemies, si, sj)
                run.sides[#run.sides + 1] = { si, sj }
            end
        end
    end
    save_live()
    stats.started = stats.started + 1
    local counts = {}
    for gi, g in ipairs(run.groups) do counts[#counts + 1] = #g.units end
    trace("%s: началась (бойцов %s)", a.name or id, table.concat(counts, " против "))
    return true
end

local function finish(id, why)
    local run = runs[id]
    if not run then return end
    runs[id] = nil
    last_end[id] = clock
    save_live()
    stats.finished = stats.finished + 1
    for _, pr in ipairs(run.sides) do pcall(bp.side.unmake_enemies, pr[1], pr[2]) end
    for _, gr in ipairs(run.groups) do
        for _, u in ipairs(gr.units) do
            units_of[u.id] = nil
            local q = E.get(u.id)
            if q and bp.ai then bp.ai.release(q, "activity") end
        end
    end
    if run.moving and ai and ai.unlock then for pid in pairs(run.moving) do ai.unlock(pid) end end
    if ai then
        for _, gr in ipairs(run.groups) do
            for _, u in ipairs(gr.units) do
                if ai.unlock then pcall(ai.unlock, u.id) end
                if ai.allow_enemies then pcall(ai.allow_enemies, u.id) end
                if ai.script then pcall(ai.script, u.id, false) end
            end
        end
    end
    local px, py, pz = sol_pos()
    local removed, left = 0, 0
    for gi in ipairs(run.groups) do
        for _, p in ipairs(alive_units(run, gi)) do
            local x, y, z = E.pos(p)
            local far = not px or math.sqrt((x - px) ^ 2 + (z - pz) ^ 2) > CLEANUP_FAR * 0.6
            if far and not seen_by_sol(x, y, z) then
                pcall(N.remove, p); removed = removed + 1
            else
                -- на глазах — не исчезать: станет пешеходом, навигатор уберёт, когда будет далеко
                E.set_side(p, run.groups[gi].side)
                pcall(N.calm, p)
                if bp.navigator and bp.navigator.adopt_orphan then bp.navigator.adopt_orphan(p) end
                left = left + 1
            end
        end
    end
    local a = M.get(id)
    trace("%s: кончилась (%s), убрано %d, осталось на улице %d", a and a.name or id, why, removed, left)
end
function M.stop(id) if runs[id] then finish(id, "остановлена"); return true end return false end
function M.running(id) return runs[id] ~= nil end

-- бойцам — враг: ближайший живой из чужих групп; кто не в бою — в бой
-- луч между двумя бойцами: от глаз до глаз, концы — на 70 см от тел (луч в само тело всегда «заслонён» им же)
local function clear_between(x, y, z, qx, qy, qz)
    local dx, dz = qx - x, qz - z
    local l = math.sqrt(dx * dx + dz * dz)
    if l < 150 then return true end
    dx, dz = dx / l, dz / l
    local ok, c = pcall(pose.los, x + dx * 70, y + 150, z + dz * 70, qx - dx * 70, qy + 140, qz - dz * 70)
    return ok and c
end

-- видит ли боец противника (луч от глаз к груди, без поля зрения: в перестрелке головой крутят) — тогда в его
-- записи о враге: флаги «видит / знает, где» и точное место (запись SetEnemyInfo заводит со сброшенными флагами)
local function perceive(p, q)
    local x, y, z = E.pos(p)
    local qx, qy, qz = E.pos(q)
    if (qx - x) ^ 2 + (qz - z) ^ 2 > SEE_DIST * SEE_DIST then return false end
    if not clear_between(x, y, z, qx, qy, qz) then return false end
    local qid = E.id(q)
    local n = mem.read(p + K.entity.enemy_count, "i32")
    for i = 0, math.min(n, 4) - 1 do
        local e = p + K.entity.enemies + i * K.entity.enemy_size
        if mem.read(e, "i32") == qid then
            mem.write(e + 4, "u16", mem.read(e + 4, "u16") | SEEN_FLAGS)
            mem.write(e + K.entity.enemy_pos, "f32", qx, qy, qz)
            return true
        end
    end
    return false
end

-- точка рядом (2–7 м), откуда противник виден; путь по сетке; бег под замком состояния (игра не перебьёт)
local function reposition(run, p, q)
    if not (ai and ai.lock and bp.navigator) then return false end
    local x, y, z = E.pos(p)
    local qx, qy, qz = E.pos(q)
    local tx, tz = qx - x, qz - z
    local tl = math.max(1, math.sqrt(tx * tx + tz * tz))
    tx, tz = tx / tl, tz / tl
    local cand = {}
    for k = 0, 11 do
        local a = k * math.pi / 6
        local dx, dz = math.cos(a), math.sin(a)
        local side = math.abs(dx * (-tz) + dz * tx)           -- вбок от линии — лучше (обойти столб)
        for _, d in ipairs(SPOT_DISTS) do
            local cx, cz = x + dx * d, z + dz * d
            if clear_between(cx, y, cz, qx, qy, qz) then
                cand[#cand + 1] = { cx, cz, side - d / 700 - math.max(0, dx * tx + dz * tz) * 0.3 }
            end
        end
    end
    table.sort(cand, function(a, b) return a[3] > b[3] end)
    local id = E.id(p)
    for i = 1, math.min(6, #cand) do
        ai.lock(id, N.STATE.move_to, SPOT_TIMEOUT + 0.5)
        pcall(E.set_state, p, N.STATE.move_to)
        bp.navigator.manage(p, SPOT_TIMEOUT + 1, "activity")
        if bp.navigator.go(p, cand[i][1], y, cand[i][2], true) then
            run.moving = run.moving or {}
            run.moving[id] = { t = clock, ran = false }
            run.repositions = (run.repositions or 0) + 1
            return true
        end
        ai.unlock(id)
    end
    return false
end

-- пуля противника прошла рядом с бойцом — подавление (ядро: событие npc_shot)
events.on("npc_shot", function(ev)
    if not next(runs) or not ev.dx then return end
    local l = math.sqrt(ev.dx * ev.dx + ev.dy * ev.dy + ev.dz * ev.dz)
    if l < 1e-6 then return end
    local dx, dy, dz = ev.dx / l, ev.dy / l, ev.dz / l
    for _, run in pairs(runs) do
        for _, gr in ipairs(run.groups) do
            for _, u in ipairs(gr.units) do
                if u.id ~= ev.shooter then
                    local p = E.get(u.id)
                    if p and not E.dead(p) then
                        local x, y, z = E.pos(p)
                        local rx, ry, rz = x - ev.x, y + 120 - ev.y, z - ev.z
                        local along = rx * dx + ry * dy + rz * dz
                        if along > 0 then
                            local cx, cy, cz = rx - dx * along, ry - dy * along, rz - dz * along
                            if cx * cx + cy * cy + cz * cz < SUPPRESS_NEAR * SUPPRESS_NEAR then
                                run.supp = run.supp or {}
                                run.supp[u.id] = math.min(2, (run.supp[u.id] or 0) + SUPPRESS_ADD)
                            end
                        end
                    end
                end
            end
        end
    end
end)

-- в укрытие от противника q: точка по геометрии (bp.fighters.find_cover), бег под замком состояния
local function go_cover(run, p, q, full)
    if not (ai and ai.lock and bp.navigator and bp.fighters and bp.fighters.find_cover) then return false end
    local x, y, z = E.pos(p)
    local qx, qy, qz = E.pos(q)
    local f = { x = x, y = y, z = z, id = E.id(p) }
    local ok, cand = pcall(bp.fighters.find_cover, f, qx, qy, qz, full, E.id(q))
    if not ok or not cand or #cand == 0 then return false end
    local id = E.id(p)
    for i = 1, math.min(6, #cand) do
        ai.lock(id, N.STATE.move_to, SPOT_TIMEOUT + 0.5)
        pcall(E.set_state, p, N.STATE.move_to)
        bp.navigator.manage(p, SPOT_TIMEOUT + 1, "activity")
        if bp.navigator.go(p, cand[i][1], y, cand[i][2], true) then
            run.u = run.u or {}
            run.u[id] = { mode = "cover_go", t = clock, ran = false, peek = cand[i][4] }
            run.covers = (run.covers or 0) + 1
            return true
        end
        ai.unlock(id)
    end
    return false
end

-- точка рядом, откуда противник виден (обойти столб / угол); путь навигатора (боевая программа — его путь)
local function los_spot(p, q)
    local x, y, z = E.pos(p)
    local qx, qy, qz = E.pos(q)
    local tx, tz = qx - x, qz - z
    local tl = math.max(1, math.sqrt(tx * tx + tz * tz))
    tx, tz = tx / tl, tz / tl
    local cand = {}
    for k = 0, 11 do
        local a = k * math.pi / 6
        local dx, dz = math.cos(a), math.sin(a)
        local side = math.abs(dx * (-tz) + dz * tx)
        for _, d in ipairs(SPOT_DISTS) do
            local cx, cz = x + dx * d, z + dz * d
            if clear_between(cx, y, cz, qx, qy, qz) then
                cand[#cand + 1] = { cx, cz, side - d / 700 - math.max(0, dx * tx + dz * tz) * 0.3 }
            end
        end
    end
    table.sort(cand, function(a, b) return a[3] > b[3] end)
    for i = 1, math.min(6, #cand) do
        if bp.navigator.go(p, cand[i][1], y, cand[i][2], true) then return true end
    end
    return false
end

-- укрытие от противника по геометрии (bp.fighters.find_cover); full — не видно и стоя
local function cover_spot(p, q, full)
    if not (bp.fighters and bp.fighters.find_cover) then return false end
    local x, y, z = E.pos(p)
    local qx, qy, qz = E.pos(q)
    local ok, cand = pcall(bp.fighters.find_cover, { x = x, y = y, z = z, id = E.id(p) }, qx, qy, qz, full, E.id(q))
    if not ok or not cand then return false end
    for i = 1, math.min(6, #cand) do
        if bp.navigator.go(p, cand[i][1], y, cand[i][2], true) then return true end
    end
    return false
end

local function rnd(r) return r[1] + math.random() * (r[2] - r[1]) end

-- ГЛАВНОЕ: боевая программа бойца активности (ядро зовёт, когда игре нужна новая — вместо её беготни по узлам).
-- Стреляет игра сама (FireFrame), пока боец в атаке и видит цель; здесь — куда идти и сколько стоять.
--   укрытие («hide»): сидит, присев, пока прижат огнём / не вышло время;
--   выглянул («peek»): стоит и стреляет кусками по 1.5 с; не видит противника — перебежка туда, откуда видно;
--     постреляли / прижали — в укрытие (прижат — в полное);
--   бежит в укрытие («cover_go»): программа кончилась — значит, добежал.
local function plan(run, p, best)
    local id = E.id(p)
    run.u = run.u or {}
    run.supp = run.supp or {}
    run.seen_t = run.seen_t or {}
    local u = run.u[id]
    if not u then u = { mode = "peek", until_ = clock + rnd(PEEK_TIME) }; run.u[id] = u end
    local supp = run.supp[id] or 0
    local seen = run.seen_t[id] and clock - run.seen_t[id] < 1.0
    if u.mode == "cover_go" then
        u.mode = "hide"
        u.until_ = clock + rnd(HIDE_TIME) + (supp >= SUPPRESSED and 2 or 0)
    end
    if u.mode == "hide" then
        if clock < u.until_ or (supp >= SUPPRESSED and clock < u.until_ + 8) then
            ai.stand(p, 1.0, true)                                -- сидит в укрытии
            return true
        end
        u.mode, u.until_ = "peek", clock + rnd(PEEK_TIME)
        run.peeks = (run.peeks or 0) + 1
    end
    -- выглянул: постреляли / прижали — в укрытие
    if supp >= SUPPRESSED or clock >= u.until_ then
        if cover_spot(p, best, supp >= SUPPRESSED) then
            u.mode, u.t = "cover_go", clock
            run.covers = (run.covers or 0) + 1
            return true
        end
        u.until_ = clock + PEEK_TIME[1]                           -- укрыться негде — стрелять дальше
    end
    -- не видит противника (столб, угол) — туда, откуда видно
    if not seen and clock - (u.spot_t or 0) > 2 then
        u.spot_t = clock
        if los_spot(p, best) then run.repositions = (run.repositions or 0) + 1; return true end
    end
    ai.stand(p, 1.5, false)                                       -- стоять и стрелять
    return true
end

-- бойцы и их цели (раз в REFRESH): фракция, кого можно считать врагом, видит ли противника, в бою ли
local function keep_fighting(run)
    local groups = {}
    for gi in ipairs(run.groups) do
        groups[gi] = alive_units(run, gi)
        for _, p in ipairs(groups[gi]) do
            if mem.read(p + K.entity.side, "u8") ~= run.groups[gi].ai_side then
                E.set_side(p, run.groups[gi].ai_side)             -- кто-то сменил (обида, мод) — вернуть
                run.side_fixes = (run.side_fixes or 0) + 1
            end
        end
    end
    run.supp = run.supp or {}
    run.seen_t = run.seen_t or {}
    run.target = run.target or {}
    for gi, list in ipairs(groups) do
        for _, p in ipairs(list) do
            local pid = E.id(p)
            local x, _, z = E.pos(p)
            local best, bd
            local allowed, allow_list = {}, {}
            for gj, other in ipairs(groups) do
                if gj ~= gi then
                    for _, q in ipairs(other) do
                        local qid = E.id(q)
                        allowed[qid] = true; allow_list[#allow_list + 1] = qid
                        local qx, _, qz = E.pos(q)
                        local d = (qx - x) ^ 2 + (qz - z) ^ 2
                        if not bd or d < bd then best, bd = q, d end
                    end
                end
            end
            if run.groups[gi].hostile_player and bp.player.ptr() then
                local sid = E.id(bp.player.ptr()); allowed[sid] = true; allow_list[#allow_list + 1] = sid
            end
            if ai and ai.allow_enemies then pcall(ai.allow_enemies, pid, allow_list) end
            if ai and ai.script then pcall(ai.script, pid, true) end
            for _, eid in ipairs(N.enemies(p)) do
                if not allowed[eid] then pcall(N.forget_enemy, p, eid) end
            end
            local supp = run.supp[pid] or 0
            if supp > 0 then run.supp[pid] = math.max(0, supp - SUPPRESS_DECAY * REFRESH) end
            run.target[pid] = best
            if best then
                if not N.has_enemy(p, E.id(best)) then pcall(E.set_enemy, p, best) end
                if perceive(p, best) then run.seen_t[pid] = clock end
                local st = N.state(p)
                if st ~= N.STATE.combat then pcall(N.fight, p, best) end   -- в бою — атака (её программу даёт plan)
            end
        end
    end
    return groups
end

-- ядро: игре нужна боевая программа бойца — решаем мы
events.on("attack_plan", function(ev)
    local aid = units_of[ev.id]
    local run = aid and runs[aid]
    if not run then return end
    local p = E.get(ev.id)
    local best = run.target and run.target[ev.id]
    if not p or not best or not E.valid(best) or E.dead(best) then return end
    local ok, res = pcall(plan, run, p, best)
    if ok and res then ev.handled = true
    elseif not ok then trace("план боя #%d: %s", ev.id, tostring(res)) end
end)

local refresh_acc = 0
events.on("frame", function(dt)
    dt = dt or 0
    clock = clock + dt
    if not loaded then ensure_loaded() end
    refresh_acc = refresh_acc + dt
    if refresh_acc >= REFRESH and next(runs) then
        refresh_acc = 0
        for _, run in pairs(runs) do pcall(keep_fighting, run) end
    end
    acc = acc + dt
    if acc < TICK then return end
    local step = acc
    acc = 0
    if not bp.player.ptr() then return end
    pool_t = pool_t + step
    if pool_t > 20 then pool_t = 0; pcall(learn_sids) end
    -- идущие
    local px, _, pz = sol_pos()
    for id, run in pairs(runs) do
        local a = M.get(id)
        if not a then finish(id, "удалена")
        else
            local groups = keep_fighting(run)
            local sides_alive = 0
            for _, list in ipairs(groups) do if #list > 0 then sides_alive = sides_alive + 1 end end
            local d = px and math.sqrt((px - a.x) ^ 2 + (pz - a.z) ^ 2) or 1e9
            if sides_alive <= 1 then finish(id, "одна сторона победила")
            elseif clock - run.t > (a.duration or 300) then finish(id, "вышло время")
            elseif d > CLEANUP_FAR then finish(id, "Сол ушёл далеко") end
        end
    end
    -- запуск по условиям
    check_acc = check_acc + step
    if check_acc >= CHECK then
        check_acc = 0
        for _, a in ipairs(data.list) do
            if a.enabled and can_start(a) and math.random() < (a.chance or 0.5) then M.start(a.id, true) end
        end
    end
end)
events.on("game_start", function()
    for id in pairs(runs) do finish(id, "новая игра") end
    runs = {}
end)

-- ---------------------------------------------------------------- API для редактора
function M.list() ensure_loaded(); return data.list end
function M.get(id) ensure_loaded(); for _, a in ipairs(data.list) do if a.id == id then return a end end return nil end
function M.add(a)
    ensure_loaded()
    a.id = a.id or ("act" .. os.time() .. math.random(100, 999))
    data.list[#data.list + 1] = a
    M.save()
    return a
end
function M.remove(id)
    M.stop(id)
    for i, a in ipairs(data.list) do if a.id == id then table.remove(data.list, i); break end end
    M.save()
end
function M.why(id)
    local a = M.get(id)
    if not a then return "нет" end
    if runs[id] then
        local run = runs[id]
        local s = {}
        for gi in ipairs(run.groups) do s[#s + 1] = #alive_units(run, gi) end
        return ("идёт %.0f с, живых %s"):format(clock - run.t, table.concat(s, " / "))
    end
    local ok, why = can_start(a, true)
    return ok and (a.enabled and "ждёт случая (раз в минуту)" or "готова (выключена)") or why
end
function M.stats() return stats end
-- боец идущей активности? (его не трогают мод police, бойцы ядра, мозг мирных)
function M.is_unit(p)
    if not p then return false end
    -- номер сущности (до 4096) или указатель на неё (в Lua тоже число — различать по величине)
    local id = (type(p) == "number" and p < 0x10000) and p or E.id(p)
    return units_of[id] ~= nil and runs[units_of[id]] ~= nil
end

console.register("ACT", function(args)
    local w = {}
    for x in (args or ""):gmatch("%S+") do w[#w + 1] = x end
    if w[1] == "start" and w[2] then local ok, why = M.start(w[2], true); return ok and "запущена" or tostring(why) end
    if w[1] == "stop" and w[2] then return M.stop(w[2]) and "остановлена" or "не шла" end
    local out = {}
    for _, a in ipairs(data.list) do out[#out + 1] = ("%s «%s»: %s"):format(a.id, a.name or "?", M.why(a.id)) end
    return ("ACT start|stop <id> — активностей %d (запусков %d, бойцов создано %d)%s%s"):format(#data.list, stats.started,
        stats.spawned, #out > 0 and "; " or "", table.concat(out, "; "))
end)

return M
