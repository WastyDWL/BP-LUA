-- Настройки меню мультиплеера (bp.fe, модуль fe-settings): все настройки игры, как в её родном меню
-- (GameData\Menu.ini: Video options, Custom GFX, Custom Effects, Sound, Controls, Game) плюс ник мультиплеера.
-- Значения — GAME.INI ([Game], [Sound options], [Keyboard settings]); выбранное пишется в
-- plugins/bp-lua/save/mpsettings.ini, bp-launcher.exe переносит его в GAME.INI перед запуском игры
-- (игра читает GAME.INI при старте) — «Сохранить и перезапустить» (frontend.restart) применяет сразу.
-- Клавиши: [Keyboard settings] «Действие=код1,код2» — коды клавиш Windows (VK), мышь: -2 ЛКМ, -3 ПКМ, -4 СКМ,
-- -6 / -7 колесо вверх / вниз, -1 — не задано.
local W = require("bp.fe.widgets")
local Shell = require("bp.fe.shell")
local M = {}

local GAME, SOUND, KEYS, DEFKEYS = "Game", "Sound options", "Keyboard settings", "Default keyboard settings"

-- ---------------------------------------------------------------- файлы
local function game_dir() return love.filesystem.getSource() .. "\\..\\.." end
local function over_path() return love.filesystem.getSource() .. "\\save\\mpsettings.ini" end

-- ini -> { [раздел] = { [ключ] = значение }, _order = { [раздел] = {ключи по порядку} } }
local function read_ini(path, strip_comments)
    local t, order = {}, {}
    local f = io.open(path, "rb")
    if not f then return t, order end
    local sec
    for line in f:lines() do
        line = line:gsub("\r$", "")
        local name = line:match("^%s*%[(.-)%]%s*$")
        if name then
            sec = name
            t[sec] = t[sec] or {}
            order[sec] = order[sec] or {}
        elseif sec and not line:match("^%s*;") then
            local k, v = line:match("^([^=]+)=(.*)$")
            if k then
                if strip_comments then v = v:gsub("%s*;.*$", "") end
                v = v:gsub("^%s+", ""):gsub("%s+$", "")
                if t[sec][k] == nil then order[sec][#order[sec] + 1] = k end
                t[sec][k] = v
            end
        end
    end
    f:close()
    return t, order
end

local ini, ini_order = {}, {}       -- GAME.INI
local over = {}                     -- save/mpsettings.ini (уже выбранное в меню)
local edit = {}                     -- изменения в открытом окне
local loaded = false

local function load()
    ini, ini_order = read_ini(game_dir() .. "\\GAME.INI", true)
    over = read_ini(over_path(), false)
    edit = {}
    loaded = true
end

local function get(sec, key)
    local e = edit[sec] and edit[sec][key]
    if e ~= nil then return e end
    local o = over[sec] and over[sec][key]
    if o ~= nil then return o end
    return ini[sec] and ini[sec][key]
end
local function set(sec, key, v)
    edit[sec] = edit[sec] or {}
    edit[sec][key] = tostring(v)
end
local function dirty() return next(edit) ~= nil end

local function save()
    for sec, kv in pairs(edit) do
        over[sec] = over[sec] or {}
        for k, v in pairs(kv) do over[sec][k] = v end
    end
    local f = io.open(over_path(), "wb")
    if not f then Shell.note("Не удалось записать save\\mpsettings.ini"); return false end
    f:write("; настройки игры из меню мультиплеера — bp-launcher.exe переносит их в GAME.INI при запуске\r\n")
    for sec, kv in pairs(over) do
        f:write("[", sec, "]\r\n")
        local keys = {}
        for k in pairs(kv) do keys[#keys + 1] = k end
        table.sort(keys)
        for _, k in ipairs(keys) do f:write(k, "=", kv[k], "\r\n") end
    end
    f:close()
    edit = {}
    return true
end

-- ---------------------------------------------------------------- описание настроек
local function pct(v) return ("%d%%"):format(math.floor(v * 100 + 0.5)) end
local function int(v) return tostring(math.floor(v + 0.5)) end

-- t: check | choice | slider; sec/key; also — те же значения ещё в других разделах; inv — флажок «выключено»
local PAGES = {
    { "Видео", {
        { t = "resolution", label = "Разрешение экрана" },
        { t = "check", label = "Оконный режим", key = "Windowed mode" },
        { t = "choice", label = "Сглаживание (FSAA)", key = "FSAA", vals = { "0", "2", "4", "8" }, labels = { "выкл", "2x", "4x", "8x" } },
        { t = "check", label = "Вертикальная синхронизация", key = "VSYNC" },
        { t = "choice", label = "Ограничение кадров", key = "LIMITFPS", vals = { "30", "60", "75", "100", "120", "144", "240" } },
        { t = "slider", label = "Яркость (гамма)", key = "GAMMA", lo = 0.5, hi = 2.0, fmt = function(v) return ("%.2f"):format(v) end, f = "%.6f" },
        { t = "check", label = "Показывать FPS", key = "SHOWFPS" },
    } },
    { "Графика", {
        { t = "choice", label = "Качество текстур", key = "TextureQuality", vals = { "0", "1" }, labels = { "обычное", "высокое" } },
        { t = "choice", label = "Фильтрация текстур", key = "TextureFiltering", vals = { "0", "1", "2" }, labels = { "билинейная", "трилинейная", "анизотропная" } },
        { t = "slider", label = "Анизотропия", key = "ANISOTROPICQUALITY", lo = 0, hi = 1, fmt = pct, f = "%.6f" },
        { t = "slider", label = "Плотность травы", key = "GrassDensity", lo = 0, hi = 1, fmt = pct, f = "%.6f", also = { "Boiling Point" } },
        { t = "slider", label = "Дальность травы", key = "GrassRadius", lo = 0, hi = 1, fmt = pct, f = "%.6f", also = { "Boiling Point" } },
        { t = "slider", label = "Детализация объектов", key = "OBJECTS_LOD", lo = 0, hi = 1, fmt = pct, f = "%.6f", also = { "Boiling Point" } },
        { t = "slider", label = "Детализация дальних моделей", key = "LODMESH_LOD", lo = 0, hi = 1, fmt = pct, f = "%.6f", also = { "Boiling Point" } },
        { t = "choice", label = "Дальность загрузки мира", key = "Static geometry load range", vals = { "0", "1", "2", "3", "4" }, labels = { "1 (близко)", "2", "3", "4", "5 (далеко)" } },
    } },
    { "Эффекты", {
        { t = "check", label = "Динамические тени", key = "DISABLEDYNAMICSHADOWS", inv = true, also = { "Boiling Point" } },
        { t = "slider", label = "Количество теней", key = "MAXDYNAMICSHADOWSCOUNT", lo = 0, hi = 1, fmt = pct, f = "%.6f", also = { "Boiling Point" } },
        { t = "check", label = "Динамический свет (фонари, фары)", key = "DISABLE_DYNAMIC_LIGHTS", inv = true },
        { t = "slider", label = "Источников света", key = "MAXDYNAMICLIGHTSCOUNT", lo = 0, hi = 1, fmt = pct, f = "%.6f", also = { "Boiling Point" } },
        { t = "choice", label = "Частицы (дым, огонь)", key = "Particle systems", vals = { "0", "1", "2" }, labels = { "низко", "средне", "высоко" } },
        { t = "check", label = "Погодные эффекты", key = "Weather effects" },
        { t = "check", label = "Рельефные текстуры (bump)", key = "DisableBumpMapping", inv = true },
        { t = "check", label = "Отражения в воде", key = "DISABLEWATERREFECTIONS", inv = true, also = { "Boiling Point" } },
        { t = "check", label = "Свечение (bloom)", key = "BLOOM" },
        { t = "check", label = "Упрощённое освещение", key = "VertexLightingMode", also = { "Boiling Point" } },
    } },
    { "Звук", {
        { t = "slider", label = "Громкость звуков", sec = SOUND, key = "Sound Volume", lo = 0, hi = 100, fmt = int, f = "%d" },
        { t = "slider", label = "Громкость музыки", sec = SOUND, key = "Music Volume", lo = 0, hi = 100, fmt = int, f = "%d" },
        { t = "choice", label = "Одновременных звуков", sec = SOUND, key = "MaxSounds", vals = { "8", "16", "24", "32" } },
        { t = "check", label = "Поменять каналы местами", sec = SOUND, key = "Reverse" },
    } },
    { "Управление", {
        { t = "slider", label = "Чувствительность мыши", sec = KEYS, key = "Mouse Sensitivity", lo = 0, hi = 100, fmt = int, f = "%d" },
        { t = "slider", label = "Мышь в машине", sec = KEYS, key = "Mouse Car Sensitivity", lo = 0, hi = 100, fmt = int, f = "%d" },
        { t = "slider", label = "Чувствительность клавиатуры", sec = KEYS, key = "Keyboard Sensitivity", lo = 0, hi = 100, fmt = int, f = "%d" },
        { t = "check", label = "Инвертировать мышь", sec = KEYS, key = "InvertMouse" },
    } },
    { "Клавиши", "keys" },
    { "Игра", {
        { t = "nick", label = "Ник в мультиплеере" },
        { t = "check", label = "Подсказки", key = "Show hints" },
        { t = "check", label = "Кровь", key = "noblood", inv = true },
        { t = "choice", label = "Автосохранение (одиночная)", key = "Time autosave", vals = { "0", "120", "300", "600" }, labels = { "выкл", "2 мин", "5 мин", "10 мин" } },
    } },
}

-- ---------------------------------------------------------------- клавиши
local NOT_KEYS = { ["Keyboard Sensitivity"] = true, ["Mouse Sensitivity"] = true, ["InvertMouse"] = true, ["Mouse Car Sensitivity"] = true }
local RU = {
    ["Move Forward"] = "Вперёд", ["Move Backward"] = "Назад", ["Turn Left"] = "Поворот влево", ["Turn Right"] = "Поворот вправо",
    ["Strafe"] = "Режим шага в сторону", ["Strafe Left"] = "Шаг влево", ["Strafe Right"] = "Шаг вправо", ["Fire"] = "Огонь",
    ["Open/Use"] = "Использовать / открыть", ["Jump"] = "Прыжок", ["Crouch"] = "Присесть", ["Look Up"] = "Смотреть вверх",
    ["Look Down"] = "Смотреть вниз", ["Slow walk"] = "Медленно идти", ["Magnify"] = "Прицел / приближение",
    ["Weapon reload"] = "Перезарядка", ["Prone"] = "Лечь", ["Upright"] = "Встать", ["External Camera"] = "Внешняя камера",
    ["Full Screen Map"] = "Карта на весь экран", ["Night Vision"] = "Ночное видение", ["HUD Mode"] = "Режим HUD",
    ["Increase Gamma"] = "Ярче", ["Decrease Gamma"] = "Темнее", ["Next Weapon"] = "Следующее оружие",
    ["Prev Weapon"] = "Предыдущее оружие", ["Inventory"] = "Инвентарь", ["Common chat"] = "Общий чат", ["Team chat"] = "Командный чат",
    ["Objectives"] = "Задания", ["Console Log"] = "Журнал", ["Quick Load"] = "Быстрая загрузка", ["Quick Save"] = "Быстрое сохранение",
    ["Drop Weapon"] = "Выбросить оружие", ["Vehicle Up"] = "Транспорт: вверх", ["Vehicle Down"] = "Транспорт: вниз",
    ["Show Map"] = "Карта", ["Skip Movie"] = "Пропустить ролик", ["Select Bullet"] = "Тип патронов", ["Hero Parameters"] = "Персонаж",
    ["Upgrade"] = "Улучшения", ["Time"] = "Время", ["Next Weapon/Zoom in"] = "След. оружие / приблизить",
    ["Prev Weapon/Zoom out"] = "Пред. оружие / отдалить", ["Camera: 1st person"] = "Камера от 1-го лица",
    ["Camera: 3rd person"] = "Камера от 3-го лица", ["Camera: alternative 1"] = "Камера: вариант 1",
    ["Camera: alternative 2"] = "Камера: вариант 2", ["Camera: alternative"] = "Камера: вариант", ["Pause"] = "Пауза",
    ["Weapon Down"] = "Опустить оружие", ["Binocular"] = "Бинокль", ["Increase Magnify"] = "Увеличить зум",
    ["Decrease Magnify"] = "Уменьшить зум", ["Sleep"] = "Спать", ["Flash Light"] = "Фонарик", ["Mobile Phone"] = "Телефон",
    ["Un-equip Weapon"] = "Убрать оружие", ["Turn Head Light"] = "Фары", ["Mini Map/Net Players"] = "Миникарта / игроки",
    ["Notepad"] = "Блокнот", ["Always Run"] = "Всегда бежать", ["Exit Use Menu"] = "Закрыть меню действия",
    ["Machine Gun"] = "Оружие 1", ["Shotgun"] = "Оружие 2", ["Laser"] = "Оружие 3", ["Flare Launcher"] = "Оружие 4",
    ["Sniper Gun"] = "Оружие 5", ["Mine Launcher"] = "Оружие 6", ["Rocket Launcher"] = "Оружие 7",
    ["Grenade Launcher"] = "Оружие 8", ["Flash Grenade Launcher"] = "Оружие 9",
}
local VK = {
    space = 32, ["return"] = 13, kpenter = 13, escape = 27, backspace = 8, tab = 9, lshift = 16, rshift = 16,
    lctrl = 17, rctrl = 17, lalt = 18, ralt = 18, up = 38, down = 40, left = 37, right = 39, home = 36, ["end"] = 35,
    pageup = 33, pagedown = 34, insert = 45, delete = 46, capslock = 20, pause = 19,
    ["kp."] = 110, ["kp+"] = 107, ["kp-"] = 109, ["kp*"] = 106, ["kp/"] = 111,
    [";"] = 186, ["="] = 187, [","] = 188, ["-"] = 189, ["."] = 190, ["/"] = 191, ["`"] = 192, ["["] = 219,
    ["\\"] = 220, ["]"] = 221, ["'"] = 222,
}
local function vk_of(k)
    if #k == 1 and k:match("%l") then return k:upper():byte() end
    if #k == 1 and k:match("%d") then return k:byte() end
    local f = k:match("^f(%d+)$")
    if f then return 111 + tonumber(f) end
    local n = k:match("^kp(%d)$")
    if n then return 96 + tonumber(n) end
    return VK[k]
end
local VK_NAME = {
    [-2] = "ЛКМ", [-3] = "ПКМ", [-4] = "СКМ", [-6] = "Колесо вверх", [-7] = "Колесо вниз",
    [8] = "Backspace", [9] = "Tab", [13] = "Enter", [16] = "Shift", [17] = "Ctrl", [18] = "Alt", [19] = "Pause",
    [20] = "Caps Lock", [27] = "Esc", [32] = "Пробел", [33] = "Page Up", [34] = "Page Down", [35] = "End", [36] = "Home",
    [37] = "←", [38] = "↑", [39] = "→", [40] = "↓", [45] = "Insert", [46] = "Delete",
    [106] = "Num *", [107] = "Num +", [109] = "Num -", [110] = "Num .", [111] = "Num /",
    [186] = ";", [187] = "=", [188] = ",", [189] = "-", [190] = ".", [191] = "/", [192] = "`", [219] = "[", [220] = "\\",
    [221] = "]", [222] = "'",
}
local function key_label(c)
    c = tonumber(c) or -1
    if c == -1 then return "—" end
    if VK_NAME[c] then return VK_NAME[c] end
    if (c >= 48 and c <= 57) or (c >= 65 and c <= 90) then return string.char(c) end
    if c >= 96 and c <= 105 then return "Num " .. (c - 96) end
    if c >= 112 and c <= 135 then return "F" .. (c - 111) end
    return "#" .. c
end
local function actions()
    local out = {}
    for _, k in ipairs(ini_order[KEYS] or {}) do if not NOT_KEYS[k] then out[#out + 1] = k end end
    return out
end
local function binding(action)
    local a, b = tostring(get(KEYS, action) or "-1,-1"):match("^%s*(%-?%d+)%s*,%s*(%-?%d+)")
    return tonumber(a) or -1, tonumber(b) or -1
end
local function set_binding(action, slot, code)
    local a, b = binding(action)
    if slot == 1 then a = code else b = code end
    set(KEYS, action, ("%d,%d"):format(a, b))
end

local capture = nil      -- { action, slot } — ждём клавишу
local kscroll = 0

-- клавиша / кнопка мыши для назначения (true — съедено)
Shell.key_hook = function(k)
    if not capture then return false end
    if k == "escape" then capture = nil; return true end
    if k == "backspace" or k == "delete" then set_binding(capture[1], capture[2], -1); capture = nil; return true end
    local c = vk_of(k)
    if c then set_binding(capture[1], capture[2], c); capture = nil end
    return true
end
Shell.mouse_hook = function(b)
    if not capture or capture.fresh then return false end
    local c = ({ -2, -3, -4 })[b]
    if c then set_binding(capture[1], capture[2], c); capture = nil end
    return true
end
events.on("wheelmoved", function(_, dy)
    if not Shell.active() or Shell.window() ~= "settings" then return end
    if capture and not capture.fresh then set_binding(capture[1], capture[2], dy > 0 and -6 or -7); capture = nil; return end
    kscroll = math.max(0, kscroll - dy * 3)
end)

-- ---------------------------------------------------------------- окно
local page = 1
local modes = nil
local nick = { text = "" }

local function num(v, d) return tonumber(v) or d end
local function write(o, v)
    local sec = o.sec or GAME
    set(sec, o.key, v)
    for _, extra in ipairs(o.also or {}) do
        if ini[extra] and ini[extra][o.key] ~= nil then set(extra, o.key, v) end
    end
end

local function draw_option(o, x, y, w)
    local s = W.s
    local g = love.graphics
    g.setFont(W.font(15 * s)); W.col(W.C.text)
    g.print(o.label, x, y + 2 * s)
    local cx, cw = x + w * 0.48, w * 0.36
    local sec = o.sec or GAME
    if o.t == "check" then
        local on = num(get(sec, o.key), 0) ~= 0
        if o.inv then on = not on end
        local labels = { "выкл", "вкл" }
        local cur = W.choice(o.key, labels, on and 2 or 1, cx, y, cw)
        local now = cur == 2
        if now ~= on then
            local v = now and 1 or 0
            if o.inv then v = 1 - v end
            write(o, v)
        end
    elseif o.t == "choice" then
        local v = tostring(get(sec, o.key) or o.vals[1])
        local cur = 1
        for i, x2 in ipairs(o.vals) do if tonumber(x2) == tonumber(v) then cur = i end end
        local n = W.choice(o.key, o.labels or o.vals, cur, cx, y, cw)
        if n ~= cur then write(o, o.vals[n]) end
    elseif o.t == "slider" then
        local v = math.max(o.lo, math.min(o.hi, num(get(sec, o.key), o.lo)))
        local n = W.slider(o.key, v, o.lo, o.hi, cx, y + 3 * s, cw, o.fmt)
        if math.abs(n - v) > 1e-6 then write(o, o.f == "%d" and ("%d"):format(math.floor(n + 0.5)) or o.f:format(n)) end
    elseif o.t == "resolution" then
        if not modes then
            modes = {}
            local ok, list = pcall(frontend.modes)
            if ok and type(list) == "table" then for _, m in ipairs(list) do modes[#modes + 1] = m end end
        end
        local w0, h0 = num(get(GAME, "ModeWidth"), 1024), num(get(GAME, "ModeHeight"), 768)
        local labels, cur = {}, nil
        for i, m in ipairs(modes) do
            labels[i] = ("%d × %d"):format(m[1], m[2])
            if m[1] == w0 and m[2] == h0 then cur = i end
        end
        if not cur then
            modes[#modes + 1] = { w0, h0 }
            labels[#labels + 1] = ("%d × %d"):format(w0, h0)
            cur = #modes
        end
        local n = W.choice("res", labels, cur, cx, y, cw)
        if n ~= cur then set(GAME, "ModeWidth", modes[n][1]); set(GAME, "ModeHeight", modes[n][2]) end
    elseif o.t == "nick" then
        W.input("set_nick", nick, cx, y, cw, 26 * s, { max = 24, filter = "[^%s\"]" })
    end
end

local function draw_keys(x, y, w, h)
    local s = W.s
    local g = love.graphics
    local list = actions()
    local rh = 30 * s
    local rows = math.floor(h / rh)
    kscroll = math.max(0, math.min(kscroll, #list - rows))
    g.setFont(W.font(13 * s)); W.col(W.C.dim)
    g.print("Щёлкните по клавише и нажмите новую (мышь и колесо тоже). Esc — отмена, Backspace — очистить.", x, y - 22 * s)
    for i = 1, math.min(rows, #list - kscroll) do
        local a = list[i + math.floor(kscroll)]
        local yy = y + (i - 1) * rh
        g.setFont(W.font(15 * s)); W.col(W.C.text)
        g.print(RU[a] or a, x, yy + 3 * s)
        local k1, k2 = binding(a)
        for slot, code in ipairs({ k1, k2 }) do
            local bx = x + w * 0.48 + (slot - 1) * (w * 0.2 + 8 * s)
            local waiting = capture and capture[1] == a and capture[2] == slot
            if W.button("k" .. slot .. a, waiting and "нажмите…" or key_label(code), bx, yy, w * 0.2, 26 * s) then
                capture = { a, slot, fresh = true }
            end
        end
    end
    if #list > rows then
        W.col(W.C.dim)
        g.print(("%d–%d из %d (колесо мыши)"):format(math.floor(kscroll) + 1, math.min(#list, math.floor(kscroll) + rows), #list),
            x, y + rows * rh + 4 * s)
    end
end

function M.open()
    load()
    nick.text = Shell.settings().nick or ""
    capture = nil
end

local seen = 0
Shell.windows.settings = function(_, shell)
    local now = love.timer.getTime()
    if not loaded or now - seen > 0.3 then M.open() end   -- окно снова открыто — перечитать GAME.INI
    seen = now
    if capture then capture.fresh = nil end      -- нажатие, открывшее ожидание, — не клавиша
    local g = love.graphics
    local s = W.s
    local GW, GH = g.getDimensions()
    local w, h = math.min(GW - 80 * s, 980 * s), math.min(GH - 80 * s, 720 * s)
    local x, y = (GW - w) / 2, (GH - h) / 2
    W.window("НАСТРОЙКИ", x, y, w, h)
    local names = {}
    for i, p in ipairs(PAGES) do names[i] = p[1] end
    local np = W.tabs("set_tabs", names, page, x + 12 * s, y + 34 * s)
    if np ~= page then page, capture = np, nil end
    local cx, cy, cw = x + 30 * s, y + 90 * s, w - 60 * s
    local content = PAGES[page][2]
    if content == "keys" then
        draw_keys(cx, cy + 10 * s, cw, h - 200 * s)
    else
        for i, o in ipairs(content) do draw_option(o, cx, cy + (i - 1) * 40 * s, cw) end
    end
    -- низ
    local by = y + h - 50 * s
    g.setFont(W.font(13 * s)); W.col(dirty() and W.C.accent or W.C.dim)
    g.print(dirty() and "Есть несохранённые изменения. Применяются при запуске игры через ярлык."
        or "Настройки игры применяются при запуске через ярлык «Boiling Point Multiplayer».", x + 16 * s, by - 26 * s)
    local function commit()
        if nick.text ~= "" and nick.text ~= Shell.settings().nick then Shell.settings().nick = nick.text; Shell.save_settings() end
        return save()
    end
    if W.button("set_restart", "Сохранить и перезапустить", x + 16 * s, by, 250 * s, 32 * s) then
        if commit() then
            if not (frontend.restart and frontend.restart()) then Shell.note("Не найден bp-launcher.exe — перезапустите игру ярлыком") end
        end
    end
    if page == 6 and W.button("set_def", "Клавиши по умолчанию", x + 276 * s, by, 220 * s, 32 * s) then
        for _, a in ipairs(actions()) do
            local d = ini[DEFKEYS] and ini[DEFKEYS][a]
            if d then set(KEYS, a, d) end
        end
    end
    if W.button("set_ok", "Сохранить", x + w - 300 * s, by, 140 * s, 32 * s) then
        if commit() then Shell.note("Настройки сохранены — применятся при следующем запуске"); loaded = false; shell.close() end
    end
    if W.button("set_cancel", "Отмена", x + w - 150 * s, by, 134 * s, 32 * s) then loaded = false; capture = nil; shell.close() end
end

return M
