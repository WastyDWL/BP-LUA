-- Фон меню мультиплеера (bp.fe): стена из экранов загрузки игры, как у MTA:SA — плитки по дуге (по краям крупнее,
-- будто изогнутая стена вокруг зрителя), медленный сдвиг, затемнение к низу и отражение.
-- Картинки — plugins/bp-lua/assets/menu/thumbs/BACKSCREENnn.jpg: деплой распаковывает экраны загрузки из кэша игры
-- (CACHE\TEXTURES\BACKSCREEN, build/cache2tga.exe) и уменьшает до 400x300 (верхние 3/4 картинки — ниже чёрное поле).
-- Грузятся по 2 за кадр и проявляются плавно: меню открывается сразу, игра не подвисает. Нет картинок — градиент.
local A = {}

local DIR = "assets/menu/thumbs/"
local slots, born = nil, {}           -- slots[i] = имя файла | Image; born[i] — время появления
local next_i = 1

local function scan()
    slots = {}
    local root = love.filesystem.getSource() .. "\\"
    for i = 1, 30 do
        local name = DIR .. ("BACKSCREEN%02d.jpg"):format(i)
        local f = io.open(root .. name:gsub("/", "\\"), "rb")
        if f then f:close(); slots[#slots + 1] = name end
    end
    log.info(("[fe] фон меню: картинок %d"):format(#slots))
end
local function step(t)
    if not slots then scan() end
    for _ = 1, 2 do
        if next_i > #slots then return end
        local ok, im = pcall(love.graphics.newImage, slots[next_i])
        slots[next_i] = ok and im or false
        born[next_i] = t
        next_i = next_i + 1
    end
end
-- все картинки сразу (пока игра грузится — до первого кадра меню)
function A.preload(t)
    if not slots then scan() end
    while next_i <= #slots do step(t or 0) end
end
function A.count() return slots and #slots or 0 end
function A.release() slots, born, next_i = nil, {}, 1 end

function A.draw(t)
    step(t)
    local g = love.graphics
    local W, H = g.getDimensions()
    g.setColor(0, 0, 0, 1); g.rectangle("fill", 0, 0, W, H)
    if #slots == 0 then
        for i = 0, 20 do
            g.setColor(0.05 + i * 0.004, 0.06 + i * 0.004, 0.10 + i * 0.006, 1)
            g.rectangle("fill", 0, H * i / 21, W, H / 21 + 1)
        end
        return
    end
    local s = H / 1080
    local tw, th = 150 * s, 112 * s                 -- плитка в центре
    local gap = 10 * s
    local rows, cols = 5, 13
    local drift = (t * 6) % (tw + gap)               -- медленный сдвиг стены
    local cx, top = W / 2, 60 * s
    for c = -cols, cols do
        local x0 = c * (tw + gap) - drift
        local d = math.min(1, math.abs(x0) / (W * 0.55))
        local k = 1 + 0.55 * d * d                    -- по краям крупнее (дуга)
        local px = cx + x0 * (1 + 0.35 * d * d)
        local w, h = tw * k, th * k
        local y = top - (k - 1) * 70 * s
        for r = 0, rows - 1 do
            local idx = ((c + 100) * 7 + r * 3) % #slots + 1
            local yy = y + r * (h + gap * k)
            local im = slots[idx]
            if im and type(im) ~= "string" then
                local fade = 1 - r / rows * 0.55          -- к низу темнее
                local bright = (0.42 + 0.36 * (1 - d)) * fade
                g.setColor(bright, bright, bright, math.min(1, (t - born[idx]) * 2))
                g.draw(im, px - w / 2, yy, 0, w / im:getWidth(), h / im:getHeight())
            end
        end
        -- отражение под стеной
        local ry = y + rows * (h + gap * k)
        local idx = ((c + 100) * 7 + (rows - 1) * 3) % #slots + 1
        local im = slots[idx]
        if im and type(im) ~= "string" then
            g.setColor(0.18, 0.18, 0.2, 0.5 * math.min(1, (t - born[idx]) * 2))
            g.draw(im, px - w / 2, ry + h, 0, w / im:getWidth(), -h / im:getHeight() * 0.6)
        end
    end
    -- затемнение к низу (под меню) и по краям
    for i = 0, 30 do
        local a = math.min(1, (i / 30) ^ 1.6 * 1.1)
        g.setColor(0, 0, 0, a)
        g.rectangle("fill", 0, H * 0.45 + H * 0.55 * i / 31, W, H * 0.55 / 31 + 1)
    end
end

return A
