-- Синхронизация игроков мультиплеера bp: свои данные — серверу, чужие игроки — куклы, как в родной сетевой игре.
--
-- Отправка (SEND_HZ раз в секунду, канал синхронизации, без гарантии доставки), SYNC:
--   B тип, B метка времени (bp.mp.ctx) | FMT: позиция x y z, углы a b c (+0x2C), скорость, SID оружия (база), здоровье,
--   флаги (бит 0 — жив) | NVT: поля 1..10 сетевой таблицы своего игрока и угол2 (поле 11), поле 4 (оружие в руках)
--   считается по модели оружия (в одиночной игре игра пишет туда 0) | STAMP: время отправителя, мс.
--   Сервер разбирает только FMT (начало) и пересылает пакет остальным с номером игрока.
-- Кукла — ТОЛЬКО клиентский объект t_player (bp.clent), как чужой игрок у клиента родной сети: создаётся начальным
--   сообщением readmsg(1), каждый кадр получает пакет readmsg(2) с таблицей удалённого игрока — позиция (плавно между
--   пришедшими, по времени отправителя), анимации, присед, оружие в руках, выстрелы (вспышка, звук) идут родным кодом.
--   Серверной половины у куклы нет: её не касаются логика игрока, глобальные данные и урон (урон — сервер, этап 3).
--   Скин команды — событие player_model (ядро playerhook по номеру куклы). За рулём машины сервера и пассажиром
--   (bp.mpride) — куклы нет.
--   bp.mpsync.puppet(id) -> объект куклы | nil      bp.mpsync.position(id) -> x, y, z | nil
--   bp.mpsync.info(id) -> последние данные           bp.mpsync.is_puppet(указатель) -> bool
-- Консоль: MPSYNC — куклы и данные.
local P = require("bp.mp.protocol")
local E = require("bp.entity")
local K = require("bp.known")
local CL = require("bp.mp.clent")
local M = {}

M.SEND_HZ = 20
M.INTERP_DELAY = 0.1          -- с: наименьшая задержка показа (между двумя пришедшими позициями)
M.EXTRAPOLATE = 0.2           -- с: дальше последнего пакета позицию не продолжаем
M.SKINS = { [0] = "actors\\myers_red.skn", [1] = "actors\\myers_blue.skn" }

local FMT = "<fffffffHBB"
local NVT = "<BBHHBBHHBHfff"
local STAMP = "<I4"
local C = K.player_ctl
local pup = {}                -- [номер игрока] = { id, obj, pid, src, last, hist, off, gap, team }
local by_pid = {}             -- [номер объекта] = d
local last_send = 0

local function now() return love and love.timer and love.timer.getTime() or os.clock() end
local function world_ready()
    if not (bp.mpworld and bp.mpworld.story_removed()) then return false end
    local ok, p = pcall(bp.player.ptr)
    return ok and p ~= nil and p ~= 0
end

-- ---------------------------------------------------------------- оружие в руках: поле 4 таблицы игрока
local strs = {}
local function cstr(t) if not strs[t] then strs[t] = mem.alloc(#t + 1); mem.write_string(strs[t], t) end return strs[t] end
local function trunc(v) v = v or 0; return v >= 0 and math.floor(v) or -math.floor(-v) end
-- как t_player::UpdateNetTable (K.player_ctl.nvt): SID -> слово поля 4. 0 — пустые руки.
function M.weapon_word(sid)
    if not sid or sid <= 0 then return 0 end
    local V = bp.vital
    local lo = trunc(V.sidGetParamValueByNameLo(sid, cstr("#Range")))
    local closest = V.sidGetClosestSID(sid)
    local g = module.base("game.dll")
    local idx = 0
    for i = 0, 31 do if mem.read(g + C.weapon_table + i * 4, "i16") == closest then idx = i; break end end
    local bsid = trunc(V.sidGetParamValueByName(sid, cstr("*bullet sid")))
    local cal = bsid > 0 and trunc(V.sidGetParamValueByName(bsid, cstr("Caliber"))) or 0
    local bk = bsid > 0 and trunc(V.sidGetParamValueByName(bsid, cstr("Bullet Kind"))) or 0
    return ((((bk & 3) | ((cal & 0x3F) << 2)) << 3 | (lo & 7)) << 5) | (idx & 0x1F)
end
-- SID оружия в руках своего игрока (модель оружия +0x8FA; 0 — пусто)
local function hand_sid(pl)
    local wm = mem.read(pl + C.weapon_model, "ptr")
    return wm and mem.read(wm + K.wpnmodel.weapon_sid, "i16") or 0
end

-- ---------------------------------------------------------------- отправка
local a2_buf
local function read_nvt(pl, word)
    local nvt = mem.read(pl + C.nvt, "ptr")
    if not nvt then return nil end
    local V, t = bp.vital, {}
    for i, ty in ipairs(C.nvt_types) do t[i] = ty == 8 and V.nvtGetByte(nvt, i) or (V.nvtGetShort(nvt, i) & 0xFFFF) end
    t[4] = word
    a2_buf = a2_buf or mem.alloc(16)
    mem.write(a2_buf, "f32", 0, 0, 0)
    V.nvtGetAngle2(nvt, 11, a2_buf)
    t[11], t[12], t[13] = mem.read(a2_buf, "f32"), mem.read(a2_buf + 4, "f32"), mem.read(a2_buf + 8, "f32")
    return t
end

local last_pos
events.on("frame", function()
    if not bp.mp or bp.mp.state() ~= "online" then return end
    local t = now()
    if t - last_send < 1 / M.SEND_HZ then return end
    local ok, pl = pcall(bp.player.ptr)
    if not ok or not pl or pl == 0 then return end
    local x, y, z = E.pos(pl)
    local a, b, c = E.angles(pl)
    local speed = last_pos and math.sqrt((x - last_pos[1]) ^ 2 + (z - last_pos[3]) ^ 2) / math.max(0.001, t - last_send) or 0
    last_pos, last_send = { x, y, z }, t
    local hp = 100
    pcall(function() hp = math.floor(bp.player.hp_total() * 100 + 0.5) end)
    local sid, nvt = 0, nil
    pcall(function()
        sid = hand_sid(pl)
        nvt = read_nvt(pl, M.weapon_word(sid))
    end)
    if not nvt then return end
    local base = sid > 0 and bp.vital.sidGetClosestSID(sid) or 0
    bp.mp._send_raw(string.pack("BB", P.T.SYNC, bp.mp.ctx())
        .. string.pack(FMT, x, y, z, a, b, c, speed, base & 0xFFFF, math.max(0, math.min(255, hp)), bp.player.alive() and 1 or 0)
        .. string.pack(NVT, table.unpack(nvt, 1, 13))
        .. string.pack(STAMP, math.floor(t * 1000) & 0xFFFFFFFF), P.CH_SYNC, false)
end)

-- ---------------------------------------------------------------- приём
local function on_sync(id, s)
    if id == bp.mp.me() then return end
    local d = pup[id]
    if not d then d = { id = id }; pup[id] = d end
    s.t = now()
    d.last = s
    if not s.ts then return end
    -- история позиций по времени ОТПРАВИТЕЛЯ (время приёма неравномерно: за кадр приходит несколько пакетов)
    local off = s.ts - s.t
    if not d.off or off > d.off or math.abs(off - d.off) > 2 then d.off = off else d.off = d.off * 0.995 + off * 0.005 end
    local h = d.hist or {}
    d.hist = h
    if #h > 0 and s.ts < h[#h].ts - 5 then for i = #h, 1, -1 do h[i] = nil end end   -- отправитель перезапустился
    if #h == 0 or s.ts > h[#h].ts then
        if #h > 0 then d.gap = d.gap and (d.gap * 0.9 + (s.ts - h[#h].ts) * 0.1) or (s.ts - h[#h].ts) end
        h[#h + 1] = { ts = s.ts, x = s.x, y = s.y, z = s.z }
        if #h > 20 then table.remove(h, 1) end
    end
end

function M._on_raw(data)
    local ok, id, x, y, z, a, b, c, speed, wpn, hp, flags, pos = pcall(string.unpack, "<H" .. FMT:sub(2), data, 2)
    if not ok then return end
    local s = { x = x, y = y, z = z, a = a, b = b, c = c, speed = speed, wpn = wpn, hp = hp, alive = flags & 1 ~= 0 }
    if #data >= pos + string.packsize(NVT) + string.packsize(STAMP) - 1 then
        s.nvt = { string.unpack(NVT, data, pos) }
        pos = s.nvt[14]
        s.nvt[14] = nil
        s.ts = string.unpack(STAMP, data, pos) / 1000
    end
    on_sync(id, s)
end

-- позиция игрока для показа в момент t: с задержкой ~1.5 интервала между пакетами, линейно между двумя пришедшими
-- по времени отправителя; новее последней — продолжить по скорости (не дальше EXTRAPOLATE)
local function sample_at(d, t)
    local s, h = d.last, d.hist
    if not h or #h == 0 or not d.off then return s.x, s.y, s.z end
    local delay = math.max(M.INTERP_DELAY, math.min(0.5, (d.gap or 0.1) * 1.5 + 0.03))
    local rt = t + d.off - delay
    if rt <= h[1].ts then return h[1].x, h[1].y, h[1].z end
    for i = #h - 1, 1, -1 do
        local a, b = h[i], h[i + 1]
        if rt >= a.ts and rt <= b.ts then
            local k = (rt - a.ts) / (b.ts - a.ts)
            return a.x + (b.x - a.x) * k, a.y + (b.y - a.y) * k, a.z + (b.z - a.z) * k
        end
    end
    local b, a = h[#h], h[#h - 1]
    if not a or b.ts - a.ts < 0.02 then return b.x, b.y, b.z end
    local k = math.min(M.EXTRAPOLATE, rt - b.ts) / (b.ts - a.ts)
    return b.x + (b.x - a.x) * k, b.y + (b.y - a.y) * k, b.z + (b.z - a.z) * k
end

-- ---------------------------------------------------------------- кукла: клиентский объект
local created = {}            -- [номер объекта] = указатель — переживает перезагрузку скриптов (убрать старые)
local function save_created() bp.mp.persist("mpsync_cl", created) end

local function remove_puppet(d)
    if d.obj then
        pcall(playerhook.watch, d.pid, false)
        pcall(CL.delete, d.obj, d.pid)
        by_pid[d.pid] = nil
        created[d.pid] = nil
        save_created()
    end
    d.obj, d.pid, d.src = nil, nil, nil
end

local function spawn_puppet(d, s)
    local pid = CL.free_pid()
    if not pid then return false end
    local me = bp.player.ptr()
    local name = ((bp.mp.players()[d.id] or {}).name) or ("#" .. d.id)
    d.team = bp.mp.team(d.id) == 1 and 1 or 0
    by_pid[pid] = d
    playerhook.watch(pid, true)                        -- модель (скин команды) спрашивается уже при создании
    local x, y, z = sample_at(d, now())
    local obj, err = CL.create("play", pid, function(w)    -- как t_player::readmsg(1)
        local o, a = { x, y, z }, { s.a, s.b, s.c }
        for i = 1, 3 do w:float(o[i]); w:float(a[i]) end
        w:float(mem.read(me + 0x10358, "f32"))
        w:byte(mem.read(me + 0xAD8, "u8"))
        w:string(name)
    end)
    if not obj then
        by_pid[pid] = nil
        pcall(playerhook.watch, pid, false)
        log.error(("[mpsync] кукла игрока #%d не создана: %s"):format(d.id, tostring(err)))
        return false
    end
    d.obj, d.pid = obj, pid
    d.src = CL.new_nvt("play")
    created[pid] = obj
    save_created()
    log.info(("[mpsync] кукла игрока #%d «%s»: клиентский объект #%d (команда %d)"):format(d.id, name, pid, d.team))
    return true
end

-- скин команды: родная GetModelName добавляет его только в сетевом режиме — вставить после модели тела
events.on("player_model", function(ev)
    local d = by_pid[mem.read(ev.ptr + 0x14, "i16")]
    if not d or ev.model:find("myers_", 1, true) then return end
    local body, rest = ev.model:match("^([^;]*)(.*)$")
    ev.model = body .. ";" .. M.SKINS[d.team or 0] .. rest
end)

-- кадр куклы: таблица удалённого игрока (позиция — интерполированная) -> пакет -> readmsg(2)
local vec
local function update_puppet(d, t)
    local s, n = d.last, d.last.nvt
    if not n then return end
    local V = bp.vital
    local src = d.src
    local cw = CL.begin_set()
    vec = vec or mem.alloc(16)
    mem.write(vec, "f32", sample_at(d, t))
    V.nvtSetOrigin(src, 0, vec)
    for i, ty in ipairs(C.nvt_types) do
        if ty == 8 then V.nvtSetByte(src, i, n[i]) else V.nvtSetShort(src, i, n[i]) end
    end
    mem.write(vec, "f32", n[11], n[12], n[13])
    V.nvtSetAngle2(src, 11, vec)
    CL.end_set(cw)
    CL.update(d.obj, src)
end

local function step(d, t)
    local s = d.last
    if not s or t - s.t > 5 then return end           -- давно нет данных — не трогаем
    if d.obj and not CL.valid(d.obj, d.pid) then d.obj = nil end
    local in_car = bp.mpelem and bp.mpelem.vehicle_of(d.id) or (bp.mpride and bp.mpride.passenger_of(d.id))
    if in_car or (d.obj and d.team ~= (bp.mp.team(d.id) == 1 and 1 or 0)) then   -- за рулём / сменил команду
        remove_puppet(d)
        if in_car then return end
    end
    if not d.obj then
        if (d.spawn_try or 0) + 2 > t then return end
        d.spawn_try = t
        if not spawn_puppet(d, s) then return end
    end
    update_puppet(d, t)
end

-- клиентские куклы прошлого запуска скриптов (тот же мир) — убрать
local function remove_orphans()
    local old = bp.mp.persisted("mpsync_cl")
    if type(old) ~= "table" then return end
    local n = 0
    for pid, obj in pairs(old) do
        pid = math.tointeger(pid)
        if pid and CL.valid(obj, pid) then pcall(CL.delete, obj, pid); n = n + 1 end
    end
    save_created()
    if n > 0 then log.info(("[mpsync] убрано кукол прошлого запуска: %d"):format(n)) end
end

local orphans_done = false
events.on("frame", function()
    if not bp.mp then return end
    if not orphans_done then orphans_done = true; pcall(remove_orphans) end
    if not world_ready() then return end
    local t = now()
    for _, d in pairs(pup) do
        local ok, err = pcall(step, d, t)
        if not ok and not d.err_logged then d.err_logged = true; log.error("[mpsync] кукла: " .. tostring(err)) end
    end
end)

local function clear_all() for id, d in pairs(pup) do remove_puppet(d); pup[id] = nil end end
events.on("mp_quit", function(id) local d = pup[id]; if d then remove_puppet(d); pup[id] = nil end end)
events.on("mp_status", function(st) if st ~= "online" then clear_all() end end)
events.on("game_start", function()                 -- мир пересоздан — объекты прошлого мира недействительны
    orphans_done = true
    for _, d in pairs(pup) do d.obj, d.pid, d.src = nil, nil, nil end
    by_pid, created = {}, {}
    save_created()
end)

-- ---------------------------------------------------------------- API
function M.puppet(id) local d = pup[id]; return d and d.obj end
function M.position(id)
    local d = pup[id]
    if not d or not d.obj or not CL.valid(d.obj, d.pid) then return nil end
    return mem.read(d.obj + 0x20, "f32"), mem.read(d.obj + 0x24, "f32"), mem.read(d.obj + 0x28, "f32")
end
function M.is_puppet(p) for _, d in pairs(pup) do if d.obj == p then return true end end return false end
function M.info(id) local d = pup[id]; return d and d.last end
-- номер объекта куклы игрока id | nil; игрок по номеру объекта куклы | nil
function M.pid(id) local d = pup[id]; return d and d.obj and d.pid or nil end
function M.player_of_pid(pid) local d = by_pid[pid]; return d and d.obj and d.id or nil end
-- перебор живых кукол: for id, obj, pid in bp.mpsync.each() do … end
function M.each()
    local k
    return function()
        while true do
            local d
            k, d = next(pup, k)
            if not k then return nil end
            if d.obj and CL.valid(d.obj, d.pid) then return k, d.obj, d.pid end
        end
    end
end

console.register("MPSYNC", function()
    local out = {}
    for id, d in pairs(pup) do
        local s = d.last
        out[#out + 1] = ("#%d %s: %s, данные %s"):format(id, (bp.mp.players()[id] or {}).name or "?",
            d.obj and ("клиентский объект #%d"):format(d.pid) or "нет куклы",
            s and ("%.0f,%.0f,%.0f v=%.0f оружие %d, %.1fс назад"):format(s.x, s.y, s.z, s.speed, s.wpn or 0, now() - s.t) or "нет")
    end
    return #out > 0 and table.concat(out, " | ") or "других игроков нет (или нет данных)"
end)

return M
