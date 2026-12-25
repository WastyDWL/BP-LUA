-- Техника, которой управляет игрок: машина, вертолёт, самолёт, катер, танк. Прочность, топливо, оружие.
--
--   local v = bp.vehicle.current()       -- указатель на технику под управлением Сола или nil (пешком)
--   bp.vehicle.kind(v)                   -- "car" | "heli" | "plane" | "boat" | "tank" | "other"
--   bp.vehicle.health(v)                 -- прочность 0..1
--   bp.vehicle.fuel(v)                   -- топливо 0..1 и запас (nil — у техники нет бака)
--   bp.vehicle.weapons()                 -- оружие техники: { {slot, sid, count, name}, … } (значки — hud.item_model(sid))
--   bp.vehicle.selected(v)               -- номер выбранного слота оружия (вертолёт, самолёт, катер) или nil
--
-- Откуда данные (game.dll, кадр состояния игрока 0x6200EE..): фокус управления — vital clGetFocus(4) (сам Сол или
-- его техника); прочность — f32 +0x934 (0..1, игра шлёт интерфейсу msgSendOutside(3, 0x8004, {прочность},
-- вид: 1 машина, 2 вертолёт/самолёт/катер, 3 машина с оружием)); топливо — f32 +0xB10 из +0xB14 (сообщение 0x80D8,
-- доля); оружие — haxGetFastItem(слот 1..12) -> GetFastItem техники (у машины с оружием, +0x10DD ≠ 0, — слот 12,
-- SID 0x28; у вертолёта — слоты по модели), патроны — сообщение 0x800C (hud.ammo()).
local K = require("bp.known")
local E = require("bp.entity")
local V = {}
local F = K.vehicle

local KINDS = { ecar = "car", ehel = "heli", epln = "plane", eshp = "boat", etnk = "tank", ntnk = "tank", esam = "sam",
                evul = "vulcan" }

function V.current()
    if bp.is_sandbox() then return nil end
    local id = bp.vital.clGetFocus(F.focus)
    local p = E.get(id)
    if not p or E.is(p, "play") or not E.is_unit(p) then return nil end
    return p
end
function V.kind(p)
    for t, k in pairs(KINDS) do if E.is(p, t) then return k end end
    return "other"
end
-- p — техника (любой класс: машина, вертолёт, самолёт, катер, танк, ЗРК, ЗСУ)
function V.is_vehicle(p)
    if not p then return false end
    for t in pairs(KINDS) do if E.is(p, t) then return true end end
    return false
end
function V.air(p) local k = V.kind(p); return k == "heli" or k == "plane" end
function V.health(p) return math.max(0, math.min(1, mem.read(p + F.health, "f32"))) end
function V.fuel(p)
    local max = mem.read(p + F.fuel_max, "f32")
    if not (max > 0) then return nil end
    local cur = mem.read(p + F.fuel, "f32")
    return math.max(0, math.min(1, cur / max)), cur, max
end
function V.armed(p) return V.kind(p) ~= "car" or mem.read(p + F.car_weapon, "u8") ~= 0 end
function V.selected(p)
    local off = F.selected[V.kind(p)]
    if not off then return nil end
    local s = mem.read(p + off, "i8")
    return s > 0 and s or nil
end
function V.name(p) return E.sid_name(E.sid(p)) end

-- оружие техники под управлением игрока (у пешего Сола haxGetFastItem отдаёт его панель — тогда пусто)
local buf
function V.weapons()
    if not V.current() then return {} end
    buf = buf or mem.alloc(8)
    local out = {}
    for slot = 1, F.slots do
        mem.write(buf, "i32", 0); mem.write(buf + 4, "i32", 0)
        bp.game.haxGetFastItem(slot, buf, buf + 4)
        local sid, n = mem.read(buf, "i32"), mem.read(buf + 4, "i32")
        if sid > 0 then out[#out + 1] = { slot = slot, sid = sid, count = n, name = E.sid_name(sid) } end
    end
    return out
end

-- скорость, м/с. У машины — из её физики (скорость твёрдого тела, K.car.rigid); у прочей техники — по смещению
-- за отрезок не короче 0.2 с (позиция обновляется не каждый кадр: покадровая разница скачет от 0 до двойного шага)
local last = setmetatable({}, { __mode = "k" })
function V.speed(p, now)
    if V.kind(p) == "car" then
        local ok, v = pcall(require("bp.car").speed, p)
        if ok and v then return v / K.world_unit end
    end
    local x, y, z = E.pos(p)
    local l = last[p]
    if not l or now - l.t > 2 then last[p] = { x = x, y = y, z = z, t = now, v = 0 }; return 0 end
    local dt = now - l.t
    if dt < 0.2 then return l.v end
    local v = math.sqrt((x - l.x) ^ 2 + (y - l.y) ^ 2 + (z - l.z) ^ 2) / K.world_unit / dt
    last[p] = { x = x, y = y, z = z, t = now, v = v }
    return v
end

-- Операции над машиной, на которую смотрит Сол (колесо, багажник, канистра, толкнуть, сесть): nil — панели нет;
-- иначе { target = машина, list = { {key = "f2", slot, sid, kind = "wheel"|"trunk"|"push"|"drive"|"fuel"|"item", name}, … } }.
-- Делает их сама игра по клавишам F1… (K.vehicle_ops).
local OPS = K.vehicle_ops
local op_kinds
function V.ops()
    if bp.is_sandbox() or module.base("game.dll") ~= K.passers.game_base then return nil end
    local target = mem.read(OPS.target, "i32")
    if target == 0 then return nil end
    if not op_kinds then
        op_kinds = {}
        for param, kind in pairs(OPS.icons) do
            local ok, sid = pcall(bp.vital.managerGetParamValueInt, 1, param)
            if ok and sid and sid > 0 then op_kinds[sid] = kind end
        end
    end
    local list = {}
    for i = 0, OPS.max - 1 do
        local sid = mem.read(OPS.slots + i * OPS.slot_size + OPS.slot_sid, "u16")
        if sid > 0 then
            list[#list + 1] = { key = "f" .. (i + 1), slot = i + 1, sid = sid, kind = op_kinds[sid] or "item", name = E.sid_name(sid) }
        end
    end
    if #list == 0 then return nil end
    return { target = target, car = E.get(target), list = list }
end

return V
