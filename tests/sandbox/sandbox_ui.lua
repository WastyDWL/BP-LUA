-- Интерфейс песочницы bp-lua: меню модов (из папки игры и рядом с библиотекой), строка состояния,
-- подсказки и ошибки Lua на экране. Загружается последним (поверх модов); данные — из таблицы sandbox,
-- её даёт bp-lua-sandbox.exe.
--
-- Tab или кнопка «Моды» — меню. Клик по моду — открыть, Shift+клик — добавить к открытым.
local g = love.graphics
local big, mid, small
local menu_open = false
local menu_scroll = 0
local sources = nil            -- { {title, path, items = {{name, path, is_dir}}} }
local hover = nil
local rows = {}                -- кликабельные строки последнего кадра: { x, y, w, h, action }
local hint_cache = {}          -- [путь мода] = клавиши из кода
local hint_sig, hint_until = nil, 0   -- подсказка про клавиши: прячется после нажатия клавиши или через 15 с
local auto_press = nil                -- { t, keys, previews } — показать только что открытые моды
local others_drawn = 0                -- вершин, нарисованных модами в этом кадре (песочница рисует последней)

local PANEL_W = 380
local ROW_H = 26

local function fonts()
    if not small then small, mid, big = g.newFont(13), g.newFont(16), g.newFont(28) end
end

local function shorten(s, n) return #s <= n and s or ("…" .. s:sub(-n)) end

local function refresh()
    sources = {}
    for _, s in ipairs(sandbox.sources()) do
        s.items = sandbox.list(s.path)
        if #s.items > 0 then sources[#sources + 1] = s end
    end
end

local function opened_set()
    local set = {}
    for _, p in ipairs(sandbox.mods()) do set[p:lower()] = true end
    return set
end

local function user_mods()
    local out = {}
    for _, m in ipairs(host.mods()) do if m.name ~= "sandbox_ui" then out[#out + 1] = m end end
    return out
end

-- Рисует ли мод что-нибудь (есть love.draw) и какими клавишами, судя по коду, открывает окно
local function proxy_of(name)
    for _, p in ipairs(host.love_proxies()) do if p.name == name then return p.love end end
end
local function mod_draws(name)
    local t = proxy_of(name)
    return t ~= nil and rawget(t, "draw") ~= nil, t ~= nil and rawget(t, "keypressed") ~= nil
end
-- love.preview мода — показать пример интерфейса без игры (взлом-демо, звёзды розыска и т. п.)
local function preview_of(name)
    local t = proxy_of(name)
    local f = t and rawget(t, "preview")
    return type(f) == "function" and f or nil
end
local function run_preview(name)
    local f = preview_of(name)
    if not f then return end
    local ok, err = pcall(f)
    if not ok then log.error(("[%s] love.preview: %s"):format(name, tostring(err))) end
end
local function hotkeys(dir)
    if hint_cache[dir] then return hint_cache[dir] end
    local keys, seen = {}, {}
    local src = sandbox.read(dir .. "\\main.lua") or ""
    for k in src:gmatch('key%s*==%s*"(f%d+)"') do          -- окна модов открываются F-клавишами
        if not seen[k] then seen[k] = true; keys[#keys + 1] = k:upper() end
    end
    keys.window = src:find("ui.capture", 1, true) ~= nil      -- клавиша открывает окно с захватом ввода
    hint_cache[dir] = keys
    return keys
end

function love.load()
    refresh()
    if #user_mods() == 0 then menu_open = true end
end

function love.keypressed(key)
    if key ~= "tab" then hint_until = 0 end
    if key == "tab" then
        menu_open = not menu_open
        if menu_open then refresh() end
    end
end

function love.wheelmoved(_, dy)
    if menu_open and love.mouse.getX() < PANEL_W then menu_scroll = math.max(0, menu_scroll - dy * ROW_H * 3) end
end

function love.mousepressed(x, y, b)
    if b ~= 1 then return end
    for _, r in ipairs(rows) do
        if x >= r.x and x < r.x + r.w and y >= r.y and y < r.y + r.h then r.action(); return end
    end
end

local function button(label, x, y, w, h, action, active)
    local mx, my = love.mouse.getPosition()
    local over = mx >= x and mx < x + w and my >= y and my < y + h
    g.setColor(active and 0.25 or (over and 0.22 or 0.14), active and 0.45 or (over and 0.24 or 0.15), active and 0.3 or (over and 0.27 or 0.17), 0.96)
    g.rectangle("fill", x, y, w, h, 4, 4)
    g.setColor(1, 1, 1, 0.92)
    g.printf(label, x, y + (h - small:getHeight()) / 2, w, "center")
    rows[#rows + 1] = { x = x, y = y, w = w, h = h, action = action }
end

local function draw_menu(W, H)
    local x0 = 0
    g.setColor(0.07, 0.08, 0.09, 0.95); g.rectangle("fill", x0, 0, PANEL_W, H - 26)
    g.setColor(1, 1, 1, 0.08); g.rectangle("fill", PANEL_W - 1, 0, 1, H - 26)
    g.setFont(mid); g.setColor(1, 1, 1)
    g.print("Моды", 16, 14)
    g.setFont(small); g.setColor(0.65, 0.65, 0.65)
    g.print("клик — открыть,  Shift+клик — добавить", 16, 38)

    local opened = opened_set()
    local mx, my = love.mouse.getPosition()
    local top, bottom = 64, H - 26 - 96
    g.setScissor(0, top, PANEL_W, bottom - top)
    local y = top - menu_scroll
    if not sources or #sources == 0 then
        g.setColor(0.8, 0.6, 0.4)
        g.printf("Модов не найдено. Папка игры: " .. (sandbox.info().game ~= "" and sandbox.info().game or "не найдена"),
            16, y + 8, PANEL_W - 32)
    end
    for _, s in ipairs(sources or {}) do
        g.setColor(0.55, 0.75, 0.95); g.print(s.title, 16, y + 6); y = y + ROW_H
        g.setColor(0.45, 0.45, 0.45); g.print(shorten(s.path, 52), 16, y); y = y + ROW_H - 6
        for _, it in ipairs(s.items) do
            local is_open = opened[it.path:lower()] or opened[(it.path .. "\\main.lua"):lower()]
            local over = mx < PANEL_W and my >= y and my < y + ROW_H and my >= top and my < bottom
            if is_open then g.setColor(0.2, 0.42, 0.28, 0.9); g.rectangle("fill", 8, y, PANEL_W - 16, ROW_H, 4, 4)
            elseif over then g.setColor(1, 1, 1, 0.08); g.rectangle("fill", 8, y, PANEL_W - 16, ROW_H, 4, 4) end
            g.setColor(1, 1, 1, 0.92)
            g.print((is_open and "• " or "   ") .. it.name, 18, y + 6)
            g.setColor(0.5, 0.5, 0.5)
            g.printf(it.is_dir and "папка" or ".lua", 0, y + 6, PANEL_W - 20, "right")
            if y + ROW_H > top and y < bottom then
                local path = it.path
                rows[#rows + 1] = { x = 8, y = math.max(y, top), w = PANEL_W - 16, h = ROW_H, action = function()
                    local add = love.keyboard.isDown("lshift") or love.keyboard.isDown("rshift")
                    sandbox.open(path, add)
                    if not add then menu_open = false end
                end }
            end
            y = y + ROW_H
        end
        y = y + 10
    end
    local content_h = y + menu_scroll - top
    menu_scroll = math.min(menu_scroll, math.max(0, content_h - (bottom - top)))
    g.setScissor()

    local bw = (PANEL_W - 40) / 2
    button("Открыть файл…", 16, bottom + 12, bw, 30, function() sandbox.dialog("file") end)
    button("Открыть папку…", 24 + bw, bottom + 12, bw, 30, function() sandbox.dialog("folder") end)
    button("Закрыть все", 16, bottom + 50, bw, 30, function() sandbox.open({}) end)
    button("Обновить список", 24 + bw, bottom + 50, bw, 30, refresh)
end

local function welcome(W, H)
    local cx = menu_open and PANEL_W or 0
    local w = W - cx
    g.setFont(big); g.setColor(1, 1, 1, 0.95)
    g.printf("bp-lua sandbox", cx, H * 0.30, w, "center")
    g.setFont(mid); g.setColor(0.82, 0.82, 0.82)
    local lines = {
        "Выберите мод в меню слева (Tab) — моды из папки игры и примеры.",
        "Или перетащите сюда папку мода, его main.lua или файл .lua.",
        "Перетащите скриншот игры — он станет фоном (Ctrl+B — убрать).",
        "Сохраните .lua мода — песочница перезагрузит его сама,  F5 — вручную.",
    }
    for i, l in ipairs(lines) do g.printf(l, cx + w * 0.08, H * 0.30 + 56 + (i - 1) * 26, w * 0.84, "center") end
end

-- Подсказка по открытым модам: нет окна / ошибка / какой клавишей открывается окно (кнопки шлют нажатие)
local function empty_hint(W, H, mods)
    local cx = menu_open and PANEL_W or 0
    local sig = {}
    for _, m in ipairs(mods) do sig[#sig + 1] = m.name .. tostring((proxy_of(m.name))) end   -- и после перезагрузки
    sig = table.concat(sig, ",")
    if sig ~= hint_sig then
        hint_sig, hint_until = sig, love.timer.getTime() + 15
        local keys, previews = {}, {}
        for _, m in ipairs(mods) do
            if m.loaded and preview_of(m.name) then previews[#previews + 1] = m.name
            else
                local hk = m.loaded and mod_draws(m.name) and hotkeys(m.dir) or {}
                if hk[1] and hk.window then keys[#keys + 1] = hk[1]:lower() end   -- только окна, не переключатели
            end
        end
        if #keys + #previews > 0 then auto_press = { t = love.timer.getTime() + 0.3, keys = keys, previews = previews } end
    end
    if auto_press and love.timer.getTime() >= auto_press.t then      -- сам показывает пример или «нажимает» клавишу окна
        for _, name in ipairs(auto_press.previews) do run_preview(name) end
        for _, k in ipairs(auto_press.keys) do events.emit("keypressed", k, k, false) end
        auto_press = nil
    end
    local lines, actions = {}, {}
    local now = love.timer.getTime()
    for _, m in ipairs(mods) do
        local draws = mod_draws(m.name)
        local hk = m.loaded and draws and hotkeys(m.dir) or {}
        if not m.loaded then
            lines[#lines + 1] = ("«%s»: ошибка при загрузке (см. внизу)"):format(m.name)
        elseif not draws then
            lines[#lines + 1] = ("«%s» не рисует интерфейс (нет love.draw) — у мода нет своего окна"):format(m.name)
        elseif preview_of(m.name) then
            if others_drawn == 0 then                                 -- пример закрыт — предложить снова
                lines[#lines + 1] = ("«%s»: пример интерфейса закрыт"):format(m.name)
                local name = m.name
                actions[#actions + 1] = { label = "показать снова", fn = function() run_preview(name) end }
            end
        elseif #hk > 0 and now < hint_until then
            lines[#lines + 1] = ("«%s»: клавиша мода — %s"):format(m.name, table.concat(hk, " / "))
            for _, k in ipairs(hk) do
                actions[#actions + 1] = { label = "нажать " .. k, fn = function()
                    hint_until = 0
                    events.emit("keypressed", k:lower(), k:lower(), false)
                end }
            end
        elseif #hk == 0 and others_drawn == 0 then
            lines[#lines + 1] = ("«%s» рисует только в игре (в нужный момент); чтобы видеть интерфейс здесь, "
                .. "добавьте в мод love.preview"):format(m.name)
        end
    end
    if #lines == 0 then return end
    g.setFont(mid)
    local h = #lines * 24 + 20 + (#actions > 0 and 38 or 0)
    local y = 56                                                     -- сверху: внизу обычно панели модов
    local bx0, bw0 = cx + (W - cx) * 0.2, (W - cx) * 0.6
    g.setColor(0, 0, 0, 0.6); g.rectangle("fill", bx0, y, bw0, h, 6, 6)
    g.setColor(1, 0.9, 0.6)
    for i, l in ipairs(lines) do g.printf(l, bx0 + 10, y + 10 + (i - 1) * 24, bw0 - 20, "center") end
    g.setFont(small)
    local bw = 130
    local bx = cx + (W - cx - (#actions * (bw + 8) - 8)) / 2
    for i, a in ipairs(actions) do button(a.label, bx + (i - 1) * (bw + 8), y + h - 36, bw, 26, a.fn) end
end

function love.draw()
    others_drawn = (g.getStats().vertices or 0)
    fonts()
    rows = {}
    local W, H = g.getDimensions()
    local mods = user_mods()
    local info = sandbox.info()
    if #mods == 0 then welcome(W, H) else empty_hint(W, H, mods) end
    if menu_open then draw_menu(W, H) end
    if not info.show_ui then return end

    -- ошибки
    local errs = sandbox.errors()
    g.setFont(small)
    if #errs > 0 then
        local lh = 17
        local h = #errs * lh + 12
        local y = H - 26 - h
        local x = menu_open and PANEL_W or 0
        g.setColor(0.35, 0.05, 0.05, 0.9); g.rectangle("fill", x, y, W - x, h)
        g.setColor(1, 0.75, 0.75)
        for i, e in ipairs(errs) do g.print(shorten(e, 150), x + 8, y + 6 + (i - 1) * lh) end
    end

    -- строка состояния
    g.setColor(0, 0, 0, 0.78); g.rectangle("fill", 0, H - 26, W, 26)
    button(menu_open and "• Моды" or "Моды", 4, H - 23, 80, 20, function()
        menu_open = not menu_open
        if menu_open then refresh() end
    end, menu_open)
    local names = {}
    for _, m in ipairs(mods) do names[#names + 1] = m.name .. (m.loaded and "" or " (ошибка)") end
    g.setColor(0.9, 0.9, 0.9)
    g.print((#names > 0 and ("Открыто: " .. table.concat(names, ", ")) or "Ничего не открыто")
        .. "    Tab — меню   F5 — перезагрузить   F1 — скрыть", 94, H - 20)
    g.printf(("%dx%d  %d FPS"):format(W, H, love.timer.getFPS()), 0, H - 20, W - 8, "right")
end

love.draw_in_menus = true
