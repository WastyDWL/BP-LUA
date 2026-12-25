-- Клиентские скрипты ресурсов сервера (bp.mpruntime, M4 client-runtime; docs/multiplayer/SPEC-client-runtime.md).
--
-- bp.mpres сообщает "mp_resource_ready"(имя, { [путь] = файл в кэше }, ресурс) — здесь у ресурса своё окружение
-- (песочница: нет io, os, require, debug, глобалов ядра), скрипты shared, затем client — текстом из кэша, затем событие
-- onClientResourceStart. "mp_resource_stop" / выход из сети — onClientResourceStop, снимается всё, что ресурс
-- зарегистрировал (обработчики, таймеры, функции очистки API).
-- Каждый вызов кода ресурса — в сопрограмме с ловушкой по числу инструкций (M.BUDGET): бесконечный цикл
-- прерывается; M.MAX_OVERRUNS подряд — ресурс останавливается. Сопрограммам ресурса — тот же бюджет.
-- Расширение API (client-api): M.provide(function(env, r) … end) — добавить функции в окружение каждого ресурса;
-- r.cleanup(fn) — выполнить при стопе; M.trigger(имя, source, …) — событие во все ресурсы.
-- Консоль: MPRUNTIME.
local M = {}

M.BUDGET = 5000000           -- инструкций на один вызов кода ресурса
M.STEP = 10000               -- шаг ловушки (count hook)
M.MAX_OVERRUNS = 3

local resources = {}         -- [имя] = r
local order = {}             -- имена в порядке запуска
local providers = {}         -- функции API (client-api)
local declared = {}          -- [событие] = { remote = bool } — addEvent
M.root = setmetatable({ type = "root" }, { __metatable = false, __tostring = function() return "element:root" end })

local stats = { started = 0, stopped = 0, errors = 0, overruns = 0 }

-- ---------------------------------------------------------------- бюджет
local budget = { left = 0, res = nil }
local function hook()
    budget.left = budget.left - M.STEP
    if budget.left <= 0 then error("ресурс превысил бюджет инструкций (бесконечный цикл?)", 2) end
end
local function guarded_create(f)
    local co = coroutine.create(f)
    debug.sethook(co, hook, "", M.STEP)
    return co
end

local stop                    -- вперёд: остановка ресурса (ниже)

-- вызвать fn(…) кода ресурса r под бюджетом; -> ok, ошибка | результаты
local function run(r, what, fn, ...)
    if not r.running then return false, "ресурс остановлен" end
    local prev_left, prev_res = budget.left, budget.res
    budget.left, budget.res = M.BUDGET, r
    local co = guarded_create(fn)
    local res = table.pack(coroutine.resume(co, ...))
    budget.left, budget.res = prev_left, prev_res
    if not res[1] then
        local err = tostring(res[2])
        stats.errors = stats.errors + 1
        if err:find("бюджет инструкций", 1, true) then
            stats.overruns = stats.overruns + 1
            r.overruns = r.overruns + 1
            log.error(("[res:%s] %s: %s"):format(r.name, what, err))
            if r.overruns >= M.MAX_OVERRUNS then stop(r.name, "превышен бюджет " .. r.overruns .. " раза подряд") end
        else
            log.error(("[res:%s] %s: %s"):format(r.name, what, err))
        end
        return false, err
    end
    r.overruns = 0
    if coroutine.status(co) == "suspended" then
        log.error(("[res:%s] %s: coroutine.yield вне своей сопрограммы — вызов прерван"):format(r.name, what))
    end
    return table.unpack(res, 1, res.n)
end
M.run = run

-- ---------------------------------------------------------------- события ресурсов
-- обработчики всех ресурсов: [событие] = { {r, el, fn}, … }
local handlers = {}

local function add_handler(r, name, el, fn)
    if type(name) ~= "string" or type(fn) ~= "function" or el == nil then return false end
    local list = handlers[name] or {}
    handlers[name] = list
    for _, h in ipairs(list) do if h.r == r and h.el == el and h.fn == fn then return false end end
    list[#list + 1] = { r = r, el = el, fn = fn }
    return true
end
local function remove_handler(r, name, el, fn)
    local list = handlers[name]
    if not list then return false end
    for i, h in ipairs(list) do
        if h.r == r and h.el == el and h.fn == fn then table.remove(list, i); return true end
    end
    return false
end

-- событие во все ресурсы: обработчики на source или на root (в MTA root ловит всё); source/eventName — в окружении
function M.trigger(name, source, ...)
    local list = handlers[name]
    if not list or #list == 0 then return true end
    local copy = {}
    for i, h in ipairs(list) do copy[i] = h end
    for _, h in ipairs(copy) do
        local r = h.r
        if r.running and (h.el == source or h.el == M.root) then
            local env = r.env
            local ps, pn = rawget(env, "source"), rawget(env, "eventName")
            rawset(env, "source", source); rawset(env, "eventName", name)
            run(r, "обработчик " .. name, h.fn, ...)
            rawset(env, "source", ps); rawset(env, "eventName", pn)
        end
    end
    return true
end
-- событие объявлено как удалённое (addEvent(имя, true)) — client-api пропускает такие с сервера
function M.remote_allowed(name) return declared[name] and declared[name].remote or false end

-- ---------------------------------------------------------------- песочница
local function copy(t)
    local c = {}
    for k, v in pairs(t) do c[k] = v end
    return c
end

local function make_env(r)
    local env = {}
    for _, k in ipairs({ "assert", "error", "ipairs", "pairs", "next", "select", "tonumber", "tostring",
                         "type", "rawequal", "rawget", "rawset", "rawlen", "setmetatable" }) do env[k] = _G[k] end
    env.unpack = table.unpack
    -- pcall / xpcall ресурса не глушат превышение бюджета (иначе цикл с pcall внутри не прервать)
    local function rethrow(res)
        if not res[1] and budget.left <= 0 then error(res[2], 0) end
        return table.unpack(res, 1, res.n)
    end
    env.pcall = function(f, ...) return rethrow(table.pack(pcall(f, ...))) end
    env.xpcall = function(f, h, ...) return rethrow(table.pack(xpcall(f, h, ...))) end
    -- метатаблицы — только таблиц: через getmetatable("") ресурс достал бы общую таблицу string ядра
    env.getmetatable = function(v) if type(v) == "table" then return getmetatable(v) end return nil end
    local str = copy(string)
    str.dump = nil
    env.string, env.table, env.math, env.utf8 = str, copy(table), copy(math), copy(utf8)
    env.os = { clock = os.clock, time = os.time, date = os.date, difftime = os.difftime }
    local co = copy(coroutine)
    co.create = guarded_create                                   -- свои сопрограммы ресурса — тоже под бюджетом
    co.wrap = function(f)
        local c = guarded_create(f)
        return function(...)
            local res = table.pack(coroutine.resume(c, ...))
            if not res[1] then error(res[2], 2) end
            return table.unpack(res, 2, res.n)
        end
    end
    env.coroutine = co
    env.load = function(chunk, name, _, e)                       -- только текст, окружение — ресурса
        if type(chunk) ~= "string" then return nil, "load: только строка" end
        return load(chunk, "=" .. r.name .. ":" .. tostring(name or "load"), "t", type(e) == "table" and e or env)
    end
    local function out(...)
        local parts = table.pack(...)
        for i = 1, parts.n do parts[i] = tostring(parts[i]) end
        log.info(("[res:%s] %s"):format(r.name, table.concat(parts, "\t", 1, parts.n)))
    end
    env.print, env.outputDebugString = out, out
    env.root = M.root
    env.resourceRoot = r.root
    env.getThisResource = function() return r.handle end
    env.getResourceName = function(h) return type(h) == "table" and rawget(h, "name") or nil end
    env.addEvent = function(name, remote)
        if type(name) ~= "string" then return false end
        declared[name] = { remote = remote == true }
        return true
    end
    env.addEventHandler = function(name, el, fn) return add_handler(r, name, el, fn) end
    env.removeEventHandler = function(name, el, fn) return remove_handler(r, name, el, fn) end
    env.triggerEvent = function(name, source, ...) return M.trigger(name, source, ...) end
    env._G = env
    for _, p in ipairs(providers) do
        local ok, err = pcall(p, env, r)
        if not ok then log.error(("[mpruntime] API для %s: %s"):format(r.name, tostring(err))) end
    end
    return env
end

-- ---------------------------------------------------------------- старт / стоп
local function read(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local s = f:read("a")
    f:close()
    return s
end

local function start(name, files, info)
    if resources[name] then stop(name, "перезапуск") end
    local r = { name = name, version = info and info.version or "", running = true, overruns = 0, cleanups = {}, scripts = 0 }
    r.root = setmetatable({ type = "resource", name = name }, { __metatable = false,
        __tostring = function() return "element:resourceRoot:" .. name end })
    r.handle = setmetatable({ name = name }, { __metatable = false, __tostring = function() return "resource:" .. name end })
    r.cleanup = function(fn) if type(fn) == "function" then r.cleanups[#r.cleanups + 1] = fn end end
    r.files = files
    resources[name] = r
    order[#order + 1] = name
    r.env = make_env(r)
    local scripts = {}
    for _, p in ipairs(info and info.shared or {}) do scripts[#scripts + 1] = p end
    for _, p in ipairs(info and info.client or {}) do scripts[#scripts + 1] = p end
    for _, p in ipairs(scripts) do
        local text = files[p] and read(files[p])
        if not text then
            log.error(("[res:%s] нет файла скрипта %s в кэше"):format(name, p))
            stop(name, "ошибка загрузки")
            return
        end
        local fn, err = load(text, "@" .. name .. "/" .. p, "t", r.env)
        if not fn then
            log.error(("[res:%s] %s"):format(name, tostring(err)))
            stop(name, "ошибка в скрипте")
            return
        end
        if not run(r, p, fn) then
            if r.running then stop(name, "ошибка в скрипте " .. p) end
            return
        end
        r.scripts = r.scripts + 1
        if not r.running then return end
    end
    stats.started = stats.started + 1
    log.info(("[mpruntime] ресурс %s %s запущен (скриптов %d)"):format(name, r.version, r.scripts))
    M.trigger("onClientResourceStart", r.root, r.handle)
    events.emit("mp_resource_started", name)
end

stop = function(name, why)
    local r = resources[name]
    if not r then return end
    if r.running then M.trigger("onClientResourceStop", r.root, r.handle) end
    r.running = false
    resources[name] = nil
    for i = #order, 1, -1 do if order[i] == name then table.remove(order, i) end end
    for ev, list in pairs(handlers) do
        for i = #list, 1, -1 do if list[i].r == r then table.remove(list, i) end end
        if #list == 0 then handlers[ev] = nil end
    end
    for i = #r.cleanups, 1, -1 do
        local ok, err = pcall(r.cleanups[i])
        if not ok then log.error(("[mpruntime] очистка %s: %s"):format(name, tostring(err))) end
    end
    stats.stopped = stats.stopped + 1
    log.info(("[mpruntime] ресурс %s остановлен (%s)"):format(name, why or "стоп"))
    events.emit("mp_resource_stopped", name)
end

events.on("mp_resource_ready", function(name, files, info)
    if type(name) == "string" and type(files) == "table" then start(name, files, info) end
end)
events.on("mp_resource_stop", function(name) stop(name, "остановлен на сервере") end)
events.on("mp_status", function(st)
    if st == "online" then return end
    for i = #order, 1, -1 do stop(order[i], "нет соединения") end
end)

-- ---------------------------------------------------------------- API
function M.provide(fn) if type(fn) == "function" then providers[#providers + 1] = fn end end
function M.get(name) return resources[name] end
function M.each()
    local i = 0
    return function()
        i = i + 1
        local n = order[i]
        return n and resources[n]
    end
end
function M.start(name, files, info) return start(name, files, info) end   -- тесты
function M.stop(name, why) return stop(name, why) end
function M.stats() return stats end

if console and console.register then
    console.register("MPRUNTIME", function()
        local out = { ("запущено %d, остановлено %d, ошибок %d, превышений бюджета %d"):format(stats.started, stats.stopped,
            stats.errors, stats.overruns) }
        for _, n in ipairs(order) do
            local r = resources[n]
            local h = 0
            for _, list in pairs(handlers) do for _, x in ipairs(list) do if x.r == r then h = h + 1 end end end
            out[#out + 1] = ("%s %s: скриптов %d, обработчиков %d"):format(n, r.version, r.scripts, h)
        end
        return table.concat(out, "\n")
    end)
end

return M
