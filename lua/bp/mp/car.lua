-- Состояние машин сервера (bp.mpcar): прочность, пожар, уничтожена — как в MTA, у машины один источник: её
-- синхронизатор (водитель, у пустой — ближайший игрок; bp.mpelem, el.syncing). Урон по машине сервер шлёт только ему
-- (bp.mpcombat применяет родной t_car::shot / Explode — множитель оружия как в игре). Синхронизатор раз в
-- M.PERIOD с проверяет свою копию и при изменении шлёт данные элемента "__car" = { hp, fire, dead } (fire — сколько
-- секунд горит). Остальные повторяют: прочность пишут в свою копию, пожар включают с тем же временем горения;
-- взорвана у синхронизатора, а у себя нет за M.DEAD_GRACE с — уничтожают родным t_car::Explode. Вошедшие позже
-- получают "__car" со снимком элементов (у них — сразу).
-- Поля — bp.known.car. Прочность +0x934 и состояние +0x938 (10 — остов) — общие для всей техники: Explode вертолёта,
-- самолёта, катера, танка, ЗРК, ЗСУ так же ставят прочность −1 и зовут vfunc +0xE0 (остов) — синхронизируются у всех
-- классов. Пожар (door_state & burning_bit, fire_time) и колёса — только у машины (t_car, 'ecar').
local K = require("bp.known")
local M = {}

M.PERIOD = 0.1           -- с: как часто синхронизатор сверяет состояние своей копии
M.HP_STEP = 0.002        -- изменение прочности меньше — не слать / не править
M.FIRE_STEP = 1.0        -- с: расхождение времени горения больше — поправить
M.DEAD_GRACE = 2.0       -- с: своя копия должна взорваться сама (тот же таймер), иначе — взорвать
-- Добить копию так же, как игра (t_car::Explode 0x620321AB): уничтожает, только если прочность УЖЕ ≤ 0 и 5-й аргумент
-- (флаг) ≠ 0 — тогда +0x934 = -1 и vfunc +0xE0(0) (остов); иначе — только урон, а сущность взрыва создаётся при
-- каждом вызове (повтор = бесконечные взрывы). Поэтому: прочность KILL_HP (< 0), взрыв силы KILL_POWER (почти без
-- толчка) с флагом 1 — один раз; не стала остовом — vfunc +0xE0 напрямую.
M.KILL_POWER = 1
M.KILL_HP = -0.01
M.DEAD_VFUNC = 0xE0

local C = K.car
local next_t = 0

local function now_game()
    local a = bp.vital.data.DrawFrameTime
    return a and mem.read(a, "f32") or 0
end

local function is_car(p) return bp.entity.is(p, "ecar") end
local function read(car)
    local hp = mem.read(car + C.durability, "f32") or 1
    local dead = (mem.read(car + C.state, "i32") or 0) == C.dead
    if not is_car(car) then return hp, nil, dead, 0 end
    local burning = (mem.read(car + C.door_state, "u32") or 0) & C.burning_bit ~= 0
    local fire = burning and math.max(0, now_game() - (mem.read(car + C.fire_time, "f32") or 0)) or nil
    local wheels = ((mem.read(car + C.door_state, "u32") or 0) // C.wheel_bit) & 0xF
    return hp, fire, dead, wheels
end

-- замок машины трафика (флаг юнита 0x40 «игроку можно садиться»): у синхронизатора его снимает игра (водитель убит,
-- вышел) — остальные повторяют; у машин сервера (createVehicle) замка нет — они всегда открыты
local function is_traffic(el) return el.data and el.data.__traffic end
local function open_of(car) return (mem.read(car + K.car.unit_flags, "u32") or 0) & K.flags.car_usable ~= 0 end

-- синхронизатор: своя копия -> "__car"
local function publish(el, car)
    local hp, fire, dead, wheels = read(car)
    local open = is_traffic(el) and open_of(car) or nil
    local p = el.car_pub
    if p and math.abs(p.hp - hp) < M.HP_STEP and (p.fire ~= nil) == (fire ~= nil)
        and (not fire or math.abs((p.fire or 0) + (os.clock() - p.t) - fire) < M.FIRE_STEP) and p.dead == dead
        and p.wheels == wheels and p.rest == (el.wreck_rest or false) and p.open == open then
        return
    end
    el.car_pub = { hp = hp, fire = fire, dead = dead, wheels = wheels, rest = el.wreck_rest or false, open = open,
                   t = os.clock() }
    bp.mpelem.set_data(el, "__car", { hp = math.floor(hp * 1000 + 0.5) / 1000, fire = fire, dead = dead or nil,
                                      wheels = wheels ~= 0 and wheels or nil, rest = el.wreck_rest or nil, open = open })
    if open ~= nil and p and p.open ~= open then
        log.info(("[mpcar] машина трафика #%d %s — всем"):format(el.id, open and "открыта" or "заперта"))
    end
    if p and wheels ~= p.wheels then log.info(("[mpcar] машина #%d: пробиты колёса %s — всем"):format(el.id, M.wheels_str(wheels))) end
    if dead and not (p and p.dead) then log.info(("[mpcar] машина #%d уничтожена — всем"):format(el.id)) end
end

-- остальные: "__car" -> своя копия
local function apply(el, car, st)
    local hp, fire, dead = read(car)
    if is_traffic(el) and bp.entity.is(car, "ecar") then
        local want = st.open == true
        if open_of(car) ~= want then
            if want then pcall(bp.car.unlock, car) else pcall(bp.car.lock, car) end
        end
    end
    if st.dead then
        if dead or el.car_killed then return end
        el.car_kill_t = el.car_kill_t or os.clock()
        if os.clock() - el.car_kill_t < M.DEAD_GRACE then return end
        el.car_killed = true                           -- один раз: повтор — новые взрывы
        -- добить без полёта: прочность почти 0, взрыв обычной силы (остов, огонь, звук — игры), затем тело — назад
        -- в прежнее положение и без скоростей: где лежит остов, решает синхронизатор (VSYNC до "rest")
        local x, y, z = mem.read(car + 0x20, "f32"), mem.read(car + 0x24, "f32"), mem.read(car + 0x28, "f32")
        local rb = mem.read(car + K.entity.rigid, "ptr")
        local pos = rb and mem.read(rb + 0xFC, "f32", 3)
        local quat = rb and mem.read(rb + 0x108, "f32", 4)
        mem.write(car + C.durability, "f32", M.KILL_HP)
        pcall(carshot.explode, car, x, y, z, M.KILL_POWER, 0, 0, 1)
        if (mem.read(car + C.state, "i32") or 0) ~= C.dead then
            local vf = mem.read(mem.read(car, "ptr") + M.DEAD_VFUNC, "ptr")
            mem.write(car + C.durability, "f32", -1)
            if vf then pcall(native.fn(vf, "thiscall", "pi>v"), car, 0) end
        end
        if rb and pos and quat then
            mem.write(rb + 0xFC, "f32", pos[1], pos[2], pos[3])
            mem.write(rb + 0x108, "f32", quat[1], quat[2], quat[3], quat[4])
            mem.write(rb + 0x118, "f32", 0, 0, 0)
            mem.write(rb + 0x124, "f32", 0, 0, 0)
            pcall(bp.vital.t_rigidbody.UpdateDependentVars, rb)
        end
        log.info(("[mpcar] машина #%d уничтожена у синхронизатора — взрываю свою копию (без толчка): %s"):format(el.id,
            (mem.read(car + C.state, "i32") or 0) == C.dead and "остов" or "НЕ стала остовом"))
        return
    end
    if dead then return end                            -- у себя уже взорвана — назад не оживить
    if not is_car(car) then                            -- вертолёт, катер, танк…: только прочность
        if math.abs((st.hp or 1) - hp) >= M.HP_STEP then mem.write(car + C.durability, "f32", st.hp or 1) end
        return
    end
    -- колёса: пробитые у синхронизатора, а у себя целые — пробить (бит + родная физика прокола vfunc +0x130)
    local want = math.tointeger(st.wheels) or 0
    local _, _, _, have = read(car)
    local add = want & ~have
    if add ~= 0 then
        local f = mem.read(car + C.door_state, "u32") or 0
        mem.write(car + C.door_state, "u32", f | (add * C.wheel_bit))
        local vf = mem.read(mem.read(car, "ptr") + C.wheel_vfunc, "ptr")
        if vf then pcall(native.fn(vf, "thiscall", "p>v"), car) end
        log.info(("[mpcar] машина #%d: пробиты колёса %s (как у синхронизатора)"):format(el.id, M.wheels_str(want)))
    end
    if math.abs((st.hp or 1) - hp) >= M.HP_STEP then mem.write(car + C.durability, "f32", st.hp or 1) end
    local flags = mem.read(car + C.door_state, "u32") or 0
    if st.fire then
        if not fire or math.abs(fire - st.fire) > M.FIRE_STEP then
            mem.write(car + C.fire_time, "f32", now_game() - st.fire)
            mem.write(car + C.door_state, "u32", flags | C.burning_bit)
            if not fire then log.info(("[mpcar] машина #%d горит (как у синхронизатора)"):format(el.id)) end
        end
    elseif fire then                                   -- у синхронизатора не горит — потушить свою копию
        mem.write(car + C.door_state, "u32", flags & ~C.burning_bit)
        mem.write(car + C.fire_time, "f32", 0)
    end
end

events.on("frame", function()
    if not bp.mp or bp.mp.state() ~= "online" or not bp.mpelem then return end
    local t = os.clock()
    if t < next_t then return end
    next_t = t + M.PERIOD
    for el in bp.mpelem.each("vehicle") do
        local car = el.ent
        if car and bp.entity.valid(car) and bp.vehicle.is_vehicle(car) then
            local ok, err
            if el.syncing then ok, err = pcall(publish, el, car)
            elseif type(el.data.__car) == "table" then ok, err = pcall(apply, el, car, el.data.__car) end
            if ok == false then log.error("[mpcar] " .. tostring(err)) end
        end
    end
end)

-- колёса строкой: маска 0b0101 -> "1, 3"
function M.wheels_str(mask)
    local t = {}
    for i = 1, 4 do if mask & (1 << (i - 1)) ~= 0 then t[#t + 1] = tostring(i) end end
    return #t > 0 and table.concat(t, ", ") or "нет"
end

-- состояние машины-элемента: hp, горит ли (секунд), уничтожена, маска пробитых колёс
function M.state(el)
    if not el or not el.ent or not bp.vehicle.is_vehicle(el.ent) then return nil end
    return read(el.ent)
end

console.register("MPCAR", function()
    local out = {}
    for el in bp.mpelem.each("vehicle") do
        if el.ent and bp.vehicle.is_vehicle(el.ent) then
            local hp, fire, dead, wheels = read(el.ent)
            out[#out + 1] = ("#%d %s прочность %.2f%s%s, колёса пробиты: %s"):format(el.id, el.syncing and "(веду)" or "",
                hp, fire and (", горит %.0f с"):format(fire) or "", dead and ", уничтожена" or "", M.wheels_str(wheels))
        end
    end
    return #out > 0 and table.concat(out, "; ") or "машин сервера нет"
end)

return M
