-- Данные модов «по сохранению»: у каждого сохранения игры — свои, новая игра начинается с чистого листа.
--
--   local st = bp.state.get("car_thief", { job = nil, picks = 0 })   -- таблица этого мода (одна и та же до
--   st.job = { … }                                                   -- перезапуска состояния Lua); менять поля
--                                                                    -- как обычно — ядро запишет её само
--   bp.state.save()        -- записать сейчас (необязательно: ядро пишет при каждом сохранении игры)
--
-- Ядро знает файл текущего сохранения (host.save_path(): хуки vital.dll!lsmSaveFile / lsmLoadFile) и при
-- сохранении игры (событие "game_saving") пишет таблицы всех модов в bp-lua/save/state_<имя файла>.lua. После
-- загрузки (состояние Lua создаётся заново) — читает их обратно. Новая игра — путь пустой, данных нет.
-- Что должно быть общим для всех игр (настройки, место NPC), храните как раньше — love.filesystem.
-- Значения: числа, строки, true/false и таблицы из них (ключи — строки или числа; без циклов).
local M = {}

local data = nil          -- { [ключ мода] = таблица }
local loaded_from = nil   -- путь сохранения, из которого прочитаны данные

local function file_of(path)
    if not path or path == "" then return nil end
    local name = path:gsub("^.*[\\/]", ""):gsub("[^%w%._%-]", "_")
    return "state_" .. name .. ".lua"
end

local function current_path() return host and host.save_path and host.save_path() or "" end

local function load()
    if data then return data end
    data = {}
    loaded_from = current_path()
    local f = file_of(loaded_from)
    local chunk = f and love and love.filesystem and love.filesystem.load(f)
    if chunk then
        local ok, t = pcall(chunk)
        if ok and type(t) == "table" then data = t
        else log.warn("[bp.state] " .. f .. ": " .. tostring(t)) end
    end
    return data
end

-- ---------------------------------------------------------------- запись в Lua
local function ser(v, ind, seen)
    local tv = type(v)
    if tv == "number" then
        if math.type(v) == "integer" then return tostring(v) end
        if v ~= v or v == math.huge or v == -math.huge then return "0" end
        return ("%.17g"):format(v)
    elseif tv == "string" then return ("%q"):format(v)
    elseif tv == "boolean" then return tostring(v)
    elseif tv == "table" then
        if seen[v] then return "nil" end
        seen[v] = true
        local keys = {}
        for k in pairs(v) do
            local tk = type(k)
            if tk == "string" or tk == "number" then keys[#keys + 1] = k end
        end
        table.sort(keys, function(a, b)
            if type(a) == type(b) then return a < b end
            return type(a) == "number"
        end)
        local parts, pad = {}, ind .. "  "
        for _, k in ipairs(keys) do
            local val = v[k]
            local tval = type(val)
            if tval == "number" or tval == "string" or tval == "boolean" or tval == "table" then
                local key = type(k) == "string" and k:match("^[%a_][%w_]*$") and k or ("[" .. ser(k, "", seen) .. "]")
                parts[#parts + 1] = pad .. key .. " = " .. ser(val, pad, seen)
            end
        end
        seen[v] = nil
        if #parts == 0 then return "{}" end
        return "{\n" .. table.concat(parts, ",\n") .. "\n" .. ind .. "}"
    end
    return "nil"
end
M.serialize = function(v) return ser(v, "", {}) end

function M.get(key, defaults)
    local d = load()
    local t = d[key]
    if type(t) ~= "table" then t = {}; d[key] = t end
    if defaults then for k, v in pairs(defaults) do if t[k] == nil then t[k] = v end end end
    return t
end

-- записать данные в файл сохранения path (по умолчанию — текущего)
function M.save(path)
    path = path or current_path()
    local f = file_of(path)
    if not f or not love or not love.filesystem then return false end
    local d = load()
    if events and events.emit then events.emit("state_saving", path) end   -- модам: обновить свои таблицы
    love.filesystem.write(f, "return " .. ser(d, "", {}) .. "\n")
    loaded_from = path
    return true
end
function M.path() return current_path() end

if events and events.on then
    events.on("game_saving", function(path) M.save(path) end)
    -- другое сохранение или новая игра без перезапуска состояния Lua (ResetOnNewGame=0): перечитать
    events.on("game_loading", function() data = nil end)
    events.on("launch", function() if current_path() == "" then data = nil end end)
end

return M
