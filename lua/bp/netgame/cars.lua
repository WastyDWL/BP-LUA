-- Транспорт в сетевой игре (сервер). В сети игра не создаёт машины карты (городской спавн carNewFrame — среди систем
-- одиночной игры). Здесь — машины без водителя на сервере тем же рецептом, что у игры (game.dll 0x620A82F7:
-- pwNewInitBuffer('ecar'), pid, flags, the origin, mode, Scenary ID, mass, air resist, surf resist, energy save,
-- Init State; stCreateEntity -> svCreateEntity). Сущности сервера игра сама передаёт клиентам.
-- Точки транспорта хранятся по картам (save/mp_vehicles.lua); на старте сервера на каждой стоит машина, уничтоженная
-- или угнанная дальше RETURN_DIST возвращается через RESPAWN_TIME секунд.
--   bp.netcars.spawn(sid, x, y, z[, вид номера[, FourCC]]) -> указатель, номер | nil, причина
--   Любая техника: класс сущности — по SID из справочника bp.mp.names (vehicles[...].class -> vehicle_class):
--   вертолёт 'ehel', самолёт 'epln', катер 'eshp', танк 'etnk', ЗРК 'esam', ЗСУ 'evul'. Рецепт не-машин — как у игры
--   (вертолёт game.dll 0x620B1726, катер 0x620C56CF): pid, flags, the origin, Scenary ID, Init State. Состояние
--   (+0x938, AutomatFrame вертолёта 0x620411C0, самолёта 0x62060250, катера 0x62086DC0): 0 — ручное (ждёт водителя),
--   2 и 10 — патруль (ИИ взлетает), 12 — атака, 0x1C — улёт. Игра для своих вертолётов берёт 2 / 0x1C — нам 0.
-- Консоль: CARS — точки и машины; CARS spawn [SID] — машина перед игроком сервера; CARS here [SID] — запомнить точку;
--          CARS clear — убрать точки этой карты; CARS sids — известные SID машин.
local M = {}
local K = require("bp.known")
local E = require("bp.entity")
local N = require("bp.mp.names")

-- SID машин (записи сценария с моделью машины). Проверяются при создании: не 'ecar' — запись удаляется.
M.SIDS = {
    { 0x315, "Хантер" }, { 0x4B1, "Такси" }, { 0x5BA, "Лимузин" }, { 0x5EE, "Джип бандитов" },
    { 0x5B8, "Армейский грузовик" }, { 0x31C, "Хреновоз" },
}
M.DEFAULT_SID = 0x315
M.RESPAWN_TIME = 60
M.RETURN_DIST = 6000          -- 60 м: дальше от своей точки (и без водителя) — машину возвращаем

local FILE = "mp_vehicles.lua"
local points = {}             -- [карта] = { {sid, x, y, z}, … }
local live = {}               -- [индекс точки] = { p, id, gone_at }

local function map_name()
    local g = module.base("game.dll")
    local s = g and mem.read_string(g + 0x11F2A4) or ""     -- имя карты сервера (gameLaunch -> 0x6211F2A4)
    return s ~= "" and s:lower() or "?"
end

local function load()
    local chunk = love and love.filesystem and love.filesystem.load(FILE)
    if not chunk then return end
    local ok, t = pcall(chunk)
    if ok and type(t) == "table" then points = t end
end
local function save()
    local out = { "return {" }
    for map, list in pairs(points) do
        out[#out + 1] = ("    [%q] = {"):format(map)
        for _, v in ipairs(list) do
            out[#out + 1] = ("        { 0x%X, %.0f, %.0f, %.0f },"):format(v[1], v[2], v[3], v[4])
        end
        out[#out + 1] = "    },"
    end
    out[#out + 1] = "}"
    if love and love.filesystem then love.filesystem.write(FILE, table.concat(out, "\n")) end
end

-- pid_kind: K.net.pid_net (по умолчанию; родная сетевая игра) | K.net.pid_local (только эта машина — bp.mpelem)
-- Уровень воды под точкой: vital.dll!wldGetUnderwaterDepth(точка) — по водным объёмам комнаты точки: точка внутри
-- объёма — (уровень воды − y), иначе −1e10. Ищем вниз от точки (шаг WATER_STEP, не глубже WATER_SCAN): первая точка в
-- воде даёт уровень. nil — воды нет.
M.WATER_STEP, M.WATER_SCAN = 50, 5000
function M.water_level(x, y, z)
    local v = E.vec(x, y, z)
    for dy = 0, M.WATER_SCAN, M.WATER_STEP do
        mem.write(v + 4, "f32", y - dy)
        local d = bp.vital.wldGetUnderwaterDepth(v)
        if d and d > -1e9 then return y - dy + d end
    end
    return nil
end

-- Постановка техники (после создания). Тело техники — t_rigidbody_box (t_*::CreateRigidBody, размер — +0x1F0); его
-- центр (rb+0xFC, центр масс) НЕ совпадает с точкой сущности +0x20 (по ней рисуется модель), а габарит тела в мире —
-- центр ± полуразмеры rb+0x74/+0x78/+0x7C (vital!t_rigidbody::BuildBBoxEx). Без водителя тело техники не движется
-- (вертолёт, лодка остаются, где поставлены), поэтому точку сущности и тело сдвигаем вместе так, чтобы:
--   на земле — низ тела был на GROUND_GAP над землёй (луч вниз, с объектами); иначе низ вертолёта в земле — взрыв
--   при взлёте;
--   лодка — под водой нижняя WATER_DRAFT высоты тела.
M.SIZE, M.RB_HALF = 0x1F0, 0x74
M.GROUND_GAP, M.WATER_DRAFT = 15, 0.25
function M.place(p, fourcc, x, y, z)
    local rb = mem.read(p + K.entity.rigid, "ptr")
    if not rb or rb == 0 then return nil end
    pcall(bp.vital.t_rigidbody.UpdateDependentVars, rb)
    local ox, oy, oz = E.pos(p)
    local c = mem.read(rb + 0xFC, "f32", 3)
    local hy = mem.read(rb + M.RB_HALF + 4, "f32")
    if not (hy and hy > 1 and hy < 3000) then
        local h = mem.read(p + M.SIZE + 4, "f32")
        hy = h and h > 0 and h < 5000 and h / 2 or nil
    end
    if not (c and hy and oy) then return nil end
    local bottom = c[2] - hy
    local want, how
    if fourcc == "eshp" then
        local level = M.water_level(x, y, z)
        if level then want, how = level - 2 * hy * M.WATER_DRAFT, ("вода %.0f"):format(level) end
    end
    if not want then
        local gy = E.ground(ox, math.max(oy, c[2]), oz, 400, 3000, E.id(p), K.trace.skip_soft)
        if gy then want, how = gy + M.GROUND_GAP, ("земля %.0f"):format(gy) end
    end
    if not want then return nil end
    local dy = want - bottom
    mem.write(p + K.entity.origin, "f32", ox, oy + dy, oz)
    mem.write(rb + 0xFC, "f32", c[1], c[2] + dy, c[3])
    mem.write(rb + 0x118, "f32", 0, 0, 0)
    mem.write(rb + 0x124, "f32", 0, 0, 0)
    pcall(bp.vital.t_rigidbody.UpdateDependentVars, rb)
    pcall(bp.vital.wldRoomLinkEntity, E.id(p))
    log.info(("[netcars] техника '%s' #%d: %s; точка %.0f, центр тела %.0f, полувысота тела %.0f, низ %.0f -> %.0f (сдвиг %+.0f)")
        :format(fourcc, E.id(p), how, oy, c[2], hy, bottom, want, dy))
    return oy + dy
end

M.INIT_STATE_PARKED = 0      -- Init State не-машин: ручное — стоит и ждёт водителя (2 — патруль: взлетает сам)
function M.spawn(sid, x, y, z, pid_kind, fourcc)
    if not (bp.netgame and bp.netgame.is_net()) and bp.netgame.mode() ~= "single" then return nil, "нет игры" end
    -- 2 — сетевой номер: такие сущности сервер передаёт клиентам (как игроков). 1 — локальный 0xC01..0xFFE
    -- (last_local_pid): такую машину видит только сервер. (0 на сервере тоже даёт локальный.)
    local pid = bp.vital.EN_GetFreePID(pid_kind or K.net.pid_net)
    if not pid or pid <= 0 then return nil, "нет свободного номера" end
    fourcc = fourcc or N.vehicle_fourcc(sid)
    local car = fourcc == "ecar"
    local buf = bp.vital.pwNewInitBuffer(K.fourcc(fourcc))
    if not buf then return nil, "нет буфера" end
    local function long(n, v) bp.vital.pwSetBufferLong(buf, n, v) end
    local function float(n, v) bp.vital.pwSetBufferFloat(buf, n, v) end
    long("pid", pid)
    long("flags", 0)
    bp.vital.pwSetBufferVector(buf, "the origin", E.vec(x, y, z))
    if car then long("mode", 3) end
    long("Scenary ID", sid)
    if car then
        float("mass", 10.0)
        float("air resist", 0.1)
        float("surf resist", 1.0)
        float("energy save", 0.2)
        long("Init State", K.car_state.manual)
    else
        long("Init State", M.INIT_STATE_PARKED)
    end
    M.creating = true                           -- своя машина — не заявка трафика (bp.mptraffic)
    local cok, cerr = pcall(bp.vital.stCreateEntity, 0, buf)
    M.creating = false
    if not cok then bp.vital.pwDeleteInitBuffer(buf); return nil, tostring(cerr) end
    bp.vital.pwDeleteInitBuffer(buf)
    local p = E.get(pid)
    if not p then return nil, ("игра не создала технику ('%s')"):format(fourcc) end
    if not E.is(p, fourcc) then
        pcall(bp.vital.EN_RemoveFromScene, p)
        return nil, ("SID 0x%X — не '%s'"):format(sid, fourcc)
    end
    pcall(bp.car.unlock, p)                     -- можно садиться (флаг юнита 0x40, без ключа)
    local ok, err = pcall(M.place, p, fourcc, x, y, z)
    if not ok then log.error("[netcars] постановка: " .. tostring(err)) end
    return p, pid
end

local function server() return bp.netgame and bp.netgame.mode_num() == K.net.mode.server end

-- перед игроком (3 м)
local function in_front()
    local pl = bp.player.ptr()
    if not pl then return nil end
    local x, y, z = E.pos(pl)
    local yaw = bp.camera_yaw() or 0
    return x + 400 * math.cos(yaw + math.pi / 2), y + 50, z + 400 * math.sin(yaw + math.pi / 2)
end

-- точки карты: держим на каждой машину
local next_check = 0
events.on("frame", function()
    if not server() then return end
    local t = os.clock()
    if t < next_check then return end
    next_check = t + 1
    local list = points[map_name()]
    if not list then return end
    for i, v in ipairs(list) do
        local l = live[i]
        local ok = l and E.valid(l.p) and E.id(l.p) == l.id and E.is(l.p, "ecar")
            and mem.read(l.p + K.entity.state, "i32") ~= K.car_state.dead
        if ok then
            local x, y, z = E.pos(l.p)
            local far = math.sqrt((x - v[2]) ^ 2 + (z - v[4]) ^ 2) > M.RETURN_DIST
            local driver = mem.read(l.p + K.car.driver, "i16")
            if far and (not driver or driver <= 0) then ok = false end
        end
        if not ok then
            -- первая машина на точке — сразу; пропавшая — через RESPAWN_TIME
            if l and l.p and not l.gone_at then live[i] = { gone_at = t }
            elseif not l or not l.gone_at or t - l.gone_at >= M.RESPAWN_TIME then
                local p, pid = M.spawn(v[1], v[2], v[3], v[4])
                if p then live[i] = { p = p, id = pid } ; log.info(("[netcars] машина 0x%X на точке %d"):format(v[1], i))
                else live[i] = { gone_at = t }; log.info(("[netcars] точка %d: %s"):format(i, tostring(pid))) end
            end
        end
    end
end)

events.on("game_start", function() live = {}; next_check = os.clock() + 5 end)   -- дать карте загрузиться

console.register("CARS", function(args)
    local w = {}
    for x in (args or ""):gmatch("%S+") do w[#w + 1] = x end
    local function sid_arg() return tonumber(w[2] or "") or M.DEFAULT_SID end
    if w[1] == "sids" then
        local t = {}
        for _, s in ipairs(M.SIDS) do t[#t + 1] = ("0x%X %s"):format(s[1], s[2]) end
        return table.concat(t, ", ")
    end
    if not server() then return "транспорт — только на сервере (сейчас " .. tostring(bp.netgame and bp.netgame.mode()) .. ")" end
    if w[1] == "spawn" then
        local x, y, z = in_front()
        if not x then return "нет игрока" end
        local p, why = M.spawn(sid_arg(), x, y, z)
        return p and ("машина #%d создана"):format(why) or ("не вышло: " .. tostring(why))
    elseif w[1] == "here" then
        local x, y, z = in_front()
        if not x then return "нет игрока" end
        local map = map_name()
        points[map] = points[map] or {}
        table.insert(points[map], { sid_arg(), x, y, z })
        save()
        return ("точка %d на %s (машина появится в течение секунды)"):format(#points[map], map)
    elseif w[1] == "clear" then
        points[map_name()] = nil
        save()
        return "точки этой карты убраны (стоящие машины остались)"
    end
    local list = points[map_name()] or {}
    local alive = 0
    for i in ipairs(list) do if live[i] and live[i].p and E.valid(live[i].p) then alive = alive + 1 end end
    return ("карта %s: точек %d, машин на месте %d. CARS spawn [SID] | here [SID] | clear | sids")
        :format(map_name(), #list, alive)
end)

load()
return M
