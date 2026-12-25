-- Инвентарь (vital.dll!stInventory*). Владелец — индекс сущности (игрок: bp.player.id()).
--
--   for _, it in ipairs(bp.inventory.list(bp.player.id())) do print(it.sid, it.count, it.name, it.class) end
--   bp.inventory.remove(owner, sid, count)
--
-- Ячеек 399 (stInventoryGetCount), ячейка — {u16 SID предмета, u16 количество}. Добавление и удаление игра
-- ставит в очередь (обработается в ближайшем кадре сервера) — как это делает сама игра: (владелец, SID, число, 0).
-- Класс предмета (it.class) — по параметрам SID, которые читает код игры:
--   "ammo" — есть Bullet Kind; "upgrade" — набор улучшения (*upgrade sid); "weapon" — *Bullet SID / #Magazine / #Rate of Fire / #Range / Caliber;
--   "explosive" — гранаты, мины (SID из шаблонов редактора odefault.txt); "medkit" — health / armor; иначе "item".
local E = require("bp.entity")
local I = {}

I.EXPLOSIVE_SIDS = { [156] = true, [158] = true, [168] = true }   -- мины, гранаты, светошумовые (odefault.txt)

local function has(sid, name) return bp.vital.sidIsParamExist(sid, name) ~= 0 end

function I.class(sid)
    if I.EXPLOSIVE_SIDS[sid] then return "explosive" end
    -- у патронов параметры "Caliber;Bullet Kind", у оружия — "…;Rounds;*bullet sid;#Scope;Caliber" (resource.qrc):
    -- Caliber есть у обоих, отличает "Bullet Kind"
    if has(sid, "Bullet Kind") then return "ammo" end
    if has(sid, "*upgrade sid") then return "upgrade" end      -- набор улучшения оружия (bp.upgrade)
    if has(sid, "*Bullet SID") or has(sid, "*bullet sid") or has(sid, "#Magazine") or has(sid, "#Rate of Fire")
        or has(sid, "#Range") or has(sid, "Caliber") or has(sid, "Poison") then return "weapon" end   -- Poison — нож
    if has(sid, "Rounds") then return "ammo" end
    if has(sid, "health") or has(sid, "armor") then return "medkit" end
    return "item"
end

-- Ключи параметров SID (для отладки и своих правил)
function I.params(sid)
    local out = {}
    local n = bp.vital.sidGetParamsCount(sid)
    local buf = mem.alloc(256)
    for i = 0, math.min(n, 64) - 1 do
        mem.write(buf, "u8", 0)
        bp.vital.sidGetParamKeyName(sid, i, buf)
        out[#out + 1] = mem.read_string(buf, 255)
    end
    mem.free(buf)
    return out
end

local item_buf
function I.list(owner)
    local out = {}
    local n = bp.vital.stInventoryGetCount(owner)
    if n <= 0 then return out end
    item_buf = item_buf or mem.alloc(8)
    for slot = 0, n - 1 do
        mem.write(item_buf, "u16", 0, 0)
        bp.vital.stInventoryGetItem(owner, slot, item_buf, item_buf + 2)
        local sid, count = mem.read(item_buf, "u16"), mem.read(item_buf + 2, "u16")
        if sid ~= 0 and count ~= 0 then
            out[#out + 1] = { slot = slot, sid = sid, count = count, name = E.sid_name(sid) or ("#" .. sid),
                              kind = bp.vital.sidGetKind(sid), class = I.class(sid) }
        end
    end
    return out
end

function I.count(owner, sid) return bp.vital.stInventoryItemCount(owner, sid) end

-- Действия как в родном окне инвентаря (Xenus.exe):
--   I.use(sid)            — game.dll!gamecodeUseItem(игрок, SID): оружие берётся в руки, аптечка/еда — используется
--   I.belt()              — панель быстрого доступа 1…9: { [слот] = {slot, sid, count, name} } (asidGet/asidGetItemCount)
--   I.set_belt(слот, sid) — asidSet(слот 1..9, SID); 0 — убрать. Перестановка двух слотов — I.swap_belt(a, b),
--                           первый свободный слот — I.free_belt_slot()
--   I.mass(sid), I.weight(owner), I.max_weight(owner), I.money(owner) — масса предмета, груз, предел, деньги
--   I.ammo_of(sid)        — заряженные в оружие патроны ("*Bullet SID"); I.caliber(sid), I.bullet_kind(sid)
--   I.ammo_for(weapon)    — подходящие патроны в инвентаре (тот же калибр), I.weapons_for(ammo) — оружие под них
--   I.load_ammo(ammo)     — зарядить этот тип в оружие в руках (asidSetActive(1, …), как в родном окне)
--   I.wear(sid), I.upgrade_level(sid), I.upgrade_chance(мастер?) — износ, уровень улучшения, шанс улучшить самому
--   I.describe(sid)       — характеристики для окна: { {name = "Масса", value = "1.70"}, … } (sidGetParamDrawName/ValueStr)
local function player() return bp.player.id() end
-- Оружие игра берёт в руки через asidSetActive(0, SID) (t_player: выбор оружия, [игрок+0x1A134] = SID);
-- gamecodeUseItem — только расходники (аптечки, еда, предметы с текстом).
function I.use(sid, owner)
    if I.class(sid) == "weapon" and (owner == nil or owner == player()) then bp.game.asidSetActive(0, sid)
    else bp.game.gamecodeUseItem(owner or player(), sid) end
end

-- Убрать оружие (как клавиша 0 «Un-equip Weapon»): asidSetActive(0, 0) -> t_player::SelectWeapon(0)
function I.holster() bp.game.asidSetActive(0, 0) end
-- SID значка «убрать оружие» (менеджер 1, параметр 7 «ICON NOWEAPON»; для hud.item_model) или nil
function I.holster_icon()
    local ok, sid = pcall(bp.vital.managerGetParamValueInt, 1, 7)
    return ok and sid and sid > 0 and sid or nil
end

function I.belt()
    local out = {}
    for slot = 1, 9 do
        local sid = bp.game.asidGet(slot)
        if sid and sid > 0 then
            out[slot] = { slot = slot, sid = sid, count = bp.game.asidGetItemCount(slot), name = E.sid_name(sid) or ("#" .. sid) }
        end
    end
    return out
end
function I.belt_sid(slot) local s = bp.game.asidGet(slot); return (s and s > 0) and s or nil end
function I.set_belt(slot, sid)
    assert(slot >= 1 and slot <= 9, "bp.inventory.set_belt: слот 1..9")
    bp.game.asidSet(slot, sid or 0)
end
function I.swap_belt(a, b)
    local sa, sb = I.belt_sid(a) or 0, I.belt_sid(b) or 0
    bp.game.asidSet(a, sb); bp.game.asidSet(b, sa)
end
-- Слот панели, где стоит предмет (или nil)
-- Первый свободный слот панели 1…9 (или nil)
function I.free_belt_slot()
    for slot = 1, 9 do
        local s = bp.game.asidGet(slot)
        if not s or s <= 0 then return slot end
    end
end
function I.belt_slot_of(sid)
    for slot = 1, 9 do if bp.game.asidGet(slot) == sid then return slot end end
end

function I.mass(sid) return bp.game.gameGetMass(sid) or 0 end
function I.max_weight(owner) return bp.vital.stInventoryGetMaxWeight(owner or player()) or 0 end
function I.weight(owner)
    local w = 0
    for _, it in ipairs(I.list(owner or player())) do w = w + I.mass(it.sid) * it.count end
    return w
end
function I.money(owner) return bp.game.gamecodeGetAmountOfMoney(owner or player()) or 0 end

-- Патроны оружия: SID из параметра "*Bullet SID" (по нему игра пишет «использует патроны …») или nil
I.AMMO_KEYS = { "*Bullet SID", "*bullet sid", "Bullet SID" }
function I.ammo_of(sid)
    for _, key in ipairs(I.AMMO_KEYS) do
        if has(sid, key) then
            local v = math.floor((bp.vital.sidGetParamValueByName(sid, key) or 0) + 0.5)
            if v > 0 and E.sid_name(v) then return v end
        end
    end
end
-- Калибр (параметр "Caliber", число) у оружия и патронов; тип патронов ("Bullet Kind") — у патронов.
-- Оружию подходят все патроны того же калибра (обычные, бронебойные, экспансивные, бесшумные …).
local function num(sid, key)
    if not has(sid, key) then return nil end
    return bp.vital.sidGetParamValueByName(sid, key)
end
function I.caliber(sid) return num(sid, "Caliber") end
function I.bullet_kind(sid) return num(sid, "Bullet Kind") end
function I.is_ammo(sid) return I.class(sid) == "ammo" end
local function same(a, b) return a and b and math.abs(a - b) < 1e-4 end
-- Подходят ли патроны оружию: заряженный тип — всегда; иначе тот же калибр
function I.fits(weapon_sid, ammo_sid)
    if ammo_sid == I.ammo_of(weapon_sid) then return true end
    return same(I.caliber(weapon_sid), I.caliber(ammo_sid)) and true or false
end
-- Патроны в инвентаре, подходящие оружию: { предмет, … } (заряженный тип — первым)
function I.ammo_for(weapon_sid, owner)
    local cal, loaded = I.caliber(weapon_sid), I.ammo_of(weapon_sid)
    local out = {}
    for _, it in ipairs(I.list(owner or bp.player.id())) do
        if it.class == "ammo" and (it.sid == loaded or same(I.caliber(it.sid), cal)) then
            if it.sid == loaded then table.insert(out, 1, it) else out[#out + 1] = it end
        end
    end
    return out
end
-- Оружие владельца под эти патроны (тот же калибр): { предмет, … }
function I.weapons_for(ammo_sid, owner)
    local out = {}
    for _, it in ipairs(I.list(owner or bp.player.id())) do
        if it.class == "weapon" and I.fits(it.sid, ammo_sid) then out[#out + 1] = it end
    end
    return out
end
-- Зарядить в оружие в руках патроны другого типа того же калибра — game.dll!asidSetActive(1, SID патронов):
-- игра сверяет калибр, возвращает остаток прежних патронов в инвентарь, ставит оружию "*Bullet SID" и перезаряжает.
function I.load_ammo(ammo_sid) bp.game.asidSetActive(1, ammo_sid) end

-- Названия характеристик, у которых игра не даёт перевода (ключ параметра совпадает с подписью)
I.PARAM_NAMES = {
    ["range"] = "Дальность", ["rate of fire"] = "Скорострельность", ["reload"] = "Перезарядка", ["wear"] = "Износ",
    ["accuracy"] = "Точность", ["magazine"] = "Магазин", ["scope"] = "Прицел", ["rounds"] = "Патронов в магазине",
    ["poison"] = "Яд", ["health"] = "Здоровье", ["armor"] = "Броня",
}
I.HIDDEN_PARAMS = { ["caliber"] = true, ["bullet kind"] = true, ["rounds"] = true, ["nodrop"] = true }

-- Износ оружия (параметр "Wear", у каждого экземпляра — своя копия SID): число 0..100 или nil
function I.wear(sid)
    if not has(sid, "Wear") then return nil end
    return bp.vital.sidGetParamValueByName(sid, "Wear")
end
-- Уровень улучшения экземпляра оружия: 0 — не улучшено; 1–2 — родное окно подсвечивает синим (улучшено с риском:
-- навыка «Опыт работы руками» не хватало), 3–4 — оранжевым (улучшено исправно)
function I.upgrade_level(sid) return (bp.game.upgradeGetLevel(sid) or 0) & 0xFF end
-- Шанс, что улучшение своими руками пройдёт удачно (0..1); у мастера (master = true) — всегда 1
function I.upgrade_chance(master)
    if master then return 1 end
    local s = (bp.game.gameGetUpgradeSkill(0) or 0) * 100
    return math.min(1, s * s * 0.00006 + 0.51875)
end

local desc_buf
function I.describe(sid)
    local out = {}
    local n = bp.vital.sidGetParamsCount(sid) or 0
    desc_buf = desc_buf or mem.alloc(512)
    for i = 0, math.min(n, 64) - 1 do
        mem.write(desc_buf, "u8", 0)
        bp.vital.sidGetParamDrawName(sid, i, desc_buf)
        local name = mem.read_string(desc_buf, 255)
        -- как родное окно «Информация»: "*…" — служебные (не показывать), "#…" — без решётки; калибр, патроны и
        -- тип патронов показывает окно отдельно
        local key = name:gsub("^#", "")
        if name ~= "" and name:sub(1, 1) ~= "*" and not I.HIDDEN_PARAMS[key:lower()] then
            name = key
            mem.write(desc_buf, "u8", 0)
            bp.vital.sidGetParamValueStr(sid, i, desc_buf)
            local value = mem.read_string(desc_buf, 255)
            local ru = I.PARAM_NAMES[key:lower()]
            out[#out + 1] = { name = ru or console.decode(name), key = key, value = console.decode(value), index = i }
        end
    end
    return out
end
function I.remove(owner, sid, count) bp.vital.stInventoryRemove(owner, sid, count or 1, 0) end
function I.add(owner, sid, count) bp.vital.stInventoryAdd(owner, sid, count or 1, 0) end

-- Строчные кириллические буквы (string.lower их не трогает): для поиска по названиям
local UP = "АБВГДЕЁЖЗИЙКЛМНОПРСТУФХЦЧШЩЪЫЬЭЮЯ"
local LO = "абвгдеёжзийклмнопрстуфхцчшщъыьэюя"
local map
function I.lower(s)
    if not map then
        map = {}
        local up, lo = {}, {}
        for _, c in utf8.codes(UP) do up[#up + 1] = utf8.char(c) end
        for _, c in utf8.codes(LO) do lo[#lo + 1] = utf8.char(c) end
        for i = 1, #up do map[up[i]] = lo[i] end
    end
    return (s:lower():gsub("[\xD0-\xD1][\x80-\xBF]", map))
end
-- Прописные (string.upper кириллицу не трогает): заголовки интерфейса
local umap
function I.upper(s)
    if not umap then
        I.lower("")
        umap = {}
        for u, l in pairs(map) do umap[l] = u end
    end
    return (s:upper():gsub("[\xD0-\xD1][\x80-\xBF]", umap))
end

return I
