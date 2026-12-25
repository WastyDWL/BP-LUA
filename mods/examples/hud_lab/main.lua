-- Лаборатория HUD (F7): все объекты родного интерфейса игры — спрятать, найти, сохранить набор.
--
--   * флажок — объект показан/спрятан (объект продолжает жить и обновляться, игра ничего не замечает)
--   * клик по строке — объект мигает: сразу видно, что это на экране; повторный клик — перестать
--   * колесо мыши — прокрутка списка; «только текст» — оставить в списке текстовые объекты
--   * «Сохранить набор» пишет bp-lua/save/hud_hidden.lua — его подхватывает мод custom_hud
local gui = require("bp.gui")
local g = love.graphics

local open = false
local x, y, w, h = 40, 60, 640, 660
local ROW = 24
local objects = {}
local scroll = 0
local only_text = false
local blink = nil                 -- { id = ..., was = скрыт ли был до мигания }
local suppress = false
local refresh_at = 0
local status = ""

local function refresh()
    objects = {}
    for _, o in ipairs(hud.objects()) do
        if not only_text or o.type == "text" then objects[#objects + 1] = o end
    end
end

local function stop_blink()
    if blink then hud.hide_object(blink.id, blink.was); blink = nil end
end

local function save_set()
    local ids = hud.hidden_objects()
    if blink then                    -- мигающий объект сохраняем в его настоящем состоянии
        local out = {}
        for _, id in ipairs(ids) do if id ~= blink.id then out[#out + 1] = id end end
        if blink.was then out[#out + 1] = blink.id end
        ids = out
    end
    local parts = {}
    for _, id in ipairs(ids) do parts[#parts + 1] = tostring(id) end
    local ok = love.filesystem.write("hud_hidden.lua", "return { " .. table.concat(parts, ", ") .. " }\n")
    status = ok and ("сохранено объектов: %d"):format(#ids) or "не удалось сохранить"
    log.info("[hud_lab] набор: { " .. table.concat(parts, ", ") .. " }")
end

local function load_set()
    local chunk = love.filesystem.load("hud_hidden.lua")
    if not chunk then status = "нет сохранённого набора"; return end
    local ok, ids = pcall(chunk)
    if not ok or type(ids) ~= "table" then status = "набор повреждён"; return end
    stop_blink()
    hud.show_all_objects()
    for _, id in ipairs(ids) do hud.hide_object(id) end
    status = ("загружено объектов: %d"):format(#ids)
end

function love.keypressed(key)
    if key == "f7" then
        open = not open
        ui.capture(open)
        if open then refresh() else stop_blink() end
    end
end

function love.wheelmoved(dx, dy)
    if open then scroll = math.max(0, scroll - dy * 3) end
end

function love.update()
    if blink then hud.hide_object(blink.id, math.floor(love.timer.getTime() * 3) % 2 == 0) end
    if open and love.timer.getTime() > refresh_at then refresh(); refresh_at = love.timer.getTime() + 0.5 end
end

local function draw_list(lx, ly, lw, lh)
    local rows = math.floor(lh / ROW)
    scroll = math.min(scroll, math.max(0, #objects - rows))
    g.setScissor(lx, ly, lw, lh)
    for i = 1, rows do
        local o = objects[i + scroll]
        if not o then break end
        local ry = ly + (i - 1) * ROW
        local is_blink = blink and blink.id == o.id
        if is_blink then g.setColor(0.86, 0.45, 0.13, 0.25); g.rectangle("fill", lx, ry, lw, ROW) end
        local shown = not (is_blink and blink.was or (not is_blink and o.hidden))
        local now = gui.checkbox("o" .. o.id, "", shown, lx + 4, ry + 1, 24)
        if now ~= shown then
            if is_blink then blink.was = not now else hud.hide_object(o.id, not now) end
            log.info(("[hud_lab] объект %d (%s) %s"):format(o.id, o.type, now and "показан" or "спрятан"))
        end
        local label = ("#%-4d %-5s сл.%-2d"):format(o.id, o.type, o.layer)
        gui.label(label, lx + 34, ry + 3, nil, gui.theme.mute)
        if o.text and o.text ~= "" then gui.label(o.text, lx + 190, ry + 3, lw - 200) end
        if gui.inside(lx + 34, ry, lw - 34, ROW) and gui.mouse.released then
            if is_blink then stop_blink() else stop_blink(); blink = { id = o.id, was = o.hidden } end
        end
    end
    g.setScissor()
    if #objects > rows then
        local bh = lh * rows / #objects
        local by = ly + (lh - bh) * scroll / math.max(1, #objects - rows)
        g.setColor(1, 1, 1, 0.25); g.rectangle("fill", lx + lw - 5, by, 4, bh, 2, 2)
    end
end

function love.draw()
    if not open then return end
    local cy = gui.panel("Лаборатория HUD — объекты интерфейса игры", x, y, w, h)
    if not hud or not hud.objects_available() then
        gui.label("Объекты HUD недоступны (песочница или другая сборка игры)", x + 16, cy, w - 32, gui.theme.mute)
        return
    end
    local hidden = #hud.hidden_objects()
    gui.label(("объектов: %d, спрятано: %d. Клик по строке — мигание"):format(#objects, hidden), x + 16, cy, w - 32, gui.theme.mute)
    cy = cy + 26
    local bw = (w - 32 - 3 * 8) / 4
    if gui.button("hideall", "Спрятать все", x + 16, cy, bw, 30) then
        stop_blink(); for _, o in ipairs(hud.objects()) do hud.hide_object(o.id) end; log.info("[hud_lab] спрятаны все объекты")
    end
    if gui.button("showall", "Показать все", x + 16 + (bw + 8), cy, bw, 30) then
        stop_blink(); hud.show_all_objects(); log.info("[hud_lab] показаны все объекты")
    end
    if gui.button("save", "Сохранить набор", x + 16 + 2 * (bw + 8), cy, bw, 30) then save_set() end
    if gui.button("load", "Загрузить набор", x + 16 + 3 * (bw + 8), cy, bw, 30) then load_set() end
    cy = cy + 40
    local t = gui.checkbox("onlytext", "только текст", only_text, x + 16, cy, 180)
    if t ~= only_text then only_text = t; scroll = 0; refresh() end
    local s = gui.checkbox("supp", "подавлять сообщения игры", suppress, x + 220, cy, 300)
    if s ~= suppress then suppress = s; hud.suppress_messages(s) end
    cy = cy + 32
    draw_list(x + 12, cy, w - 24, y + h - cy - 34)
    gui.label(status, x + 16, y + h - 28, w - 32, gui.theme.mute)
end

function love.quit() stop_blink() end

love.draw_in_menus = true      -- лаборатория нужна и в окнах игры

log.info("[hud_lab] загружен: F7 — лаборатория HUD")
