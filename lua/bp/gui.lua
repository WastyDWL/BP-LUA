-- bp.gui — маленький набор виджетов в стиле immediate mode поверх love.graphics.
-- Вызывайте функции внутри love.draw; состояние мыши библиотека ведёт сама.
--
--   local gui = require("bp.gui")
--   function love.draw()
--       local y = gui.panel("Окно", 100, 100, 300, 200)
--       if gui.button("ok", "OK", 116, y, 120, 30) then ... end
--       flag = gui.checkbox("flag", "Флажок", flag, 116, y + 40)
--   end
local gui = {}
local g = love.graphics

gui.theme = {
    bg = { 0.08, 0.09, 0.08, 0.92 }, title = { 0.86, 0.45, 0.13, 1 }, title_text = { 0.10, 0.06, 0.02, 1 },
    text = { 0.93, 0.91, 0.84, 1 }, mute = { 0.62, 0.60, 0.52, 1 }, btn = { 0.20, 0.22, 0.18, 1 },
    hot = { 0.30, 0.33, 0.26, 1 }, active = { 0.86, 0.45, 0.13, 1 },
}
local T = gui.theme
gui.font = g.newFont(15)
gui.title_font = g.newFont(19)

local m = { x = 0, y = 0, down = false, pressed = false, released = false, active = nil }
gui.mouse = m

events.on("mousepressed", function(x, y, b) if b == 1 then m.down, m.pressed, m.x, m.y = true, true, x, y end end)
events.on("mousereleased", function(x, y, b) if b == 1 then m.down, m.released, m.x, m.y = false, true, x, y end end)
events.on("mousemoved", function(x, y) m.x, m.y = x, y end)
-- сбрасываем «нажато/отпущено» после того, как все моды нарисовали кадр
events.on("draw", function() m.pressed, m.released = false, false; if not m.down then m.active = nil end end)

function gui.inside(x, y, w, h) return m.x >= x and m.y >= y and m.x < x + w and m.y < y + h end

function gui.panel(title, x, y, w, h)
    g.setColor(0, 0, 0, 0.35); g.rectangle("fill", x + 5, y + 7, w, h, 10, 10)
    g.setColor(T.bg); g.rectangle("fill", x, y, w, h, 10, 10)
    g.setColor(T.title); g.rectangle("fill", x, y, w, 36, 10, 10); g.rectangle("fill", x, y + 18, w, 18)
    g.setColor(T.title_text); g.setFont(gui.title_font); g.print(title, x + 14, y + 7)
    g.setFont(gui.font)
    return y + 48
end

function gui.label(text, x, y, w, color, align)
    g.setColor(color or T.text); g.setFont(gui.font)
    if w then g.printf(text, x, y, w, align or "left") else g.print(text, x, y) end
end

function gui.button(id, label, x, y, w, h)
    local hot = gui.inside(x, y, w, h)
    if hot and m.pressed then m.active = id end
    g.setColor((m.active == id and m.down and T.active) or (hot and T.hot) or T.btn)
    g.rectangle("fill", x, y, w, h, 5, 5)
    g.setColor(T.text); g.setFont(gui.font)
    g.printf(label, x, y + (h - gui.font:getHeight()) / 2, w, "center")
    return hot and m.released and m.active == id
end

function gui.checkbox(id, label, value, x, y, w)
    local hot = gui.inside(x, y, w or 260, 22)
    if hot and m.released then value = not value end
    g.setColor(hot and T.hot or T.btn); g.rectangle("fill", x, y, 22, 22, 4, 4)
    if value then
        g.setColor(T.title); g.setLineWidth(3)
        g.line(x + 5, y + 11, x + 9, y + 16, x + 17, y + 6)
        g.setLineWidth(1)
    end
    g.setColor(T.text); g.setFont(gui.font); g.print(label, x + 32, y + 1)
    return value
end

-- Полоска значения 0..1 с цветом от красного к зелёному
function gui.bar(x, y, w, h, v)
    v = math.min(math.max(v or 0, 0), 1)
    g.setColor(0.18, 0.18, 0.16, 0.9); g.rectangle("fill", x, y, w, h, h / 2, h / 2)
    g.setColor(1 - v * 0.6, 0.3 + v * 0.45, 0.22, 1); g.rectangle("fill", x, y, w * v, h, h / 2, h / 2)
end

return gui
