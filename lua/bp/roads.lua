-- Дороги: где ездят машины. Готовых данных о проезжей части игра не даёт (сетка навигации покрывает и тротуары,
-- и дорогу), поэтому ядро запоминает клетки CELL×CELL, по которым проезжают машины (скорость > MIN_SPEED), и
-- соседние (ширина машины и полосы). Карта копится и хранится в save/roads.lua — со временем покрывает улицы.
--   bp.roads.is_road(x, z) -> true/false
--   bp.roads.off_road(x, z, max) -> x, z ближайшей клетки не-дороги (до max см) или nil
--   bp.roads.count() -> сколько клеток известно
-- Консоль: ROADS — сколько известно, ROADS here — дорога ли под Солом.
local M = {}
local E = require("bp.entity")

local CELL = 300              -- см
local MIN_SPEED = 250         -- см/с: машина едет (стоящие на парковке — не дорога)
local TICK = 0.5
local SAVE_EVERY = 60         -- с
local FILE = "roads.lua"

local cells = {}              -- [ключ] = true
local count, dirty = 0, false
local function key(cx, cz) return cx * 65536 + cz end
local function cell_of(x, z) return math.floor(x / CELL), math.floor(z / CELL) end

local load_ok = false        -- файл прочитан (или его нет): только тогда можно перезаписывать
do
    local chunk = love and love.filesystem and love.filesystem.load(FILE)
    local ok, t = false, nil
    if chunk then ok, t = pcall(chunk) end
    if ok and type(t) == "table" then
        for _, k in ipairs(t) do if not cells[k] then cells[k] = true; count = count + 1 end end
        load_ok = true
    else
        load_ok = not (love and love.filesystem and love.filesystem.getInfo and love.filesystem.getInfo(FILE))
    end
end
local function save()
    if not dirty or not (love and love.filesystem) then return end
    if not load_ok then return end                         -- файл есть, но не прочитан — не затирать карту
    local out = { "return {" }
    local line = {}
    for k in pairs(cells) do
        line[#line + 1] = tostring(k)
        if #line >= 40 then out[#out + 1] = table.concat(line, ",") .. ","; line = {} end
    end
    if #line > 0 then out[#out + 1] = table.concat(line, ",") .. "," end
    out[#out + 1] = "}"
    love.filesystem.write(FILE, table.concat(out, "\n"))
    dirty = false
end

local function mark(x, z)
    local cx, cz = cell_of(x, z)
    for dx = -1, 1 do
        for dz = -1, 1 do
            local k = key(cx + dx, cz + dz)
            if not cells[k] then cells[k] = true; count = count + 1; dirty = true end
        end
    end
end

function M.is_road(x, z)
    local cx, cz = cell_of(x, z)
    return cells[key(cx, cz)] == true
end
function M.count() return count end
-- ближайшая клетка не-дороги (по кольцам вокруг)
function M.off_road(x, z, max)
    if not M.is_road(x, z) then return x, z end
    local cx, cz = cell_of(x, z)
    local rings = math.ceil((max or 1500) / CELL)
    for r = 1, rings do
        local best, bd
        for dx = -r, r do
            for dz = -r, r do
                if math.max(math.abs(dx), math.abs(dz)) == r and not cells[key(cx + dx, cz + dz)] then
                    local tx, tz = (cx + dx + 0.5) * CELL, (cz + dz + 0.5) * CELL
                    local d = (tx - x) ^ 2 + (tz - z) ^ 2
                    if not bd or d < bd then best, bd = { tx, tz }, d end
                end
            end
        end
        if best then return best[1], best[2] end
    end
    return nil
end

local acc, since_save = 0, 0
events.on("frame", function(dt)
    -- Песочница IDE не содержит загруженный vital.dll и массив сущностей.
    -- Не обращаться к игровым указателям до загрузки мира.
    if bp.is_sandbox() or not bp.in_game() then return end
    dt = dt or 0
    acc = acc + dt
    since_save = since_save + dt
    if acc < TICK then return end
    acc = 0
    local C = bp.car
    if not C or not C.velocity then return end
    for _, c in E.each("ecar") do
        local ok, vx, vy, vz = pcall(C.velocity, c)
        if ok and vx and (vx * vx + vz * vz) > MIN_SPEED * MIN_SPEED then
            local x, _, z = E.pos(c)
            mark(x, z)
        end
    end
    if since_save > SAVE_EVERY then since_save = 0; save() end
end)
events.on("game_saving", function() save() end)

console.register("ROADS", function(args)
    local cmd = (args or ""):lower():match("%S+") or ""
    if cmd == "here" then
        local pl = bp.player.ptr()
        if not pl then return "нет игрока" end
        local x, _, z = E.pos(pl)
        return M.is_road(x, z) and "под Солом — дорога" or "под Солом — не дорога (или машины тут ещё не ездили)"
    end
    return ("дорог известно: %d клеток (%.0f м²); ROADS here — дорога ли под Солом"):format(count, count * CELL * CELL / 10000)
end)

return M
