-- Современные окна игры в стиле HUD gta_hud.
--
-- Инвентарь — своё окно (как меню паузы GTA V): категории слева, карточки предметов с иконками игры, справа
-- карточка выбранного предмета (характеристики игры, масса, действия), внизу панель быстрого доступа 1…9.
-- Родное окно на вкладке «Инвентарь» не открывается (hud.override_inventory); данные и действия — те же функции,
-- что у родного окна (bp.inventory: gamecodeUseItem, asidSet, …). Иконки — модели предметов игры (hud.add_model)
-- на слое HUD поверх окна; само окно рисуется под HUD (love.draw_under).
-- Остальные вкладки (модификация, миссии, карта, параметры, блокнот) и обмен/обыск пока родные — их атлас
-- hud\hud3_g.tga перекрашен под тот же стиль (bp.texture.keep, ui\*.tga из tools\make_modern_ui.py).
--
-- Клавиши в окне: Esc / I — закрыть; Q / E — соседняя вкладка; ЛКМ — выбрать, двойной ЛКМ / Enter — использовать
-- (оружие — в руки); 1…9 — поставить выбранный предмет на панель; ПКМ по ячейке панели — убрать; колесо — прокрутка.
-- F11 — новый вид / родной (и окно, и перекраска). F8 — записать текстуры кадра (для разбора окон игры).
if bp.netgame and bp.netgame.singleplayer_only("modern_ui") then return end   -- в сетевой игре мод не нужен

local g = love.graphics
local INV = bp.inventory

-- ---------------------------------------------------------------- настройки
local SKIN = {
    { file = "hud/hud3_g.tga", image = "ui/hud3_g.tga" },
    { file = "hud/hud3_b.tga", image = "ui/hud3_b.tga" },
}
local TOGGLE_KEY, TRACE_KEY = "f11", "f8"
local CLOSE_KEYS = { escape = true, i = true }
local TABS = { "Инвентарь", "Модификация", "Миссии", "Карта", "Параметры", "Блокнот" }
local TITLES = { "ИНВЕНТАРЬ", "МОДИФИКАЦИЯ", "МИССИИ", "КАРТА", "ПАРАМЕТРЫ", "БЛОКНОТ", "ТОРГОВЛЯ", "ТАКСИ" }
local TAXI = 8                    -- своя страница «Такси» (окно такси игры, bp.taxi): без вкладок
-- свои страницы окна; остальные вкладки пока открывают родное окно (в перекрашенном виде)
local OWN = { [1] = true, [2] = true, [3] = true, [4] = true, [5] = true, [6] = true, [7] = true }   -- 7: торговля/обыск (вкладки игры 6, 7)
local MCATS = { { id = "story", name = "Сюжетные" }, { id = "side", name = "Побочные" }, { id = "done", name = "Завершённые" } }
local CATS = {
    { id = "all", name = "Всё" }, { id = "weapon", name = "Оружие" }, { id = "ammo", name = "Патроны" },
    { id = "medkit", name = "Медицина" }, { id = "explosive", name = "Взрывчатка" }, { id = "upgrade", name = "Улучшения" },
    { id = "item", name = "Прочее" },
}
local CLASS_NAME = { weapon = "Оружие", ammo = "Патроны", medkit = "Медицина", explosive = "Взрывчатка", item = "Предмет",
    upgrade = "Набор улучшения" }
-- свои объекты HUD (ядро даёт модам 2900..2999; 2990..2992 занимает gta_hud)
local ID_GRID, ID_BELT, ID_DETAIL = 2900, 2950, 2960
local GRID_MAX = 48
-- размер иконок-моделей (1 — как в ячейке родного окна), умножается на масштаб экрана
local ICON_GRID, ICON_BELT, ICON_DETAIL = 1.7, 1.35, 3.0

local C = {
    text = { 1, 1, 1 }, mute = { 0.66, 0.68, 0.70 }, dim = { 0.42, 0.44, 0.46 },
    panel = { 0.03, 0.035, 0.04 }, card = { 0.07, 0.075, 0.085 }, hover = { 0.16, 0.17, 0.19 },
    accent = { 0.93, 0.66, 0.24 }, money = { 0.45, 0.76, 0.35 }, warn = { 0.86, 0.26, 0.24 },
}
local function col(c, a) g.setColor(c[1], c[2], c[3], a or 1) end
local draw_params, draw_journal, draw_missions, draw_trade, draw_mod, draw_map, draw_taxi   -- страницы окна (ниже)
local card_marks, upgrade_legend         -- отметки оружия на карточке, легенда цветов (ниже)

-- ---------------------------------------------------------------- шрифты
local fonts = {}
local function font(kind, size)
    size = math.max(8, math.floor(size + 0.5))
    local key = kind .. size
    if fonts[key] then return fonts[key] end
    local names = kind == "bold" and { "segoeuib.ttf", "arialbd.ttf" } or { "segoeui.ttf", "arial.ttf" }
    local f
    for _, n in ipairs(names) do
        local ok, r = pcall(g.newFont, n, size)
        if ok then f = r; break end
    end
    fonts[key] = f or g.newFont(size)
    return fonts[key]
end

-- ---------------------------------------------------------------- перекраска родных окон
local enabled = true
local keeps = {}
local function apply_skin()
    if bp.is_sandbox() or not bp.texture.available() then return end
    for _, s in ipairs(SKIN) do
        if not keeps[s.file] then
            local ok, k = pcall(bp.texture.keep, s.file, s.image)
            if ok then keeps[s.file] = k else log.error(("[modern_ui] %s: %s"):format(s.image, tostring(k))) end
        end
    end
end
local function restore_skin()
    for file, k in pairs(keeps) do k.stop(true); keeps[file] = nil end
end

-- ---------------------------------------------------------------- данные окна
local win = nil            -- открытое окно: { cat, sel, scroll, hover, items, at, … }
local preview = nil        -- демо-данные песочницы
local closed_at = -10      -- когда закрыли (клавиша игры может прийти следом — не открывать снова)
local hidden_bits = 0      -- биты родного HUD, которые спрятали на время окна

local function now() return love.timer.getTime() end
local function safe(fn, ...) local ok, r = pcall(fn, ...); if ok then return r end end

-- ---------------------------------------------------------------- предметы модов (bp.moditems)
-- В список инвентаря попадают с отрицательным «SID» (-1, -2 …), классом "item" и полями mod/icon/desc.
local mod_images = {}
local function mod_image(path)
    if not path or path == "" then return nil end
    if mod_images[path] == nil then
        local ok, img = pcall(g.newImage, path)
        mod_images[path] = ok and img or false
        if not ok then log.warn("[modern_ui] картинка предмета мода " .. path .. ": " .. tostring(img)) end
    end
    return mod_images[path] or nil
end
local DEMO_MODITEMS = { { id = "lockpick", name = "Отмычка", desc = "Набор отмычек: вскрыть замок машины. Одна попытка — одна отмычка.",
                         icon = "lockpick.png", count = 3, price = 100 } }
local function add_mod_items(list)
    local mods = preview and DEMO_MODITEMS or (safe(function() return bp.moditems.list() end) or {})
    for k, m in ipairs(mods) do
        list[#list + 1] = { sid = -k, name = m.name, class = "item", count = m.count, mod = m.id, icon = m.icon,
                            desc = m.desc, price = m.price }
    end
end
-- картинка предмета мода, вписанная в квадрат size с центром (cx, cy)
local function draw_mod_icon(it, cx, cy, size, a)
    local img = mod_image(it.icon)
    if not img then return false end
    local w, h = img:getDimensions()
    local k = size / math.max(w, h)
    g.setColor(1, 1, 1, a or 1)
    g.draw(img, cx, cy, 0, k, k, w / 2, h / 2)
    return true
end


local DEMO = {
    { sid = 1, name = "Мобилка", class = "item", count = 1 }, { sid = 2, name = "Фотоаппарат", class = "item", count = 1 },
    { sid = 3, name = "Нож", class = "weapon", count = 1 }, { sid = 4, name = "Пустынный Орёл", class = "weapon", count = 1 },
    { sid = 5, name = ".50 Калибр", class = "ammo", count = 100 }, { sid = 6, name = "Аптечка", class = "medkit", count = 3 },
    { sid = 7, name = "Граната", class = "explosive", count = 2 }, { sid = 8, name = "АК-47", class = "weapon", count = 1 },
    { sid = 9, name = "7.62 мм", class = "ammo", count = 240 }, { sid = 10, name = "Ключ от машины", class = "item", count = 1 },
    { sid = 11, name = ".50 бронебойные", class = "ammo", count = 40 }, { sid = 12, name = ".50 бесшумные", class = "ammo", count = 25 },
}
local DEMO_DESC = { { name = "Масса", value = "1.70" }, { name = "Дальность", value = "100 м" },
    { name = "Скорострельность", value = "33" }, { name = "Перезарядка", value = "32" }, { name = "Износ", value = "0%" },
    { name = "Магазин", value = "5" } }

local DEMO_STATS = {
    { name = "Уровень", value = 0, kind = "number" }, { name = "Опыт", value = 5, kind = "number" },
    { name = "Деньги", value = 2760, kind = "number" }, { sep = true },
    { name = "Сила", value = 2, kind = "bar", label = "Хилый" }, { name = "Пистолет", value = 0, kind = "bar", label = "Слепой" },
    { name = "Автоматическое оружие", value = 0, kind = "bar", label = "Слепой" }, { name = "Снайперская винтовка", value = 0, kind = "bar", label = "Слепой" },
    { name = "Холодное оружие", value = 0, kind = "bar", label = "Криворучко" }, { name = "Опыт работы руками", value = 0, kind = "bar", label = "Руки-крюки" },
    { name = "Сонливость", value = 27, kind = "bar", label = "Бодрый" }, { name = "Умение торговаться", value = 0, kind = "bar", label = "Мот" },
    { name = "Телосложение", value = 1, kind = "bar", label = "Дистрофик" }, { sep = true },
    { name = "Отношения с властями", value = 1, kind = "relation", label = "Нейтрал" }, { name = "Отношения с партизанами", value = 6, kind = "relation", label = "Друг" },
    { name = "Отношения с наркомафией", value = -9, kind = "relation", label = "Враг" }, { name = "Отношения с бандитами", value = 1, kind = "relation", label = "Нейтрал" },
    { name = "Отношения с индейцами", value = 1, kind = "relation", label = "Нейтрал" }, { name = "Отношения с ЦРУ", value = 1, kind = "relation", label = "Нейтрал" },
    { name = "Отношения с гражданскими", value = 1, kind = "relation", label = "Нейтрал" }, { sep = true },
    { name = "Привыкание к медикаментам", value = 0, kind = "bar", label = "Здоровый" }, { name = "Наркотическая зависимость", value = 0, kind = "bar", label = "Спортсмен" },
    { name = "Алкогольная зависимость", value = 0, kind = "bar", label = "Трезвенник" }, { sep = true },
    { name = "Вождение автомобиля", value = 1, kind = "flag" }, { name = "Управление катером", value = 0, kind = "flag" },
    { name = "Управление самолётом", value = 0, kind = "flag" }, { name = "Управление кораблём", value = 0, kind = "flag" },
    { name = "Управление вертолётом", value = 0, kind = "flag" }, { name = "Вождение гусеничной техники", value = 0, kind = "flag" },
}
local DEMO_LOG = {
    { text = "Уровень розыска: 5 из 5", sid = 0 }, { text = "Жажда крови: человек, +0% здоровья, +₱25", sid = 0 },
    { text = "Найди редактора местной газеты, с которым работала Лиза. Он может что-то знать.", sid = 101, who = "Эмилио" },
    { text = "Принеси мне пять бутылок рома, и мы поговорим о деле.", sid = 102, who = "Торговец оружием" },
    { text = "Уровень розыска: 3 из 5", sid = 0 }, { text = "Лиза пропала три дня назад. Последний раз её видели у порта.", sid = 101, who = "Эмилио" },
}

local DEMO_MISSIONS = {
    { id = 9000, story = true, removed = false, subs = {
        { index = 0, text = "Найти редактора местной газеты, с которым работала Лиза, и выяснить, что он знает.", x = 184729, z = 575278 },
        { index = 1, text = "Встретиться с информатором в порту Пуэрто-Сомбры.", x = 180000, z = 570000 } } },
    { id = 1201, story = false, removed = false, subs = {
        { index = 0, text = "Доставить ящик с медикаментами в деревню индейцев.", x = 150000, z = 600000 } } },
    { id = -1, mod = "car_thief", story = false, removed = false, subs = {
        { index = 0, text = "Угонщик: угнать запертую «Хантер» — выполнено", done = true },
        { index = 1, text = "Пригнать «Хантер» угонщику, поставить рядом с ним и поговорить. Заплатит ₱1200.", x = 160000, z = 590000 } } },
    { id = 1105, story = false, removed = true, subs = { { index = 0, text = "Отбить грузовик у бандитов.", x = 0, z = 0 } } },
}

local DEMO_SHOP = {
    { sid = 21, name = "АК-47", class = "weapon", count = 3, price = 1200 }, { sid = 22, name = "Имбел", class = "weapon", count = 2, price = 1500 },
    { sid = 23, name = "Ремингтон", class = "weapon", count = 2, price = 900 }, { sid = 24, name = "УЗИ", class = "weapon", count = 4, price = 700 },
    { sid = 25, name = "Лёгкий бронежилет", class = "medkit", count = 3, price = 600 }, { sid = 26, name = "ТНТ", class = "explosive", count = 3, price = 250 },
    { sid = 27, name = "7.62x39мм", class = "ammo", count = 300, price = 2 }, { sid = 28, name = ".50 Калибр ББ", class = "ammo", count = 50, price = 6 },
    { sid = 41, name = "ПО Р2", class = "upgrade", count = 1, price = 99 }, { sid = 44, name = "АК М2", class = "upgrade", count = 1, price = 149 },
}

local DEMO_KITS = {
    { sid = 41, name = "ПО Р2", class = "upgrade", count = 1, target = 4, params = { "Перезарядка" } },
    { sid = 42, name = "ПО С3", class = "upgrade", count = 1, target = 4, params = { "Скорострельность" } },
    { sid = 43, name = "ПО Т1", class = "upgrade", count = 2, target = 4, params = { "Точность" } },
    { sid = 44, name = "АК М2", class = "upgrade", count = 1, target = 8, params = { "Магазин" } },
}
local DEMO_LEVELS = { { name = "Дальность", level = 0 }, { name = "Скорострельность", level = 3 }, { name = "Перезарядка", level = 1 },
    { name = "Магазин", level = 0 }, { name = "Прицел", level = 0 } }

local DEMO_CAL = { [4] = 50, [5] = 50, [11] = 50, [12] = 50, [8] = 762, [9] = 762 }
local DEMO_LOADED = { [4] = 5, [8] = 9 }

local desc_cache, model_cache, cal_cache, cal_logged = {}, {}, {}, {}
-- калибр предмета (число) или nil — у оружия и патронов
local function caliber(sid)
    if preview then return DEMO_CAL[sid] end
    if cal_cache[sid] == nil then cal_cache[sid] = safe(INV.caliber, sid) or false end
    return cal_cache[sid] or nil
end
local function same_cal(a, b) return a and b and math.abs(a - b) < 1e-4 end
local function item_by_sid(sid)
    for _, it in ipairs(win.items or {}) do if it.sid == sid then return it end end
end
local function name_of(sid)
    local it = item_by_sid(sid)
    if it then return it.name end
    if preview then return "#" .. sid end
    return safe(bp.entity.sid_name, sid) or ("#" .. sid)
end
-- патроны в инвентаре под оружие (тот же калибр), заряженный тип — первым
local function ammo_for(w)
    local out = {}
    for _, it in ipairs(win.items or {}) do
        if it.is_ammo and (it.sid == w.loaded or same_cal(it.cal, w.cal)) then
            if it.sid == w.loaded then table.insert(out, 1, it) else out[#out + 1] = it end
        end
    end
    return out
end
local function weapons_for(a)
    local out = {}
    for _, it in ipairs(win.items or {}) do
        if it.class == "weapon" and (it.loaded == a.sid or same_cal(it.cal, a.cal)) then out[#out + 1] = it end
    end
    return out
end
local function describe(sid)
    if type(sid) ~= "number" or sid < 0 then return {} end     -- предмет мода (bp.moditems)
    if preview then return DEMO_DESC end
    if not desc_cache[sid] then desc_cache[sid] = safe(INV.describe, sid) or {} end
    return desc_cache[sid]
end
local function model_of(sid)
    if type(sid) ~= "number" or sid < 0 then return nil end    -- предмет мода: своя картинка, не модель игры
    if preview or type(hud) ~= "table" or not hud.item_model then return nil end
    if model_cache[sid] == nil then model_cache[sid] = safe(function() return (select(2, hud.item_model(sid))) end) or false end
    return model_cache[sid] or nil
end

-- износ и улучшение оружия (у каждого экземпляра своя копия SID)
local DEMO_WEAR = { [3] = 12, [4] = 35, [8] = 78, [21] = 5, [22] = 60, [24] = 20 }
local DEMO_ULVL = { [4] = 3, [22] = 1, [24] = 4 }
local kit_cache = {}
local DEMO_KIT_INFO = {
    [41] = { weapon_name = "Пустынный Орёл", params = { "Перезарядка" }, value = 2, desc = "Набор улучшения перезарядки пистолета «Пустынный Орёл»." },
    [42] = { weapon_name = "Пустынный Орёл", params = { "Скорострельность" }, value = 3 },
    [43] = { weapon_name = "Пустынный Орёл", params = { "Точность" }, value = 1 },
    [44] = { weapon_name = "АК-47", params = { "Магазин" }, value = 2 },
}
local function kit_info(sid)
    if preview then return DEMO_KIT_INFO[sid % 100] end
    if kit_cache[sid] == nil then kit_cache[sid] = safe(bp.upgrade.kit_info, sid) or false end
    return kit_cache[sid] or nil
end
local function annotate(list)
    for _, it in ipairs(list or {}) do
        if it.class == "upgrade" then it.kit = kit_info(it.sid) end
        if it.class == "weapon" then
            if preview then it.wear, it.ulevel = DEMO_WEAR[it.sid % 100] or 0, DEMO_ULVL[it.sid % 100] or 0
            else it.wear, it.ulevel = safe(INV.wear, it.sid), safe(INV.upgrade_level, it.sid) or 0 end
        end
    end
end
-- что за набор улучшения: для какого оружия, что улучшает, сила
local function kit_rows(it, out)
    local k = it.kit or (it.class == "upgrade" and kit_info(it.sid))
    if not k then return end
    out("Для оружия", k.weapon_name or "?", C.accent)
    if #(k.params or {}) > 0 then out("Улучшает", table.concat(k.params, ", ")) end
    if k.value and k.value ~= 0 then out("Сила улучшения", ("+%s"):format((("%.1f"):format(k.value)):gsub("%.0$", ""))) end
end
-- как родное окно: уровень улучшения 1–2 — синий (улучшено с риском), 3–4 — оранжевый (исправно)
local C_UP_RISK, C_UP_OK = { 0.45, 0.63, 1.0 }, { 1.0, 0.62, 0.16 }
local function upgrade_color(it)
    local l = it.ulevel or 0
    if l >= 3 then return C_UP_OK elseif l >= 1 then return C_UP_RISK end
end
local function upgrade_text(it)
    local l = it.ulevel or 0
    if l >= 3 then return ("уровень %d — исправно"):format(l)
    elseif l >= 1 then return ("уровень %d — с риском поломки"):format(l) end
end
local function wear_color(cond)
    if cond >= 0.6 then return C.money elseif cond >= 0.3 then return C.accent end
    return C.warn
end

local function refresh()
    if preview then
        win.items, win.money, win.weight, win.max_weight = { table.unpack(DEMO) }, 2750, 4.0, 30   -- копия: ниже дописываются предметы модов
        win.belt = win.belt or { [1] = DEMO[3], [2] = DEMO[4] }
        for _, it in ipairs(win.items) do
            it.cal = DEMO_CAL[it.sid]; it.is_ammo = it.class == "ammo" and it.cal ~= nil
            it.loaded = it.loaded or DEMO_LOADED[it.sid]
        end
        win.hand = win.hand or 4
        win.body = { leg1 = 0.4, leg2 = 1, hand1 = 0.9, hand2 = 0.2, torso = 0.7, head = 1 }
        win.hp = 72
        add_mod_items(win.items)
        annotate(win.items)
        return
    end
    local me = bp.player.id()
    win.items = safe(INV.list, me) or {}
    win.money = safe(INV.money, me) or 0
    win.weight = safe(INV.weight, me) or 0
    win.max_weight = safe(INV.max_weight, me) or 0
    win.belt = safe(INV.belt) or {}
    add_mod_items(win.items)
    annotate(win.items)
    for _, it in ipairs(win.items) do
        if it.class == "weapon" or it.class == "ammo" then it.cal = caliber(it.sid) end
        it.is_ammo = it.class == "ammo"
        if it.class == "weapon" then it.loaded = safe(INV.ammo_of, it.sid) end
        if it.class == "item" and not it.mod and not cal_logged[it.sid] then      -- для разбора: чем отличаются предметы
            cal_logged[it.sid] = true
            log.info(("[modern_ui] %s (SID %d, item): параметры %s"):format(it.name, it.sid,
                table.concat(safe(INV.params, it.sid) or {}, ";")))
        end
        if (it.class == "weapon" or it.class == "ammo") and not cal_logged[it.sid] then   -- для разбора калибров
            cal_logged[it.sid] = true
            log.info(("[modern_ui] %s (SID %d, %s): калибр %s, тип %s, заряжены %s"):format(it.name, it.sid, it.class,
                tostring(it.cal), tostring(safe(INV.bullet_kind, it.sid)), tostring(it.loaded)))
        end
    end
    win.hand = safe(bp.player.weapon_sid) or 0
    win.body = safe(bp.player.body_parts)
    local hp = safe(bp.player.hp_total)
    if hp then win.hp = hp <= 1.5 and hp * 100 or hp end
    win.at = now()
end

-- страницы «Параметры» и «Блокнот»
local function refresh_stats()
    if preview then win.stats = DEMO_STATS; return end
    win.stats = safe(bp.player.stats) or {}
    if not win.stats_logged then                       -- для разбора: как игра отдаёт подписи
        win.stats_logged = true
        for _, r in ipairs(win.stats) do
            if not r.sep then log.info(("[modern_ui] параметр %d: %q = %s (%s)"):format(r.index, r.raw or r.name, tostring(r.value), r.kind)) end
        end
    end
end
local function refresh_journal()
    if preview then
        win.log = {}
        for _, e in ipairs(DEMO_LOG) do if not win.who or e.sid == win.who then win.log[#win.log + 1] = e end end
        win.speakers = { { sid = 101, name = "Эмилио", count = 2 }, { sid = 102, name = "Торговец оружием", count = 1 } }
        return
    end
    win.log = safe(bp.journal.entries, 300, win.who) or {}
    win.speakers = safe(bp.journal.speakers) or {}
end
local function refresh_missions()
    if preview then
        win.missions = DEMO_MISSIONS
        win.act_id, win.act_sub = win.act_id or 9000, win.act_sub or 0
        win.ppos = { 183000, 0, 573000 }
        return
    end
    win.missions = safe(bp.missions.list) or {}
    local a, b = nil, nil
    pcall(function() a, b = bp.missions.active() end)
    win.act_id, win.act_sub = a, b
    local pl = safe(bp.player.ptr)
    win.ppos = nil
    if pl then pcall(function() local x, y, z = bp.entity.pos(pl); win.ppos = { x, y, z } end) end
end
local function mission_cat(m) return m.removed and "done" or (m.story and "story" or "side") end
local function missions_in(cat)
    local out = {}
    for _, m in ipairs(win.missions or {}) do if mission_cat(m) == cat then out[#out + 1] = m end end
    return out
end
local function refresh_trade()
    if preview then
        win.mine = win.mine or { DEMO[1], DEMO[2], DEMO[3], DEMO[4], DEMO[5] }
        if not win.theirs then                                -- длинный список: видно прокрутку
            win.theirs = {}
            for k = 0, 3 do
                for _, it in ipairs(DEMO_SHOP) do
                    win.theirs[#win.theirs + 1] = { sid = it.sid + k * 100, name = it.name, class = it.class, count = it.count, price = it.price }
                end
            end
        end
        win.my_money, win.their_money = win.my_money or 2750, 15000
        win.other_name = "Торговец оружием"
        win.weight, win.max_weight = 3.8, 31
        annotate(win.mine); annotate(win.theirs)
        return
    end
    local me = safe(bp.player.id)
    win.mine = me and safe(INV.list, me) or {}
    win.theirs = win.other and safe(INV.list, win.other) or {}
    win.my_money = safe(bp.player.money) or 0
    win.their_money = win.other and safe(bp.trade.money, win.other) or 0
    win.weight = me and safe(INV.weight, me) or 0
    win.max_weight = me and safe(INV.max_weight, me) or 0
    annotate(win.mine); annotate(win.theirs)
    if not win.other_name and win.other then
        win.other_name = safe(function() return bp.entity.name(bp.entity.get(win.other)) end) or "#" .. win.other
    end
end
local function refresh_mod()
    refresh()                                                     -- инвентарь Сола (оружие, наборы)
    win.uweapons, win.ukitlist = {}, {}
    for _, it in ipairs(win.items or {}) do
        if it.class == "weapon" and (preview or safe(bp.upgrade.upgradable, it.sid) ~= false) then win.uweapons[#win.uweapons + 1] = it end
    end
    if preview then                                               -- копия: демо-таблицу не дописываем
        local t = {}
        for _, x in ipairs(win.items) do t[#t + 1] = x end
        for _, k in ipairs(DEMO_KITS) do t[#t + 1] = k end
        win.items = t
    end
    if not win.uw or not item_by_sid(win.uw) then win.uw = (win.uweapons[1] or {}).sid; win.ukits = {} end
    local w = win.uw and item_by_sid(win.uw)
    if w then
        for _, it in ipairs(win.items or {}) do
            local fits = preview and it.target == w.sid or (not preview and it.class == "upgrade" and safe(bp.upgrade.fits, it.sid, w.sid))
            if fits then
                if not it.params and not preview then
                    it.params = {}
                    for _, p in ipairs(safe(bp.upgrade.kit_params, it.sid) or {}) do it.params[#it.params + 1] = p.name end
                end
                win.ukitlist[#win.ukitlist + 1] = it
            end
        end
        win.ulevels = preview and DEMO_LEVELS or (safe(bp.upgrade.levels, w.sid) or {})
    else
        win.ulevels = {}
    end
    win.uchance = preview and (win.uwho == 0x20 and 0.64 or 1) or (safe(bp.upgrade.chance, win.uwho) or 1)
    win.uprice = preview and (win.uwho == 0x20 and 0 or 100) or (w and safe(bp.upgrade.price, win.uwho, w.sid, win.ukits) or 0)
    if not win.uwho_name then
        win.uwho_name = (win.uwho == 0x20 or not win.uwho) and "Своими руками"
            or (preview and "Эмилио" or safe(function() return bp.entity.name(bp.entity.get(win.uwho)) end) or "Мастер")
    end
end
local function refresh_map()
    if not win.map_opened and not preview then
        local ok, err = pcall(bp.map.open)
        if not ok then log.error("[modern_ui] карта: " .. tostring(err)) end
        win.map_opened = true
        win.map_dirty = now()
    end
    win.route = preview and { {}, {} } or (safe(bp.map.route) or {})
    if not preview then win.zoomed = safe(bp.map.zoomed) or false end
    refresh_missions()
end
local DEMO_TAXI = { { smid = 1, price = 49, dist = 900 }, { smid = 2, price = 93, dist = 1700 }, { smid = 3, price = 120, dist = 2300 },
                    { smid = 4, price = 266, dist = 5100 } }
local function refresh_taxi()
    if not win.map_opened and not preview then
        local ok, err = pcall(bp.map.open)
        if not ok then log.error("[modern_ui] такси: карта: " .. tostring(err)) end
        win.map_opened = true
        win.map_dirty = now()
    end
    local pts = preview and DEMO_TAXI or (safe(bp.taxi.points) or {})
    table.sort(pts, function(a, b) return (a.dist or 0) < (b.dist or 0) end)
    for i, p in ipairs(pts) do p.n = i end
    win.taxi = pts
    local me = not preview and safe(bp.player.id)
    win.money = preview and 150 or (me and safe(INV.money, me) or 0)
    if not preview then
        local pl = safe(bp.player.ptr)
        if pl then local x, _, z = bp.entity.pos(pl); win.ppos = { x = x, z = z } end
    end
end
local function refresh_page()
    if win.page == TAXI then refresh_taxi(); win.at = now(); return end
    if win.page == 4 then refresh_map(); win.at = now(); return end
    if win.page == 7 then refresh_trade(); win.at = now(); return end
    if win.page == 2 then refresh_mod(); win.at = now(); return end
    if win.page == 1 then refresh() elseif win.page == 5 then refresh_stats() elseif win.page == 6 then refresh_journal()
    elseif win.page == 3 then
        refresh_missions()
        if not win.mcat then                                -- сначала категория активной миссии
            win.mcat = "story"
            for _, m in ipairs(win.missions or {}) do if m.id == win.act_id then win.mcat = mission_cat(m) end end
            win.msel = win.act_id
        end
    end
    win.at = now()
end


local function visible_items()
    local out = {}
    for _, it in ipairs(win.items or {}) do
        if win.cat == "all" or it.class == win.cat then out[#out + 1] = it end
    end
    return out
end
local function count_in(cat)
    local n = 0
    for _, it in ipairs(win.items or {}) do if cat == "all" or it.class == cat then n = n + 1 end end
    return n
end
local function selected()
    for _, it in ipairs(win.items or {}) do if it.sid == win.sel then return it end end
end
local function belt_slot_of(sid)
    for slot, b in pairs(win.belt or {}) do if b.sid == sid then return slot end end
end

-- ---------------------------------------------------------------- раскладка (общая для рисования и иконок)
local function layout()
    local W, H = g.getDimensions()
    local s = H / 1080
    local L = { W = W, H = H, s = s }
    L.cw = math.min(W - 80 * s, 1720 * s)
    L.x0 = (W - L.cw) / 2
    L.head_y = 44 * s
    L.tabs = { y = 122 * s, h = 46 * s }
    L.top = 192 * s
    L.belt_y = H - 196 * s
    L.bottom = L.belt_y - 26 * s
    L.left = { x = L.x0, y = L.top, w = 250 * s, h = L.bottom - L.top }
    L.right = { w = 480 * s, y = L.top, h = L.bottom - L.top }
    L.right.x = L.x0 + L.cw - L.right.w
    L.grid = { x = L.left.x + L.left.w + 24 * s, y = L.top }
    L.grid.w = L.right.x - 24 * s - L.grid.x
    L.grid.h = L.bottom - L.top
    L.card_w, L.card_h, L.gap = 138 * s, 158 * s, 12 * s
    L.cols = math.max(1, math.floor((L.grid.w + L.gap) / (L.card_w + L.gap)))
    L.rows = math.max(1, math.floor((L.grid.h - 40 * s + L.gap) / (L.card_h + L.gap)))
    L.grid.x = L.grid.x + (L.grid.w - (L.cols * (L.card_w + L.gap) - L.gap)) / 2   -- сетку — по центру
    L.slot_w, L.slot_h, L.slot_gap = 118 * s, 104 * s, 10 * s
    local bw = 9 * L.slot_w + 8 * L.slot_gap
    L.belt_x = (W - bw) / 2
    return L
end

local function card_rect(L, i)        -- i — номер на экране (1..)
    local c, r = (i - 1) % L.cols, math.floor((i - 1) / L.cols)
    return L.grid.x + c * (L.card_w + L.gap), L.grid.y + 40 * L.s + r * (L.card_h + L.gap), L.card_w, L.card_h
end
local function belt_rect(L, slot)
    return L.belt_x + (slot - 1) * (L.slot_w + L.slot_gap), L.belt_y, L.slot_w, L.slot_h
end
local function tab_rect(L, i)
    local tw = (L.cw - 5 * 6 * L.s) / 6
    return L.x0 + (i - 1) * (tw + 6 * L.s), L.tabs.y, tw, L.tabs.h
end
local function cat_rect(L, i)
    return L.left.x, L.left.y + 52 * L.s + (i - 1) * 50 * L.s, L.left.w, 44 * L.s
end
local function action_rects(L)
    local r = L.right
    local bw = (r.w - 3 * 22 * L.s) / 2
    local y = r.y + r.h - 64 * L.s
    return { use = { r.x + 22 * L.s, y, bw, 46 * L.s }, unbelt = { r.x + 44 * L.s + bw, y, bw, 46 * L.s } }
end
local function inside(x, y, rx, ry, rw, rh) return x >= rx and y >= ry and x < rx + rw and y < ry + rh end

-- ---------------------------------------------------------------- открыть / закрыть
local draw_under              -- слой окна под HUD (ниже)
local shown_models = {}       -- [id] = {model, x, y, sc}
local function set_model(id, model, x, y, sc)
    local cur = shown_models[id]
    if cur and cur.model == model and math.abs(cur.x - x) < 0.5 and math.abs(cur.y - y) < 0.5 and cur.sc == sc then return end
    if safe(hud.add_model, id, model, x, y, sc, 1) then shown_models[id] = { model = model, x = x, y = y, sc = sc }
    else shown_models[id] = nil end
end
local function clear_models(keep)
    for id in pairs(shown_models) do
        if not (keep and keep[id]) then pcall(hud.remove_model, id); shown_models[id] = nil end
    end
end

local NATIVE_BITS = 0x200000 | 0x10      -- панель оружия и патроны родного HUD — под окном не нужны
local function open_window(page)
    if win then return end
    if not preview and not safe(bp.player.ptr) then return end      -- нет игрока (меню, загрузка)
    win = { page = page or 1, cat = "all", scroll = 0, jscroll = 0, sel = nil, opened = now(), last_click = { t = -1 } }
    -- ошибка при сборе данных не должна оставить окно «открытым» без окна (тогда оно больше не открылось бы)
    local ok, err = pcall(function()
        refresh()
        if win.page ~= 1 then refresh_page() end
        local first = visible_items()[1]
        win.sel = first and first.sid
    end)
    if not ok then log.error("[modern_ui] окно не открыто: " .. tostring(err)); win = nil; return end
    bp.modal = "modern_ui"
    love.draw_under = draw_under
    if ui and ui.capture then ui.capture(true) end
    if not preview and type(hud) == "table" and hud.hide then
        local already = safe(hud.hidden) or 0
        hidden_bits = NATIVE_BITS & ~already
        if hidden_bits ~= 0 then pcall(hud.hide, hidden_bits) end
    end
end
local function close_window()
    if not win then return end
    if win.page == TAXI and not win.taxi_done and not preview then    -- окно такси закрыли без поездки — отказ
        local ok, err = pcall(bp.taxi.cancel)
        if not ok then log.error("[modern_ui] такси: " .. tostring(err)) end
    end
    if win.zoomed and not preview then pcall(bp.map.unzoom) end   -- как закрытие окна игры: подробный вид снять
    if win.page == 7 and not preview then                      -- торговля/обыск: сказать игре, что окно закрыто
        local ok, err = pcall(bp.trade.stop)
        if not ok then log.error("[modern_ui] trade.stop: " .. tostring(err)) end
    end
    win = nil
    closed_at = now()
    love.draw_under = nil
    if type(hud) == "table" and hud.remove_model then clear_models() end
    if ui and ui.capture and not preview then ui.capture(false) end
    if hidden_bits ~= 0 and type(hud) == "table" and hud.show then pcall(hud.show, hidden_bits) end
    hidden_bits = 0
    if bp.modal == "modern_ui" then bp.modal = nil end
end
local function open_native(tab)
    close_window()
    if type(hud) == "table" and hud.show_inventory then
        local ok, err = pcall(hud.show_inventory, tab)
        if not ok then log.error("[modern_ui] " .. tostring(err)) end
    end
end

-- вкладка «Инвентарь» — своё окно; игра шлёт сюда открытия этой вкладки (клавиша инвентаря, сообщения игры)
events.on("inventory_open", function(tab, arg)
    if not enabled then return end
    log.info(("[modern_ui] игра открывает окно: вкладка %d, параметр %d"):format(tab, arg or 0))
    if tab == 6 or tab == 7 then                              -- торговля / обыск: второй владелец — arg
        if win then close_window() end
        open_window(7)
        if win then
            win.other, win.mode, win.qty = arg, tab == 6 and "trade" or "search", 1
            win.other_name = nil
            refresh_trade()
        end
        return
    end
    if tab == 3 and (arg or 0) == 0 then                          -- карта
        if win then
            if win.page == 4 then close_window() else win.page = 4; refresh_page() end
        elseif now() - closed_at > 0.35 then open_window(4) end
        return
    end
    if tab == 1 or tab == 3 then                                  -- модификация: сам Сол (0x20) или мастер (arg)
        if win then close_window() end
        open_window(2)
        if win then
            win.uwho = (arg or 0) ~= 0 and arg or 0x20
            win.uwho_name, win.ukits, win.uw = nil, {}, nil
            refresh_mod()
        end
        return
    end
    local page = tab + 1
    if not OWN[page] then return end
    if win then
        if win.page == page then close_window() else win.page = page; refresh_page() end
    elseif now() - closed_at > 0.35 then open_window(page) end
end)

-- окно такси игры (ядро не открывает его, hud.override_taxi) — своя страница
events.on("taxi_open", function()
    log.info("[modern_ui] игра открывает окно такси")
    if win then close_window() end
    open_window(TAXI)
    if not win then pcall(bp.taxi.cancel) end                 -- окно не открылось (нет игрока) — ответить игре отказом
end)

local function apply_override()
    if bp.is_sandbox() or type(hud) ~= "table" or not hud.override_inventory then return end
    if hud.override_taxi then hud.override_taxi(enabled) end
    local ok = hud.override_inventory(enabled and { 0, 1, 2, 3, 4, 5, 6, 7 } or false)
    if enabled and not ok then log.warn("[modern_ui] окно инвентаря игры не перехвачено — остаётся родное") end
end

-- ---------------------------------------------------------------- действия
local function use_item(it)
    if not it then return end
    if preview then bp.message("Использовать: " .. it.name); return end
    local before = safe(bp.player.weapon_sid)
    -- оружие в руки — и на панель, если его там нет (в первый свободный слот)
    if it.class == "weapon" and not belt_slot_of(it.sid) then
        local free = safe(INV.free_belt_slot)
        if free then pcall(INV.set_belt, free, it.sid) end
    end
    local ok, err = pcall(INV.use, it.sid)
    log.info(("[modern_ui] использовать %s (SID %d, %s): %s; в руках было %s"):format(it.name, it.sid, it.class,
        ok and "ok" or tostring(err), tostring(before)))
    win.at = 0                                         -- обновить список в ближайшем кадре
end
local function belt_dump()
    local t = {}
    for i = 0, 10 do t[#t + 1] = tostring(safe(bp.game.asidGet, i) or "?") end
    return table.concat(t, " ")
end
local function to_belt(slot, it)
    if not it then return end
    if preview then win.belt[slot] = it; return end
    local from = belt_slot_of(it.sid)
    if from == slot then return end
    local before = belt_dump()
    local ok, err
    if from then ok, err = pcall(INV.swap_belt, from, slot)
    else ok, err = pcall(INV.set_belt, slot, it.sid) end
    log.info(("[modern_ui] панель: %s (SID %d) -> слот %d: %s; слоты 0..10 было [%s] стало [%s]"):format(
        it.name, it.sid, slot, ok and "ok" or tostring(err), before, belt_dump()))
    win.at = 0
end
-- зарядить тип патронов: оружие должно быть в руках — если нет, сначала взять его, зарядить после смены
local function load_ammo(weapon, ammo)
    if preview then
        local w = item_by_sid(weapon)
        if w then w.loaded = ammo; win.hand = weapon end
        return
    end
    if win.hand ~= weapon then
        use_item(item_by_sid(weapon) or { sid = weapon, name = "#" .. weapon, class = "weapon", count = 1 })
        win.pending = { weapon = weapon, ammo = ammo, t = now() }
    else
        local ok, err = pcall(INV.load_ammo, ammo)
        if not ok then log.error("[modern_ui] load_ammo: " .. tostring(err)) end
    end
    win.at = 0
end
local function trade_deal(it, side, qty)
    if not it then return end
    qty = math.max(1, math.min(qty or 1, it.count))
    local pok, r1, r2
    if preview then
        pok, r1 = true, true
    elseif win.mode == "trade" then
        if side == "them" then pok, r1, r2 = pcall(bp.trade.buy, win.other, it.sid, qty)
        else pok, r1, r2 = pcall(bp.trade.sell, win.other, it.sid, qty) end
    else
        local me = bp.player.id()
        if side == "them" then pok, r1, r2 = pcall(bp.trade.move, win.other, me, it.sid, qty)
        else pok, r1, r2 = pcall(bp.trade.move, me, win.other, it.sid, qty) end
    end
    local ok = pok and r1 == true
    local res = pok and r2 or r1
    log.info(("[modern_ui] сделка: %s %s ×%d -> %s %s"):format(side == "them" and "взять" or "отдать", it.name, qty,
        tostring(ok), tostring(res)))
    win.tmsg = { t = now(), ok = ok == true, text = ok == true and ((side == "them" and "Получено: " or "Отдано: ") .. it.name .. (qty > 1 and (" ×" .. qty) or ""))
        or ("Не вышло: " .. tostring(res)) }
    win.qty = 1
    win.at = 0
end
local function mod_apply()
    local w = win.uw and item_by_sid(win.uw)
    if not w or #(win.ukits or {}) == 0 then return end
    local master = win.uwho and win.uwho ~= 0x20
    if master and (win.money or 0) < (win.uprice or 0) then
        win.umsg = { t = now(), ok = false, text = "Не хватает денег на работу мастера" }
        return
    end
    local ok, done, sid = true, true, w.sid
    if not preview then ok, done, sid = pcall(bp.upgrade.apply, w.sid, win.ukits, win.uwho) end
    log.info(("[modern_ui] улучшение: %s (SID %d) + %d наборов, кто %s -> %s %s %s"):format(w.name, w.sid, #win.ukits,
        tostring(win.uwho), tostring(ok), tostring(done), tostring(sid)))
    win.umsg = { t = now(), ok = ok and done, text = (ok and done) and "Работа сделана" or ("Не вышло: " .. tostring(ok and "игра отказала" or done)) }
    if ok and done and type(sid) == "number" and sid > 0 then win.uw = sid end
    win.ukits = {}
    win.at = 0
end
local function mod_strip()
    local w = win.uw and item_by_sid(win.uw)
    if not w or (w.ulevel or 0) == 0 then return end
    local ok, done = true, true
    if not preview then ok, done = pcall(bp.upgrade.disassemble, w.sid, win.uwho) end
    log.info(("[modern_ui] снять улучшения: %s (SID %d) -> %s %s"):format(w.name, w.sid, tostring(ok), tostring(done)))
    win.umsg = { t = now(), ok = ok and done, text = (ok and done) and "Улучшения сняты, наборы — в инвентаре" or "Не вышло" }
    win.at = 0
end
local function clear_belt(slot)
    if preview then win.belt[slot] = nil; return end
    local ok, err = pcall(INV.set_belt, slot, 0)
    if not ok then log.error("[modern_ui] панель: " .. tostring(err)) end
    win.at = 0
end

-- ---------------------------------------------------------------- рисование
local function rect(c, a, x, y, w, h, r) col(c, a); g.rectangle("fill", x, y, w, h, r or 0, r or 0) end
local function frame(c, a, x, y, w, h, lw) col(c, a); g.setLineWidth(lw or 1); g.rectangle("line", x + 0.5, y + 0.5, w - 1, h - 1) end
local function text(str, f, c, a, x, y, w, align)
    g.setFont(f); col(c, a)
    if w then g.printf(str, math.floor(x), math.floor(y), w, align or "left") else g.print(str, math.floor(x), math.floor(y)) end
end
local function key_hint(L, x, y, key, label)
    local s = L.s
    local fk, fl = font("bold", 15 * s), font("regular", 17 * s)
    local kw = math.max(30 * s, fk:getWidth(key) + 16 * s)
    rect(C.text, 0.92, x, y, kw, 28 * s, 3 * s)
    text(key, fk, C.panel, 1, x, y + (28 * s - fk:getHeight()) / 2, kw, "center")
    text(label, fl, C.text, 0.9, x + kw + 10 * s, y + (28 * s - fl:getHeight()) / 2)
    return x + kw + 10 * s + fl:getWidth(label) + 30 * s
end
local function fmt_money(v)
    local s = tostring(math.floor(v))
    s = s:reverse():gsub("(%d%d%d)", "%1 "):reverse():gsub("^ ", "")
    return "₱" .. s
end
local function fmt_kg(v) return (("%.1f"):format(v)):gsub("%.0$", "") end

local function glyph(L, it, cx, cy, size)      -- в песочнице вместо модели игры: силуэт по классу
    local s = L.s
    col(C.text, 0.18)
    local r = size * 0.32
    if it.class == "weapon" then g.rectangle("fill", cx - r * 1.4, cy - r * 0.25, r * 2.8, r * 0.5, 3 * s, 3 * s); g.rectangle("fill", cx - r * 0.2, cy, r * 0.5, r * 0.9)
    elseif it.class == "ammo" then for k = -1, 1 do g.rectangle("fill", cx + k * r * 0.6 - r * 0.2, cy - r, r * 0.4, r * 2, 2 * s, 2 * s) end
    elseif it.class == "medkit" then g.rectangle("fill", cx - r, cy - r * 0.8, r * 2, r * 1.6, 4 * s, 4 * s); col(C.warn, 0.6); g.rectangle("fill", cx - r * 0.15, cy - r * 0.55, r * 0.3, r * 1.1); g.rectangle("fill", cx - r * 0.55, cy - r * 0.15, r * 1.1, r * 0.3)
    else g.circle("fill", cx, cy, r) end
end

-- ---------------------------------------------------------------- страница «Параметры»
local function stat_frac(r)
    local v = r.value or 0
    -- как у игры: полосы — √v (навыки 0..100), отношения — √|v| от центра (±100)
    if r.kind == "relation" then return math.max(-1, math.min(1, (v < 0 and -1 or 1) * math.sqrt(math.abs(v) / 100))) end
    return math.max(0, math.min(1, math.sqrt(math.max(0, v) / 100)))
end
local function fmt_num(v)
    if math.abs(v - math.floor(v)) < 0.01 then return tostring(math.floor(v)) end
    return ("%.1f"):format(v)
end
local GROUP_TITLES = { bar = "НАВЫКИ", relation = "ОТНОШЕНИЯ", flag = "ТРАНСПОРТ" }
draw_params = function(L)
    local s = L.s
    local rows = win.stats or {}
    -- плитки: уровень, опыт, деньги (строки-числа перед первым разделителем)
    local tiles, groups, cur = {}, {}, nil
    for _, r in ipairs(rows) do
        if r.sep then cur = nil
        elseif r.kind == "number" then tiles[#tiles + 1] = r
        else
            if not cur then cur = { rows = {}, kind = r.kind }; groups[#groups + 1] = cur end
            cur.rows[#cur.rows + 1] = r
        end
    end
    local tx, ty, tw, th = L.x0, L.top + 4 * s, 300 * s, 92 * s
    for i, r in ipairs(tiles) do
        local x = tx + (i - 1) * (tw + 16 * s)
        rect(C.panel, 0.85, x, ty, tw, th)
        rect(C.accent, 1, x, ty, 4 * s, th)
        text(r.name:upper(), font("bold", 14 * s), C.mute, 1, x + 20 * s, ty + 14 * s)
        local val = r.name:find("Деньг") and fmt_money(r.value) or fmt_num(r.value)
        text(val, font("bold", 36 * s), r.name:find("Деньг") and C.money or C.text, 1, x + 20 * s, ty + 34 * s)
    end
    -- группы: навыки — слева во всю высоту, остальные — справа друг под другом
    local top = ty + th + 26 * s
    local colw = (L.cw - 40 * s) / 2
    local cols = { { x = L.x0, y = top }, { x = L.x0 + colw + 40 * s, y = top } }
    local bars_seen = 0
    for gi, gr in ipairs(groups) do
        local c = cols[(gi == 1 or gr.kind == "flag") and 1 or 2]      -- навыки и транспорт — слева
        local title = GROUP_TITLES[gr.kind] or ""
        if gr.kind == "bar" then bars_seen = bars_seen + 1; if bars_seen > 1 then title = "СОСТОЯНИЕ" end end
        text(title, font("bold", 15 * s), C.accent, 1, c.x, c.y)
        c.y = c.y + 28 * s
        local rh = gr.kind == "flag" and 34 * s or 42 * s
        for k, r in ipairs(gr.rows) do
            local x, y, w = c.x, c.y, colw
            rect(C.panel, k % 2 == 1 and 0.8 or 0.65, x, y, w, rh - 4 * s)
            local f = font("regular", 18 * s)
            text(r.name, f, C.text, 1, x + 16 * s, y + (rh - 4 * s - f:getHeight()) / 2)
            if r.kind == "flag" then
                local yes = (r.value or 0) ~= 0
                local bx = x + w - 120 * s
                rect(yes and C.money or C.warn, 0.9, bx, y + 7 * s, 104 * s, rh - 18 * s, 3 * s)
                text(yes and "ДА" or "НЕТ", font("bold", 14 * s), C.panel, 1, bx, y + 9 * s, 104 * s, "center")
            else
                -- полоса: 10 делений, как статистика GTA; у отношений — от центра
                local bw, bh = 220 * s, 10 * s
                local bx, by = x + w - bw - 140 * s, y + (rh - 4 * s - bh) / 2
                local fr = stat_frac(r)
                for seg = 0, 9 do
                    local sx = bx + seg * (bw / 10)
                    rect(C.text, 0.14, sx + 1 * s, by, bw / 10 - 2 * s, bh)
                end
                if r.kind == "relation" then
                    local mid = bx + bw / 2
                    local color = fr > 0.02 and C.money or (fr < -0.02 and C.warn or C.mute)
                    local wfill = math.max(3 * s, math.abs(fr) * bw / 2)
                    rect(color, 0.95, fr >= 0 and mid or mid - wfill, by, wfill, bh)
                    rect(C.text, 0.6, mid - 1, by - 3 * s, 2, bh + 6 * s)
                else
                    rect(C.text, 0.95, bx, by, bw * fr, bh)
                end
                text(fmt_num(r.value or 0), font("bold", 16 * s), C.text, 0.9, bx - 70 * s, by - 4 * s, 60 * s, "right")
                text(r.label or "", font("regular", 16 * s), C.mute, 1, bx + bw + 12 * s, by - 4 * s, 120 * s)
            end
            c.y = c.y + rh
        end
        c.y = c.y + 22 * s
    end
    local hx, hy = L.x0, L.H - 54 * L.s
    hx = key_hint(L, hx, hy, "Q / E", "Вкладки")
    key_hint(L, hx, hy, "Esc", "Закрыть")
end

-- ---------------------------------------------------------------- страница «Блокнот»
local function journal_layout(L)
    local s = L.s
    local left = { x = L.x0, y = L.top, w = 360 * s, h = L.H - 90 * s - L.top }
    local right = { x = L.x0 + 360 * s + 24 * s, y = L.top, h = left.h }
    right.w = L.x0 + L.cw - right.x
    return left, right
end
local function speaker_rect(L, i)                 -- i = 0 — «Все записи»
    local left = journal_layout(L)
    return left.x, left.y + 40 * L.s + i * 76 * L.s, left.w, 70 * L.s
end
draw_journal = function(L)
    local s = L.s
    local left, right = journal_layout(L)
    text("ПЕРСОНАЖИ", font("bold", 14 * s), C.dim, 1, left.x + 2 * s, left.y + 10 * s)
    local spk = win.speakers or {}
    local max_rows = math.floor((left.h - 40 * s) / (76 * s)) - 1
    for i = 0, math.min(#spk, max_rows) do
        local x, y, w, h = speaker_rect(L, i)
        local sp = spk[i]
        local sid = sp and sp.sid or nil
        local active = win.who == sid
        local hot = win.hover == "spk" .. i
        rect(active and C.text or (hot and C.hover or C.panel), active and 0.95 or 0.78, x, y, w, h)
        if active then rect(C.accent, 1, x, y, 4 * s, h) end
        local tx = x + (sp and 84 or 20) * s
        if sp then rect(C.card, active and 0.25 or 0.9, x + 8 * s, y + 6 * s, 64 * s, h - 12 * s) end
        text(sp and sp.name or "Все записи", font("bold", 18 * s), active and C.panel or C.text, 1, tx, y + 12 * s, w - (tx - x) - 12 * s)
        text(sp and (sp.count .. " зап.") or ((#(win.log or {})) .. " зап."), font("regular", 14 * s),
            active and C.panel or C.mute, 0.85, tx, y + 40 * s)
    end
    -- записи
    rect(C.panel, 0.82, right.x, right.y, right.w, right.h)
    text("ЗАПИСИ", font("bold", 14 * s), C.dim, 1, right.x + 20 * s, right.y + 12 * s)
    local fb, ft = font("bold", 16 * s), font("regular", 19 * s)
    local y = right.y + 44 * s - (win.jscroll or 0)
    local wrapw = right.w - 64 * s
    g.setScissor(math.floor(right.x), math.floor(right.y + 38 * s), math.floor(right.w), math.floor(right.h - 46 * s))
    local total = 0
    for k, e in ipairs(win.log or {}) do
        local _, lines = ft:getWrap(e.text, wrapw)
        local nl = type(lines) == "table" and math.max(1, #lines) or 1
        local h = (e.who and 24 * s or 0) + nl * ft:getHeight() + 22 * s
        if y + h > right.y and y < right.y + right.h then
            rect(C.text, k % 2 == 1 and 0.04 or 0, right.x + 12 * s, y, right.w - 24 * s, h - 6 * s)
            rect(e.who and C.accent or C.dim, 1, right.x + 12 * s, y, 3 * s, h - 6 * s)
            local ty = y + 8 * s
            if e.who then text(e.who:upper(), fb, C.accent, 1, right.x + 32 * s, ty); ty = ty + 24 * s end
            text(e.text, ft, C.text, 0.95, right.x + 32 * s, ty, wrapw)
        end
        y = y + h
        total = total + h
    end
    g.setScissor()
    win.jmax = math.max(0, total - (right.h - 60 * s))
    if #(win.log or {}) == 0 then text("Записей нет", font("regular", 20 * s), C.dim, 1, right.x, right.y + 120 * s, right.w, "center") end
    local hx, hy = L.x0, L.H - 54 * L.s
    hx = key_hint(L, hx, hy, "Колесо", "Прокрутка")
    hx = key_hint(L, hx, hy, "Q / E", "Вкладки")
    key_hint(L, hx, hy, "Esc", "Закрыть")
end

-- ---------------------------------------------------------------- страница «Миссии»
local function mission_rect(L, i)
    return L.grid.x - 0 * L.s, L.top + 40 * L.s + (i - 1) * 96 * L.s, L.right.x - 24 * L.s - L.grid.x, 88 * L.s
end
local function sub_rects(L, m)
    local r = L.right
    local out, y = {}, r.y + 120 * L.s
    local ft = font("regular", 18 * L.s)
    for k, sb in ipairs(m.subs) do
        local _, lines = ft:getWrap(sb.text, r.w - 80 * L.s)
        local h = (type(lines) == "table" and math.max(1, #lines) or 1) * ft:getHeight() + 70 * L.s
        out[k] = { r.x + 14 * L.s, y, r.w - 28 * L.s, h, btn = { r.x + r.w - 160 * L.s, y + h - 42 * L.s, 132 * L.s, 32 * L.s } }
        y = y + h + 8 * L.s
    end
    return out
end
local function dist_m(sb)
    local p = win.ppos
    if not p or not p[1] or not sb.x or (sb.x == 0 and sb.z == 0) then return nil end
    return math.sqrt((p[1] - sb.x) ^ 2 + (p[3] - sb.z) ^ 2) / 100
end
local function fmt_dist(d)
    if not d then return "" end
    if d >= 1000 then return ("%.1f км"):format(d / 1000) end
    return ("%d м"):format(math.floor(d + 0.5))
end
draw_missions = function(L)
    local s = L.s
    -- категории
    text("КАТЕГОРИИ", font("bold", 14 * s), C.dim, 1, L.left.x + 2 * s, L.left.y + 14 * s)
    for i, c in ipairs(MCATS) do
        local x, y, w, h = cat_rect(L, i)
        local active, hot = win.mcat == c.id, win.hover == "mcat" .. i
        rect(active and C.text or (hot and C.hover or C.panel), active and 0.95 or 0.7, x, y, w, h)
        if active then rect(C.accent, 1, x, y, 4 * s, h) end
        local f = font(active and "bold" or "regular", 19 * s)
        text(c.name, f, active and C.panel or C.text, 1, x + 18 * s, y + (h - f:getHeight()) / 2)
        text(tostring(#missions_in(c.id)), font("regular", 16 * s), active and C.panel or C.mute, 0.8,
            x, y + (h - font("regular", 16 * s):getHeight()) / 2, w - 16 * s, "right")
    end
    -- список миссий
    local list = missions_in(win.mcat or "story")
    text(("Миссий: %d"):format(#list), font("bold", 14 * s), C.dim, 1, L.grid.x + 2 * s, L.top + 14 * s)
    for i, m in ipairs(list) do
        local x, y, w, h = mission_rect(L, i)
        if y + h > L.bottom + 150 * s then break end
        local sel, hot, act = m.id == win.msel, win.hover == "mis" .. i, m.id == win.act_id
        rect(hot and C.hover or C.card, sel and 0.95 or 0.82, x, y, w, h)
        if sel then frame(C.text, 0.9, x, y, w, h, 2 * s) end
        rect(act and C.accent or C.dim, 1, x, y, 4 * s, h)
        local first = m.subs[#m.subs] or m.subs[1]
        local title = first and first.text or ("Миссия " .. m.id)
        text(title, font("bold", 18 * s), C.text, 1, x + 20 * s, y + 12 * s, w - 150 * s)
        text(("Подзадач: %d"):format(#m.subs), font("regular", 14 * s), C.mute, 1, x + 20 * s, y + h - 28 * s)
        if act then
            rect(C.accent, 1, x + w - 118 * s, y + 10 * s, 106 * s, 22 * s, 3 * s)
            text("АКТИВНАЯ", font("bold", 12 * s), C.panel, 1, x + w - 118 * s, y + 13 * s, 106 * s, "center")
        end
        local d = first and dist_m(first)
        if d and not m.removed then text(fmt_dist(d), font("bold", 16 * s), C.text, 0.85, x, y + h - 30 * s, w - 16 * s, "right") end
    end
    if #list == 0 then text("Здесь пусто", font("regular", 20 * s), C.dim, 1, L.grid.x, L.top + 140 * s, L.right.x - L.grid.x, "center") end
    -- подзадачи выбранной
    local r = L.right
    rect(C.panel, 0.86, r.x, r.y, r.w, r.h)
    local m
    for _, x in ipairs(win.missions or {}) do if x.id == win.msel then m = x end end
    if m then
        rect(C.text, 0.95, r.x, r.y, r.w, 64 * s)
        text(m.story and "СЮЖЕТНАЯ МИССИЯ" or "ПОБОЧНАЯ МИССИЯ", font("bold", 22 * s), C.panel, 1, r.x + 22 * s, r.y + 18 * s)
        text(m.removed and "ЗАВЕРШЕНА" or "ПОДЗАДАЧИ", font("bold", 14 * s), m.removed and C.dim or C.accent, 1, r.x + 22 * s, r.y + 84 * s)
        local ft = font("regular", 18 * s)
        for k, rr in ipairs(sub_rects(L, m)) do
            local sb = m.subs[k]
            local x, y, w, h = rr[1], rr[2], rr[3], rr[4]
            if y + h > r.y + r.h then break end
            local act = m.id == win.act_id and sb.index == win.act_sub
            rect(act and C.accent or C.text, act and 0.16 or 0.05, x, y, w, h)
            if act then rect(C.accent, 1, x, y, 4 * s, h) end
            text(("%d."):format(k), font("bold", 18 * s), act and C.accent or C.mute, 1, x + 14 * s, y + 12 * s)
            text(sb.text, ft, C.text, 0.95, x + 46 * s, y + 12 * s, w - 66 * s)
            local d = dist_m(sb)
            if d and not m.removed then text(fmt_dist(d), font("regular", 15 * s), C.mute, 1, x + 46 * s, y + h - 34 * s) end
            if not m.removed and not sb.done then                -- пройденный шаг задания мода — без кнопки
                local bx, by, bw, bh = table.unpack(rr.btn)
                if act then
                    text("ОТСЛЕЖИВАЕТСЯ", font("bold", 13 * s), C.accent, 1, bx - 20 * s, by + 8 * s, bw + 20 * s, "right")
                else
                    local hot = win.hover == "msub" .. k
                    rect(hot and C.accent or C.text, 0.95, bx, by, bw, bh, 3 * s)
                    text("Отслеживать", font("bold", 14 * s), C.panel, 1, bx, by + 7 * s, bw, "center")
                end
            end
        end
    else
        text("Выберите миссию", font("regular", 20 * s), C.dim, 1, r.x, r.y + r.h / 2 - 12 * s, r.w, "center")
    end
    local hx, hy = L.x0, L.H - 54 * s
    hx = key_hint(L, hx, hy, "ЛКМ", "Выбрать")
    hx = key_hint(L, hx, hy, "Q / E", "Вкладки")
    key_hint(L, hx, hy, "Esc", "Закрыть")
end

-- ---------------------------------------------------------------- страница «Торговля / Обыск»
local function trade_layout(L)
    local s = L.s
    local pw = math.floor((L.cw - 520 * s) / 2)
    local h = L.H - 90 * s - L.top
    local left = { x = L.x0, y = L.top, w = pw, h = h }
    local right = { x = L.x0 + L.cw - pw, y = L.top, w = pw, h = h }
    local mid = { x = left.x + pw + 24 * s, y = L.top, w = L.cw - 2 * pw - 48 * s, h = h }
    local cw, ch, gap = 118 * s, 132 * s, 10 * s
    local cols = math.max(1, math.floor((pw - 24 * s + gap) / (cw + gap)))
    local rows = math.max(1, math.floor((h - 110 * s + gap) / (ch + gap)))
    return left, right, mid, { cw = cw, ch = ch, gap = gap, cols = cols, rows = rows }
end
local function tcard_rect(L, side, i)
    local left, right, _, G = trade_layout(L)
    local p = side == "me" and left or right
    local c, r = (i - 1) % G.cols, math.floor((i - 1) / G.cols)
    local gx = p.x + (p.w - (G.cols * (G.cw + G.gap) - G.gap)) / 2
    return gx + c * (G.cw + G.gap), p.y + 96 * L.s + r * (G.ch + G.gap), G.cw, G.ch
end
local function tside_list(side) return side == "me" and (win.mine or {}) or (win.theirs or {}) end
local function tscroll(side) return side == "me" and (win.tsl or 0) or (win.tsr or 0) end
local function tselected()
    if not win.tsel then return nil end
    for _, it in ipairs(tside_list(win.tsel.side)) do if it.sid == win.tsel.sid then return it, win.tsel.side end end
end
local function unit_price(it, side)
    if preview then return side == "them" and (it.price or 10) or math.floor((it.price or 40) * 0.5) end
    if win.mode ~= "trade" then return 0 end
    if side == "them" then return safe(bp.trade.price, win.other, it.sid) or 0 end
    return safe(bp.trade.sell_price, win.other, it.sid) or 0
end
local function trade_buttons(L)
    local _, _, mid = trade_layout(L)
    local s = L.s
    local y = mid.y + mid.h - 210 * s
    local bw = (mid.w - 3 * 10 * s - 40 * s) / 4
    local q = {}
    for k, id in ipairs({ "minus", "plus", "ten", "all" }) do q[id] = { mid.x + 20 * s + (k - 1) * (bw + 10 * s), y, bw, 40 * s } end
    q.deal = { mid.x + 20 * s, mid.y + mid.h - 70 * s, mid.w - 40 * s, 52 * s }
    return q
end
draw_trade = function(L)
    local s = L.s
    local left, right, mid, G = trade_layout(L)
    for _, side in ipairs({ "me", "them" }) do
        local p = side == "me" and left or right
        rect(C.panel, 0.84, p.x, p.y, p.w, p.h)
        rect(C.text, 0.95, p.x, p.y, p.w, 60 * s)
        local title = side == "me" and "ВЫ" or (win.other_name or (win.mode == "trade" and "ТОРГОВЕЦ" or "СОДЕРЖИМОЕ")):upper()
        text(title, font("bold", 20 * s), C.panel, 1, p.x + 18 * s, p.y + 17 * s, p.w - 200 * s)
        local money = side == "me" and win.my_money or win.their_money
        if win.mode == "trade" or side == "me" then
            text(fmt_money(money or 0), font("bold", 20 * s), C.panel, 1, p.x, p.y + 17 * s, p.w - 18 * s, "right")
        end
        if side == "me" then
            local mw = win.max_weight or 0
            text(("Груз %s / %s кг"):format(fmt_kg(win.weight or 0), fmt_kg(mw)), font("regular", 15 * s),
                C.mute, 1, p.x + 18 * s, p.y + 68 * s)
        else
            text(("Предметов: %d"):format(#tside_list(side)), font("regular", 15 * s), C.mute, 1, p.x + 18 * s, p.y + 68 * s)
        end
        local list = tside_list(side)
        local first = tscroll(side) * G.cols
        for i = 1, math.min(G.cols * G.rows, #list - first) do
            local it = list[first + i]
            local x, y, w, h = tcard_rect(L, side, i)
            local sel = win.tsel and win.tsel.side == side and win.tsel.sid == it.sid
            local hot = win.hover == side .. i
            rect(hot and C.hover or C.card, sel and 0.95 or 0.85, x, y, w, h)
            card_marks(it, x, y, w, h, s)
            if sel then frame(C.text, 0.95, x, y, w, h, 2 * s); rect(C.accent, 1, x, y + h - 4 * s, w, 4 * s) end
            if preview then glyph(L, it, x + w / 2, y + 50 * s, 90 * s) end
            local kw = it.class == "upgrade" and it.kit and it.kit.weapon_name
            text(it.name, font("regular", 13 * s), C.text, 0.95, x + 5 * s, y + h - (kw and 46 or 40) * s, w - 10 * s, "center")
            if kw then text("для: " .. kw, font("regular", 11 * s), C.accent, 1, x + 4 * s, y + h - 26 * s, w - 8 * s, "center") end
            if it.count > 1 then text("×" .. it.count, font("bold", 13 * s), C.text, 0.9, x, y + 6 * s, w - 7 * s, "right") end
            if win.mode == "trade" then
                local pr = unit_price(it, side)
                text(pr > 0 and fmt_money(pr) or "—", font("bold", 13 * s), pr > 0 and C.money or C.dim, 1, x + 7 * s, y + 6 * s)
            end
        end
        -- прокрутка: полоса справа и «ещё N» со стрелкой внизу, если не всё помещается
        local rows_total = math.ceil(#list / G.cols)
        local maxs = math.max(0, rows_total - G.rows)
        if maxs > 0 then
            local sc = math.min(tscroll(side), maxs)
            local gy = p.y + 96 * s
            local gh = G.rows * (G.ch + G.gap) - G.gap
            local bx = p.x + p.w - 10 * s
            rect(C.text, 0.12, bx, gy, 4 * s, gh, 2 * s)
            local th = math.max(30 * s, gh * G.rows / rows_total)
            rect(C.accent, 0.95, bx, gy + (gh - th) * sc / maxs, 4 * s, th, 2 * s)
            local hidden = #list - math.min(#list, (sc + G.rows) * G.cols)
            local above = sc * G.cols
            local cx, by = p.x + p.w / 2, p.y + p.h - 34 * s
            if hidden > 0 then
                rect(C.panel, 0.9, p.x + 1, by - 6 * s, p.w - 2, 34 * s)
                local label = ("Ещё %d — колесо мыши"):format(hidden)
                local f = font("bold", 15 * s)
                local tw = f:getWidth(label)
                col(C.accent, 1)
                local ax = cx - tw / 2 - 22 * s
                g.polygon("fill", ax - 7 * s, by + 4 * s, ax + 7 * s, by + 4 * s, ax, by + 13 * s)
                text(label, f, C.text, 0.95, cx - tw / 2, by + 1 * s)
            end
            if above > 0 then
                local ty = p.y + 86 * s
                col(C.accent, 1)
                g.polygon("fill", cx - 8 * s, ty + 2 * s, cx + 8 * s, ty + 2 * s, cx, ty - 7 * s)
            end
        end
    end
    -- середина: выбранный предмет и сделка
    rect(C.panel, 0.9, mid.x, mid.y, mid.w, mid.h)
    local it, side = tselected()
    if it then
        rect(C.text, 0.95, mid.x, mid.y, mid.w, 60 * s)
        text(it.name, font("bold", 20 * s), C.panel, 1, mid.x + 16 * s, mid.y + 17 * s, mid.w - 32 * s)
        text((CLASS_NAME[it.class] or "Предмет"):upper(), font("bold", 13 * s), C.accent, 1, mid.x + 16 * s, mid.y + 72 * s)
        if preview then glyph(L, it, mid.x + mid.w / 2, mid.y + 170 * s, 160 * s) end
        local buying = side == "them"
        local qty = math.max(1, math.min(win.qty or 1, it.count))
        win.qty = qty
        local y = mid.y + 270 * s
        local pr = unit_price(it, side)
        local function line(a, b, c)
            text(a, font("regular", 16 * s), C.mute, 1, mid.x + 20 * s, y)
            text(b, font("bold", 16 * s), c or C.text, 1, mid.x + 20 * s, y, mid.w - 40 * s, "right")
            y = y + 30 * s
        end
        if win.mode == "trade" then
            line(buying and "Цена за штуку" or "Дадут за штуку", pr > 0 and fmt_money(pr) or (buying and "не продаётся" or "не покупает"),
                pr > 0 and C.money or C.warn)
        end
        line("В наличии", tostring(it.count))
        if it.wear then
            local cond = math.max(0, math.min(1, 1 - it.wear / 100))
            line("Состояние", ("%d%%"):format(math.floor(cond * 100 + 0.5)), wear_color(cond))
        end
        if upgrade_text(it) then line("Улучшение", upgrade_text(it), upgrade_color(it)) end
        kit_rows(it, line)
        local kdesc = it.class == "upgrade" and (it.kit or kit_info(it.sid) or {}).desc
        if kdesc then
            local f = font("regular", 15 * s)
            local _, ls = f:getWrap(kdesc, mid.w - 40 * s)
            text(kdesc, f, C.mute, 1, mid.x + 20 * s, y + 4 * s, mid.w - 40 * s)
            y = y + (type(ls) == "table" and #ls or 1) * f:getHeight() + 10 * s
        end
        if it.class == "weapon" or it.class == "ammo" then             -- характеристики, как в инвентаре
            local n = 0
            for _, d in ipairs(preview and DEMO_DESC or (describe(it.sid) or {})) do
                local k = d.key and INV.lower(d.key) or ""
                if d.value ~= "" and k ~= "wear" and n < 5 then line(d.name, d.value); n = n + 1 end
            end
        end
        local mass = preview and 1 or (safe(INV.mass, it.sid) or 0)
        if mass > 0 then line("Масса", fmt_kg(mass * qty) .. " кг") end
        -- количество
        local Q = trade_buttons(L)
        text("КОЛИЧЕСТВО", font("bold", 13 * s), C.dim, 1, mid.x + 20 * s, Q.minus[2] - 56 * s)
        text(tostring(qty), font("bold", 30 * s), C.text, 1, mid.x, Q.minus[2] - 44 * s, mid.w, "center")
        for id, lbl in pairs({ minus = "-", plus = "+", ten = "×10", all = "Всё" }) do
            local x, yy, w, h = table.unpack(Q[id])
            rect(win.hover == "q" .. id and C.hover or C.card, 1, x, yy, w, h, 3 * s)
            frame(C.text, 0.25, x, yy, w, h)
            text(lbl, font("bold", 17 * s), C.text, 1, x, yy + 9 * s, w, "center")
        end
        local total = pr * qty
        if win.mode == "trade" then
            text(buying and "К ОПЛАТЕ" or "ПОЛУЧИТЕ", font("bold", 13 * s), C.dim, 1, mid.x + 20 * s, Q.deal[2] - 64 * s)
            local short = buying and total > (win.my_money or 0)
            text(fmt_money(total), font("bold", 28 * s), short and C.warn or C.money, 1, mid.x, Q.deal[2] - 50 * s, mid.w - 20 * s, "right")
        end
        local label = win.mode == "trade" and (buying and "Купить" or "Продать") or (buying and "Взять" or "Положить")
        local can = win.mode ~= "trade" or (pr > 0 and (not buying or total <= (win.my_money or 0)))
        local x, yy, w, h = table.unpack(Q.deal)
        rect(can and (win.hover == "deal" and C.accent or C.text) or C.hover, can and 0.95 or 0.6, x, yy, w, h, 3 * s)
        text(label .. (qty > 1 and (" ×" .. qty) or ""), font("bold", 20 * s), can and C.panel or C.dim, 1, x, yy + 13 * s, w, "center")
    else
        text(win.mode == "trade" and "Выберите товар\nили свой предмет" or "Выберите предмет", font("regular", 19 * s), C.dim, 1,
            mid.x, mid.y + mid.h / 2 - 24 * s, mid.w, "center")
    end
    if win.tmsg and now() - win.tmsg.t < 3 then
        text(win.tmsg.text, font("bold", 16 * s), win.tmsg.ok and C.money or C.warn, 1, mid.x, mid.y + mid.h + 12 * s, mid.w, "center")
    end
    local hx, hy = L.x0, L.H - 54 * s
    hx = key_hint(L, hx, hy, "ЛКМ", "Выбрать")
    hx = key_hint(L, hx, hy, "2×ЛКМ", win.mode == "trade" and "Купить / продать" or "Взять / положить")
    hx = key_hint(L, hx, hy, "Колесо", "Прокрутка")
    key_hint(L, hx, hy, "Esc", "Закрыть")
    upgrade_legend(L)
end

-- отметки оружия на карточке: рамка цвета улучшения и полоса состояния (100 % − износ) внизу
-- легенда цветов улучшения справа внизу (инвентарь, торговля)
upgrade_legend = function(L)
    local s = L.s
    local f = font("regular", 15 * s)
    local items = { { C_UP_OK, "улучшено исправно" }, { C_UP_RISK, "улучшено с риском поломки" } }
    local x = L.x0 + L.cw
    local y = L.H - 54 * s + 6 * s
    for _, e in ipairs(items) do
        local tw = f:getWidth(e[2])
        x = x - tw
        text(e[2], f, C.mute, 1, x, y)
        x = x - 26 * s
        frame(e[1], 1, x, y + 1 * s, 18 * s, 18 * s, 2 * s)
        x = x - 24 * s
    end
end
card_marks = function(it, x, y, w, h, s)
    local uc = upgrade_color(it)
    if uc then
        frame(uc, 1, x + 2 * s, y + 2 * s, w - 4 * s, h - 4 * s, 2 * s)
        rect(uc, 1, x + 2 * s, y + h - 30 * s, 4 * s, 22 * s)
    end
    if it.wear then
        local cond = math.max(0, math.min(1, 1 - it.wear / 100))
        local bx, by, bw = x + 10 * s, y + h - 10 * s, w - 20 * s
        rect(C.text, 0.15, bx, by, bw, 3 * s)
        rect(wear_color(cond), 0.95, bx, by, bw * cond, 3 * s)
    end
end

-- ---------------------------------------------------------------- страница «Модификация»
local function mod_layout(L)
    local s = L.s
    local h = L.H - 90 * s - L.top
    local left = { x = L.x0, y = L.top, w = 360 * s, h = h }
    local right = { x = L.x0 + L.cw - 420 * s, y = L.top, w = 420 * s, h = h }
    local mid = { x = left.x + left.w + 24 * s, y = L.top, h = h }
    mid.w = right.x - 24 * s - mid.x
    return left, mid, right
end
local function uweapon_rect(L, i)
    local left = mod_layout(L)
    return left.x, left.y + 40 * L.s + (i - 1) * 92 * L.s, left.w, 84 * L.s
end
local function ukit_rect(L, i)
    local _, _, right = mod_layout(L)
    return right.x, right.y + 40 * L.s + (i - 1) * 78 * L.s, right.w, 70 * L.s
end
local function uslot_rect(L, k)
    local _, mid = mod_layout(L)
    local sw = (mid.w - 40 * L.s - 4 * 10 * L.s) / 5
    return mid.x + 20 * L.s + (k - 1) * (sw + 10 * L.s), mid.y + mid.h - 250 * L.s, sw, 96 * L.s
end
local function ubtn_rects(L)
    local _, mid = mod_layout(L)
    local bw = (mid.w - 50 * L.s) / 2
    local y = mid.y + mid.h - 76 * L.s
    return { apply = { mid.x + 20 * L.s, y, bw, 56 * L.s }, strip = { mid.x + 30 * L.s + bw, y, bw, 56 * L.s } }
end
draw_mod = function(L)
    local s = L.s
    local left, mid, right = mod_layout(L)
    -- оружие Сола
    text("ВАШЕ ОРУЖИЕ", font("bold", 14 * s), C.dim, 1, left.x + 2 * s, left.y + 10 * s)
    for i, it in ipairs(win.uweapons or {}) do
        local x, y, w, h = uweapon_rect(L, i)
        if y + h > left.y + left.h then break end
        local sel, hot = it.sid == win.uw, win.hover == "uw" .. i
        rect(sel and C.text or (hot and C.hover or C.panel), sel and 0.95 or 0.8, x, y, w, h)
        card_marks(it, x, y, w, h, s)
        if preview then glyph(L, it, x + 50 * s, y + h / 2, 70 * s) end
        text(it.name, font("bold", 17 * s), sel and C.panel or C.text, 1, x + 104 * s, y + 14 * s, w - 116 * s)
        local ut = upgrade_text(it)
        text(ut or "не улучшено", font("regular", 14 * s), ut and (upgrade_color(it)) or (sel and C.dim or C.mute), 1, x + 104 * s, y + 42 * s, w - 116 * s)
    end
    if #(win.uweapons or {}) == 0 then text("Нет оружия для улучшения", font("regular", 17 * s), C.dim, 1, left.x, left.y + 80 * s, left.w, "center") end
    -- середина
    rect(C.panel, 0.88, mid.x, mid.y, mid.w, mid.h)
    local w = win.uw and item_by_sid(win.uw)
    local master = win.uwho and win.uwho ~= 0x20
    rect(C.text, 0.95, mid.x, mid.y, mid.w, 64 * s)
    text(w and w.name or "Выберите оружие", font("bold", 24 * s), C.panel, 1, mid.x + 20 * s, mid.y + 16 * s, mid.w - 300 * s)
    text(win.uwho_name or "", font("bold", 16 * s), C.panel, 0.8, mid.x, mid.y + 22 * s, mid.w - 20 * s, "right")
    if w then
        if preview then glyph(L, w, mid.x + mid.w / 2, mid.y + 150 * s, 170 * s) end
        -- условия работы
        local cy = mid.y + 240 * s
        local chance = win.uchance or 1
        local cc = chance >= 0.99 and C.money or (chance >= 0.75 and C.accent or C.warn)
        rect(cc, 0.14, mid.x + 14 * s, cy, mid.w - 28 * s, 46 * s)
        rect(cc, 1, mid.x + 14 * s, cy, 4 * s, 46 * s)
        text(master and "РАБОТАЕТ МАСТЕР" or "СВОИМИ РУКАМИ", font("bold", 13 * s), cc, 1, mid.x + 28 * s, cy + 5 * s)
        local cond = master and ("без риска · " .. fmt_money(win.uprice or 0))
            or (("удача %d%% — иначе можно испортить"):format(math.floor(chance * 100 + 0.5)))
        text(cond, font("bold", 17 * s), C.text, 1, mid.x + 28 * s, cy + 21 * s, mid.w - 56 * s)
        -- уровни характеристик
        local ly = cy + 62 * s
        text("ХАРАКТЕРИСТИКИ", font("bold", 13 * s), C.dim, 1, mid.x + 20 * s, ly)
        ly = ly + 22 * s
        for _, lv in ipairs(win.ulevels or {}) do
            if ly > select(2, uslot_rect(L, 1)) - 60 * s then break end
            text(lv.name, font("regular", 17 * s), C.text, 1, mid.x + 24 * s, ly)
            for p = 1, 4 do
                local px = mid.x + mid.w - 24 * s - (5 - p) * 30 * s
                local on = (lv.level or 0) >= p
                rect(on and (p >= 3 and C_UP_OK or C_UP_RISK) or C.text, on and 1 or 0.12, px, ly + 5 * s, 24 * s, 10 * s, 2 * s)
            end
            ly = ly + 30 * s
        end
        -- слоты наборов
        local sx, sy = uslot_rect(L, 1)
        text(("НАБОРЫ ДЛЯ УСТАНОВКИ (%d/5)"):format(#(win.ukits or {})), font("bold", 13 * s), C.dim, 1, sx, sy - 24 * s)
        for k = 1, 5 do
            local x, y, ww, h = uslot_rect(L, k)
            local kit = win.ukits[k] and item_by_sid(win.ukits[k])
            local hot = win.hover == "us" .. k
            rect(hot and C.hover or C.card, 0.95, x, y, ww, h)
            frame(C.text, kit and 0.5 or 0.15, x, y, ww, h)
            if kit then
                if preview then glyph(L, kit, x + ww / 2, y + 36 * s, 50 * s) end
                text(kit.name, font("regular", 13 * s), C.text, 1, x + 4 * s, y + h - 24 * s, ww - 8 * s, "center")
            else
                text("+", font("bold", 26 * s), C.dim, 1, x, y + h / 2 - 18 * s, ww, "center")
            end
        end
        -- кнопки
        local B = ubtn_rects(L)
        local can = #(win.ukits or {}) > 0 and (not master or (win.money or 0) >= (win.uprice or 0))
        local x, y, ww, h = table.unpack(B.apply)
        rect(can and (win.hover == "uapply" and C.accent or C.text) or C.hover, can and 0.95 or 0.6, x, y, ww, h, 3 * s)
        text(master and ("Улучшить — " .. fmt_money(win.uprice or 0)) or "Улучшить", font("bold", 19 * s), can and C.panel or C.dim, 1, x, y + 16 * s, ww, "center")
        local up = (w.ulevel or 0) > 0
        x, y, ww, h = table.unpack(B.strip)
        rect(win.hover == "ustrip" and C.hover or C.card, 0.95, x, y, ww, h, 3 * s)
        frame(C.text, up and 0.5 or 0.15, x, y, ww, h)
        text("Снять улучшения", font("regular", 18 * s), C.text, up and 1 or 0.4, x, y + 17 * s, ww, "center")
    end
    -- наборы
    rect(C.panel, 0.84, right.x, right.y, right.w, right.h)
    text("НАБОРЫ ДЛЯ ЭТОГО ОРУЖИЯ", font("bold", 14 * s), C.dim, 1, right.x + 16 * s, right.y + 12 * s)
    local list = win.ukitlist or {}
    for i, it in ipairs(list) do
        local x, y, ww, h = ukit_rect(L, i)
        if y + h > right.y + right.h then break end
        local chosen = false
        for _, sid in ipairs(win.ukits or {}) do if sid == it.sid then chosen = true end end
        local hot = win.hover == "uk" .. i
        rect(chosen and C.accent or (hot and C.hover or C.card), chosen and 0.18 or 0.95, x + 10 * s, y, ww - 20 * s, h)
        if chosen then rect(C.accent, 1, x + 10 * s, y, 4 * s, h) end
        if preview then glyph(L, it, x + 50 * s, y + h / 2, 50 * s) end
        text(it.name, font("bold", 17 * s), C.text, 1, x + 92 * s, y + 10 * s, ww - 150 * s)
        text("Улучшает: " .. table.concat(it.params or {}, ", "), font("regular", 14 * s), C.mute, 1, x + 92 * s, y + 38 * s, ww - 110 * s)
        if it.count > 1 then text("×" .. it.count, font("bold", 14 * s), C.text, 0.9, x, y + 10 * s, ww - 22 * s, "right") end
    end
    if #list == 0 then
        text(w and "Подходящих наборов нет.\nКупите их у торговца оружием." or "", font("regular", 17 * s), C.dim, 1, right.x, right.y + 120 * s, right.w, "center")
    end
    if win.umsg and now() - win.umsg.t < 4 then
        text(win.umsg.text, font("bold", 17 * s), win.umsg.ok and C.money or C.warn, 1, mid.x, mid.y + mid.h + 10 * s, mid.w, "center")
    end
    local hx, hy = L.x0, L.H - 54 * s
    hx = key_hint(L, hx, hy, "ЛКМ", "Выбрать / добавить набор")
    hx = key_hint(L, hx, hy, "ПКМ", "Убрать набор")
    key_hint(L, hx, hy, "Esc", "Закрыть")
    upgrade_legend(L)
end

-- ---------------------------------------------------------------- страница «Карта»
local function map_layout(L)
    local s = L.s
    local side = { w = 380 * s, y = L.top, h = L.H - 90 * s - L.top }
    side.x = L.x0 + L.cw - side.w
    local area = { x = L.x0, y = L.top, w = side.x - 24 * s - L.x0, h = side.h }
    local vw, vh = 752, 541                                      -- пропорции видимой части карты игры
    local k = math.min(area.w / vw, area.h / vh)
    local map = { w = vw * k, h = vh * k }
    map.x = area.x + (area.w - map.w) / 2
    map.y = area.y + (area.h - map.h) / 2
    return map, side
end
-- точка экрана -> координаты окна игры 800×600 (карта игры в K.map.rect) или nil, если не над картой
local function map_virtual(L, mx, my)
    local map = map_layout(L)
    if mx < map.x or my < map.y or mx >= map.x + map.w or my >= map.y + map.h then return nil end
    local r = bp.known.map.rect
    return r[1] + (mx - map.x) / map.w * (r[3] - r[1]), r[2] + (my - map.y) / map.h * (r[4] - r[2])
end
local function map_clear_rect(L)
    local _, side = map_layout(L)
    return side.x + 16 * L.s, side.y + 150 * L.s, side.w - 32 * L.s, 44 * L.s
end
draw_map = function(L)
    local s = L.s
    local map, side = map_layout(L)
    rect({ 0, 0, 0 }, 0.6, map.x - 6 * s, map.y - 6 * s, map.w + 12 * s, map.h + 12 * s)
    if preview then
        rect({ 0.55, 0.47, 0.33 }, 1, map.x, map.y, map.w, map.h)
        text("Карта игры (в игре — настоящая)", font("bold", 24 * s), { 0.25, 0.2, 0.12 }, 1, map.x, map.y + map.h / 2 - 14 * s, map.w, "center")
    else
        local ok, img, quad = pcall(bp.map.image)
        if not ok and not win.map_err then win.map_err = true; log.error("[modern_ui] карта: " .. tostring(img)) end
        if ok and img and not quad and not win.map_err then
            win.map_err = true
            log.warn("[modern_ui] карта: текстура FULLMAP ещё пустая (игра не нарисовала карту)")
        end
        if ok and img and quad then
            local _, _, qw, qh = quad:getViewport()
            g.setColor(1, 1, 1, 1)
            g.draw(img, quad, map.x, map.y, 0, map.w / qw, map.h / qh)
        end
    end
    -- метки модов (bp.map.markers): значок и подпись поверх карты (в подробном виде масштаб другой — не рисуем)
    if not win.zoomed then
        local marks = preview and { { x = 0, z = 0, icon = "thief_marker.png", label = "Угонщик", demo = true } }
            or (safe(bp.map.markers) or {})
        local r = bp.known.map.rect
        g.setScissor(map.x, map.y, map.w, map.h)
        for _, mk in ipairs(marks) do
            local ok, vx, vy = pcall(bp.map.world_to_view, mk.x, mk.z)
            if mk.demo then ok, vx, vy = true, 300, 260 end
            if ok and vx then
                local sx = map.x + (vx - r[1]) / (r[3] - r[1]) * map.w
                local sy = map.y + (vy - r[2]) / (r[4] - r[2]) * map.h
                local sz = 24 * s
                if not draw_mod_icon(mk, sx, sy, sz, 1) then col(C.accent, 1); g.circle("fill", sx, sy, sz * 0.3) end
                if mk.label and mk.label ~= "" then
                    local f = font("bold", 11 * s)
                    local tw = f:getWidth(mk.label) + 10 * s
                    rect(C.panel, 0.8, sx - tw / 2, sy + sz * 0.55, tw, f:getHeight() + 4 * s, 3 * s)
                    text(mk.label, f, C.text, 1, sx - tw / 2, sy + sz * 0.55 + 2 * s, tw, "center")
                end
            end
        end
        g.setScissor()
    end
    frame(C.text, 0.25, map.x, map.y, map.w, map.h)
    -- края карты: при наведении — стрелка сдвига (как курсор-стрелка у игры)
    local e = win.edge
    if e and (e[1] ~= 0 or e[2] ~= 0) then
        local cx, cy = map.x + map.w / 2 + e[1] / 17 * (map.w / 2 - 40 * s), map.y + map.h / 2 + e[2] / 17 * (map.h / 2 - 40 * s)
        local ang = math.atan(e[2], e[1])
        local r = 22 * s
        col(C.accent, 0.95)
        g.polygon("fill", cx + math.cos(ang) * r, cy + math.sin(ang) * r,
            cx + math.cos(ang + 2.5) * r, cy + math.sin(ang + 2.5) * r, cx + math.cos(ang - 2.5) * r, cy + math.sin(ang - 2.5) * r)
    end
    if win.mapmsg and now() - win.mapmsg.t < 2.5 then
        rect(C.panel, 0.85, map.x + map.w / 2 - 160 * s, map.y + map.h - 52 * s, 320 * s, 36 * s, 3 * s)
        text(win.mapmsg.text, font("bold", 16 * s), C.text, 1, map.x + map.w / 2 - 160 * s, map.y + map.h - 44 * s, 320 * s, "center")
    end
    if win.zoomed then
        rect(C.panel, 0.85, map.x + 12 * s, map.y + 12 * s, 260 * s, 34 * s, 3 * s)
        text("Подробно — ЛКМ, чтобы вернуться", font("bold", 15 * s), C.accent, 1, map.x + 24 * s, map.y + 20 * s)
    end
    -- боковая панель
    rect(C.panel, 0.86, side.x, side.y, side.w, side.h)
    text("МАРШРУТ", font("bold", 14 * s), C.accent, 1, side.x + 16 * s, side.y + 16 * s)
    local n = #(win.route or {})
    text(n > 0 and ("Точек маршрута: %d"):format(n) or "Маршрут не проложен", font("regular", 17 * s), C.text, 1, side.x + 16 * s, side.y + 42 * s, side.w - 32 * s)
    text("ПКМ по карте — поставить точку; ПКМ по точке — убрать, по последней — сбросить маршрут. Первая точка — цель компаса.",
        font("regular", 14 * s), C.mute, 1, side.x + 16 * s, side.y + 72 * s, side.w - 32 * s)
    local x, y, w, h = map_clear_rect(L)
    rect(n > 0 and (win.hover == "mclear" and C.hover or C.card) or C.panel, 0.95, x, y, w, h, 3 * s)
    frame(C.text, n > 0 and 0.5 or 0.15, x, y, w, h)
    text("Очистить маршрут", font("regular", 17 * s), C.text, n > 0 and 1 or 0.4, x, y + 11 * s, w, "center")
    -- активная цель
    local ty = y + h + 34 * s
    text("ЦЕЛЬ", font("bold", 14 * s), C.accent, 1, side.x + 16 * s, ty)
    local cur, curm
    for _, m in ipairs(win.missions or {}) do
        if m.id == win.act_id then curm = m; for _, sb in ipairs(m.subs) do if sb.index == win.act_sub then cur = sb end end end
    end
    if cur then
        local f = font("regular", 17 * s)
        text(cur.text, f, C.text, 1, side.x + 16 * s, ty + 26 * s, side.w - 32 * s)
        local _, lines = f:getWrap(cur.text, side.w - 32 * s)
        local d = dist_m(cur)
        text(d and ("До цели: " .. fmt_dist(d)) or "", font("bold", 17 * s), C.accent, 1, side.x + 16 * s,
            ty + 32 * s + (type(lines) == "table" and #lines or 1) * f:getHeight())
    else
        text("Нет активной миссии", font("regular", 17 * s), C.dim, 1, side.x + 16 * s, ty + 26 * s)
    end
    -- легенда
    local ly = side.y + side.h - 150 * s
    text("НА КАРТЕ", font("bold", 14 * s), C.dim, 1, side.x + 16 * s, ly)
    local function leg(c, label, k)
        local yy = ly + 26 * s + k * 28 * s
        rect(c, 1, side.x + 18 * s, yy + 4 * s, 14 * s, 14 * s, 7 * s)
        text(label, font("regular", 16 * s), C.text, 0.9, side.x + 42 * s, yy)
    end
    leg({ 1, 0.85, 0.1 }, "Сол (жёлтая стрелка)", 0)
    leg({ 0.9, 0.2, 0.2 }, "Цель миссии / маршрут", 1)
    leg({ 0.3, 0.75, 0.3 }, "Флажки на карте", 2)
    local hx, hy = L.x0, L.H - 54 * s
    hx = key_hint(L, hx, hy, "Мышь у края", "Сдвиг карты")
    hx = key_hint(L, hx, hy, "ЛКМ", win.zoomed and "Вернуться" or "Подробно")
    hx = key_hint(L, hx, hy, "ПКМ", "Точка маршрута")
    hx = key_hint(L, hx, hy, "Стрелки", "Сдвиг")
    hx = key_hint(L, hx, hy, "Q / E", "Вкладки")
    key_hint(L, hx, hy, "Esc", "Закрыть")
end

-- ---------------------------------------------------------------- страница «Такси»
local function taxi_layout(L)
    local map, side = map_layout(L)
    return map, side
end
-- точка такси -> экран (над картой) или nil
local function taxi_screen(L, p)
    local map = taxi_layout(L)
    local vx, vy
    if preview then
        vx, vy = 200 + p.smid * 120, 160 + (p.smid % 3) * 110
    else
        if not win.ppos then return nil end
        local K = bp.known.map
        local sx, sy = 0, 0
        local ok, a, b = pcall(bp.map.shift)
        if ok then sx, sy = a, b end
        vx = K.center[1] - sx + (p.x - win.ppos.x) / K.cell * K.cell_px
        vy = K.center[2] - sy - (p.z - win.ppos.z) / K.cell * K.cell_px
    end
    local r = bp.known.map.rect
    local x = map.x + (vx - r[1]) / (r[3] - r[1]) * map.w
    local y = map.y + (vy - r[2]) / (r[4] - r[2]) * map.h
    local m = 16 * L.s
    local cx = math.max(map.x + m, math.min(map.x + map.w - m, x))
    local cy = math.max(map.y + m, math.min(map.y + map.h - m, y))
    return cx, cy, (cx ~= x or cy ~= y), x, y, vx, vy
end
-- сдвинуть карту так, чтобы точка оказалась в середине
local function taxi_center_on(L, p)
    if preview then return end
    local _, _, out, _, _, vx, vy = taxi_screen(L, p)
    if not out or not vx then return end
    local c = bp.known.map.center
    local ok, err = pcall(bp.map.pan, math.floor(vx - c[1]), math.floor(vy - c[2]))
    if not ok then log.error("[modern_ui] такси: " .. tostring(err)) end
    win.map_dirty = now()
end
local TAXI_ROW = 52                -- высота строки списка, px при 1080p
local function taxi_row_rect(L, i)        -- i — строка на экране (1..)
    local _, side = taxi_layout(L)
    return side.x + 12 * L.s, side.y + 46 * L.s + (i - 1) * (TAXI_ROW + 4) * L.s, side.w - 24 * L.s, TAXI_ROW * L.s
end
local function taxi_btn_rect(L, k)            -- 1 — «Поехать», 2 — «Отказаться»
    local _, side = taxi_layout(L)
    local s = L.s
    return side.x + 12 * s, side.y + side.h - (k == 1 and 120 or 62) * s, side.w - 24 * s, 50 * s
end
local function taxi_max_rows(L)
    local _, side = taxi_layout(L)
    return math.max(1, math.floor((side.h - 46 * L.s - 150 * L.s) / ((TAXI_ROW + 4) * L.s)))
end
local function taxi_selected()
    for _, p in ipairs(win.taxi or {}) do if p.smid == win.taxi_sel then return p end end
end
local function taxi_go()
    local p = taxi_selected()
    if not p then return end
    if p.price > (win.money or 0) then win.mapmsg = { text = "Не хватает денег", t = now() }; return end
    if not preview then
        local ok, err = pcall(bp.taxi.go, p.smid)
        if not ok then log.error("[modern_ui] такси: " .. tostring(err)); return end
    else bp.message(("Такси: точка %d за ₱%d"):format(p.n, p.price)) end
    win.taxi_done = true
    close_window()
end
draw_taxi = function(L)
    local s = L.s
    local map, side = taxi_layout(L)
    rect({ 0, 0, 0 }, 0.6, map.x - 6 * s, map.y - 6 * s, map.w + 12 * s, map.h + 12 * s)
    if preview then
        rect({ 0.55, 0.47, 0.33 }, 1, map.x, map.y, map.w, map.h)
    else
        local ok, img, quad = pcall(bp.map.image)
        if ok and img and quad then
            local _, _, qw, qh = quad:getViewport()
            g.setColor(1, 1, 1, 1)
            g.draw(img, quad, map.x, map.y, 0, map.w / qw, map.h / qh)
        end
    end
    frame(C.text, 0.25, map.x, map.y, map.w, map.h)
    local e = win.edge
    if e and (e[1] ~= 0 or e[2] ~= 0) then
        local cx, cy = map.x + map.w / 2 + e[1] / 17 * (map.w / 2 - 40 * s), map.y + map.h / 2 + e[2] / 17 * (map.h / 2 - 40 * s)
        local ang, r = math.atan(e[2], e[1]), 22 * s
        col(C.accent, 0.95)
        g.polygon("fill", cx + math.cos(ang) * r, cy + math.sin(ang) * r,
            cx + math.cos(ang + 2.5) * r, cy + math.sin(ang + 2.5) * r, cx + math.cos(ang - 2.5) * r, cy + math.sin(ang - 2.5) * r)
    end
    -- точки такси на карте: кружок с номером, цена под ним (красная — не хватает денег)
    for _, p in ipairs(win.taxi or {}) do
        local x, y, out, rx, ry = taxi_screen(L, p)
        if x then
            local sel, hot = p.smid == win.taxi_sel, win.hover == "tm" .. p.n or win.hover == "tr" .. p.n
            local afford = p.price <= (win.money or 0)
            local r = (sel and 11 or 9) * s
            local fill = sel and C.accent or (hot and C.text or { 0.98, 0.84, 0.1 })
            if out then                                       -- за краем видимой части: стрелка наружу
                local ang = math.atan(ry - y, rx - x)
                local ax, ay = x + math.cos(ang) * (r + 4 * s), y + math.sin(ang) * (r + 4 * s)
                col(fill, 0.95)
                g.polygon("fill", ax + math.cos(ang) * 7 * s, ay + math.sin(ang) * 7 * s,
                    ax + math.cos(ang + 2.2) * 6 * s, ay + math.sin(ang + 2.2) * 6 * s, ax + math.cos(ang - 2.2) * 6 * s, ay + math.sin(ang - 2.2) * 6 * s)
            end
            rect({ 0, 0, 0 }, 0.55, x - r - 1.5 * s, y - r - 1.5 * s, (r + 1.5 * s) * 2, (r + 1.5 * s) * 2, r + 1.5 * s)
            rect(fill, out and 0.8 or 1, x - r, y - r, r * 2, r * 2, r)
            local fn = font("bold", 11 * s)
            text(tostring(p.n), fn, C.panel, 1, x - r, y - fn:getHeight() / 2, r * 2, "center")
            if not out or sel or hot then
                local pt = "₱" .. p.price
                local f = font("bold", 12 * s)
                local tw = f:getWidth(pt) + 8 * s
                local tx = x + r + 3 * s
                if tx + tw > map.x + map.w then tx = x - r - 3 * s - tw end
                rect(C.panel, 0.8, tx, y - 8 * s, tw, 16 * s, 3 * s)
                text(pt, f, afford and C.money or C.warn, 1, tx, y - f:getHeight() / 2, tw, "center")
            end
        end
    end
    if win.mapmsg and now() - win.mapmsg.t < 2.5 then
        rect(C.panel, 0.85, map.x + map.w / 2 - 160 * s, map.y + map.h - 52 * s, 320 * s, 36 * s, 3 * s)
        text(win.mapmsg.text, font("bold", 16 * s), C.warn, 1, map.x + map.w / 2 - 160 * s, map.y + map.h - 44 * s, 320 * s, "center")
    end
    -- список точек
    rect(C.panel, 0.86, side.x, side.y, side.w, side.h)
    text("КУДА ЕДЕМ", font("bold", 14 * s), C.accent, 1, side.x + 16 * s, side.y + 16 * s)
    local pts = win.taxi or {}
    if #pts == 0 then text("Таксист никуда не едет", font("regular", 17 * s), C.dim, 1, side.x + 16 * s, side.y + 52 * s) end
    local rows = taxi_max_rows(L)
    win.taxi_scroll = math.max(0, math.min(math.max(0, #pts - rows), win.taxi_scroll or 0))
    for i = 1, math.min(#pts - win.taxi_scroll, rows) do
        local p = pts[i + win.taxi_scroll]
        local x, y, w, h = taxi_row_rect(L, i)
        local sel, hot = p.smid == win.taxi_sel, win.hover == "tr" .. p.n or win.hover == "tm" .. p.n
        rect(sel and C.text or (hot and C.hover or C.card), sel and 0.95 or 0.8, x, y, w, h)
        if sel then rect(C.accent, 1, x, y, 4 * s, h) end
        local fg = sel and C.panel or C.text
        rect(sel and C.accent or { 0.98, 0.84, 0.1 }, 1, x + 14 * s, y + h / 2 - 13 * s, 26 * s, 26 * s, 13 * s)
        text(tostring(p.n), font("bold", 15 * s), C.panel, 1, x + 14 * s, y + h / 2 - 9 * s, 26 * s, "center")
        text(("Точка %d"):format(p.n), font("bold", 17 * s), fg, 1, x + 52 * s, y + 6 * s)
        text(p.dist and ("до неё " .. fmt_dist(p.dist)) or "", font("regular", 14 * s), sel and C.panel or C.mute, 0.9, x + 52 * s, y + 28 * s)
        local afford = p.price <= (win.money or 0)
        text("₱" .. p.price, font("bold", 19 * s), afford and (sel and { 0.1, 0.45, 0.15 } or C.money) or C.warn, 1, x, y + 14 * s, w - 14 * s, "right")
    end
    if #pts > rows then                                        -- полоса прокрутки списка
        local x0, y0 = taxi_row_rect(L, 1)
        local _, y1, _, h1 = taxi_row_rect(L, rows)
        local th = y1 + h1 - y0
        local bh = math.max(24 * s, th * rows / #pts)
        local by = y0 + (th - bh) * win.taxi_scroll / (#pts - rows)
        rect(C.text, 0.1, side.x + side.w - 8 * s, y0, 3 * s, th)
        rect(C.accent, 0.9, side.x + side.w - 8 * s, by, 3 * s, bh)
        text(("Всего точек: %d — колесо мыши листает"):format(#pts), font("regular", 13 * s), C.mute, 1,
            side.x + 16 * s, y1 + h1 + 8 * s)
    end
    local p = taxi_selected()
    local can = p and p.price <= (win.money or 0)
    local x, y, w, h = taxi_btn_rect(L, 1)
    rect(can and (win.hover == "tgo" and C.hover or C.accent) or C.panel, can and 1 or 0.6, x, y, w, h, 3 * s)
    text(p and ("Поехать за ₱" .. p.price) or "Выберите точку", font("bold", 18 * s), can and C.panel or C.dim, 1,
        x, y + (h - font("bold", 18 * s):getHeight()) / 2, w, "center")
    x, y, w, h = taxi_btn_rect(L, 2)
    rect(win.hover == "tcancel" and C.hover or C.card, 0.95, x, y, w, h, 3 * s)
    frame(C.text, 0.35, x, y, w, h)
    text("Отказаться", font("bold", 17 * s), C.text, 1, x, y + (h - font("bold", 17 * s):getHeight()) / 2, w, "center")
    local hx, hy = L.x0, L.H - 54 * s
    hx = key_hint(L, hx, hy, "ЛКМ", "Выбрать точку")
    hx = key_hint(L, hx, hy, "2×ЛКМ / Enter", "Поехать")
    hx = key_hint(L, hx, hy, "Мышь у края", "Сдвиг карты")
    hx = key_hint(L, hx, hy, "Колесо", "Список")
    key_hint(L, hx, hy, "Esc", "Отказаться")
end


-- ---------------------------------------------------------------- состояние тела (как фигурка HUD игры)
-- bp.player.body_parts(): доли 0..1 по частям; цвет — как у игры: зелёный, жёлтый, красный
local function body_color(v)
    if v >= 0.66 then return { 0.35, 0.82, 0.38 } elseif v >= 0.33 then return { 0.96, 0.78, 0.2 } end
    return { 0.95, 0.27, 0.22 }
end
-- куски фигурки в атласе (x, y, ширина, высота) и их место (ox, oy) — из кода игры
local BODY_PIECES = {
    { part = "head",  x = 52, y = 151, w = 11, h = 16, ox = 10, oy = 0 },
    { part = "torso", x = 48, y = 167, w = 19, h = 29, ox = 6,  oy = 16 },
    { part = "hand1", x = 42, y = 168, w = 6,  h = 38, ox = 0,  oy = 17 },
    { part = "hand2", x = 67, y = 168, w = 6,  h = 38, ox = 25, oy = 17 },
    { part = "leg1",  x = 47, y = 196, w = 10, h = 48, ox = 5,  oy = 45 },
    { part = "leg2",  x = 58, y = 196, w = 10, h = 48, ox = 16, oy = 45 },
}
local body_img
local function body_atlas()
    if body_img == nil then
        local ok, img = pcall(g.newImage, "game:TEXTURES/HUD/hud3_g.tga")
        body_img = ok and img or false
        if ok then
            for _, pc in ipairs(BODY_PIECES) do pc.quad = g.newQuad(pc.x, pc.y, pc.w, pc.h, img:getDimensions()) end
        end
    end
    return body_img or nil
end
local function draw_body(L)
    local b = win.body
    if not b then return end
    local s = L.s
    local _, cy, _, ch = cat_rect(L, #CATS)
    local top = cy + ch + 26 * s
    local bottom = L.left.y + L.left.h
    if bottom - top < 170 * s then return end                 -- места мало (маленький экран)
    rect(C.panel, 0.7, L.left.x, top, L.left.w, bottom - top)
    text("СОСТОЯНИЕ", font("bold", 14 * s), C.dim, 1, L.left.x + 14 * s, top + 12 * s)
    -- силуэт игры: белые куски фигурки из атласа hud\hud3_g.tga (как фигурка HUD, Xenus+0x171B0), каждый —
    -- цветом своей части
    local img = body_atlas()
    local k = math.min(1.7, (bottom - top - 56 * s) / (100 * s))
    local u = s * k
    local fx, fy = L.left.x + 16 * s, top + 38 * s
    if img then
        for _, pc in ipairs(BODY_PIECES) do
            local c = body_color(b[pc.part] or 0)
            g.setColor(c[1], c[2], c[3], 1)
            g.draw(img, pc.quad, fx + pc.ox * u, fy + pc.oy * u, 0, u, u)
        end
    end
    -- справа: проценты по частям (у пар — худшая)
    local rows = {
        { "Голова", b.head }, { "Торс", b.torso },
        { "Руки", math.min(b.hand1 or 1, b.hand2 or 1) }, { "Ноги", math.min(b.leg1 or 1, b.leg2 or 1) },
    }
    local tx, tw = L.left.x + 104 * s, L.left.w - 116 * s
    local ty = fy
    local fl, fv = font("regular", 15 * s), font("bold", 15 * s)
    local worst = 1
    for _, r in ipairs(rows) do
        local v = r[2] or 0
        worst = math.min(worst, v)
        text(r[1], fl, C.mute, 1, tx, ty)
        text(("%d%%"):format(math.floor(v * 100 + 0.5)), fv, body_color(v), 1, tx, ty, tw, "right")
        ty = ty + 26 * s
    end
    ty = ty + 8 * s
    text("Здоровье", fl, C.mute, 1, tx, ty)
    text(win.hp and tostring(math.floor(win.hp + 0.5)) or "?", font("bold", 20 * s), C.text, 1, tx, ty - 3 * s, tw, "right")
    if worst < 0.5 then
        local f = font("bold", 14 * s)
        local blink = 0.6 + 0.4 * math.abs(math.sin(now() * 3))
        text("НУЖНО ЛЕЧЕНИЕ", f, C.warn, blink, L.left.x + 14 * s, bottom - 28 * s, L.left.w - 28 * s, "center")
    end
end

local function draw_window()
    local L = layout()
    local s, W, H = L.s, L.W, L.H
    local t = now()
    local fade = math.min(1, (t - win.opened) / 0.15)
    -- фон: затемнение и лёгкая виньетка
    rect({ 0, 0, 0 }, 0.72 * fade, 0, 0, W, H)
    rect({ 0, 0, 0 }, 0.25 * fade, 0, 0, W, L.top - 10 * s)
    -- заголовок, деньги, груз
    local title = TITLES[win.page] or ""
    if win.page == 2 and win.uwho and win.uwho ~= 0x20 then title = "МАСТЕРСКАЯ" end
    if win.page == 7 then title = (win.mode == "trade" and "ТОРГОВЛЯ" or "ОБЫСК") end
    if win.page == TAXI then
        title = "ТАКСИ"
        text(title, font("bold", 46 * s), C.text, fade, L.x0, L.head_y)
        text("Куда поедем? Цена — от расстояния", font("regular", 18 * s), C.mute, fade, L.x0 + 4 * s, L.head_y + 56 * s)
        text(fmt_money(win.money or 0), font("bold", 34 * s), C.money, fade, L.x0 + L.cw - 600 * s, L.head_y + 4 * s, 600 * s, "right")
        draw_taxi(L)
        return
    end
    text(title, font("bold", 46 * s), C.text, fade, L.x0, L.head_y)
    local name = not preview and safe(function() return bp.entity.sid_name(bp.entity.sid(bp.player.ptr())) end) or "Сол Майерс"
    text(name or "", font("regular", 18 * s), C.mute, fade, L.x0 + 4 * s, L.head_y + 56 * s)
    local right = L.x0 + L.cw
    text(fmt_money(win.money or 0), font("bold", 34 * s), C.money, fade, right - 600 * s, L.head_y + 4 * s, 600 * s, "right")
    local mw = win.max_weight or 0
    local frac = mw > 0 and math.min(1, (win.weight or 0) / mw) or 0
    local over = mw > 0 and (win.weight or 0) > mw
    local wl = ("Груз  %s / %s кг"):format(fmt_kg(win.weight or 0), fmt_kg(mw))
    text(wl, font("regular", 17 * s), over and C.warn or C.mute, fade, right - 600 * s, L.head_y + 52 * s, 600 * s, "right")
    rect(C.text, 0.15, right - 220 * s, L.head_y + 78 * s, 220 * s, 4 * s)
    rect(over and C.warn or C.text, 0.9, right - 220 * s, L.head_y + 78 * s, 220 * s * frac, 4 * s)
    -- вкладки
    for i, name in ipairs(TABS) do
        local x, y, w, h = tab_rect(L, i)
        local active, hot = i == win.page or (win.page == 7 and i == 1), win.hover == "tab" .. i
        if win.page == 7 and i == 1 then name = win.mode == "trade" and "Торговля" or "Обыск" end
        rect(active and C.text or (hot and C.hover or C.panel), active and 0.95 or 0.78, x, y, w, h)
        text(name, font("bold", 18 * s), active and C.panel or C.text, active and 1 or (hot and 1 or 0.85),
            x, y + (h - font("bold", 18 * s):getHeight()) / 2, w, "center")
    end
    rect(C.text, 0.12, L.x0, L.tabs.y + L.tabs.h + 10 * s, L.cw, 1)
    if win.page == 5 then draw_params(L) return end
    if win.page == 6 then draw_journal(L) return end
    if win.page == 3 then draw_missions(L) return end
    if win.page == 7 then draw_trade(L) return end
    if win.page == 2 then draw_mod(L) return end
    if win.page == 4 then draw_map(L) return end
    -- категории
    text("КАТЕГОРИИ", font("bold", 14 * s), C.dim, 1, L.left.x + 2 * s, L.left.y + 14 * s)
    for i, c in ipairs(CATS) do
        local x, y, w, h = cat_rect(L, i)
        local active, hot = win.cat == c.id, win.hover == "cat" .. i
        rect(active and C.text or (hot and C.hover or C.panel), active and 0.95 or 0.7, x, y, w, h)
        if active then rect(C.accent, 1, x, y, 4 * s, h) end
        local f = font(active and "bold" or "regular", 19 * s)
        text(c.name, f, active and C.panel or C.text, 1, x + 18 * s, y + (h - f:getHeight()) / 2)
        text(tostring(count_in(c.id)), font("regular", 16 * s), active and C.panel or C.mute, 0.8,
            x, y + (h - font("regular", 16 * s):getHeight()) / 2, w - 16 * s, "right")
    end
    draw_body(L)
    -- сетка карточек
    local list = visible_items()
    local per = L.cols * L.rows
    local max_scroll = math.max(0, math.ceil(#list / L.cols) - L.rows)
    win.scroll = math.max(0, math.min(win.scroll, max_scroll))
    local catname = CATS[1].name
    for _, c in ipairs(CATS) do if c.id == win.cat then catname = c.name end end
    text(catname:upper(), font("bold", 14 * s), C.dim, 1, L.grid.x + 2 * s, L.grid.y + 14 * s)
    text(("%d предм."):format(#list), font("regular", 14 * s), C.dim, 1, L.grid.x, L.grid.y + 14 * s,
        L.cols * (L.card_w + L.gap) - L.gap, "right")
    local first = win.scroll * L.cols
    for i = 1, math.min(per, #list - first) do
        local it = list[first + i]
        local x, y, w, h = card_rect(L, i)
        local sel, hot = it.sid == win.sel, win.hover == "card" .. i
        rect(hot and C.hover or C.card, sel and 0.95 or 0.82, x, y, w, h)
        card_marks(it, x, y, w, h, s)
        if sel then frame(C.text, 0.95, x, y, w, h, 2 * s); rect(C.accent, 1, x, y + h - 4 * s, w, 4 * s) end
        if it.mod then draw_mod_icon(it, x + w / 2, y + 60 * s, 92 * s)
        elseif preview then glyph(L, it, x + w / 2, y + 58 * s, 104 * s) end
        local f = font("regular", 15 * s)
        local am = it.class == "weapon" and it.loaded
        local kw = it.class == "upgrade" and it.kit and it.kit.weapon_name
        text(it.name, f, C.text, 0.95, x + 8 * s, y + h - ((am or kw) and 54 or 46) * s, w - 16 * s, "center")
        if kw then
            text("для: " .. kw, font("regular", 13 * s), C.accent, 1, x + 6 * s, y + h - 30 * s, w - 12 * s, "center")
        end
        if am then
            local have = item_by_sid(am)
            local n = have and have.count or 0
            text(("%s · %d"):format(name_of(am), n), font("regular", 13 * s), n > 0 and C.mute or C.warn, 1,
                x + 6 * s, y + h - 30 * s, w - 12 * s, "center")
        end
        if it.sid == win.hand and it.count <= 1 then          -- в углу, где у стопок число: иконку не закрывает
            rect(C.text, 0.92, x + w - 62 * s, y + 7 * s, 55 * s, 20 * s, 3 * s)
            text("В РУКАХ", font("bold", 11 * s), C.panel, 1, x + w - 62 * s, y + 10 * s, 55 * s, "center")
        end
        if it.count > 1 then text("×" .. it.count, font("bold", 15 * s), C.text, 0.9, x, y + 7 * s, w - 9 * s, "right") end
        local bs = belt_slot_of(it.sid)
        if bs then
            rect(C.accent, 1, x + 7 * s, y + 7 * s, 22 * s, 22 * s, 3 * s)
            text(tostring(bs), font("bold", 14 * s), C.panel, 1, x + 7 * s, y + 9 * s, 22 * s, "center")
        end
    end
    if #list == 0 then
        text("Здесь пусто", font("regular", 20 * s), C.dim, 1, L.grid.x, L.grid.y + 120 * s, L.cols * (L.card_w + L.gap), "center")
    end
    if max_scroll > 0 then                                   -- полоса прокрутки
        local gx = L.grid.x + L.cols * (L.card_w + L.gap) - L.gap + 8 * s
        local gy, gh = L.grid.y + 40 * s, L.rows * (L.card_h + L.gap) - L.gap
        rect(C.text, 0.12, gx, gy, 3 * s, gh)
        local th = gh * L.rows / (L.rows + max_scroll)
        rect(C.accent, 0.95, gx, gy + (gh - th) * win.scroll / max_scroll, 3 * s, th)
        local hidden = #list - math.min(#list, (win.scroll + L.rows) * L.cols)
        if hidden > 0 then
            local label = ("Ещё %d — колесо мыши"):format(hidden)
            local f = font("bold", 15 * s)
            local cx = L.grid.x + (L.cols * (L.card_w + L.gap) - L.gap) / 2
            local tw = f:getWidth(label)
            local by = gy + gh + 4 * s
            col(C.accent, 1)
            local ax = cx - tw / 2 - 22 * s
            g.polygon("fill", ax - 7 * s, by + 4 * s, ax + 7 * s, by + 4 * s, ax, by + 13 * s)
            text(label, f, C.text, 0.95, cx - tw / 2, by + 1 * s)
        end
    end
    -- карточка предмета
    local r = L.right
    rect(C.panel, 0.86, r.x, r.y, r.w, r.h)
    local it = selected()
    if it then
        rect(C.text, 0.95, r.x, r.y, r.w, 64 * s)
        text(it.name, font("bold", 26 * s), C.panel, 1, r.x + 22 * s, r.y + 15 * s, r.w - 44 * s)
        text((CLASS_NAME[it.class] or "Предмет"):upper(), font("bold", 14 * s), C.accent, 1, r.x + 22 * s, r.y + 80 * s)
        if it.count > 1 then text("×" .. it.count, font("bold", 18 * s), C.text, 0.9, r.x, r.y + 76 * s, r.w - 22 * s, "right") end
        if preview then glyph(L, it, r.x + r.w / 2, r.y + 172 * s, 200 * s) end
        -- патроны: все типы того же калибра (обычные, бронебойные, экспансивные, бесшумные …) — зарядить любой
        local by = r.y + 262 * s
        win.ammo_rows = {}
        local fb, fr = font("bold", 17 * s), font("regular", 15 * s)
        if it.class == "weapon" and (it.cal or it.loaded) then
            local list = ammo_for(it)
            text("ПАТРОНЫ ЭТОГО КАЛИБРА", font("bold", 13 * s), C.accent, 1, r.x + 22 * s, by)
            by = by + 22 * s
            if #list == 0 then
                rect(C.warn, 0.16, r.x + 14 * s, by, r.w - 28 * s, 38 * s)
                text((it.loaded and (name_of(it.loaded) .. " — ") or "") .. "нет в инвентаре", fb, C.warn, 1,
                    r.x + 26 * s, by + 8 * s, r.w - 52 * s)
                by = by + 46 * s
            end
            for k, a in ipairs(list) do
                if k > 4 then break end
                local loaded = a.sid == it.loaded
                local rx, ry, rw, rh = r.x + 14 * s, by, r.w - 28 * s, 38 * s
                rect(loaded and C.accent or C.text, loaded and 0.16 or 0.05, rx, ry, rw, rh)
                if loaded then rect(C.accent, 1, rx, ry, 4 * s, rh) end
                text(a.name, fb, C.text, 1, rx + 14 * s, ry + 8 * s, rw - 200 * s)
                text("×" .. a.count, fr, C.mute, 1, rx, ry + 10 * s, rw - 128 * s, "right")
                local bx, bw = rx + rw - 116 * s, 108 * s
                if loaded then
                    text("ЗАРЯЖЕНЫ", font("bold", 13 * s), C.accent, 1, bx, ry + 11 * s, bw, "center")
                else
                    local hot = win.hover == "load" .. k
                    rect(hot and C.accent or C.text, 0.95, bx, ry + 5 * s, bw, rh - 10 * s, 3 * s)
                    text("Зарядить", font("bold", 14 * s), C.panel, 1, bx, ry + 10 * s, bw, "center")
                    win.ammo_rows[k] = { bx, ry + 5 * s, bw, rh - 10 * s, weapon = it.sid, ammo = a.sid }
                end
                by = by + rh + 6 * s
            end
            by = by + 6 * s
        elseif it.is_ammo then
            local ws = weapons_for(it)
            local names = {}
            for _, w in ipairs(ws) do names[#names + 1] = w.name end
            text("ПОДХОДИТ К", font("bold", 13 * s), C.mute, 1, r.x + 22 * s, by)
            text(#names > 0 and table.concat(names, ", ") or "оружия этого калибра нет", fb,
                #names > 0 and C.text or C.dim, 1, r.x + 22 * s, by + 20 * s, r.w - 44 * s)
            by = by + 52 * s
            -- зарядить в оружие в руках, если калибр тот же
            local hand = win.hand and win.hand > 0 and item_by_sid(win.hand)
            if hand and hand.class == "weapon" and (hand.loaded == it.sid or same_cal(hand.cal, it.cal)) then
                local rx, ry, rw, rh = r.x + 14 * s, by, r.w - 28 * s, 40 * s
                if hand.loaded == it.sid then
                    rect(C.accent, 0.16, rx, ry, rw, rh)
                    text(("Заряжены в «%s»"):format(hand.name), fb, C.accent, 1, rx + 14 * s, ry + 9 * s, rw - 28 * s)
                else
                    local hot = win.hover == "load1"
                    rect(hot and C.accent or C.text, 0.95, rx, ry, rw, rh, 3 * s)
                    text(("Зарядить в «%s»"):format(hand.name), fb, C.panel, 1, rx, ry + 9 * s, rw, "center")
                    win.ammo_rows[1] = { rx, ry, rw, rh, weapon = hand.sid, ammo = it.sid }
                end
                by = by + rh + 10 * s
            end
        end
        local y = math.max(by + 8 * s, r.y + 290 * s)
        local rows = describe(it.sid)
        local mass = (preview or it.mod) and (it.mod and 0 or 1.7) or safe(INV.mass, it.sid)
        if it.mod then
            draw_mod_icon(it, r.x + r.w / 2, r.y + 172 * s, 200 * s)
            if it.desc and it.desc ~= "" then
                local f = font("regular", 17 * s)
                text(it.desc, f, C.mute, 1, r.x + 24 * s, y, r.w - 48 * s)
                local _, ls = f:getWrap(it.desc, r.w - 48 * s)
                y = y + (type(ls) == "table" and #ls or 1) * f:getHeight() + 14 * s
            end
        end
        local fl, fv = font("regular", 17 * s), font("bold", 17 * s)
        local shown = 0
        local function row(name, value, color)
            if y > r.y + r.h - 120 * s then return end
            rect(C.text, shown % 2 == 0 and 0.05 or 0.0, r.x + 14 * s, y - 5 * s, r.w - 28 * s, 34 * s)
            text(name, fl, C.mute, 1, r.x + 24 * s, y)
            text(value, fv, color or C.text, 1, r.x + 24 * s, y, r.w - 48 * s, "right")
            y = y + 34 * s
            shown = shown + 1
        end
        local has_mass = false
        for _, d in ipairs(rows) do
            local n = INV.lower(d.name)
            if n:find("масс") or n:find("mass") or n:find("weight") or n:find("вес") then has_mass = true end
        end
        if mass and mass > 0 and not has_mass then row("Масса", fmt_kg(mass) .. " кг") end
        if it.wear then
            local cond = math.max(0, math.min(1, 1 - it.wear / 100))
            row("Состояние", ("%d%%"):format(math.floor(cond * 100 + 0.5)), wear_color(cond))
        end
        if upgrade_text(it) then row("Улучшение", upgrade_text(it), upgrade_color(it)) end
        kit_rows(it, row)
        for _, d in ipairs(rows) do
            local k = d.key and INV.lower(d.key) or ""
            if d.value ~= "" and not (it.wear and k == "wear") then row(d.name, d.value) end
        end
        local bs = not it.mod and belt_slot_of(it.sid)
        if it.mod then row("Количество", tostring(it.count))
            if it.price and it.price > 0 then row("Цена", "₱" .. it.price) end
        else row("Панель", bs and ("слот " .. bs) or "нет — нажмите 1…9") end
        -- кнопки (у предметов модов их нет: ими пользуются сами моды)
        if it.mod then goto no_buttons end
        local A = action_rects(L)
        local label = it.class == "weapon" and "Взять в руки" or (it.class == "ammo" and "Патроны" or "Использовать")
        local can_use = it.class ~= "ammo"
        local x, yy, w, h = table.unpack(A.use)
        rect(can_use and (win.hover == "use" and C.accent or C.text) or C.hover, can_use and 0.95 or 0.6, x, yy, w, h)
        text(label, font("bold", 18 * s), can_use and C.panel or C.dim, 1, x, yy + (h - font("bold", 18 * s):getHeight()) / 2, w, "center")
        x, yy, w, h = table.unpack(A.unbelt)
        rect(win.hover == "unbelt" and C.hover or C.card, 0.95, x, yy, w, h)
        frame(C.text, bs and 0.5 or 0.15, x, yy, w, h)
        text(bs and "Снять с панели" or "На панель: 1…9", font("regular", 17 * s), C.text, bs and 1 or 0.5, x,
            yy + (h - font("regular", 17 * s):getHeight()) / 2, w, "center")
        ::no_buttons::
    else
        text("Выберите предмет", font("regular", 20 * s), C.dim, 1, r.x, r.y + r.h / 2 - 12 * s, r.w, "center")
    end
    -- панель 1…9
    text("ПАНЕЛЬ БЫСТРОГО ДОСТУПА", font("bold", 14 * s), C.dim, 1, L.belt_x, L.belt_y - 24 * s)
    for slot = 1, 9 do
        local x, y, w, h = belt_rect(L, slot)
        local b = win.belt and win.belt[slot]
        local hot = win.hover == "belt" .. slot
        rect(hot and C.hover or C.panel, 0.85, x, y, w, h)
        frame(C.text, b and 0.35 or 0.12, x, y, w, h)
        text(tostring(slot), font("bold", 15 * s), b and C.accent or C.dim, 1, x + 8 * s, y + 5 * s)
        if b then
            if preview then glyph(L, b, x + w / 2, y + h / 2 - 6 * s, 70 * s) end
            text(b.name, font("regular", 13 * s), C.text, 0.85, x + 4 * s, y + h - 22 * s, w - 8 * s, "center")
        end
    end
    -- подсказки
    local hx, hy = L.x0, H - 54 * s
    hx = key_hint(L, hx, hy, "ЛКМ", "Выбрать")
    hx = key_hint(L, hx, hy, "2×ЛКМ", "Использовать")
    hx = key_hint(L, hx, hy, "1–9", "На панель")
    hx = key_hint(L, hx, hy, "ПКМ", "Убрать с панели")
    hx = key_hint(L, hx, hy, "Q / E", "Вкладки")
    key_hint(L, hx, hy, "Esc", "Закрыть")
    upgrade_legend(L)
end

-- иконки предметов — модели игры; ставятся из потока игры (love.update), по той же раскладке
local function sync_models()
    if preview or type(hud) ~= "table" or not hud.add_model then return end
    local L = layout()
    local s = L.s
    local keep = {}
    if win.page == 6 then                                  -- портреты персонажей блокнота
        local left = journal_layout(L)
        local max_rows = math.floor((left.h - 40 * s) / (76 * s)) - 1
        for i = 1, math.min(#(win.speakers or {}), max_rows, 40) do
            local m = model_of(win.speakers[i].sid)
            if m then
                local x, y, w, h = speaker_rect(L, i)
                set_model(ID_GRID + i - 1, m, x + 40 * s, y + h / 2, 1.1 * s)
                keep[ID_GRID + i - 1] = true
            end
        end
        clear_models(keep)
        return
    end
    if win.page == 2 then
        local left, mid, right = mod_layout(L)
        local n = 0
        local function put(sid, x, y, sc)
            local m = sid and model_of(sid)
            local id = ID_GRID + n
            n = n + 1
            if m and n <= GRID_MAX then set_model(id, m, x, y, sc); keep[id] = true end
        end
        for i, it in ipairs(win.uweapons or {}) do
            local x, y, w, h = uweapon_rect(L, i)
            if y + h <= left.y + left.h then put(it.sid, x + 50 * s, y + h / 2, 1.25 * s) end
        end
        for i, it in ipairs(win.ukitlist or {}) do
            local x, y, w, h = ukit_rect(L, i)
            if y + h <= right.y + right.h then put(it.sid, x + 50 * s, y + h / 2, 1.0 * s) end
        end
        for k = 1, 5 do
            local sid = win.ukits and win.ukits[k]
            if sid then local x, y, ww = uslot_rect(L, k); put(sid, x + ww / 2, y + 38 * s, 1.0 * s) end
        end
        if win.uw then
            local m = model_of(win.uw)
            if m then set_model(ID_DETAIL, m, mid.x + mid.w / 2, mid.y + 150 * s, 2.6 * s); keep[ID_DETAIL] = true end
        end
        clear_models(keep)
        return
    end
    if win.page == 7 then
        local _, _, mid, G = trade_layout(L)
        local n = 0
        for _, side in ipairs({ "me", "them" }) do
            local list = tside_list(side)
            local first = tscroll(side) * G.cols
            for i = 1, math.min(G.cols * G.rows, #list - first) do
                local m = model_of(list[first + i].sid)
                local id = ID_GRID + n
                n = n + 1
                if m and n <= GRID_MAX then
                    local x, y, w = tcard_rect(L, side, i)
                    set_model(id, m, x + w / 2, y + 52 * s, 1.45 * s)
                    keep[id] = true
                end
            end
        end
        local it = tselected()
        local m = it and model_of(it.sid)
        if m then set_model(ID_DETAIL, m, mid.x + mid.w / 2, mid.y + 170 * s, 2.6 * s); keep[ID_DETAIL] = true end
        clear_models(keep)
        return
    end
    if win.page ~= 1 then clear_models(); return end
    local list = visible_items()
    local first = win.scroll * L.cols
    for i = 1, math.min(L.cols * L.rows, #list - first, GRID_MAX) do
        local it = list[first + i]
        local m = model_of(it.sid)
        if m then
            local x, y, w = card_rect(L, i)
            set_model(ID_GRID + i - 1, m, x + w / 2, y + 60 * s, ICON_GRID * s)
            keep[ID_GRID + i - 1] = true
        end
    end
    for slot = 1, 9 do
        local b = win.belt and win.belt[slot]
        local m = b and model_of(b.sid)
        if m then
            local x, y, w, h = belt_rect(L, slot)
            set_model(ID_BELT + slot, m, x + w / 2, y + h / 2 - 8 * s, ICON_BELT * s)
            keep[ID_BELT + slot] = true
        end
    end
    local it = selected()
    local m = it and model_of(it.sid)
    if m then
        local r = L.right
        set_model(ID_DETAIL, m, r.x + r.w / 2, r.y + 172 * s, ICON_DETAIL * s)
        keep[ID_DETAIL] = true
    end
    clear_models(keep)
end

-- ---------------------------------------------------------------- ввод
local function hit_test(x, y)
    local L = layout()
    if win.page == TAXI then
        local s = L.s
        if inside(x, y, taxi_btn_rect(L, 1)) then return "tgo" end
        if inside(x, y, taxi_btn_rect(L, 2)) then return "tcancel" end
        local sc = win.taxi_scroll or 0
        for i = 1, math.min(#(win.taxi or {}) - sc, taxi_max_rows(L)) do
            local p = win.taxi[i + sc]
            if inside(x, y, taxi_row_rect(L, i)) then return "tr" .. p.n, p end
        end
        for _, p in ipairs(win.taxi or {}) do
            local px, py = taxi_screen(L, p)
            if px and (x - px) ^ 2 + (y - py) ^ 2 < (13 * s) ^ 2 then return "tm" .. p.n, p end
        end
        return nil
    end
    for i = 1, #TABS do if inside(x, y, tab_rect(L, i)) then return "tab" .. i end end
    if win.page == 6 then
        local left = journal_layout(L)
        local max_rows = math.floor((left.h - 40 * L.s) / (76 * L.s)) - 1
        for i = 0, math.min(#(win.speakers or {}), max_rows) do
            if inside(x, y, speaker_rect(L, i)) then return "spk" .. i end
        end
        return nil
    end
    if win.page == 4 then
        if inside(x, y, map_clear_rect(L)) then return "mclear" end
        local map = map_layout(L)
        if inside(x, y, map.x, map.y, map.w, map.h) then return "mapview" end
        return nil
    end
    if win.page == 2 then
        for i = 1, #(win.uweapons or {}) do if inside(x, y, uweapon_rect(L, i)) then return "uw" .. i, win.uweapons[i] end end
        for i = 1, #(win.ukitlist or {}) do if inside(x, y, ukit_rect(L, i)) then return "uk" .. i, win.ukitlist[i] end end
        if win.uw then
            for k = 1, 5 do if inside(x, y, uslot_rect(L, k)) then return "us" .. k end end
            local B = ubtn_rects(L)
            if inside(x, y, table.unpack(B.apply)) then return "uapply" end
            if inside(x, y, table.unpack(B.strip)) then return "ustrip" end
        end
        return nil
    end
    if win.page == 7 then
        local _, _, _, G = trade_layout(L)
        for _, side in ipairs({ "me", "them" }) do
            local list = tside_list(side)
            local first = tscroll(side) * G.cols
            for i = 1, math.min(G.cols * G.rows, #list - first) do
                if inside(x, y, tcard_rect(L, side, i)) then return side .. i, list[first + i] end
            end
        end
        if tselected() then
            local Q = trade_buttons(L)
            for _, id in ipairs({ "minus", "plus", "ten", "all" }) do if inside(x, y, table.unpack(Q[id])) then return "q" .. id end end
            if inside(x, y, table.unpack(Q.deal)) then return "deal" end
        end
        return nil
    end
    if win.page == 3 then
        for i = 1, #MCATS do if inside(x, y, cat_rect(L, i)) then return "mcat" .. i end end
        for i, m in ipairs(missions_in(win.mcat or "story")) do
            if inside(x, y, mission_rect(L, i)) then return "mis" .. i, m end
        end
        local m
        for _, q in ipairs(win.missions or {}) do if q.id == win.msel then m = q end end
        if m and not m.removed then
            for k, rr in ipairs(sub_rects(L, m)) do
                if not m.subs[k].done and inside(x, y, table.unpack(rr.btn)) then return "msub" .. k, { id = m.id, sub = m.subs[k].index } end
            end
        end
        return nil
    end
    if win.page ~= 1 then return nil end
    for i = 1, #CATS do if inside(x, y, cat_rect(L, i)) then return "cat" .. i end end
    local list = visible_items()
    local first = win.scroll * L.cols
    for i = 1, math.min(L.cols * L.rows, #list - first) do if inside(x, y, card_rect(L, i)) then return "card" .. i, list[first + i] end end
    for slot = 1, 9 do if inside(x, y, belt_rect(L, slot)) then return "belt" .. slot end end
    for k, rr in pairs(win.ammo_rows or {}) do
        if inside(x, y, rr[1], rr[2], rr[3], rr[4]) then return "load" .. k, rr end
    end
    if selected() then
        local A = action_rects(L)
        if inside(x, y, table.unpack(A.use)) then return "use" end
        if inside(x, y, table.unpack(A.unbelt)) then return "unbelt" end
    end
    return nil
end

local function switch_tab(i)
    if win.page == TAXI then return end
    if i < 1 or i > #TABS or i == win.page then return end
    if OWN[i] then
        win.page = i
        win.hover = nil
        if i == 2 then win.uwho, win.uwho_name, win.ukits = 0x20, nil, {} end
        refresh_page()
    else
        open_native(i - 1)
    end
end

-- карта: перетаскивание копится и применяется в love.update (игра перерисовывает карту не чаще раза в 60 мс)
function love.mousereleased(_, _, b)
    if win and b == 1 then win.drag = nil end
end
function love.mousemoved(x, y)
    if win and (win.page == 4 or win.page == TAXI) then        -- карта: сдвиг, когда мышь у края (как у игры)
        local vx, vy = map_virtual(layout(), x, y)
        if vx and not win.zoomed then win.edge = { bp.map.edge_dir(vx, vy) } else win.edge = nil end
    end
    if win then win.hover = hit_test(x, y) end
end

function love.mousepressed(x, y, b)
    if not win then return end
    local what, it = hit_test(x, y)
    if not what then return end
    if win.page == TAXI then
        if b ~= 1 then return end
        if what == "tgo" then taxi_go()
        elseif what == "tcancel" then close_window()
        elseif it then
            local lc = win.last_click
            if lc.sid == it.smid and now() - lc.t < 0.35 then lc.t = -1; win.taxi_sel = it.smid; taxi_go()
            else
                win.taxi_sel = it.smid; lc.sid, lc.t = it.smid, now()
                if what:sub(1, 2) == "tr" or what:sub(1, 2) == "tm" then taxi_center_on(layout(), it) end
            end
        end
        return
    end
    if b == 1 then
        if what:sub(1, 3) == "tab" then
            if win.page == 7 and what == "tab1" then return end
            if win.page == 7 then                                  -- из торговли — на обычную вкладку
                local i = tonumber(what:sub(4))
                close_window()
                if OWN[i] then open_window(i) else open_native(i - 1) end
                return
            end
            switch_tab(tonumber(what:sub(4)))
        elseif win.page == 7 and (what:match("^me%d") or what:match("^them%d")) then
            local side = what:match("^me") and "me" or "them"
            local lc = win.last_click
            if lc.sid == it.sid and lc.side == side and now() - lc.t < 0.35 then
                lc.t = -1
                trade_deal(it, side, (it.class == "ammo" or win.mode ~= "trade") and it.count or 1)
            else
                win.tsel = { side = side, sid = it.sid }; win.qty = 1
                lc.sid, lc.side, lc.t = it.sid, side, now()
            end
        elseif win.page == 2 and what:match("^uw%d") then win.uw = it.sid; win.ukits = {}; refresh_mod()
        elseif win.page == 2 and what:match("^uk%d") then
            local found
            for k, sid in ipairs(win.ukits) do if sid == it.sid then found = k end end
            if found then table.remove(win.ukits, found)
            elseif #win.ukits < 5 then win.ukits[#win.ukits + 1] = it.sid end
            refresh_mod()
        elseif win.page == 2 and what:match("^us%d") then
            local k = tonumber(what:sub(3))
            if win.ukits[k] then table.remove(win.ukits, k); refresh_mod() end
        elseif what == "mapview" then
            local vx, vy = map_virtual(layout(), x, y)
            if vx and not preview then
                local ok, err
                if win.zoomed then ok, err = pcall(bp.map.unzoom) else ok, err = pcall(bp.map.zoom_at, vx, vy) end
                if not ok then log.error("[modern_ui] карта: " .. tostring(err)) end
                win.zoomed = safe(bp.map.zoomed) or false
                win.map_dirty = now()
            elseif preview then win.zoomed = not win.zoomed end
        elseif what == "mclear" then
            if not preview then pcall(bp.map.clear_route) end
            win.at = 0
        elseif what == "uapply" then mod_apply()
        elseif what == "ustrip" then mod_strip()
        elseif what:sub(1, 1) == "q" and win.page == 7 then
            local cur = tselected()
            local n = cur and cur.count or 1
            if what == "qminus" then win.qty = math.max(1, (win.qty or 1) - 1)
            elseif what == "qplus" then win.qty = math.min(n, (win.qty or 1) + 1)
            elseif what == "qten" then win.qty = math.min(n, (win.qty or 1) + 10)
            else win.qty = n end
        elseif what == "deal" and win.page == 7 then
            local cur, side = tselected()
            trade_deal(cur, side, win.qty)
        elseif what:sub(1, 4) == "mcat" then win.mcat = MCATS[tonumber(what:sub(5))].id
        elseif what:sub(1, 3) == "mis" then win.msel = it.id
        elseif what:sub(1, 4) == "msub" then
            if preview then win.act_id, win.act_sub = it.id, it.sub
            else
                local ok, err = pcall(bp.missions.set_active, it.id, it.sub)
                if not ok then log.error("[modern_ui] миссия: " .. tostring(err)) end
                win.at = 0
            end
        elseif what:sub(1, 3) == "spk" then
            local i = tonumber(what:sub(4))
            win.who = i > 0 and win.speakers[i] and win.speakers[i].sid or nil
            win.jscroll = 0
            refresh_journal()
        elseif what:sub(1, 3) == "cat" then win.cat = CATS[tonumber(what:sub(4))].id; win.scroll = 0
        elseif what:sub(1, 4) == "card" then
            local lc = win.last_click
            if lc.sid == it.sid and now() - lc.t < 0.35 then if not it.mod then use_item(it) end; lc.t = -1
            else win.sel = it.sid; lc.sid, lc.t = it.sid, now() end
        elseif what:sub(1, 4) == "belt" then
            local slot = tonumber(what:sub(5))
            local sel = selected()
            if sel and not sel.mod then to_belt(slot, sel) end
        elseif what:sub(1, 4) == "load" then load_ammo(it.weapon, it.ammo)
        elseif what == "use" then local sel = selected(); if sel and sel.class ~= "ammo" and not sel.mod then use_item(sel) end
        elseif what == "unbelt" then
            local sel = selected()
            local bs = sel and belt_slot_of(sel.sid)
            if bs then clear_belt(bs) end
        end
    elseif b == 2 then
        if win.page == 4 and what == "mapview" then                  -- ПКМ: точка маршрута, как у игры
            local vx, vy = map_virtual(layout(), x, y)
            if vx and not preview then
                local ok, res = pcall(bp.map.toggle_point, vx, vy)
                if not ok then log.error("[modern_ui] карта: " .. tostring(res)) end
                local msg = ({ added = "Точка маршрута добавлена", removed = "Точка маршрута убрана",
                               cleared = "Маршрут сброшен", full = "Не больше 20 точек" })[ok and res or ""]
                if msg then win.mapmsg = { t = now(), text = msg } end
                win.map_dirty = now()
                win.at = 0
            end
            return
        end
        if win.page == 2 and what:match("^us%d") then
            local k = tonumber(what:sub(3))
            if win.ukits[k] then table.remove(win.ukits, k); refresh_mod() end
            return
        end
        if what:sub(1, 4) == "belt" then clear_belt(tonumber(what:sub(5)))
        elseif what:sub(1, 4) == "card" then win.sel = it.sid; if it.class ~= "ammo" then use_item(it) end end
    end
end

function love.wheelmoved(_, dy)
    if not win then return end
    if win.page == TAXI then
        win.taxi_scroll = math.max(0, (win.taxi_scroll or 0) + (dy > 0 and -1 or 1))
        return
    end
    if win.page == 6 then
        win.jscroll = math.max(0, math.min(win.jmax or 0, (win.jscroll or 0) - dy * 80 * layout().s))
        return
    end
    if win.page == 7 then
        local L = layout()
        local left, _, _, G = trade_layout(L)
        local mx = love.mouse.getPosition()
        local side = mx < left.x + left.w + 12 * L.s and "me" or "them"
        local maxs = math.max(0, math.ceil(#tside_list(side) / G.cols) - G.rows)
        local d = dy > 0 and -1 or 1
        if side == "me" then win.tsl = math.max(0, math.min(maxs, (win.tsl or 0) + d))
        else win.tsr = math.max(0, math.min(maxs, (win.tsr or 0) + d)) end
        return
    end
    win.scroll = win.scroll - (dy > 0 and 1 or (dy < 0 and -1 or 0))
end

local function move_sel(d)
    local list = visible_items()
    if #list == 0 then return end
    local idx = 1
    for i, it in ipairs(list) do if it.sid == win.sel then idx = i end end
    idx = math.max(1, math.min(#list, idx + d))
    win.sel = list[idx].sid
    local L = layout()
    local row = math.floor((idx - 1) / L.cols)
    if row < win.scroll then win.scroll = row elseif row >= win.scroll + L.rows then win.scroll = row - L.rows + 1 end
end

local function trace()
    bp.message("modern_ui: записываю текстуры кадра…")
    bp.texture.trace(20, function(list)
        local lines = bp.texture.dump(list, "texture_trace")
        log.info(("[modern_ui] трассировка: %d текстур"):format(#list))
        for _, l in ipairs(lines) do log.info("[modern_ui]   " .. l) end
        bp.message(("modern_ui: %d текстур сохранено"):format(#list))
    end)
end

function love.keypressed(key)
    if win then
        local L = layout()
        if CLOSE_KEYS[key] then close_window()
        elseif key == "q" then switch_tab(win.page - 1)
        elseif key == "e" then switch_tab(win.page + 1)
        elseif win.page == TAXI and (key == "return" or key == "kpenter") then taxi_go()
        elseif (win.page == 4 or win.page == TAXI) and (key == "left" or key == "right" or key == "up" or key == "down") then
            local d = 17
            win.pan_dx = (win.pan_dx or 0) + (key == "left" and -d or key == "right" and d or 0)
            win.pan_dy = (win.pan_dy or 0) + (key == "up" and -d or key == "down" and d or 0)
        elseif win.page ~= 1 then
            if win.page == 6 and (key == "up" or key == "down" or key == "pageup" or key == "pagedown") then
                local d = (key == "up" and -80 or key == "down" and 80 or key == "pageup" and -500 or 500) * L.s
                win.jscroll = math.max(0, math.min(win.jmax or 0, (win.jscroll or 0) + d))
            end
        elseif key == "return" or key == "kpenter" then local it = selected(); if it and it.class ~= "ammo" then use_item(it) end
        elseif key == "left" then move_sel(-1) elseif key == "right" then move_sel(1)
        elseif key == "up" then move_sel(-L.cols) elseif key == "down" then move_sel(L.cols)
        elseif key == "pageup" then win.scroll = win.scroll - L.rows elseif key == "pagedown" then win.scroll = win.scroll + L.rows
        elseif key:match("^[1-9]$") then
            local target = win.hover and win.hover:sub(1, 4) == "card" and select(2, hit_test(love.mouse.getPosition())) or selected()
            to_belt(tonumber(key), target)
        end
        return
    end
    if key == TRACE_KEY and not bp.is_sandbox() then trace() return end
    if key == TOGGLE_KEY and not bp.is_sandbox() then
        enabled = not enabled
        if enabled then apply_skin() else restore_skin() end
        apply_override()
        bp.message(enabled and "Интерфейс: новый вид" or "Интерфейс: родной вид")
    end
end

-- ---------------------------------------------------------------- кадр
function love.load()
    apply_skin()
    apply_override()
end

events.on("game_start", function() apply_override() end)

function love.update()
    if not win then
        -- родное окно открыли на вкладке «Инвентарь» (кнопкой вкладки внутри него) — заменить своим
        local nt = enabled and not preview and type(hud) == "table" and hud.inventory_tab and hud.inventory_tab()
        -- окно такси (карта с точками такси) — родное, его не заменяем
        local taxi = hud.taxi_window and safe(hud.taxi_window)
        if nt and not taxi and OWN[nt + 1] and ((safe(hud.mask) or 0) & 0x400) ~= 0 and safe(bp.player.ptr) then
            pcall(hud.hide_inventory)
            open_window(nt + 1)
        end
        return
    end
    if not preview and (not bp.in_game() or not bp.player.ptr()) then close_window() return end
    if now() - (win.at or 0) > (win.page == 1 and 0.3 or 1.0) then refresh_page() end
    local map_page = win.page == 4 or win.page == TAXI
    if map_page and win.edge and not win.zoomed and (win.edge[1] ~= 0 or win.edge[2] ~= 0) then
        if now() - (win.pan_at or 0) > 0.07 then win.pan_dx, win.pan_dy = win.edge[1], win.edge[2] end
    end
    if map_page and (win.pan_dx or win.pan_dy) and now() - (win.pan_at or 0) > 0.07 then
        local dx, dy = math.floor(win.pan_dx or 0), math.floor(win.pan_dy or 0)
        if dx ~= 0 or dy ~= 0 then
            if not preview then
                local ok, err = pcall(bp.map.pan, dx, dy)
                if not ok then log.error("[modern_ui] карта: " .. tostring(err)) end
            end
            win.pan_dx, win.pan_dy, win.pan_at = nil, nil, now()
            win.map_dirty = now()
        end
    end
    -- карта дорисовывается не сразу: ещё немного перерисовываем после открытия/сдвига
    if map_page and not preview and win.map_dirty and now() - win.map_dirty < 1.5 and now() - (win.map_redraw or 0) > 0.1 then
        win.map_redraw = now()
        pcall(bp.map.redraw)
    end
    local pend = win.pending
    if pend then
        local hand = safe(bp.player.weapon_sid) or 0
        if hand == pend.weapon and now() - pend.t > 0.6 then           -- оружие уже в руках: зарядить
            win.pending = nil
            local ok, err = pcall(INV.load_ammo, pend.ammo)
            if not ok then log.error("[modern_ui] load_ammo: " .. tostring(err)) end
            win.at = 0
        elseif now() - pend.t > 4 then
            win.pending = nil
            bp.message("Не удалось взять оружие в руки — патроны не заряжены")
        end
    end
    if win.sel and not selected() then local f = visible_items()[1]; win.sel = f and f.sid end
    sync_models()
end

-- окно рисуется под HUD игры: модели-иконки предметов (их рисует игра) ложатся поверх. Слой включён, только пока
-- окно открыто (love.draw_under есть) — в остальное время ядро его не готовит.
draw_under = function()
    if win and not preview then draw_window() end
end
function love.draw()
    if win and preview then draw_window() end              -- в песочнице HUD игры нет
end
love.draw_in_menus = true

local PREVIEW_PAGE = 1
function love.preview()
    preview = true
    open_window(PREVIEW_PAGE)
    if PREVIEW_PAGE == 7 then win.mode, win.other, win.qty = "trade", 1205, 3; win.tsel = { side = "them", sid = 27 }; win.tsr = 1 end
    if PREVIEW_PAGE == 2 then win.uwho, win.uwho_name, win.uw, win.ukits = 2176, nil, 4, { 41 }; refresh_mod() end
    win.sel = 4
end

function love.quit()
    close_window()
    restore_skin()
end
