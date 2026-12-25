-- Пример интерфейса на API LÖVE: окно мода на F8.
--   * окно можно таскать за заголовок; пока оно открыто, ввод забирает интерфейс (ui.capture), игра стоит на месте
--   * полоски здоровья частей тела и деньги игрока
--   * кнопки «Вылечить» и «+₱1000», ползунок громкости звуков (команда игры SOUNDVOLUME)
--   * флажок «Часы и FPS» рисует плашку в углу экрана, даже когда окно закрыто
--   * поле ввода: Enter выполняет строку как консольную команду игры
-- Всё нарисовано только функциями love.graphics: так же пишутся моды на библиотеках GUI для LÖVE.

local g = love.graphics
local font = g.newFont(15)
local big = g.newFont(20)

local win = { x = 80, y = 80, w = 420, h = 430, open = false, drag = nil }
local state = { volume = 1.0, clock = true, text = "", focus = false, log = "Готово", hot = nil, active = nil }

local C = {
    bg = { 0.08, 0.09, 0.08, 0.92 }, title = { 0.86, 0.45, 0.13, 1 }, text = { 0.93, 0.91, 0.84, 1 },
    mute = { 0.62, 0.60, 0.52, 1 }, btn = { 0.20, 0.22, 0.18, 1 }, btn_hot = { 0.30, 0.33, 0.26, 1 },
    btn_down = { 0.86, 0.45, 0.13, 1 }, bar_bg = { 0.18, 0.18, 0.16, 1 }, good = { 0.45, 0.72, 0.42, 1 },
    bad = { 0.86, 0.30, 0.22, 1 }, field = { 0.04, 0.05, 0.04, 1 },
}

-- Текущая громкость игры: ползунок начинает с неё и ничего не меняет, пока его не тронут
do
    local ok, vol = pcall(function() return bp.vital.sndGetSystemVolume() end)
    if ok and type(vol) == "number" then state.volume = vol end
    state.applied = state.volume
end

local function inside(mx, my, x, y, w, h) return mx >= x and my >= y and mx < x + w and my < y + h end

local function toggle()
    win.open = not win.open
    ui.capture(win.open)
    state.focus = false
end

-- ------------------------------------------------------------------ данные игры (в песочнице их нет)
local function player_info()
    if not player or not player.ptr() then return nil end
    local ok, info = pcall(function()
        return { hp = bp.player.body_hp(), total = bp.player.hp_total(), money = bp.player.money() }
    end)
    return ok and info or nil
end

local function act(name, fn)
    local ok, err = pcall(fn)
    state.log = ok and name or ("ошибка: " .. tostring(err):gsub("^.-:%d+: ", ""))
end

-- ------------------------------------------------------------------ виджеты (immediate mode)
local mouse = { x = 0, y = 0, down = false, pressed = false, released = false }

local function button(id, label, x, y, w, h)
    local hot = inside(mouse.x, mouse.y, x, y, w, h)
    if hot and mouse.pressed then state.active = id end
    local col = (state.active == id and C.btn_down) or (hot and C.btn_hot) or C.btn
    g.setColor(col)
    g.rectangle("fill", x, y, w, h, 5, 5)
    g.setColor(C.text)
    g.setFont(font)
    g.printf(label, x, y + (h - font:getHeight()) / 2, w, "center")
    local clicked = hot and mouse.released and state.active == id
    if mouse.released and state.active == id then state.active = nil end
    return clicked
end

local function slider(id, label, value, x, y, w)
    g.setColor(C.mute); g.setFont(font)
    g.print(("%s: %d%%"):format(label, math.floor(value * 100 + 0.5)), x, y)
    local ty = y + 26
    if inside(mouse.x, mouse.y, x - 6, ty - 8, w + 12, 18) and mouse.pressed then state.active = id end
    if state.active == id then
        value = math.min(math.max((mouse.x - x) / w, 0), 1)
        if mouse.released then state.active = nil end
    end
    g.setColor(C.bar_bg); g.rectangle("fill", x, ty - 2, w, 4, 2, 2)
    g.setColor(C.title);  g.rectangle("fill", x, ty - 2, w * value, 4, 2, 2)
    g.circle("fill", x + w * value, ty, state.active == id and 9 or 7)
    return value
end

local function checkbox(id, label, value, x, y)
    local hot = inside(mouse.x, mouse.y, x, y, 220, 22)
    if hot and mouse.released then value = not value end
    g.setColor(hot and C.btn_hot or C.btn); g.rectangle("fill", x, y, 22, 22, 4, 4)
    if value then
        g.setColor(C.title); g.setLineWidth(3)
        g.line(x + 5, y + 11, x + 9, y + 16, x + 17, y + 6)
        g.setLineWidth(1)
    end
    g.setColor(C.text); g.setFont(font); g.print(label, x + 32, y + 1)
    return value
end

local function text_field(x, y, w, h)
    if mouse.pressed then state.focus = inside(mouse.x, mouse.y, x, y, w, h) end
    g.setColor(C.field); g.rectangle("fill", x, y, w, h, 4, 4)
    g.setColor(state.focus and C.title or C.btn_hot); g.rectangle("line", x, y, w, h, 4, 4)
    g.setScissor(x + 4, y, w - 8, h)
    g.setFont(font)
    local shown = state.text ~= "" and state.text or (state.focus and "" or "консольная команда, Enter — выполнить")
    g.setColor(state.text ~= "" and C.text or C.mute)
    local tw = font:getWidth(state.text)
    local ox = math.min(0, w - 16 - tw)
    g.print(shown, x + 8 + ox, y + (h - font:getHeight()) / 2)
    if state.focus and math.floor(love.timer.getTime() * 2) % 2 == 0 then
        g.setColor(C.text)
        g.rectangle("fill", x + 8 + ox + tw + 1, y + 6, 2, h - 12)
    end
    g.setScissor()
end

-- ------------------------------------------------------------------ рисование
local function draw_clock()
    local t = os.date("*t")
    local s = ("%02d:%02d:%02d   FPS %d"):format(t.hour, t.min, t.sec, love.timer.getFPS())
    g.setFont(font)
    local w = font:getWidth(s) + 20
    local sw = g.getWidth()
    g.setColor(0, 0, 0, 0.55); g.rectangle("fill", sw - w - 12, 12, w, 28, 6, 6)
    g.setColor(C.text); g.print(s, sw - w - 2, 17)
end

local function draw_window()
    local x, y, w = win.x, win.y, win.w
    g.setColor(0, 0, 0, 0.35); g.rectangle("fill", x + 6, y + 8, w, win.h, 10, 10)     -- тень
    g.setColor(C.bg); g.rectangle("fill", x, y, w, win.h, 10, 10)
    g.setColor(C.title); g.rectangle("fill", x, y, w, 40, 10, 10); g.rectangle("fill", x, y + 20, w, 20)
    g.setColor(0.1, 0.06, 0.02, 1); g.setFont(big); g.print("Меню мода", x + 16, y + 8)
    if button("close", "×", x + w - 38, y + 6, 28, 28) then toggle() return end

    local cy = y + 56
    local info = player_info()
    g.setFont(font)
    if info then
        g.setColor(C.text); g.print(("Деньги: ₱%d    Здоровье: %d%%"):format(info.money, math.floor(info.total * 100 + 0.5)), x + 16, cy)
        local names = { "Нога", "Нога", "Рука", "Рука", "Торс", "Голова" }
        for i = 1, 6 do
            local bx, by = x + 16 + ((i - 1) % 3) * 132, cy + 28 + math.floor((i - 1) / 3) * 34
            local v = math.min(math.max(info.hp[i], 0), 1)
            g.setColor(C.mute); g.print(names[i], bx, by)
            g.setColor(C.bar_bg); g.rectangle("fill", bx, by + 18, 120, 8, 3, 3)
            g.setColor(v > 0.5 and C.good or C.bad); g.rectangle("fill", bx, by + 18, 120 * v, 8, 3, 3)
        end
    else
        g.setColor(C.mute); g.printf("Игрок не найден: загрузите сохранение (в песочнице игрока нет)", x + 16, cy, w - 32)
    end
    cy = cy + 104

    if button("heal", "Вылечить", x + 16, cy, 186, 34) then act("Вылечен", function() bp.player.full_heal() end) end
    if button("money", "+₱1000", x + 218, cy, 186, 34) then act("+₱1000", function() bp.player.add_money(1000) end) end
    cy = cy + 50

    local v = slider("vol", "Громкость звуков", state.volume, x + 16, cy, w - 40)
    state.volume = v
    if state.active ~= "vol" and state.applied ~= state.volume then
        state.applied = state.volume
        act(("Громкость %d%%"):format(math.floor(v * 100 + 0.5)), function() console.exec(("SOUNDVOLUME %.2f"):format(v)) end)
    end
    cy = cy + 52

    state.clock = checkbox("clock", "Часы и FPS в углу экрана", state.clock, x + 16, cy)
    cy = cy + 40

    text_field(x + 16, cy, w - 32, 32)
    cy = cy + 44

    g.setColor(C.mute); g.setFont(font)
    g.printf(state.log, x + 16, cy, w - 32)
    g.printf("F8 — закрыть, Esc — тоже", x + 16, y + win.h - 28, w - 32, "right")
end

-- ------------------------------------------------------------------ колбэки LÖVE
function love.keypressed(key)
    if key == "f8" then toggle() return end
    if not win.open then return end
    if key == "escape" then toggle()
    elseif state.focus and key == "backspace" then
        local n = utf8.offset(state.text, -1)
        if n then state.text = state.text:sub(1, n - 1) end
    elseif state.focus and key == "return" and state.text ~= "" then
        local cmd = state.text
        state.text = ""
        act("Выполнено: " .. cmd, function() console.exec(cmd) end)
    end
end

function love.textinput(t)
    if win.open and state.focus then state.text = state.text .. t end
end

function love.mousepressed(x, y, b)
    if not win.open or b ~= 1 then return end
    mouse.down, mouse.pressed = true, true
    if inside(x, y, win.x, win.y, win.w - 44, 40) then win.drag = { x - win.x, y - win.y } end
end

function love.mousereleased(x, y, b)
    if b ~= 1 then return end
    mouse.down, mouse.released = false, true
    win.drag = nil
end

function love.update(dt)
    mouse.x, mouse.y = love.mouse.getPosition()
    if win.drag then
        win.x = math.min(math.max(mouse.x - win.drag[1], 0), g.getWidth() - win.w)
        win.y = math.min(math.max(mouse.y - win.drag[2], 0), g.getHeight() - 40)
    end
end

function love.draw()
    -- окно мода открывается везде (love.draw_in_menus), а часы — только в обычной игре
    if state.clock and ui.gameplay() then draw_clock() end
    if win.open then draw_window() end
    mouse.pressed, mouse.released = false, false
end

function love.quit() ui.capture(false) end

love.draw_in_menus = true      -- окно на F8 нужно и в меню игры

log.info("[ui_demo] загружен: F8 — меню мода")
