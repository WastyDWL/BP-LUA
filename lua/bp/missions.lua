-- Миссии игры (вкладка «Миссии»). game.dll!missionGetPointer() — 0x80 записей по 0x41D0 байт:
--   +0 занята (≠0), +4 номер миссии, +8 число подзадач, +0xC флаги (0x2 — удалена: подвкладка «Удалённые»),
--   подзадачи с +0x10, шаг 0x41C: +0 флаги, +4/+8/+0xC float — точка цели (по ней компас пишет расстояние),
--   +0x10 локация, +0x14 char* текст подзадачи (cp1251), +0x18.. служебные числа.
--   Флаги миссии: 0x1 — «Расследование» (сюжетная), без него — «Ресурс» (побочная), 0x2 — «Удалённые».
-- Активная подзадача — missionGetActive(&номер, &подзадача), выбрать — missionSetActive(номер, подзадача).
local M = {}
local COUNT, SIZE, SUB0, SUBSZ = 0x80, 0x41D0, 0x10, 0x41C
M.LAYOUT = { count = COUNT, size = SIZE, sub0 = SUB0, sub_size = SUBSZ }

-- Записи как есть: { {slot, id, subs, flags, removed, base}, … }
function M.raw()
    local base = bp.game.missionGetPointer()
    local out = {}
    if not base or base == 0 then return out end
    for k = 0, COUNT - 1 do
        local e = base + k * SIZE
        if mem.read(e, "u32") ~= 0 then
            local flags = mem.read(e + 0xC, "u32")
            out[#out + 1] = { slot = k, id = mem.read(e + 4, "i32"), subs = mem.read(e + 8, "i32"), flags = flags,
                              removed = (flags & 2) ~= 0, base = e }
        end
    end
    return out
end

-- Миссии с текстами: { {id, slot, story, removed, subs = { {index, text, x, y, z}, … }}, … }
-- В конце — задания модов (M.mod_add): id < 0, поле mod = ключ, story = false (побочные).
local mod_list
function M.list()
    local out = {}
    for _, e in ipairs(M.raw()) do
        local m = { id = e.id, slot = e.slot, flags = e.flags, story = (e.flags & 1) ~= 0, removed = e.removed, subs = {} }
        for k = 0, math.min(e.subs, 32) - 1 do
            local sb = e.base + SUB0 + k * SUBSZ
            local tp = mem.read(sb + 0x14, "u32")
            local ok, txt = false, nil
            if tp ~= 0 then ok, txt = pcall(mem.read_string, tp, 2000) end
            local x, y, z = table.unpack(mem.read(sb + 4, "f32", 3))
            m.subs[#m.subs + 1] = { index = k, text = ok and txt and console.decode(txt) or "", x = x, y = y, z = z,
                                    flags = mem.read(sb, "u32") }
        end
        out[#out + 1] = m
    end
    mod_list(out)
    return out
end

local act_buf
local mod_active = nil                  -- id отслеживаемого задания мода (< 0) или nil
function M.active()
    if mod_active then
        local m = mods_load()[-mod_active]
        return mod_active, m and #(m.done or {}) or 0
    end
    act_buf = act_buf or mem.alloc(8)
    mem.write(act_buf, "i32", -1, -1)
    bp.game.missionGetActive(act_buf, act_buf + 4)
    return mem.read(act_buf, "i32"), mem.read(act_buf + 4, "i32")
end
local track
function M.set_active(id, sub)
    if id and id < 0 then mod_active = id; track(); return end
    if mod_active then pcall(bp.map.clear_target) end
    mod_active = nil
    bp.game.missionSetActive(id, sub or 0)
end

-- Точка цели активной подзадачи (как у компаса игры): {x, y, z} или nil (нет активной или у неё нет точки)
local mod_point
function M.active_point()
    if mod_active then return mod_point(mod_active) end
    local id, sub = M.active()
    if not id or id < 0 then return nil end
    for _, e in ipairs(M.raw()) do
        if e.id == id and sub >= 0 and sub < e.subs then
            local x, y, z = table.unpack(mem.read(e.base + SUB0 + sub * SUBSZ + 4, "f32", 3))
            if x ~= x or (x == 0 and z == 0) then return nil end
            return { x = x, y = y, z = z }
        end
    end
end

-- ---------------------------------------------------------------- задания модов
-- Своих миссий в базу игры мод добавить не может, поэтому у ядра свой список (как bp.moditems). Окно миссий
-- (modern_ui) показывает их среди побочных; «Отслеживать» ставит цель компаса и радара (bp.map.set_target).
--
--   bp.missions.mod_add("car_thief", { title = "Угонщик", text = "Пригнать «Гелиос»", x = …, z = … (необязательно),
--                                      track = true (сразу отслеживать) })
--   bp.missions.mod_set_point("car_thief", x, z) / (nil) — сменить или убрать точку цели
--   bp.missions.mod_remove("car_thief" [, "сообщение"]);  bp.missions.mod_get("car_thief") -> запись или nil
-- Хранятся в bp-lua/save/modmissions.lua; событие "missions_changed".
local function mod_id(i) return -i end
-- список — в данных текущего сохранения (bp.state): у каждого сохранения свои задания, новая игра — пусто
local function mods_load()
    local st = bp.state.get("missions")
    if type(st.list) ~= "table" then st.list = {} end
    return st.list
end
local function mods_save()
    for i, m in ipairs(mods_load()) do m.tracked = mod_id(i) == mod_active end
    if events and events.emit then events.emit("missions_changed") end
end
local function mods_index(key)
    for i, m in ipairs(mods_load()) do if m.key == key then return i, m end end
end

function mod_list(out)
    for i, m in ipairs(mods_load()) do
        local subs = {}
        for k, t in ipairs(m.done or {}) do                  -- пройденные шаги (mod_step)
            subs[#subs + 1] = { index = k - 1, text = t .. " — выполнено", x = nil, y = 0, z = nil, flags = 0, done = true }
        end
        local text = m.text or ""
        if #subs == 0 and m.title and m.title ~= "" then text = m.title .. ": " .. text end
        subs[#subs + 1] = { index = #subs, text = text, x = m.x, y = 0, z = m.z, flags = 0 }
        out[#out + 1] = { id = mod_id(i), mod = m.key, story = false, removed = false, flags = 0, subs = subs }
    end
end
function mod_point(id)
    local m = mods_load()[-id]
    if not m or not m.x then return nil end
    return { x = m.x, y = 0, z = m.z }
end
-- держать цель компаса на отслеживаемом задании мода
function track()
    local p = mod_active and mod_point(mod_active)
    if p then pcall(bp.map.set_target, p.x, p.z) end
end

function M.mod_get(key) local _, m = mods_index(key); return m end
function M.mod_add(key, o)
    local i, m = mods_index(key)
    if not m then local t = mods_load(); m = { key = key }; t[#t + 1] = m; i = #t end
    m.title, m.text, m.x, m.z = o.title or m.title, o.text or m.text, o.x, o.z
    m.done = nil                                          -- новое задание — с первого шага
    if o.track then mod_active = mod_id(i); track()
    elseif mod_active == mod_id(i) then
        if m.x then track() else pcall(bp.map.clear_target); mod_active = nil end
    end
    mods_save()
    pcall(bp.message, "Новое задание: " .. ((m.title and m.title ~= "") and (m.title .. ". ") or "") .. (m.text or ""), true)
    return mod_id(i)
end
-- Следующий шаг задания: текущий отмечается выполненным («— выполнено» в списке подзадач), новый — текущий:
--   bp.missions.mod_step("car_thief", { text = "Пригнать машину угонщику", x = …, z = …, track = true })
function M.mod_step(key, o)
    local i, m = mods_index(key)
    if not m then return M.mod_add(key, o) end
    m.done = m.done or {}
    m.done[#m.done + 1] = m.text or ""
    m.text, m.x, m.z = o.text or m.text, o.x, o.z
    if o.track then mod_active = mod_id(i); track()
    elseif mod_active == mod_id(i) then
        if m.x then track() else pcall(bp.map.clear_target) end
    end
    mods_save()
    pcall(bp.message, "Задание обновлено: " .. (m.text or ""), true)
    return mod_id(i)
end
function M.mod_set_point(key, x, z)
    local i, m = mods_index(key)
    if not m then return end
    m.x, m.z = x, z
    if mod_active == mod_id(i) then
        if x then track() else pcall(bp.map.clear_target) end
    end
    mods_save()
end
function M.mod_remove(key, msg)
    local i = mods_index(key)
    if not i then return end
    local was = mod_active == mod_id(i)
    local list = mods_load()
    local act_key = mod_active and list[-mod_active] and list[-mod_active].key
    table.remove(list, i)
    mod_active = nil
    if act_key and not was then local j = mods_index(act_key); mod_active = j and mod_id(j) end   -- номера сдвинулись
    if was then pcall(bp.map.clear_target) end
    mods_save()
    if msg then pcall(bp.message, msg, true) end
end

-- после загрузки: вернуть отслеживание; цель компаса игра сбрасывает при смене миссии — ставим заново
local tick, restored = 0, false
if events and events.on then
    events.on("frame", function(dt)
        if not restored then
            restored = true
            for i, m in ipairs(mods_load()) do if m.tracked then mod_active = mod_id(i) end end
        end
        tick = tick + (dt or 0)
        if tick < 1 or not mod_active then return end
        tick = 0
        local p = mod_point(mod_active)
        local ok, t = pcall(bp.map.target)
        if not p or not ok then return end
        if not t then
            -- игра снимает точку маршрута, когда Сол ближе 150 м (дошёл) — тогда не ставим: иначе метка мигает;
            -- стрелка радара (bp.minimap.target) ведёт к цели и так — по точке отслеживаемого задания
            local pl = bp.player.ptr()
            local x, _, z = 0, 0, 0
            if pl then x, _, z = bp.entity.pos(pl) end
            if not pl or (x - p.x) ^ 2 + (z - p.z) ^ 2 > bp.known.map.near2 * 1.3 then track() end
        elseif math.abs(t.x - p.x) > 1 or math.abs(t.z - p.z) > 1 then
            mod_active = nil                                    -- игрок проложил свой маршрут — не мешаем
            mods_save()
        end
    end)
end

-- Для разбора: строки cp1251 внутри записи и её подзадач (смещение -> текст) — в журнал
function M.dump(e)
    local lines = {}
    local function scan(from, len, tag)
        local bytes = mem.read(from, "u8", len)
        local i = 1
        while i <= #bytes do
            local j = i
            while j <= #bytes and bytes[j] >= 0x20 do j = j + 1 end
            if j - i >= 6 and (j > #bytes or bytes[j] == 0) then
                local chars = {}
                for q = i, j - 1 do chars[#chars + 1] = string.char(bytes[q]) end
                lines[#lines + 1] = ("%s+0x%X: %s"):format(tag, i - 1, console.decode(table.concat(chars)))
            end
            i = j + 1
        end
    end
    scan(e.base, SUB0 + 0x20, "м")
    for s = 0, math.min(e.subs, 8) - 1 do
        local sb = e.base + SUB0 + s * SUBSZ
        lines[#lines + 1] = ("п%d: слова %s"):format(s, table.concat(mem.read(sb, "i32", 7), " "))
        scan(sb, SUBSZ, "п" .. s)
    end
    return lines
end

return M
