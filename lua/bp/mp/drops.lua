-- Предметы в мире мультиплеера (bp.mpdrops): выброшенное оружие (ящик «Выброшенное Оружие» со своим инвентарём),
-- использованный РПГ и прочие сущности 'item' — как пикапы MTA, элементы сервера ("drop"): один предмет у всех.
--   Как игра создаёт такой предмет — неважно (не через stCreateEntity: проверено журналом 2026-10-18): после загрузки
--   мира запоминаются все 'item' карты, затем раз в M.CHECK с ищутся новые. Новый, которого создали не мы по сети, —
--   выброшен своим игроком: буфер свойств делает сам предмет (pwNewInitBuffer('item') + vfunc write +0x0C, как у
--   клиентских сущностей), содержимое — его инвентарь (SID и число). write пишет только pid и Model File
--   (t_entity::write / t_model::write) — положение, углы и SID ("the origin", "the angles", "Scenary ID",
--   их читают t_entity::read / t_model::read) идут отдельно и ставятся в буфер перед созданием. Серверу: "__drop"(буфер, тип, x, y, z, номер,
--   инвентарь). Сервер заводит элемент "drop" (data raw, kind, by, inv) и отвечает "__dropped"(номер, элемент).
--   Остальные (и вошедшие позже — со снимком): pwNewInitBuffer + байты + свой "pid" -> stCreateEntity, инвентарь —
--   stInventoryCreate(номер, 1000) + stInventoryAdd(базовый SID, число) (как игра у ящика, 0x620AD5A3).
--   Подобрали / истёк срок (сущности нет) — "__pickup"(элемент): сервер убирает у всех.
-- Буфер свойств самодостаточен (bp.known: pwGetBufferSize — заголовок 'SZ', смещения и строки внутри).
-- Журнал: [mpdrops] …; консоль MPDROPS.
local K = require("bp.known")
local E = require("bp.entity")
local M = {}

-- типы сущностей мира, которые синхронизируются: 'body' — выброшенный ящик «Выброшенное Оружие» (физическое тело со
-- своим инвентарём; проверено в игре 2026-10-18: рядом с выбросившим новая сущность 'body'), 'item' — предметы
-- t_item. Гильзы 'eshl' — нет (только вид).
M.TYPES = { "body", "item" }
M.CHECK = 0.25               -- с: как часто искать новые / пропавшие предметы
M.WRITE_VFUNC = K.clent.vt_write
M.BOX_WEIGHT = 1000.0        -- предел веса инвентаря ящика (как у игры)
-- выброшенное появляется рядом с героем; дальше — предметы части карты, догруженной по ходу (mapLoadSM): они у
-- каждого свои, не синхронизируются
M.NEAR = 800                 -- см
M.SID = 0x8EC                -- u16 SID сущности ("Scenary ID": вид и имя — «Выброшенное Оружие»)
-- выброшенное падает из рук: шлём, когда легло (сдвиг < SETTLE_MOVE см за SETTLE_TIME с, не дольше SETTLE_MAX с) —
-- копия у других создаётся неподвижной (физику ей не задаёт буфер: Mode write не пишет), поэтому сразу в покое
M.SETTLE_MOVE, M.SETTLE_TIME, M.SETTLE_MAX = 2, 0.5, 4

local known = {}             -- [номер] = объект — предметы карты и уже учтённые
local awaiting_sig           -- [свой номер] = содержимое, отправленное с "__drop"
local bound = {}             -- [элемент] = { ent, pid }
local awaiting = {}          -- [свой номер] = true — выброшен, ждём "__dropped"
local queue = {}             -- элементы, пришедшие до готовности мира
local snapshot_done = false
local settling = {}          -- [номер] = { p, tp, x, y, z, t, t0 } — выброшено, ждём, пока ляжет
local next_check = 0
local stats = { dropped = 0, created = 0, picked = 0 }

local function ready()
    return bp.mp and bp.mp.client() and bp.mp.state() == "online" and bp.mpworld and bp.mpworld.story_removed()
end

local function save()
    local t = {}
    for id, b in pairs(bound) do t[id] = b.pid end
    bp.mp.persist("mpdrops", t)
end

local function elem_id(v) return type(v) == "table" and v.id or math.tointeger(v) end

local function each_item(fn)
    for _, tp in ipairs(M.TYPES) do
        for pid, p in E.each(tp) do fn(pid, p, tp) end
    end
end

-- буфер свойств предмета — его собственной записью (vfunc write)
local function serialize(p, tp)
    local buf = bp.vital.pwNewInitBuffer(K.fourcc(tp))
    if not buf or buf == 0 then return nil end
    local vf = mem.read(mem.read(p, "ptr") + M.WRITE_VFUNC, "ptr")
    local ok = vf and pcall(native.fn(vf, "thiscall", "pp>v"), p, buf)
    local size = ok and bp.vital.pwGetBufferSize(buf)
    local raw = size and size >= 16 and size <= 8192 and mem.bytes(buf, size) or nil
    bp.vital.pwDeleteInitBuffer(buf)
    return raw
end

-- инвентарь предмета: { {sid, n}, … } (SID — базовый: у оружия свой экземпляр)
local function inventory(pid)
    local out = {}
    for _, x in ipairs(bp.inventory.list(pid)) do
        out[#out + 1] = { bp.vital.sidGetClosestSID(x.sid), x.count }
    end
    return #out > 0 and out or nil
end

-- содержимое строкой — сравнить: "SID:число,…" по возрастанию SID
local function inv_sig(inv)
    local m = {}
    for _, it in ipairs(inv or {}) do
        local sid = math.tointeger(it[1]) or 0
        m[sid] = (m[sid] or 0) + (math.tointeger(it[2]) or 0)
    end
    local keys = {}
    for k in pairs(m) do keys[#keys + 1] = k end
    table.sort(keys)
    local t = {}
    for _, k in ipairs(keys) do t[#t + 1] = k .. ":" .. m[k] end
    return table.concat(t, ",")
end

-- содержимое своей копии -> как в inv: недостающее добавить (базовый SID — игра заведёт свой экземпляр), лишнее
-- убрать (свой экземпляр по базовому SID)
local function apply_inventory(pid, inv)
    local want = {}
    for _, it in ipairs(inv or {}) do
        local sid = math.tointeger(it[1]) or 0
        if sid > 0 then want[sid] = (want[sid] or 0) + (math.tointeger(it[2]) or 1) end
    end
    local have, inst = {}, {}
    for _, x in ipairs(bp.inventory.list(pid)) do
        local base = bp.vital.sidGetClosestSID(x.sid)
        have[base] = (have[base] or 0) + x.count
        inst[base] = inst[base] or {}
        table.insert(inst[base], x)
    end
    if next(want) and bp.vital.stInventoryGetCount(pid) <= 0 then pcall(bp.vital.stInventoryCreate, pid, M.BOX_WEIGHT) end
    for sid, n in pairs(want) do
        local d = n - (have[sid] or 0)
        if d > 0 then pcall(bp.vital.stInventoryAdd, pid, sid, d, 0) end
    end
    for base, n in pairs(have) do
        local d = n - (want[base] or 0)
        for _, x in ipairs(inst[base]) do
            if d <= 0 then break end
            local k = math.min(d, x.count)
            pcall(bp.vital.stInventoryRemove, pid, x.sid, k, 0)
            d = d - k
        end
    end
end

-- ---------------------------------------------------------------- выбросил я (новый предмет)
local function report(pid, p, tp)
    local raw = serialize(p, tp)
    if not raw then log.error(("[mpdrops] предмет #%d: не удалось записать свойства"):format(pid)); return end
    local x, y, z = E.pos(p)
    local inv = inventory(pid)
    local a, b, c = mem.read(p + 0x2C, "f32"), mem.read(p + 0x30, "f32"), mem.read(p + 0x34, "f32")
    local props = { sid = mem.read(p + M.SID, "u16"), a = a, b = b, c = c }
    awaiting[pid] = true
    awaiting_sig = awaiting_sig or {}
    awaiting_sig[pid] = inv_sig(inv)
    bp.mp.trigger("__drop", raw, tp, x, y, z, pid, inv or false, props)
    stats.dropped = stats.dropped + 1
    log.info(("[mpdrops] новый предмет #%d (%s%s) — серверу"):format(pid, tp, inv and (", внутри " .. #inv .. " шт.") or ""))
end

require("bp.mp.client").on("__dropped", function(pid, el)
    pid, el = math.tointeger(pid), elem_id(el)
    if not pid or not el then return end
    awaiting[pid] = nil
    local p = E.get(pid)
    if p then
        bound[el] = { ent = p, pid = pid, sig = awaiting_sig and awaiting_sig[pid] or "" }
        if awaiting_sig then awaiting_sig[pid] = nil end
        local e = bp.mpelem.get(el)
        if e then e.ent = p end
        save()
    end
end)

-- ---------------------------------------------------------------- чужой предмет: создать у себя
local function create(el)
    if bound[el.id] then return end
    local raw, kind = el.data.raw, el.data.kind or "item"
    if type(raw) ~= "string" or #raw < 16 then return end
    local old = bp.mp.persisted("mpdrops")             -- тот же мир после перезагрузки скриптов — уже есть
    local opid = type(old) == "table" and math.tointeger(old[el.id])
    if opid and E.get(opid) then
        bound[el.id] = { ent = E.get(opid), pid = opid }; el.ent = bound[el.id].ent; known[opid] = el.ent; return
    end
    if el.data.by == bp.mp.me() and next(awaiting) then return end     -- мой: привяжет "__dropped"
    local buf = bp.vital.pwNewInitBuffer(K.fourcc(kind))
    if not buf or buf == 0 then return end
    local size = bp.vital.pwGetBufferSize(buf)
    if size ~= #raw then
        bp.vital.pwDeleteInitBuffer(buf)
        log.error(("[mpdrops] предмет #%d: размер буфера %d, пришло %d — не создаю"):format(el.id, size or -1, #raw))
        return
    end
    mem.patch(buf, raw)
    local pid = bp.vital.EN_GetFreePID(1)
    bp.vital.pwSetBufferLong(buf, "pid", pid)
    -- положение, углы, SID — их write в буфер не пишет
    pcall(bp.vital.pwSetBufferVector, buf, "the origin", E.vec(el.x or 0, el.y or 0, el.z or 0))
    local pr = type(el.data.props) == "table" and el.data.props or {}
    if pr.a then pcall(bp.vital.pwSetBufferVector, buf, "the angles", E.vec(pr.a, pr.b or 0, pr.c or 0)) end
    if math.tointeger(pr.sid) and pr.sid > 0 then pcall(bp.vital.pwSetBufferLong, buf, "Scenary ID", pr.sid) end
    local ok, err = pcall(bp.vital.stCreateEntity, 0, buf)
    bp.vital.pwDeleteInitBuffer(buf)
    local p = ok and E.get(pid)
    if not p then log.error(("[mpdrops] предмет #%d не создан: %s"):format(el.id, tostring(err))); return end
    known[pid] = p                                     -- не принять за свой выброшенный
    if type(el.data.inv) == "table" and #el.data.inv > 0 then apply_inventory(pid, el.data.inv) end
    bound[el.id] = { ent = p, pid = pid, sig = inv_sig(inventory(pid)) }
    el.ent = p
    save()
    stats.created = stats.created + 1
    log.info(("[mpdrops] предмет сервера #%d создан у себя (#%d%s)"):format(el.id, pid,
        type(el.data.inv) == "table" and (", внутри " .. #el.data.inv .. " шт.") or ""))
end

events.on("mp_element_add", function(el)
    if el.type ~= "drop" then return end
    if ready() and snapshot_done then create(el) else queue[#queue + 1] = el end
end)
-- содержимое ящика изменили (добавили, забрали) — у себя так же
events.on("mp_element_data", function(el, k, _, v)
    if el.type ~= "drop" or k ~= "inv" then return end
    local b = bound[el.id]
    if not b or E.get(b.pid) ~= b.ent then return end
    if inv_sig(v) == b.sig then return end
    apply_inventory(b.pid, type(v) == "table" and v or {})
    b.sig = inv_sig(inventory(b.pid))
    log.info(("[mpdrops] содержимое предмета #%d обновлено: %s"):format(el.id, b.sig))
end)

events.on("mp_element_destroy", function(el)
    if el.type ~= "drop" then return end
    bound[el.id] = nil
    save()
end)

-- ---------------------------------------------------------------- кадр: новые и пропавшие предметы
events.on("frame", function()
    if not ready() then return end
    if not snapshot_done then                          -- предметы карты — не выброшенные
        snapshot_done = true
        each_item(function(pid, p) known[pid] = p end)
    end
    if #queue > 0 then
        local q = queue; queue = {}
        for _, el in ipairs(q) do if bp.mpelem.get(el.id) == el then create(el) end end
    end
    local t = os.clock()
    if t < next_check then return end
    next_check = t + M.CHECK
    -- новые (выбросил свой игрок): рядом с героем и только пешком — из машины ящик не выбросить, а в езде рядом
    -- оказываются тела и ящики догружаемых клеток карты: их принимали за выброшенное, копии расходились всем, и у
    -- пассажира игра падала («Invalid object pId appeared in rooms objects list», 2026-10-19)
    local me = bp.player.ptr()
    local hx, hy, hz
    local on_foot = not (bp.vehicle and bp.vehicle.current()) and not (bp.mpride and bp.mpride.riding())
    if me and on_foot then hx, hy, hz = E.pos(me) end
    each_item(function(pid, p, tp)
        if known[pid] ~= p then
            known[pid] = p
            local x, y, z = E.pos(p)
            if hx and x and (x - hx) ^ 2 + (y - hy) ^ 2 + (z - hz) ^ 2 <= M.NEAR ^ 2 then
                settling[pid] = { p = p, tp = tp, x = x, y = y, z = z, t = t, t0 = t }
            end
        end
    end)
    -- выброшенные ложатся: шлём, когда замерли
    for pid, s in pairs(settling) do
        if E.get(pid) ~= s.p then settling[pid] = nil
        else
            local x, y, z = E.pos(s.p)
            if (x - s.x) ^ 2 + (y - s.y) ^ 2 + (z - s.z) ^ 2 > M.SETTLE_MOVE ^ 2 then s.x, s.y, s.z, s.t = x, y, z, t end
            if t - s.t >= M.SETTLE_TIME or t - s.t0 >= M.SETTLE_MAX then
                settling[pid] = nil
                local ok, err = pcall(report, pid, s.p, s.tp)
                if not ok then log.error("[mpdrops] " .. tostring(err)) end
            end
        end
    end
    -- пропавшие (подобрали / истёк срок) и изменённое содержимое
    for id, b in pairs(bound) do
        if E.get(b.pid) == b.ent then
            local inv = inventory(b.pid)
            local sig = inv_sig(inv)
            if sig ~= b.sig then
                b.sig = sig
                local el = bp.mpelem.get(id)
                if el then bp.mpelem.set_data(el, "inv", inv or {}) end
                log.info(("[mpdrops] содержимое предмета #%d изменилось у меня — всем: %s"):format(id, sig ~= "" and sig or "пусто"))
            end
        end
        if E.get(b.pid) ~= b.ent then
            bound[id] = nil
            known[b.pid] = nil
            local el = bp.mpelem.get(id)
            if el then el.ent = nil end
            bp.mp.trigger("__pickup", id)
            stats.picked = stats.picked + 1
            log.info(("[mpdrops] предмет #%d подобран / исчез — серверу"):format(id))
            save()
        end
    end
end)

-- клетка карты догружена (событие ядра map_cell, конец): её предметы — свои у каждого, не выброшенные
events.on("map_cell", function(ev)
    if ev.phase == "begin" or not snapshot_done then return end
    local n = 0
    each_item(function(pid, p)
        if known[pid] ~= p then known[pid] = p; settling[pid] = nil; n = n + 1 end
    end)
    if n > 0 then stats.cell = (stats.cell or 0) + n end
end)

events.on("game_start", function()                   -- новый мир — свои сущности недействительны, снимок создаст заново
    known, bound, awaiting, queue, snapshot_done, settling = {}, {}, {}, {}, false, {}
    bp.mp.persist("mpdrops", nil)
end)

console.register("MPDROPS", function()
    local n, m = 0, 0
    for _ in pairs(bound) do n = n + 1 end
    for _ in pairs(known) do m = m + 1 end
    return ("предметов сервера у себя %d, предметов 'item' известно %d; выброшено %d, создано чужих %d, подобрано %d")
        :format(n, m, stats.dropped, stats.created, stats.picked)
end)

return M
