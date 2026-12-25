-- Прохожие (городской спавнер game.dll 0x620BE210): где появляются, где пропадают, сколько их.
--
--   bp.passers.tune{ spawn_from = 35, spawn_step = 5, despawn = 95, despawn_front = 25, hidden = true }
--   bp.passers.restore()           -- как в игре
--   bp.passers.count(), bp.passers.max()
--
-- Как игра выбирает точку (раз в 0.5 с, пока прохожих меньше максимума): 6 попыток k = 0..5, круг радиусом
-- 1000 + 500·k ед. (10…35 м) вокруг Сола; на нём — точки пересечения с тропинками городского меша (метки
-- SmPtr[smid]+0x22C, соседи +0x2C/+0x4C). Точка годится, если направление на неё от взгляда «за плечом»
-- (скалярное произведение < 0.3), но с k ≥ 4 (30–35 м) — в любом направлении: отсюда «появляются на глазах».
-- В машине первые 4 попытки пропускаются. Удаляет игра прохожего дальше 5500 + 2500·cos (80 м по взгляду,
-- 30 м за спиной). Максимум — [max] (менеджер 10, параметр 12); утром и вечером ×0.3, ночью 0 (0x620B00B0).
--
-- tune меняет только инструкции спавнера (свои константы вместо общих констант game.dll):
--   spawn_from / spawn_step — радиус первой попытки и шаг, м (6 попыток);
--   despawn / despawn_front — удаление: despawn + despawn_front·cos (по взгляду больше, за спиной меньше), м;
--   hidden — никогда не ставить прохожего в поле зрения (у игры с 30 м разрешено).
-- Радиус удаления за спиной (despawn − despawn_front) должен быть больше дальней попытки, иначе прохожий
-- пропадёт сразу после появления — tune это проверяет.
local K = require("bp.known")
local P = {}
local PS = K.passers

local function game_ok() return module.base("game.dll") == PS.game_base end

-- исходные байты (для restore) и свои константы (живут, пока жива игра: память не освобождаем)
local saved, consts
local function patch(at, bytes)
    saved = saved or {}
    if not saved[at] then saved[at] = mem.bytes(at, #bytes) end
    mem.patch(at, bytes)
end
local function addr_bytes(a) return string.pack("<I4", a) end

function P.tune(o)
    if not game_ok() then return false, "game.dll другой сборки" end
    o = o or {}
    local from, step = o.spawn_from or 35, o.spawn_step or 5
    local far = from + step * 5
    local d0, d1 = o.despawn or 95, o.despawn_front or 25
    if d0 - d1 <= far + 5 then
        return false, ("прохожие пропадут сразу: удаление за спиной %d м, а появление до %d м"):format(d0 - d1, far)
    end
    for _, c in ipairs(PS.code) do                              -- игра той ли сборки: байты на месте
        local cur = mem.bytes(c.at, #c.orig)
        if cur ~= c.orig and not (saved and saved[c.at]) then
            return false, ("bp.passers: по адресу %X не те байты (другая сборка game.dll?)"):format(c.at)
        end
    end
    consts = consts or mem.alloc(32)
    local u = K.world_unit
    mem.write(consts, "f64", step * u)          -- +0  шаг радиуса (double, fmul qword)
    mem.write(consts + 8, "f64", from * u)      -- +8  первый радиус (fadd qword)
    mem.write(consts + 16, "f32", d1 * u)       -- +16 удаление: добавка по взгляду (fmul dword)
    mem.write(consts + 20, "f32", d0 * u)       -- +20 удаление: база (fadd dword)
    patch(PS.spawn_step_at, "\xDC\x0D" .. addr_bytes(consts))
    patch(PS.spawn_from_at, "\xDC\x05" .. addr_bytes(consts + 8))
    patch(PS.despawn_front_at, "\xD8\x0D" .. addr_bytes(consts + 16))
    patch(PS.despawn_at, "\xD8\x05" .. addr_bytes(consts + 20))
    -- «в любом направлении с попытки 4» -> никогда (сравнение номера попытки с 0x7F)
    patch(PS.any_dir_at, o.hidden == false and "\x83\x7C\x24\x28\x04" or "\x83\x7C\x24\x28\x7F")
    return true
end

function P.restore()
    if not saved then return end
    for at, b in pairs(saved) do mem.patch(at, b) end
    saved = nil
end

function P.max() return game_ok() and mem.read(PS.max, "i32") or 0 end
function P.set_max(n) if game_ok() then mem.write(PS.max, "i32", math.floor(n)) end end
function P.count()
    if not game_ok() then return 0 end
    local l = mem.read(PS.list, "ptr")
    return l and bp.vital.List_Count(l) or 0
end

return P
