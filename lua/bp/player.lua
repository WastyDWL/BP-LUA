-- Помощники для локального игрока (t_player). Сверено с кодом game.dll из Steam-сборки (md5 ef4521e0...),
-- подробности и адреса в docs/reverse-notes.md.
--
-- player.ptr() находит игрока так же, как сама игра: sv_ent[clGetFocus(10)] с проверкой типа 'play'.
-- Пока уровень не загружен, возвращает nil.
--
-- Здоровье: 6 частей тела, у каждой полное здоровье 1.0 (так ставит возрождение и лечит ADDHEALTH).
-- hp_total не хранится, а вычисляется в t_player::RecalcGeneralHealth:
--     hp_total = 0.9 * min(часть5, часть6) + 0.1 * max(0, min(части 1..4))
-- поэтому писать надо в части тела и затем вызывать recalc(), иначе игра перезапишет hp_total.
local P = {}

P.OFFSETS = {
    type     = 0x8,       -- u32 FourCC, 'play' у игрока
    id       = 0x14,      -- i16 номер сущности (индекс в sv_ent)
    state    = 0x938,     -- i32, 10 = мёртв (так проверяют KILL и внутренний поиск игрока)
    body     = 0x10104,   -- 6 × f32 подряд
    money    = 0x1014C,   -- i32 (gameChangeAmountOfMoney, стартовые суммы 500/1000/2750/4000)
    hp_total = 0x1A094,   -- f32, вычисляемое
    exp      = 0x1A208,   -- 29 × f32, опыт характеристик hp* (индекс 0..28)
    aim_target = 0x1A2E4, -- i16 на кого наведён прицел (индекс sv_ent; по нему игра пишет подпись под прицелом)
    body_max = 0x1A314,   -- f32 полное здоровье части тела: игра шлёт интерфейсу body[i] / body_max (0x8003)
}
P.MAX_PART_HP = 1.0
P.STATE_DEAD  = 10
-- Порядок частей тела (подтверждён рисованием фигурки HUD, Xenus+0x171B0: куски 10×48 — ноги, 6×38 — руки,
-- 19×29 — торс, 11×16 — голова; 0x8003 кладёт body[6], [3], [4], [5], [2], [1] в байты 0x59DE37B3…B8).
P.BODY = { "leg1", "leg2", "hand1", "hand2", "torso", "head" }
P.BODY_RU = { leg1 = "Нога", leg2 = "Нога", hand1 = "Рука", hand2 = "Рука", torso = "Торс", head = "Голова" }

function P.ptr() return player.ptr() end

local function need()
    local p = player.ptr()
    if not p then error("bp.player: игрок не найден (уровень не загружен?)", 3) end
    return p
end

function P.id() return mem.read(need() + P.OFFSETS.id, "i16") end
function P.alive()
    local p = player.ptr()
    return p ~= nil and mem.read(p + P.OFFSETS.state, "i32") ~= P.STATE_DEAD
end

function P.money() return mem.read(need() + P.OFFSETS.money, "i32") end
function P.set_money(v) mem.write(need() + P.OFFSETS.money, "i32", math.tointeger(v) or math.floor(v)) end
function P.add_money(d) P.set_money(P.money() + d) end

function P.recalc() bp.game.t_player.RecalcGeneralHealth(need()) end
function P.hp_total() return mem.read(need() + P.OFFSETS.hp_total, "f32") end
function P.body_hp() return mem.read(need() + P.OFFSETS.body, "f32", 6) end   -- таблица из 6 чисел
function P.set_body_hp(i, v)
    assert(i >= 1 and i <= 6, "индекс части тела 1..6")
    mem.write(need() + P.OFFSETS.body + (i - 1) * 4, "f32", v)
    P.recalc()
end
-- Лечение как у консольной команды ADDHEALTH: hp += (1.0 - max(hp, 0)) * k, по умолчанию k = 0.5
function P.heal(k)
    k = k or 0.5
    local p = need()
    for i = 0, 5 do
        local a = p + P.OFFSETS.body + i * 4
        local hp = math.max(mem.read(a, "f32"), 0.0)
        mem.write(a, "f32", hp + (P.MAX_PART_HP - hp) * k)
    end
    P.recalc()
end
function P.full_heal() P.heal(1.0) end

-- Опыт характеристик: таблица из 29 чисел (индекс Lua 1..29 = индекс игры 0..28). Менять лучше функциями
-- самой игры bp.game.hpAddExperience(i, d) / hpSetExperience(i, v) (у hpAddExperience внутри есть своя логика).
function P.experience() return mem.read(need() + P.OFFSETS.exp, "f32", 29) end

function P.armor() return bp.game.t_player.GetArmor(need()) end
-- SID оружия в руках: t_player::SelectWeapon(short SID) пишет его в +0x1A134 (0 — ничего не выбрано).
-- Имя — bp.entity.sid_name(sid), иконка — hud.item_model(sid), патроны — hud.ammo().
function P.weapon_sid() return mem.read(need() + bp.known.player.weapon_item, "i32") end
function P.set_armor(v) bp.game.t_player.SetArmor(need(), v) end

-- Строки вкладки «Параметры» игры (game.dll!hpGetParamInfo): { {name, value, kind, index} | {sep = true}, … }
-- kind: "number" (уровень, опыт, деньги), "bar" (навыки, зависимости: 0..100, полоса √v/10 — как у игры),
-- "relation" (отношения: −100..100 от центра), "flag" (умеет / не умеет). Группы родного окна разделены после
-- строк 2, 12, 19, 22 (Xenus+0x404B4) — между ними {sep = true}.
local KINDS = { [0] = "number", [1] = "relation", [2] = "bar", [3] = "flag" }
local SEP_AFTER = { [2] = true, [12] = true, [19] = true, [22] = true }
local st_buf
function P.stats()
    st_buf = st_buf or mem.alloc(1024)
    local out = {}
    local last_sep = true
    for i = 0, (bp.game.hpGetCount() or 29) - 1 do
        mem.write(st_buf, "u8", 0)
        mem.write(st_buf + 512, "f32", 0)
        mem.write(st_buf + 520, "i32", 0)
        bp.game.hpGetParamInfo(i, st_buf, st_buf + 512, st_buf + 520)
        local raw = mem.read_string(st_buf, 500)
        if raw == "" then
            if not last_sep then out[#out + 1] = { sep = true }; last_sep = true end
        else
            local text = console.decode(raw)
            local name, label = text:match("^(.-)%s*[	|]%s*(.+)$")
            out[#out + 1] = { index = i, name = name or text, label = label, raw = raw,
                              value = mem.read(st_buf + 512, "f32"), kind = KINDS[mem.read(st_buf + 520, "i32") & 0xFF] or "number" }
            last_sep = false
            if SEP_AFTER[i] then out[#out + 1] = { sep = true }; last_sep = true end
        end
    end
    return out
end

-- На кого наведён прицел: указатель на сущность или nil
function P.aim_target()
    local p = player.ptr()
    if not p then return nil end
    local id = mem.read(p + P.OFFSETS.aim_target, "i16")
    if id <= 0 then return nil end
    return require("bp.entity").get(id)
end

-- Подпись под прицелом игры: на кого он наведён — { text, r, g, b, a } (цвет как у игры: фракция NPC красная/зелёная
-- по отношению) или nil. Работает и когда родной прицел спрятан (объекты HUD скрыты, а данные игра обновляет).
function P.aim_label()
    local exe = module.base("Xenus.exe")
    if not exe then return nil end
    local H = bp.known.hud
    if mem.read(exe + H.aim_shown, "u8") == 0 then return nil end
    local s = mem.read_string(exe + H.aim_text, 255)
    if s == "" then return nil end
    local c = mem.read(exe + H.aim_color, "u32")
    local text = console.decode(s)
    -- игра знает имена только фракций 1..7 (строки 0x31+N), прочим пишет «Неизвестный» (0xB7): свои фракции модов
    -- (полиция — 8 и т. п., K.sides с custom) подписываем их именем, цвет оставляем игры (враг/не враг)
    local t = P.aim_target()
    if t then
        local ok, side = pcall(require("bp.side").of, t)
        local sd = ok and side and bp.known.sides[side]
        if sd and sd.custom then text = sd.id == "grudge" and "Враг" or sd.ru end   -- обида — один NPC, не фракция
    end
    return { text = text, r = ((c >> 16) & 255) / 255, g = ((c >> 8) & 255) / 255, b = (c & 255) / 255,
             a = ((c >> 24) & 255) / 255 }
end

-- Здоровье частей тела долями 0..1 (как фигурка HUD игры): { leg1, leg2, hand1, hand2, torso, head }
function P.body_parts()
    local p = need()
    local max = mem.read(p + P.OFFSETS.body_max, "f32")
    if not (max > 0) then max = P.MAX_PART_HP end
    local b = P.body_hp()
    local out = {}
    for i, name in ipairs(P.BODY) do out[name] = math.max(0, math.min(1, (b[i] or 0) / max)) end
    return out
end

-- Опыт навыков (вкладка «Параметры»): game.dll hpGetExperience / hpSetExperience(номер, значение) — массив f32
-- игрока +0x1A208. У навыков вроде «Опыт работы руками» (9) вкладка показывает это значение как есть (0..100).
P.SKILL = { strength = 3, pistol = 4, automatic = 5, sniper = 6, melee = 7, ancient = 8, handy = 9, trade = 11, build = 12 }
function P.skill(i) return bp.game.hpGetExperience(type(i) == "string" and P.SKILL[i] or i) end
function P.add_skill(i, d, max)
    i = type(i) == "string" and P.SKILL[i] or i
    local v = math.min(max or 100, math.max(0, P.skill(i) + d))
    bp.game.hpSetExperience(i, v)
    return v
end

return P
