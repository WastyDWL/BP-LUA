-- Машины (t_car, тип 'ecar'): замок, ключ, водитель, двери.
--
-- Как игра решает, пустить ли в машину (game.dll!t_car::UseCommand, разобрано по коду):
--   1. Key SID (t_car+0xB40) ≠ 0 и у того, кто садится, нет этого предмета (vital.dll!stInventoryItemCount)
--      → сообщение «нужен ключ <имя>» и отказ.
--   2. Игрок садится (cmd 2): если водитель есть и мёртв — машина становится свободной (флаги 0xC0 в +0x930);
--      иначе без флага 0x40 («машину можно брать») — сообщение и отказ.
-- Флаг 0x40 ставят миссии (missionSMIDLoaded), смерть водителя, выстрел/взрыв. Машины на карте без него
-- и есть «запертые». bp.car.unlock() снимает оба замка — дальше игра сама пускает в машину.
--
-- Событие ядра "car_use" (хук t_car::UseCommand) приходит до проверок игры:
--   events.on("car_use", function(ev)  -- ev.car, ev.car_id, ev.seat, ev.user, ev.by_player, ev.cmd, ev.key_sid
--       if ev.by_player and ev.cmd == bp.known.use_cmd.get_in and bp.car.locked(ev.car) then
--           ev.cancel = true          -- игра не выполнит команду и не напишет «заперто»
--       end
--   end)
local K = require("bp.known")
local E = require("bp.entity")
local F = K.car
local C = {}

function C.is_car(p) return E.is(p, "ecar") end
function C.each() return E.each("ecar") end
function C.list()
    local out = {}
    for _, p in E.each("ecar") do out[#out + 1] = p end
    return out
end

-- Ближайшая к игроку целая машина (max — радиус в единицах мира, по умолчанию без ограничения)
function C.nearest(max)
    local pl = player.ptr()
    if not pl then return nil end
    return E.nearest("ecar", pl, max, function(p) return not E.dead(p) end)
end

-- ключ
function C.key_sid(p) return mem.read(p + F.key_sid, "i16") end
function C.set_key_sid(p, sid) mem.write(p + F.key_sid, "i16", sid) end

function C.key_name(p)
    local sid = C.key_sid(p)
    if sid == 0 then return nil end
    return E.sid_name(sid) or ("#" .. sid)
end

-- Есть ли у сущности who (индекс, по умолчанию игрок) ключ от машины
function C.has_key(p, who)
    local sid = C.key_sid(p)
    if sid == 0 then return true end
    who = who or (player.ptr() and E.id(player.ptr()))
    if not who then return false end
    return bp.vital.stInventoryItemCount(who, sid) ~= 0
end

-- Чья машина: номер фракции (bp.known.sides: 1 официалы … 7 мирные жители; 0 и прочие — ничья/неизвестные).
-- Это поле юнита +0xAFC, в редакторе уровней — 'Car&Driver Side'.
function C.owner_side(p) return require("bp.side").of(p) end

-- флаги
function C.flags(p) return mem.read(p + F.unit_flags, "u32") end
function C.usable(p) return C.flags(p) & K.flags.car_usable ~= 0 end

-- водитель (sv_ent[+0xC60]): указатель на юнита или nil
function C.driver(p)
    local id = mem.read(p + F.driver, "i16")
    if id <= 0 then return nil end
    local d = E.get(id)
    if d == nil or d == p or not E.is_unit(d) or E.is(d, "ecar") then return nil end
    return d
end
-- живой водитель-NPC (не игрок)
function C.npc_driver(p)
    local d = C.driver(p)
    if d and not E.dead(d) and not E.is(d, "play") then return d end
    return nil
end

-- ИИ машины
function C.state(p) return mem.read(p + K.entity.state, "i32") end
function C.speed(p)
    local rb = mem.read(p + F.rigid, "ptr")
    if not rb then return 0 end
    local v = mem.read(rb + 0x1BC, "f32", 3)
    return math.sqrt(v[1] * v[1] + v[2] * v[2] + v[3] * v[3])
end
-- скорость машины вектором, см/с (физика машины: твёрдое тело +0x1BC); нет тела — 0, 0, 0
function C.velocity(p)
    local rb = mem.read(p + F.rigid, "ptr")
    if not rb then return 0, 0, 0 end
    local v = mem.read(rb + 0x1BC, "f32", 3)
    return v[1], v[2], v[3]
end
-- Остановиться и высадить водителя (как делает игра для киллеров): машина тормозит, водитель выходит сам
function C.stop_and_exit(p) E.set_state(p, K.car_state.stop_and_go_out) end
-- Тревога, как от выстрела по машине: в патруле водитель едет дальше быстрее и петляет
function C.alarm(p)
    if C.state(p) == K.car_state.patrol then
        local x, y, z = E.pos(p)
        E.signal(p, K.signal.shot, E.vec(x, y, z))
    else
        mem.write(p + F.alarm, "i32", 1)
    end
end

-- Почему игрок не может сесть (повторяет проверки t_car::UseCommand): nil — может; "key" — нужен ключ;
-- "occupied" — за рулём живой NPC; "locked" — нет флага «можно брать»; "wrecked" — машина уничтожена.
-- живой NPC внутри (водитель или пассажир: «сидит в технике» и номер техники — эта машина)
function C.occupied(p)
    if C.npc_driver(p) then return true end
    local id = E.id(p)
    for _, t in ipairs(E.HUMANS) do
        for _, u in E.each(t) do
            if not E.dead(u) and E.in_vehicle(u) and mem.read(u + K.entity.car_id, "i16") == id then return true end
        end
    end
    return false
end

function C.lock_reason(p, who)
    if E.dead(p) then return "wrecked" end
    local d = C.driver(p)
    -- люди внутри — раньше ключа: это угон (мод carjack), а не взлом пустой запертой машины
    if not (d and E.dead(d)) and C.occupied(p) then return "occupied" end
    if not C.has_key(p, who) then return "key" end
    if d and E.dead(d) then return nil end          -- водитель убит: игра сама делает машину свободной
    if not C.usable(p) then return "locked" end
    return nil
end
function C.locked(p, who)
    local r = C.lock_reason(p, who)
    return r == "key" or r == "locked"
end

-- Снять замок: ключ больше не нужен, машину можно брать. Игра сохраняет поля машины в сейв.
function C.unlock(p)
    C.set_key_sid(p, 0)
    mem.write(p + F.unit_flags, "u32", C.flags(p) | K.flags.car_usable)
end
-- Запереть обратно (key_sid — какой ключ требовать, по умолчанию не требовать)
function C.lock(p, key_sid)
    if key_sid then C.set_key_sid(p, key_sid) end
    mem.write(p + F.unit_flags, "u32", C.flags(p) & ~K.flags.car_usable)
end

-- Анимация двери: door 0 — водительская, 1 — пассажирская; open true/false
function C.door(p, door, open)
    bp.game.t_car.svPlayDoorAnime(p, door or 0, open == false and 0 or 1)
end
function C.open_doors(p) C.door(p, 0, true); C.door(p, 1, true) end

-- Посадить игрока (как если бы он нажал «использовать»). Проходит через событие car_use.
function C.get_in(p)
    local pl = player.ptr()
    if not pl then return false end
    bp.game.t_car.UseCommand(p, 1, E.id(pl), K.use_cmd.get_in, 0)    -- (место, кто, команда, 0)
    return true
end

-- ---------------------------------------------------------------- продажа торговцу автомобилями
-- Торговец сам выбирает, какую машину купить (см. bp.known.dealer). Машину, помеченную set_sellable(p, false),
-- он не увидит: на время его поиска (событие ядра "dealer_scan_begin") у неё снимается флаг 0x40 и сразу
-- возвращается ("dealer_scan_end"). Пометка живёт до перезагрузки скриптов — сохранять её между сеансами
-- должен мод (см. examples/lockpick).
--
-- События для модов: "car_dealer" {car = машина, которую купит торговец, или nil, hidden = {спрятанные машины
-- в радиусе торговца}} — после каждого поиска.
local unsellable = {}        -- [указатель t_car] = true
local stripped = {}

function C.set_sellable(p, on)
    if on == false then unsellable[p] = true else unsellable[p] = nil end
end
function C.sellable(p) return not unsellable[p] end
function C.unsellable_list()
    local out = {}
    for p in pairs(unsellable) do out[#out + 1] = p end
    return out
end
-- Какую машину сейчас купил бы торговец (индекс последнего поиска, 0 — никакую)
C.dealer_offer = 0

events.on("dealer_scan_begin", function()
    stripped = {}
    for p in pairs(unsellable) do
        local ok, car = pcall(C.is_car, p)          -- машину могли удалить: указатель проверяем безопасно
        if ok and car and C.usable(p) then
            mem.write(p + F.unit_flags, "u32", C.flags(p) & ~K.flags.car_usable)
            stripped[#stripped + 1] = p
        elseif not (ok and car) then
            unsellable[p] = nil                    -- машины уже нет (продана, удалена)
        end
    end
end)

events.on("dealer_scan_end", function(ev)
    local hidden = {}
    local pl = player.ptr()
    for _, p in ipairs(stripped) do
        mem.write(p + F.unit_flags, "u32", C.flags(p) | K.flags.car_usable)
        if pl and E.distance(pl, p) <= K.dealer.radius then hidden[#hidden + 1] = p end
    end
    stripped = {}
    C.dealer_offer = ev.car_id or 0
    events.emit("car_dealer", { car = ev.car_id ~= 0 and E.get(ev.car_id) or nil, hidden = hidden })
end)

return C
