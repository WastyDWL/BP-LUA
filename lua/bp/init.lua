-- Библиотека bp: типизированный доступ к функциям game.dll и vital.dll.
--
--   bp.game.hpAddExperience(0, 10.0)               -- свободная функция
--   bp.game.sideGetEnemyCount__i(1)                -- перегрузка: суффикс = коды параметров
--   bp.game.t_player.SelectWeapon(self, 2)         -- метод класса (thiscall), первым аргументом объект
--   bp.game.data.bGameNoBlood                      -- адрес экспортированной переменной
--   bp.game.raw.gameNewFrame                       -- адрес экспорта без сигнатуры (вызывать через native.*)
--   bp.vital.stGetPause()                          -- то же для vital.dll
--
-- Функции разрешаются лениво при первом обращении. Если модуль ещё не загружен или символа нет
-- (другая сборка игры), будет понятная ошибка.
local bp = { version = "0.1.0" }

local friendly = require("bp.friendly")
local CONV = { c = "cdecl", s = "stdcall", t = "thiscall", f = "fastcall" }

local function resolve(modname, mangled)
    local addr = module.proc(modname, mangled)
    if not addr then
        error(("bp: символ %s не найден в %s (модуль не загружен или другая сборка игры)"):format(mangled, modname), 3)
    end
    return addr
end

local function bind(modname, entry)
    return native.fn(resolve(modname, entry[1]), CONV[entry[2]], entry[3])
end

local function make_scope(modname, scope, label)
    local funcs, overloads = scope.funcs or {}, scope.overloads or {}
    local cache = {}
    local friendly_names = friendly.native_aliases(funcs)
    return setmetatable({}, {
        __index = function(t, k)
            k = friendly_names[k] or k
            local f = cache[k]
            if f then return f end
            local e = funcs[k]
            if e then
                f = bind(modname, e)
                cache[k] = f
                return f
            end
            if overloads[k] then
                error(("bp: %s.%s перегружена, выберите вариант: %s"):format(label, k, table.concat(overloads[k], ", ")), 2)
            end
            return nil
        end,
        __pairs = function()
            local names = {}
            for n in pairs(funcs) do names[#names + 1] = n end
            table.sort(names)
            local i = 0
            return function() i = i + 1; local n = names[i]; if n then return n, funcs[n] end end
        end,
    })
end

local function make_module(modname, api)
    local M = make_scope(modname, api, modname)
    local mt = getmetatable(M)
    local scope_index = mt.__index
    local class_cache = {}
    local classes = api.classes or {}
    mt.__index = function(t, k)
        local v = scope_index(t, k)
        if v ~= nil then return v end
        if k == "data" then
            v = setmetatable({}, { __index = function(_, name)
                local e = api.data[name]
                if e then return resolve(modname, e[1]) end
            end })
            rawset(t, "data", v)
            return v
        elseif k == "raw" then
            v = setmetatable({}, { __index = function(_, name)
                local e = api.raw[name]
                if e then return resolve(modname, e) end
            end })
            rawset(t, "raw", v)
            return v
        elseif k == "_api" then return api
        elseif k == "_module" then return modname
        end
        local c = classes[k]
        if c then
            v = make_scope(modname, c, k)
            class_cache[k] = v
            rawset(t, k, v)
            return v
        end
    end
    return M
end

-- Ленивые модули: файл api_*.lua (сотни КБ) разбирается только при первом обращении
local lazy = { game = { "game.dll", "bp.api_game" }, vital = { "vital.dll", "bp.api_vital" } }
setmetatable(bp, {
    __index = function(t, k)
        local l = lazy[k]
        if l then
            local api = require(l[2])
            -- нативы, найденные реверсом, но не описанные генератором (экспорт без C++-сигнатуры)
            local extra = require("bp.known").natives[l[1]]
            if extra then for name, e in pairs(extra) do if not api.funcs[name] then api.funcs[name] = e end end end
            local m = make_module(l[1], api)
            rawset(t, k, m)
            return m
        end
        if k == "player" or k == "entity" or k == "car" or k == "known" or k == "side" or k == "npc" or k == "inventory" or k == "time" or k == "texture" or k == "journal" or k == "missions" or k == "trade" or k == "upgrade" or k == "map" or k == "vehicle" or k == "taxi" or k == "passers" or k == "minimap" or k == "moditems" or k == "sid" or k == "dialog" or k == "state" then
            local p = require("bp." .. k)
            rawset(t, k, p)
            return p
        end
    end,
})

-- Вспомогательное
function bp.addr(modname, mangled) return resolve(modname, mangled) end
function bp.hex(n) return ("0x%08X"):format(n) end

-- Событие "frame" приходит из vital.dll!clDrawFrameEnd каждый отрисованный кадр, в том числе в меню и на паузе.
-- Бит 2 в stGetPause() означает, что мир стоит: clDrawFrameEnd тогда пропускает wldNewFrame/svNewFrame.
function bp.paused() return (bp.vital.stGetPause() & 2) ~= 0 end
-- Сообщение в журнал сообщений игры на экране: game.dll!logAddMessage(short, char*, BYTE flags, BYTE).
-- Игра сама вызывает её как (0, текст, 1, 0); флаг 2 добавляет звук. Текст копируется игрой, перекодируется
-- из UTF-8 в cp1251.
-- Без игры (песочница, другая сборка) сообщение не теряется: уходит в журнал и событием "hudmessage" — как
-- настоящее сообщение игры, его покажут моды со своей лентой сообщений (custom_hud).
local log_add
local function game_message(text, sound)
    if hud and hud.message then return hud.message(text, sound) end   -- минуя перехват сообщений
    log_add = log_add or native.fn(bp.game.raw.logAddMessage, "cdecl", "isii>v")
    log_add(0, console.encode(text), sound and 3 or 1, 0)
end
function bp.message(text, sound)
    text = tostring(text)
    if pcall(game_message, text, sound) then return end
    log.info("[сообщение] " .. text)
    events.emit("hudmessage", text, sound and 3 or 1)
end

-- Запущено без игры (песочница bp-lua-sandbox): game.dll нет. Моды могут показывать здесь примерные данные.
function bp.is_sandbox() return module.base("game.dll") == nil end

-- Локальный игрок есть и жив (уровень загружен)
function bp.in_game() return bp.player.alive() end

-- Поворот камеры вокруг вертикали (радианы) или nil. По нему компас игры ставит метки (см. bp.known.camera).
function bp.camera_yaw()
    local base = module.base("Xenus.exe")
    if not base then return nil end
    local cam = mem.read(base + bp.known.camera.ptr, "ptr")
    if not cam or cam == 0 then return nil end
    return mem.read(cam + bp.known.camera.yaw, "f32")
end
-- Камера игры (объект по указателю Xenus + K.camera.ptr): +0x04 позиция, +0x10 рыскание, +0x14 тангаж,
-- +0x20 угол обзора (рад), матрица вида по +0xD8 (оси — столбцы, см. K.camera).
-- bp.camera() -> x, y, z, вперёд fx, fy, fz, вправо rx, ry, rz, вверх ux, uy, uz, угол.
function bp.camera()
    local base = module.base("Xenus.exe")
    if not base then return nil end
    local cam = mem.read(base + bp.known.camera.ptr, "ptr")
    if not cam or cam == 0 then return nil end
    local C = bp.known.camera
    local p = mem.read(cam + C.pos, "f32", 3)
    local m0 = mem.read(cam + C.view, "f32", 3)
    local m1 = mem.read(cam + C.view + C.view_row, "f32", 3)
    local m2 = mem.read(cam + C.view + 2 * C.view_row, "f32", 3)
    local fov = mem.read(cam + C.fov, "f32")
    -- оси — столбцы: вправо (m0[1], m1[1], m2[1]), вверх (m0[2], m1[2], m2[2]), вперёд (m0[3], m1[3], m2[3])
    return p[1], p[2], p[3], m0[3], m1[3], m2[3], m0[1], m1[1], m2[1], m0[2], m1[2], m2[2], fov
end

-- Точка мира -> экран (пиксели окна): x, y, расстояние | nil (за спиной). Угол обзора — из камеры (по горизонтали);
-- bp.camera_hfov (градусы) — перекрыть, bp.camera_flip = -1 — зеркально по горизонтали.
bp.camera_hfov, bp.camera_flip = nil, 1
function bp.world_to_screen(x, y, z)
    local cx, cy, cz, fx, fy, fz, rx, ry, rz, ux, uy, uz, fov = bp.camera()
    if not cx then return nil end
    local dx, dy, dz = x - cx, y - cy, z - cz
    local depth = dx * fx + dy * fy + dz * fz
    if depth < 10 then return nil end
    local W, H = love.graphics.getDimensions()
    local hfov = bp.camera_hfov and math.rad(bp.camera_hfov) or ((fov and fov > 0.3 and fov < 3) and fov or math.rad(90))
    local k = (W / 2) / math.tan(hfov / 2)
    local sx = W / 2 + (dx * rx + dy * ry + dz * rz) / depth * k * bp.camera_flip
    local sy = H / 2 - (dx * ux + dy * uy + dz * uz) / depth * k
    return sx, sy, math.sqrt(dx * dx + dy * dy + dz * dz)
end

-- Куда рисовать точку (x, z) мира на круглом/повёрнутом радаре: угол θ как у компаса игры и расстояние.
-- Точка на экране: cx + sin(θ) · r, cy + cos(θ) · r (r — расстояние в масштабе радара).
function bp.radar_angle(px, pz, tx, tz, yaw)
    return math.atan(pz - tz, px - tx) - (yaw or bp.camera_yaw() or 0) - math.pi / 2,
           math.sqrt((px - tx) ^ 2 + (pz - tz) ^ 2)
end

-- Кто рисует какую часть HUD. Мод-HUD занимает части, остальные моды их не рисуют:
--   bp.hudslot.claim("wanted")            -- вызывающий мод рисует звёзды розыска сам
--   if bp.hudslot.taken("wanted") then … -- кто-то другой их рисует (свой мод не считается)
-- Части: "health", "money", "wanted", "messages", "radar", "weapon" (можно и свои).
bp.hudslot = { owners = {} }
local function caller_mod()
    for lvl = 3, 8 do
        local info = debug.getinfo(lvl, "S")
        if not info then break end
        local m = info.source:match("[\\/]([^\\/]+)[\\/]main%.lua$")
        if m then return m end
    end
    return "?"
end
function bp.hudslot.claim(slot, owner) bp.hudslot.owners[slot] = owner or caller_mod() end
function bp.hudslot.release(slot) bp.hudslot.owners[slot] = nil end
function bp.hudslot.owner(slot) return bp.hudslot.owners[slot] end
function bp.hudslot.taken(slot, me)
    local o = bp.hudslot.owners[slot]
    return o ~= nil and o ~= (me or caller_mod())
end

-- Окно мода во весь экран (инвентарь и т. п.): bp.modal = "имя" пока открыто, nil — закрыто. HUD-моды в это
-- время не рисуют себя и прячут свои модели HUD (иначе они легли бы поверх окна).
bp.modal = nil

-- Розыск: мод полиции пишет сюда, HUD-моды рисуют. stars 0..max; searching — полиция потеряла Сола
-- (звёзды мигают, скоро спадут).
bp.wanted = { stars = 0, max = 5, searching = false }

-- Колбэки love.* (интерфейсы в стиле LÖVE)
if type(love) == "table" then require("bp.love") end

-- Данные модов по сохранению (bp.state): модуль грузится сразу — ловит событие сохранения игры
bp.state = require("bp.state")
-- Поза персонажей (разведка для рагдолла): консольная команда POSE
bp.pose = require("bp.pose")
-- Монитор памяти: раз в минуту «[mem]» в журнал, предупреждение у предела (команда MEM)
bp.memwatch = require("bp.memwatch")
-- Сетевая игра: недостающий в сети шаг «загрузка окончена» (экран загрузки, HUD); команда NET
bp.netgame = require("bp.netgame.mode")
-- Транспорт в сетевой игре (сервер): машины на точках карты (команда CARS)
bp.netcars = require("bp.netgame.cars")
-- Мультиплеер bp: клиент отдельного сервера bp-server.exe (xenus.exe -mp адрес -mpname Ник; команда MP)
-- Optional providers: the host, sandbox and single-player API must not depend
-- on the separate multiplayer transport being available.
bp.capabilities = { network = type(net) == "table" and type(net.client) == "function",
                    graphics = type(love) == "table" and type(love.graphics) == "table" }
if bp.capabilities.network then
    bp.clent = require("bp.mp.clent")        -- клиентские сущности родным путём (куклы игроков мультиплеера)
    bp.mp = require("bp.mp.client")
    -- Синхронизация игроков мультиплеера: свои данные серверу, чужие игроки — куклы (команда MPSYNC)
    bp.mpsync = require("bp.mp.sync")
    -- Мир мультиплеера: сюжет снят, игрок появляется в точке от сервера (команда MPWORLD)
    bp.mpworld = require("bp.mp.world")
    bp.mpelem = require("bp.mp.elem")      -- элементы сервера (машины, данные) — bp.mp передаёт ему ELEM_*
    bp.mpcombat = require("bp.mp.combat")  -- бой: попадания по чужим игрокам (HIT -> сервер -> DAMAGE)
    bp.mpitems = require("bp.mp.items")    -- предметы от сервера (giveWeapon / giveAmmo -> __give)
    bp.mpcar = require("bp.mp.car")        -- состояние машин сервера (прочность, пожар, взрыв) от синхронизатора
    bp.mptraffic = require("bp.mp.traffic")  -- машины трафика игры через сервер (заявки, усыновление, уборка)
    bp.mpped = require("bp.mp.ped")        -- NPC сервера (createPed): настоящий NPC у синхронизатора, куклы у остальных
    bp.mpquest = require("bp.mp.quest")    -- задания в кооперативе (story): триггеры игры через сервер
    bp.mpride = require("bp.mp.ride")      -- пассажиры: за рулём другой игрок — сесть только пассажиром (вид от 3-го лица)
    bp.mpres = require("bp.mp.res")        -- файлы ресурсов сервера: кэш по SHA-256, докачка, прогресс (M4)
    bp.mpruntime = require("bp.mp.runtime") -- клиентские скрипты ресурсов в песочнице (M4 client-runtime)
    bp.mpapi = require("bp.mp.api_client")  -- клиентское API ресурсов в стиле MTA (M4 client-api)
    bp.mpnetview = require("bp.mp.netview") -- оверлей сети по F11: пинг, потери, трафик (M5 net-stats)
    bp.fe = require("bp.fe.shell")           -- меню мультиплеера вместо главного меню Xenus (ярлык: BP_MPMENU=1)
    require("bp.fe.browser")                -- список серверов меню мультиплеера
    require("bp.fe.settings")               -- настройки игры (GAME.INI) и ник в меню мультиплеера
    bp.mpdrops = require("bp.mp.drops")    -- предметы в мире (выброшенное, ящики) — элементы сервера "drop"
end
-- Рагдолл: убитые падают по физике (команда RAGDOLL)
bp.ragdoll = require("bp.ragdoll")
-- ИИ NPC (навигатор, мозг мирных, взгляд, бойцы, своя стрельба, сценки, диспетчер) — ВРЕМЕННО ВЫКЛЮЧЕН (переделывается
-- целиком: модули мешали друг другу). Включить: save/features.lua с `return { npc_ai = true }` и перезагрузка скриптов.
bp.features = { npc_ai = false }
do
    local chunk = love and love.filesystem and love.filesystem.load("features.lua")
    local ok, t = false, nil
    if chunk then ok, t = pcall(chunk) end
    if ok and type(t) == "table" then for k, v in pairs(t) do bp.features[k] = v end end
end
-- Дороги: где ездят машины (карта копится в save/roads.lua; команда ROADS) — только наблюдает
bp.roads = require("bp.roads")
if bp.features.npc_ai then
    -- Диспетчер NPC: у каждого NPC один хозяин (команда AI)
    bp.ai = require("bp.ai")
    -- Навигатор: NPC не топчутся на месте — новый путь по навигационной сетке, обход (команда NAV)
    bp.navigator = require("bp.navigator")
    -- «Мозг» мирных: видят/слышат, боятся, бегут в укрытие, возвращаются к делам (BRAIN)
    bp.brain = require("bp.brain")
    -- Взгляд: голова NPC поворачивается к тому, что он заметил (LOOK)
    bp.look = require("bp.look")
    -- Бойцы фракций: укрытия, окрики (FIGHT)
    bp.fighters = require("bp.fighters")
    -- Стрельба NPC: своя логика в ядре (COMBAT)
    bp.combat = require("bp.combat")
    -- Активности: сценки (мод activity_editor, F7; ACT)
    bp.activities = require("bp.activities")
else
    log.info("[bp-lua] ИИ NPC выключен (bp.features.npc_ai = false): игра ведёт NPC сама")
    if combat and combat.enable then combat.enable(false) end
end
-- Новая игра / загрузка: маршрут на карте (точки Xenus) игра не сбрасывает — убрать оставшийся от прошлой игры;
-- задания модов, которые отслеживаются в этом сохранении, поставят метку заново
events.on("game_start", function() pcall(function() bp.map.clear_route() end) end)

-- Миникарта игры как картинка. hud.capture_minimap(true) — игра рисует миникарту не на экран, а в картинку
-- размером с экран; hud.minimap_image() — эта картинка (Image), миникарта в ней на месте hud.minimap_rect().
-- hud.minimap_age() — секунд с последнего кадра миникарты (nil — не было); миникарту игра рисует, только когда
-- включён её режим (Tab, hud.minimap_mode(true)).
if type(hud) == "table" and type(love) == "table" and love.graphics and love.graphics._captureImage then
    local img
    function hud.minimap_image() img = img or love.graphics._captureImage(0); return img end
    function hud.minimap_age() return love.graphics._captureAge(0) end
end

friendly.install(bp)
return bp
