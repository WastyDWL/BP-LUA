-- Сетевая игра: недостающее звено запуска. В одиночной игре экран загрузки снимает сценарий начала
-- (game.dll scenaryNewFrame, шаг 1): после 200-го кадра шлёт Xenus «загрузка окончена» — msgSendOutside(3, 0x80FC),
-- Xenus ставит flagEOFLoading и создаёт HUD. В сети (stMode 3 — сервер, 4 — клиент) игра scenaryNewFrame не зовёт
-- (вызов только при stMode 1/2), а сетевой замены этого шага в game.dll нет (вырезан) — экран загрузки висит вечно,
-- HUD не создаётся. Здесь — этот шаг для сети: те же условия (200-й кадр), локальный игрок уже есть (или выделенный
-- сервер), HUD сбрасывается штатно (HUD_SetElements(0), как каждый кадр делает экран загрузки в одиночной), затем 0x80FC.
--   bp.netgame.mode()      -> "single" | "demo" | "server" | "client" | "loading" | "none"
--   bp.netgame.is_net()    -> true в сетевой игре
--   bp.netgame.loaded()    -> экран загрузки снят (flagEOFLoading)
-- Возрождение (сервер): игра возрождает игрока только на точке старта его команды, если она свободна (нет тел в кубе
-- ±1 м). На картах по одной точке на команду — её закрывает стоящий там игрок или тело только что убитого, и запрос
-- висит вечно (таймер «Time to respawn» полон, игрок не появляется). Если запрос ждёт дольше RESPAWN_WAIT, ядро делает
-- тот же шаг игры (номер, NETMSG_CREATEPLAYER, фокус) в ближайшем свободном месте около точки команды.
-- Канал ядра (свои надёжные сообщения 0xF0..0xFE между сервером и клиентами):
--   bp.netgame.send(машина | "all", номер, function(w) w:byte(1); w:short(2); w:long(3); w:float(1.5) end)
--   bp.netgame.on(номер, function(r, от) local a = r:byte(); ... end)   -- r:byte/short/long/float
-- Мир: сервер раз в WORLD_PERIOD с рассылает время суток и погоду (в сети они не идут / выбираются случайно у каждого).
-- Магазин (F3): меню рисует игра, но данные пунктов в её ресурсах вырезаны — подставляем свои (bp.netgame.SHOP).
--   bp.netgame.buy(раздел, n) -> true | false, причина   — купить товар SHOP[раздел][n] своему игроку
--   bp.netgame.money()                                   — деньги своего игрока
--   bp.netgame.buy_ui = "имя мода"  — свой интерфейс магазина: родное меню F3 закрывается сразу, событие «buymenu_open»
-- Консоль: NET — режим и состояние запуска; NET loaded — отправить «загрузка окончена» сейчас.
local M = {}
-- глобальная bp появляется только после загрузки всей библиотеки: здесь — только require, bp.* — внутри функций
local K = require("bp.known").net

local MODE_NAME = {}
for name, v in pairs(K.mode) do MODE_NAME[v] = name end

local function vital_int(name, kind)
    -- Symbol lookup itself can throw on another game edition or in the sandbox.
    local ok, value = pcall(function()
        local a = bp.vital.data[name]
        if a then return mem.read(a, kind or "i32") end
    end)
    return ok and value or nil
end
local function game_base() return module.base("game.dll") end
local function exe_base() return module.base("Xenus.exe") end

function M.mode_num() return vital_int("stMode") end

-- Процесс запущен для сетевой игры (ключи -CTFSERVER / -CONNECT / -DEDICATED): известно с первого кадра, ещё до
-- загрузки карты и до stMode 3/4 (клиент получает 4 лишь после ответа сервера).
local net_launch
function M.net_launch()
    if net_launch == nil then
        local buf = mem.alloc(1024)
        local ok = pcall(function() bp.vital.stGetCmdLine(buf) end)
        local cmd = ok and mem.read_string(buf):upper() or ""
        mem.free(buf)
        net_launch = cmd:find("-CONNECT", 1, true) ~= nil or cmd:find("-CTFSERVER", 1, true) ~= nil
            or cmd:find("-DEDICATED", 1, true) ~= nil
    end
    return net_launch
end

-- Мод только для одиночной игры: в начале main.lua
--   if bp.netgame.singleplayer_only("имя") then return end
-- В сетевом процессе мод не загружается вовсе (ничего не меняет в игре: HUD, текстуры, окна).
function M.singleplayer_only(name)
    if not M.net_launch() then return false end
    log.info(("[%s] сетевая игра — мод выключен (только для одиночной)"):format(name or "мод"))
    return true
end
function M.mode() local m = M.mode_num(); return m and (MODE_NAME[m] or tostring(m)) or "none" end
function M.is_net()
    local m = M.mode_num()
    return m == K.mode.server or m == K.mode.client
end
function M.dedicated()
    local g = game_base()
    return g ~= nil and mem.read(g + K.dedicated, "i32") ~= 0
end
function M.loaded()
    local x = exe_base()
    return x ~= nil and mem.read(x + K.eof_loading, "u8") ~= 0
end

local hud_set
local function hud_set_elements(flags)
    local x = exe_base()
    if not x then return false end
    hud_set = hud_set or native.fn(x + K.hud_set, "cdecl", "i>v")
    hud_set(flags)
    return true
end

local function has_player()
    local ok, p = pcall(bp.player.ptr)
    return ok and p ~= nil and p ~= 0
end

local sent_at       -- номер кадра, на котором отправили (в этой сессии)
local last_mode

-- Шаг «загрузка окончена» для сети (то, что в одиночной делает scenaryNewFrame).
function M.finish_loading(why)
    if M.loaded() then return false, "экран загрузки уже снят" end
    -- HUD_SetElements создаёт элемент только при переходе бита 0→1: сначала штатно убрать всё, что уже числится
    -- (в одиночной это каждый кадр делает экран загрузки), иначе 0x10150 ничего не создаст.
    hud_set_elements(0)
    bp.vital.msgSendOutside(3, K.msg_loaded, 0, 0)
    sent_at = vital_int("lFrameNumber")
    log.info(("[netgame] %s: «загрузка окончена» (0x%X) на кадре %s, режим %s"):format(why or "запуск",
        K.msg_loaded, tostring(sent_at), M.mode()))
    return true
end

events.on("frame", function()
    local m = M.mode_num()
    if m ~= last_mode then
        if last_mode ~= nil then log.info(("[netgame] режим: %s"):format(M.mode())) end
        last_mode, sent_at = m, nil
    end
    if sent_at or not M.is_net() or M.loaded() then return end
    local frame = vital_int("lFrameNumber") or 0
    if frame < K.loaded_frame then return end
    if not (has_player() or M.dedicated()) then return end     -- клиент: ждём, пока сервер даст игрока
    M.finish_loading("сеть")
end)

-- Меню смены команды (F2: «1 — красные, 2 — синие, 0 — выход»): игра его рисует (changeteamCreate), а вызов выбора
-- changeteamSelectItem вырезан — цифры ни к чему не подключены. Подключаем: 1 -> 1 (красные), 2 -> 2 (синие), 0 -> 3 (выход).
local TEAM_KEYS = { ["1"] = 1, ["2"] = 2, ["0"] = 3, kp1 = 1, kp2 = 2, kp0 = 3 }
events.on("keypressed", function(key)
    local item = TEAM_KEYS[key]
    if not item or not M.is_net() then return end
    local ok, opened = pcall(bp.game.changeteamIsOpened)
    if not ok or opened == 0 then return end
    bp.game.changeteamSelectItem(item)
    log.info(("[netgame] меню команды: выбран пункт %d"):format(item))
end)

-- ---------------------------------------------------------------- возрождение на сервере
M.RESPAWN_WAIT = 1.5     -- секунд ждём, пока игра справится сама
local RINGS = { 0, 150, 250, 400, 600 }
local pending = {}       -- [машина] = время, когда увидели запрос

local function start_points(team)
    local g = game_base()
    local sm = mem.read(bp.vital.data.SmPtr + mem.read(g + K.start_smid, "i32") * 4, "ptr")
    if not sm then return {} end
    local want, pts, out = 2 + team, {}, mem.alloc(16)
    for i = 0, K.statics_max - 1 do
        local e = mem.read(sm + K.statics + i * 4, "u32")
        if e and e ~= 0 and mem.read(e + 4, "u32") == K.stpt and mem.read(e + K.stpt_kind, "i32") == want then
            bp.vital.t_staticmesh.LocalToWindowOrigin(sm, e + K.stpt_pos, out)
            pts[#pts + 1] = { mem.read(out, "f32"), mem.read(out + 4, "f32"), mem.read(out + 8, "f32") }
        end
    end
    mem.free(out)
    return pts
end

local free_fn
local function place_free(buf, x, y, z)
    free_fn = free_fn or native.fn(game_base() + K.start_free, "thiscall", "p>i")
    mem.write(buf, "f32", x, y, z)
    return free_fn(buf) ~= 0
end

-- ближайшее свободное место около точек команды (или nil)
local function free_spot(team)
    local buf = mem.alloc(16)
    for _, r in ipairs(RINGS) do
        for _, p in ipairs(start_points(team)) do
            local steps = r == 0 and 1 or 8
            for k = 0, steps - 1 do
                local a = k * 2 * math.pi / steps
                local x, z = p[1] + r * math.cos(a), p[3] + r * math.sin(a)
                if place_free(buf, x, p[2], z) then mem.free(buf); return x, p[2], z end
            end
        end
    end
    mem.free(buf)
end

local get_free_pid
local function respawn_remote(m, md)
    local team = mem.read(md + K.md_team, "u8")
    local x, y, z = free_spot(team)
    if not x then return false, "нет свободного места у точек команды " .. team end
    get_free_pid = get_free_pid or native.fn(bp.vital.raw.EN_GetFreePID, "cdecl", "i>i")
    local pid = get_free_pid(2)
    if not pid or pid <= 0 then return false, "нет свободного номера" end
    mem.write(md + K.md_respawn, "i32", 0)
    mem.write(md + K.md_respawn2, "i32", 0)
    mem.write(md + K.md_pid, "i16", pid)
    local bp_, data, pos, pidbuf = mem.alloc(16), mem.alloc(64), mem.alloc(16), mem.alloc(4)
    mem.write(pos, "f32", x, y, z)
    mem.write(pidbuf, "i16", pid)
    bp.vital.bpInit(bp_, data)
    bp.vital.bpWrite(bp_, pidbuf, 16)
    bp.vital.bpWriteOrigin(bp_, pos)
    bp.vital.bpWriteAngle(bp_, 0.0)
    bp.vital.svSendMessage(m, K.msg_create_player, bp_)
    for _, kind in ipairs(K.focus_kinds) do bp.vital.svSetFocus(m, kind, pid) end
    mem.free(bp_); mem.free(data); mem.free(pos); mem.free(pidbuf)
    return true, ("номер %d, место (%.0f %.0f %.0f), команда %d"):format(pid, x, y, z, team)
end

local next_check = 0
events.on("frame", function()
    if M.mode_num() ~= K.mode.server then return end
    local t = os.clock()
    if t < next_check then return end
    next_check = t + 0.25
    local g, mach = game_base(), bp.vital.data.machine
    for m = 1, K.machine_max - 1 do
        local md = g + K.mdata + m * K.mdata_size
        local waiting = mem.read(mach + m * K.machine_size + K.machine_state, "i32") == 2
            and mem.read(md + K.md_respawn, "i32") ~= 0
        if not waiting then pending[m] = nil
        elseif not pending[m] then pending[m] = t
        elseif t - pending[m] >= M.RESPAWN_WAIT then
            if m == 1 then
                -- сам сервер: игра создаёт игрока сразу (0x62008230, номер в регистре) — не повторяем, только сообщаем
                if pending[m] > 0 then log.info("[netgame] возрождение игрока сервера ждёт свободной точки старта") end
                pending[m] = -math.huge
            else
                local ok, info = respawn_remote(m, md)
                log.info(("[netgame] возрождение машины %d (точка игры занята): %s"):format(m, tostring(info)))
                pending[m] = ok and nil or t + 2    -- не вышло — повтор через пару секунд
            end
        end
    end
end)

-- ---------------------------------------------------------------- канал ядра
local handlers = {}
function M.on(id, fn) handlers[id] = fn end

local Writer = {}
Writer.__index = Writer
-- первый байт сообщения — длина данных (ядро пропускает недочитанное); n — сколько записано
function Writer:byte(v) bp.vital.bpWriteByte(self.bp, math.floor(v) & 0xFF); self.n = self.n + 1 end
function Writer:short(v) bp.vital.bpWriteShort(self.bp, math.floor(v)); self.n = self.n + 2 end
function Writer:long(v) mem.write(self.tmp, "i32", math.floor(v)); bp.vital.bpWrite(self.bp, self.tmp, 32); self.n = self.n + 4 end
function Writer:float(v) mem.write(self.tmp, "f32", v); bp.vital.bpWrite(self.bp, self.tmp, 32); self.n = self.n + 4 end
local function new_writer()
    local w = setmetatable({ bp = mem.alloc(16), data = mem.alloc(512), tmp = mem.alloc(8), n = 0 }, Writer)
    bp.vital.bpInit(w.bp, w.data)
    bp.vital.bpWriteByte(w.bp, 0)          -- место под длину
    return w
end
local function finish_writer(w)
    assert(w.n <= 250, "сообщение ядра длиннее 250 байт")
    mem.write(w.data, "u8", w.n)          -- bpWrite кладёт байты как есть (проверено: 5A C3 34 12)
end
local function free_writer(w) mem.free(w.bp); mem.free(w.data); mem.free(w.tmp) end

local Reader = {}
Reader.__index = Reader
local function take(self, k)
    if self.n + k > self.len then error("сообщение ядра короче, чем читает обработчик", 3) end
    self.n = self.n + k
end
function Reader:byte() take(self, 1); return bp.vital.netReadByte(self.p) end
function Reader:short() take(self, 2); return bp.vital.netReadShort(self.p) end
function Reader:long() take(self, 4); return bp.vital.netReadLong(self.p) end
function Reader:float() take(self, 4); return bp.vital.netReadFloat(self.p) end

-- клиент -> сервер
function M.send_server(id, write)
    local w = new_writer()
    local ok, err = pcall(write, w)
    if ok then finish_writer(w); bp.vital.svSendMessage(K.client_server_machine, id, w.bp) end
    free_writer(w)
    if not ok then error(err, 2) end
end

-- игрок машины m на сервере (номер — sv_mdata + 0x104, выдаётся при создании игрока)
function M.machine_player(m)
    if m == 1 then local ok, p = pcall(bp.player.ptr); return ok and p or nil end
    local pid = mem.read(game_base() + K.mdata + m * K.mdata_size + K.md_pid, "i16")
    local p = pid and pid > 0 and bp.entity.get(pid)
    if p and mem.read(p + 8, "u32") == 0x706C6179 then return p end
end

-- машины-клиенты на сервере (1 — сам сервер)
function M.clients()
    local mach, list = bp.vital.data.machine, {}
    for m = 2, K.machine_max - 1 do
        if mem.read(mach + m * K.machine_size + K.machine_state, "i32") == 2 then list[#list + 1] = m end
    end
    return list
end

function M.send(to, id, write)
    assert(id >= K.bp_msg_first and id <= K.bp_msg_last, "номер сообщения ядра — 0xF0..0xFE")
    local targets = to == "all" and M.clients() or { to }
    if #targets == 0 then return 0 end
    local w = new_writer()
    local ok, err = pcall(write, w)
    if ok then finish_writer(w); for _, m in ipairs(targets) do bp.vital.svSendMessage(m, id, w.bp) end end
    free_writer(w)
    if not ok then error(err, 2) end
    return #targets
end

-- машина-отправитель: первое слово пакета — её номер (как читает родной обработчик 0x6E), ищем его в machine[]
local function sender_index(packet)
    local mid = mem.read(packet, "u16")
    local mach = bp.vital.data.machine
    for m = 0, K.machine_max - 1 do
        if mem.read(mach + m * K.machine_size, "u16") == mid then return m == 0 and 1 or m end
    end
end

-- t = { id, packet, len }; t.consumed — сколько байт прочитали (остаток ядро пропустит само)
events.on("netmsg", function(t)
    local fn = handlers[t.id]
    t.consumed = 0
    if not fn then log.info(("[netgame] сообщение ядра 0x%X: нет обработчика (пропущено %d байт)"):format(t.id, t.len)); return end
    local r = setmetatable({ p = t.packet, n = 0, len = t.len }, Reader)
    local ok, err = pcall(fn, r, sender_index(t.packet))
    t.consumed = r.n
    if not ok then log.info(("[netgame] сообщение 0x%X: %s"):format(t.id, tostring(err))) end
end)

-- ---------------------------------------------------------------- время суток и погода (сервер -> клиенты)
M.WORLD_PERIOD = 2.0
local W = K.weather
local next_world = 0
events.on("frame", function()
    if M.mode_num() ~= K.mode.server then return end
    local t = os.clock()
    if t < next_world then return end
    next_world = t + M.WORLD_PERIOD
    local x = exe_base()
    local h, mi, d, mo, y = bp.time.get()
    M.send("all", K.msg_world, function(w)
        w:byte(h); w:byte(mi); w:byte(d); w:byte(mo); w:short(y)
        w:short(mem.read(x + W.hour, "u16")); w:short(mem.read(x + W.counter, "u16"))
        w:long(mem.read(x + W.kind, "i32")); w:long(mem.read(x + W.next, "i32")); w:long(mem.read(x + W.last_hour, "i32"))
        w:byte(mem.read(x + W.rain, "u8")); w:byte(mem.read(x + W.thunder, "u8")); w:byte(mem.read(x + W.keep, "u8"))
    end)
end)

local world_logged = false
M.on(K.msg_world, function(r)
    local h, mi, d, mo, y = r:byte(), r:byte(), r:byte(), r:byte(), r:short()
    local x = exe_base()
    local hour, counter, kind, nxt, last = r:short(), r:short(), r:long(), r:long(), r:long()
    local rain, thunder, keep = r:byte(), r:byte(), r:byte()
    local ch, cm, cd, cmo, cy = bp.time.get()
    if cd ~= d or cmo ~= mo or cy ~= y then bp.time.set_date(d, mo, y) end
    if ch ~= h or math.abs(cm - mi) > 1 then bp.time.set(h, mi) end
    mem.write(x + W.hour, "u16", hour); mem.write(x + W.counter, "u16", counter)
    mem.write(x + W.kind, "i32", kind); mem.write(x + W.next, "i32", nxt); mem.write(x + W.last_hour, "i32", last)
    mem.write(x + W.rain, "u8", rain); mem.write(x + W.thunder, "u8", thunder); mem.write(x + W.keep, "u8", keep)
    if not world_logged then
        world_logged = true
        log.info(("[netgame] мир от сервера: %02d:%02d %d.%d.%d, погода %d -> %d (час %d), дождь %d, гроза %d")
            :format(h, mi, d, mo, y, kind, nxt, hour, rain, thunder))
    end
end)

-- ---------------------------------------------------------------- магазин (F3)
-- Разделы — номера строк игры 2..7 (названия «Пистолеты», «Автоматическое оружие», … есть, данных нет). Товар:
-- { имя, код, a, цена }: S — предмет по SID (a), X — 100 патронов к текущему оружию (a — вид патрона), H — здоровье
-- (цена — за полное лечение, берётся доля), A — броня. Цена списывается с денег игрока (t_player+0x1014C).
M.SHOP = {
    [2] = { -- Пистолеты
        { "ПСС", "S", 0xC3, 120 },
        { "Пустынный Орёл", "S", 0x25, 150 },
        { "Кольт Анаконда", "S", 0x116, 200 },
        { "Два Орла", "S", 0x2C4, 350 },
    },
    [3] = { -- Автоматическое оружие
        { "УЗИ", "S", 0xC2, 250 },
        { "Имбел", "S", 0xC4, 400 },
        { "Два УЗИ", "S", 0x2CC, 450 },
        { "АК47", "S", 0x23, 450 },
        { "Фамас", "S", 0xC1, 500 },
        { "M16A1", "S", 0xFF, 500 },
        { "Штайр АУГ", "S", 0x480, 600 },
    },
    [4] = { -- Другое оружие
        { "Арбалет", "S", 0xDC, 300 },
        { "Ремингтон", "S", 0xF6, 350 },
        { "СВД", "S", 0x24, 700 },
        { "M79", "S", 0x114, 900 },
        { "РПГ-18", "S", 0xF3, 1000 },
        { "ПЗРК Игла", "S", 0xFE, 1200 },
    },
    [5] = { -- Амуниция (к оружию в руках)
        { "Граната Ф1", "S", 0x26, 100 },
        { "Патроны (100)", "X", 0, 40 },
        { "Патроны ББ (100)", "X", 1, 70 },
        { "Патроны БШ (100)", "X", 2, 70 },
        { "Патроны СЦ (100)", "X", 3, 90 },
    },
    [6] = { -- Здоровье
        { "Лечение", "H", 0, 150 },
    },
    [7] = { -- Броня
        { "Бронежилет", "A", 0, 300 },
    },
}
-- SID, которые выдаёт t_player::svNetBuy (switch в 0x6206EEE5): остальные «S» игра не выдаёт, но деньги снимает
M.NATIVE_SIDS = { [0x23] = true, [0x24] = true, [0x25] = true, [0x26] = true, [0xC1] = true, [0xC2] = true,
    [0xC3] = true, [0xC4] = true, [0xDC] = true, [0xF3] = true, [0xF6] = true, [0xFE] = true, [0xFF] = true,
    [0x114] = true, [0x116] = true, [0x2C4] = true, [0x2CC] = true, [0x480] = true }
local SHOP_ITEM_BASE = 900      -- свои номера строк для товаров: 900 + раздел * 20 + n
local function shop_item(id)
    local cat, n = (id - SHOP_ITEM_BASE) // 20, (id - SHOP_ITEM_BASE) % 20
    local list = M.SHOP[cat]
    return list and list[n]
end

events.on("res_string", function(t)
    if not M.is_net() then return end
    local list = M.SHOP[t.id]
    if list then                                       -- раздел: номера пунктов через запятую
        local ids = {}
        for n in ipairs(list) do ids[#ids + 1] = tostring(SHOP_ITEM_BASE + t.id * 20 + n) end
        t.data, t.changed = table.concat(ids, ","), true
        return
    end
    local it = t.id >= SHOP_ITEM_BASE and shop_item(t.id)
    if it then
        t.name = console.encode(it[1])                 -- цену игра пишет сама (колонка PRICE)
        t.data = ("%s,%d,%d"):format(it[2], it[3], it[4])
        t.changed = true
    end
end)

function M.money()
    local ok, p = pcall(bp.player.ptr)
    return ok and p and p ~= 0 and mem.read(p + bp.known.player.money, "i32") or 0
end

-- Покупка в сети. Деньги — серверные (сервер раз в WORLD_PERIOD присылает клиенту сумму его игрока), а инвентарь и
-- здоровье игрока клиента ведёт сам клиент (игрока создаёт он; у серверной копии инвентаря нет — родная svNetBuy
-- там снимает деньги, но ничего не выдаёт). Поэтому: клиент шлёт msg_buy, сервер проверяет и снимает деньги со своей
-- копии и отвечает msg_buy_result; при успехе клиент выдаёт товар сам — оружие в свой инвентарь и в руки,
-- лечение / броню / патроны — родной svNetBuy с ценой 0. Сам сервер покупает родной svNetBuy, как в игре.
-- Итог — событие «buy_result»(успех, имя товара, причина).
local function shop_check(p, it)
    if not p then return "нет игрока" end
    if mem.read(p + 0x938, "i32") == bp.known.flags.state_dead then return "игрок мёртв" end
    if mem.read(p + bp.known.player.money, "i32") < it[4] then return "мало денег" end
    if it[2] == "S" and not M.NATIVE_SIDS[it[3]] then return "игра не продаёт этот предмет" end
end
local function buy_native(p, it)    -- родная покупка своему игроку; -> nil | причина
    local why = shop_check(p, it)
    if why then return why end
    local before = mem.read(p + bp.known.player.money, "i32")
    bp.game.t_player.svNetBuy(p, it[2]:byte(), it[3], it[4])
    if before - mem.read(p + bp.known.player.money, "i32") <= 0 then
        return it[2] == "X" and "нет оружия в руках" or "игра не продала"
    end
end
-- клиент: выдать оплаченный сервером товар своему игроку
local function deliver(it)
    local ok, p = pcall(bp.player.ptr)
    if not ok or not p or p == 0 then return "нет игрока" end
    if it[2] ~= "S" then
        local money = mem.read(p + bp.known.player.money, "i32")
        bp.game.t_player.svNetBuy(p, it[2]:byte(), it[3], 0)
        mem.write(p + bp.known.player.money, "i32", money)
        return nil
    end
    local id = bp.player.id()
    local had = {}
    for _, x in ipairs(bp.inventory.list(id)) do had[x.sid] = true end
    bp.vital.stInventoryAdd(id, it[3], 1, 0)            -- оружие: игра создаёт свой экземпляр (новый SID)
    local new
    for _, x in ipairs(bp.inventory.list(id)) do if not had[x.sid] then new = x.sid end end
    if not new then return "не удалось положить в инвентарь" end
    pcall(bp.game.t_player.SelectWeapon, p, new)
    return nil
end
local REASONS = { "нет игрока", "игрок мёртв", "мало денег", "игра не продаёт этот предмет", "нет оружия в руках",
    "игра не продала", "нет такого товара", "не удалось положить в инвентарь" }
local function reason_code(why) for i, r in ipairs(REASONS) do if r == why then return i end end return 0 end

function M.buy(cat, n)
    local list = M.SHOP[cat]
    local it = list and list[n]
    if not it then return false, "нет такого товара" end
    local ok, p = pcall(bp.player.ptr)
    p = ok and p or nil
    if M.mode_num() == K.mode.client then
        local why = shop_check(p, it)
        if why then events.emit("buy_result", false, it[1], why); return false, why end
        M.send_server(K.msg_buy, function(w) w:byte(cat); w:byte(n) end)
        return nil, "pending"
    end
    local why = buy_native(p, it)
    log.info(("[netgame] покупка: %s за $%d — %s"):format(it[1], it[4], why or "ок"))
    events.emit("buy_result", why == nil, it[1], why)
    return why == nil, why
end

-- сервер: запрос покупки от клиента — только проверка и деньги (товар выдаст клиент)
M.on(K.msg_buy, function(r, from)
    local cat, n = r:byte(), r:byte()
    if M.mode_num() ~= K.mode.server or not from then return end
    local list = M.SHOP[cat]
    local it = list and list[n]
    local p = M.machine_player(from)
    local why = "нет такого товара"
    if it then
        why = shop_check(p, it)
        if not why then mem.write(p + bp.known.player.money, "i32", mem.read(p + bp.known.player.money, "i32") - it[4]) end
    end
    log.info(("[netgame] покупка машины %d: %s — %s"):format(from, it and it[1] or "?", why or "оплачено"))
    local money = p and mem.read(p + bp.known.player.money, "i32") or 0
    M.send(from, K.msg_buy_result, function(w) w:byte(cat); w:byte(n); w:byte(reason_code(why)); w:long(money) end)
end)

-- клиент: ответ сервера
local function set_own_money(v)
    local ok, p = pcall(bp.player.ptr)
    if ok and p and p ~= 0 then mem.write(p + bp.known.player.money, "i32", v) end
end
M.on(K.msg_buy_result, function(r)
    local cat, n, code, money = r:byte(), r:byte(), r:byte(), r:long()
    set_own_money(money)
    local it = M.SHOP[cat] and M.SHOP[cat][n]
    local why = REASONS[code]
    if code == 0 and it then why = deliver(it) end
    log.info(("[netgame] покупка: %s — %s"):format(it and it[1] or "?", why or "выдано"))
    events.emit("buy_result", why == nil, it and it[1] or "?", why)
end)
M.on(K.msg_money, function(r) set_own_money(r:long()) end)

-- сервер: деньги каждому клиенту (серверная копия — настоящая)
local next_money = 0
events.on("frame", function()
    if M.mode_num() ~= K.mode.server then return end
    local t = os.clock()
    if t < next_money then return end
    next_money = t + M.WORLD_PERIOD
    for _, m in ipairs(M.clients()) do
        local p = M.machine_player(m)
        if p then
            local v = mem.read(p + bp.known.player.money, "i32")
            M.send(m, K.msg_money, function(w) w:long(v) end)
        end
    end
end)

-- свой интерфейс магазина: ядро не даёт игре создать родное меню (перехват buymenuCreate, событие buymenu_create);
-- запасной путь (старое ядро) — закрыть родное меню на следующем кадре
M.buy_ui = nil
events.on("buymenu_create", function(t)
    if not M.buy_ui or not M.is_net() then return end
    t.cancel = true
    events.emit("buymenu_open")
end)
events.on("frame", function()
    if not M.buy_ui or not M.is_net() then return end
    local g = game_base()
    if mem.read(g + K.buymenu_open, "i32") == 0 then return end
    mem.write(g + K.buymenu_open, "i32", 0)
    bp.vital.msgSendOutside(3, K.msg_menu_hide, 0, 0)
    events.emit("buymenu_open")
end)

console.register("NET", function(args)
    if (args or ""):match("^%s*loaded") then
        local ok, why = M.finish_loading("вручную")
        return ok and "отправлено «загрузка окончена»" or why
    end
    return ("режим %s%s; кадр %s; игрок %s; экран загрузки %s; HUD 0x%X"):format(M.mode(),
        M.dedicated() and " (выделенный)" or "", tostring(vital_int("lFrameNumber")),
        has_player() and "есть" or "нет", M.loaded() and "снят" or "висит",
        exe_base() and mem.read(exe_base() + K.hud_flags, "u32") or 0)
end)

return M
