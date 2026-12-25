-- Протокол мультиплеера bp (сервер bp-server.exe <-> ядро в игре). Общий файл shared/protocol.lua: в игре —
-- require("bp.mp.protocol"), на сервере — lib/proto.lua. Сообщение: байт типа + значение Lua (string.pack).
--   local P = require("bp.mp.protocol")
--   local s = P.encode(P.T.CHAT, { text = "привет" })
--   local t, v = P.decode(s)          -- t == P.T.CHAT, v.text == "привет"
-- Каналы ENet: 0 — надёжные сообщения по порядку, 1 — частая синхронизация (без гарантии доставки).
local P = {}

P.VERSION = 7                -- меняется при несовместимых изменениях протокола (2: метка времени в SYNC, элементы;
                             -- 3: попадания HIT / DAMAGE; 4: башня в VSYNC; 5: анимация техники в VSYNC; 6: NPC, PSYNC;
                             -- 7: файлы ресурсов — канал 2, RES_CHUNK)
-- Сборка мультиплеера: меняется при КАЖДОМ изменении кода мультиплеера (клиент и сервер). Сервер берёт её отсюда
-- при сборке (CMake) и не пускает клиента другой сборки — тест на устаревшем клиенте невозможен.
P.BUILD = "2026-10-21.4"
P.DEFAULT_PORT = 22010
P.CH_RELIABLE, P.CH_SYNC, P.CH_FILES = 0, 1, 2   -- 2 — файлы ресурсов (M4, свой порядок)

P.T = {
    HELLO = 1,      -- клиент -> сервер: { v, name, password }
    WELCOME = 2,    -- сервер -> клиент: { id, server, players = { {id, name}, … }, motd }
    REJECT = 3,     -- сервер -> клиент: { reason }
    JOIN = 4,       -- сервер -> клиенты: { id, name }
    QUIT = 5,       -- сервер -> клиенты: { id, reason }
    CHAT = 6,       -- клиент -> сервер: { text }; сервер -> клиент: { text, color = {r,g,b}, from }
    EVENT = 7,      -- в обе стороны: { name, args = {…} } (triggerClientEvent / triggerServerEvent)
    SYNC = 8,       -- клиент -> сервер: B тип, B метка времени, кадр; сервер -> клиенты: B тип, u16 игрок, кадр
    ELEM_ADD = 9,   -- сервер -> клиент: { reset, list = { {id, t, p, x, y, z, a, b, c, m, s, d = {…}}, … } }
    ELEM_DEL = 10,  -- сервер -> клиент: { ids = {…} }
    ELEM_DATA = 11, -- в обе стороны: { id, k, v } (setElementData; изменение клиента сервер проверяет)
    ELEM_POS = 12,  -- сервер -> клиент: { id, x, y, z, a, b, c }
    WORLD = 13,     -- сервер -> клиенты: { h, m, f, d, mo, y, md, wk, wn, auto } — время, дата, погода (раз в 1 с)
    VSYNC = 14,     -- двоичный, в обе стороны: B тип, B число, по машине: u16 элемент + 13 f32 (позиция 3,
                    -- кватернион 4, скорость 3, угловой момент 3) + 3 f32 позиция машины (+0x20) + 3 f32 углы башни
                    -- (bp.known.turret; без башни — нули) + 4 u32 анимация (bp.known.vehicle_anim: двигатель, винт,
                    -- газ — сырые значения полей) + u32 время отправителя, мс. Шлёт синхронизатор.
    HIT = 15,       -- клиент -> сервер: стрелок сообщает факт попадания по чужому игроку (его кукле) или по
                    -- машине сервера (v = элемент машины вместо t; a2, part — аргументы t_car::shot):
                    -- { t = игрок-цель, part, w = оружие (слово выстрела), d = расстояние см, x, y, z = откуда,
                    --   dx, dy, dz = направление, n = true — попадание засчитала сама игра (t_player::shot по кукле),
                    --   m = true — удар ножом (t_hitweapon::svHit); по машине взрывом — ex = true, x, y, z — точка
                    --   взрыва, pw — сила, fl — флаг t_car::Explode }
    DAMAGE = 16,    -- сервер -> игроку-цели: попадание принято сервером (onPlayerDamage не отменён) — применить
                    -- родным t_player::shot: { a = стрелок, part, w, d, x, y, z, dx, dy, dz, m = нож,
                    --   k = true — смертельно (решил сервер: пуля в голову, headshot_kill) };
                    -- по машине — ВСЕМ: { v = машина, a, w, a2, part, d, x, y, z, dx, dy, dz } -> t_car::shot у всех
    PSYNC = 17,     -- двоичный, в обе стороны: B тип, B число, по NPC: u16 элемент, 4 f32 (x, y, z, поворот), u32
                    -- время отправителя (мс), u8 n, n байт — значения сетевой таблицы NPC (поля класса подряд, как
                    -- хранит игра). Шлёт синхронизатор.
    RES_CHUNK = 18, -- двоичный, сервер -> клиент, канал 2: B тип, u32 номер передачи (дал клиент в "__resget"), I8
                    -- смещение, байты файла (до 32 КБ). Кусок, дошедший до конца файла, — последний. Разбирает
                    -- bp.mpres; события: "__reslist" (список ресурсов с файлами), "__resstop", "__resget"(номер,
                    -- sha256, смещение), "__resack"(принято байт всего). docs/multiplayer/SPEC-res-delivery.md
    TIME = 19,      -- двоичный, канал 1 (M5 net-time): клиент -> сервер B тип, B 0, u32 номер, f64 время клиента (мс);
                    -- ответ сервера сразу: B тип, B 1, u32 номер, f64 время клиента, f64 время сервера (мс). Оценку
                    -- ведёт bp.mp.nettime (shared/nettime.lua). docs/multiplayer/SPEC-net-time.md
}

-- Элементы в значениях: метка TAG_ELEM + u16 номер. Таблица с метатаблицей P.ElemMT (поле id) кодируется как
-- элемент; при разборе номер превращает в объект P.elem_of(id) (bp.mpelem ставит свою; по умолчанию — номер).
P.ElemMT = { __name = "element" }
P.elem_of = function(id) return id end

-- ---------------------------------------------------------------- значения
local TAG_NIL, TAG_FALSE, TAG_TRUE, TAG_INT, TAG_NUM, TAG_STR, TAG_TABLE, TAG_ELEM = 0, 1, 2, 3, 4, 5, 6, 7
local MAX_DEPTH = 16

local function enc(v, out, depth)
    local t = type(v)
    if v == nil then out[#out + 1] = string.pack("B", TAG_NIL)
    elseif v == false then out[#out + 1] = string.pack("B", TAG_FALSE)
    elseif v == true then out[#out + 1] = string.pack("B", TAG_TRUE)
    elseif t == "number" then
        if math.type(v) == "integer" then out[#out + 1] = string.pack("<Bj", TAG_INT, v)
        else out[#out + 1] = string.pack("<Bd", TAG_NUM, v) end
    elseif t == "string" then out[#out + 1] = string.pack("<Bs4", TAG_STR, v)
    elseif t == "table" and getmetatable(v) == P.ElemMT then out[#out + 1] = string.pack("<BI2", TAG_ELEM, v.id)
    elseif t == "table" then
        if depth > MAX_DEPTH then error("mpproto: слишком глубокая таблица") end
        local n = 0
        for _ in pairs(v) do n = n + 1 end
        out[#out + 1] = string.pack("<BI4", TAG_TABLE, n)
        for k, x in pairs(v) do enc(k, out, depth + 1); enc(x, out, depth + 1) end
    else
        out[#out + 1] = string.pack("B", TAG_NIL)       -- функции, userdata — не передаются
    end
end

local function dec(s, pos, depth)
    local tag
    tag, pos = string.unpack("B", s, pos)
    if tag == TAG_NIL then return nil, pos
    elseif tag == TAG_FALSE then return false, pos
    elseif tag == TAG_TRUE then return true, pos
    elseif tag == TAG_INT then return string.unpack("<j", s, pos)
    elseif tag == TAG_NUM then return string.unpack("<d", s, pos)
    elseif tag == TAG_STR then return string.unpack("<s4", s, pos)
    elseif tag == TAG_ELEM then
        local id
        id, pos = string.unpack("<I2", s, pos)
        return P.elem_of(id), pos
    elseif tag == TAG_TABLE then
        if depth > MAX_DEPTH then error("mpproto: слишком глубокая таблица") end
        local n
        n, pos = string.unpack("<I4", s, pos)
        if n > 100000 then error("mpproto: слишком большая таблица") end
        local t = {}
        for _ = 1, n do
            local k, v
            k, pos = dec(s, pos, depth + 1)
            v, pos = dec(s, pos, depth + 1)
            if k ~= nil then t[k] = v end
        end
        return t, pos
    end
    error("mpproto: неизвестная метка " .. tostring(tag))
end

function P.encode(msg_type, value)
    local out = { string.pack("B", msg_type) }
    enc(value, out, 0)
    return table.concat(out)
end

-- -> тип, значение | nil, ошибка (чужие или битые данные не роняют приём)
function P.decode(s)
    if type(s) ~= "string" or #s < 2 then return nil, "пустое сообщение" end
    local ok, t, v = pcall(function()
        local msg_type, pos = string.unpack("B", s, 1)
        local value = dec(s, pos, 0)
        return msg_type, value
    end)
    if not ok then return nil, t end
    return t, v
end

-- имя игрока: печатные символы, 2..24 байта
function P.clean_name(s)
    s = tostring(s or ""):gsub("[%c]", ""):gsub("^%s+", ""):gsub("%s+$", "")
    if #s > 24 then s = s:sub(1, 24) end
    return s
end

return P
