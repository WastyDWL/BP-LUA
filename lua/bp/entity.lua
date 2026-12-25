-- Сущности мира: vital.dll!sv_ent[4096] — массив указателей t_entity (индекс = id сущности).
--
--   for id, e in bp.entity.each("ecar") do ... end      -- все машины
--   local x, y, z = bp.entity.pos(e)
--   bp.entity.distance(a, b)                            -- между двумя сущностями (или таблицами {x,y,z})
--
-- Поля и FourCC типов — bp.known.entity / bp.known.types.
local K = require("bp.known")
local F = K.entity
local E = { MAX = 4096 }

local sv_ent
local function table_addr()
    sv_ent = sv_ent or bp.vital.data.sv_ent
    return sv_ent
end

-- Указатель на сущность с индексом id или nil
function E.get(id)
    if type(id) ~= "number" or id < 0 or id >= E.MAX then return nil end
    return mem.read(table_addr() + id * 4, "ptr")
end

function E.id(p) return mem.read(p + F.id, "i16") end

-- Указатель всё ещё живая сущность: её номер (+0x14) ведёт в sv_ent на этот же адрес. Указатели, запомненные
-- раньше (патрульные, обиженные, попутчики), после удаления сущности ведут в освобождённую память — вызов
-- функции игры по такому указателю роняет игру. Функции bp.npc / bp.side проверяют это сами.
function E.valid(p)
    if type(p) ~= "number" or p < 0x10000 then return false end
    local ok, id = pcall(mem.read, p + F.id, "i16")
    if not ok or not id or id < 0 or id >= E.MAX then return false end
    return E.get(id) == p
end
function E.type_id(p) return mem.read(p + F.type, "u32") end
function E.type(p)
    local t = E.type_id(p)
    return string.char((t >> 24) & 0xFF, (t >> 16) & 0xFF, (t >> 8) & 0xFF, t & 0xFF)
end
function E.is(p, fourcc) return p ~= nil and E.type_id(p) == (K.types[fourcc] or K.fourcc(fourcc)) end

function E.pos(p)
    local v = mem.read(p + F.origin, "f32", 3)
    return v[1], v[2], v[3]
end
function E.angles(p)
    local v = mem.read(p + F.angles, "f32", 3)
    return v[1], v[2], v[3]
end
function E.state(p) return mem.read(p + F.state, "i32") end
function E.is_unit(p) return mem.read(p + F.flags, "u32") & K.flags.entity_unit ~= 0 end

-- SID юнита (+0x8EC) и его имя из ресурсов игры (vital.dll!sidGetName, UTF-8). У не-юнитов nil.
function E.sid(p)
    if not E.is_unit(p) then return nil end
    return mem.read(p + F.sid, "u16")
end
local name_buf
function E.sid_name(sid)
    if not sid or sid <= 0 then return nil end
    name_buf = name_buf or mem.alloc(512)
    mem.write(name_buf, "u8", 0)
    bp.vital.sidGetName(sid, name_buf)
    local s = mem.read_string(name_buf, 511)
    -- "|" в названиях игры — перенос строки в ячейке инвентаря ("Пустынный|Орёл")
    return s ~= "" and (console.decode(s):gsub("%s*|%s*", " ")) or nil
end
function E.name(p) return E.sid_name(E.sid(p)) end

-- Локация карты (mapFetchLocation) по точке: как t_car::shot — по мешу под точкой; 0 — вне локаций
function E.location_at(x, y, z)
    local smid = bp.vital.wldGetSMIDbyPoint(E.vec(x, y, z))
    if smid == 0 then return 0, 0 end
    return bp.game.mapGetLocationBySMID(smid), smid
end
-- Локация сущности: «прописка» юнита (+0xB0C), иначе по точке
function E.location(p)
    if E.is_unit(p) then
        local loc = mem.read(p + K.entity.location, "i16")
        if loc ~= 0 then return loc end
    end
    return (E.location_at(E.pos(p)))
end
-- Имя статического меша (например "cty_…") под сущностью/точкой
function E.mesh_name(smid)
    if not smid or smid == 0 then return nil end
    local sm = mem.read(bp.vital.data.SmPtr + smid * 4, "ptr")
    return sm and mem.read_string(sm + 0xC, 64) or nil
end
function E.dead(p) return E.state(p) == K.flags.state_dead end

local function xyz(a)
    if type(a) == "table" then return a[1] or a.x, a[2] or a.y, a[3] or a.z end
    return E.pos(a)
end
function E.distance(a, b)
    local ax, ay, az = xyz(a)
    local bx, by, bz = xyz(b)
    local dx, dy, dz = ax - bx, ay - by, az - bz
    return math.sqrt(dx * dx + dy * dy + dz * dz)
end

-- Вызов виртуального метода объекта: E.vcall(p, смещение_в_vtable, "подпись без this", аргументы...)
-- Подпись как у native.fn, this добавляется сам: E.vcall(car, 0xC8, "i>v", 0x2D)
local vcache = {}
function E.vcall(p, off, sig, ...)
    if not E.valid(p) then return nil end                 -- сущность удалена — не звать игру по мёртвому указателю
    local vt = mem.read(p, "ptr")
    local fn = mem.read(vt + off, "ptr")
    local key = fn .. "|" .. sig
    local f = vcache[key]
    if not f then f = native.fn(fn, "thiscall", "p" .. sig); vcache[key] = f end
    return f(p, ...)
end

local vec_buf
local function vec(x, y, z)
    vec_buf = vec_buf or mem.alloc(16)
    mem.write(vec_buf, "f32", x, y, z)
    return vec_buf
end
E.vec = vec

-- Состояние ИИ (AutomatSetState) и сигнал (AutomatSignal)
-- Пешие бойцы и NPC всех классов: enpc (t_npc — горожане, полиция, бандиты), mhtm (t_mhitman — бойцы фракций),
-- robo (t_robot — солдаты: своя стрельба FireFrame, тот же боевой ИИ). Модули ядра перебирают людей по этому списку.
E.HUMANS = { "enpc", "mhtm", "robo" }

function E.set_state(p, state) E.vcall(p, K.vt.automat_setstate, "i>v", state) end

-- Сменить фракцию юнита ПРАВИЛЬНО: у каждой фракции свой реестр юнитов (t_teamside, sideAdd / sideRemove, до 128);
-- врагов ИИ ищет по реестрам вражеских фракций (sideGetEnemyUnit), а не по байту +0xAFC. Сменить только байт —
-- юнит остаётся в реестре старой фракции, и враги его «не видят» (так полиция мода police была невидима для бандитов).
function E.set_side(p, side)
    if not E.valid(p) then return false end
    local id = E.id(p)
    pcall(bp.game.sideRemove, id)
    pcall(bp.game.sideAdd, id, side)
    mem.write(p + F.side, "u8", side)
    return true
end
function E.signal(p, sig, arg) E.vcall(p, K.vt.automat_signal, "ip>v", sig, arg or 0) end

-- Юнит p узнаёт о враге enemy (сущность): SetEnemyInfo(id, позиция). Дальше решает ИИ игры:
-- вооружённый нападает, мирный может убежать.
function E.set_enemy(p, enemy)
    local x, y, z = E.pos(enemy)
    E.vcall(p, K.vt.set_enemy_info, "ip>v", E.id(enemy), vec(x, y, z))
end

-- Пеший сидит в технике (за рулём, пассажиром, ещё вылезает)? Признак игры — биты 0x108 у твёрдого тела:
-- svGetInCar ставит, svGetOutCar снимает; пока они есть, у юнита «сидячая» анимация.
function E.in_vehicle(p)
    local rb = mem.read(p + F.rigid, "ptr")
    if not rb or rb == 0 then return false end
    return mem.read(rb + F.rigid_flags, "u32") & F.in_car_bits ~= 0
end

-- Переставить юнита в точку — так игра ставит пешего при выходе из машины (t_walkunit::svGetOutCar):
-- позиция +0x20 и позиция твёрдого тела (+0x928)+0xFC, затем wldRoomLinkEntity (комната мира).
-- Высота земли под точкой (x, z): луч вниз от y + up на up + down (vital!wldTraceSegment, только мир — без
-- объектов). -> y земли | nil (ничего не задето: мир вокруг ещё не загружен). ignore — номер сущности, мимо которой.
-- flags — флаги трассировки (K.trace), по умолчанию no_objects | skip_soft (только рельеф); с объектами (пандусы,
-- ступени, крыльцо — статические объекты карты) — K.trace.skip_soft.
local tr_from, tr_dir, tr_out, tr_ign
function E.ground(x, y, z, up, down, ignore, flags)
    up, down = up or 300, down or 3000
    tr_from = tr_from or mem.alloc(16)
    tr_dir = tr_dir or mem.alloc(16)
    tr_out = tr_out or mem.alloc(128)
    tr_ign = tr_ign or mem.alloc(8)
    mem.write(tr_from, "f32", x, y + up, z)
    mem.write(tr_dir, "f32", 0, -1, 0)
    mem.fill(tr_out, 128, 0)
    mem.write(tr_ign, "i16", ignore or -1)
    local ok, r = pcall(bp.vital.wldTraceSegment, tr_from, tr_dir, up + down, tr_out, tr_ign, 1, 0, 0,
        flags or (K.trace.no_objects | K.trace.skip_soft))
    if not ok or not r or r == 0 then return nil end
    local d = mem.read(tr_out + 0x10, "f32")
    if not d or d < 0 or d >= up + down then return nil end
    return y + up - d
end

-- Луч по миру из (x, y, z) по направлению (dx, dy, dz) (единичное) на len см -> расстояние до первого препятствия |
-- nil (ничего на пути). Только мир (статика, без сущностей — vital!wldTraceSegment, флаги как у E.ground).
function E.trace(x, y, z, dx, dy, dz, len, ignore)
    tr_from = tr_from or mem.alloc(16)
    tr_dir = tr_dir or mem.alloc(16)
    tr_out = tr_out or mem.alloc(128)
    tr_ign = tr_ign or mem.alloc(8)
    mem.write(tr_from, "f32", x, y, z)
    mem.write(tr_dir, "f32", dx, dy, dz)
    mem.fill(tr_out, 128, 0)
    mem.write(tr_ign, "i16", ignore or -1)
    local ok, r = pcall(bp.vital.wldTraceSegment, tr_from, tr_dir, len, tr_out, tr_ign, 1, 0, 0,
        K.trace.no_objects | K.trace.skip_soft)
    if not ok or not r or r == 0 then return nil end
    local d = mem.read(tr_out + 0x10, "f32")
    if not d or d < 0 or d >= len then return nil end
    return d
end

function E.teleport(p, x, y, z)
    -- твёрдое тело (+0x928) есть только у юнитов: у прочих (бутылка, предмет) там чужая память — не писать
    if not E.is_unit(p) then return end
    mem.write(p + F.origin, "f32", x, y, z)
    local rb = mem.read(p + (F.rigid or 0x928), "ptr")
    if rb then mem.write(rb + 0xFC, "f32", x, y, z) end
    pcall(bp.vital.wldRoomLinkEntity, E.id(p))
end

-- Перебор сущностей: each() — все, each("ecar") — одного типа. Возвращает id, указатель.
function E.each(fourcc)
    local want = fourcc and (K.types[fourcc] or K.fourcc(fourcc))
    -- непустые (и нужного типа) — одним вызовом ядра; в Lua только итерация по готовому списку
    local list = want and mem.ptrlist(table_addr(), E.MAX, F.type, want) or mem.ptrlist(table_addr(), E.MAX)
    local k = -1
    return function()
        k = k + 2
        local i = list[k]
        if i then return i, list[k + 1] end
    end
end
function E.nearest(fourcc, from, max, filter)
    local best, best_d
    for _, p in E.each(fourcc) do
        if p ~= from and (not filter or filter(p)) then
            local d = E.distance(p, from)
            if (not max or d <= max) and (not best_d or d < best_d) then best, best_d = p, d end
        end
    end
    return best, best_d
end

return E
