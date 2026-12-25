-- Фракции и отношения игрока к ним (game.dll!side*). Отношение в «единицах», как его показывает игра:
-- ранг × 100, от -100 (враги) до 100 (друзья).
--
--   bp.side.rank(1)              -- отношение официалов к игроку, например 12
--   bp.side.add(7, -3)           -- мирные жители: −3 ровно (с учётом деления пополам внутри игры)
--   bp.side.of(unit_ptr)         -- фракция юнита (машины, NPC): 1..7, 0 — нет, 9 — игрок
--   bp.side.name(4)              -- "Бандиты"
local K = require("bp.known")
local S = { PLAYER = K.side_player, list = K.sides }

local function game_ok_ts() return module.base("game.dll") == K.passers.game_base end
local function valid(side) return type(side) == "number" and side >= 0 and side < K.side_count end

-- Известная фракция (1..7: официалы … мирные жители)
function S.known(side) return K.sides[side] ~= nil end
function S.name(side, lang)
    local s = K.sides[side]
    if not s then return "#" .. tostring(side) end
    return s[lang or "ru"] or s.ru
end
-- id ("officials"...) -> номер
function S.find(id)
    for n, s in pairs(K.sides) do if s.id == id then return n end end
end

-- Фракция юнита по указателю (байт +0xAFC; у игрока GetUnitSide даёт 9)
function S.of(p)
    if not p then return nil end
    if mem.read(p + 8, "u32") == K.types.play then return K.side_player end
    if mem.read(p + 0x38, "u32") & K.flags.entity_unit == 0 then return 0 end
    return mem.read(p + K.entity.side, "u8")
end

function S.raw(side) assert(valid(side), "bp.side: номер фракции 0..15"); return bp.game.sideGetRank(side) end
function S.rank(side) return S.raw(side) / K.rank_unit end

function S.set(side, units)
    assert(valid(side), "bp.side: номер фракции 0..15")
    bp.game.sideSetRank(side, math.max(-1, math.min(1, units * K.rank_unit)))
end

-- Изменить отношение ровно на units единиц, через sideAddRank (игра покажет значок изменения отношений).
-- sideAddRank делит изменение пополам, если оно того же знака, что и текущий ранг, — компенсируем.
-- quiet = true — без значка (через sideSetRank).
function S.add(side, units, quiet)
    assert(valid(side), "bp.side: номер фракции 0..15")
    if units == 0 then return S.rank(side) end
    if quiet then S.set(side, S.rank(side) + units); return S.rank(side) end
    local d = units * K.rank_unit
    local old = S.raw(side)
    if (old > 0 and d > 0) or (old < 0 and d < 0) then d = d * 2 end
    bp.game.sideAddRank(side, d)
    return S.rank(side)
end

-- Сделать юнита (и его фракцию в его локации) враждебным игроку — как игра делает, когда игрок стреляет
-- рядом с NPC. У NPC ('enpc') зовётся сама реакция игры на выстрел: t_npc::ParseSound(игрок, 2) — у мирных
-- (фракция 7) это SetEnemyInfo, «враг в локации», тревога и передача боевому ИИ (t_mhitman::ParseSound).
-- Затем то же вручную (для остальных фракций и типов): SetEnemyInfo(игрок), mapSetLocationAuthorize(фракция,
-- 9, локация, 3), тревога +0x6488 = 2 с очисткой программы ИИ. level — 3 (враг, по умолчанию) или 2.
--
-- S.provoke(unit, "personal") — только этот юнит: как будто Сол его ранил (+0xAFE/+0xB00), враг в его таблице,
-- тревога. Ни локация, ни фракция не меняются — остальные NPC Сола врагом не считают.
S.SOUND_SHOT = 2      -- тип звука «выстрел» для ParseSound (2 и 6 — выстрелы)
function S.provoke(unit, level)
    local E = require("bp.entity")
    local pl = player.ptr()
    if not pl or not E.valid(unit) or E.dead(unit) then return false end
    local side = S.of(unit)
    if level == "personal" then
        S.grudge(unit)
        return true, side, 0
    end
    if E.is(unit, "enpc") then
        local ok, err = pcall(bp.game.t_npc.ParseSound, unit, E.id(pl), S.SOUND_SHOT)
        if not ok then log.warn("bp.side.provoke: ParseSound: " .. tostring(err)) end
    end
    pcall(E.set_enemy, unit, pl)
    local loc = mem.read(unit + K.entity.location, "i16")
    if loc == 0 then                                -- не прописан: локация по точке, как в t_car::shot
        local smid
        loc, smid = E.location_at(E.pos(unit))
        if loc == 0 then loc = -smid end
    end
    if side and side ~= 0 and side ~= S.PLAYER then
        bp.game.mapSetLocationAuthorize(side, S.PLAYER, loc, level or K.authorize.hostile)
    end
    if mem.read(unit + 8, "u32") ~= K.types.ecar and mem.read(unit + K.entity.alert, "u8") ~= 2 then
        bp.game.t_walkunit.prgClear(unit, 0)
        mem.write(unit + K.entity.alert, "u8", 2)
    end
    return true, side, loc
end

-- «Разрешение» фракции в локации к стороне toward (по умолчанию игрок): 3 враг, 2 настороже
function S.authorize(side, loc, toward) return bp.game.mapGetLocationAuthorize__iii(side, toward or S.PLAYER, loc) end
function S.set_authorize(side, loc, level, toward)
    bp.game.mapSetLocationAuthorize(side, toward or S.PLAYER, loc, level)
end

-- ---------------------------------------------------------------- личная обида
-- Юнит лично враждебен игроку: переводится во фракцию K.side_grudge (ранг −1 — боевой ИИ игры видит в игроке
-- врага), запоминает игрока врагом, тревога. Его прежняя фракция не меняется — остальные NPC игрока не трогают.
-- S.forgive(unit) возвращает фракцию. Сами по себе обиды не проходят — это решает мод (см. examples/police).
local grudges = {}       -- [юнит] = { side = прежняя фракция, t = время }
local grudge_ready = false
local function ensure_grudge_side()
    if grudge_ready then return end
    grudge_ready = true
    bp.game.sideSetRank(K.side_grudge, -1.0)
end
function S.grudge(unit)
    local E = require("bp.entity")
    local pl = player.ptr()
    if not pl or not E.valid(unit) or E.dead(unit) then return false end
    ensure_grudge_side()
    local cur = mem.read(unit + K.entity.side, "u8")
    if not grudges[unit] then grudges[unit] = { side = cur, t = os.time() } end
    grudges[unit].t = os.time()
    require("bp.entity").set_side(unit, K.side_grudge)
    mem.write(unit + K.entity.hit_by, "i16", E.id(pl))
    mem.write(unit + K.entity.last_hit, "u8", S.PLAYER)
    pcall(E.set_enemy, unit, pl)
    if mem.read(unit + 8, "u32") ~= K.types.ecar then
        bp.game.t_walkunit.prgClear(unit, 0)
        mem.write(unit + K.entity.alert, "u8", 2)
    end
    return true
end
function S.grudged(unit) return grudges[unit] ~= nil end
function S.grudge_list()
    local E = require("bp.entity")
    for u in pairs(grudges) do if not E.valid(u) then grudges[u] = nil end end   -- удалённые из мира
    return grudges
end
function S.forgive(unit)
    local g = grudges[unit]
    if not g then return false end
    grudges[unit] = nil
    if not require("bp.entity").valid(unit) then return false end   -- уже удалён: возвращать некому
    local ok = pcall(function()
        require("bp.entity").set_side(unit, g.side)
        mem.write(unit + K.entity.last_hit, "u8", 0)
        require("bp.npc").calm(unit)
    end)
    return ok
end

-- Враждебна ли фракция side стороне other (по списку фракции, как решает ИИ): sideIsEnemyTo
function S.is_enemy(side, other) return bp.game.sideIsEnemyTo(side, other or S.PLAYER) ~= 0 end

-- ---------------------------------------------------------------- вражда фракций между собой (t_teamside)
-- Боевой ИИ решает «враг ли» по списку врагов фракции (sideIsEnemyTo ищет b в списке a). make_enemies(a, b) дописывает
-- фракции друг другу во враги, unmake_enemies — убирает то, что дописали мы (родную вражду не трогает).
-- sideUpdatePlayer правит только сторону игрока (9), наши записи не стирает.
local TS = K.teamside
local added = {}              -- ["a:b"] = true — мы дописали b во враги a
local function ts(side) return TS.base + side * TS.size end
local function list_has(side, other)
    local n = mem.read(ts(side) + TS.enemy_count, "i32")
    for i = 0, math.min(n, 16) - 1 do if mem.read(ts(side) + TS.enemies + i * 4, "i32") == other then return true end end
    return false
end
local function list_add(side, other)
    if list_has(side, other) then return false end
    local n = mem.read(ts(side) + TS.enemy_count, "i32")
    if n < 0 or n >= 16 then return false end
    mem.write(ts(side) + TS.enemies + n * 4, "i32", other)
    mem.write(ts(side) + TS.enemy_count, "i32", n + 1)
    return true
end
local function list_remove(side, other)
    local base = ts(side)
    local n = mem.read(base + TS.enemy_count, "i32")
    for i = 0, math.min(n, 16) - 1 do
        if mem.read(base + TS.enemies + i * 4, "i32") == other then
            for k = i, n - 2 do mem.write(base + TS.enemies + k * 4, "i32", mem.read(base + TS.enemies + (k + 1) * 4, "i32")) end
            mem.write(base + TS.enemy_count, "i32", n - 1)
            return true
        end
    end
    return false
end
function S.make_enemies(a, b)
    assert(valid(a) and valid(b), "bp.side.make_enemies: номера фракций 0..15")
    if not game_ok_ts() then return false end
    if list_add(a, b) then added[a .. ":" .. b] = true end
    if list_add(b, a) then added[b .. ":" .. a] = true end
    return S.is_enemy(a, b) and S.is_enemy(b, a)
end
function S.unmake_enemies(a, b)
    if not game_ok_ts() then return end
    if added[a .. ":" .. b] then list_remove(a, b); added[a .. ":" .. b] = nil end
    if added[b .. ":" .. a] then list_remove(b, a); added[b .. ":" .. a] = nil end
end

-- Все известные фракции: { [номер] = единицы }
function S.all()
    local out = {}
    for n, s in pairs(K.sides) do if not s.custom then out[n] = S.rank(n) end end
    return out
end

-- ---------------------------------------------------------------- значок фракции и «кто идёт?» (K.faction_signal, K.challenge)
local FS, CH = K.faction_signal, K.challenge
local function game_ok() return module.base("game.dll") == K.passers.game_base end
local function exe(off) return (module.base("Xenus.exe") or 0x59000000) + off end

-- Что сейчас показывает значок фракции игры: { side = 1..15, level = 1..7 } или nil.
--   1 — фракция видит Сола (враждебная локация), 2 — враг заметил, сейчас спросит «кто идёт?», 3 — бой,
--   7 — отношение изменилось (подробно — S.changes()); 4..6 игра тоже умеет показывать (см. K.faction_signal).
function S.alert()
    if not module.base("Xenus.exe") then return nil end
    local level = mem.read(exe(FS.level), "i32")
    if level <= 0 then return nil end
    return { side = mem.read(exe(FS.side), "i32") + 1, level = level }
end
-- Сколько секунд ещё активно событие уровня level у фракции side (0 — нет)
function S.alert_left(side, level)
    if not game_ok() or side < 1 or side > 15 then return 0 end
    local t = mem.read(FS.timers + side * FS.stride + 4 * level, "f32")
    return math.max(0, t - mem.read(bp.vital.data.DrawFrameTime, "f32"))
end
-- Фракции, отношение которых только что изменилось (игра держит отметку 3 с): { [сторона] = 1 | -1 }
function S.changes()
    local out = {}
    if not module.base("Xenus.exe") then return out end
    for side = 1, FS.rel_sides do                  -- дальше в памяти Xenus — другие данные (сдвиг карты и т. п.)
        local v = mem.read(exe(FS.rel_sign) + side, "i8")
        if v ~= 0 then out[side] = v > 0 and 1 or -1 end
    end
    return out
end

-- «Кто идёт?»: враждебный NPC остановил Сола и ждёт ответа. nil — вопроса нет; иначе
-- { npc = индекс sv_ent, unit = указатель или nil, side = фракция, options = { {key = "f1", kind = "lie"|"bribe"|…,
--   type = число, text = реплика Сола, text_id, sid = значок (SID предмета)}, … } }.
-- Ответить: S.answer(1) (то же, что F1 в игре), промолчать — S.answer(nil) (auCancel: NPC станет врагом).
local text_cache = {}
local text_buf
local function res_text(id)
    if text_cache[id] == nil then
        local ok, t = pcall(function()
            text_buf = text_buf or mem.alloc(1024)
            mem.write(text_buf, "u8", 0)
            bp.vital.resGetString(id, text_buf, 0)
            return mem.read_string(text_buf, 1023)
        end)
        text_cache[id] = ok and t or false
    end
    return text_cache[id] or nil
end
function S.challenge()
    if not game_ok() or mem.read(CH.open, "i32") == 0 then return nil end
    local npc = mem.read(CH.npc, "i16")
    local n = mem.read(CH.count, "i32")
    local out = { npc = npc, asked_player = mem.read(CH.state, "i16") == CH.asked_player, options = {} }
    local ok, unit = pcall(require("bp.entity").get, npc)
    if ok and unit then out.unit = unit; out.side = S.of(unit) end
    for i = 0, math.min(n, 12) - 1 do
        local ty, tid = mem.read(CH.types + 4 * i, "i32"), mem.read(CH.texts + 4 * i, "i32")
        out.options[#out.options + 1] = {
            key = "f" .. (i + 1), type = ty, kind = CH.kinds[ty] or "other", text_id = tid, text = res_text(tid),
            sid = mem.read(CH.slots + CH.slot_size * i + CH.slot_sid, "u16"),
        }
    end
    return out
end
function S.answer(i)
    if i == nil then bp.game.auCancel(); return end
    bp.game.auSelect(i - 1)
end

return S
