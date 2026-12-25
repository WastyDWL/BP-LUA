-- Миникарта игры как картинка для своего радара (GTA-стиль: карта вращается, Сол в центре).
--
--   local img = bp.minimap.image()            -- love Image процедурной текстуры игры "MAP" (или nil)
--   local u, v = bp.minimap.player_texel(px, pz, img)   -- где на ней Сол (в пикселях картинки)
--   bp.minimap.texel_per_unit(img)            -- пикселей картинки на единицу мира
--   local t = bp.minimap.target()             -- цель компаса игры (активное задание/маршрут): {x, y, z} или nil
--
-- Откуда (XenusTextures.dlv 0x5000A3C0): текстуру MAP 512x512 игра собирает из растров клеток мира (MapData\*.bmp,
-- клетка 20000 ед. = 51 px, то есть 0.00255 px на единицу), север вверх, восток вправо. Середина текстуры - середина
-- клетки мира, в которой Сол: его смещение внутри клетки ((x + 10000) % 20000 - 10000) * 0.00255 px (0x5000A4D5,
-- остаток как в C - к нулю); там же игра рисует свою жёлтую стрелку. Перерисовывает текстуру раз в 0.3-0.5 с
-- (0x5000A290, последняя точка - f32 XenusTextures+anchor_x / +anchor_z), пока игра рисует миникарту (gta_hud
-- держит её включённой и уводит в картинку - hud.capture_minimap). Миникарта игры (Xenus+0x47C80) показывает
-- середину текстуры (uv 0.25..0.748) в квадрате 255 px; за краем (+-51000 ед.) Xenus прижимает метки к рамке.
local K = require("bp.known")
local M = {}
local MM = K.minimap

local img
function M.image()
    if not (bp.texture and bp.texture.available and bp.texture.available()) then return nil end
    if not img then
        local ok, i = pcall(bp.texture.image, MM.material)
        if not ok then return nil end
        img = i
    end
    local w = img:getDimensions()
    if not w or w <= 0 then return nil end
    return img
end

function M.texel_per_unit(i)
    i = i or img
    local w = i and i:getDimensions() or MM.size
    return MM.scale * w / MM.size
end

-- точка последней перерисовки (x, z) или nil
function M.anchor()
    local b = module.base("XenusTextures.dlv")
    if not b then return nil end
    local x, z = mem.read(b + MM.anchor_x, "f32"), mem.read(b + MM.anchor_z, "f32")
    if x ~= x or z ~= z then return nil end
    return x, z
end

-- пиксель картинки, где стоит Сол (px, pz - его позиция в мире). Где игра нарисовала свою жёлтую стрелку игрока,
-- ищем в самой текстуре (раз в find_every с) около середины; между поисками сдвигаем на пройденный путь.
-- Не нашли - середина текстуры.
local found, found_at = nil, -100
function M.player_texel(px, pz, i, now)
    i = i or img
    local w, h = i:getDimensions()
    local k = M.texel_per_unit(i)
    now = now or os.clock()
    if now - found_at > MM.find_every then
        found_at = now
        local r = MM.find_radius * w / MM.size
        local c = M.arrow_hidden and MM.marker_color or MM.arrow_color
        local ok, x, y, n = pcall(bp.texture.find_color, MM.material, c[1], c[2], c[3], M.arrow_hidden and 8 or MM.arrow_tol,
            math.floor(w / 2 - r), math.floor(h / 2 - r), math.floor(r * 2), math.floor(r * 2))
        if ok and x and n >= (M.arrow_hidden and 1 or MM.arrow_min_px) then
            if not found then log.info(("bp.minimap: стрелка игры в текстуре %.1f, %.1f (середина %d, %d), пикселей %d")
                :format(x, y, w // 2, h // 2, n)) end
            found = { u = x, v = y, px = px, pz = pz }
        elseif not ok then
            if found ~= false then log.warn("bp.minimap: " .. tostring(x)) end
            found = false
        end
    end
    if found then return found.u + (px - found.px) * k, found.v - (pz - found.pz) * k end
    return w / 2, h / 2
end

-- куда идти: точка маршрута (первая — цель компаса) или точка активного задания; {x, y, z} или nil
local tgt, tgt_at = nil, -100
function M.target(now)
    local b = module.base("Xenus.exe")
    if not b then return nil end
    if mem.read(b + K.map.compass_on, "u8") ~= 0 then
        local x, y, z = table.unpack(mem.read(b + K.map.compass_xz, "f32", 3))
        if x == x and not (x == 0 and z == 0) then return { x = x, y = y, z = z } end
    end
    now = now or os.clock()
    if now - tgt_at > 0.5 then                      -- миссии читаем не каждый кадр
        tgt_at = now
        local ok, t = pcall(require("bp.missions").active_point)
        tgt = ok and t or nil
    end
    return tgt
end

-- Своя жёлтая стрелка игры в текстуре не нужна (у радара своя): в коде миникарты (XenusTextures+arrow_read)
-- спрайт 9×9 стрелки читается из своей копии, где осталась одна точка редкого цвета — по ней bp.minimap
-- находит Сола, а под белой стрелкой радара её не видно. Большая карта (FULLMAP) рисует стрелку как раньше.
local arrow_tab, arrow_orig
function M.hide_game_arrow(on)
    local b = module.base("XenusTextures.dlv")
    if not b then return false end
    local at = b + MM.arrow_read
    -- исходная инструкция — по адресу таблицы игры (не из памяти: после перезагрузки скриптов там может быть наша)
    arrow_orig = string.char(0x8B, 0x04, 0x95) .. string.pack("<I4", b + MM.arrow_table)
    if mem.bytes(at, 3) ~= string.char(0x8B, 0x04, 0x95) then return false end
    if on then
        if not arrow_tab then
            arrow_tab = mem.alloc(81 * 4)
            for k = 0, 80 do mem.write(arrow_tab + k * 4, "u32", 0xFF000000) end
            local c = MM.marker_color
            mem.write(arrow_tab + 40 * 4, "u32", 0xFF000000 | (c[1] << 16) | (c[2] << 8) | c[3])
        end
        mem.patch(at, string.char(0x8B, 0x04, 0x95) .. string.pack("<I4", arrow_tab))
    else
        mem.patch(at, arrow_orig)
    end
    M.arrow_hidden = on
    return true
end

return M
