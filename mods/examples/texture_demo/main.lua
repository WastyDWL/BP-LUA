-- Текстуры в интерфейсах: картинки игры, свои картинки, рисование попиксельно, повтор, сохранение в PNG.
--
--   love.graphics.newImage("game:TEXTURES/HUD/hud1.tga")   -- файл из папки игры (TGA, PNG, JPG, BMP, DDS)
--   love.graphics.newImage("frame.png")                     -- файл мода: ищется в папке мода, bp-lua и игры
--   love.graphics.newQuad(x, y, w, h, img)                  -- кусок атласа (родные значки, рамки HUD)
--   love.image.newImageData(w, h) / :setPixel / :mapPixel / :paste / :encode("png", "файл.png")
--   love.graphics.newImage(imageData), image:replacePixels(imageData) — текстура из пикселей и её обновление
--   image:setWrap("repeat") + Quad больше картинки — плитка
--
-- F4 — показать/скрыть окно (в песочнице показано сразу). Клик по палитре — перекрасить узор.
local g = love.graphics

local open = not (hud and hud.available and hud.available())    -- в песочнице сразу
local atlas, icons = nil, {}
local pattern, pattern_img, tile
local hue = 0.08
local status = ""

-- Узор, нарисованный попиксельно: радиальный градиент выбранного цвета
local function hsv(h, s, v)
    local i = math.floor(h * 6) % 6
    local f = h * 6 - math.floor(h * 6)
    local p, q, t = v * (1 - s), v * (1 - f * s), v * (1 - (1 - f) * s)
    if i == 0 then return v, t, p elseif i == 1 then return q, v, p elseif i == 2 then return p, v, t
    elseif i == 3 then return p, q, v elseif i == 4 then return t, p, v else return v, p, q end
end
local function paint_pattern()
    local r, gg, b = hsv(hue, 0.75, 1)
    pattern:mapPixel(function(x, y)
        local dx, dy = (x - 63.5) / 64, (y - 63.5) / 64
        local d = math.sqrt(dx * dx + dy * dy)
        local ring = 0.5 + 0.5 * math.cos(d * 18)
        local a = math.max(0, 1 - d)
        return r * ring, gg * ring, b * ring, a
    end)
    if pattern_img then pattern_img:replacePixels(pattern) else pattern_img = g.newImage(pattern) end
end

function love.load()
    -- атлас родного HUD игры: 512×512, из него — значки (координаты подобраны по картинке)
    local ok, err = pcall(function() atlas = g.newImage("game:TEXTURES/HUD/hud1.tga") end)
    if ok then
        local W, H = atlas:getDimensions()
        icons = {
            g.newQuad(128, 66, 58, 46, W, H),    -- кнопка «да»
            g.newQuad(128, 126, 58, 50, W, H),   -- кнопка «нет»
            g.newQuad(422, 160, 40, 32, W, H),   -- малая галочка
            g.newQuad(471, 160, 40, 32, W, H),   -- малый крест
            g.newQuad(77, 199, 52, 40, W, H),    -- кнопка панели
        }
    else
        status = "Атлас игры не найден (нужна папка игры): " .. tostring(err)
    end
    pattern = love.image.newImageData(128, 128)
    paint_pattern()
    -- плитка 16×16 «шахматка», повторяется по Quad 6×4 клетки
    local t = love.image.newImageData(16, 16)
    t:mapPixel(function(x, y) local on = (x < 8) ~= (y < 8); return on and 0.85 or 0.25, on and 0.65 or 0.2, 0.2, 1 end)
    tile = g.newImage(t)
    tile:setWrap("repeat")
    tile:setFilter("nearest")
end

function love.keypressed(key)
    if key == "f4" then open = not open; ui.capture(open) end
    if key == "s" and open then
        pattern:encode("png", "texture_demo.png")
        status = "Сохранено: bp-lua/save/texture_demo.png"
    end
end

function love.mousepressed(x, y, b)
    if not open or b ~= 1 then return end
    local px, py = 40, g.getHeight() - 120
    if x >= px and x < px + 360 and y >= py and y < py + 24 then
        hue = (x - px) / 360
        paint_pattern()
    end
end

function love.draw()
    if not open then return end
    local W, H = g.getDimensions()
    g.setColor(0.06, 0.07, 0.08, 0.92); g.rectangle("fill", 20, 20, W - 40, H - 40, 10, 10)
    g.setColor(1, 1, 1)
    g.print("Текстуры: атлас HUD игры, ImageData, повтор, PNG.  S — сохранить узор,  F4 — закрыть", 40, 36)

    if atlas then
        g.print("game:TEXTURES/HUD/hud1.tga", 40, 64)
        g.draw(atlas, 40, 86, 0, 0.6)                       -- весь атлас, уменьшенный
        for i, q in ipairs(icons) do                        -- вырезанные значки, крупно
            g.draw(atlas, q, 380 + (i - 1) * 80, 100, 0, 1.2)
        end
        g.print("Quad: значки из атласа", 380, 86)
    end

    g.print("ImageData → Image (replacePixels)", 380, 200)
    g.draw(pattern_img, 380, 222, 0, 1.4)

    g.print("setWrap(\"repeat\")", 640, 200)
    g.draw(tile, g.newQuad(0, 0, 96, 64, 16, 16), 640, 222, 0, 2)

    -- палитра оттенков
    local px, py = 40, H - 120
    for i = 0, 35 do
        g.setColor(hsv(i / 36, 0.75, 1))
        g.rectangle("fill", px + i * 10, py, 10, 24)
    end
    g.setColor(1, 1, 1); g.rectangle("line", px + hue * 360 - 2, py - 2, 6, 28)
    g.print("клик — цвет узора", px, py + 30)
    if status ~= "" then g.setColor(1, 0.85, 0.5); g.print(status, 40, H - 60) end
end

love.draw_in_menus = true
