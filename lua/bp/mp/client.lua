-- Клиент мультиплеера bp: игра подключается к отдельному серверу bp-server.exe (как MTA / Garry's Mod).
-- Игра идёт как обычная одиночная (весь остров), мир и других игроков задаёт сервер.
--
-- Запуск: xenus.exe map\world.map -mp адрес[:порт] -mpname Ник [-mppass пароль]   (порт по умолчанию 22010).
-- Карту указывать обязательно: с параметрами запуска Xenus пропускает меню и сразу зовёт gameLaunch с картой
-- из командной строки (ищет «.MAP»); без неё — пустой мир без точек старта, игрок не создаётся.
--   bp.mp.connect(адрес, порт, ник, пароль)   bp.mp.disconnect()
--   bp.mp.state() -> "off" | "connecting" | "online"     bp.mp.me() -> мой номер     bp.mp.players() -> { [id] = {id, name} }
--   bp.mp.say(текст)                         -- чат; «/команда …» — команда сервера
--   bp.mp.trigger(имя, …)                    -- событие на сервер (там: addEvent(имя, true) + addEventHandler)
--   bp.mp.on(имя, function(…) end)           -- событие с сервера (triggerClientEvent)
-- События ядра: mp_status(состояние, причина), mp_chat(текст, {r,g,b}), mp_join(id, имя), mp_quit(id, имя, причина),
-- mp_team(id, команда).  bp.mp.team(id) -> 0 красные | 1 синие.
-- Соединение переживает пересоздание Lua (загрузка, новая игра): хост ENet именованный, состояние — в h:stash().
local P = require("bp.mp.protocol")
local M = {}

local S = { status = "off", players = {}, peer = nil, me = nil, server = nil, reason = nil }
local host
local handlers = {}
local cmdline_target          -- ниже

local function save_state()
    if not host then return end
    host:stash(P.encode(0, { status = S.status, players = S.players, peer = S.peer, me = S.me, server = S.server, world = S.world,
                             addr = S.addr, name = S.name, t0 = S.t0, ctx = S.ctx, ext = S.ext, spawn = S.spawn }))
end
local function set_status(st, reason)
    S.status, S.reason = st, reason
    save_state()
    events.emit("mp_status", st, reason)
    log.info(("[mp] %s%s"):format(st, reason and (": " .. reason) or ""))
end

local function now() return love and love.timer and love.timer.getTime() or os.clock() end
-- часы сервера (M5 net-time, docs/multiplayer/SPEC-net-time.md): запросы TIME с подключения, оценка — bp.mp.nettime
local NT = require("bp.mp.nettime")
local clock = NT.new()
local clock_logged = false
-- часы для net-time — те же, что время приёма ev.t у потока ENet (net.now, мс): пинг без задержки кадра
local function clock_now() return net and net.now and net.now() or now() * 1000 end
-- счёт трафика (M5 net-stats, docs/multiplayer/SPEC-net-stats.md): каждый пакет по виду (имя типа протокола)
local NS = require("bp.mp.netstats")
local stats = NS.new(5)
local KIND = { [NT.TYPE] = "TIME" }
for k, v in pairs(P.T) do KIND[v] = k end
local function count(dir, data) stats:add(dir, KIND[data:byte(1)] or "?", #data, now()) end
local stats_logged_at = nil

local function send(tp, v, channel, reliable)
    if not (host and S.peer) then return false end
    local data = P.encode(tp, v)
    count("out", data)
    return host:send(S.peer, channel or P.CH_RELIABLE, data, reliable ~= false)
end

function M.state() return S.status end
-- игра — клиент мультиплеера bp: запущена с -mp или подключена (мир решает сервер, одиночные системы выключены)
local launched
function M.client()
    if S.status ~= "off" then return true end
    if launched == nil then launched = cmdline_target() ~= nil end
    return launched
end
-- сырые данные (синхронизация, bp.mpsync): первым байтом — тип сообщения
function M._send_raw(data, channel, reliable)
    if not (host and S.peer) or S.status ~= "online" then return false end
    count("out", data)
    return host:send(S.peer, channel or P.CH_SYNC, data, reliable == true)
end
function M.reason() return S.reason end
-- трафик: bp.mp.netstats() -> счётчик (shared/netstats.lua); bp.mp.link() -> { rtt, rtt_var, loss, … } ENet | nil
function M.netstats() return stats end
function M.link() if host and S.peer then local ok, s = pcall(host.stats, host, S.peer); return ok and s or nil end end
-- часы сервера: секунды | nil (пока < 3 ответов TIME); пинг до сервера, мс (медиана RTT) | nil
function M.server_time() local t = clock:server_time(clock_now()); return t and t / 1000 or nil end
function M.ping() return clock:ping() end
-- сообщение протокола на сервер (bp.mpelem: данные элементов)
function M._send(tp, v) return S.status == "online" and send(tp, v) or false end
-- Метка времени синхронизации (MTA SyncTimeContext): сервер, переставляя игрока (spawnPlayer, setElementPosition),
-- присылает новую метку; клиент, поставив Сола, пишет её во все SYNC. Пакеты со старой меткой сервер выбрасывает.
function M.ctx() return S.ctx or 0 end
-- данные модулей, переживающие пересоздание Lua (в stash хоста): bp.mp.persist(ключ, значение) / persisted(ключ)
function M.persist(key, v) S.ext = S.ext or {}; S.ext[key] = v; save_state() end
function M.persisted(key) return S.ext and S.ext[key] end
function M.set_ctx(c) S.ctx = math.tointeger(c) or 0; save_state() end
function M.me() return S.me end
function M.server_name() return S.server end
-- настройки мира, которые прислал сервер: bp.mp.world().story и т.п. (пусто, пока нет связи)
function M.world() return S.world or {} end
-- точка появления от сервера при входе { x, y, z, a, ctx } | nil (bp.mpworld создаёт героя сразу в ней)
function M.initial_spawn() return S.spawn end
function M.clear_initial_spawn() S.spawn = nil; save_state() end
function M.players() return S.players end
function M.on(name, fn) handlers[name] = handlers[name] or {}; table.insert(handlers[name], fn) end
-- команда игрока: 0 — красные, 1 — синие (сервер: setPlayerTeam)
function M.team(id) local p = S.players[id or S.me]; return p and p.team or 0 end
M.on("__team", function(id, team)
    local p = S.players[id]
    if p then p.team = team; save_state() end
    events.emit("mp_team", id, team)
end)

function M.say(text)
    text = tostring(text or "")
    if text == "" then return false end
    if S.status ~= "online" then events.emit("mp_chat", "Нет связи с сервером", { 255, 120, 120 }); return false end
    return send(P.T.CHAT, { text = text })
end

function M.trigger(name, ...)
    local args = table.pack(...)
    args.n = nil
    return send(P.T.EVENT, { name = name, args = args })
end

function M.connect(addr, port, name, password)
    if host and S.peer then M.disconnect() end
    host = host or net.client("bp.mp")
    -- сеть — в своём потоке ядра (раз в 1 мс): подтверждения и отправка сразу, а не раз в кадр (пинг 40..100 мс на
    -- одном ПК был временем кадров, «потери» — запоздалыми подтверждениями, 2026-10-19)
    if host.threaded then pcall(host.threaded, host, true) end
    S.addr, S.name, S.password = ("%s:%d"):format(addr, port or P.DEFAULT_PORT), name, password or ""
    S.players, S.me, S.server, S.ctx = {}, nil, nil, 0
    clock, clock_logged = NT.new(), false
    local peer, err = host:connect(addr, port or P.DEFAULT_PORT)
    if not peer then return set_status("off", err) end
    pcall(host.timeout, host, peer, 30000, 300000)   -- свёрнутая игра не обслуживает сеть — ждать до 5 мин
    S.peer, S.t0 = peer, now()
    set_status("connecting", S.addr)
    return true
end

function M.disconnect()
    if host and S.peer then host:disconnect(S.peer, false); host:flush() end
    S.peer = nil
    set_status("off", "отключено")
end

local function on_message(data, t)
    count("in", data)
    if data:byte(1) == NT.TYPE then                    -- ответ на TIME — часы сервера
        if clock:on_reply(data, t or clock_now()) and clock:ready() and not clock_logged then
            clock_logged = true
            log.info(("[mp] часы сервера: смещение %.0f мс, пинг %.0f мс"):format(clock.offset, clock:ping()))
        end
        return
    end
    if data:byte(1) == P.T.SYNC then                   -- синхронизация — двоичная, разбирает bp.mpsync
        if bp.mpsync then bp.mpsync._on_raw(data) end
        return
    end
    if data:byte(1) == P.T.VSYNC then                  -- машины — двоичное, разбирает bp.mpelem
        local ok, err = pcall(function() bp.mpelem._on_vsync(data) end)
        if not ok then log.error("[mp] машины: " .. tostring(err)) end
        return
    end
    if data:byte(1) == P.T.RES_CHUNK then              -- куски файлов ресурсов — bp.mpres (M4)
        local ok, err = pcall(function() if bp.mpres then bp.mpres._on_chunk(data) end end)
        if not ok then log.error("[mp] файлы ресурсов: " .. tostring(err)) end
        return
    end
    if data:byte(1) == P.T.PSYNC then                  -- NPC сервера — двоичное, разбирает bp.mpped
        local ok, err = pcall(function() if bp.mpped then bp.mpped._on_psync(data) end end)
        if not ok then log.error("[mp] NPC: " .. tostring(err)) end
        return
    end
    local tp, v = P.decode(data)
    if not tp or type(v) ~= "table" then return end
    if tp >= P.T.ELEM_ADD and tp <= P.T.ELEM_POS then           -- элементы сервера — bp.mpelem
        local ok, err = pcall(function() bp.mpelem._on(tp, v) end)
        if not ok then log.error("[mp] элементы: " .. tostring(err)) end
        return
    end
    if tp == P.T.WORLD then                              -- время и погода сервера — bp.mpworld
        local ok, err = pcall(function() bp.mpworld._on_world(v) end)
        if not ok then log.error("[mp] мир: " .. tostring(err)) end
        return
    end
    if tp == P.T.DAMAGE then                             -- попадание по мне принято сервером — bp.mpcombat
        local ok, err = pcall(function() bp.mpcombat._on_damage(v) end)
        if not ok then log.error("[mp] урон: " .. tostring(err)) end
        return
    end
    if tp == P.T.WELCOME then
        S.me, S.server = v.id, v.server
        S.world = type(v.world) == "table" and v.world or {}       -- настройки мира от сервера (story и т.д.)
        S.spawn = type(v.spawn) == "table" and v.spawn or nil       -- точка появления: герой создаётся сразу в ней
        S.players = {}
        for _, p in ipairs(v.players or {}) do S.players[p.id] = { id = p.id, name = p.name, team = p.team or 0 } end
        S.players[v.id] = { id = v.id, name = S.name, team = v.team or 0 }
        set_status("online", v.server)
        log.info(("[mp] сборка мультиплеера %s"):format(P.BUILD))
        if v.motd and v.motd ~= "" then events.emit("mp_chat", v.motd, { 255, 200, 80 }) end
    elseif tp == P.T.REJECT then
        -- отказ (имя занято, сборка, пароль): сессии нет — не «продолжать» её после пересоздания Lua
        if host and S.peer then pcall(host.disconnect, host, S.peer, true) end
        S.peer, S.me, S.server, S.spawn = nil, nil, nil, nil
        set_status("off", v.reason)
        events.emit("mp_chat", "Сервер: " .. tostring(v.reason), { 255, 120, 120 })
    elseif tp == P.T.CHAT then
        events.emit("mp_chat", tostring(v.text or ""), v.color or { 255, 255, 255 })
    elseif tp == P.T.JOIN then
        S.players[v.id] = { id = v.id, name = v.name, team = v.team or 0 }
        save_state()
        events.emit("mp_join", v.id, v.name)
    elseif tp == P.T.QUIT then
        local p = S.players[v.id]
        S.players[v.id] = nil
        save_state()
        events.emit("mp_quit", v.id, p and p.name, v.reason)
    elseif tp == P.T.EVENT then
        local list = handlers[v.name]
        local args = v.args or {}
        for _, fn in ipairs(list or {}) do
            local ok, err = pcall(fn, table.unpack(args, 1, #args))
            if not ok then log.error(("[mp] событие %s: %s"):format(tostring(v.name), tostring(err))) end
        end
        events.emit("mp_event", v.name, args)
    end
end

events.on("frame", function()
    if not host then return end
    for _, ev in ipairs(host:service(0)) do
        if ev.peer == S.peer then
            if ev.type == "connect" then
                send(P.T.HELLO, { v = P.VERSION, build = P.BUILD, name = S.name, password = S.password })
            elseif ev.type == "disconnect" then
                S.peer = nil
                if S.status ~= "off" then set_status("off", S.reason or "связь потеряна") end
            elseif ev.type == "receive" then
                on_message(ev.data, ev.t)
            end
        end
    end
    if S.peer and S.status ~= "off" and clock:due(clock_now()) then
        local req = clock:request(clock_now())
        count("out", req)
        pcall(host.send, host, S.peer, P.CH_SYNC, req, false)
    end
    -- раз в минуту — сеть в журнал (net-stats)
    if S.status == "online" then
        local t = now()
        stats_logged_at = stats_logged_at or t
        if t - stats_logged_at >= 60 then
            stats_logged_at = t
            local ip, ib = stats:rate("in", nil, t)
            local op, ob = stats:rate("out", nil, t)
            local l = M.link() or {}
            log.info(("[mp] сеть: пинг %s мс (±%s), потери %.1f%%, вход %.1f КБ/с (%.0f п/с), выход %.1f КБ/с (%.0f п/с)")
                :format(clock:ping() and ("%.0f"):format(clock:ping()) or "?", tostring(l.rtt_var or "?"), l.loss or 0,
                ib / 1024, ip, ob / 1024, op))
        end
    end
    if S.status == "connecting" and now() - (S.t0 or now()) > 10 then
        if host and S.peer then host:disconnect(S.peer, true) end
        S.peer = nil
        set_status("off", "сервер не отвечает")
    end
end)

-- ключи запуска: -mp адрес[:порт] -mpname Ник -mppass пароль
local function cmdline()
    local buf = mem.alloc(1024)
    local ok = pcall(bp.vital.stGetCmdLine, buf)
    local s = ok and mem.read_string(buf) or ""
    mem.free(buf)
    local function arg(key) return s:match("%s" .. key .. "%s+(%S+)") or s:match("^" .. key .. "%s+(%S+)") end
    return arg("%-mp"), arg("%-mpname"), arg("%-mppass")
end

function cmdline_target() return (cmdline()) end

-- вход из меню мультиплеера (bp.fe): сервер выбран в меню, игра начинает новую (Xenus!NewGameChecked) — дальше как
-- с ключами -mp: клиент мультиплеера с самой загрузки, подключение — на первом кадре загруженного мира
local pending
function M.set_pending(addr, port, name, password)
    pending = { addr = addr, port = port, name = name, password = password }
    launched = true
    if frontend and frontend.stash then frontend.stash(P.encode(0, pending)) end
end
-- выбор хранится и в ядре (frontend.stash): новая игра пересоздаёт Lua, а подключаться надо уже в загруженном мире
if frontend and frontend.unstash then
    local st = frontend.unstash()
    if st ~= "" then
        local _, v = P.decode(st)
        if type(v) == "table" and v.addr then pending, launched = v, true end
    end
end

-- после пересоздания Lua: тот же хост и состояние
do
    local ok, h = pcall(net.client, "bp.mp")
    local st = ok and h and h:unstash() or ""
    if st ~= "" then
        local _, v = P.decode(st)
        if type(v) == "table" and v.peer then
            host = h
            for k, x in pairs(v) do S[k] = x end
            log.info(("[mp] сессия продолжается: %s, я #%s"):format(tostring(S.server), tostring(S.me)))
        end
    end
end

local started = S.peer ~= nil
local cmd_checked = false
events.on("frame", function()
    if started then return end
    if pending then                                    -- из меню (bp.fe) — когда мир загружен
        if frontend and frontend.menu_mode and frontend.menu_mode() then return end   -- новая игра ещё не начата
        started = true
        if frontend and frontend.stash then frontend.stash(nil) end
        M.connect(pending.addr, pending.port or P.DEFAULT_PORT, pending.name, pending.password)
        pending = nil
        return
    end
    if cmd_checked then return end
    cmd_checked = true
    local target, name, pass = cmdline()
    if not target then return end
    started = true
    local addr, port = target:match("^([^:]+):?(%d*)$")
    name = name or ("Player" .. math.random(100, 999))
    M.connect(addr or target, tonumber(port) or P.DEFAULT_PORT, name, pass)
end)

console.register("MP", function(args)
    local w = {}
    for x in (args or ""):gmatch("%S+") do w[#w + 1] = x end
    if w[1] == "connect" and w[2] then
        local addr, port = w[2]:match("^([^:]+):?(%d*)$")
        M.connect(addr, tonumber(port) or P.DEFAULT_PORT, w[3] or "Player", w[4])
        return "подключаюсь к " .. w[2]
    elseif w[1] == "disconnect" then M.disconnect(); return "отключено"
    elseif w[1] == "say" then M.say(table.concat(w, " ", 2)); return "" end
    local names = {}
    for id, p in pairs(S.players) do names[#names + 1] = ("#%d %s"):format(id, p.name) end
    return ("MP: %s%s, сервер %s, я #%s, пинг %s мс (разброс часов %s мс); игроки: %s. MP connect адрес[:порт] ник [пароль] | disconnect | say текст")
        :format(S.status, S.reason and (" (" .. S.reason .. ")") or "", tostring(S.server), tostring(S.me),
        clock:ping() and ("%.0f"):format(clock:ping()) or "?", clock:spread() and ("%.0f"):format(clock:spread()) or "?",
        #names > 0 and table.concat(names, ", ") or "—")
end)

return M
