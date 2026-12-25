-- Оверлей сети мультиплеера по F11 (M5 net-stats, docs/multiplayer/SPEC-net-stats.md): правый верх — пинг (медиана
-- net-time), разброс RTT и потери (ENet), вход / выход КБ/с и пакетов/с, пять самых тяжёлых видов пакетов в каждую
-- сторону, разброс часов сервера. По умолчанию выключен. bp.mpnetview.toggle() / .visible()
local M = {}
local shown = false
local font

function M.toggle() shown = not shown end
function M.visible() return shown end

events.on("keypressed", function(k)
    if k == "f11" and bp.mp and bp.mp.state() ~= "off" then shown = not shown end
end)

local function line(g, text, x, y, r, gg, b)
    g.setColor(0, 0, 0, 0.8); g.print(text, x + 1, y + 1)
    g.setColor(r or 1, gg or 1, b or 1, 1); g.print(text, x, y)
end

events.on("draw", function()
    if not shown or not (bp.mp and love and love.graphics) or bp.mp.state() == "off" then return end
    local g = love.graphics
    if not font then
        local ok, f = pcall(g.newFont, "consola.ttf", 14)
        font = ok and f or g.newFont(14)
    end
    g.setFont(font)
    local st = bp.mp.netstats()
    local t = love.timer.getTime()
    local l = bp.mp.link() or {}
    local ping = bp.mp.ping()
    local ip, ib = st:rate("in", nil, t)
    local op, ob = st:rate("out", nil, t)
    local rows = {
        { ("сеть bp: %s"):format(bp.mp.state()), 1, 0.8, 0.3 },
        { ("пинг %s мс  разброс ±%s мс  потери %.1f%%"):format(ping and ("%.0f"):format(ping) or "?",
            tostring(l.rtt_var or "?"), l.loss or 0) },
        { ("вход  %6.1f КБ/с  %4.0f п/с"):format(ib / 1024, ip) },
        { ("выход %6.1f КБ/с  %4.0f п/с"):format(ob / 1024, op) },
    }
    for _, dir in ipairs({ "in", "out" }) do
        rows[#rows + 1] = { dir == "in" and "— принято:" or "— отправлено:", 0.7, 0.7, 0.7 }
        for i, k in ipairs(st:kinds(dir, t)) do
            if i > 5 then break end
            rows[#rows + 1] = { ("  %-10s %5.1f КБ/с %4.0f п/с"):format(k[1], k[3] / 1024, k[2]), 0.85, 0.9, 1 }
        end
    end
    local W = g.getDimensions()
    local w, lh = 330, font:getHeight() + 2
    local x, y = W - w - 12, 12
    g.setColor(0, 0, 0, 0.55); g.rectangle("fill", x - 8, y - 6, w + 16, #rows * lh + 12, 4, 4)
    for i, r in ipairs(rows) do line(g, r[1], x, y + (i - 1) * lh, r[2], r[3], r[4]) end
end)

return M
