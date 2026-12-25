-- Колбэки LÖVE для модов: love.load, love.update, love.draw, love.mousepressed, love.keypressed, love.textinput...
--
-- У каждого мода своя таблица love (её создаёт ядро): колбэки, записанные модом, видит только он, а функции API
-- (love.graphics, love.mouse...) общие. Библиотеки, подключённые через require, видят общую таблицу love:
-- если такая библиотека сама ставит love.draw и т.п., эти колбэки тоже вызываются (после модов).
--
-- Ошибка в колбэке пишется в журнал и не мешает другим модам; после 5 ошибок подряд колбэк отключается.
local M = {}
if type(love) ~= "table" then return M end

local MAX_FAILS = 5
local fails = setmetatable({}, { __mode = "k" })   -- [таблица love] = { [имя колбэка] = ошибок подряд }

local function call(owner, t, name, ...)
    local f = rawget(t, name)
    if type(f) ~= "function" then return end
    local ok, err = xpcall(f, debug.traceback, ...)
    local per = fails[t]
    if ok then
        if per and per[name] then per[name] = nil end
        return
    end
    log.error(("love.%s @ %s: %s"):format(name, owner, tostring(err)))
    per = per or {}
    fails[t] = per
    per[name] = (per[name] or 0) + 1
    if per[name] >= MAX_FAILS then
        rawset(t, name, nil)
        log.error(("love.%s @ %s отключён после %d ошибок подряд"):format(name, owner, MAX_FAILS))
    end
end

local function each(name, ...)
    for _, p in ipairs(host.love_proxies()) do call(p.name, p.love, name, ...) end
    call("(библиотеки)", love, name, ...)
end
M.each = each

-- Относительные пути картинок и шрифтов ищутся и в папках модов (а "game:путь" — от папки игры)
local function set_search_paths()
    local g = love.graphics
    if not g or not g._setSearchPaths then return end
    local dirs = {}
    for _, m in ipairs(host.mods()) do dirs[#dirs + 1] = m.dir end
    g._setSearchPaths(dirs)
end

events.on("init", function() set_search_paths(); each("load", {}) end)
local devcon = require("bp.devconsole")             -- консоль ядра («`» / «ё»): клавиши получает раньше модов
events.on("frame", function(dt) if devcon.update then devcon.update(dt) end; each("update", dt) end)
events.on("shutdown", function() each("quit") end)

-- love.preview (необязательно) — показать пример интерфейса без игры: песочница вызывает его, когда мод открыт,
-- и по кнопке «показать снова». Пусть ставит демо-состояние, не трогая игру (bp.is_sandbox() тоже подскажет).
-- love.draw вызывается только в обычной игре: не в главном меню, не при загрузке, не в инвентаре и окнах
-- игры (ui.screen() решает ядро). Мод, которому нужно рисовать и там, пишет love.draw_in_menus = true.
local function may_draw(t)
    return rawget(t, "draw_in_menus") or not ui or not ui.gameplay or ui.gameplay()
end

events.on("draw", function()
    local g = love.graphics
    local under = rawget(love, "draw_under") ~= nil
    for _, p in ipairs(host.love_proxies()) do
        if rawget(p.love, "draw") and may_draw(p.love) then g.reset(); call(p.name, p.love, "draw") end
        if rawget(p.love, "draw_under") then under = true end
    end
    if rawget(love, "draw") and may_draw(love) then g.reset(); call("(библиотеки)", love, "draw") end
    if devcon.draw then local ok, err = pcall(devcon.draw); if not ok then log.error("devconsole: " .. tostring(err)) end end
    if g._setDrawUnder then g._setDrawUnder(under) end
end)

-- love.draw_under: слой под HUD игры — рисуется до родных объектов HUD (модели предметов, полосы, надписи), так
-- что они оказываются поверх. Для своих окон, в которых игра сама рисует иконки предметов (hud.add_model).
-- Вызывается всегда (и в меню игры): мод сам решает, рисовать ли.
events.on("draw_under", function()
    local g = love.graphics
    for _, p in ipairs(host.love_proxies()) do
        if rawget(p.love, "draw_under") then g.reset(); call(p.name, p.love, "draw_under") end
    end
    if rawget(love, "draw_under") then g.reset(); call("(библиотеки)", love, "draw_under") end
end)

for _, name in ipairs({ "mousepressed", "mousereleased", "mousemoved", "wheelmoved",
                        "keypressed", "keyreleased", "textinput", "focus" }) do
    events.on(name, function(...)
        if devcon.grab then
            local ok, taken = pcall(devcon.grab, name, ...)
            if ok and taken then return end
            if not ok then log.error("devconsole: " .. tostring(taken)) end
        end
        each(name, ...)
    end)
end

-- love.math: то, что удобнее сделать на Lua
local lm = love.math
function lm.random(a, b)
    if a == nil then return math.random() end
    if b == nil then return math.random(a) end
    return math.random(a, b)
end
function lm.randomNormal(stddev, mean)
    stddev, mean = stddev or 1, mean or 0
    local u1, u2 = 1 - math.random(), math.random()
    return mean + stddev * math.sqrt(-2 * math.log(u1)) * math.cos(2 * math.pi * u2)
end
function lm.setRandomSeed(s) math.randomseed(s) end

return M
