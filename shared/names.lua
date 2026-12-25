-- Справочник имён мультиплеера bp: понятные имена вместо номеров SID игры. Общий файл: на сервере — lib/names.lua
-- (глобальная таблица names в каждом ресурсе), в игре — require("bp.mp.names") (bp.mp.names).
--   giveWeapon(игрок, "ak47")          createVehicle("jeep", x, y, z)          giveAmmo(игрок, "ap")
-- Номер SID встречается только здесь. Новое оружие или машина — строка в таблице, имя — латиницей, без пробелов.
local N = {}

-- оружие: имя = { sid, название }
N.weapons = {
    pss         = { sid = 0xC3,  name = "ПСС" },
    deagle      = { sid = 0x25,  name = "Пустынный Орёл" },
    anaconda    = { sid = 0x116, name = "Кольт Анаконда" },
    deagle_dual = { sid = 0x2C4, name = "Два Орла" },
    uzi         = { sid = 0xC2,  name = "УЗИ" },
    uzi_dual    = { sid = 0x2CC, name = "Два УЗИ" },
    imbel       = { sid = 0xC4,  name = "Имбел" },
    ak47        = { sid = 0x23,  name = "АК47" },
    famas       = { sid = 0xC1,  name = "Фамас" },
    m16         = { sid = 0xFF,  name = "M16A1" },
    aug         = { sid = 0x480, name = "Штайр АУГ" },
    crossbow    = { sid = 0xDC,  name = "Арбалет" },
    remington   = { sid = 0xF6,  name = "Ремингтон" },
    svd         = { sid = 0x24,  name = "СВД" },
    m79         = { sid = 0x114, name = "M79" },
    rpg18       = { sid = 0xF3,  name = "РПГ-18" },
    igla        = { sid = 0xFE,  name = "ПЗРК Игла" },
    grenade_f1  = { sid = 0x26,  name = "Граната Ф1" },
}

-- патроны к оружию в руках: имя = { вид, название } (вид — как в магазине сетевой игры, upgradeGetBulletSID)
N.ammo = {
    normal  = { kind = 0, name = "Обычные" },
    ap      = { kind = 1, name = "Бронебойные" },
    hollow  = { kind = 2, name = "Усиленные" },
    special = { kind = 3, name = "Специальные" },
}

-- техника: имя = { sid, название, class — класс сущности игры (N.vehicle_class), group — раздел списка }.
-- Все SID — записи resource.qrc (раздел записей SID): у каждой модели и окраски — одна запись (у игры их больше:
-- те же модели с другой фракцией и названием для миссий). Номер модели записи (sidGetModelID) должен быть родным для
-- модели: по нему игра выбирает кабину и поведение (вертолёт Bell 0x52, Кобра 0x50, Ми-8 0x51, CH-146 0x13, Цессна 7,
-- моторка 0x6D) — у части записей игры он чужой (0x15E–0x161: 7, как у Цессны). Параметры (кабина, оружие) класс
-- ищет по номеру в своей таблице game.dll: вертолёт 0x621167E0 {0x50, 0x51, 0x13, 0x52}, катер 0x621169E8 {0x6C, 0x6D};
-- нет в таблице — первая запись (чужая кабина). Лодки индейца (boat_inc, 0x69) в таблице катеров нет — в списке её нет.
-- Нужна лицензия (N.licenses): вертолёт, самолёт, катер, корабль, гусеничная (танк).
N.vehicles = {
    -- легковые и джипы
    hunter       = { sid = 0x315, name = "Хантер",               class = "car",    group = "cars" },
    hunter_gray  = { sid = 0x316, name = "Хантер (серый)",       class = "car",    group = "cars" },
    hunter_red   = { sid = 0x317, name = "Хантер (красный)",     class = "car",    group = "cars" },
    hunter_green = { sid = 0x154, name = "Хантер (зелёный)",     class = "car",    group = "cars" },
    jeep         = { sid = 0x5EE, name = "Джип бандитов",        class = "car",    group = "cars" },
    rashpil      = { sid = 0x2C2, name = "Рашпиль",              class = "car",    group = "cars" },
    helios       = { sid = 0x2CB, name = "Гелиос",               class = "car",    group = "cars" },
    taxi         = { sid = 0x4B1, name = "Такси",                class = "car",    group = "cars" },
    giulietta    = { sid = 0x2D9, name = "Бета Джульета",        class = "car",    group = "cars" },
    zapara       = { sid = 0x2DE, name = "Запара",               class = "car",    group = "cars" },
    gigolo       = { sid = 0x2DA, name = "Жиголо",               class = "car",    group = "cars" },
    comet        = { sid = 0x2F4, name = "Комета",               class = "car",    group = "cars" },
    limo         = { sid = 0x5BA, name = "Лимузин",              class = "car",    group = "cars" },
    -- грузовые и рабочие
    pickup       = { sid = 0x40,  name = "Пикап",                class = "car",    group = "trucks" },
    junker       = { sid = 0x31C, name = "Хреновоз",             class = "car",    group = "trucks" },
    ferdinand    = { sid = 0x2C3, name = "Фердинанд",            class = "car",    group = "trucks" },
    bus          = { sid = 0x4E,  name = "Автобус",              class = "car",    group = "trucks" },
    truck        = { sid = 0x5B8, name = "Армейский грузовик",   class = "car",    group = "trucks" },
    truck_civil  = { sid = 0x50,  name = "Грузовик",             class = "car",    group = "trucks" },
    forklift     = { sid = 0x301, name = "Погрузчик",            class = "car",    group = "trucks" },
    excavator    = { sid = 0xBB0, name = "Экскаватор",           class = "car",    group = "trucks" },
    -- боевая наземная
    abrams       = { sid = 0x106, name = "Танк Абрамс",          class = "tank",   group = "military" },
    strela       = { sid = 0x117, name = "Стрела (ЗРК)",         class = "sam",    group = "military" },
    vulcan       = { sid = 0x5B7, name = "Вулкан (ЗСУ)",         class = "vulcan", group = "military" },
    -- воздух
    bell47       = { sid = 0x124, name = "Вертолёт Стрекоза (Bell 47)", class = "heli", group = "air" },
    cobra        = { sid = 0x122, name = "Вертолёт Кобра",       class = "heli",   group = "air" },
    mi8          = { sid = 0x125, name = "Вертолёт Ми-8",        class = "heli",   group = "air" },
    ch146        = { sid = 0x31B, name = "Вертолёт CH-146",      class = "heli",   group = "air" },
    cessna       = { sid = 0x1CC, name = "Самолёт Цессна",       class = "plane",  group = "air" },
    -- вода
    motorboat    = { sid = 0x2E2, name = "Моторка",              class = "boat",   group = "water" },
    warboat      = { sid = 0x4D0, name = "Моторная лодка",       class = "boat",   group = "water" },
    ship         = { sid = 0x2D4, name = "Катер (корабль)",      class = "boat",   group = "water" },
}

-- класс техники -> FourCC сущности игры (game.dll!gameCreateEntity: t_car, t_helicopter, t_plane, t_ship, t_tank,
-- t_sam, t_vulcan)
N.vehicle_class = { car = "ecar", heli = "ehel", plane = "epln", boat = "eshp", tank = "etnk", sam = "esam", vulcan = "evul" }

-- разделы списка техники (порядок — как в окне выбора)
N.vehicle_groups = {
    { id = "cars",     name = "Легковые" },
    { id = "trucks",   name = "Грузовые" },
    { id = "military", name = "Боевая" },
    { id = "air",      name = "Воздух" },
    { id = "water",    name = "Вода" },
}

-- NPC (createPed): имя = { sid, название, class — FourCC сущности ('enpc' — горожанин t_npc) }. SID — записи людей
-- resource.qrc (вид 3), модель у каждого своя.
N.peds = {
    passer      = { sid = 0xD,  name = "Прохожий (дед)",     class = "enpc" },
    lambert     = { sid = 0xE,  name = "Прохожий",           class = "enpc" },
    grandma     = { sid = 0x58, name = "Бабушка",            class = "enpc" },
    guy         = { sid = 0x5E, name = "Парень",             class = "enpc" },
    boy         = { sid = 0x68, name = "Мальчик",            class = "enpc" },
    girl        = { sid = 0x70, name = "Девушка",            class = "enpc" },
    mechanic    = { sid = 0xE9, name = "Автомеханик",        class = "enpc" },
}

-- лицензии (вкладка «Параметры», game.dll hpGetParamInfo 0x620B2305..): имя = { exp — номер в опыте героя
-- (hpSetExperience; t_player +0x1A208 + 4·номер, f32: 1.0 — есть, 0 — нет), res — строка названия в ресурсах }.
-- Вождение автомобиля у игры всегда «Да» (параметр 0x17 — постоянная 1.0), поэтому его здесь нет.
-- Соответствие строк по порядку во вкладке — гипотеза: клиент пишет в журнал название из ресурсов при выдаче.
N.licenses = {
    boat  = { exp = 9,  res = 0x43, name = "Управление катером" },
    plane = { exp = 10, res = 0x40, name = "Управление самолётом" },
    ship  = { exp = 11, res = 0x41, name = "Управление кораблём" },
    heli  = { exp = 12, res = 0x3F, name = "Управление вертолётом" },
    tank  = { exp = 13, res = 0x42, name = "Вождение гусеничной техники" },
}

-- имя по SID: N.weapon_of(0x23) -> "ak47", запись | nil (то же — vehicle_of)
local function index(t, key)
    local by = {}
    for k, v in pairs(t) do by[v[key]] = k end
    return function(x) local k = by[x]; return k, k and t[k] end
end
N.weapon_of = index(N.weapons, "sid")
N.vehicle_of = index(N.vehicles, "sid")
-- FourCC сущности для SID техники: N.vehicle_fourcc(0x160) -> "ehel"; SID не из справочника — машина ("ecar")
function N.vehicle_fourcc(sid)
    local _, v = N.vehicle_of(sid)
    return N.vehicle_class[v and v.class or "car"] or "ecar"
end
N.ammo_of = index(N.ammo, "kind")
N.ped_of = index(N.peds, "sid")

return N
