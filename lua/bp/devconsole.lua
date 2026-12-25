-- Консоль ядра: открывается клавишей «`» (под Esc, в русской раскладке «ё»; повторно на пустой строке или Esc —
-- закрыть).
--
--   команда модов или ядра (BPLUA_LIST, BPLUA_RELOAD, CARTHIEF here …) — console.run: сначала команды Lua,
--   иначе строка уходит в консоль игры;
--   = выражение   — вычислить Lua и показать результат (= bp.player.money());
--   lua код       — выполнить Lua (print внутри пишет сюда);
--   help, clear   — справка, очистить экран.
--
-- Enter — выполнить, ↑/↓ — история (сохраняется в devconsole_history.txt), Tab — дополнить имя команды,
-- PgUp/PgDn и колесо — прокрутка, Ctrl+V — вставить, Ctrl+L — очистить.
-- Всё, что моды печатают через console.print, тоже видно здесь (консоль заодно — журнал).
local M = {}
if type(love) ~= "table" or not love.graphics then return M end

local g = love.graphics
local OPEN_KEY = "`"         -- VK_OEM_3: клавиша под Esc (в любой раскладке)
local HISTORY_FILE = "devconsole_history.txt"
local MAX_LINES, MAX_HISTORY = 400, 100

local C = {
    bg = { 0.04, 0.05, 0.07, 0.88 }, edge = { 0.95, 0.72, 0.25, 0.9 }, input = { 0.10, 0.11, 0.14, 0.95 },
    text = { 0.90, 0.92, 0.95, 1 }, mute = { 0.55, 0.58, 0.64, 1 }, cmd = { 0.95, 0.78, 0.35, 1 },
    err = { 1.0, 0.42, 0.38, 1 }, ok = { 0.55, 0.9, 0.55, 1 },
}

local open = false
local lines = {}            -- { text, color }
local input, cur = "", 0    -- строка и позиция курсора (символов UTF-8 до курсора)
local history, hpos = {}, nil
local scroll = 0            -- строк от низа
local skip_text = 0         -- до этого времени не принимать textinput (символ самой клавиши открытия)
local was_captured = false
local blink = 0
local rep = { key = nil, t = 0 }

-- ------------------------------------------------------------------ строки UTF-8
local function ulen(s) return utf8 and utf8.len(s) or #s end
local function upos(s, n)        -- байт, с которого начинается символ n+1
    if n <= 0 then return 1 end
    return (utf8 and utf8.offset(s, n + 1)) or (#s + 1)
end
local function usub(s, a, b)     -- символы a..b (с 1)
    local i = upos(s, a - 1)
    local j = b and (upos(s, b) - 1) or #s
    return s:sub(i, j)
end

-- ------------------------------------------------------------------ вывод
local function push(text, color)
    for ln in (tostring(text) .. "\n"):gmatch("(.-)\r?\n") do
        lines[#lines + 1] = { ln, color or C.text }
    end
    while #lines > MAX_LINES do table.remove(lines, 1) end
    if scroll > 0 then scroll = scroll + 1 end
end
M.print = push

local function drain()
    if not console or not console.output then return end
    for _, s in ipairs(console.output()) do
        s = s:gsub("\n$", "")
        local low = s:lower()
        push(s, (low:find("error") or low:find("ошибк")) and C.err or C.text)
    end
end

-- ------------------------------------------------------------------ история
local function load_history()
    local fs = love.filesystem
    local data = fs and fs.read and fs.read(HISTORY_FILE)
    if type(data) ~= "string" then return end
    for ln in data:gmatch("[^\r\n]+") do history[#history + 1] = ln end
    while #history > MAX_HISTORY do table.remove(history, 1) end
end
local function save_history()
    local fs = love.filesystem
    if fs and fs.write then pcall(fs.write, HISTORY_FILE, table.concat(history, "\n") .. "\n") end
end

-- ------------------------------------------------------------------ выполнение
local function fmt(...)
    local n, out = select("#", ...), {}
    for i = 1, n do
        local v = select(i, ...)
        if type(v) == "table" then
            local parts, k = {}, 0
            for key, val in pairs(v) do
                k = k + 1
                if k > 12 then parts[#parts + 1] = "…"; break end
                parts[#parts + 1] = tostring(key) .. " = " .. tostring(val)
            end
            out[#out + 1] = "{ " .. table.concat(parts, ", ") .. " }"
        else
            out[#out + 1] = tostring(v)
        end
    end
    return table.concat(out, "\t")
end

local function run_lua(code, expr)
    local env = setmetatable({ print = function(...) push(fmt(...)) end }, { __index = _G, __newindex = _G })
    local chunk, err
    if expr then chunk = load("return " .. code, "=console", "t", env) end
    if not chunk then chunk, err = load(code, "=console", "t", env) end
    if not chunk then push(err, C.err); return end
    local res = table.pack(xpcall(chunk, debug.traceback))
    if not res[1] then push(res[2], C.err); return end
    if res.n > 1 then push(fmt(table.unpack(res, 2, res.n)), C.ok)
    elseif expr then push("nil", C.mute) end
end

local function command_names()
    local out = { "help", "clear", "lua", "BPLUA", "BPLUA_LIST", "BPLUA_RELOAD" }
    if console and console.list then
        local ok, t = pcall(console.list)
        if ok and type(t) == "table" then for _, n in ipairs(t) do out[#out + 1] = n end end
    end
    return out
end

local function help()
    push("Консоль ядра bp-lua", C.cmd)
    push("  КОМАНДА [аргументы]  — команда мода или ядра, иначе — консоль игры", C.mute)
    push("  = выражение          — вычислить Lua и показать результат", C.mute)
    push("  lua код              — выполнить Lua (print пишет сюда)", C.mute)
    push("  clear                — очистить экран", C.mute)
    push("  ↑/↓ история · Tab дополнить · PgUp/PgDn прокрутка · Esc закрыть", C.mute)
    push("Команды: " .. table.concat(command_names(), ", "), C.mute)
end

local function execute(line)
    line = line:gsub("^%s+", ""):gsub("%s+$", "")
    if line == "" then return end
    if history[#history] ~= line then
        history[#history + 1] = line
        while #history > MAX_HISTORY do table.remove(history, 1) end
        save_history()
    end
    push("> " .. line, C.cmd)
    scroll = 0
    local low = line:lower()
    if low == "clear" or low == "cls" then lines = {}; return end
    if low == "help" or low == "?" then help(); return end
    if line:sub(1, 1) == "=" then run_lua(line:sub(2), true); return end
    if low:sub(1, 4) == "lua " then run_lua(line:sub(5), false); return end
    if not console or not console.run then push("console.run недоступна", C.err); return end
    local ok, where = pcall(console.run, line)
    if not ok then push(where, C.err); return end
    drain()
    if where == "game" then push("(отправлено в консоль игры)", C.mute)
    elseif where == nil then push("Неизвестная команда (help — справка)", C.err) end
end

-- ------------------------------------------------------------------ открытие / закрытие
local function set_open(v)
    if v == open then return end
    open = v
    if v then
        was_captured = ui and ui.captured and ui.captured() or false
        if ui and ui.capture then ui.capture(true) end
        skip_text = (love.timer and love.timer.getTime() or os.clock()) + 0.15
        hpos, scroll = nil, 0
        if #lines == 0 then push("Консоль ядра bp-lua — help для справки, Esc — закрыть", C.mute) end
    else
        if ui and ui.capture then ui.capture(was_captured) end
        rep.key = nil
    end
end
M.toggle = function() set_open(not open) end
M.is_open = function() return open end

local function insert(text)
    local i = upos(input, cur)
    input = input:sub(1, i - 1) .. text .. input:sub(i)
    cur = cur + ulen(text)
    hpos = nil
end

local function complete()
    local word = input:match("^(%S*)$")
    if not word or word == "" then return end
    local found = {}
    for _, n in ipairs(command_names()) do
        if n:lower():sub(1, #word) == word:lower() then found[#found + 1] = n end
    end
    if #found == 1 then input = found[1] .. " "; cur = ulen(input)
    elseif #found > 1 then push(table.concat(found, "  "), C.mute) end
end

local function ctrl()
    local k = love.keyboard
    return k and k.isDown and (k.isDown("lctrl") or k.isDown("rctrl"))
end

local function edit_key(key)
    if key == "backspace" then
        if cur > 0 then input = usub(input, 1, cur - 1) .. usub(input, cur + 1); cur = cur - 1 end
    elseif key == "delete" then
        if cur < ulen(input) then input = usub(input, 1, cur) .. usub(input, cur + 2) end
    elseif key == "left" then cur = math.max(0, cur - 1)
    elseif key == "right" then cur = math.min(ulen(input), cur + 1)
    elseif key == "home" then cur = 0
    elseif key == "end" then cur = ulen(input)
    else return false end
    return true
end

local function keypressed(key)
    if not open then
        if key == OPEN_KEY and not (bp and bp.modal) then set_open(true); return true end
        return false
    end
    blink = 0
    if key == "escape" or (key == OPEN_KEY and input == "") then set_open(false); return true end
    if key == "return" or key == "kpenter" then
        local l = input
        input, cur, hpos = "", 0, nil
        execute(l)
    elseif key == "up" then
        if #history > 0 then
            hpos = math.max(1, (hpos or #history + 1) - 1)
            input = history[hpos]; cur = ulen(input)
        end
    elseif key == "down" then
        if hpos then
            hpos = hpos + 1
            if hpos > #history then hpos, input = nil, "" else input = history[hpos] end
            cur = ulen(input)
        end
    elseif key == "tab" then complete()
    elseif key == "pageup" then scroll = scroll + 10
    elseif key == "pagedown" then scroll = math.max(0, scroll - 10)
    elseif key == "v" and ctrl() then
        local t = love.system and love.system.getClipboardText and love.system.getClipboardText()
        if t and t ~= "" then insert((t:gsub("[\r\n]+", " "))) end
    elseif key == "l" and ctrl() then lines = {}
    elseif edit_key(key) then rep.key, rep.t = key, 0.45
    end
    return true
end

-- Вызывается из bp.love раньше модов: true — событие забрала консоль, модам его не отдавать.
function M.grab(name, a, b, c, d)
    if name == "keypressed" then return keypressed(a) end
    if not open then return false end
    if name == "textinput" then
        local now = love.timer and love.timer.getTime() or os.clock()
        if now < skip_text then skip_text = 0; return true end
        if not ctrl() and a and a ~= "" then insert(a) end
        return true
    end
    if name == "keyreleased" then
        if rep.key == a then rep.key = nil end
        return true
    end
    if name == "wheelmoved" then
        scroll = math.max(0, scroll + (b or 0) * 3)
        return true
    end
    return name == "mousepressed" or name == "mousereleased"
end

-- Удалённая консоль (для отладки без клавиатуры): строки файла bp-lua/save/remote.txt выполняются как команды,
-- ответы дописываются в remote_out.txt; файл после выполнения очищается. «SHOT имя.bmp» — снимок экрана (ui.screenshot).
-- Несколько копий игры на одном ПК: у каждой свои файлы — remote_<pid процесса>.txt и, в мультиплеере,
-- remote_<ник>.txt (ответ — remote_out_<то же>.txt); общий remote.txt читает первая успевшая копия.
local REMOTE, REMOTE_OUT = "remote.txt", "remote_out.txt"
local remote_one              -- ниже
local remote_t = 0
local my_pid
local function remote_files()
    if my_pid == nil then
        local ok, info = pcall(mem.process)
        my_pid = ok and type(info) == "table" and info.pid or false
    end
    local list = { { REMOTE, REMOTE_OUT } }
    if my_pid then list[#list + 1] = { ("remote_%d.txt"):format(my_pid), ("remote_out_%d.txt"):format(my_pid) } end
    local ok, me = pcall(function() return bp.mp.state() ~= "off" and bp.mp.players()[bp.mp.me()] end)
    local nick = ok and me and me.name and me.name:gsub("[^%w_%-]", "_")
    if nick and nick ~= "" then list[#list + 1] = { ("remote_%s.txt"):format(nick), ("remote_out_%s.txt"):format(nick) } end
    return list
end
local function remote_poll(dt)
    remote_t = remote_t + (dt or 0)
    if remote_t < 0.25 then return end
    remote_t = 0
    for _, f in ipairs(remote_files()) do remote_one(f[1], f[2]) end
end
remote_one = function(REMOTE, REMOTE_OUT)
    local fs = love.filesystem
    local data = fs and fs.read and fs.read(REMOTE)
    if type(data) ~= "string" or not data:find("%S") then return end
    fs.write(REMOTE, "")
    local out = {}
    for ln in data:gmatch("[^\r\n]+") do
        local shot = ln:match("^%s*SHOT%s+(%S+)")
        if shot then
            local ok, p = pcall(ui.screenshot, shot)
            out[#out + 1] = "> " .. ln .. "\n" .. (ok and ("снимок: " .. tostring(p)) or tostring(p))
        else
            local n0 = #lines
            execute(ln)
            drain()
            local got = {}
            for i = n0 + 1, #lines do got[#got + 1] = lines[i][1] end
            out[#out + 1] = table.concat(got, "\n")
        end
    end
    local prev = fs.read(REMOTE_OUT)
    fs.write(REMOTE_OUT, (type(prev) == "string" and prev or "") .. table.concat(out, "\n") .. "\n")
end

function M.update(dt)
    drain()
    pcall(remote_poll, dt)
    if not open then return end
    blink = blink + dt
    if rep.key then                                      -- автоповтор Backspace, стрелок …
        local k = love.keyboard
        if k and k.isDown and not k.isDown(rep.key) then rep.key = nil
        else
            rep.t = rep.t - dt
            if rep.t <= 0 then edit_key(rep.key); rep.t = 0.035 end
        end
    end
end

-- ------------------------------------------------------------------ рисование
local fonts = {}
local function font(size)
    if fonts[size] then return fonts[size] end
    for _, n in ipairs({ "consola.ttf", "lucon.ttf", "cour.ttf", "segoeui.ttf" }) do
        local ok, f = pcall(g.newFont, n, size)
        if ok then fonts[size] = f; return f end
    end
    fonts[size] = g.newFont(size)
    return fonts[size]
end

function M.draw()
    if not open then return end
    g.reset()
    local W, H = g.getDimensions()
    local s = math.max(0.75, H / 1080)
    local f = font(math.floor(17 * s + 0.5))
    local lh = f:getHeight() + 2
    local ph = math.floor(H * 0.45)
    local pad = math.floor(14 * s)
    g.setColor(C.bg); g.rectangle("fill", 0, 0, W, ph)
    g.setColor(C.edge); g.rectangle("fill", 0, ph - 2, W, 2)
    g.setFont(f)
    -- строка ввода
    local ih = lh + 10
    local iy = ph - ih - pad / 2
    g.setColor(C.input); g.rectangle("fill", pad / 2, iy, W - pad, ih, 4, 4)
    local tx, ty = pad, iy + 5
    g.setColor(C.cmd); g.print(">", tx, ty)
    tx = tx + f:getWidth(">") + math.floor(8 * s)
    g.setColor(C.text); g.print(input, tx, ty)
    if blink % 1 < 0.55 then
        local cx = tx + f:getWidth(usub(input, 1, cur))
        g.rectangle("fill", cx, ty + 1, math.max(2, math.floor(2 * s)), lh - 4)
    end
    -- журнал
    local top, bottom = pad / 2, iy - 6
    local rows = math.max(1, math.floor((bottom - top) / lh))
    scroll = math.min(scroll, math.max(0, #lines - rows))
    local last = #lines - scroll
    g.setScissor(0, top, W, bottom - top)
    local y = bottom - lh
    for i = last, math.max(1, last - rows + 1), -1 do
        local l = lines[i]
        g.setColor(l[2]); g.print(l[1], pad, y)
        y = y - lh
    end
    g.setScissor()
    if scroll > 0 then
        g.setColor(C.mute)
        g.printf(("↑ ещё %d строк — PgDn"):format(scroll), 0, bottom - lh, W - pad, "right")
    end
end

load_history()
return M
