-- Список серверов меню мультиплеера (bp.fe, модуль fe-browser), как у MTA:SA: вкладки «Интернет» (мастер-сервер —
-- позже), «Локальная сеть», «Избранное», «Недавние»; строка адреса, поиск, таблица (сервер, игроки, пинг, режим,
-- карта), игроки выбранного сервера справа; «Подключиться» (двойной щелчок), «В избранное», «Обновить», «Назад».
-- Опрос — модуль ядра aseq (протокол ASE, порт игры + 123). Избранное и недавние — в настройках меню (bp.fe.shell).
local W = require("bp.fe.widgets")
local Shell = require("bp.fe.shell")
local M = {}

M.LAN_PORT, M.LAN_PORTS = 22010, 10
local TABS = { "Интернет", "Локальная сеть", "Избранное", "Недавние" }
local tab = 2
local list = {}              -- { {ip, port, name, players, max, ping, mode, map, version, password, list}, … }
local sel = nil
local scroll = 0
local addr = { text = "" }
local search = { text = "" }
local pass = { text = "" }
local last_click, last_row = 0, nil
local refreshed_tab = nil

local function split(v)
    local out = {}
    for a in tostring(v or ""):gmatch("[^,]+") do out[#out + 1] = a end
    return out
end
local function key_of(s) return s.ip .. ":" .. s.port end
local function settings_list(name) return split(Shell.settings()[name]) end
local function set_list(name, l) Shell.settings()[name] = table.concat(l, ","); Shell.save_settings() end

-- недавние: Shell.connect зовёт перед входом
Shell.on_connect = function(host, port)
    local a = host .. ":" .. port
    local l = settings_list("recent")
    for i = #l, 1, -1 do if l[i] == a then table.remove(l, i) end end
    table.insert(l, 1, a)
    while #l > 20 do table.remove(l) end
    set_list("recent", l)
end

local function refresh()
    list, sel, scroll = {}, nil, 0
    refreshed_tab = tab
    if not aseq then return end
    if tab == 2 then
        aseq.broadcast(M.LAN_PORT, M.LAN_PORTS)
    elseif tab == 3 or tab == 4 then
        for _, a in ipairs(settings_list(tab == 3 and "fav" or "recent")) do
            local host, port = a:match("^([^:]+):(%d+)$")
            if host then
                list[#list + 1] = { ip = host, port = tonumber(port), name = nil, ping = -1 }
                pcall(aseq.query, host, tonumber(port))
            end
        end
    end
end

local function absorb()
    if not aseq then return end
    for _, r in ipairs(aseq.poll()) do
        local found = false
        for _, s in ipairs(list) do
            if s.ip == r.ip and s.port == r.port then
                local best = s.ping and s.ping >= 0 and s.ping < r.ping and s.ping or r.ping
                for k, v in pairs(r) do s[k] = v end
                s.ping = best
                found = true
                break
            end
            -- свой ПК отвечает и на 127.0.0.1, и на широковещательный — один сервер
            if tab == 2 and s.name and s.port == r.port and s.name == r.name and s.version == r.version then
                if r.ip == "127.0.0.1" then s.ip = "127.0.0.1" end
                if r.ping < (s.ping or 1e9) then s.ping = r.ping end
                found = true
                break
            end
        end
        if not found and (tab == 2) then list[#list + 1] = r end
    end
end

local function visible()
    local q = search.text:lower()
    local out = {}
    for _, s in ipairs(list) do
        if q == "" or (s.name or ""):lower():find(q, 1, true) or key_of(s):find(q, 1, true) then out[#out + 1] = s end
    end
    return out
end

local function connect_selected(s)
    if not s then return end
    if s.password and pass.text == "" then Shell.note("Сервер с паролем — введите пароль"); return end
    Shell.connect(key_of(s), pass.text)
end

Shell.windows.browser = function(_, shell)
    absorb()
    if refreshed_tab ~= tab then refresh() end
    local g = love.graphics
    local s = W.s
    local GW, GH = g.getDimensions()
    local w, h = math.min(GW - 80 * s, 1220 * s), math.min(GH - 80 * s, 790 * s)
    local x, y = (GW - w) / 2, (GH - h) / 2
    W.window("СПИСОК СЕРВЕРОВ", x, y, w, h)
    local nt = W.tabs("tabs", TABS, tab, x + 10 * s, y + 32 * s)
    if nt ~= tab then tab = nt end
    -- строка адреса, обновить, подключиться, поиск
    local ry = y + 62 * s
    if W.button("refresh", "Обновить", x + 10 * s, ry, 90 * s, 26 * s) then refresh() end
    W.input("b_addr", addr, x + 108 * s, ry, w * 0.5, 26 * s, { max = 64, hint = "адрес:порт" })
    if W.button("b_conn", "Подключиться", x + 116 * s + w * 0.5, ry, 150 * s, 26 * s) then
        if addr.text ~= "" then Shell.connect(addr.text, pass.text) else connect_selected(sel) end
    end
    W.input("b_search", search, x + w - 230 * s, ry, 220 * s, 26 * s, { max = 40, hint = "Поиск по серверам…" })
    -- таблица
    local tx, ty = x + 10 * s, ry + 38 * s
    local tw, th = w - 280 * s, h - (ty - y) - 90 * s
    W.col(W.C.panel, 0.6); g.rectangle("fill", tx, ty, tw, th)
    local cols = { { "Название", 0 }, { "Игроки", 0.56 }, { "Пинг", 0.67 }, { "Игровой режим", 0.74 }, { "Карта", 0.88 } }
    g.setFont(W.font(12 * s)); W.col(W.C.dim)
    for _, c in ipairs(cols) do g.print(c[1], tx + 8 * s + tw * c[2], ty + 4 * s) end
    W.col(W.C.line); g.rectangle("fill", tx + 4 * s, ty + 20 * s, tw - 8 * s, 1)
    local rows = visible()
    local rh = 18 * s
    local maxrows = math.floor((th - 26 * s) / rh)
    local mx, my = love.mouse.getPosition()
    g.setFont(W.font(13 * s))
    for i = 1, math.min(maxrows, #rows - scroll) do
        local srv = rows[i + scroll]
        local yy = ty + 24 * s + (i - 1) * rh
        local hov = W.over(tx, yy, tw, rh)
        if srv == sel then W.col(W.C.btn_hover); g.rectangle("fill", tx + 2 * s, yy, tw - 4 * s, rh) end
        W.col(srv.name and W.C.text or W.C.dim)
        local name = srv.name or ("(нет ответа) " .. key_of(srv))
        if srv.password then name = "(пароль) " .. name end
        g.print(name, tx + 8 * s, yy + 1 * s)
        if srv.name then
            g.print(("%d / %d"):format(srv.players or 0, srv.max or 0), tx + 8 * s + tw * 0.56, yy + 1 * s)
            g.print(srv.ping and srv.ping >= 0 and tostring(srv.ping) or "", tx + 8 * s + tw * 0.67, yy + 1 * s)
            g.print(srv.mode or "", tx + 8 * s + tw * 0.74, yy + 1 * s)
            g.print(srv.map or "", tx + 8 * s + tw * 0.88, yy + 1 * s)
        end
        if hov and shell._click then
            local now = love.timer.getTime()
            if last_row == srv and now - last_click < 0.4 then connect_selected(srv) end
            last_row, last_click, sel = srv, now, srv
            addr.text = ""
        end
    end
    if tab == 1 then
        g.setFont(W.font(14 * s)); W.col(W.C.dim)
        g.printf("Мастер-сервер (серверы в интернете) пока не подключён.\nСерверы вне локальной сети — по адресу или из «Избранное».",
            tx, ty + th / 2 - 20 * s, tw, "center")
    elseif #rows == 0 then
        g.setFont(W.font(14 * s)); W.col(W.C.dim)
        g.printf(tab == 2 and "Поиск серверов в локальной сети…" or "Пусто", tx, ty + th / 2 - 10 * s, tw, "center")
    end
    -- игроки выбранного сервера
    local px = tx + tw + 10 * s
    W.col(W.C.panel, 0.6); g.rectangle("fill", px, ty, w - (px - x) - 10 * s, th)
    g.setFont(W.font(12 * s)); W.col(W.C.dim); g.print("Список игроков", px + 8 * s, ty + 4 * s)
    W.col(W.C.line); g.rectangle("fill", px + 4 * s, ty + 20 * s, w - (px - x) - 18 * s, 1)
    if sel and sel.list then
        g.setFont(W.font(13 * s))
        for i, p in ipairs(sel.list) do
            if i > maxrows then break end
            W.col(p.team == "blue" and { 0.55, 0.7, 1, 1 } or { 1, 0.6, 0.55, 1 })
            g.print(p.name or "?", px + 8 * s, ty + 24 * s + (i - 1) * rh)
        end
    end
    -- низ: пароль, избранное, итог, назад
    local by = y + h - 44 * s
    g.setFont(W.font(13 * s)); W.col(W.C.text); g.print("Пароль:", x + 14 * s, by + 6 * s)
    W.input("b_pass", pass, x + 80 * s, by + 2 * s, 200 * s, 26 * s, { max = 32, password = true })
    if tab == 3 or tab == 4 then
        if W.button("b_del", "Убрать", x + 292 * s, by, 130 * s, 30 * s) and sel then
            local name = tab == 3 and "fav" or "recent"
            local l = settings_list(name)
            for i = #l, 1, -1 do if l[i] == key_of(sel) then table.remove(l, i) end end
            set_list(name, l)
            refresh()
        end
    else
        if W.button("b_fav", "В избранное", x + 292 * s, by, 130 * s, 30 * s) then
            local a = sel and key_of(sel) or addr.text
            if a ~= "" then
                local l = settings_list("fav")
                local have = false
                for _, v in ipairs(l) do if v == a then have = true end end
                if not have then l[#l + 1] = a; set_list("fav", l) end
                Shell.note("В избранном: " .. a)
            end
        end
    end
    local players, servers = 0, 0
    for _, srv in ipairs(list) do if srv.name then servers = servers + 1; players = players + (srv.players or 0) end end
    g.setFont(W.font(13 * s)); W.col(W.C.text)
    g.print(("%d игроков на %d серверах"):format(players, servers), x + 440 * s, by + 6 * s)
    if W.button("b_back", "Назад", x + w - 160 * s, by, 150 * s, 30 * s) then Shell.close() end
end

events.on("wheelmoved", function(_, dy)
    if Shell.active() and Shell.window() == "browser" then scroll = math.max(0, scroll - dy) end
end)

function M.refresh() refresh() end
return M
