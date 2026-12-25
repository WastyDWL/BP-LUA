-- Такси: точки, куда можно уехать, цены, поездка. Для своего окна такси (мод перехватывает его hud.override_taxi(true),
-- событие "taxi_open").
--
--   for _, p in ipairs(bp.taxi.points()) do print(p.smid, p.price, p.dist) end   -- p.x, p.z — середина клетки мира
--   bp.taxi.go(smid)        -- поехать (игра берёт деньги и перевозит Сола)
--   bp.taxi.cancel()        -- отказаться
--
-- Как в окне игры (Xenus): точки — game.dll mapGetTaxiPoints(SMID[], &число), цена — taxiGetPriceToSMID(SMID),
-- ответ — закрытие окна: msgSendOutside(3, 0x808B, выбранный SMID или 0, 0), затем 0x8014(1) (Xenus+0x4E5B3).
-- Клетка SMID: столбец (SMID−1) & 127, строка (SMID−1) >> 7; середина клетки — ((n + 0.5) * 20000 − 10000).
local K = require("bp.known")
local T = {}
local TX = K.taxi

local buf, nbuf
function T.cell_center(smid)
    local col, row = (smid - 1) & 127, (smid - 1) >> 7
    return (col + 0.5) * TX.cell - TX.origin, (row + 0.5) * TX.cell - TX.origin
end

function T.points()
    buf = buf or mem.alloc(4 * TX.max_points)
    nbuf = nbuf or mem.alloc(4)
    mem.write(nbuf, "i32", 0)
    bp.game.mapGetTaxiPoints(buf, nbuf)
    local n = math.max(0, math.min(TX.max_points, mem.read(nbuf, "i32")))
    local px, pz
    local pl = require("bp.player").ptr()
    if pl then local x, _, z = require("bp.entity").pos(pl); px, pz = x, z end
    local out = {}
    for i = 0, n - 1 do
        local smid = mem.read(buf + 4 * i, "u32")
        if smid > 0 then
            local x, z = T.cell_center(smid)
            local p = { smid = smid, x = x, z = z, price = math.floor(bp.game.taxiGetPriceToSMID(smid) + 0.5) }
            if px then p.dist = math.sqrt((x - px) ^ 2 + (z - pz) ^ 2) / K.world_unit end
            out[#out + 1] = p
        end
    end
    return out
end

function T.go(smid)
    bp.vital.msgSendOutside(3, TX.msg_choice, smid, 0)
    bp.vital.msgSendOutside(3, TX.msg_closed, 1, 0)
end
function T.cancel() T.go(0) end

return T
