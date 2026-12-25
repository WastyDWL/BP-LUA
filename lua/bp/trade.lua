-- Торговля и обыск (окно игры на вкладках 6 и 7). Родное окно собирает «корзины» и проводит сделку в ConfirmBuy
-- (Xenus+0x51EB0): stInventoryRemove/stInventoryAdd по каждой строке и gameChangeAmountOfMoney(игрок, Δ, другой, Δ).
-- Здесь — те же функции игры, но по одной строке сразу:
--
--   bp.trade.price(торговец, sid)        -- цена за штуку товара торговца (0 — не продаёт)
--   bp.trade.sell_price(торговец, sid)   -- сколько торговец даст за штуку вашего (0 — не покупает)
--   bp.trade.buy(торговец, sid, n)       -- купить: true или nil, "причина"
--   bp.trade.sell(торговец, sid, n)      -- продать
--   bp.trade.move(откуда, куда, sid, n)  -- перенести без денег (обыск тела, ящика)
--   bp.trade.stop()                      -- завершить торговлю (при закрытии своего окна — обязательно)
--
-- Вкладка 6 — торговля (Xenus [0x5B58C48C] = 1), 7 — обыск/обмен без денег (= 2); второй владелец — параметр
-- HUD_ShowInventory (событие inventory_open(вкладка, владелец)).
local I = require("bp.inventory")
local T = {}

local function me() return bp.player.id() end
function T.price(owner, sid) return bp.game.gameGetPrice(owner, sid) or 0 end
function T.sell_price(trader, sid) return bp.game.gameGetPrice(me(), sid) or 0 end
function T.money(owner) return bp.game.gamecodeGetAmountOfMoney(owner) or 0 end

local function fits(owner, sid, n)
    local max = I.max_weight(owner)
    if not max or max <= 0 then return true end
    return I.weight(owner) + I.mass(sid) * n <= max + 1e-3
end

function T.move(from, to, sid, n)
    n = math.floor(n or 1)
    if n <= 0 then return nil, "нечего переносить" end
    if I.count(from, sid) < n then return nil, "столько нет" end
    if to == me() and not fits(to, sid, n) then return nil, "слишком тяжело" end
    bp.vital.stInventoryRemove(from, sid, n, 0)
    bp.vital.stInventoryAdd(to, sid, n, 0)
    return true
end

function T.buy(trader, sid, n)
    n = math.floor(n or 1)
    local cost = T.price(trader, sid) * n
    if cost <= 0 then return nil, "не продаётся" end
    if bp.player.money() < cost then return nil, "не хватает денег" end
    local ok, err = T.move(trader, me(), sid, n)
    if not ok then return nil, err end
    bp.game.gameChangeAmountOfMoney(me(), -cost, trader, cost)
    return true, cost
end

function T.sell(trader, sid, n)
    n = math.floor(n or 1)
    local got = T.sell_price(trader, sid) * n
    if got <= 0 then return nil, "торговец это не покупает" end
    local ok, err = T.move(me(), trader, sid, n)
    if not ok then return nil, err end
    bp.game.gameChangeAmountOfMoney(me(), got, trader, -got)
    return true, got
end

-- Завершить торговлю: так делает закрытие родного окна (Xenus+0x4E5FD) — msgSendOutside(3, 0x8014, 1, 0), игра
-- (game.dll+0x15A96) вызывает tradeStop. Без этого игра считает торговлю незаконченной и новую не открывает.
function T.stop() bp.vital.msgSendOutside(3, 0x8014, 1, 0) end

return T
