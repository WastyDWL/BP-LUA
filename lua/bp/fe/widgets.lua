-- Виджеты меню мультиплеера (bp.fe): шрифты, окно в стиле MTA (тёмная панель с заголовком), кнопка, поле ввода,
-- флажок, вкладки. Немедленный режим: каждый кадр рисуется заново, клики и клавиши — через W.click / W.key / W.text.
--   W.begin(mx, my, pressed)            — в начале кадра (позиция мыши, нажатие ЛКМ в этом кадре)
--   W.window(title, x, y, w, h)         — панель с заголовком
--   W.button(id, text, x, y, w, h)      -> true по нажатию
--   W.input(id, state, x, y, w, h, opt) — поле ввода; state.text; opt.password, opt.max, opt.hint
--   W.check(id, text, value, x, y)      -> новое значение
--   W.tabs(id, list, cur, x, y)         -> выбранная вкладка
local W = {}

W.C = {                                      -- цвета (как у тёмной темы MTA)
    panel = { 0.06, 0.07, 0.12, 0.93 }, title = { 0.10, 0.11, 0.20, 1 }, line = { 0.32, 0.34, 0.52, 1 },
    text = { 0.92, 0.93, 0.97, 1 }, dim = { 0.60, 0.62, 0.72, 1 }, btn = { 0.13, 0.14, 0.24, 1 },
    btn_hover = { 0.20, 0.22, 0.36, 1 }, field = { 0.86, 0.87, 0.90, 1 }, field_text = { 0.08, 0.08, 0.10, 1 },
    accent = { 0.96, 0.62, 0.18, 1 },
}

-- Шрифты: новый размер — сборка атласа глифов (десятки мс), поэтому не больше одного нового за кадр; пока нужного
-- нет — ближайший готовый того же начертания (меню открывается сразу, буквы доводятся за несколько кадров).
local fonts = {}
local made_this_frame = false
function W.font(size, bold)
    size = math.max(8, math.floor(size + 0.5))
    local key = size .. (bold and "b" or "")
    if fonts[key] then return fonts[key] end
    if made_this_frame then
        local best, bd
        for k, f in pairs(fonts) do
            local sz, b = tonumber(k:match("^%d+")), k:sub(-1) == "b"
            if b == (bold == true) and (not bd or math.abs(sz - size) < bd) then best, bd = f, math.abs(sz - size) end
        end
        if best then return best end
    end
    made_this_frame = true
    local ok, f = pcall(love.graphics.newFont, bold and "segoeuib.ttf" or "segoeui.ttf", size)
    fonts[key] = ok and f or love.graphics.newFont(size)
    return fonts[key]
end

local g
local mx, my, pressed = 0, 0, false
local focus = nil            -- поле ввода с фокусом
local typed, keys = {}, {}   -- за кадр: символы и клавиши
W.s = 1

-- Заранее (пока игра грузится, до первого кадра меню): шрифты всех размеров меню для масштаба s (высота экрана / 1080)
W.SIZES = { regular = { 11, 12, 13, 14, 15, 16, 17 }, bold = { 11, 15, 16, 17, 22, 24, 26, 28, 30, 84 } }
function W.prewarm(s)
    local n = 0
    for _, bold in ipairs({ false, true }) do
        for _, sz in ipairs(bold and W.SIZES.bold or W.SIZES.regular) do
            made_this_frame = false
            W.font(sz * s, bold)
            n = n + 1
        end
    end
    made_this_frame = false
    return n
end

function W.begin(x, y, click)
    g = love.graphics
    made_this_frame = false
    mx, my, pressed = x, y, click
    local _, H = g.getDimensions()
    W.s = H / 1080
end
function W.finish() typed, keys = {}, {} end
function W.text(t) typed[#typed + 1] = t end
function W.key(k) keys[#keys + 1] = k end
function W.focused() return focus end
function W.blur() focus = nil end
local function over(x, y, w, h) return mx >= x and mx < x + w and my >= y and my < y + h end
W.over = over
local function col(c, a) g.setColor(c[1], c[2], c[3], (a or 1) * (c[4] or 1)) end
W.col = col

function W.window(title, x, y, w, h)
    local s = W.s
    col(W.C.panel); g.rectangle("fill", x, y, w, h)
    col(W.C.title); g.rectangle("fill", x, y, w, 26 * s)
    col(W.C.line); g.rectangle("line", x + 0.5, y + 0.5, w - 1, h - 1)
    g.setFont(W.font(15 * s, true)); col(W.C.text)
    g.printf(title, x, y + 4 * s, w, "center")
    return over(x, y, w, h)
end

function W.button(id, text, x, y, w, h)
    local s = W.s
    local hov = over(x, y, w, h)
    col(hov and W.C.btn_hover or W.C.btn); g.rectangle("fill", x, y, w, h, 3 * s, 3 * s)
    col(W.C.line, 0.6); g.rectangle("line", x + 0.5, y + 0.5, w - 1, h - 1, 3 * s, 3 * s)
    g.setFont(W.font(15 * s)); col(W.C.text)
    local fh = W.font(15 * s):getHeight()
    g.printf(text, x, y + (h - fh) / 2, w, "center")
    return hov and pressed
end

-- удалить последний символ UTF-8
local function backspace(t)
    local n = utf8.offset(t, -1)
    return n and t:sub(1, n - 1) or ""
end
function W.input(id, st, x, y, w, h, opt)
    opt = opt or {}
    local s = W.s
    st.text = st.text or ""
    if pressed then
        if over(x, y, w, h) then focus = id elseif focus == id then focus = nil end
    end
    local on = focus == id
    if on then
        for _, t in ipairs(typed) do
            if #st.text < (opt.max or 64) and (not opt.filter or t:match(opt.filter)) then st.text = st.text .. t end
        end
        for _, k in ipairs(keys) do
            if k == "backspace" then st.text = backspace(st.text) end
        end
    end
    col(W.C.field, on and 1 or 0.85); g.rectangle("fill", x, y, w, h, 8 * s, 8 * s)
    local f = W.font(14 * s)
    g.setFont(f)
    local shown = opt.password and string.rep("•", utf8.len(st.text) or #st.text) or st.text
    if shown == "" and opt.hint and not on then col(W.C.dim); g.print(opt.hint, x + 8 * s, y + (h - f:getHeight()) / 2)
    else
        col(W.C.field_text)
        local caret = on and (math.floor(love.timer.getTime() * 2) % 2 == 0) and "|" or ""
        g.print(shown .. caret, x + 8 * s, y + (h - f:getHeight()) / 2)
    end
    return on
end

function W.check(id, text, value, x, y)
    local s = W.s
    local b = 14 * s
    col(W.C.field, 0.9); g.rectangle("fill", x, y, b, b, 2 * s, 2 * s)
    if value then col(W.C.field_text); g.setLineWidth(2 * s); g.line(x + 3 * s, y + b / 2, x + b / 2.4, y + b - 3 * s, x + b - 3 * s, y + 3 * s); g.setLineWidth(1) end
    g.setFont(W.font(14 * s)); col(W.C.text); g.print(text, x + b + 8 * s, y - 2 * s)
    local w = b + 10 * s + W.font(14 * s):getWidth(text)
    if pressed and over(x, y - 2 * s, w, b + 4 * s) then return not value end
    return value
end

-- ползунок: значение lo..hi; перетаскивание — пока ЛКМ зажата после нажатия на ползунок
local drag = nil
function W.slider(id, value, lo, hi, x, y, w, fmt)
    local s = W.s
    local h = 18 * s
    if pressed and over(x - 6 * s, y, w + 12 * s, h) then drag = id end
    if drag == id then
        if not love.mouse.isDown(1) then drag = nil
        else value = lo + math.max(0, math.min(1, (mx - x) / w)) * (hi - lo) end
    end
    local k = (value - lo) / (hi - lo)
    col(W.C.btn); g.rectangle("fill", x, y + h / 2 - 3 * s, w, 6 * s, 3 * s, 3 * s)
    col(W.C.accent); g.rectangle("fill", x, y + h / 2 - 3 * s, w * k, 6 * s, 3 * s, 3 * s)
    col(W.C.text); g.circle("fill", x + w * k, y + h / 2, 7 * s)
    g.setFont(W.font(13 * s)); col(W.C.dim)
    g.print(fmt and fmt(value) or tostring(math.floor(value + 0.5)), x + w + 12 * s, y)
    return value
end

-- выбор из списка: ‹ значение › (щелчок слева — назад, справа — вперёд); list — подписи, cur — номер
function W.choice(id, list, cur, x, y, w)
    local s = W.s
    local h = 24 * s
    local hov = over(x, y, w, h)
    col(hov and W.C.btn_hover or W.C.btn); g.rectangle("fill", x, y, w, h, 3 * s, 3 * s)
    local f = W.font(14 * s)
    g.setFont(f); col(W.C.accent)
    g.print("‹", x + 8 * s, y + (h - f:getHeight()) / 2)
    g.print("›", x + w - 16 * s, y + (h - f:getHeight()) / 2)
    col(W.C.text)
    g.printf(tostring(list[cur] or "?"), x + 20 * s, y + (h - f:getHeight()) / 2, w - 40 * s, "center")
    if pressed and hov and #list > 0 then
        if mx < x + w / 2 then cur = (cur or 1) - 1 else cur = (cur or 0) + 1 end
        if cur < 1 then cur = #list elseif cur > #list then cur = 1 end
    end
    return cur
end

function W.tabs(id, list, cur, x, y)
    local s = W.s
    local f = W.font(14 * s)
    g.setFont(f)
    for i, t in ipairs(list) do
        local w = f:getWidth(t) + 20 * s
        local h = 24 * s
        local on = i == cur
        col(on and W.C.btn_hover or W.C.btn, on and 1 or 0.7); g.rectangle("fill", x, y, w, h, 3 * s, 3 * s)
        col(on and W.C.text or W.C.dim); g.print(t, x + 10 * s, y + (h - f:getHeight()) / 2)
        if pressed and over(x, y, w, h) then cur = i end
        x = x + w + 3 * s
    end
    return cur
end

return W
