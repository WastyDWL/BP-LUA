-- Взгляд: NPC поворачивает голову к тому, что заметил (сначала голова, корпус — потом, если надо).
--   bp.look.at(p, x, y, z)   — смотреть на точку (каждый кадр плавно доворачивает, не больше MAX_YAW от корпуса)
--   bp.look.stop(p)          — плавно вернуть голову и отпустить
--   bp.look.ready(p)         — для этого NPC калибровка есть
-- Как поворачивается голова, в данных нет: углы костей приходят записями tMorphParams (pose.add — прибавить к углам
-- записи), а какая запись — голова, какая из трёх осей — «поворот вбок» и какая ось кости головы — «лицо», зависит от
-- скелета (у разных моделей — разное: 12, 13, 22 записи). Поэтому ядро калибруется само, ПО ТИПУ СКЕЛЕТА (число костей,
-- pose.head_axes 10-е значение): берёт NPC этого типа, по очереди чуть поворачивает каждую запись по каждой оси и
-- смотрит по кости головы (pose.head_axes), что поворачивает голову вбок, не трогая корпус (pose.facing) и не сдвигая
-- саму голову (это — спина / плечи). Результат — save/look_cal.lua.
-- Консоль: LOOK — состояние, LOOK cal — калибровать ближайшего заново, LOOK test — ближайший смотрит на Сола 5 с.
local M = {}
local E = require("bp.entity")

local FILE = "look_cal.lua"
local MAX_YAW = 1.2           -- рад (~70°): дальше голова не поворачивается — тогда пусть поворачивается корпус
local SPEED = 4.0             -- рад/с: как быстро доворачивает
local TEST = 0.4              -- рад: пробный поворот записи при калибровке
local WAIT = 0.12             -- с: ждать отрисовки после пробы
local RETRY = 120             -- с: не вышло — этот тип не пробовать столько

local job, job_id = nil, nil    -- калибровка (сопрограмма по кадрам)
local job_wait = 0
local function wait(t) job_wait = t; coroutine.yield() end
local cals = {}               -- [тип скелета] = { entry, axis, gain, fwd, sign, q } или { bad = n }
local looks = {}              -- [id] = { p, tx, ty, tz, cur, stop }
local failed_t = {}           -- [тип] = когда не вышло

local load_ok = false
do
    local chunk = love and love.filesystem and love.filesystem.load(FILE)
    local ok, t = false, nil
    if chunk then ok, t = pcall(chunk) end
    if ok and type(t) == "table" then
        if not t.entry then cals = t end                   -- старый формат (одна на всех) — забыть
        load_ok = true
    else
        load_ok = not (love and love.filesystem and love.filesystem.getInfo and love.filesystem.getInfo(FILE))
    end
end
local function save()
    if not (love and love.filesystem) or not load_ok then return end
    local out = { "return {" }
    for k, c in pairs(cals) do
        if c.bad then
            out[#out + 1] = ("  [%d] = { bad = %d },"):format(k, c.bad)
        else
            out[#out + 1] = ("  [%d] = { entry = %d, axis = %d, gain = %.4f, fwd = %d, sign = %d, q = %.3f },")
                :format(k, c.entry, c.axis, c.gain, c.fwd, c.sign, c.q or 0)
        end
    end
    out[#out + 1] = "}"
    love.filesystem.write(FILE, table.concat(out, "\n") .. "\n")
end

local function wrap(a)
    while a > math.pi do a = a - 2 * math.pi end
    while a < -math.pi do a = a + 2 * math.pi end
    return a
end

-- тип скелета NPC (число костей) или nil, если не рисуется
local function skel_type(id)
    local r = { pcall(pose.head_axes, id) }
    if not r[1] or not r[2] then return nil end
    return r[11]                                              -- старое ядро (без числа костей) — nil: не калибруем
end

-- где голова (точка сустава): поворот самой головы её не сдвигает, поворот спины / шеи — сдвигает
local function head_pos(id)
    local ok, _, _, hx, hy, hz = pcall(pose.facing, id)
    if not ok or not hx then return nil end
    local p = E.get(id)
    if not p then return nil end
    local x, y, z = E.pos(p)
    return hx - x, hy - y, hz - z
end

-- курс корпуса (рад, atan2(z, x)) — по скелету
local function body_yaw(id)
    local ok, fx, fz = pcall(pose.facing, id)
    if not ok or not fx then return nil end
    if bp.brain and bp.brain.facing_sign and bp.brain.facing_sign() < 0 then fx, fz = -fx, -fz end
    return math.atan(fz, fx)
end

-- стоит ли NPC (за t с сдвинулся меньше 4 см и повернулся меньше 0.04 рад)
local function still_for(p, id, t)
    local x0, _, z0 = E.pos(p); local b0 = body_yaw(id)
    wait(t)
    if not E.valid(p) or E.id(p) ~= id then return false end
    local x1, _, z1 = E.pos(p); local b1 = body_yaw(id)
    return b0 and b1 and (x1 - x0) ^ 2 + (z1 - z0) ^ 2 < 16 and math.abs(wrap(b1 - b0)) < 0.04
end

-- курс и наклон лица по кости головы: ось k со знаком sign
local function head_dir(id, k, sign)
    local ok, a1, a2, a3, b1, b2, b3, c1, c2, c3 = pcall(pose.head_axes, id)
    if not ok or not a1 then return nil end
    local ax = ({ { a1, a2, a3 }, { b1, b2, b3 }, { c1, c2, c3 } })[k]
    local x, y, z = ax[1] * sign, ax[2] * sign, ax[3] * sign
    return math.atan(z, x), y, math.sqrt(x * x + z * z)
end

-- ---------------------------------------------------------------- калибровка (сопрограмма по кадрам)

local function calibrate(p, force)
    local id = E.id(p)
    local log1 = function(fmt, ...) log.info("[look] " .. fmt:format(...)) end
    local key = skel_type(id)
    if not key then log1("#%d не рисуется — отложено", id); return end
    local old = cals[key]
    if old and not old.bad then pcall(pose.unset, id, old.entry) end      -- свой поворот не мерить
    looks[id] = nil
    wait(WAIT)
    local fail = function(why, ...)
        log1("#%d (скелет %d): " .. why, id, key, ...)
        failed_t[key] = os.clock()
        local c = cals[key]
        if not c or c.bad then cals[key] = { bad = ((c and c.bad) or 0) + 1 }; save() end
    end
    -- 1) какая ось кости головы — «лицо»: та, что по горизонтали совпадает с курсом корпуса
    local by = body_yaw(id)
    if not by then log1("#%d не рисуется — отложено", id); return end
    local best, bk, bs = -1, nil, nil
    for k = 1, 3 do
        for _, sg in ipairs({ 1, -1 }) do
            local hy, _, horiz = head_dir(id, k, sg)
            if hy then
                local score = math.cos(wrap(hy - by)) * horiz
                if score > best then best, bk, bs = score, k, sg end
            end
        end
    end
    if not bk or best < 0.9 then log1("#%d: ось лица не ясна (%.2f) — голова повёрнута, позже", id, best); return end
    if not still_for(p, id, 0.5) then log1("#%d ходит — нужен стоящий / сидящий", id); return "moving" end
    -- 2) сколько записей у позы
    pose.watch(id); wait(WAIT)
    local last = pose.last()
    pose.watch(nil)
    local count = math.min(last and last.count or 0, 64)
    if count <= 0 then return fail("записей позы нет") end
    log1("#%d (скелет %d): ось лица %d%s (%.2f), записей позы %d — перебираю", id, key, bk, bs > 0 and "+" or "-", best, count)
    -- 3) перебор: что поворачивает голову вбок, не трогая корпус, не кивая и не сдвигая голову
    local all, shaky = {}, 0
    for e = 0, count - 1 do
        for axis = 1, 3 do
            local h0, y0, b0, qx, qy, qz, h1, y1, b1, rx, ry, rz
            for _ = 1, 4 do
                if not E.valid(p) or E.dead(p) or E.id(p) ~= id then log1("NPC пропал — прервано"); return "moving" end
                local px0, _, pz0 = E.pos(p)
                h0, y0 = head_dir(id, bk, bs); b0 = body_yaw(id); qx, qy, qz = head_pos(id)
                local v = { 0, 0, 0 }; v[axis] = TEST
                pose.add(id, e, v[1], v[2], v[3]); wait(WAIT)
                h1, y1 = head_dir(id, bk, bs); b1 = body_yaw(id); rx, ry, rz = head_pos(id)
                pose.unset(id, e); wait(WAIT)
                local px1, _, pz1 = E.pos(p)
                if (px1 - px0) ^ 2 + (pz1 - pz0) ^ 2 < 16 then break end   -- стоял — проба честная
                shaky = shaky + 1
                h0 = nil
                if shaky > 12 then log1("#%d пошёл — прервано", id); return "moving" end
            end
            if h0 and h1 and b0 and b1 then
                local dh = wrap(h1 - h0)
                local db = math.abs(wrap(b1 - b0))
                local moved = (qx and rx) and math.sqrt((rx - qx) ^ 2 + (ry - qy) ^ 2 + (rz - qz) ^ 2) or 0
                local score = math.abs(dh) - 2 * db - math.abs(y1 - y0) - moved / 25
                all[#all + 1] = { e = e, axis = axis, dh = dh, db = db, dy = y1 - y0, moved = moved, score = score }
            end
        end
    end
    table.sort(all, function(a, b) return a.score > b.score end)
    for i = 1, math.min(4, #all) do
        local a = all[i]
        log1("  запись %d ось %d: голова %+.2f, корпус %.2f, кивок %+.2f, сдвиг %.0f см -> %.2f", a.e, a.axis, a.dh, a.db, a.dy, a.moved, a.score)
    end
    local f = all[1]
    if not f or f.score < 0.15 then return fail("поворот головы не нашёлся") end
    local q = best * math.min(1, f.score / 0.3)
    if old and not old.bad and not force and (old.q or 0) > q then
        log1("новая калибровка хуже прежней (%.2f < %.2f) — оставляю", q, old.q or 0); return
    end
    cals[key] = { entry = f.e, axis = f.axis, gain = f.dh / TEST, fwd = bk, sign = bs, q = q }
    save()
    log1("скелет %d готов: запись %d, ось %d, %.2f рад головы на 1 рад угла", key, f.e, f.axis, f.dh / TEST)
end

local tried = {}              -- [id] = когда пробовали (ходил / не вышло)
local function start_cal(p, force)
    job_id = E.id(p)
    tried[job_id] = os.clock()
    job = coroutine.create(function()
        local ok, err = pcall(calibrate, p, force)
        if not ok then log.info("[look] " .. tostring(err)) end
    end)
    job_wait = 0
end

-- кто этого типа скелета рядом с Солом и ещё не пробовался — на нём калибровать
local function candidate_of(key)
    local pl = bp.player.ptr()
    if not pl then return nil end
    for _, p in E.each("enpc") do
        local id = E.id(p)
        if not E.dead(p) and E.is_unit(p) and not E.in_vehicle(p) and (not tried[id] or os.clock() - tried[id] > 30) then
            local ok, d = pcall(E.distance, p, pl)
            if ok and d < 2500 and skel_type(id) == key then return p end
        end
    end
    return nil
end
local need = {}               -- [тип] = true — кому-то этого типа нужен взгляд

-- ближайший рисующийся NPC рядом с Солом (для LOOK cal / test)
local function nearest()
    local pl = bp.player.ptr()
    if not pl then return nil end
    local best, bd
    for _, p in E.each("enpc") do
        if not E.dead(p) and E.is_unit(p) and not E.in_vehicle(p) and skel_type(E.id(p)) then
            local ok, d = pcall(E.distance, p, pl)
            if ok and d < 2000 and (not bd or d < bd) then best, bd = p, d end
        end
    end
    return best
end

-- ---------------------------------------------------------------- API
function M.ready(p)
    local key = p and skel_type(E.id(p))
    local c = key and cals[key]
    return c ~= nil and not c.bad
end

function M.at(p, x, y, z)
    if not p or not E.valid(p) then return end
    local id = E.id(p)
    local l = looks[id] or { cur = 0 }
    l.tx, l.ty, l.tz, l.stop, l.p = x, y, z, nil, p
    looks[id] = l
end

function M.stop(p)
    if not p then return end
    local l = looks[E.id(p)]
    if l then l.stop = true end
end

-- ---------------------------------------------------------------- кадр
events.on("frame", function(dt)
    dt = dt or 0
    if job then
        job_wait = job_wait - dt
        if job_wait <= 0 then
            local ok = coroutine.resume(job)
            if not ok or coroutine.status(job) == "dead" then job, job_id = nil, nil end
        end
    end
    if not job then
        for key in pairs(need) do
            local c = candidate_of(key)
            if c then start_cal(c) end
            need[key] = nil
            break
        end
    end
    for id, l in pairs(looks) do
        local p = l.p
        local key = skel_type(id)
        local c = key and cals[key]
        if not p or not E.valid(p) or E.dead(p) or E.id(p) ~= id then
            if l.entry then pcall(pose.unset, id, l.entry) end
            looks[id] = nil
        elseif id == job_id then
            -- идёт калибровка на нём — не трогать
        elseif not key then
            -- не рисуется — подождать
        elseif not c then
            -- тип ещё не калиброван — заявка (калибровка — на стоящем NPC этого типа)
            if not failed_t[key] or os.clock() - failed_t[key] > RETRY then need[key] = true end
            if l.stop then looks[id] = nil end
        elseif c.bad then
            if c.bad < 3 and (not failed_t[key] or os.clock() - failed_t[key] > RETRY) then need[key] = true end
            if l.stop then looks[id] = nil end
        else
            local want = 0
            if not l.stop then
                local by = body_yaw(id)
                if by then
                    local x, _, z = E.pos(p)
                    want = math.max(-MAX_YAW, math.min(MAX_YAW, wrap(math.atan(l.tz - z, l.tx - x) - by)))
                else
                    want = l.cur
                end
            end
            l.cur = l.cur + math.max(-SPEED * dt, math.min(SPEED * dt, want - l.cur))
            if l.stop and math.abs(l.cur) < 0.02 then
                pcall(pose.unset, id, c.entry); looks[id] = nil
            else
                local v = { 0, 0, 0 }
                v[c.axis] = l.cur / c.gain
                l.entry = c.entry
                pcall(pose.add, id, c.entry, v[1], v[2], v[3])
            end
        end
    end
end)
events.on("game_start", function()
    for id, l in pairs(looks) do if l.entry then pcall(pose.unset, id, l.entry) end end
    looks = {}
end)

console.register("LOOK", function(args)
    local cmd = (args or ""):lower():match("%S+") or ""
    if cmd == "cal" then
        local p = nearest()
        if not p then return "рядом (20 м) нет NPC, который рисуется" end
        if job then return "уже идёт калибровка" end
        start_cal(p, true)
        return ("калибрую #%d (скелет %d, ~10–25 с, голова будет дёргаться) — итог в журнале [look]")
            :format(E.id(p), skel_type(E.id(p)) or -1)
    elseif cmd == "test" then
        local pl = bp.player.ptr()
        local p = nearest()
        if not pl or not p then return "некого" end
        local x, y, z = E.pos(pl)
        M.at(p, x, y, z)
        local t0 = 0
        local h; h = function(dt)
            t0 = t0 + (dt or 0)
            if t0 > 5 then M.stop(p); events.off("frame", h) end
        end
        events.on("frame", h)
        return ("#%d (скелет %d) смотрит на Сола 5 с%s"):format(E.id(p), skel_type(E.id(p)) or -1,
            M.ready(p) and "" or " (сначала калибровка)")
    end
    local out, n = {}, 0
    for _ in pairs(looks) do n = n + 1 end
    for k, c in pairs(cals) do
        out[#out + 1] = c.bad and ("скелет %d: не вышло ×%d"):format(k, c.bad)
            or ("скелет %d: запись %d, ось %d, %.2f"):format(k, c.entry, c.axis, c.gain)
    end
    return ("%s%s; смотрят сейчас %d"):format(job and "идёт калибровка; " or "",
        #out > 0 and table.concat(out, "; ") or "калибровок нет (будут сами при первом взгляде)", n)
end)

return M
