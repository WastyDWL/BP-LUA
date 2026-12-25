-- Меню мультиплеера (bp.fe, модуль fe-shell; docs/multiplayer/FRONTEND-capability-map.md): ярлык «Boiling Point
-- Multiplayer» запускает игру с BP_MPMENU=1 (frontend.menu_mode) — главное меню Xenus не рисуется (ядро: frontend.hide_native), вместо
-- него своё, как у MTA:SA: фон-стена из экранов загрузки, «Boiling Point» / «Multiplayer», пункты, новости.
-- Вход на сервер: bp.mp.set_pending(адрес, порт, ник, пароль) + frontend.new_game() (Xenus!NewGameChecked —
-- новая игра на map\world.map); подключение — на первом кадре загруженного мира, как с ключами -mp.
-- Окна: быстрое подключение, список серверов (bp.fe.browser), создать сервер, настройки, об игре.
-- Настройки — plugins/bp-lua/save/mpmenu.txt (ник, последний адрес).
local W = require("bp.fe.widgets")
local A = require("bp.fe.art")
local P = require("bp.mp.protocol")
local M = {}

M.NEWS = {
    { "Меню мультиплеера", "2026-10-21", true },
    { "Ресурсы сервера: чат, ники, F3, F4", "2026-10-21" },
    { "Задания и катсцены вместе", "2026-10-21" },
    { "Пассажиры в машинах", "2026-10-21" },
}
M.ITEMS = {
    { id = "play", text = "ИГРАТЬ", sub = function() return "Подключиться к последнему серверу: " .. tostring(M.settings().addr) end },
    { id = "browser", text = "СПИСОК СЕРВЕРОВ", sub = "Серверы в локальной сети, избранное и недавние" },
    { id = "quick", text = "ПОДКЛЮЧИТЬСЯ ПО АДРЕСУ", sub = "Ввести IP:порт и пароль сервера" },
    { id = "host", text = "СОЗДАТЬ СЕРВЕР", sub = "Скоро: свой сервер прямо из меню", off = true },
    { id = "settings", text = "НАСТРОЙКИ", sub = "Графика, эффекты, звук, управление, клавиши, ник" },
    { id = "about", text = "ОБ ИГРЕ", sub = "Версия, проект, лицензия" },
    { id = "quit", text = "ВЫЙТИ", sub = "Закрыть игру" },
}

local active = nil           -- nil — не решено, false — обычная игра, true — меню мультиплеера
local state = "menu"         -- "menu" | "loading"
local win = nil              -- открытое окно: "quick" | "browser" | "host" | "settings" | "about"
local settings = { nick = "Player", addr = "127.0.0.1:22010" }
local fields = { addr = { text = "" }, pass = { text = "" }, nick = { text = "" } }
local clicked = false
local note, note_t = nil, 0

-- ---------------------------------------------------------------- настройки
local function save_path()
    local root = love.filesystem.getSource()
    return root .. "\\save\\mpmenu.txt"
end
local function load_settings()
    local f = io.open(save_path(), "rb")
    if not f then return end
    for line in f:lines() do
        local k, v = line:match("^(%w+)=(.*)$")
        if k and v and v ~= "" then settings[k] = v end
    end
    f:close()
end
function M.save_settings()
    local f = io.open(save_path(), "wb")
    if not f then return end
    for k, v in pairs(settings) do f:write(k, "=", tostring(v), "\n") end
    f:close()
end
function M.settings() return settings end
function M.note(text) note, note_t = text, love.timer.getTime() end

-- ---------------------------------------------------------------- режим
local function is_menu_mode()
    if active ~= nil then return active end
    -- ярлык (bp-launcher.exe) ставит BP_MPMENU=1; ключом нельзя — с параметрами Xenus пропускает меню и грузит карту
    active = frontend and frontend.menu_mode and frontend.menu_mode() or false
    if active then
        load_settings()
        fields.addr.text = settings.addr
        frontend.hide_native(true)
        log.info("[fe] меню мультиплеера (ярлык, BP_MPMENU=1)")
    end
    return active
end

local function capture(on)
    if ui and ui.capture then ui.capture(on) end
    if ui and ui.cursor then ui.cursor(on) end
end

-- Подготовка меню во время загрузки игры: модуль грузится вместе с Lua — за несколько секунд до первого кадра меню,
-- пока игра показывает свой экран загрузки. Картинки фона и шрифты собираются здесь (только память, в видеокарту — при
-- первом рисовании), к открытию меню всё готово. Масштаб — по высоте экрана из GAME.INI (ModeHeight).
local function mode_height()
    local h
    local function scan(path, want_sec)
        local f = io.open(path, "rb")
        if not f then return end
        local sec
        for line in f:lines() do
            local name = line:match("^%s*%[(.-)%]")
            if name then sec = name
            elseif sec == want_sec then
                local v = line:match("^ModeHeight%s*=%s*(%d+)")
                if v then h = tonumber(v) end
            end
        end
        f:close()
    end
    local root = love.filesystem.getSource()
    scan(root .. "\\..\\..\\GAME.INI", "Game")
    scan(root .. "\\save\\mpsettings.ini", "Game")      -- выбранное в настройках меню (лаунчер перенесёт в GAME.INI)
    return h
end
local function prepare()
    if not (frontend and frontend.menu_launch and frontend.menu_launch()) then return end
    local t0 = os.clock()
    local h = mode_height() or select(2, love.graphics.getDimensions())
    local s = (h and h > 0 and h or 1080) / 1080
    local fonts = W.prewarm(s)
    A.preload(0)
    log.info(("[fe] меню подготовлено во время загрузки игры: шрифтов %d, картинок %d, %.0f мс (высота %s)")
        :format(fonts, A.count(), (os.clock() - t0) * 1000, tostring(h)))
end
local ok_prep, err_prep = pcall(prepare)
if not ok_prep then log.error("[fe] подготовка меню: " .. tostring(err_prep)) end

-- вход на сервер: адрес "хост[:порт]"
function M.connect(addr, password)
    local nick = settings.nick
    if not nick or nick == "" or nick:find("[%s\"]") then M.note("Укажите ник (без пробелов) в настройках"); return false end
    local host, port = tostring(addr or ""):match("^%s*([^:%s]+):?(%d*)%s*$")
    if not host then M.note("Неверный адрес (пример: 192.168.0.5:22010)"); return false end
    port = tonumber(port) or P.DEFAULT_PORT
    settings.nick, settings.addr = nick, host .. ":" .. port
    M.save_settings()
    if M.on_connect then pcall(M.on_connect, host, port) end      -- «недавние» в списке серверов
    bp.mp.set_pending(host, port, nick, password ~= "" and password or nil)
    frontend.new_game()
    state, win = "loading", nil
    capture(false)
    log.info(("[fe] вход на %s:%d как %s — новая игра"):format(host, port, nick))
    return true
end

-- ---------------------------------------------------------------- окна
local function draw_quick()
    local s = W.s
    local w, h = 460 * s, 210 * s
    local GW, GH = love.graphics.getDimensions()
    local x, y = (GW - w) / 2, (GH - h) / 2
    W.window("БЫСТРОЕ ПОДКЛЮЧЕНИЕ", x, y, w, h)
    local g = love.graphics
    g.setFont(W.font(14 * s)); W.col(W.C.text)
    g.print("Адрес:", x + 20 * s, y + 52 * s)
    W.input("addr", fields.addr, x + 110 * s, y + 48 * s, w - 130 * s, 26 * s, { max = 64, hint = "адрес:порт" })
    g.setFont(W.font(14 * s)); W.col(W.C.text)
    g.print("Пароль:", x + 20 * s, y + 92 * s)
    W.input("pass", fields.pass, x + 110 * s, y + 88 * s, w - 130 * s, 26 * s, { max = 32, password = true, hint = "если сервер с паролем" })
    if W.button("q_go", "Подключиться", x + w - 300 * s, y + h - 46 * s, 140 * s, 30 * s) then M.connect(fields.addr.text, fields.pass.text) end
    if W.button("q_cancel", "Отмена", x + w - 150 * s, y + h - 46 * s, 130 * s, 30 * s) then win = nil end
end

local function draw_about()
    local s = W.s
    local w, h = 560 * s, 280 * s
    local GW, GH = love.graphics.getDimensions()
    local x, y = (GW - w) / 2, (GH - h) / 2
    W.window("ОБ ИГРЕ", x, y, w, h)
    local g = love.graphics
    g.setFont(W.font(15 * s)); W.col(W.C.text)
    g.printf(("Boiling Point Multiplayer\nсборка %s, протокол %d\n\nМультиплеер для Xenus: Точка кипения — сервер bp-server с ресурсами на Lua (как MTA:SA), клиент bp-lua.\nОткрытый проект (GPL-3.0); идеи и протоколы — Multi Theft Auto: San Andreas.")
        :format(P.BUILD, P.VERSION), x + 24 * s, y + 46 * s, w - 48 * s, "left")
    if W.button("a_ok", "OK", x + w - 150 * s, y + h - 46 * s, 130 * s, 30 * s) then win = nil end
end

local function draw_stub(title)
    local s = W.s
    local w, h = 460 * s, 160 * s
    local GW, GH = love.graphics.getDimensions()
    local x, y = (GW - w) / 2, (GH - h) / 2
    W.window(title, x, y, w, h)
    love.graphics.setFont(W.font(15 * s)); W.col(W.C.dim)
    love.graphics.printf("Скоро.", x, y + 60 * s, w, "center")
    if W.button("stub_ok", "OK", x + w - 150 * s, y + h - 46 * s, 130 * s, 30 * s) then win = nil end
end

-- окна других модулей меню (fe-browser, fe-host) регистрируются здесь
M.windows = {}
function M.open(name) win = name end
function M.close() win = nil end
function M.window() return win end

-- ---------------------------------------------------------------- главный экран
local function choose(id)
    if id == "quit" then frontend.quit()
    elseif id == "play" then M.connect(settings.addr, "")
    elseif id == "quick" then fields.addr.text = settings.addr; win = "quick"
    else win = id end
end

local function draw_main(t)
    local g = love.graphics
    local GW, GH = g.getDimensions()
    local s = W.s
    A.draw(t)
    -- слева — тёмная полоса под заголовком и пунктами (стена картинок не мешает читать)
    local lw = math.max(560 * s, GW * 0.42)
    for i = 0, 23 do
        local k = i / 24
        g.setColor(0, 0, 0, 0.9 * (1 - k) ^ 1.3)
        g.rectangle("fill", lw * k, 0, lw / 24 + 1, GH)
    end
    -- заголовок
    local lx = math.max(40 * s, GW * 0.06)
    local title = W.font(84 * s, true)
    g.setFont(title)
    g.setColor(0, 0, 0, 0.6); g.print("Boiling Point", lx + 3 * s, GH * 0.08 + 3 * s)
    g.setColor(1, 1, 1, 1); g.print("Boiling Point", lx, GH * 0.08)
    local ty = GH * 0.08 + title:getHeight() - 10 * s
    g.setFont(W.font(26 * s, true)); W.col(W.C.accent); g.print("MULTIPLAYER", lx + 4 * s, ty)
    g.setFont(W.font(14 * s)); g.setColor(1, 1, 1, 0.5)
    g.print("сборка " .. P.BUILD, lx + 6 * s + W.font(26 * s, true):getWidth("MULTIPLAYER") + 12 * s, ty + 10 * s)
    -- пункты: крупный текст; у наведённого — полоса, сдвиг и пояснение
    local mx, my = love.mouse.getPosition()
    local y = ty + 90 * s
    local f = W.font(30 * s, true)
    local rowh = 50 * s
    for _, it in ipairs(M.ITEMS) do
        local hov = not win and not it.off and mx >= lx - 10 * s and mx < lx + 520 * s and my >= y and my < y + rowh
        local dx = hov and 14 * s or 0
        if hov then
            W.col(W.C.accent); g.rectangle("fill", lx - 2 * s, y + 8 * s, 4 * s, f:getHeight() - 10 * s)
        end
        g.setFont(f)
        if it.off then g.setColor(1, 1, 1, 0.28)
        elseif hov then g.setColor(1, 1, 1, 1)
        elseif it.id == "play" then W.col(W.C.accent)
        else g.setColor(1, 1, 1, 0.78) end
        g.print(it.text, lx + 12 * s + dx, y + 2 * s)
        if hov then
            local sub = type(it.sub) == "function" and it.sub() or it.sub
            g.setFont(W.font(14 * s)); g.setColor(1, 1, 1, 0.65)
            g.print(sub or "", lx + 14 * s + dx + f:getWidth(it.text) + 16 * s, y + 15 * s)
        end
        if hov and clicked then choose(it.id) end
        y = y + rowh
    end
    -- справа сверху: кто я
    local who = "Вы играете как: " .. tostring(settings.nick)
    g.setFont(W.font(16 * s, true))
    local ww = W.font(16 * s, true):getWidth(who)
    g.setColor(0.04, 0.05, 0.09, 0.7); g.rectangle("fill", GW - ww - 60 * s, 24 * s, ww + 36 * s, 34 * s, 4 * s, 4 * s)
    g.setColor(1, 1, 1, 0.9); g.print(who, GW - ww - 42 * s, 31 * s)
    if not win and clicked and W.over(GW - ww - 60 * s, 24 * s, ww + 36 * s, 34 * s) then win = "settings" end
    -- новости справа
    local nw = 380 * s
    local nx, ny = GW - nw - math.max(40 * s, GW * 0.05), GH * 0.30
    g.setColor(0.02, 0.03, 0.05, 0.86); g.rectangle("fill", nx, ny, nw, 60 * s + #M.NEWS * 44 * s, 4 * s, 4 * s)
    W.col(W.C.accent); g.rectangle("fill", nx, ny, nw, 3 * s)
    g.setFont(W.font(24 * s, true)); g.setColor(1, 1, 1, 1)
    g.print("Новое", nx + 18 * s, ny + 12 * s)
    local yy = ny + 54 * s
    for _, n in ipairs(M.NEWS) do
        g.setFont(W.font(16 * s, true)); g.setColor(0.92, 0.88, 0.55, 1); g.print(n[1], nx + 18 * s, yy)
        g.setFont(W.font(12 * s)); g.setColor(1, 1, 1, 0.55); g.print(n[2], nx + 18 * s, yy + 21 * s)
        if n[3] then g.setFont(W.font(11 * s, true)); g.setColor(0.95, 0.3, 0.25, 1); g.print("NEW", nx + nw - 50 * s, yy + 3 * s) end
        yy = yy + 44 * s
    end
    -- подсказка внизу
    g.setColor(0, 0, 0, 0.5); g.rectangle("fill", 0, GH - 34 * s, GW, 34 * s)
    g.setFont(W.font(14 * s)); g.setColor(1, 1, 1, 0.65)
    g.printf("Esc — закрыть окно     Enter — подключиться     двойной щелчок по серверу — войти", 0, GH - 26 * s, GW, "center")
    if note and love.timer.getTime() - note_t < 5 then
        g.setFont(W.font(17 * s, true)); g.setColor(1, 0.75, 0.3, 1)
        g.printf(note, 0, GH - 70 * s, GW, "center")
    end
end

local function draw_loading()
    local g = love.graphics
    local GW, GH = g.getDimensions()
    local s = W.s
    g.setColor(0, 0, 0, 1); g.rectangle("fill", 0, 0, GW, GH)
    g.setFont(W.font(28 * s, true)); g.setColor(1, 1, 1, 0.9)
    g.printf("Загрузка мира…", 0, GH / 2 - 20 * s, GW, "center")
end

-- ---------------------------------------------------------------- пауза (Esc на сервере)
-- В игре Esc открывает меню Xenus (тот же кадр меню 0x59050D30) — на сервере вместо него своё: «Продолжить» возвращает
-- меню игры и посылает ему Esc (frontend.resume — оно само жмёт «Продолжить игру»), «Отключиться» — перезапуск игры
-- в меню мультиплеера (мир одиночной игры не выгрузить без перезапуска).
local paused, resuming = false, false
local function ui_on() return (active == true and state == "menu") or paused end

local function resume()
    paused, resuming, win = false, true, nil
    capture(false)
    frontend.resume()
end

local PAUSE = {
    { id = "resume", text = "ПРОДОЛЖИТЬ" },
    { id = "settings", text = "НАСТРОЙКИ" },
    { id = "leave", text = "ОТКЛЮЧИТЬСЯ И ВЫЙТИ В МЕНЮ" },
    { id = "quit", text = "ВЫЙТИ ИЗ ИГРЫ" },
}
local function draw_pause()
    local g = love.graphics
    local GW, GH = g.getDimensions()
    local s = W.s
    g.setColor(0, 0, 0, 0.82); g.rectangle("fill", 0, 0, GW, GH)
    local w, bh = 440 * s, 46 * s
    local h = 120 * s + #PAUSE * (bh + 10 * s)
    local x, y = (GW - w) / 2, (GH - h) / 2
    g.setColor(0.04, 0.05, 0.09, 0.92); g.rectangle("fill", x, y, w, h, 6 * s, 6 * s)
    W.col(W.C.accent); g.rectangle("fill", x, y, w, 4 * s)
    g.setFont(W.font(30 * s, true)); g.setColor(1, 1, 1, 1)
    g.printf("ПАУЗА", x, y + 22 * s, w, "center")
    g.setFont(W.font(14 * s)); g.setColor(1, 1, 1, 0.6)
    local st = bp.mp and bp.mp.state and bp.mp.state() or "off"
    g.printf(("Вы: %s  ·  %s"):format(tostring(settings.nick), st == "online" and "на сервере" or st), x, y + 62 * s, w, "center")
    local by = y + 100 * s
    for _, it in ipairs(PAUSE) do
        if W.button("p_" .. it.id, it.text, x + 30 * s, by, w - 60 * s, bh) then
            if it.id == "resume" then resume()
            elseif it.id == "settings" then win = "settings"
            elseif it.id == "leave" then
                pcall(bp.mp.disconnect)
                if not (frontend.restart and frontend.restart()) then M.note("Не найден bp-launcher.exe") end
            elseif it.id == "quit" then frontend.quit() end
        end
        by = by + bh + 10 * s
    end
    g.setFont(W.font(13 * s)); g.setColor(1, 1, 1, 0.5)
    g.printf("Esc — продолжить", x, y + h - 22 * s, w, "center")
end

local function pause_frame()
    if resuming then
        if not frontend.native_open() then resuming = false end
        return
    end
    local open = frontend.native_open and frontend.native_open()
    if not paused then
        local st = bp.mp and bp.mp.state and bp.mp.state() or "off"
        if not open or st == "off" then return end
        paused, win = true, nil
        frontend.hide_native(true)
        load_settings()
        log.info("[fe] пауза: своё меню вместо меню игры")
    elseif not open then
        paused = false
        capture(false)
        return
    end
    capture(true)
    local mx, my = love.mouse.getPosition()
    W.begin(mx, my, clicked)
    M._click = clicked
    local ok, err = pcall(function()
        draw_pause()
        if win and M.windows[win] then M.windows[win](W, M) end
    end)
    if not ok and not M.err_logged then M.err_logged = true; log.error("[fe] пауза: " .. tostring(err)) end
    W.finish()
    clicked = false
end

events.on("draw", function()
    if not love or not love.graphics or not frontend then return end
    if not is_menu_mode() then pause_frame(); return end
    if state == "loading" then pcall(draw_loading); return end
    capture(true)
    local mx, my = love.mouse.getPosition()
    W.begin(mx, my, clicked)
    local t = love.timer.getTime()
    M._click = clicked
    local ok, err = pcall(function()
        draw_main(t)
        if win then
            love.graphics.setColor(0, 0, 0, 0.35); love.graphics.rectangle("fill", 0, 0, love.graphics.getDimensions())
            if M.windows[win] then M.windows[win](W, M)
            elseif win == "quick" then draw_quick()
            elseif win == "about" then draw_about()
            else draw_stub(win == "browser" and "СПИСОК СЕРВЕРОВ" or "СОЗДАТЬ СЕРВЕР") end
        end
    end)
    if not ok and not M.err_logged then M.err_logged = true; log.error("[fe] меню: " .. tostring(err)) end
    W.finish()
    clicked = false
end)

events.on("mousepressed", function(_, _, b)
    if not ui_on() then return end
    if M.mouse_hook and M.mouse_hook(b) then return end
    if b == 1 then clicked = true end
end)
events.on("textinput", function(t) if ui_on() then W.text(t) end end)
events.on("keypressed", function(k)
    if not ui_on() then return end
    if M.key_hook and M.key_hook(k) then return end
    W.key(k)
    if paused then
        if k == "escape" then if win then win = nil; W.blur() else resume() end end
        return
    end
    if k == "escape" then win = nil; W.blur()
    elseif (k == "return" or k == "kpenter") and win == "quick" then M.connect(fields.addr.text, fields.pass.text)
    elseif (k == "return" or k == "kpenter") and not win then choose("play") end
end)
-- мир загружен — меню больше не нужно (картинки фона — освободить)
events.on("game_start", function() if active and state == "loading" then A.release() end end)

function M.active() return ui_on() end
return M
