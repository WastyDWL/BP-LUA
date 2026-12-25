-- HUD в стиле GTA V.
--
--   * радар слева внизу, как в GTA V: карта игры (текстура миникарты, bp.minimap) вращается вслед за взглядом,
--     Сол — стрелкой в центре, цель задания — как у игры: далеко — красная стрелка у края в её сторону, близко — красный крест; без меток прохожих;
--   * под радаром полосы: слева здоровье (зелёная, мигает красным, когда мало), справа броня (синяя);
--   * справа вверху: звёзды розыска (мод police), деньги и всплывающее «+₱12» / «-₱50» при изменении;
--     под деньгами — иконка оружия в руках (та же модель, что в инвентаре игры) и патроны «в обойме | запас»;
--   * слева вверху: сообщения игры в чёрной плашке, как подсказки в GTA;
--   * окно «Подсказка» игры (с флажком «Не показывать») заменено подсказкой GTA V: плашка слева вверху, игра
--     не останавливается, исчезает сама; показанная подсказка больше не повторяется (TUTORIAL_ONCE);
--   * диалоги: реплика — субтитр внизу с портретом говорящего (та же модель головы, что у игры), варианты ответа —
--     список над ним: 1–9 / F1–F9, стрелки + Enter или мышь. Голоса, тексты и логику диалога ведёт игра;
--   * фракции: справа под деньгами — карточка фракции, которая заметила Сола (портрет из атласа игры, «вас подозревают»,
--     «тревога»), и карточки «отношение улучшилось / ухудшилось» со стрелкой и полосой отношения;
--   * «Кто идёт?» — враждебный NPC остановил Сола: справа внизу варианты ответа игры с её значками —
--     F1 «Не стреляй, я свой!» (солгать), F2 — взятка, если она возможна; отвечает сама игра по F1/F2;
--   * операции над машиной, на которую смотрит Сол (колесо, канистра, багажник, толкнуть, сесть): справа внизу
--     клавиши F1… со значками игры — делает их сама игра;
--   * в технике (машина, вертолёт, самолёт, катер, танк) справа внизу спидометр, прочность, топливо, у воздушной —
--     высота; над ним оружие техники значками игры (выбранное — в рамке) и патроны;
--   * колесо оружия как в GTA V: Q зажать (пешком) — слоты 1–9 со значками игры, мышью выбрать, отпустить —
--     взять в руки; при нажатии 1–9 колесо на секунду показывает выбранное;
--   * прицел как в CS:GO вместо родного: = — меню настройки с предпросмотром (стиль, Т-образный, точка, длина,
--     толщина, зазор, обводка, цвет, прозрачность, код для обмена); показывается, когда у игры включён прицел;
--   * компас игры спрятан, родные объекты HUD — по набору из bp-lua/save/hud_hidden.lua (мод hud_lab, F7).
--
-- Клавиши: Q (зажать) — колесо оружия; F9 — радар: карта игры / без карты / выключен; Tab — большой радар; = — настройка прицела;
--          F10 — HUD GTA выключить/включить (вернуть родной).
-- Шрифт денег — Pricedown, как в GTA: положите pricedown.ttf в папку мода. Без него — Impact из Windows.
if bp.netgame and bp.netgame.singleplayer_only("gta_hud") then return end   -- в сетевой игре мод не нужен

local g = love.graphics
local P = bp.player
local ent = bp.entity
local K = bp.known

-- ---------------------------------------------------------------- настройки
local RADAR_RANGE   = 9000      -- радиус радара в единицах мира (≈ 90 м: 100 единиц — метр)
local MONEY_ALWAYS  = true      -- деньги на экране всегда (в GTA V — только при изменении)
local MSG_TIME      = 7         -- сколько секунд видно сообщение
local TUTORIAL_ONCE = true      -- показанную подсказку отметить «Не показывать» (как флажок в окне игры)
-- Кусок миникарты игры, который попадает в радар (от её квадрата 255×255): без полосы масштаба внизу
local MAP_CROP = { x = 0, y = 0, w = 255, h = 236 }
local SAVE = "gta_hud.lua"
local ICON_ID     = 2990        -- свой объект HUD для иконки оружия (ядро: 2900..2999)
local ICON_SCALE  = 1.0         -- размер иконки (1 — как в панели оружия игры)
local ICON_W      = 74          -- место под иконку справа, px при 1080p

-- ---------------------------------------------------------------- состояние
local enabled = true
local radar_mode = "game"       -- "game" (карта игры), "radar" (метки), "off"
local big_radar = false
local msgs = {}                 -- { text, t }
local money_shown, money_delta, money_delta_t, money_seen_t = nil, 0, -100, -100
local blips, blips_at = {}, 0
local weapon = { sid = 0, model = nil, name = nil, clip = nil, rest = nil, shown = false, x = nil, y = nil }
local in_vehicle = false        -- Сол в технике: вместо оружия в руках — панель техники (ниже)
local veh                       -- данные техники (заполняет update_vehicle ниже)
local weapon_y = nil            -- где под деньгами место для оружия (считает love.draw, ставит love.update)
local preview = nil             -- демо-данные для песочницы

local function save()
    love.filesystem.write(SAVE, ("return { enabled = %s, radar = %q }\n"):format(tostring(enabled), radar_mode))
end
local function load_saved()
    local chunk = love.filesystem.load(SAVE)
    local ok, t = pcall(chunk or function() end)
    if ok and type(t) == "table" then
        if t.enabled ~= nil then enabled = t.enabled end
        if t.radar == "game" or t.radar == "radar" or t.radar == "off" then radar_mode = t.radar end
    end
end

-- ---------------------------------------------------------------- шрифты
local fonts = {}
local function font(kind, size)
    size = math.max(8, math.floor(size + 0.5))
    local key = kind .. size
    if fonts[key] then return fonts[key] end
    local f
    if kind == "money" then
        for _, name in ipairs({ "pricedown.ttf", "pricedown bl.ttf", "impact.ttf" }) do
            local ok, r = pcall(g.newFont, name, size)
            if ok then f = r; break end
        end
    elseif kind == "bold" then
        for _, name in ipairs({ "segoeuib.ttf", "arialbd.ttf" }) do
            local ok, r = pcall(g.newFont, name, size)
            if ok then f = r; break end
        end
    end
    f = f or g.newFont(size)
    fonts[key] = f
    return f
end

-- текст с чёрной обводкой (как у денег и звёзд в GTA)
local function outlined(text, x, y, w, align, r, gg, b, a, o)
    o = o or 2
    g.setColor(0, 0, 0, 0.9 * (a or 1))
    for dx = -o, o, o do
        for dy = -o, o, o do
            if dx ~= 0 or dy ~= 0 then g.printf(text, x + dx, y + dy, w, align) end
        end
    end
    g.setColor(r, gg, b, a or 1)
    g.printf(text, x, y, w, align)
end

-- Деньги — песо: «₱1200» с правым краем в right. Знака ₱ нет в Impact/Pricedown — тогда он рисуется жирным
-- Segoe UI того же роста перед числом (шрифт денег — текущий).
local PESO = "₱"
local function outlined_money(sign, value, y, right, r, gg, b, a)
    local f = g.getFont()
    local num = tostring(value)
    if f:hasGlyphs(PESO) then
        outlined(sign .. PESO .. num, 0, y, right, "right", r, gg, b, a, 2)
        return
    end
    outlined(num, 0, y, right, "right", r, gg, b, a, 2)
    local fc = font("bold", f:getHeight() * 0.78)
    local pre = sign .. PESO
    local pw = fc:getWidth(pre)
    g.setFont(fc)
    outlined(pre, right - f:getWidth(num) - pw - 2, y + (f:getHeight() - fc:getHeight()) * 0.5, pw + 8, "left", r, gg, b, a, 2)
    g.setFont(f)
end

-- ---------------------------------------------------------------- родной HUD
local function hidden_set()
    -- Standard HUD elements replaced by GTA HUD, even on a fresh save.
    local ids = { 0, 7, 9, 13, 14, 47, 810, 2137, 2138, 2145 }
    local chunk = love.filesystem.load("hud_hidden.lua")
    local ok, saved = pcall(chunk or function() end)
    if ok and type(saved) == "table" then for _, id in ipairs(saved) do ids[#ids + 1] = id end end
    return ids
end

local function game_minimap_ok()
    if type(hud) ~= "table" or not hud.compass_available then return false end
    local _, mm = hud.compass_available()
    return mm and hud.minimap_image ~= nil
end

local SLOTS = { "health", "money", "wanted", "messages", "radar", "weapon" }
local function apply()
    for _, s in ipairs(SLOTS) do
        if enabled then bp.hudslot.claim(s, "gta_hud") elseif bp.hudslot.owner(s) == "gta_hud" then bp.hudslot.release(s) end
    end
    if type(hud) ~= "table" or not hud.available or not hud.available() then return end
    for _, id in ipairs(hidden_set()) do hud.hide_object(id, enabled) end
    for _, id in ipairs(K.hud.ammo_objects) do hud.hide_object(id, enabled) end   -- патроны рисуем сами
    for _, id in ipairs(K.hud.weapon_belt_objects) do hud.hide_object(id, enabled) end   -- панель оружия 1–9: колесо мода
    if hud.set_faction_signal then pcall(hud.set_faction_signal, not enabled) end      -- значок фракции — свой
    if not enabled and hud.remove_model then hud.remove_model(ICON_ID); weapon.shown = false end
    hud.suppress_messages(enabled)
    if hud.override_tutorial then hud.override_tutorial(enabled, TUTORIAL_ONCE) end
    if hud.override_dialog then hud.override_dialog(enabled) end              -- свои панели диалога
    pcall(function() bp.dialog.renderer = enabled and "gta_hud" or nil end)   -- диалоги модов (bp.dialog) — тут же
    if hud.set_compass then
        hud.set_compass(not enabled)                          -- компас GTA не нужен
        local use_map = enabled and radar_mode == "game" and game_minimap_ok()
        hud.minimap_mode(use_map and true or nil)             -- карта игры рисуется только в режиме миникарты
        hud.capture_minimap(use_map)                          -- ...и уходит в картинку, а не на экран
        hud.set_minimap(not enabled or use_map)               -- без карты в радаре родную миникарту не показываем
        pcall(bp.minimap.hide_game_arrow, use_map)            -- у радара своя стрелка: жёлтую игры не рисуем
    end
end

events.on("hudmessage", function(text)
    if not enabled then return end
    table.insert(msgs, 1, { text = text, t = love.timer.getTime() })
    if #msgs > 3 then msgs[#msgs] = nil end
end)

-- ---------------------------------------------------------------- данные
local function read(fn, def)
    local ok, v = pcall(fn)
    if ok and v ~= nil then return v end
    return def
end

local function stats()
    if preview then
        local t = love.timer.getTime()
        return 0.62 + 0.25 * math.sin(t * 0.6), 0.45, preview.money
    end
    local hp = read(P.hp_total, 1)
    local armor = read(P.armor, 0)
    if armor > 1.5 then armor = armor / 100 end               -- броня бывает в процентах
    return math.max(0, math.min(1, hp)), math.max(0, math.min(1, armor)), read(P.money, 0)
end

-- метки радара: раз в 0.2 с, юниты в радиусе
local update_weapon            -- ниже, после рисования
local function scan_blips(pl)
    local px, _, pz = ent.pos(pl)
    local out = {}
    for _, u in ent.each() do
        local ok = pcall(function()
            if u == pl or not ent.is_unit(u) or ent.dead(u) or ent.type(u) == "ecar" then return end
            local x, _, z = ent.pos(u)
            local d = math.sqrt((x - px) ^ 2 + (z - pz) ^ 2)
            if d > RADAR_RANGE * 1.6 then return end
            local side = mem.read(u + K.entity.side, "u8")
            local kind
            if side == 8 then kind = "police"
            elseif ent.type(u) == "enpc" and mem.read(u + K.entity.alert, "u8") == 2 and bp.side.is_enemy(side) then kind = "enemy" end
            if kind then out[#out + 1] = { x = x, z = z, kind = kind } end
        end)
        if not ok then end
    end
    return out
end

local function demo_blips()
    local t = love.timer.getTime()
    return {
        { dx = 2500 * math.cos(t * 0.2), dz = 2500 * math.sin(t * 0.2), kind = "police" },
        { dx = -4000, dz = 3000, kind = "police" },
        { dx = 5200, dz = -1800 + 600 * math.sin(t), kind = "enemy" },
        { dx = 12000, dz = 9000, kind = "enemy" },   -- за краем — прижимается к рамке
    }
end

-- ---------------------------------------------------------------- рисование
local C = {
    hp      = { 0.36, 0.67, 0.36 }, hp_bg = { 0.17, 0.32, 0.17 },
    hp_low  = { 0.79, 0.20, 0.20 }, hp_low_bg = { 0.40, 0.10, 0.10 },
    armor   = { 0.36, 0.63, 0.83 }, armor_bg = { 0.17, 0.30, 0.40 },
    ability = { 0.94, 0.78, 0.29 }, ability_bg = { 0.42, 0.35, 0.13 },
    police  = { 0.30, 0.52, 0.95 }, enemy = { 0.86, 0.22, 0.22 },
    money   = { 0.45, 0.76, 0.35 }, loss = { 0.86, 0.26, 0.24 },
}
local function col(c, a) g.setColor(c[1], c[2], c[3], a or 1) end

local function bar(x, y, w, h, v, fg, bg)
    col(bg, 0.85); g.rectangle("fill", x, y, w, h)
    if v > 0 then col(fg); g.rectangle("fill", x, y, w * v, h) end
end

local function star(cx, cy, r, fill, a)
    local pts = {}
    for k = 0, 9 do
        local ang = -math.pi / 2 + k * math.pi / 5
        local rr = (k % 2 == 0) and r or r * 0.45
        pts[#pts + 1] = cx + math.cos(ang) * rr
        pts[#pts + 1] = cy + math.sin(ang) * rr
    end
    g.setColor(fill[1], fill[2], fill[3], a)
    for k = 0, 9 do                                          -- звезда «веером» из центра: каждый кусок выпуклый
        local i1, i2 = k * 2 + 1, ((k + 1) % 10) * 2 + 1
        g.polygon("fill", cx, cy, pts[i1], pts[i1 + 1], pts[i2], pts[i2 + 1])
    end
    g.setColor(0, 0, 0, 0.85 * a)
    g.setLineWidth(math.max(1.5, r * 0.14))
    g.polygon("line", pts)
end

local function blip(x, y, s, c, kind)
    g.setColor(0, 0, 0, 0.8); g.circle("fill", x, y, s + 1.5)
    col(c); g.circle("fill", x, y, s)
    if kind == "police" then g.setColor(1, 1, 1, 0.9); g.circle("fill", x, y, s * 0.35) end
end

-- цель задания, как у игры: далеко — красная стрелка у рамки остриём к цели; близко — красный крест
-- (на карте игры его рисует сама игра в текстуре, поэтому свой — только без карты)
local C_TARGET = { 0.95, 0.12, 0.1 }
local function target_arrow(bx, by, ang, s)
    local r = 9 * s
    local function pt(a, d) return bx + math.cos(ang + a) * d, by + math.sin(ang + a) * d end
    local x1, y1 = pt(0, r); local x2, y2 = pt(2.5, r * 0.85); local x3, y3 = pt(-2.5, r * 0.85)
    g.setColor(0, 0, 0, 0.85); g.setLineWidth(3); g.polygon("line", x1, y1, x2, y2, x3, y3)
    g.setColor(C_TARGET[1], C_TARGET[2], C_TARGET[3], 1); g.polygon("fill", x1, y1, x2, y2, x3, y3)
end
local function target_cross(bx, by, s)
    local r = 6 * s
    g.setLineWidth(5 * s); g.setColor(0, 0, 0, 0.8)
    g.line(bx - r, by - r, bx + r, by + r); g.line(bx - r, by + r, bx + r, by - r)
    g.setLineWidth(3 * s); g.setColor(C_TARGET[1], C_TARGET[2], C_TARGET[3], 1)
    g.line(bx - r, by - r, bx + r, by + r); g.line(bx - r, by + r, bx + r, by - r)
end

-- значки меток модов (bp.map.markers) на радаре
local marker_imgs = {}
local function marker_icon(path, cx, cy, size, a)
    if not path or path == "" then return false end
    if marker_imgs[path] == nil then
        local ok, img = pcall(g.newImage, path)
        marker_imgs[path] = ok and img or false
        if not ok then log.warn("[gta_hud] значок метки " .. path .. ": " .. tostring(img)) end
    end
    local img = marker_imgs[path]
    if not img then return false end
    local w, h = img:getDimensions()
    local k = size / math.max(w, h)
    g.setColor(1, 1, 1, a or 1)
    g.draw(img, cx, cy, 0, k, k, w / 2, h / 2)
    return true
end

local MAP_ZOOM, MAP_ZOOM_BIG = 1.5, 1.1      -- экранных px на пиксель карты игры (1 px карты ≈ 3.9 м)
local function radar_body(x, y, w, h, s, now, pl)
    local cx, cy = x + w / 2, y + h / 2
    local yaw = preview and now * 0.15 or bp.camera_yaw() or 0
    local px, pz = 0, 0
    if pl then px, _, pz = ent.pos(pl) elseif preview then px, pz = now * 300, now * 120 end

    -- карта игры (текстура MAP), повёрнутая вслед за взглядом; Сол — в центре
    local map_drawn = false
    local ppu                                                -- экранных px на единицу мира
    if radar_mode == "game" and not preview and game_minimap_ok() then
        local img = read(bp.minimap.image, nil)
        if img then
            local u, v = bp.minimap.player_texel(px, pz, img, now)
            local z = (big_radar and MAP_ZOOM_BIG or MAP_ZOOM) * s
            g.setColor(0.55, 0.5, 0.38, 1); g.rectangle("fill", x, y, w, h)
            g.setColor(1, 1, 1, 1)
            g.setBlendMode("replace")                         -- у текстуры игры альфа может быть любой
            g.draw(img, cx, cy, yaw, z, z, u, v)
            g.setBlendMode("alpha")
            ppu = z * bp.minimap.texel_per_unit(img)
            map_drawn = true
        end
    end
    if not ppu then ppu = (math.min(w, h) / 2) / RADAR_RANGE end
    local function to_screen(tx, tz)
        local th, d = bp.radar_angle(px, pz, tx, tz, yaw)
        return cx + math.sin(th) * d * ppu, cy + math.cos(th) * d * ppu
    end
    if not map_drawn then
        -- без карты: тёмный фон и сетка кусков мира, повёрнутая вслед за камерой
        g.setColor(0.16, 0.19, 0.17, 0.92); g.rectangle("fill", x, y, w, h)
        local step = 2500                                     -- линия сетки каждые 25 м
        g.setLineWidth(1)
        g.setColor(1, 1, 1, 0.06)
        local reach = RADAR_RANGE * 1.5
        local gx0 = math.floor((px - reach) / step) * step
        local gz0 = math.floor((pz - reach) / step) * step
        for gx = gx0, px + reach, step do
            local x1, y1 = to_screen(gx, pz - reach); local x2, y2 = to_screen(gx, pz + reach)
            g.line(x1, y1, x2, y2)
        end
        for gz = gz0, pz + reach, step do
            local x1, y1 = to_screen(px - reach, gz); local x2, y2 = to_screen(px + reach, gz)
            g.line(x1, y1, x2, y2)
        end
    end
    -- цель задания: далеко — у края в её сторону, пока не доедешь
    local t = preview and { x = px + 30000, z = pz + 12000 } or read(function() return bp.minimap.target(now) end, nil)
    if t then
        local bx, by = to_screen(t.x, t.z)
        local m = 11 * s
        local ex = math.max(x + m, math.min(x + w - m, bx))
        local ey = math.max(y + m, math.min(y + h - m, by))
        if ex ~= bx or ey ~= by then target_arrow(ex, ey, math.atan(by - cy, bx - cx), s)
        elseif not map_drawn then target_cross(bx, by, s) end
    end
    -- метки модов (bp.map.markers): небольшой значок; за краем радара — у края в его сторону
    local marks = preview and { { x = px - 9000, z = pz + 6000, icon = "thief_marker.png" } } or read(bp.map.markers, {})
    for _, mk in ipairs(marks or {}) do
        local bx, by = to_screen(mk.x, mk.z)
        local m = 10 * s
        local ex = math.max(x + m, math.min(x + w - m, bx))
        local ey = math.max(y + m, math.min(y + h - m, by))
        local edge = ex ~= bx or ey ~= by
        if not marker_icon(mk.icon, ex, ey, (edge and 19 or 25) * s, edge and 0.8 or 1) then
            g.setColor(0.93, 0.66, 0.24, 1); g.circle("fill", ex, ey, 4 * s)
        end
    end
    -- Сол: белая стрелка вверх (карта повёрнута по камере)
    local a = 9 * s
    g.setColor(0, 0, 0, 0.85)
    g.polygon("fill", cx, cy - a - 2, cx + a * 0.8 + 2, cy + a + 1, cx, cy + a * 0.45, cx - a * 0.8 - 2, cy + a + 1)
    g.setColor(1, 1, 1, 1)
    g.polygon("fill", cx, cy - a, cx + a * 0.8, cy + a, cx, cy + a * 0.45)
    g.polygon("fill", cx, cy - a, cx, cy + a * 0.45, cx - a * 0.8, cy + a)
end

local function draw_radar(W, H, s, now, pl, hp, armor)
    if radar_mode == "off" then return end
    local rw, rh = 270 * s, 172 * s
    if big_radar then rw, rh = 470 * s, 300 * s end
    local rx = 96 * s
    local bh, gap = 8 * s, 3 * s
    local ry = H - 55 * s - bh - gap - rh
    -- чёрная подложка вокруг карты и полос
    g.setColor(0, 0, 0, 0.6); g.rectangle("fill", rx - gap, ry - gap, rw + gap * 2, rh + bh + gap * 3)
    g.setScissor(rx, ry, rw, rh)
    local ok, err = pcall(radar_body, rx, ry, rw, rh, s, now, pl)
    g.setScissor()
    g.setBlendMode("alpha")
    if not ok then log.warn("[gta_hud] радар: " .. tostring(err)) end
    -- полосы: здоровье слева, броня справа — поровну
    local by = ry + rh + gap
    local w1 = rw / 2 - gap / 2
    local low = hp < 0.25
    local blink = low and math.floor(now * 3) % 2 == 0
    bar(rx, by, w1, bh, hp, low and C.hp_low or C.hp, low and C.hp_low_bg or C.hp_bg)
    if blink then g.setColor(1, 1, 1, 0.25); g.rectangle("fill", rx, by, w1, bh) end
    bar(rx + w1 + gap, by, rw - w1 - gap, bh, armor, C.armor, C.armor_bg)
end

local function draw_top_right(W, H, s, now, money)
    local right = W - 96 * s
    local y = 38 * s
    -- звёзды розыска: пустые серые слева, белые справа; мигают, пока полиция ищет
    local wanted = preview and { stars = 2, max = 5, searching = math.floor(now) % 4 == 0 } or bp.wanted
    if wanted.stars > 0 then
        local r, step = 14 * s, 33 * s
        for i = 1, wanted.max do
            local cx = right - r - (wanted.max - i) * step
            local lit = i > wanted.max - wanted.stars
            if lit and wanted.searching and math.floor(now * 4) % 2 == 0 then lit = false end
            if lit then star(cx, y + r, r, { 1, 1, 1 }, 1) else star(cx, y + r, r, { 0.55, 0.55, 0.55 }, 0.55) end
        end
        y = y + r * 2 + 10 * s
    end
    -- изменение денег: «+₱12» зелёным над суммой
    local f = font("money", 44 * s)
    local show_delta = now - money_delta_t < 4 and money_delta ~= 0
    if show_delta then
        g.setFont(f)
        local a = math.min(1, (4 - (now - money_delta_t)) / 0.6)
        local c = money_delta > 0 and C.money or C.loss
        outlined_money(money_delta > 0 and "+" or "-", math.abs(money_delta), y, right, c[1], c[2], c[3], a)
        y = y + f:getHeight() * 0.9
    end
    if MONEY_ALWAYS or now - money_seen_t < 6 then
        g.setFont(f)
        outlined_money("", money, y, right, 1, 1, 1, 1)
        y = y + f:getHeight() * 0.95
    end
    -- оружие: иконка (модель игры ставит love.update) и патроны слева от неё
    local wy = y + 6 * s
    weapon_y = { right = right, y = wy, s = s }
    local clip, rest = weapon.clip, weapon.rest
    if preview then clip, rest = 12, 240 end
    if (weapon.sid > 0 or preview) and clip and not in_vehicle then
        local iw = ICON_W * s
        if preview then                                       -- в песочнице модели нет: силуэт-заглушка
            g.setColor(1, 1, 1, 0.85); g.rectangle("fill", right - iw, wy + 14 * s, iw * 0.8, 12 * s, 2, 2)
            g.rectangle("fill", right - iw * 0.45, wy + 22 * s, 10 * s, 18 * s, 2, 2)
        end
        local fb, fs = font("money", 30 * s), font("money", 24 * s)
        local tx = right - iw - 10 * s
        g.setFont(fb)
        local cw = fb:getWidth(tostring(clip))
        outlined(tostring(clip), 0, wy + 6 * s, tx, "right", 1, 1, 1, 1, 2)
        if rest then
            g.setFont(fs)
            outlined(tostring(rest), 0, wy + 12 * s, tx - cw - 12 * s, "right", 0.75, 0.75, 0.75, 1, 2)
        end
    end
end

-- подсказка (вместо окна «Подсказка» игры): как help text в GTA V
local help = nil                -- { text, t, dur }
-- Подсказки игры про компас и миникарту справа вверху: в этом HUD их место занимает радар слева внизу.
-- Пары «что заменить — на что» (простой текст, без шаблонов Lua), по порядку; русские и английские тексты игры.
local TUTORIAL_REWRITE = {
    { "В правом верхнем углу экрана находится компас", "В левом нижнем углу экрана находится радар" },
    { "в правом верхнем углу экрана", "в левом нижнем углу экрана" },
    { "В правом верхнем углу экрана", "В левом нижнем углу экрана" },
    { "Красный целеуказатель показывает", "Красная метка на радаре показывает" },
    { "миникарту", "радар" }, { "миникарта", "радар" }, { "миникарте", "радаре" }, { "миникарты", "радара" },
    { "компасом", "радаром" }, { "компасе", "радаре" }, { "компаса", "радара" }, { "компас", "радар" },
    { "upper right corner", "lower left corner" }, { "top right corner", "bottom left corner" },
    { "red pointer", "red marker on the radar" },
    { "minimap", "radar" }, { "mini-map", "radar" }, { "compass", "radar" },
}
local function plain_replace(s, from, to)
    local out, i = {}, 1
    while true do
        local a, b = s:find(from, i, true)
        if not a then break end
        out[#out + 1] = s:sub(i, a - 1); out[#out + 1] = to
        i = b + 1
    end
    out[#out + 1] = s:sub(i)
    return table.concat(out)
end
local function rewrite_tutorial(text)
    if radar_mode == "off" then return text end                -- радара нет — оставить как есть
    local low = text:lower()
    if not (text:find("омпас", 1, true) or text:find("иникарт", 1, true) or low:find("compass", 1, true)
            or low:find("minimap", 1, true) or low:find("mini-map", 1, true)) then return text end
    for _, r in ipairs(TUTORIAL_REWRITE) do text = plain_replace(text, r[1], r[2]) end
    return text
end

events.on("tutorial", function(_, text)
    if not enabled or not text or text == "" then return end
    text = rewrite_tutorial(text:gsub("\r", ""):gsub("%s+$", ""))
    help = { text = text, t = love.timer.getTime(), dur = math.max(7, math.min(20, #text / 18)) }
end)

local function draw_help(s, now, x, y, w)
    if not help then return y end
    local age = now - help.t
    if age > help.dur then help = nil; return y end
    local a = math.min(1, (help.dur - age) / 0.5, age / 0.2)
    local f = font("bold", 19 * s)
    g.setFont(f)
    local pad = 16 * s
    local _, lines = f:getWrap(help.text, w - pad * 2)
    local h = #lines * f:getHeight() + pad * 2
    g.setColor(0, 0, 0, 0.8 * a); g.rectangle("fill", x, y, w, h)
    g.setColor(1, 1, 1, a); g.printf(help.text, x + pad, y + pad, w - pad * 2, "left")
    return y + h + 8 * s
end

-- сообщения: чёрная плашка слева вверху, как подсказки GTA V
local function draw_messages(s, now)
    local f = font("bold", 19 * s)
    local x, y, w = 26 * s, 26 * s, 430 * s
    y = draw_help(s, now, x, y, w)
    g.setFont(f)
    for i = 1, #msgs do
        local m = msgs[i]
        local age = now - m.t
        if age < MSG_TIME then
            local a = math.min(1, (MSG_TIME - age) / 0.6, age / 0.15)
            local _, lines = f:getWrap(m.text, w - 28 * s)
            local h = #lines * f:getHeight() + 22 * s
            g.setColor(0, 0, 0, 0.78 * a); g.rectangle("fill", x, y, w, h)
            g.setColor(1, 1, 1, a); g.printf(m.text, x + 14 * s, y + 11 * s, w - 28 * s, "left")
            y = y + h + 6 * s
        end
    end
end

-- оружие в руках: SID -> модель иконки игры, патроны из счётчика родного HUD
local function hide_icon()
    if weapon.shown and hud.remove_model then hud.remove_model(ICON_ID) end
    weapon.shown = false
end
update_weapon = function()
    if type(hud) ~= "table" or not hud.item_model then return end
    local sid = read(P.weapon_sid, 0)
    if sid ~= weapon.sid then
        weapon.sid = sid
        weapon.model = sid > 0 and read(function() return (select(2, hud.item_model(sid))) end, nil) or nil
        weapon.name = sid > 0 and read(function() return ent.sid_name(sid) end, nil) or nil
        hide_icon()
    end
    weapon.clip, weapon.rest = nil, nil
    if sid > 0 then weapon.clip, weapon.rest = hud.ammo() end
    -- иконка: объект-модель HUD справа под деньгами (рисует игра, поэтому ставим из потока игры, здесь)
    if sid > 0 and weapon.model and weapon_y and not in_vehicle then
        local s = weapon_y.s
        local x, y = weapon_y.right - ICON_W * s / 2, weapon_y.y + 24 * s
        if not weapon.shown or weapon.x ~= x or weapon.y ~= y then
            local ok = pcall(hud.add_model, ICON_ID, weapon.model, x, y, ICON_SCALE * s)
            weapon.shown, weapon.x, weapon.y = ok, x, y
        end
    else
        hide_icon()
    end
end

-- ---------------------------------------------------------------- диалоги
-- Родные панели диалога (реплика сверху, варианты снизу) заменены своими. Логику, голоса и тексты оставляет игра:
-- ядро (hud.override_dialog) только не строит её панели и отдаёт тексты событиями. Портреты — те же модели
-- голов, что у игры (hud.add_model), в своей рамке.
local DLG_PORTRAIT_ID = 2991    -- свой объект HUD: портрет говорящего
local DLG_CHOICE_PORTRAIT_ID = 2992
local DLG_MOUSE = true          -- варианты можно выбирать мышью (на время выбора ввод забирает интерфейс)
local BIT_LINE, BIT_CHOICES = 0x8, 0x200

local dlg = { line = nil, choices = nil, hover = nil, captured = false, rows = {} }
local dlg_models = {}           -- [номер объекта] = { sid, x, y, s } — что уже поставлено

-- диалог мода (bp.dialog) открыт: реплика и варианты — по его стадии, а не по маске игры
local function scripted() return not preview and bp.dialog.active() end

local function dlg_mask(bit)
    if preview then return true end
    if scripted() then
        if bit == BIT_LINE then return bp.dialog.line_shown() end
        return bp.dialog.choices_shown()
    end
    if type(hud) ~= "table" or not hud.mask then return false end
    local m = hud.mask()
    return m ~= nil and (m & bit) ~= 0
end

local function sid_name(sid)
    if preview then return sid == 1 and "Сол Майерс" or "Редактор" end
    return read(function() return ent.sid_name(sid) end, nil)
end

events.on("dialog_line", function(text, sid)
    if not enabled then return end
    if sid == 0 or text == "" then dlg.line = nil; return end
    dlg.line = { text = text, sid = sid, name = sid_name(sid), t = love.timer.getTime() }
end)
events.on("dialog_choices", function(list, sid, selectable)
    if not enabled then return end
    dlg.choices = { list = list, sid = sid, name = sid_name(sid), selectable = selectable, t = love.timer.getTime() }
    dlg.hover = nil
end)

local function dlg_line_active() return dlg.line ~= nil and dlg_mask(BIT_LINE) end
local function dlg_choices_active() return dlg.choices ~= nil and #dlg.choices.list > 0 and dlg_mask(BIT_CHOICES) end
local function dlg_active() return dlg_line_active() or dlg_choices_active() end

-- портрет: модель головы игры (иконка SID) в точке x, y (центр), ставится из потока игры (love.update)
local function dlg_model(id, sid, x, y, sc)
    local cur = dlg_models[id]
    if not sid then
        if cur and hud.remove_model then hud.remove_model(id) end
        dlg_models[id] = nil
        return
    end
    if cur and cur.sid == sid and cur.x == x and cur.y == y then return end
    local model = read(function() return (select(2, hud.item_model(sid))) end, nil)
    if model and pcall(hud.add_model, id, model, x, y, sc, 1) then
        dlg_models[id] = { sid = sid, x = x, y = y }
    elseif cur then
        hud.remove_model(id); dlg_models[id] = nil
    end
end

-- раскладка (одна на update и draw): субтитр внизу по центру, варианты над ним
local function dlg_layout(W, H, s)
    local L = {}
    L.pw = 92 * s                                           -- рамка портрета
    L.sub_w = math.min(W * 0.62, 1180 * s)
    L.sub_x = (W - L.sub_w) / 2
    L.sub_y = H - 190 * s
    L.ch_w = math.min(W * 0.46, 860 * s)
    L.ch_x = (W - L.ch_w) / 2
    return L
end

local function dlg_update(s)
    if type(hud) ~= "table" or not hud.add_model or preview then return end
    local W, H = g.getDimensions()
    local L = dlg_layout(W, H, s)
    if dlg_line_active() then
        dlg_model(DLG_PORTRAIT_ID, dlg.line.sid, L.sub_x + L.pw / 2, L.sub_y + L.pw / 2, s)
    else
        dlg_model(DLG_PORTRAIT_ID, nil)
    end
    if dlg_choices_active() and dlg.ch_top and not dlg_line_active() then
        dlg_model(DLG_CHOICE_PORTRAIT_ID, dlg.choices.sid, L.ch_x - L.pw * 0.55, dlg.ch_top + L.pw * 0.45, s * 0.9)
    else
        dlg_model(DLG_CHOICE_PORTRAIT_ID, nil)
    end
    -- мышь: забрать ввод, пока выбираем
    local want = (DLG_MOUSE and enabled and dlg_choices_active() and dlg.choices.selectable and not dlg_line_active())
        or scripted()
    if want ~= dlg.captured then ui.capture(want); dlg.captured = want end
end

local ACCENT = { 0.93, 0.66, 0.24 }                          -- янтарь (Сталкер 2) — в тон «+₱» и звёздам

-- рамка портрета: только линии и уголки, внутри пусто — модель рисует игра, под нашим слоем
local function portrait_frame(x, y, w, a)
    g.setLineWidth(1.5)
    g.setColor(1, 1, 1, 0.22 * a); g.rectangle("line", x, y, w, w)
    local c = w * 0.18
    g.setLineWidth(3)
    g.setColor(ACCENT[1], ACCENT[2], ACCENT[3], a)
    g.line(x, y + c, x, y, x + c, y)
    g.line(x + w - c, y + w, x + w, y + w, x + w, y + w - c)
end

local function gradient_band(x, y, w, h, a)
    -- мягкая полоса: плотная середина, края растворяются (без жёсткой рамки)
    -- середина сплошная, края растворяются узкими (по 2 px) полосами встык — без швов и ступенек
    local fade = math.floor(w * 0.18)
    local alpha = 0.66 * a
    g.setColor(0.03, 0.035, 0.04, alpha); g.rectangle("fill", math.floor(x) + fade, y, math.floor(w - fade * 2), h)
    for i = 0, fade - 1, 2 do
        local k = (i + 1) / fade
        k = k * k * (3 - 2 * k)                                -- smoothstep
        g.setColor(0.03, 0.035, 0.04, alpha * k)
        local sw = math.min(2, fade - i)                      -- последняя полоса не заходит на середину
        g.rectangle("fill", math.floor(x) + i, y, sw, h)
        g.rectangle("fill", math.floor(x) + math.floor(w - fade * 2) + fade * 2 - i - sw, y, sw, h)
    end
end

local function draw_dialog_line(W, H, s, now, L)
    local d = dlg.line
    local a = math.min(1, (now - d.t) / 0.18)
    local tx = L.sub_x + L.pw + 22 * s
    local tw = L.sub_w - L.pw - 22 * s
    local fname, ftext = font("bold", 17 * s), font("bold", 23 * s)
    local _, lines = ftext:getWrap(d.text, tw)
    local th = #lines * ftext:getHeight() * 1.08
    local h = math.max(L.pw, 26 * s + th)
    gradient_band(tx - 40 * s, L.sub_y - 14 * s, tw + 80 * s, h + 28 * s, a)
    portrait_frame(L.sub_x, L.sub_y, L.pw, a)
    if preview then                                          -- в песочнице моделей нет: силуэт
        g.setColor(1, 1, 1, 0.12 * a); g.circle("fill", L.sub_x + L.pw / 2, L.sub_y + L.pw * 0.42, L.pw * 0.2)
        g.rectangle("fill", L.sub_x + L.pw * 0.22, L.sub_y + L.pw * 0.68, L.pw * 0.56, L.pw * 0.32, 8, 8)
    end
    g.setFont(fname)
    g.setColor(ACCENT[1], ACCENT[2], ACCENT[3], a)
    g.print(bp.inventory.upper(d.name or ""), tx, L.sub_y)
    g.setFont(ftext)
    g.setColor(0, 0, 0, 0.7 * a); g.printf(d.text, tx + 1.5 * s, L.sub_y + 26 * s + 1.5 * s, tw, "left")
    g.setColor(1, 1, 1, a); g.printf(d.text, tx, L.sub_y + 26 * s, tw, "left")
end

local function draw_dialog_choices(W, H, s, now, L, lift)
    local c = dlg.choices
    local a = math.min(1, (now - c.t) / 0.2)
    local f = font("bold", 21 * s)
    local fk = font("bold", 15 * s)
    local pad, gap = 14 * s, 6 * s
    -- высота списка, чтобы он стоял над субтитром
    local rows, total = {}, 0
    for i, text in ipairs(c.list) do
        local _, lines = f:getWrap(text, L.ch_w - 70 * s)
        local h = #lines * f:getHeight() + pad * 2
        rows[i] = { text = text, h = h }
        total = total + h + gap
    end
    local y = H - 120 * s - total - (lift or 0)
    dlg.ch_top = y - 34 * s
    -- шапка: кто отвечает
    g.setFont(font("bold", 16 * s))
    g.setColor(ACCENT[1], ACCENT[2], ACCENT[3], a)
    g.print(((c.name or "") ~= "" and c.name:upper() .. "  ·  " or "") .. (c.selectable and "ВЫБЕРИТЕ ОТВЕТ" or ""), L.ch_x, y - 30 * s)
    g.setColor(1, 1, 1, 0.25 * a); g.rectangle("fill", L.ch_x, y - 8 * s, L.ch_w, 1)
    if not lift then portrait_frame(L.ch_x - L.pw * 1.0, dlg.ch_top, L.pw * 0.9, a) end   -- над репликой портрет у реплики
    local mx, my = love.mouse.getPosition()
    dlg.rows = {}
    for i, r in ipairs(rows) do
        local over = dlg.captured and mx >= L.ch_x and mx < L.ch_x + L.ch_w and my >= y and my < y + r.h
        if over then dlg.hover = i end
        local hot = dlg.hover == i
        -- фон строки: тёмный, у выбранной — светлее и янтарная черта слева
        g.setColor(0.04, 0.045, 0.05, (hot and 0.86 or 0.62) * a); g.rectangle("fill", L.ch_x, y, L.ch_w, r.h)
        if hot then
            g.setColor(ACCENT[1], ACCENT[2], ACCENT[3], a); g.rectangle("fill", L.ch_x, y, 4 * s, r.h)
            g.setColor(1, 1, 1, 0.06 * a); g.rectangle("fill", L.ch_x, y, L.ch_w, r.h)
        end
        -- клавиша
        if c.selectable then
            local kw, kh = 30 * s, 26 * s
            local kx, ky = L.ch_x + 16 * s, y + (r.h - kh) / 2
            g.setColor(hot and ACCENT[1] or 1, hot and ACCENT[2] or 1, hot and ACCENT[3] or 1, (hot and 1 or 0.85) * a)
            g.setLineWidth(1.5); g.rectangle("line", kx, ky, kw, kh, 4, 4)
            g.setFont(fk); g.printf(tostring(i), kx, ky + (kh - fk:getHeight()) / 2, kw, "center")
        end
        g.setFont(f)
        g.setColor(1, 1, 1, (hot and 1 or 0.88) * a)
        g.printf(r.text, L.ch_x + 62 * s, y + pad, L.ch_w - 70 * s, "left")
        dlg.rows[i] = { y = y, h = r.h }
        y = y + r.h + gap
    end
end

local function draw_dialog(W, H, s, now)
    local L = dlg_layout(W, H, s)
    if dlg_choices_active() and not dlg_line_active() then draw_dialog_choices(W, H, s, now, L) end
    if dlg_line_active() then draw_dialog_line(W, H, s, now, L) end
    if dlg.captured then g.setColor(1, 1, 1, 0.5); g.setFont(font("bold", 13 * s))
        g.printf("1–9 / F1–F9 или мышь — ответ", 0, H - 40 * s, W, "center") end
end

local function dlg_pick(i)
    if not dlg.choices or not dlg.choices.list[i] then return end
    if preview then dlg.choices = nil; return end
    if scripted() then return bp.dialog.select(i) end
    pcall(hud.dialog_select, i)
end

local function dlg_keypressed(key)
    if not dlg.captured then return false end
    if scripted() then                                       -- цифры, Esc, пропуск реплики — у bp.dialog
        if not dlg_choices_active() then return true end
        if key == "up" then dlg.hover = math.max(1, (dlg.hover or 2) - 1)
        elseif key == "down" then dlg.hover = math.min(#dlg.choices.list, (dlg.hover or 0) + 1)
        elseif (key == "return" or key == "space") and dlg.hover then dlg_pick(dlg.hover) end
        return true
    end
    local n = tonumber(key:match("^f(%d)$") or key:match("^(%d)$") or key:match("^kp(%d)$"))
    if n and n >= 1 then dlg_pick(n); return true end
    if key == "up" then dlg.hover = math.max(1, (dlg.hover or 2) - 1); return true end
    if key == "down" then dlg.hover = math.min(#dlg.choices.list, (dlg.hover or 0) + 1); return true end
    if key == "return" or key == "space" then if dlg.hover then dlg_pick(dlg.hover) end; return true end
    -- Esc — как у игры: прервать разговор (если он не обязательный). Ввод не отпускаем: родная панель выбора
    -- спрятана, без захвата игра осталась бы в разговоре без окна; захват снимется сам, когда разговор кончится
    if key == "escape" then
        if hud.dialog_cancel then pcall(hud.dialog_cancel) end
        return true
    end
    return true
end

local function dlg_mousepressed(x, y, button)
    if not dlg.captured or button ~= 1 then return end
    for i, r in pairs(dlg.rows) do
        if y >= r.y and y < r.y + r.h then dlg_pick(i); return end
    end
end

local function dlg_reset()
    dlg_model(DLG_PORTRAIT_ID, nil); dlg_model(DLG_CHOICE_PORTRAIT_ID, nil)
    if dlg.captured then ui.capture(false); dlg.captured = false end
end


-- ---------------------------------------------------------------- фракции: значок и «кто идёт?»
-- Данные — bp.side.alert() / changes() / challenge(): то же, что показывала игра (значок фракции слева и варианты
-- ответа в панели слотов). Портреты — из атласа игры hud\signal_g.tga, значки ответов — модели игры (hud.add_model).
local FS = K.faction_signal
local CH_ICON_IDS = { 2993, 2994, 2995, 2996 }  -- свои объекты HUD: значки вариантов ответа
local ALERT_HOLD = 1.2                          -- сколько держать карточку после того, как игра её сняла, с
local CHANGE_TIME = 4                           -- сколько видно «отношение изменилось», с
local fac = { alert = nil, alert_t = -100, changes = {}, ch = nil, icons = {}, ch_layout = nil }
local atlas
local function signal_atlas()
    if atlas == nil then
        local ok, img = pcall(g.newImage, "game:TEXTURES/HUD/signal_g.tga")
        if not ok and not preview then ok, img = pcall(bp.texture.image, FS.atlas) end
        atlas = ok and img or false
        if not ok then log.warn("[gta_hud] атлас фракций: " .. tostring(img)) end
    end
    return atlas or nil
end
local quads = {}
local function face_quad(side, row)
    local key = side * 10 + row
    if not quads[key] then
        local A = FS.atlas_size
        quads[key] = g.newQuad((side - 1) * FS.cell_w, row * FS.cell_h, FS.cell_w, FS.face, A, A)
    end
    return quads[key]
end
local C_WARN, C_ALARM, C_GOOD = { 1.0, 0.82, 0.2 }, { 1.0, 0.3, 0.25 }, { 0.45, 0.9, 0.4 }
local ALERT_TEXT = {
    [1] = { "Вас видят: чужая территория", { 0.85, 0.85, 0.85 } },
    [2] = { "Вас подозревают", C_WARN },
    [3] = { "Тревога! Вас атакуют", C_ALARM },
    [4] = { "Вас подозревают", C_WARN },
    [5] = { "Фракция к вам расположена", C_GOOD },
    [6] = { "Вы враг для этой фракции", C_ALARM },
}
local DEMO_CH = { side = 4, options = {
    { key = "f1", kind = "lie", text = "Не стреляй, я свой!", sid = 0 },
    { key = "f2", kind = "bribe", text = "Держи, это тебе. Договорились?", sid = 0 } } }

local function side_rank(side)
    if preview then return ({ [2] = 35, [3] = -60, [4] = -42 })[side] or 0 end
    return read(function() return bp.side.rank(side) end, 0)
end

-- Фракции без портрета в атласе: фото-модель игры (такими же моделями игра рисует лица в диалогах).
-- Своего значка у мирных и полиции в игре нет — постоянное фото горожанина и полицейского.
local CARD_FACE_IDS = { 2997, 2998, 2999 }       -- свои объекты HUD: фото на карточках
local FACE_MODEL = { [7] = "inventory\\i_photo_grandf.rf2", [8] = "inventory\\i_photo_policeman.rf2" }
local face_failed = {}                           -- модель не загрузилась — рисуем силуэт

local function update_factions(now)
    if preview then return end
    local a = read(bp.side.alert, nil)
    if a and a.level >= 1 and a.level <= 6 and bp.side.known(a.side) then fac.alert, fac.alert_t = a, now end
    if fac.alert and now - fac.alert_t > ALERT_HOLD then fac.alert = nil end
    for side, sign in pairs(read(bp.side.changes, {})) do
        if not bp.side.known(side) then goto skip end          -- только настоящие фракции
        local c = fac.changes[side]
        if not c or c.sign ~= sign or now - c.t > 2.5 then fac.changes[side] = { sign = sign, t = now } end
        ::skip::
    end
    for side, c in pairs(fac.changes) do if now - c.t > CHANGE_TIME then fac.changes[side] = nil end end
    local ch = read(bp.side.challenge, nil)
    if ch then
        ch.t = fac.ch and fac.ch.t or now
        if not ch.side and fac.alert then ch.side = fac.alert.side end
    end
    fac.ch = ch
end

-- значки вариантов ответа: модели игры, ставятся из потока игры (love.update)
local function update_challenge_icons()
    if type(hud) ~= "table" or not hud.add_model or preview then return end
    local want = {}
    if fac.ch and fac.ch_layout then
        for i, o in ipairs(fac.ch.options) do
            local pos = fac.ch_layout[i]
            if pos and o.sid > 0 and CH_ICON_IDS[i] then want[CH_ICON_IDS[i]] = { sid = o.sid, x = pos.x, y = pos.y, sc = pos.sc } end
        end
    end
    for _, id in ipairs(CH_ICON_IDS) do
        local w, cur = want[id], fac.icons[id]
        if not w then
            if cur then hud.remove_model(id); fac.icons[id] = nil end
        elseif not cur or cur.sid ~= w.sid or cur.x ~= w.x or cur.y ~= w.y then
            local model = read(function() return (select(2, hud.item_model(w.sid))) end, nil)
            if model and pcall(hud.add_model, id, model, w.x, w.y, w.sc) then fac.icons[id] = w
            elseif cur then hud.remove_model(id); fac.icons[id] = nil end
        end
    end
end
local function update_card_faces()
    if type(hud) ~= "table" or not hud.add_model or preview then return end
    local want = {}
    for i, c in ipairs(fac.card_layout or {}) do
        local m = FACE_MODEL[c.side]
        if m and CARD_FACE_IDS[i] then want[CARD_FACE_IDS[i]] = { model = m, x = c.x, y = c.y, sc = c.sc } end
    end
    for _, id in ipairs(CARD_FACE_IDS) do
        local w, cur = want[id], fac.icons[id]
        if not w then
            if cur then hud.remove_model(id); fac.icons[id] = nil end
        elseif not cur or cur.model ~= w.model or cur.x ~= w.x or cur.y ~= w.y then
            local ok, placed = pcall(hud.add_model, id, w.model, w.x, w.y, w.sc, 1)
            if ok and placed then fac.icons[id] = w
            else
                face_failed[w.model] = true
                log.warn("[gta_hud] фото фракции не загружено: " .. w.model .. (ok and "" or (" — " .. tostring(placed))))
                if cur then hud.remove_model(id); fac.icons[id] = nil end
            end
        end
    end
end
-- панель слотов игры (бит 0x200000): в ней и «кто идёт?», и быстрый обыск F1–F12 — прячем только при вопросе
local slots_hidden = false
local function hide_slot_panel(on)
    if on == slots_hidden or type(hud) ~= "table" or not hud.hide_object then return end
    for _, id in ipairs(K.hud.slot_panel_objects) do hud.hide_object(id, on) end
    slots_hidden = on
end
local function remove_challenge_icons()
    for _, id in ipairs(CARD_FACE_IDS) do
        if fac.icons[id] and type(hud) == "table" and hud.remove_model then hud.remove_model(id) end
        fac.icons[id] = nil
    end
    for _, id in ipairs(CH_ICON_IDS) do
        if fac.icons[id] and type(hud) == "table" and hud.remove_model then hud.remove_model(id) end
        fac.icons[id] = nil
    end
end

-- полоса отношения -100..100: красный — жёлтый — зелёный, белая отметка
local function relation_bar(x, y, w, h, rank, a)
    local n = 24
    for i = 0, n - 1 do
        local k = i / (n - 1)
        local r = k < 0.5 and 1 or 1 - (k - 0.5) * 1.6
        local gg = k < 0.5 and 0.25 + k * 1.4 or 0.95
        g.setColor(r, gg, 0.15, 0.85 * a)
        g.rectangle("fill", x + w * i / n, y, w / n + 0.5, h)
    end
    local mx = x + w * (math.max(-100, math.min(100, rank)) + 100) / 200
    g.setColor(0, 0, 0, a); g.rectangle("fill", mx - 3, y - 4, 6, h + 8)
    g.setColor(1, 1, 1, a); g.rectangle("fill", mx - 1.5, y - 3, 3, h + 6)
end

local function arrow(cx, cy, r, up, c, a)
    g.setColor(c[1], c[2], c[3], a)
    if up then g.polygon("fill", cx - r, cy + r * 0.6, cx + r, cy + r * 0.6, cx, cy - r * 0.8)
    else g.polygon("fill", cx - r, cy - r * 0.6, cx + r, cy - r * 0.6, cx, cy + r * 0.8) end
end

-- карточка фракции: портрет (у фракций без портрета — цветной квадрат), имя, строка состояния, полоса отношения
local function faction_card(x, y, s, side, row, status, scolor, a, blink, sign)
    s = s * 0.8
    local w, h, pw = 360 * s, 96 * s, 80 * s
    local img = side >= 1 and side <= FS.faces and signal_atlas()
    local px, py = x + 8 * s, y + 8 * s
    if img then
        gradient_band(x - 10 * s, y, w + 20 * s, h, a)
        g.setColor(1, 1, 1, a)
        g.draw(img, face_quad(side, row), px, py, 0, pw / FS.cell_w, pw / FS.face)
    else
        -- голову рисует игра под нашим слоем: под портретом фона нет, только цветная подложка по краям
        gradient_band(px + pw + 2 * s, y, w - pw - 8 * s, h, a)
        g.setColor(scolor[1], scolor[2], scolor[3], 0.25 * a)
        g.rectangle("fill", px, py + pw - 6 * s, pw, 6 * s)
        if FACE_MODEL[side] and not face_failed[FACE_MODEL[side]] and not preview then
            fac.card_layout[#fac.card_layout + 1] = { side = side, x = px + pw / 2, y = py + pw / 2, sc = 0.87 * s }
        else                                   -- своего портрета у фракции в игре нет: силуэт на цветном фоне
            g.setColor(scolor[1] * 0.55, scolor[2] * 0.55, scolor[3] * 0.55, 0.9 * a); g.rectangle("fill", px, py, pw, pw)
            g.setColor(0.08, 0.08, 0.09, 0.85 * a)
            g.circle("fill", px + pw / 2, py + pw * 0.38, pw * 0.19)
            g.rectangle("fill", px + pw * 0.18, py + pw * 0.64, pw * 0.64, pw * 0.36, pw * 0.2, pw * 0.2)
            g.setColor(0, 0, 0, 0)
        end
    end
    local fa = blink and (0.55 + 0.45 * math.abs(math.sin(love.timer.getTime() * 5))) or 1
    g.setLineWidth(2)
    g.setColor(scolor[1], scolor[2], scolor[3], fa * a); g.rectangle("line", px, py, pw, pw)
    local tx, tw = px + pw + 14 * s, w - pw - 30 * s
    g.setFont(font("bold", 20 * s))
    g.setColor(1, 1, 1, a); g.print(bp.inventory.upper(bp.side.name(side)), tx, y + 8 * s)
    local sx = tx
    if sign then arrow(tx + 8 * s, y + 46 * s, 8 * s, sign > 0, scolor, a); sx = tx + 22 * s end
    g.setFont(font("bold", 16 * s))
    g.setColor(scolor[1], scolor[2], scolor[3], fa * a); g.print(status, sx, y + 36 * s)
    local rank = side_rank(side)
    relation_bar(tx, y + 72 * s, tw - 50 * s, 7 * s, rank, a)
    g.setFont(font("bold", 15 * s))
    g.setColor(1, 1, 1, 0.9 * a)
    g.printf(("%s%d"):format(rank > 0 and "+" or "", math.floor(rank + 0.5)), tx + tw - 46 * s, y + 64 * s, 46 * s, "right")
    return y + h + 6 * s
end

local MAX_CARDS = 4
local function draw_factions(W, H, s, now)
    fac.card_layout = {}
    local x, y = W - 96 * s - 360 * s * 0.8, H * 0.25     -- справа, под деньгами и оружием (слева — подсказки)
    local n = 0
    local a_al = fac.alert and math.max(0, math.min(1, (ALERT_HOLD - (now - fac.alert_t)) / 0.4)) or 0
    if fac.alert and a_al > 0 then
        local lv = fac.alert.level
        local t = ALERT_TEXT[lv] or ALERT_TEXT[1]
        local status = t[1]
        if fac.ch and fac.ch.side == fac.alert.side then status = "Спрашивают: «Кто идёт?»" end
        y = faction_card(x, y, s, fac.alert.side, FS.rows[lv] or 0, status, t[2], a_al, lv == 2 or lv >= 4)
        n = 1
    end
    local order = {}
    for side in pairs(fac.changes) do order[#order + 1] = side end
    table.sort(order, function(a, b) return fac.changes[a].t > fac.changes[b].t end)   -- свежие сверху
    for _, side in ipairs(order) do
        if n >= MAX_CARDS then break end
        n = n + 1
        local c = fac.changes[side]
        local age = preview and 1 or now - c.t
        local a = math.max(0, math.min(1, (CHANGE_TIME - age) / 0.5, age / 0.15))
        local up = c.sign > 0
        y = faction_card(x, y, s, side, up and 1 or 3, up and "Отношение улучшилось" or "Отношение ухудшилось",
            up and C_GOOD or C_ALARM, a, false, c.sign)
    end
end

-- «Кто идёт?»: справа внизу — клавиша, значок игры, реплика Сола и что будет
local CH_HINT = {
    lie = "Солгать — пропустят с шансом 35 %",
    bribe = "Дать взятку — пропустят",
    friend = "Сказать правду — вы свой",
    silent = "Промолчать",
}
local function key_cap(x, y, s, label, a)
    local f = font("bold", 18 * s)
    local w = math.max(40 * s, f:getWidth(label) + 16 * s)
    g.setColor(1, 1, 1, 0.95 * a); g.rectangle("fill", x, y, w, 34 * s, 4 * s, 4 * s)
    g.setColor(0.05, 0.05, 0.06, a); g.setFont(f)
    g.printf(label, x, y + 17 * s - f:getHeight() / 2, w, "center")
    return w
end
local function draw_challenge(W, H, s, now)
    local ch = preview and preview.challenge and DEMO_CH or fac.ch
    if not ch then fac.ch_layout = nil; return end
    local a = math.min(1, (now - (ch.t or now)) / 0.2)
    local w = 520 * s
    local x = W - w - 40 * s
    local rh = 74 * s
    local h = 70 * s + #ch.options * rh + 26 * s
    local y = H - h - 60 * s
    if in_vehicle then                         -- в технике справа внизу спидометр: панель — над радаром слева
        x = 96 * s
        local top = H - 60 * s
        if radar_mode ~= "off" then top = H - 55 * s - 11 * s - (big_radar and 300 or 172) * s - 10 * s end
        y = top - h
    end
    gradient_band(x - 20 * s, y, w + 40 * s, h, a)
    g.setColor(ACCENT[1], ACCENT[2], ACCENT[3], a)
    g.rectangle("fill", x, y, 4 * s, h)
    g.setFont(font("bold", 15 * s))
    local known = ch.side and bp.side.known(ch.side)
    local who = known and bp.inventory.upper(bp.side.name(ch.side)) or "ВРАГ"
    local singular = not known or ch.side == 3 or ch.side == 6 or ch.side == 8   -- Наркомафия, ЦРУ, Полиция; остальные — мн. ч.
    g.print(who .. (singular and " СПРАШИВАЕТ" or " СПРАШИВАЮТ"), x + 18 * s, y + 12 * s)
    g.setFont(font("bold", 22 * s)); g.setColor(1, 1, 1, a)
    g.print("«Кто идёт?»", x + 18 * s, y + 32 * s)
    local layout = {}
    local yy = y + 72 * s
    for i, o in ipairs(ch.options) do
        local kx = x + 18 * s
        local kw = key_cap(kx, yy + 11 * s, s, (o.key or ("f" .. i)):upper(), a)
        local ix, isz = kx + kw + 12 * s, 56 * s
        g.setColor(1, 1, 1, 0.08 * a); g.rectangle("fill", ix, yy, isz, isz, 4 * s, 4 * s)
        layout[i] = { x = ix + isz / 2, y = yy + isz / 2, sc = 0.7 * s }
        local tx = ix + isz + 14 * s
        local tw = x + w - tx - 10 * s
        g.setFont(font("bold", 18 * s)); g.setColor(1, 1, 1, a)
        g.printf(o.text and o.text ~= "" and ("«" .. o.text .. "»") or "Ответить", tx, yy + 2 * s, tw, "left")
        local c = o.kind == "lie" and C_WARN or o.kind == "bribe" and C_GOOD or { 0.8, 0.8, 0.8 }
        g.setFont(font("bold", 15 * s)); g.setColor(c[1], c[2], c[3], a)
        g.print(CH_HINT[o.kind] or "", tx, yy + 32 * s)
        yy = yy + rh
    end
    g.setFont(font("bold", 14 * s)); g.setColor(1, 1, 1, 0.6 * a)
    g.print("Промолчать — станут врагами", x + 18 * s, yy)
    fac.ch_layout = layout
end

-- ---------------------------------------------------------------- прицел (как в CS:GO) и меню его настройки (=)
-- Родной прицел игры — элемент маски 0x40 (объекты K.hud.crosshair.objects): пока он у игры включён (оружие
-- в руках, не оптика), рисуем свой. Динамический стиль раздвигается по разбросу оружия, который игра шлёт
-- прицелу (сообщение 0x8006 -> структура Crosshairs в Xenus, K.hud.crosshair).
local XH = K.hud.crosshair
local CROSS_SAVE = "gta_crosshair.lua"
local CROSS_DEFAULT = {
    show = "weapon", style = "static", t = false, dot = false,
    length = 2.9, thick = 1.1, gap = -1.9, outline = false, outline_t = 1.0,
    r = 0, g = 250, b = 50, use_alpha = true, alpha = 200,
}
local cross = {}
for k, v in pairs(CROSS_DEFAULT) do cross[k] = v end
local cross_saved = {}                -- как было при открытии меню («Отменить изменения»)
local CROSS_FIELDS = { "show", "style", "t", "dot", "length", "thick", "gap", "outline", "outline_t", "r", "g", "b",
                       "use_alpha", "alpha" }

local function cross_copy(from, to)
    for _, k in ipairs(CROSS_FIELDS) do to[k] = from[k] end
    return to
end
local function cross_save()
    local p = { "return {" }
    for _, k in ipairs(CROSS_FIELDS) do
        local v = cross[k]
        p[#p + 1] = (" %s = %s,"):format(k, type(v) == "string" and ("%q"):format(v) or tostring(v))
    end
    p[#p + 1] = " }\n"
    love.filesystem.write(CROSS_SAVE, table.concat(p))
end
local function cross_load()
    local chunk = love.filesystem.load(CROSS_SAVE)
    local ok, t = pcall(chunk or function() end)
    if ok and type(t) == "table" then
        for _, k in ipairs(CROSS_FIELDS) do
            if t[k] ~= nil and type(t[k]) == type(CROSS_DEFAULT[k]) then cross[k] = t[k] end
        end
    end
end

-- код для обмена: BPX1;стиль;показ;t;точка;длина;толщина;зазор;обводка;толщина обводки;r;g;b;прозрачность вкл;a
local function cross_code()
    local function b(v) return v and "1" or "0" end
    return ("BPX1;%s;%s;%s;%s;%.1f;%.1f;%.1f;%s;%.1f;%d;%d;%d;%s;%d"):format(cross.style, cross.show, b(cross.t),
        b(cross.dot), cross.length, cross.thick, cross.gap, b(cross.outline), cross.outline_t, cross.r, cross.g,
        cross.b, b(cross.use_alpha), cross.alpha)
end
local function cross_from_code(code)
    local f = {}
    for part in tostring(code or ""):gsub("%s", ""):gmatch("[^;]+") do f[#f + 1] = part end
    if f[1] ~= "BPX1" or #f < 15 then return false end
    local n = function(i) return tonumber(f[i]) end
    if not (n(6) and n(7) and n(8) and n(10) and n(11) and n(12) and n(13) and n(15)) then return false end
    cross.style, cross.show, cross.t, cross.dot = f[2], f[3], f[4] == "1", f[5] == "1"
    cross.length, cross.thick, cross.gap = n(6), n(7), n(8)
    cross.outline, cross.outline_t = f[9] == "1", n(10)
    cross.r, cross.g, cross.b, cross.use_alpha, cross.alpha = n(11), n(12), n(13), f[14] == "1", n(15)
    return true
end

-- разброс оружия от игры: 0 — без раздвижки
local function weapon_spread()
    if preview then return 0.5 + 0.5 * math.sin(love.timer.getTime() * 2) end
    if not module.base("Xenus.exe") then return 0 end
    local base = module.base("Xenus.exe") + XH.struct
    local ok, kind, v = pcall(function() return mem.read(base + XH.kind, "i32"), mem.read(base + XH.spread, "f32") end)
    if not ok or kind == 0 or v ~= v then return 0 end
    return math.max(0, math.min(1, (v * XH.spread_scale - 1) / 4))
end

-- сам прицел; s — масштаб экрана, spread 0..1 (динамический стиль)
local function draw_crosshair(cx, cy, s, c, spread)
    local u = 2.2 * s
    local len = math.floor(c.length * u + 0.5)
    local th = math.max(1, math.floor(c.thick * u * 0.9 + 0.5))
    local gap = math.floor(4 * s + c.gap * u * 0.8 + 0.5)
    if c.style == "dynamic" then gap = gap + math.floor((spread or 0) * 14 * s + 0.5) end
    cx, cy = math.floor(cx + 0.5), math.floor(cy + 0.5)
    local a = c.use_alpha and c.alpha / 255 or 1
    local o = c.outline and math.max(1, math.floor(c.outline_t * s + 0.5)) or 0
    local h0 = math.floor(th / 2)
    local bars = {}
    if c.style ~= "dot" and c.style ~= "circle" then
        bars[#bars + 1] = { cx + gap, cy - h0, len, th }                 -- вправо
        bars[#bars + 1] = { cx - gap - len, cy - h0, len, th }           -- влево
        bars[#bars + 1] = { cx - h0, cy + gap, th, len }                 -- вниз
        if not c.t then bars[#bars + 1] = { cx - h0, cy - gap - len, th, len } end   -- вверх (у Т-образного нет)
    end
    if c.dot or c.style == "dot" then bars[#bars + 1] = { cx - h0, cy - h0, th, th } end
    if o > 0 then
        g.setColor(0, 0, 0, a)
        for _, r in ipairs(bars) do g.rectangle("fill", r[1] - o, r[2] - o, r[3] + o * 2, r[4] + o * 2) end
        if c.style == "circle" then
            g.setLineWidth(th + o * 2); g.circle("line", cx, cy, math.max(2, gap + len / 2))
        end
    end
    g.setColor(c.r / 255, c.g / 255, c.b / 255, a)
    for _, r in ipairs(bars) do g.rectangle("fill", r[1], r[2], r[3], r[4]) end
    if c.style == "circle" then g.setLineWidth(th); g.circle("line", cx, cy, math.max(2, gap + len / 2)) end
end

-- родные объекты прицела: прячем, пока виден свой; иначе — как в наборе hud_lab
local native_cross_hidden = nil
local function apply_native_cross()
    if type(hud) ~= "table" or not hud.hide_object or preview then return end
    local want = enabled and cross.show ~= "off"
    if want == native_cross_hidden then return end
    native_cross_hidden = want
    local keep = {}
    for _, id in ipairs(hidden_set()) do keep[id] = true end
    for _, id in ipairs(XH.objects) do hud.hide_object(id, want or (enabled and keep[id]) or false) end
end

local function crosshair_visible()
    if cross.show == "off" then return false end
    -- в технике прицел не нужен; оставляем только у вооружённой (пулемёт, ракеты)
    if in_vehicle and not (veh and veh.weapons and #veh.weapons > 0) then return false end
    if preview then return true end
    if cross.show == "always" then return true end
    local m = type(hud) == "table" and hud.mask and read(hud.mask, 0) or 0
    return m & XH.bit ~= 0
end

-- ---- меню
local XM = nil                       -- открытое меню: { sel, drag, edit, hover, bg, msg, msg_t }
local XM_BG = { "Пустыня", "Ночь", "Снег", "Джунгли" }
local CYCLES = {
    show = { { "weapon", "С оружием в руках" }, { "always", "Всегда" }, { "off", "Выключен" } },
    style = { { "static", "Классический (статический)" }, { "dynamic", "Классический (динамический)" },
              { "circle", "Круг" }, { "dot", "Только точка" } },
}
local XROWS = {
    { key = "show", label = "Показывать прицел", kind = "cycle" },
    { key = "style", label = "Стиль прицела", kind = "cycle" },
    { key = "t", label = "Т-образный", kind = "bool" },
    { key = "dot", label = "Точка в центре", kind = "bool" },
    { key = "length", label = "Длина", kind = "num", min = 0, max = 10, step = 0.1 },
    { key = "thick", label = "Толщина", kind = "num", min = 0, max = 6, step = 0.1 },
    { key = "gap", label = "Зазор", kind = "num", min = -5, max = 5, step = 0.1 },
    { key = "outline_t", label = "Обводка", kind = "num", min = 0, max = 3, step = 0.5, check = "outline" },
    { key = "r", label = "Красный", kind = "num", min = 0, max = 255, step = 1, color = { 1, 0.3, 0.3 } },
    { key = "g", label = "Зелёный", kind = "num", min = 0, max = 255, step = 1, color = { 0.3, 1, 0.3 } },
    { key = "b", label = "Синий", kind = "num", min = 0, max = 255, step = 1, color = { 0.35, 0.55, 1 } },
    { key = "alpha", label = "Прозрачность", kind = "num", min = 0, max = 255, step = 1, check = "use_alpha" },
}
local XM_BUTTONS = { { "copy", "Скопировать код" }, { "paste", "Вставить код" }, { "undo", "Отменить изменения" },
                     { "reset", "Сброс" } }

local function fmt_num(row, v)
    if row.step >= 1 then return tostring(math.floor(v + 0.5)) end
    return ("%.1f"):format(v)
end
local function set_num(row, v)
    v = math.max(row.min, math.min(row.max, v))
    v = math.floor(v / row.step + 0.5) * row.step
    if row.step < 1 then v = math.floor(v * 10 + 0.5) / 10 end
    cross[row.key] = v
end
local function cycle(row, dir)
    local list = CYCLES[row.key]
    local i = 1
    for k, e in ipairs(list) do if e[1] == cross[row.key] then i = k end end
    cross[row.key] = list[(i - 1 + dir) % #list + 1][1]
end
local function cycle_label(row)
    for _, e in ipairs(CYCLES[row.key]) do if e[1] == cross[row.key] then return e[2] end end
    return tostring(cross[row.key])
end

local function xm_layout(W, H)
    local s = H / 1080
    local L = { s = s }
    L.w = math.min(W - 40 * s, 980 * s)
    L.x = (W - L.w) / 2
    L.y = math.max(10 * s, (H - 940 * s) / 2)
    L.pv = { x = L.x + 40 * s, y = L.y + 96 * s, w = L.w - 80 * s, h = 230 * s }
    L.rows_y = L.pv.y + L.pv.h + 26 * s
    L.rh = 46 * s
    L.lx = L.pv.x
    L.cx = L.pv.x + L.pv.w                 -- правый край элементов
    L.track_w, L.box_w = 280 * s, 86 * s
    return L
end
local function xm_row_rect(L, i) return L.lx, L.rows_y + (i - 1) * L.rh, L.cx - L.lx, L.rh end
local function xm_button_rects(L)
    local out = {}
    local f = font("bold", 15 * L.s)
    local x = L.pv.x + L.pv.w - 8 * L.s
    for i = #XM_BUTTONS, 1, -1 do
        local w = f:getWidth(XM_BUTTONS[i][2]) + 20 * L.s
        x = x - w
        out[i] = { id = XM_BUTTONS[i][1], x = x, y = L.pv.y + L.pv.h - 38 * L.s, w = w, h = 30 * L.s }
        x = x - 6 * L.s
    end
    return out
end
local function inside(px, py, x, y, w, h) return px >= x and px < x + w and py >= y and py < y + h end

local function xm_msg(text) if XM then XM.msg, XM.msg_t = text, love.timer.getTime() end end
local function crosshair_menu_open()
    if XM then return end
    cross_copy(cross, cross_saved)
    XM = { sel = 1, bg = 1 }
    bp.modal = "gta_hud"
    if ui and ui.capture and not preview then ui.capture(true) end
end
local function crosshair_menu_close()
    if not XM then return end
    XM = nil
    cross_save()
    native_cross_hidden = nil; apply_native_cross()
    if ui and ui.capture and not preview then ui.capture(false) end
    if bp.modal == "gta_hud" then bp.modal = nil end
end

local function xm_button(id)
    if id == "copy" then
        if love.system and love.system.setClipboardText then love.system.setClipboardText(cross_code()) end
        xm_msg("Код скопирован: " .. cross_code())
    elseif id == "paste" then
        local t = love.system and love.system.getClipboardText and love.system.getClipboardText() or ""
        if cross_from_code(t) then xm_msg("Прицел загружен из кода") else xm_msg("В буфере обмена нет кода прицела (BPX1;…)") end
    elseif id == "undo" then cross_copy(cross_saved, cross); xm_msg("Изменения отменены")
    elseif id == "reset" then cross_copy(CROSS_DEFAULT, cross); xm_msg("Настройки по умолчанию")
    end
end

-- слайдер: значение по x мыши
local function slider_set(L, row, mx)
    local tx = L.cx - L.box_w - 16 * L.s - L.track_w
    set_num(row, row.min + (row.max - row.min) * math.max(0, math.min(1, (mx - tx) / L.track_w)))
end

local function xm_hit(L, mx, my)
    for _, b in ipairs(xm_button_rects(L)) do if inside(mx, my, b.x, b.y, b.w, b.h) then return "button", b.id end end
    local s = L.s
    if inside(mx, my, L.pv.x, L.pv.y, 44 * s, L.pv.h - 44 * s) then return "bg", -1 end
    if inside(mx, my, L.pv.x + L.pv.w - 44 * s, L.pv.y, 44 * s, L.pv.h - 44 * s) then return "bg", 1 end
    for i, row in ipairs(XROWS) do
        local x, y, w, h = xm_row_rect(L, i)
        if inside(mx, my, x, y, w, h) then
            if row.kind == "num" then
                local bx = L.cx - L.box_w
                if mx >= bx then return "box", i end
                local tx = L.cx - L.box_w - 16 * s - L.track_w
                if mx >= tx - 6 * s then return "track", i end
                if row.check and mx >= tx - 50 * s then return "check", i end
            end
            return "row", i
        end
    end
end

local function xm_activate(row, dir)
    if row.kind == "cycle" then cycle(row, dir or 1)
    elseif row.kind == "bool" then cross[row.key] = not cross[row.key]
    elseif row.kind == "num" then set_num(row, cross[row.key] + (dir or 1) * row.step) end
end

local function xm_commit_edit()
    if not XM or not XM.edit then return end
    local row = XROWS[XM.edit.i]
    local v = tonumber((XM.edit.text:gsub(",", ".")))
    if v then set_num(row, v) end
    XM.edit = nil
end

local function crosshair_menu_mouse(x, y, button)
    local W, H = g.getDimensions()
    local L = xm_layout(W, H)
    local what, v = xm_hit(L, x, y)
    if XM.edit and what ~= "box" then xm_commit_edit() end
    if what == "button" and button == 1 then xm_button(v)
    elseif what == "bg" then XM.bg = (XM.bg - 1 + v) % #XM_BG + 1
    elseif what == "box" then XM.sel = v; XM.edit = { i = v, text = "" }
    elseif what == "track" then XM.sel = v; XM.drag = v; slider_set(L, XROWS[v], x)
    elseif what == "check" then XM.sel = v; local k = XROWS[v].check; cross[k] = not cross[k]
    elseif what == "row" then XM.sel = v; xm_activate(XROWS[v], button == 2 and -1 or 1)
    end
end

local function crosshair_menu_key(key)
    if XM.edit then
        if key == "return" or key == "kpenter" then xm_commit_edit()
        elseif key == "escape" then XM.edit = nil
        elseif key == "backspace" then XM.edit.text = XM.edit.text:sub(1, -2) end
        return
    end
    local row = XROWS[XM.sel]
    local big = love.keyboard.isDown("lshift") or love.keyboard.isDown("rshift")
    if key == "escape" or key == "=" then crosshair_menu_close()
    elseif key == "up" then XM.sel = (XM.sel - 2) % #XROWS + 1
    elseif key == "down" then XM.sel = XM.sel % #XROWS + 1
    elseif key == "left" or key == "right" then
        local d = key == "left" and -1 or 1
        if row.kind == "num" then set_num(row, cross[row.key] + d * row.step * (big and 10 or 1)) else xm_activate(row, d) end
    elseif key == "return" or key == "space" then
        if row.kind == "num" and row.check then cross[row.check] = not cross[row.check]
        elseif row.kind ~= "num" then xm_activate(row, 1) end
    elseif key == "tab" then XM.bg = XM.bg % #XM_BG + 1
    end
end

-- фон предпросмотра: условная сцена (стена, небо, пол) в нескольких вариантах освещения
local function preview_scene(x, y, w, h, s, kind)
    local sky, wall, floor, line = { 0.55, 0.7, 0.85 }, { 0.78, 0.66, 0.47 }, { 0.6, 0.5, 0.36 }, { 0.62, 0.5, 0.33 }
    if kind == 2 then sky, wall, floor, line = { 0.04, 0.05, 0.1 }, { 0.16, 0.15, 0.18 }, { 0.1, 0.1, 0.12 }, { 0.12, 0.11, 0.14 }
    elseif kind == 3 then sky, wall, floor, line = { 0.85, 0.9, 0.95 }, { 0.93, 0.94, 0.96 }, { 0.82, 0.85, 0.9 }, { 0.8, 0.82, 0.86 }
    elseif kind == 4 then sky, wall, floor, line = { 0.45, 0.6, 0.45 }, { 0.2, 0.38, 0.18 }, { 0.32, 0.26, 0.16 }, { 0.15, 0.3, 0.13 } end
    g.setScissor(math.floor(x), math.floor(y), math.ceil(w), math.ceil(h))
    g.setColor(sky[1], sky[2], sky[3], 1); g.rectangle("fill", x, y, w, h)
    local wy, fy = y + h * 0.18, y + h * 0.78
    g.setColor(wall[1], wall[2], wall[3], 1); g.rectangle("fill", x, wy, w, fy - wy)
    g.setColor(line[1], line[2], line[3], 1)
    local bh = 26 * s
    for row = 0, math.floor((fy - wy) / bh) do
        local yy = wy + row * bh
        g.rectangle("fill", x, yy, w, 2 * s)
        local off = (row % 2) * 40 * s
        for xx = x - off, x + w, 80 * s do g.rectangle("fill", xx, yy, 2 * s, bh) end
    end
    g.setColor(floor[1], floor[2], floor[3], 1); g.rectangle("fill", x, fy, w, y + h - fy)
    g.setColor(line[1] * 0.8, line[2] * 0.8, line[3] * 0.8, 1); g.rectangle("fill", x + w * 0.62, wy + 30 * s, 70 * s, fy - wy - 30 * s)
    g.setScissor()
end

local function draw_crosshair_menu(W, H)
    local L = xm_layout(W, H)
    local s = L.s
    local mx, my = love.mouse.getPosition()
    if XM.drag then
        if love.mouse.isDown(1) then slider_set(L, XROWS[XM.drag], mx) else XM.drag = nil end
    end
    g.setColor(0, 0, 0, 0.55); g.rectangle("fill", 0, 0, W, H)
    local ph = L.rows_y + #XROWS * L.rh + 56 * s - L.y
    g.setColor(0.07, 0.08, 0.1, 0.94); g.rectangle("fill", L.x, L.y, L.w, ph, 6 * s, 6 * s)
    g.setColor(ACCENT[1], ACCENT[2], ACCENT[3], 1); g.rectangle("fill", L.x, L.y, L.w, 4 * s)
    g.setFont(font("bold", 30 * s)); g.setColor(1, 1, 1, 1)
    g.print("НАСТРОЙКИ ПРИЦЕЛА", L.x + 40 * s, L.y + 28 * s)
    g.setFont(font("bold", 15 * s)); g.setColor(1, 1, 1, 0.5)
    g.printf("= или Esc — закрыть.  Стрелки — строка и значение (с Shift — шаг больше)", L.x, L.y + 40 * s, L.w - 40 * s, "right")
    -- предпросмотр
    local pv = L.pv
    preview_scene(pv.x, pv.y, pv.w, pv.h, s, XM.bg)
    draw_crosshair(pv.x + pv.w / 2, pv.y + pv.h * 0.45, s, cross, weapon_spread())
    g.setLineWidth(1); g.setColor(1, 1, 1, 0.15); g.rectangle("line", pv.x, pv.y, pv.w, pv.h)
    local function chevron(cx, cy, dir)
        g.setColor(1, 1, 1, 0.9); g.setLineWidth(3 * s)
        g.line(cx - dir * 6 * s, cy - 12 * s, cx + dir * 6 * s, cy, cx - dir * 6 * s, cy + 12 * s)
    end
    chevron(pv.x + 22 * s, pv.y + pv.h * 0.4, -1)
    chevron(pv.x + pv.w - 22 * s, pv.y + pv.h * 0.4, 1)
    g.setFont(font("bold", 14 * s)); g.setColor(0, 0, 0, 0.6)
    g.rectangle("fill", pv.x + 8 * s, pv.y + 8 * s, font("bold", 14 * s):getWidth("Фон: " .. XM_BG[XM.bg]) + 16 * s, 24 * s)
    g.setColor(1, 1, 1, 0.9); g.print("Фон: " .. XM_BG[XM.bg], pv.x + 16 * s, pv.y + 11 * s)
    for _, b in ipairs(xm_button_rects(L)) do
        local hot = inside(mx, my, b.x, b.y, b.w, b.h)
        g.setColor(0, 0, 0, hot and 0.85 or 0.6); g.rectangle("fill", b.x, b.y, b.w, b.h)
        g.setColor(1, 1, 1, hot and 1 or 0.85); g.setFont(font("bold", 15 * s))
        for _, e in ipairs(XM_BUTTONS) do if e[1] == b.id then g.printf(e[2], b.x, b.y + 6 * s, b.w, "center") end end
    end
    -- строки
    local flab, fval = font("bold", 18 * s), font("bold", 17 * s)
    for i, row in ipairs(XROWS) do
        local x, y, w, h = xm_row_rect(L, i)
        local sel = XM.sel == i
        local hot = inside(mx, my, x, y, w, h)
        if sel or hot then g.setColor(1, 1, 1, sel and 0.08 or 0.04); g.rectangle("fill", x - 10 * s, y, w + 20 * s, h) end
        if sel then g.setColor(ACCENT[1], ACCENT[2], ACCENT[3], 1); g.rectangle("fill", x - 10 * s, y, 3 * s, h) end
        g.setColor(1, 1, 1, 0.12); g.rectangle("fill", x, y + h - 1, w, 1)
        g.setFont(flab); g.setColor(1, 1, 1, 0.78)
        g.print(row.label, x, y + (h - flab:getHeight()) / 2)
        local cy = y + h / 2
        if row.kind == "cycle" then
            g.setFont(fval); g.setColor(1, 1, 1, 1)
            local t = bp.inventory.upper(cycle_label(row))
            g.printf(t, x, cy - fval:getHeight() / 2, w - 34 * s, "right")
            g.setLineWidth(2.5 * s)
            g.line(L.cx - 22 * s, cy - 4 * s, L.cx - 15 * s, cy + 3 * s, L.cx - 8 * s, cy - 4 * s)
        elseif row.kind == "bool" then
            g.setFont(fval); g.setColor(1, 1, 1, 1)
            g.printf(cross[row.key] and "ДА" or "НЕТ", x, cy - fval:getHeight() / 2, w - 34 * s, "right")
            g.setLineWidth(2.5 * s)
            g.line(L.cx - 22 * s, cy - 4 * s, L.cx - 15 * s, cy + 3 * s, L.cx - 8 * s, cy - 4 * s)
        else
            local bx = L.cx - L.box_w
            local tx = bx - 16 * s - L.track_w
            local active = not row.check or cross[row.check]
            if row.check then
                local cx0 = tx - 42 * s
                g.setLineWidth(2 * s); g.setColor(1, 1, 1, 0.85)
                g.rectangle("line", cx0, cy - 11 * s, 22 * s, 22 * s, 3 * s, 3 * s)
                if cross[row.check] then
                    g.setColor(1, 1, 1, 1); g.setLineWidth(3 * s)
                    g.line(cx0 + 5 * s, cy, cx0 + 10 * s, cy + 5 * s, cx0 + 18 * s, cy - 6 * s)
                end
            end
            local k = (cross[row.key] - row.min) / (row.max - row.min)
            local c = row.color or { 1, 1, 1 }
            g.setColor(1, 1, 1, 0.18); g.rectangle("fill", tx, cy - 3 * s, L.track_w, 6 * s, 3 * s, 3 * s)
            g.setColor(c[1], c[2], c[3], active and 0.8 or 0.3); g.rectangle("fill", tx, cy - 3 * s, L.track_w * k, 6 * s, 3 * s, 3 * s)
            g.setColor(0.9, 0.9, 0.92, active and 1 or 0.5)
            g.rectangle("fill", tx + L.track_w * k - 7 * s, cy - 8 * s, 14 * s, 16 * s, 3 * s, 3 * s)
            local editing = XM.edit and XM.edit.i == i
            g.setColor(0, 0, 0, 0.5); g.rectangle("fill", bx, cy - 17 * s, L.box_w, 34 * s, 3 * s, 3 * s)
            g.setLineWidth(1.5 * s); g.setColor(1, 1, 1, editing and 0.9 or 0.3)
            g.rectangle("line", bx, cy - 17 * s, L.box_w, 34 * s, 3 * s, 3 * s)
            g.setFont(fval); g.setColor(1, 1, 1, active and 1 or 0.5)
            local txt = editing and (XM.edit.text .. (math.floor(love.timer.getTime() * 2) % 2 == 0 and "|" or "")) or fmt_num(row, cross[row.key])
            g.print(txt, bx + 12 * s, cy - fval:getHeight() / 2)
        end
    end
    if XM.msg and love.timer.getTime() - XM.msg_t < 4 then
        g.setFont(font("bold", 16 * s)); g.setColor(ACCENT[1], ACCENT[2], ACCENT[3], 1)
        g.printf(XM.msg, L.x + 40 * s, L.rows_y + #XROWS * L.rh + 14 * s, L.w - 80 * s, "left")
    end
end

-- ---------------------------------------------------------------- операции над машиной (смотрим на неё)
-- Игра выводит их в панель слотов (как «кто идёт?»): bp.vehicle.ops() — те же слоты; клавиши F1… обрабатывает игра.
local OPS_ICON_IDS = { 2970, 2971, 2972, 2973, 2974, 2975, 2976, 2977 }
local OPS_TEXT = { wheel = "Поставить колесо", trunk = "Открыть багажник", push = "Толкнуть машину",
                   drive = "Сесть за руль", fuel = "Заправить из канистры" }
local ops, ops_icons, ops_layout = nil, {}, nil
local DEMO_OPS = { list = { { key = "f1", kind = "drive", sid = 0 }, { key = "f2", kind = "wheel", sid = 0 },
                            { key = "f3", kind = "fuel", sid = 0 }, { key = "f4", kind = "trunk", sid = 0 } } }
local function update_ops()
    if preview then return end
    ops = not in_vehicle and read(bp.vehicle.ops, nil) or nil
    if ops and ops.car then ops.name = read(function() return bp.vehicle.name(ops.car) end, nil) end
end
local function update_ops_icons()
    if type(hud) ~= "table" or not hud.add_model or preview then return end
    local want = {}
    if ops and ops_layout then
        for i, o in ipairs(ops.list) do
            local pos = ops_layout[i]
            if pos and o.sid > 0 and OPS_ICON_IDS[i] then want[OPS_ICON_IDS[i]] = { sid = o.sid, x = pos.x, y = pos.y, sc = pos.sc } end
        end
    end
    for _, id in ipairs(OPS_ICON_IDS) do
        local w, cur = want[id], ops_icons[id]
        if not w then
            if cur then hud.remove_model(id); ops_icons[id] = nil end
        elseif not cur or cur.sid ~= w.sid or cur.x ~= w.x or cur.y ~= w.y then
            local model = read(function() return (select(2, hud.item_model(w.sid))) end, nil)
            if model and pcall(hud.add_model, id, model, w.x, w.y, w.sc) then ops_icons[id] = w
            elseif cur then hud.remove_model(id); ops_icons[id] = nil end
        end
    end
end
local function remove_ops_icons()
    for _, id in ipairs(OPS_ICON_IDS) do
        if ops_icons[id] and type(hud) == "table" and hud.remove_model then hud.remove_model(id) end
        ops_icons[id] = nil
    end
end
local function draw_ops(W, H, s, now)
    local o = preview and preview.ops and DEMO_OPS or ops
    if not o or fac.ch then ops_layout = nil; return end
    local w = 440 * s
    local x = W - w - 40 * s
    local rh = 58 * s
    local n = math.min(#o.list, #OPS_ICON_IDS)
    local h = 60 * s + n * rh + 10 * s
    local y = H - h - 60 * s
    gradient_band(x - 20 * s, y, w + 40 * s, h, 1)
    g.setColor(ACCENT[1], ACCENT[2], ACCENT[3], 1); g.rectangle("fill", x, y, 4 * s, h)
    g.setFont(font("bold", 15 * s))
    g.print("ТЕХНИКА", x + 18 * s, y + 12 * s)
    g.setFont(font("bold", 21 * s)); g.setColor(1, 1, 1, 1)
    g.print(bp.inventory.upper(o.name or "Машина"), x + 18 * s, y + 30 * s)
    local layout = {}
    local yy = y + 64 * s
    for i = 1, n do
        local it = o.list[i]
        local kw = key_cap(x + 18 * s, yy + 6 * s, s, (it.key or ("f" .. i)):upper(), 1)
        local ix, isz = x + 18 * s + kw + 10 * s, 46 * s
        g.setColor(1, 1, 1, 0.08); g.rectangle("fill", ix, yy, isz, isz, 4 * s, 4 * s)
        layout[i] = { x = ix + isz / 2, y = yy + isz / 2, sc = 0.58 * s }
        g.setFont(font("bold", 18 * s)); g.setColor(1, 1, 1, 1)
        g.print(OPS_TEXT[it.kind] or it.name or "", ix + isz + 12 * s, yy + 12 * s)
        yy = yy + rh
    end
    ops_layout = layout
end

-- ---------------------------------------------------------------- техника: спидометр, прочность, топливо, оружие
-- Данные — bp.vehicle (ядро): прочность, топливо, оружие техники (те же SID, что игра показывает в панели слотов),
-- патроны — счётчик игры (hud.ammo()). Значки руля и канистры — из атласа окон игры hud\hud3_g.tga, значки оружия —
-- модели игры (hud.add_model).
local VEH_ICON_IDS = { 2980, 2981, 2982, 2983, 2984, 2985, 2986, 2987 }
local VEH_MAX_SPEED = { car = 200, heli = 300, plane = 500, boat = 120, tank = 80, other = 200 }
local VEH_KIND_NAME = { car = "Машина", heli = "Вертолёт", plane = "Самолёт", boat = "Катер", tank = "Танк", other = "Техника" }
veh = nil                             -- { p, kind, name, speed, health, fuel, weapons, selected, alt, clip, rest }
local veh_icons, veh_layout = {}, nil
local hud3, quads3 = nil, {}
local function hud3_atlas()
    if hud3 == nil then
        local ok, img = pcall(g.newImage, "game:TEXTURES/HUD/hud3_g.tga")
        hud3 = ok and img or false
    end
    return hud3 or nil
end
local ATLAS_ICONS = { wheel = { 8, 398, 38, 32 }, can = { 86, 391, 32, 37 } }
local function atlas_icon(name, x, y, h, a)
    local img = hud3_atlas()
    local r = ATLAS_ICONS[name]
    if not img or not r then return false end
    quads3[name] = quads3[name] or g.newQuad(r[1], r[2], r[3], r[4], 512, 512)
    local k = h / r[4]
    g.setColor(1, 1, 1, a or 1)
    g.draw(img, quads3[name], x, y, 0, k, k)
    return true, r[3] * k
end

local DEMO_VEH = { kind = "heli", name = "Белл UH-1", speed = 47, health = 0.72, fuel = 0.38, alt = 64,
                   weapons = { { slot = 1, sid = 0, count = 1, name = "Пулемёт" }, { slot = 2, sid = 0, count = 1, name = "Ракеты" } },
                   selected = 1, clip = 180, rest = 900 }

local function update_vehicle(now)
    if preview then veh = DEMO_VEH; return end
    local p = read(bp.vehicle.current, nil)
    if not p then veh = nil; return end
    local v = veh and veh.p == p and veh or { p = p }
    local ok = pcall(function()
        v.kind = bp.vehicle.kind(p)
        v.name = v.name or bp.vehicle.name(p)
        -- стрелка плавно догоняет скорость (как у настоящего спидометра), без рывков от неровных кадров
        local target = bp.vehicle.speed(p, now) * 3.6
        local dt = math.min(0.1, now - (v.speed_t or now))
        v.speed_t = now
        v.speed = (v.speed or target) + (target - (v.speed or target)) * (1 - math.exp(-dt * 5))
        v.health = bp.vehicle.health(p)
        v.fuel = bp.vehicle.fuel(p)
        v.selected = bp.vehicle.selected(p)
        local _, y = ent.pos(p)
        v.alt = y / K.world_unit
        if not v.weapons_at or now - v.weapons_at > 1 then v.weapons, v.weapons_at = bp.vehicle.weapons(), now end
        if #v.weapons > 0 and type(hud) == "table" and hud.ammo then v.clip, v.rest = hud.ammo() else v.clip, v.rest = nil, nil end
    end)
    veh = ok and v or nil
end

-- значки оружия: модели игры, ставятся из потока игры
local function update_vehicle_icons()
    if type(hud) ~= "table" or not hud.add_model or preview then return end
    local want = {}
    if veh and veh_layout then
        for i, w in ipairs(veh.weapons or {}) do
            local pos = veh_layout[i]
            if pos and VEH_ICON_IDS[i] and w.sid > 0 then want[VEH_ICON_IDS[i]] = { sid = w.sid, x = pos.x, y = pos.y, sc = pos.sc } end
        end
    end
    for _, id in ipairs(VEH_ICON_IDS) do
        local w, cur = want[id], veh_icons[id]
        if not w then
            if cur then hud.remove_model(id); veh_icons[id] = nil end
        elseif not cur or cur.sid ~= w.sid or cur.x ~= w.x or cur.y ~= w.y then
            local model = read(function() return (select(2, hud.item_model(w.sid))) end, nil)
            if model and pcall(hud.add_model, id, model, w.x, w.y, w.sc) then veh_icons[id] = w
            elseif cur then hud.remove_model(id); veh_icons[id] = nil end
        end
    end
end
local function remove_vehicle_icons()
    for _, id in ipairs(VEH_ICON_IDS) do
        if veh_icons[id] and type(hud) == "table" and hud.remove_model then hud.remove_model(id) end
        veh_icons[id] = nil
    end
end

local function veh_bar(x, y, w, s, icon, label, v, color, a)
    local ok, iw = atlas_icon(icon, x, y - 2 * s, 30 * s, a)
    local tx = x + (ok and iw + 10 * s or 0)
    local bw = w - (tx - x)
    g.setFont(font("bold", 14 * s)); g.setColor(1, 1, 1, 0.75 * a)
    g.print(label, tx, y - 4 * s)
    g.printf(("%d%%"):format(math.floor(v * 100 + 0.5)), tx, y - 4 * s, bw, "right")
    local by = y + 16 * s
    g.setColor(0, 0, 0, 0.55 * a); g.rectangle("fill", tx, by, bw, 8 * s)
    local c = color
    if v < 0.25 and math.floor(love.timer.getTime() * 3) % 2 == 0 then c = { 1, 0.25, 0.2 } end
    g.setColor(c[1], c[2], c[3], 0.95 * a); g.rectangle("fill", tx, by, bw * v, 8 * s)
end

-- толстая дуга из четырёхугольников (линия толщиной в несколько пикселей дугой рвётся на штрихи)
local function thick_arc(cx, cy, r, w, a0, a1)
    local n = math.max(2, math.ceil(math.abs(a1 - a0) / math.rad(4)))
    local ri, ro = r - w / 2, r + w / 2
    for i = 0, n - 1 do
        local t0, t1 = a0 + (a1 - a0) * i / n, a0 + (a1 - a0) * (i + 1) / n
        local c0, s0, c1, s1 = math.cos(t0), math.sin(t0), math.cos(t1), math.sin(t1)
        g.polygon("fill", cx + c0 * ri, cy + s0 * ri, cx + c0 * ro, cy + s0 * ro, cx + c1 * ro, cy + s1 * ro, cx + c1 * ri, cy + s1 * ri)
    end
end

local function draw_vehicle(W, H, s, now)
    if not veh then veh_layout = nil; return end
    local v = veh
    local R = 118 * s
    local cx, cy = W - 60 * s - R, H - 50 * s - R
    local maxv = VEH_MAX_SPEED[v.kind] or 200
    -- круг спидометра
    g.setColor(0.03, 0.035, 0.04, 0.62); g.circle("fill", cx, cy, R + 8 * s)
    local a0, a1 = math.rad(135), math.rad(405)
    local k = math.max(0, math.min(1, v.speed / maxv))
    g.setColor(1, 1, 1, 0.12); thick_arc(cx, cy, R - 10 * s, 9 * s, a0, a1)
    g.setColor(ACCENT[1], ACCENT[2], ACCENT[3], 0.95)
    if k > 0.002 then thick_arc(cx, cy, R - 10 * s, 9 * s, a0, a0 + (a1 - a0) * k) end
    -- деления и цифры
    local step = maxv <= 120 and 10 or (maxv <= 300 and 20 or 50)
    g.setFont(font("bold", 13 * s))
    for sp = 0, maxv, step do
        local t = a0 + (a1 - a0) * sp / maxv
        local big = (sp / step) % 2 == 0
        local r1, r2 = R - 22 * s, R - (big and 34 or 28) * s
        g.setLineWidth(big and 2.5 * s or 1.5 * s)
        g.setColor(1, 1, 1, sp <= v.speed and 0.95 or 0.5)
        g.line(cx + math.cos(t) * r1, cy + math.sin(t) * r1, cx + math.cos(t) * r2, cy + math.sin(t) * r2)
        if big then
            local rt = R - 50 * s
            g.setColor(1, 1, 1, 0.7)
            g.printf(tostring(sp), cx + math.cos(t) * rt - 20 * s, cy + math.sin(t) * rt - 8 * s, 40 * s, "center")
        end
    end
    -- стрелка
    local t = a0 + (a1 - a0) * k
    local nx, ny, px, py = math.cos(t), math.sin(t), -math.sin(t), math.cos(t)
    local tip, hw = R - 24 * s, 3 * s
    g.setColor(1, 0.35, 0.25, 1)
    g.polygon("fill", cx + px * hw, cy + py * hw, cx + nx * tip, cy + ny * tip, cx - px * hw, cy - py * hw)
    g.setColor(0.1, 0.1, 0.12, 1); g.circle("fill", cx, cy, 7 * s)
    -- цифры скорости
    local fb = font("money", 50 * s)
    g.setFont(fb)
    outlined(tostring(math.floor(v.speed + 0.5)), cx - 80 * s, cy + 18 * s, 160 * s, "center", 1, 1, 1, 1, 2)
    g.setFont(font("bold", 14 * s)); g.setColor(1, 1, 1, 0.7)
    g.printf("КМ/Ч", cx - 50 * s, cy + 18 * s + fb:getHeight() * 0.9, 100 * s, "center")
    -- слева от круга: название, прочность, топливо, высота
    local bw = 230 * s
    local bx = cx - R - 26 * s - bw
    local y = cy - 60 * s
    g.setFont(font("bold", 18 * s)); g.setColor(1, 1, 1, 1)
    g.printf(bp.inventory.upper(v.name or VEH_KIND_NAME[v.kind] or ""), bx - 100 * s, y - 30 * s, bw + 100 * s, "right")
    veh_bar(bx, y, bw, s, "wheel", "Прочность", v.health or 0, { 0.45, 0.85, 0.4 }, 1)
    y = y + 44 * s
    if v.fuel then
        veh_bar(bx, y, bw, s, "can", "Топливо", v.fuel, { 0.95, 0.75, 0.25 }, 1)
        y = y + 44 * s
    end
    if v.kind == "heli" or v.kind == "plane" then
        g.setFont(font("bold", 14 * s)); g.setColor(1, 1, 1, 0.75)
        g.print("Высота", bx, y)
        g.setFont(font("money", 26 * s))
        outlined(("%d м"):format(math.floor((v.alt or 0) + 0.5)), bx, y - 6 * s, bw, "right", 1, 1, 1, 1, 2)
    end
    -- оружие: значки игры над кругом, выбранное — в рамке, патроны рядом
    local ws = v.weapons or {}
    local layout = {}
    if #ws > 0 then
        local box, gap = 58 * s, 8 * s
        local rx = W - 60 * s
        local wy = cy - R - 30 * s - box
        local n = math.min(#ws, #VEH_ICON_IDS)
        local x0 = rx - n * box - (n - 1) * gap
        for i = 1, n do
            local w = ws[i]
            local x = x0 + (i - 1) * (box + gap)
            local sel = (v.selected and w.slot == v.selected) or (n == 1)
            g.setColor(0.03, 0.035, 0.04, 0.62); g.rectangle("fill", x, wy, box, box, 4 * s, 4 * s)
            g.setLineWidth(sel and 2.5 * s or 1 * s)
            if sel then g.setColor(ACCENT[1], ACCENT[2], ACCENT[3], 1) else g.setColor(1, 1, 1, 0.25) end
            g.rectangle("line", x, wy, box, box, 4 * s, 4 * s)
            g.setFont(font("bold", 12 * s)); g.setColor(1, 1, 1, 0.8)
            g.print(tostring(w.slot), x + 4 * s, wy + 2 * s)
            layout[i] = { x = x + box / 2, y = wy + box / 2, sc = 0.62 * s }
            if preview then g.setColor(1, 1, 1, 0.3); g.rectangle("fill", x + 12 * s, wy + 24 * s, box - 24 * s, 10 * s, 2, 2) end
        end
        local cur = ws[1]
        for _, w in ipairs(ws) do if v.selected and w.slot == v.selected then cur = w end end
        g.setFont(font("bold", 15 * s)); g.setColor(1, 1, 1, 0.85)
        g.printf(cur.name or "", 0, wy - 24 * s, rx, "right")
        if v.clip then
            local fbb, fs = font("money", 30 * s), font("money", 24 * s)
            local tx = x0 - 12 * s
            g.setFont(fbb)
            local cw = fbb:getWidth(tostring(v.clip))
            outlined(tostring(v.clip), 0, wy + 12 * s, tx, "right", 1, 1, 1, 1, 2)
            if v.rest then
                g.setFont(fs)
                outlined(tostring(v.rest), 0, wy + 18 * s, tx - cw - 12 * s, "right", 0.75, 0.75, 0.75, 1, 2)
            end
        end
    end
    veh_layout = layout
end

-- ---------------------------------------------------------------- колесо оружия (как в GTA V)
local WH = (function()        -- свои локальные внутри (у главного куска Lua лимит 200 локальных)
-- Q зажать (пешком; в технике Q — «вверх» у игры) — колесо из 9 слотов панели быстрого доступа (те же, что 1–9),
-- значки — модели игры. Мышью — сектор, отпустить Q — взять в руки (bp.inventory.use), Esc / ПКМ — отмена.
-- 1–9 берёт оружие сама игра; колесо на секунду показывает, что выбрано.
local WHEEL_KEY = "q"
local WHEEL_IDS = { 2960, 2961, 2962, 2963, 2964, 2965, 2966, 2967, 2968, 2969 }
local WN = 10                              -- секторов: слоты 1–9 и «убрать оружие» (клавиша 0)
local WHEEL_PEEK = 1.2                     -- с, сколько видно колесо после 1–9
local wheel = nil                          -- { mode = "hold"|"peek", sel, t, belt, hand, cx, cy, mx, my }
local wheel_icons, wheel_layout = {}, nil
local DEMO_BELT = { [1] = { slot = 1, sid = 1, name = "Нож", count = 1 }, [2] = { slot = 2, sid = 2, name = "Пустынный Орёл", count = 1 },
                    [3] = { slot = 3, sid = 3, name = "АК-47", count = 1 }, [5] = { slot = 5, sid = 5, name = "Аптечка", count = 2 } }

local holster_sid
local function wheel_belt()
    local b = preview and DEMO_BELT or read(function() return bp.inventory.belt() end, {})
    if not preview and holster_sid == nil then holster_sid = read(bp.inventory.holster_icon, false) or false end
    b[10] = { slot = 10, sid = holster_sid or 0, name = "Убрать оружие", holster = true }
    return b
end
local function wheel_angle(slot) return -math.pi / 2 + (slot - 1) * (2 * math.pi / WN) end   -- слот 1 — сверху, по часовой

local function wheel_open(mode, sel)
    local W, H = g.getDimensions()
    local hand = not preview and read(P.weapon_sid, 0) or 2
    local belt = wheel_belt()
    if not sel then
        for slot, it in pairs(belt) do if it.sid == hand then sel = slot end end
    end
    wheel = { mode = mode, sel = sel, t = love.timer.getTime(), belt = belt, hand = hand }
    if mode == "hold" then
        if ui and ui.capture and not preview then ui.capture("mouse") end   -- клавиатура — игре: Сол идёт дальше
        pcall(love.mouse.setPosition, W / 2, H / 2)
        wheel.mx, wheel.my = W / 2, H / 2
    end
end
local function remove_wheel_icons()
    for _, id in ipairs(WHEEL_IDS) do
        if wheel_icons[id] and type(hud) == "table" and hud.remove_model then hud.remove_model(id) end
        wheel_icons[id] = nil
    end
end
local function wheel_close(take)
    if not wheel then return end
    local w = wheel
    wheel = nil
    if w.mode == "hold" and ui and ui.capture and not preview then ui.capture(false) end
    if take and w.sel and w.belt[w.sel] then
        local it = w.belt[w.sel]
        if preview then bp.message("В руки: " .. it.name)
        elseif it.holster then
            if w.hand ~= 0 then pcall(bp.inventory.holster) end
        elseif it.sid ~= w.hand then
            local ok, err = pcall(bp.inventory.use, it.sid)
            if not ok then log.warn("[gta_hud] колесо оружия: " .. tostring(err)) end
        end
    end
end

-- значки: модели игры в секторах (ставятся из потока игры)
local function update_wheel_icons()
    if type(hud) ~= "table" or not hud.add_model or preview then return end
    local want = {}
    if wheel and wheel_layout then
        for slot, pos in pairs(wheel_layout) do
            local it = wheel.belt[slot]
            if it and it.sid > 0 and WHEEL_IDS[slot] then want[WHEEL_IDS[slot]] = { sid = it.sid, x = pos.x, y = pos.y, sc = pos.sc } end
        end
    end
    for _, id in ipairs(WHEEL_IDS) do
        local w, cur = want[id], wheel_icons[id]
        if not w then
            if cur then hud.remove_model(id); wheel_icons[id] = nil end
        elseif not cur or cur.sid ~= w.sid or cur.x ~= w.x or cur.y ~= w.y then
            local model = read(function() return (select(2, hud.item_model(w.sid))) end, nil)
            if model and pcall(hud.add_model, id, model, w.x, w.y, w.sc) then wheel_icons[id] = w
            elseif cur then hud.remove_model(id); wheel_icons[id] = nil end
        end
    end
end

local function draw_wheel(W, H, s, now)
    if not wheel then wheel_layout = nil; return end
    if wheel.mode == "peek" and now - wheel.t > WHEEL_PEEK then wheel = nil; wheel_layout = nil; return end
    local a = wheel.mode == "peek" and math.min(1, (WHEEL_PEEK - (now - wheel.t)) / 0.3) or 1
    a = math.min(a, (now - wheel.t) / 0.08)
    local cx, cy = W / 2, H / 2
    local R1, R2 = 120 * s, 300 * s                     -- внутренний и внешний радиус кольца
    local step = 2 * math.pi / WN
    local layout = {}
    for slot = 1, WN do
        local mid = wheel_angle(slot)
        local a0, a1 = mid - step / 2 + 0.012, mid + step / 2 - 0.012
        local it = wheel.belt[slot]
        local sel = wheel.sel == slot
        -- сектор: четырёхугольники по дуге
        local n = 10
        if sel then g.setColor(ACCENT[1], ACCENT[2], ACCENT[3], 0.55 * a) else g.setColor(0.03, 0.035, 0.04, (it and 0.72 or 0.45) * a) end
        for k = 0, n - 1 do
            local t0, t1 = a0 + (a1 - a0) * k / n, a0 + (a1 - a0) * (k + 1) / n
            g.polygon("fill", cx + math.cos(t0) * R1, cy + math.sin(t0) * R1, cx + math.cos(t0) * R2, cy + math.sin(t0) * R2,
                cx + math.cos(t1) * R2, cy + math.sin(t1) * R2, cx + math.cos(t1) * R1, cy + math.sin(t1) * R1)
        end
        local rm = (R1 + R2) / 2
        local ix, iy = cx + math.cos(mid) * rm, cy + math.sin(mid) * rm
        layout[slot] = { x = ix, y = iy - 6 * s, sc = (sel and 1.0 or 0.85) * s }
        g.setFont(font("bold", 15 * s))
        g.setColor(1, 1, 1, (it and 0.9 or 0.35) * a)
        local nx, ny = cx + math.cos(mid) * (R2 - 22 * s), cy + math.sin(mid) * (R2 - 22 * s)
        g.printf(tostring(slot % 10), nx - 12 * s, ny - 9 * s, 24 * s, "center")
        if preview and it and not it.holster then g.setColor(1, 1, 1, 0.3 * a); g.rectangle("fill", ix - 26 * s, iy - 14 * s, 52 * s, 18 * s, 3, 3) end
        if it and it.holster and it.sid == 0 then                 -- значка игры нет: перечёркнутый круг
            g.setLineWidth(3 * s); g.setColor(1, 0.3, 0.25, 0.9 * a)
            g.circle("line", ix, iy - 4 * s, 16 * s); g.line(ix - 11 * s, iy - 15 * s, ix + 11 * s, iy + 7 * s)
        end
        if it and it.count and it.count > 1 then
            g.setFont(font("bold", 14 * s)); g.setColor(1, 1, 1, 0.85 * a)
            g.printf("x" .. it.count, ix - 40 * s, iy + 22 * s, 80 * s, "center")
        end
    end
    -- середина: что выбрано
    g.setColor(0.03, 0.035, 0.04, 0.8 * a); g.circle("fill", cx, cy, R1 - 8 * s)
    local it = wheel.sel and wheel.belt[wheel.sel]
    g.setFont(font("bold", 20 * s)); g.setColor(1, 1, 1, a)
    g.printf(it and bp.inventory.upper(it.name or "") or "ПУСТО", cx - (R1 - 16 * s), cy - 22 * s, (R1 - 16 * s) * 2, "center")
    if it and (it.sid == wheel.hand or (it.holster and wheel.hand == 0)) then
        g.setFont(font("bold", 14 * s)); g.setColor(ACCENT[1], ACCENT[2], ACCENT[3], a)
        g.printf("В РУКАХ", cx - 80 * s, cy + 8 * s, 160 * s, "center")
    elseif wheel.mode == "hold" then
        g.setFont(font("bold", 13 * s)); g.setColor(1, 1, 1, 0.6 * a)
        g.printf("Отпустите Q — взять", cx - 90 * s, cy + 10 * s, 180 * s, "center")
    end
    wheel_layout = layout
end

-- выбор сектора мышью: направление от середины экрана
local function wheel_mouse(x, y)
    if not wheel or wheel.mode ~= "hold" then return end
    local W, H = g.getDimensions()
    local dx, dy = x - W / 2, y - H / 2
    if dx * dx + dy * dy < (40 * H / 1080) ^ 2 then return end
    local ang = math.atan(dy, dx) + math.pi / 2                -- 0 — вверх, по часовой
    local slot = math.floor((ang % (2 * math.pi)) / (2 * math.pi / WN) + 0.5) % WN + 1
    wheel.sel = slot
end

return {
    key = WHEEL_KEY, open = wheel_open, close = wheel_close, mouse = wheel_mouse, draw = draw_wheel,
    update_icons = update_wheel_icons, remove_icons = remove_wheel_icons,
    holding = function() return wheel ~= nil and wheel.mode == "hold" end,
    visible = function() return wheel ~= nil end,
    select = function(n) if wheel then wheel.sel = n end end,
}
end)()

-- ---------------------------------------------------------------- кадр
function love.load()
    load_saved()
    cross_load()
    apply()
end

events.on("game_start", function() apply() end)

function love.update(dt)
    apply_native_cross()
    if not enabled then return end
    local now = love.timer.getTime()
    dlg_update(select(2, g.getDimensions()) / 1080)
    local _, _, money = stats()
    -- деньги сравниваем только в игре: при загрузке сохранения они «растут» с 0, в меню и обмене — после закрытия
    if not preview and (not player.ptr() or (ui.gameplay and not ui.gameplay())) then
        if not player.ptr() then money_shown = nil end
    elseif money_shown == nil then money_shown = money
    elseif money ~= money_shown then
        local d = money - money_shown
        if now - money_delta_t < 4 then money_delta = money_delta + d else money_delta = d end
        money_delta_t, money_seen_t, money_shown = now, now, money
    end
    if preview then return end
    if bp.modal then hide_icon(); remove_challenge_icons(); remove_vehicle_icons(); remove_ops_icons(); WH.close(false); WH.remove_icons(); return end   -- окно мода во весь экран
    local pl = player.ptr()
    if false and pl and now - blips_at > 0.2 and radar_mode ~= "off" then   -- метки прохожих не показываем
        blips_at = now
        local ok, r = pcall(scan_blips, pl)
        if ok then blips = r end
    end
    update_vehicle(now)
    in_vehicle = veh ~= nil
    update_ops()
    if pl then update_weapon() end
    update_factions(now)
    hide_slot_panel(fac.ch ~= nil or ops ~= nil)
    if ui.gameplay and not ui.gameplay() then remove_challenge_icons(); remove_vehicle_icons(); remove_ops_icons(); WH.remove_icons()
    else update_challenge_icons(); update_card_faces(); update_vehicle_icons(); update_ops_icons(); WH.update_icons() end
end

function love.keypressed(key)
    if XM then crosshair_menu_key(key); return end
    if WH.holding() then                                      -- колесо открыто: 1–9 — сектор, Esc — отмена
        if key == "escape" then WH.close(false)
        elseif key:match("^%d$") then WH.select(key == "0" and 10 or tonumber(key)) end
        return
    end
    local on_foot = enabled and not bp.modal and not in_vehicle and not dlg_active() and (preview or not ui.gameplay or ui.gameplay())
    if key == WH.key and on_foot then WH.open("hold"); return end
    if on_foot and key:match("^%d$") then WH.open("peek", key == "0" and 10 or tonumber(key)) end   -- оружие берёт игра
    if enabled and dlg_keypressed(key) then return end
    if key == "=" and enabled and not bp.modal and not dlg_active() and (preview or not ui.gameplay or ui.gameplay()) then
        crosshair_menu_open()
        return
    end
    if key == "f10" then
        enabled = not enabled
        if not enabled then dlg_reset(); remove_challenge_icons(); remove_vehicle_icons(); remove_ops_icons(); hide_slot_panel(false) end
        apply(); save()
        native_cross_hidden = nil; apply_native_cross()
        bp.message(enabled and "HUD GTA включён" or "HUD GTA выключен — родной HUD")
    elseif not enabled or bp.modal then return
    elseif key == "f9" then
        radar_mode = ({ game = "radar", radar = "off", off = "game" })[radar_mode]
        if radar_mode == "game" and not game_minimap_ok() and not preview then radar_mode = "radar" end
        apply(); save()
        bp.message(({ game = "Радар: карта игры", radar = "Радар: без карты", off = "Радар выключен" })[radar_mode])
    elseif key == "tab" then
        big_radar = not big_radar
    end
end

function love.keyreleased(key)
    if key == WH.key and WH.holding() then WH.close(true) end
end
function love.mousemoved(x, y) WH.mouse(x, y) end
function love.mousepressed(x, y, button)
    if XM then crosshair_menu_mouse(x, y, button); return end
    if WH.holding() then WH.close(button == 1); return end
    dlg_mousepressed(x, y, button)
end
function love.textinput(t)
    if XM and XM.edit and t:match("^[%d%.,%-]$") and #XM.edit.text < 8 then XM.edit.text = XM.edit.text .. t end
end
function love.wheelmoved(_, dy)
    if not XM then return end
    local L = xm_layout(g.getDimensions())
    local mx, my = love.mouse.getPosition()
    local what, i = xm_hit(L, mx, my)
    if (what == "track" or what == "box" or what == "row" or what == "check") and XROWS[i].kind == "num" then
        local row = XROWS[i]
        set_num(row, cross[row.key] + (dy > 0 and 1 or -1) * row.step)
    end
end

function love.draw()
    if XM then draw_crosshair_menu(g.getDimensions()); return end
    if not enabled or bp.modal then return end
    local W, H = g.getDimensions()
    local s = H / 1080
    local now = love.timer.getTime()
    if dlg_active() then draw_dialog(W, H, s, now); return end       -- в разговоре — только диалог
    if not preview and ui.gameplay and not ui.gameplay() then return end   -- меню, окна игры — HUD не рисуем
    local pl = not preview and player.ptr() or nil
    if not pl and not preview then return end
    local hp, armor, money = stats()
    draw_radar(W, H, s, now, pl, hp, armor)
    draw_top_right(W, H, s, now, money)
    draw_messages(s, now)
    draw_factions(W, H, s, now)
    draw_vehicle(W, H, s, now)
    draw_ops(W, H, s, now)
    draw_challenge(W, H, s, now)                -- поверх всего: на вопрос надо успеть ответить
    WH.draw(W, H, s, now)
    if crosshair_visible() and not WH.visible() then draw_crosshair(W / 2, H / 2, s, cross, cross.style == "dynamic" and weapon_spread() or 0) end
    if cross.show ~= "off" and not in_vehicle and not WH.visible() then
        -- подпись игры под прицелом: на кого наведён (фракция красным/зелёным, «Такси»…) — родной объект спрятан
        local lab = preview and { text = "Бандиты", r = 1, g = 0, b = 0 } or read(P.aim_label, nil)
        if lab then
            g.setFont(font("bold", 17 * s))
            outlined(lab.text, 0, H / 2 + 24 * s, W, "center", lab.r, lab.g, lab.b, 1, 1.5)
        end
    end
end

function love.quit()
    if XM then crosshair_menu_close() end
    dlg_reset()
    remove_challenge_icons()
    remove_vehicle_icons()
    remove_ops_icons()
    WH.close(false); WH.remove_icons()
    hide_slot_panel(false)
    if type(hud) == "table" and hud.set_faction_signal then pcall(hud.set_faction_signal, true) end
    if type(hud) == "table" and hud.remove_model then hud.remove_model(ICON_ID) end
    if type(hud) == "table" and hud.set_compass then
        hud.set_compass(true); hud.set_minimap(true); hud.capture_minimap(false); hud.minimap_mode(nil)
        pcall(bp.minimap.hide_game_arrow, false)
    end
end

love.draw_in_menus = true      -- диалог идёт при «оконных» битах маски; остальной HUD сам проверяет ui.gameplay()

-- песочница: деньги с «+₱12», две звезды, радар с метками и подсказка; F11 — пример диалога
local function preview_dialog(stage)
    if stage == 1 then
        events.emit("dialog_line", "Здравствуйте, молодой человек. Рад приветствовать вас в моей скромной редакции.", 2)
    elseif stage == 2 then
        dlg.line = nil
        events.emit("dialog_choices", { "Добрый день.", "Я Сол Майерс. Я ищу свою дочь и готов заплатить за информацию о её местонахождении любые деньги.", "Мне пора." }, 1, true)
        dlg.captured = true
    end
end
function love.preview()
    enabled = true
    preview = { money = 99247 }
    radar_mode = "radar"
    money_shown = nil
    love.update(0)
    preview.money = 99259
    love.update(0)
    events.emit("tutorial", 1, "В правом верхнем углу экрана находится компас. Красный целеуказатель показывает направление и дальность до точки выполнения активной миссии. Для смены активной миссии нажмите клавишу O.")
    table.insert(msgs, 1, { text = "Нажмите F9, чтобы переключить радар: карта игры, без карты или выключен.", t = love.timer.getTime() })
    preview.dialog = 0
    preview.challenge = true
    local t = love.timer.getTime()
    DEMO_CH.t = t - 1
    fac.alert, fac.alert_t = { side = 4, level = 2 }, t + 1000
    fac.changes = { [2] = { sign = 1, t = t + 1000 }, [7] = { sign = -1, t = t + 999 } }
end
events.on("keypressed", function(key)
    if preview and key == "f12" then if XM then crosshair_menu_close() else crosshair_menu_open() end end
    if preview and key == "f11" then preview.dialog = (preview.dialog % 2) + 1; preview_dialog(preview.dialog) end
end)

log.info("[gta_hud] загружен: F9 — радар, Tab — большой радар, F10 — вкл/выкл")
