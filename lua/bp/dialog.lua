-- Свои диалоги модов — в том же окне и том же порядке, что и разговоры игры.
--
--   bp.dialog.show(sid, "Реплика собеседника", { { "Ответ 1", fn }, { "Ответ 2", fn }, … })
--   bp.dialog.close();  bp.dialog.active() -> true/false
--
-- Как у игры: реплика собеседника (субтитр с его портретом и именем SID), затем варианты ответа — от лица Сола
-- (его портрет, «Сол Майерс · выберите ответ»), затем Сол произносит выбранную фразу субтитром, и только после
-- этого вызывается fn — в ней show (следующая реплика собеседника) или close; ничего — разговор окончен.
-- Субтитры сменяются сами (по длине текста) или по Пробелу / Enter / клику; ответ — 1…9, F1…F9 или мышью;
-- Esc — закрыть. Вариант { "Ответ", fn, silent = true } — без субтитра Сола. Пока диалог открыт, ввод забран у игры.
--
-- Окно рисует HUD-мод, который рисует разговоры игры: он получает те же события "dialog_line"(текст, SID) и
-- "dialog_choices"({строки}, SID, true), что и от игры, а пока bp.dialog.active() — выбирает через
-- bp.dialog.select(n) вместо hud.dialog_select, и ставит bp.dialog.renderer = "имя". Без такого мода
-- bp.dialog рисует простое окно сам.
local M = {}
M.renderer = nil

-- stage: "line" — говорит собеседник, "choices" — выбор ответа, "reply" — Сол произносит выбранное
local S = nil       -- { sid, line, choices = { {text, fn} }, stage, t, dur, pick }

local function now() return love and love.timer and love.timer.getTime() or os.clock() end
local function emit(...) if events and events.emit then events.emit(...) end end
local function dur(text, min, max) return math.max(min, math.min(max, 0.9 + utf8.len(text or "") * 0.05)) end

-- SID Сола — от его лица варианты ответа и его субтитры (в песочнице — 1, демо-имя «Сол Майерс»)
local function player_sid()
    local ok, sid = pcall(function() return bp.entity.sid(bp.player.ptr()) end)
    return ok and sid and sid > 0 and sid or 1
end

local function console_open()
    local ok, dc = pcall(require, "bp.devconsole")
    return ok and dc.is_open and dc.is_open()
end

local function show_choices()
    if not S then return end
    S.stage = "choices"
    emit("dialog_line", "", 0)
    if #S.choices == 0 then return M.close() end
    local list = {}
    for i, c in ipairs(S.choices) do list[i] = c[1] end
    emit("dialog_choices", list, player_sid(), true)
end

local function run_choice()
    local c = S and S.pick
    if not c then return end
    local cur = S
    emit("dialog_line", "", 0)
    local ok, err = xpcall(c[2], debug.traceback)
    if not ok then log.error("bp.dialog: " .. tostring(err)) end
    if S == cur then M.close() end                          -- обработчик не открыл следующую реплику — конец
end

function M.show(sid, line, choices)
    local first = S == nil
    S = { sid = sid or 0, line = line or "", choices = choices or {}, t = now(), hover = nil }
    if first and ui and ui.capture then ui.capture(true) end
    emit("dialog_choices", {}, 0, false)                     -- старые варианты прочь
    if S.line ~= "" then
        S.stage, S.dur = "line", dur(S.line, 1.5, 7)
        emit("dialog_line", S.line, S.sid)
    else
        show_choices()
    end
end

function M.close()
    if not S then return end
    S = nil
    emit("dialog_line", "", 0)
    emit("dialog_choices", {}, 0, false)
    if ui and ui.capture then ui.capture(false) end
end

function M.active() return S ~= nil end
function M.line_shown() return S ~= nil and (S.stage == "line" or S.stage == "reply") end
function M.choices_shown() return S ~= nil and S.stage == "choices" end
function M.skip()
    if not S then return end
    if S.stage == "line" then show_choices() elseif S.stage == "reply" then run_choice() end
end
function M.select(i)
    if not S or S.stage ~= "choices" then return end
    local c = S.choices[i]
    if not c then return end
    S.pick = c
    emit("dialog_choices", {}, 0, false)
    if c.silent or (c[1] or "") == "" then return run_choice() end
    S.stage, S.t, S.dur = "reply", now(), dur(c[1], 1.0, 4)  -- Сол произносит выбранное
    emit("dialog_line", c[1], player_sid())
end

events.on("frame", function()
    if not S or not S.dur or now() - S.t < S.dur then return end
    if S.stage == "line" then show_choices() elseif S.stage == "reply" then run_choice() end
end)

events.on("keypressed", function(key)
    if not S or console_open() then return end
    if key == "escape" then return M.close() end
    if S.stage ~= "choices" then
        if key == "space" or key == "return" or key == "kpenter" then M.skip() end
        return
    end
    local n = tonumber(key:match("^f(%d)$") or key:match("^(%d)$") or key:match("^kp(%d)$"))
    if n and n >= 1 then return M.select(n) end
    if not M.renderer and S.hover and (key == "return" or key == "space") then return M.select(S.hover) end
    if not M.renderer and key == "up" then S.hover = math.max(1, (S.hover or 2) - 1) end
    if not M.renderer and key == "down" then S.hover = math.min(#S.choices, (S.hover or 0) + 1) end
end)

-- ---------------------------------------------------------------- своё окно (нет HUD-мода с диалогами)
local rows = {}
events.on("mousepressed", function(x, y, b)
    if not S or b ~= 1 or console_open() then return end
    if S.stage ~= "choices" then return M.skip() end
    if M.renderer then return end
    for i, r in ipairs(rows) do
        if x >= r[1] and x < r[1] + r[3] and y >= r[2] and y < r[2] + r[4] then return M.select(i) end
    end
end)

local fonts = {}
local function font(size)
    size = math.floor(size + 0.5)
    if not fonts[size] then
        local ok, f = pcall(love.graphics.newFont, "segoeuib.ttf", size)
        fonts[size] = ok and f or love.graphics.newFont(size)
    end
    return fonts[size]
end

events.on("draw", function()
    if not S or M.renderer or not love or not love.graphics then return end
    local g = love.graphics
    g.reset()
    local W, H = g.getDimensions()
    local s = H / 1080
    local who = S.stage == "reply" and player_sid() or S.sid
    local okn, name = pcall(function() return bp.sid.name(who) end)
    name = okn and name or ""
    local w = math.min(W * 0.5, 900 * s)
    local x = (W - w) / 2
    local fl, fo = font(23 * s), font(20 * s)
    local text = S.stage == "reply" and S.pick[1] or (S.stage == "line" and S.line or "")
    local _, lines = fl:getWrap(text, w - 40 * s)
    local lh = #lines * fl:getHeight()
    local opts = S.stage == "choices" and S.choices or {}
    local oh = 46 * s
    local h = 60 * s + lh + #opts * oh
    local y = H - h - 60 * s
    g.setColor(0.03, 0.035, 0.04, 0.85); g.rectangle("fill", x, y, w, h, 6 * s, 6 * s)
    g.setColor(0.93, 0.66, 0.24, 1); g.rectangle("fill", x, y, 4 * s, h)
    g.setFont(font(16 * s)); g.print(name:upper(), x + 20 * s, y + 14 * s)
    g.setFont(fl); g.setColor(1, 1, 1, 1); g.printf(text, x + 20 * s, y + 40 * s, w - 40 * s, "left")
    rows = {}
    local mx, my = love.mouse.getPosition()
    local oy = y + 46 * s + lh
    for i, o in ipairs(opts) do
        local r = { x + 10 * s, oy, w - 20 * s, oh - 6 * s }
        if mx >= r[1] and mx < r[1] + r[3] and my >= r[2] and my < r[2] + r[4] then S.hover = i end
        if S.hover == i then g.setColor(1, 1, 1, 0.1); g.rectangle("fill", r[1], r[2], r[3], r[4], 4 * s, 4 * s) end
        g.setFont(fo)
        g.setColor(0.93, 0.66, 0.24, 1); g.print(tostring(i), x + 24 * s, oy + 10 * s)
        g.setColor(1, 1, 1, S.hover == i and 1 or 0.85); g.print(o[1], x + 56 * s, oy + 10 * s)
        rows[i] = r
        oy = oy + oh
    end
end)

return M
