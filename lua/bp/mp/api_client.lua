-- Клиентское API ресурсов в стиле MTA (bp.mpapi, M4 client-api; docs/multiplayer/SPEC-client-api.md).
-- Подключается к песочнице client-runtime (bp.mpruntime.provide): каждому ресурсу — функции ниже, события клиента
-- (onClientRender, onClientKey, …) и события сервера, объявленные addEvent(имя, true).
-- Элементы — непрозрачные объекты (по номеру элемента сервера); указатели и память игры ресурсу не видны.
local E = require("bp.entity")
local P = require("bp.mp.protocol")
local RT = require("bp.mp.runtime")
local M = {}

-- ---------------------------------------------------------------- элементы
local proxies = {}           -- [номер] = объект
local ids = setmetatable({}, { __mode = "k" })    -- [объект] = номер
local function elem(id)
    id = math.tointeger(id)
    if not id then return nil end
    local e = proxies[id]
    if not e then
        e = setmetatable({}, { __metatable = false, __tostring = function() return "element:" .. id end })
        proxies[id] = e
        ids[e] = id
    end
    return e
end
local function id_of(e) return e ~= nil and ids[e] or nil end
local function is_player(id) local pl = bp.mp.players(); return id and pl and pl[id] ~= nil end
local function mpel(id) return id and bp.mpelem and bp.mpelem.get(id) end

-- значения с сервера: элементы (таблица с P.ElemMT) -> объекты; в ответ — наоборот
local function from_net(v, depth)
    if type(v) ~= "table" then return v end
    if getmetatable(v) == P.ElemMT then return elem(v.id) end
    if (depth or 0) > 8 then return nil end
    local out = {}
    for k, x in pairs(v) do out[from_net(k, (depth or 0) + 1)] = from_net(x, (depth or 0) + 1) end
    return out
end
local function to_net(v, depth)
    if type(v) == "table" then
        local id = ids[v]
        if id then return setmetatable({ id = id }, P.ElemMT) end
        if (depth or 0) > 8 then return nil end
        local out = {}
        for k, x in pairs(v) do out[to_net(k, (depth or 0) + 1)] = to_net(x, (depth or 0) + 1) end
        return out
    end
    if type(v) == "function" or type(v) == "userdata" or type(v) == "thread" then return nil end
    return v
end

local mbuf
-- где модель нарисована (клиентская сущность): серверный объект ставится в другой момент кадра — ники дёргались
local function model_pos(p)
    mbuf = mbuf or mem.alloc(32)
    local ok = pcall(bp.vital.clGetEntityModelParams, E.id(p), mbuf, mbuf + 12)
    if ok then return table.unpack(mem.read(mbuf, "f32", 3)) end
    return E.pos(p)
end

local function element_type(id)
    if is_player(id) then return "player" end
    local el = mpel(id)
    return el and el.type or nil
end
local function vehicle_of(id)
    local car = bp.mpelem and bp.mpelem.vehicle_of(id)
    if not car and bp.mpride then car = bp.mpride.passenger_of(id) end
    return car
end
local function position(id)
    if not id then return nil end
    if is_player(id) then
        local car = vehicle_of(id)
        local ent = car and bp.mpelem.entity(car)
        if ent and E.valid(ent) then return model_pos(ent) end
        if id == bp.mp.me() then
            local me = bp.player.ptr()
            if me and me ~= 0 then return E.pos(me) end
            return nil
        end
        return bp.mpsync.position(id)
    end
    local el = mpel(id)
    if not el then return nil end
    local ent = bp.mpelem.entity(el)
    if ent and E.valid(ent) then return model_pos(ent) end
    return el.x, el.y, el.z
end

-- ---------------------------------------------------------------- ввод: курсор и клавиатура по ресурсам
local want_cursor, want_input = {}, {}      -- [ресурс] = true
local function apply_input()
    local cur, inp = next(want_cursor) ~= nil, next(want_input) ~= nil
    if ui and ui.capture then ui.capture(cur or inp) end
    if ui and ui.cursor then ui.cursor(cur) end
end

-- ---------------------------------------------------------------- рисование: безопасное подмножество love.graphics
local GFX_FUNCS = { "rectangle", "circle", "ellipse", "arc", "line", "polygon", "points", "print", "printf", "setColor",
    "getColor", "setFont", "getFont", "setLineWidth", "getLineWidth", "getDimensions", "getWidth", "getHeight", "push",
    "pop", "translate", "scale", "rotate", "origin", "setScissor", "getScissor", "draw", "setBlendMode" }
local font_cache = {}
local function make_gfx(r)
    local g = love and love.graphics
    local t = {}
    if not g then return t end
    for _, k in ipairs(GFX_FUNCS) do if g[k] then t[k] = g[k] end end
    -- шрифт: размер или имя системного шрифта (только имя файла .ttf, без путей) и размер
    t.newFont = function(a, b)
        local name, size = nil, a
        if type(a) == "string" then name, size = a, b end
        size = math.max(6, math.min(200, math.floor(tonumber(size) or 12)))
        if name and not name:match("^[%w_%-]+%.ttf$") then error("gfx.newFont: только имя системного шрифта (например segoeui.ttf)", 2) end
        local key = (name or "") .. ":" .. size
        if not font_cache[key] then font_cache[key] = name and g.newFont(name, size) or g.newFont(size) end
        return font_cache[key]
    end
    -- картинка — только файл этого ресурса (из кэша)
    t.newImage = function(path)
        local f = type(path) == "string" and r.files and r.files[path]
        if not f then error("gfx.newImage: нет файла ресурса «" .. tostring(path) .. "»", 2) end
        return g.newImage(f)
    end
    return t
end

-- ---------------------------------------------------------------- таймеры
local timers = {}            -- [объект] = { r, fn, ms, times, next, args }
local function timer_obj(r)
    return setmetatable({}, { __metatable = false, __tostring = function() return "timer:" .. r.name end })
end
local function clock_ms() return math.floor((love and love.timer and love.timer.getTime() or os.clock()) * 1000) end

-- ---------------------------------------------------------------- окружение ресурса
RT.provide(function(env, r)
    env.root = RT.root
    env.localPlayer = bp.mp.me() and elem(bp.mp.me()) or nil
    env.getLocalPlayer = function() return bp.mp.me() and elem(bp.mp.me()) or nil end
    env.isElement = function(e) return id_of(e) ~= nil and element_type(id_of(e)) ~= nil end
    env.getElementType = function(e)
        if e == RT.root then return "root" end
        return element_type(id_of(e))
    end
    env.getElementID = function(e) local el = mpel(id_of(e)); return el and el.strid or nil end
    env.getElementsByType = function(tp)
        local out = {}
        if tp == "player" then
            for id in pairs(bp.mp.players() or {}) do out[#out + 1] = elem(id) end
        elseif type(tp) == "string" and bp.mpelem then
            for el in bp.mpelem.each(tp) do out[#out + 1] = elem(el.id) end
        end
        return out
    end
    env.getPlayerName = function(p)
        local pl = (bp.mp.players() or {})[id_of(p)]
        return pl and pl.name or nil
    end
    env.getPlayerTeam = function(p)
        local id = id_of(p)
        return is_player(id) and bp.mp.team(id) or nil
    end
    -- свой пинг до сервера (M5 net-time); чужих клиент не знает (их пинг — у сервера: getPlayerPing на сервере)
    env.getPlayerPing = function(p)
        if id_of(p) ~= bp.mp.me() or not bp.mp.ping then return false end
        local v = bp.mp.ping()
        return v and math.floor(v + 0.5) or false
    end
    env.getElementHealth = function(e)
        local id = id_of(e)
        if id == bp.mp.me() then
            local ok, hp = pcall(bp.player.hp_total)
            return ok and hp and hp * 100 or nil
        end
        local info = is_player(id) and bp.mpsync.info(id)
        return info and info.hp or nil
    end
    env.isPedDead = function(p)
        local id = id_of(p)
        if id == bp.mp.me() then local ok, a = pcall(bp.player.alive); return ok and not a end
        local info = is_player(id) and bp.mpsync.info(id)
        return info and not info.alive or false
    end
    env.getElementPosition = function(e) return position(id_of(e)) end
    env.getPedOccupiedVehicle = function(p)
        local car = vehicle_of(id_of(p))
        return car and elem(car.id) or nil
    end
    -- экран
    env.getScreenSize = function()
        if love and love.graphics then return love.graphics.getDimensions() end
        return 0, 0
    end
    env.getScreenFromWorldPosition = function(x, y, z)
        if type(x) ~= "number" or type(y) ~= "number" or type(z) ~= "number" or not bp.world_to_screen then return nil end
        return bp.world_to_screen(x, y, z)
    end
    env.isGameplay = function() return not ui or not ui.gameplay or ui.gameplay() end
    -- сеть
    env.triggerServerEvent = function(name, ...)
        if type(name) ~= "string" or name:sub(1, 2) == "__" then return false end
        local args = table.pack(...)
        for i = 1, args.n do args[i] = to_net(args[i]) end
        return bp.mp.trigger(name, table.unpack(args, 1, args.n))
    end
    env.sendChatMessage = function(text)
        if type(text) ~= "string" or text == "" or #text > 400 then return false end
        return bp.mp.say(text)
    end
    env.getConnectionState = function() return bp.mp.state(), bp.mp.reason() end
    env.outputChatBox = function(text, cr, cg, cb)
        RT.trigger("onClientChatMessage", RT.root, tostring(text), tonumber(cr) or 255, tonumber(cg) or 255, tonumber(cb) or 255)
        return true
    end
    -- ввод
    env.showCursor = function(on)
        want_cursor[r] = on and true or nil
        apply_input()
        return true
    end
    env.isCursorShowing = function() return want_cursor[r] == true end
    env.guiSetInputEnabled = function(on)
        want_input[r] = on and true or nil
        apply_input()
        return true
    end
    env.getCursorPosition = function()
        if love and love.mouse then return love.mouse.getPosition() end
        return 0, 0
    end
    -- время и таймеры
    env.getTickCount = clock_ms
    -- мс по часам сервера (net-time) — совпадает с getServerTime() на сервере; false, пока часы не сошлись
    env.getServerTime = function()
        local t = bp.mp.server_time and bp.mp.server_time()
        return t and t * 1000 or false
    end
    env.setTimer = function(fn, ms, times, ...)
        if type(fn) ~= "function" then return false end
        ms = math.max(50, tonumber(ms) or 0)
        local t = timer_obj(r)
        timers[t] = { r = r, fn = fn, ms = ms, times = math.tointeger(times) or 1, next = clock_ms() + ms, args = table.pack(...) }
        return t
    end
    env.killTimer = function(t) if timers[t] and timers[t].r == r then timers[t] = nil; return true end return false end
    env.isTimer = function(t) return timers[t] ~= nil end
    -- рисование
    env.gfx = make_gfx(r)
    r.cleanup(function()
        want_cursor[r], want_input[r] = nil, nil
        apply_input()
        for t, x in pairs(timers) do if x.r == r then timers[t] = nil end end
    end)
end)

-- ---------------------------------------------------------------- события клиента -> ресурсы
local function emit(name, source, ...) RT.trigger(name, source or RT.root, ...) end

events.on("draw", function()
    if not bp.mp or bp.mp.state() == "off" then return end
    if love and love.graphics then love.graphics.reset() end
    emit("onClientRender")
end)
events.on("frame", function(dt)
    -- таймеры
    local now = clock_ms()
    local due = {}
    for t, x in pairs(timers) do if now >= x.next then due[#due + 1] = t end end
    for _, t in ipairs(due) do
        local x = timers[t]
        if x then
            if x.times > 0 then
                x.times = x.times - 1
                if x.times == 0 then timers[t] = nil end
            end
            x.next = now + x.ms
            RT.run(x.r, "таймер", x.fn, table.unpack(x.args, 1, x.args.n))
        end
    end
    emit("onClientPreRender", nil, dt)
end)
events.on("keypressed", function(key) emit("onClientKey", nil, key, true) end)
events.on("keyreleased", function(key) emit("onClientKey", nil, key, false) end)
events.on("textinput", function(t) emit("onClientCharacter", nil, t) end)
events.on("mousepressed", function(x, y, b) emit("onClientClick", nil, b == 1 and "left" or b == 2 and "right" or "middle", "down", x, y) end)
events.on("mousereleased", function(x, y, b) emit("onClientClick", nil, b == 1 and "left" or b == 2 and "right" or "middle", "up", x, y) end)
events.on("mousemoved", function(x, y) emit("onClientCursorMove", nil, x, y) end)
events.on("wheelmoved", function(_, dy) emit("onClientMouseWheel", nil, dy) end)
events.on("mp_chat", function(text, color)
    local c = type(color) == "table" and color or {}
    emit("onClientChatMessage", nil, tostring(text), c[1] or 255, c[2] or 255, c[3] or 255)
end)
events.on("mp_status", function(st, reason) emit("onClientConnectionStatus", nil, st, reason) end)
events.on("mp_join", function(id) emit("onClientPlayerJoin", elem(id)) end)
events.on("mp_quit", function(id, _, reason) emit("onClientPlayerQuit", elem(id), reason) end)
events.on("mp_give", function(what, ok, text) emit("onClientGive", nil, what, ok, text) end)
-- события сервера (triggerClientEvent): только объявленные удалённо, не служебные
events.on("mp_event", function(name, args)
    if type(name) ~= "string" or name:sub(1, 2) == "__" or not RT.remote_allowed(name) then return end
    local a = {}
    for i = 1, #(args or {}) do a[i] = from_net(args[i]) end
    emit(name, nil, table.unpack(a, 1, #(args or {})))
end)

M.elem = elem
return M
