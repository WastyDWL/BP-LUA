-- Клиентские сущности — как их создаёт клиент сетевой игры (vital.dll clDrawFrameEnd): только клиентский объект в
-- cl_ent, без серверной логики (sv_ent пуст). Объект живёт по пакетам: начальное сообщение readmsg(1) и обновления
-- readmsg(2) с сетевой таблицей — дальше позиция, анимации, оружие, выстрелы идут родным кодом клиента.
-- Так мультиплеер bp показывает чужих игроков (bp.mpsync); подходит для любых сущностей с сетевой таблицей.
--   local obj = clent.create("play", pid, function(w) w:float(x) … end)  -- начальное сообщение класса
--   local src = clent.new_nvt("play")      -- своя таблица-источник; заполнить nvtSet*(src, поле, …)
--   clent.update(obj, src)                 -- пакет [11 бит длина][nvtMakePacket(src)] -> readmsg(2)
--   clent.delete(obj, pid)                 -- как удаление сущности клиентом
--   clent.free_pid()                       -- свободный номер (пусты и cl_ent, и sv_ent)
-- Подробности — K.clent (bp.known).
local K = require("bp.known")
local C = K.clent
local M = {}

local fns
local function F()
    if fns then return fns end
    local function fn(sym, sig)
        local a = module.proc("vital.dll", sym)
        assert(a and a ~= 0, "clent: нет vital!" .. sym)
        return native.fn(a, "cdecl", sig)
    end
    fns = {
        new = fn("?EN_New@@YAPAVt_entity@@HH@Z", "ii>p"),
        delete = fn("?EN_Delete@@YAXPAVt_entity@@@Z", "p>v"),
        clear = fn("?netPacketClear@@YAXPAUt_netpacket@@@Z", "p>v"),
        wfloat = fn("?netWriteFloat@@YAXPAUt_netpacket@@M@Z", "pf>v"),
        wbyte = fn("?netWriteByte@@YAXPAUt_netpacket@@E@Z", "pi>v"),
        wlong = fn("?netWriteLong@@YAXPAUt_netpacket@@J@Z", "pi>v"),
        wstring = fn("?netWriteString@@YAXPAUt_netpacket@@PAD@Z", "pp>v"),
        worigin = fn("?netWriteOrigin@@YAXPAUt_netpacket@@QAM@Z", "pp>v"),
        wword = fn("?netWriteWord@@YAXPAUt_netpacket@@G@Z", "pi>v"),
        wshort = fn("?netWriteShort@@YAXPAUt_netpacket@@F@Z", "pi>v"),
        set_mark = fn("?nvtSetMark@@YAXPAE@Z", "p>v"),
        wbits = fn("?netWriteBitArray@@YAXPAUt_netpacket@@PAXH@Z", "ppi>v"),
        wskip = fn("?netWriteBitSkip@@YAXPAUt_netpacket@@H@Z", "pi>v"),
        seek = fn("?bpSeek@@YAXPAUt_bitptr@@H@Z", "pi>v"),
        make = fn("?nvtMakePacket@@YAHPAEPAUt_bitptr@@@Z", "pp>i"),
        nvt_new = fn("?nvtNew@@YAPAEPAUt_nvtitem@@@Z", "p>p"),
        room = fn("?clUpdateRoomLinkFor@@YAXF@Z", "i>v"),
        room_link = fn("?wldRoomLinkEntity@@YAXF@Z", "i>v"),
    }
    return fns
end

local pk, tmp, lenbuf, strbuf
local function packet()
    pk = pk or mem.alloc(C.packet_size + 0x20)
    mem.fill(pk, C.packet_size, 0)
    F().clear(pk)
    return pk
end

local vcache = {}
local function vfn(obj, off, sig)
    local a = mem.read(mem.read(obj, "ptr") + off, "ptr")
    local key = a .. sig
    if not vcache[key] then vcache[key] = native.fn(a, "thiscall", sig) end
    return vcache[key]
end

-- cl_ent — 4096 указателей: номер вне 0..4095 пишет/читает чужую память (за массивом — другие данные vital.dll)
M.MAX_PID = 4096
local function check_pid(pid)
    if math.type(pid) ~= "integer" or pid < 0 or pid >= M.MAX_PID then
        error(("clent: недопустимый номер сущности %s (нужно 0..%d)"):format(tostring(pid), M.MAX_PID - 1), 3)
    end
end
local function cl_slot(pid) check_pid(pid); return bp.vital.data.cl_ent + pid * 4 end

-- писатель начального сообщения (порядок полей — как readmsg(1) класса)
local Writer = {}
Writer.__index = Writer
function Writer:float(v) F().wfloat(self.pk, v) end
function Writer:byte(v) F().wbyte(self.pk, v & 0xFF) end
function Writer:long(v) F().wlong(self.pk, v) end
function Writer:origin(x, y, z)
    tmp = tmp or mem.alloc(16)
    mem.write(tmp, "f32", x, y, z)
    F().worigin(self.pk, tmp)
end
function Writer:word(v) F().wword(self.pk, v & 0xFFFF) end
function Writer:short(v) F().wshort(self.pk, v) end
function Writer:bit(on)
    lenbuf = lenbuf or mem.alloc(8)
    mem.write(lenbuf, "i32", on and 1 or 0)
    F().wbits(self.pk, lenbuf, 1)
end
function Writer:string(s)
    strbuf = strbuf or mem.alloc(260)
    mem.write_string(strbuf, tostring(s):sub(1, 250))
    F().wstring(self.pk, strbuf)
end

function M.fourcc(t) return type(t) == "string" and K.fourcc(t) or t end

-- номер для клиентской сущности: пусты cl_ent и sv_ent (сверху диапазона — подальше от номеров игры)
function M.free_pid()
    for pid = C.pid_to, C.pid_from, -1 do
        if mem.read(cl_slot(pid), "ptr") == nil and bp.entity.get(pid) == nil then return pid end
    end
    return nil
end

function M.valid(obj, pid)
    return obj ~= nil and math.type(pid) == "integer" and pid >= 0 and pid < M.MAX_PID and mem.read(cl_slot(pid), "ptr") == obj
end

-- создать: write_init(w) пишет начальное сообщение класса (без типа: тип ставит сам создатель)
function M.create(tp, pid, write_init)
    local f = F()
    local type_id = M.fourcc(tp)
    assert(mem.read(cl_slot(pid), "ptr") == nil, "clent: cl_ent[" .. pid .. "] занят")
    local p = packet()
    write_init(setmetatable({ pk = p }, Writer))
    local obj = f.new(type_id, 2)
    if not obj or obj == 0 then return nil, "EN_New вернул 0" end
    mem.write(obj + 8, "u32", type_id)
    mem.write(obj + 0x14, "i16", pid)
    mem.write(obj + C.camera_flag, "u32", 0)
    vfn(obj, C.vt_readmsg, "pip>v")(obj, 1, p)
    local buf = bp.vital.pwNewInitBuffer(type_id)
    vfn(obj, C.vt_write, "pp>v")(obj, buf)
    pcall(bp.vital.msgEntityWasCreated, 0, buf)
    bp.vital.pwDeleteInitBuffer(buf)
    mem.write(cl_slot(pid), "u32", obj)
    vfn(obj, C.vt_link, "p>v")(obj)
    f.room(pid)
    return obj
end

-- своя таблица-источник для класса ("play", "mwpn")
function M.new_nvt(tp)
    local rva = C.net_class[tp]
    assert(rva, "clent: нет класса сети для " .. tostring(tp))
    return F().nvt_new(module.base("game.dll") + rva)
end

-- обновление: пакет из таблицы src (поля, помеченные изменёнными для клиента 0) -> readmsg(2)
function M.update(obj, src)
    local f = F()
    local p = packet()
    tmp = tmp or mem.alloc(16)
    lenbuf = lenbuf or mem.alloc(8)
    mem.copy(tmp, p + C.pk_write, 12)
    f.seek(tmp, C.len_bits)
    local cwa = bp.vital.data.cur_wclient
    local cw = mem.read(cwa, "i8")
    mem.write(cwa, "i8", 0)
    local n = f.make(src, tmp)
    mem.write(cwa, "i8", cw)
    mem.write(lenbuf, "i32", n)
    f.wbits(p, lenbuf, C.len_bits)
    f.wskip(p, n)
    vfn(obj, C.vt_readmsg, "pip>v")(obj, 2, p)
    return n
end

-- Снимок сетевой таблицы (K.nvt): значения всех полей подряд (как хранит игра) — строка; класс берётся из таблицы.
-- Так синхронизатор передаёт состояние своей настоящей сущности (NPC) куклам у других, без разбора полей.
local NV = K.nvt
local function field_layout(tbl)
    local cls = mem.read(tbl + NV.cls, "ptr")
    local n = mem.read(tbl + NV.count, "i32") or 0
    local bits = module.base("vital.dll") + NV.bits
    local out = {}
    for i = 0, n - 1 do
        local ty = mem.read(cls + i * 8, "u32")
        local off = mem.read(cls + i * 8 + 4, "u32")
        local b = mem.read(bits + ty * 4, "i32") or 0
        out[#out + 1] = { off = off, size = (b + 7) // 8 }
    end
    return out, cls
end
function M.nvt_snapshot(tbl)
    local lay, cls = field_layout(tbl)
    local parts = {}
    for _, f in ipairs(lay) do
        if f.size > 0 then parts[#parts + 1] = mem.bytes(tbl + NV.value + f.off, f.size) end
    end
    return table.concat(parts), #lay
end
-- значения из снимка -> таблица tbl того же класса; все поля помечаются изменёнными (для всех клиентов)
function M.nvt_load(tbl, data)
    local lay = field_layout(tbl)
    local pos = 1
    for _, f in ipairs(lay) do
        if f.size > 0 then
            if pos + f.size - 1 > #data then return false end
            mem.patch(tbl + NV.value + f.off, data:sub(pos, pos + f.size - 1))
            pos = pos + f.size
        end
    end
    local cw = M.begin_set()
    F().set_mark(tbl)
    M.end_set(cw)
    return pos - 1 == #data
end

-- запись поля таблицы-источника для всех клиентов (сеттеры помечают изменённое)
function M.begin_set() local cwa = bp.vital.data.cur_wclient; local cw = mem.read(cwa, "i8"); mem.write(cwa, "i8", -1); return cw end
function M.end_set(cw) mem.write(bp.vital.data.cur_wclient, "i8", cw) end

function M.delete(obj, pid)
    if not M.valid(obj, pid) then return false end
    local f = F()
    vfn(obj, C.vt_unlink, "p>v")(obj)
    if mem.read(obj + 0x38, "u32") & 1 ~= 0 then pcall(f.room_link, pid) end
    f.delete(obj)
    mem.write(cl_slot(pid), "u32", 0)
    pcall(bp.vital.msgSendOutside, 3, C.msg_deleted, pid, 0)
    return true
end

return M
