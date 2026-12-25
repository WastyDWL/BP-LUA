-- Карта игры (вкладка «Карта») для своих окон: игра (XenusTextures.dlv) рисует её в текстуру FULLMAP вместе с
-- отметкой игрока и маршрутом; мод показывает её как картинку (bp.texture.image) и двигает.
--
--   bp.map.open()               -- нарисовать карту (сдвиг 0, 0)
--   bp.map.pan(dx, dy)          -- сдвинуть (в пикселях карты) и перерисовать
--   local img, quad = bp.map.image()   -- love Image текстуры и Quad видимой части (как у окна игры)
--   bp.map.route()              -- точки маршрута { {x, y, z}, … }; bp.map.clear_route()
--   bp.map.edge_dir(vx, vy)     -- сдвиг для мыши у края (как у игры), bp.map.zoom_at(vx, vy) / unzoom() — ЛКМ,
--   bp.map.toggle_point(vx, vy) — ПКМ: точка маршрута
--   (vx, vy — координаты окна игры 800×600: карта в K.map.rect)
local K = require("bp.known")
local M = {}
local exe
local function A(off) exe = exe or module.base("Xenus.exe") or 0x59000000; return exe + off end

local shift_fn, flush_fn
local function fns()
    if not shift_fn then
        local a = module.proc("XenusTextures.dlv", "DLV_MapShift")
        local b = module.proc("XenusTextures.dlv", "DLV_MapReplacePoint")
        if not a or not b then error("bp.map: XenusTextures.dlv!DLV_MapShift не найдена") end
        shift_fn = native.fn(a, "cdecl", "iipii>v")
        flush_fn = native.fn(b, "cdecl", ">v")
    end
    return shift_fn, flush_fn
end

function M.available() return module.proc("XenusTextures.dlv", "DLV_MapShift") ~= nil end
function M.shift() return mem.read(A(K.map.shift_x), "i32"), mem.read(A(K.map.shift_y), "i32") end

function M.render()
    local shift, flush = fns()
    local sx, sy = M.shift()
    local n = math.max(0, math.min(K.map.route_max, mem.read(A(K.map.route_n), "i32")))
    local flag = (mem.read(A(K.map.target_on), "u8") ~= 0 and mem.read(A(K.map.target_off), "u8") == 0) and 1 or 0
    shift(sx, sy, A(K.map.route_pts), n, flag)
    flush()
    M.redraw()
end
-- Перерисовать текстуру карты (процедурная текстура DX8RENDER: рисует её XenusTextures.dlv по запросу движка)
function M.redraw() return bp.texture.prepare(K.map.material, 1) end
function M.open()
    mem.write(A(K.map.shift_x), "i32", 0)
    mem.write(A(K.map.shift_y), "i32", 0)
    M.render()
end
function M.pan(dx, dy)
    local sx, sy = M.shift()
    mem.write(A(K.map.shift_x), "i32", math.floor(sx + dx))
    mem.write(A(K.map.shift_y), "i32", math.floor(sy + dy))
    M.render()
end

local img, quad, quad_w
function M.image()
    if not img then
        img = bp.texture.image(K.map.material)
    end
    local w, h = img:getDimensions()
    if w > 0 and (not quad or quad_w ~= w) then
        local u = K.map.uv
        quad = love.graphics.newQuad(u[1] * w, u[2] * h, (u[3] - u[1]) * w, (u[4] - u[2]) * h, w, h)
        quad_w = w
    end
    return img, quad
end

-- Мышь у края карты (виртуальные координаты 800×600, как у окна игры): сдвиг -> dx, dy (±step или 0)
function M.edge_dir(vx, vy)
    local r, e, st = K.map.rect, K.map.edge, K.map.step
    if vx < r[1] or vx > r[3] or vy < r[2] or vy > r[4] then return 0, 0 end
    local dx = vx < e[1] and -st or (vx > e[2] and st or 0)
    local dy = vy < e[3] and -st or (vy > e[4] and st or 0)
    return dx, dy
end

local scale_fn
local function scale(...)
    if not scale_fn then
        local a = module.proc("XenusTextures.dlv", "DLV_MapScale")
        if not a then error("bp.map: XenusTextures.dlv!DLV_MapScale не найдена") end
        scale_fn = native.fn(a, "cdecl", "iiiff>v")
    end
    scale_fn(...)
end
local function trunc(v) return v >= 0 and math.floor(v) or math.ceil(v) end
local pos_buf
function M.zoomed() return mem.read(A(K.map.zoomed), "u8") ~= 0 end
-- Подробный вид клетки под точкой (vx, vy) карты — как ЛКМ в окне игры
function M.zoom_at(vx, vy)
    pos_buf = pos_buf or mem.alloc(32)
    local focus = bp.vital.clGetFocus(4)
    bp.vital.clGetEntityModelParams(focus, pos_buf, pos_buf + 12)
    local px, _, pz = table.unpack(mem.read(pos_buf, "f32", 3))
    local sx, sy = M.shift()
    local c, cell = K.map.center, K.map.cell
    local fx, fz = trunc((px + 10000) * 5e-5), trunc((pz + 10000) * 5e-5)
    local wx = (vx - c[1] + sx) / K.map.cell_px * cell
    local wz = (vy - c[2] + sy) / K.map.cell_px * -cell
    local cx, cz = trunc((wx + px + 10000) * 5e-5), trunc((wz + pz + 10000) * 5e-5)
    scale(1, cx - fx, cz - fz, wx, wz)
    mem.write(A(K.map.zoomed), "u8", 1)
    M.render()
end
function M.unzoom()
    scale(0, 0, 0, 0, 0)
    mem.write(A(K.map.zoomed), "u8", 0)
    M.render()
end

-- ПКМ по карте, как у окна игры: поставить точку маршрута под (vx, vy), убрать ближнюю или сбросить маршрут.
-- -> "added" | "removed" | "cleared" | "full"
function M.toggle_point(vx, vy)
    pos_buf = pos_buf or mem.alloc(32)
    bp.vital.clGetEntityModelParams(bp.vital.clGetFocus(4), pos_buf, pos_buf + 12)
    local px, py, pz = table.unpack(mem.read(pos_buf, "f32", 3))
    local sx, sy = M.shift()
    local c, cell = K.map.center, K.map.cell
    local x = px + (vx - c[1] + sx) / K.map.cell_px * cell
    local z = pz - (vy - c[2] + sy) / K.map.cell_px * cell
    local pts, n = A(K.map.route_pts), math.max(0, math.min(K.map.route_max, mem.read(A(K.map.route_n), "i32")))
    local result
    for i = 0, n - 1 do
        local ox, _, oz = table.unpack(mem.read(pts + i * 12, "f32", 3))
        if (ox - x) ^ 2 + (oz - z) ^ 2 < K.map.near2 then
            if i == n - 1 then n = 0; result = "cleared"
            else
                for j = i, n - 2 do mem.write(pts + j * 12, "f32", table.unpack(mem.read(pts + (j + 1) * 12, "f32", 3))) end
                n = n - 1; result = "removed"
            end
            break
        end
    end
    if not result then
        if n >= K.map.route_max then return "full" end
        mem.write(pts + n * 12, "f32", x, py, z)
        n = n + 1
        result = "added"
    end
    mem.write(A(K.map.route_n), "i32", n)
    if n > 0 then                                   -- первая точка — цель компаса
        local fx, _, fz = table.unpack(mem.read(pts, "f32", 3))
        mem.write(A(K.map.compass_xz), "f32", fx)
        mem.write(A(K.map.compass_xz) + 8, "f32", fz)
        mem.write(A(K.map.compass_on), "u8", 1)
    else
        mem.write(A(K.map.compass_on), "u8", 0)
    end
    M.render()
    return result
end

function M.route()
    local n = math.max(0, math.min(K.map.route_max, mem.read(A(K.map.route_n), "i32")))
    local out = {}
    for i = 0, n - 1 do
        local x, y, z = table.unpack(mem.read(A(K.map.route_pts) + i * 12, "f32", 3))
        out[#out + 1] = { x = x, y = y, z = z }
    end
    return out
end
-- Цель для задания: маршрут из одной точки — как ПКМ по карте игры: точка на карте, компас и стрелка радара
-- gta_hud ведут к ней. bp.map.set_target(x, z) (заменяет маршрут игрока), clear_target() — убрать, если маршрут
-- всё ещё наш; target() -> {x, z} цели компаса или nil.
local our_target = nil
function M.set_target(x, z)
    local pts = A(K.map.route_pts)
    local y = 0
    local pl = bp.player.ptr()
    if pl then y = select(2, bp.entity.pos(pl)) or 0 end
    mem.write(pts, "f32", x, y, z)
    mem.write(A(K.map.route_n), "i32", 1)
    mem.write(A(K.map.compass_xz), "f32", x)
    mem.write(A(K.map.compass_xz) + 8, "f32", z)
    mem.write(A(K.map.compass_on), "u8", 1)
    our_target = { x = x, z = z }
    pcall(M.render)
end
function M.clear_target()
    local t = M.target()
    if our_target and t and math.abs(t.x - our_target.x) < 1 and math.abs(t.z - our_target.z) < 1 then M.clear_route() end
    our_target = nil
end
function M.target()
    if mem.read(A(K.map.compass_on), "u8") == 0 then return nil end
    local x, _, z = table.unpack(mem.read(A(K.map.compass_xz), "f32", 3))
    return { x = x, z = z }
end
-- ---------------------------------------------------------------- метки модов
-- Значок в точке мира — на карте и радаре: их рисуют HUD-моды (modern_ui — на странице «Карта», gta_hud — на радаре).
--   bp.map.set_marker("car_thief", { x = …, z = …, icon = "thief_marker.png", label = "Угонщик" })
--   bp.map.remove_marker("car_thief");  bp.map.markers() -> { {key, x, z, icon, label}, … }
-- icon — картинка (ищется в папках модов), лучше квадратная и круглая; HUD сам выбирает размер.
local markers = {}
function M.set_marker(key, o)
    markers[key] = { key = key, x = o.x, z = o.z, icon = o.icon, label = o.label }
    if events and events.emit then events.emit("map_markers_changed") end
end
function M.remove_marker(key)
    if markers[key] == nil then return end
    markers[key] = nil
    if events and events.emit then events.emit("map_markers_changed") end
end
function M.markers()
    local out = {}
    for _, m in pairs(markers) do out[#out + 1] = m end
    table.sort(out, function(a, b) return a.key < b.key end)
    return out
end

-- Точка мира -> координаты окна карты игры (виртуальные 800×600, карта — в K.map.rect), как ПКМ по карте наоборот.
-- В подробном виде (ЛКМ) масштаб другой — тогда nil.
function M.world_to_view(x, z)
    if mem.read(A(K.map.zoomed), "u8") ~= 0 then return nil end
    pos_buf = pos_buf or mem.alloc(32)
    bp.vital.clGetEntityModelParams(bp.vital.clGetFocus(4), pos_buf, pos_buf + 12)
    local px, _, pz = table.unpack(mem.read(pos_buf, "f32", 3))
    local sx, sy = M.shift()
    local c, cell = K.map.center, K.map.cell
    return c[1] - sx + (x - px) / cell * K.map.cell_px, c[2] - sy - (z - pz) / cell * K.map.cell_px
end

function M.clear_route()
    mem.write(A(K.map.route_n), "i32", 0)
    mem.write(A(K.map.compass_on), "u8", 0)
    M.render()
end

return M
