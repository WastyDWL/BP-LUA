-- Предметы модов: свой «инвентарь» поверх инвентаря игры (новых предметов в базу игры мод добавить не может).
-- Окно инвентаря modern_ui показывает их вместе с предметами игры (картинка, название, описание, число).
--
--   bp.moditems.register("lockpick", { name = "Отмычка", desc = "…", icon = "lockpick.png",
--                                      price = 100 })   -- icon — путь картинки (ищется в папках модов)
--   bp.moditems.add("lockpick", 3);  bp.moditems.take("lockpick") -> true/false;  bp.moditems.count("lockpick")
--   bp.moditems.list() -> { {id, name, desc, icon, count, price}, … }  (только те, что есть: count > 0)
--
-- Описания хранятся в bp-lua/save/moditems.lua (общие: видны и модам, загруженным раньше регистрирующего),
-- количество — у каждого сохранения игры своё (bp.state): новая игра — предметов нет.
-- Событие "moditems_changed"(id, count) — после изменения.
local M = {}
local SAVE = "moditems.lua"
local data = nil          -- { items = { [id] = {name, desc, icon, price} } } — описания

local function load()
    if data then return data end
    data = { items = {} }
    local chunk = love and love.filesystem and love.filesystem.load(SAVE)
    if chunk then
        local ok, t = pcall(chunk)
        if ok and type(t) == "table" and type(t.items) == "table" then data.items = t.items end
    end
    return data
end
local function save()
    local parts = { "return { items = {\n" }
    for id, it in pairs(load().items) do
        parts[#parts + 1] = ("  [%q] = { name = %q, desc = %q, icon = %q, price = %d },\n"):format(
            id, it.name or id, it.desc or "", it.icon or "", math.floor(it.price or 0))
    end
    parts[#parts + 1] = "} }\n"
    if love and love.filesystem then love.filesystem.write(SAVE, table.concat(parts)) end
end
-- количество: { [id] = n } в данных текущего сохранения
local function counts()
    local st = bp.state.get("moditems")
    if type(st.counts) ~= "table" then st.counts = {} end
    return st.counts
end

function M.register(id, def)
    local it = load().items[id] or {}
    it.name, it.desc, it.icon, it.price = def.name or id, def.desc or "", def.icon or "", def.price or it.price or 0
    load().items[id] = it
    save()
    return it
end
function M.count(id) return counts()[id] or 0 end
function M.set(id, n)
    if not load().items[id] then error("bp.moditems: предмет «" .. tostring(id) .. "» не зарегистрирован", 2) end
    local c = math.max(0, math.floor(n))
    counts()[id] = c
    if events and events.emit then events.emit("moditems_changed", id, c) end
    return c
end
function M.add(id, n) return M.set(id, M.count(id) + (n or 1)) end
function M.take(id, n)
    n = n or 1
    if M.count(id) < n then return false end
    M.set(id, M.count(id) - n)
    return true
end
function M.info(id)
    local it = load().items[id]
    if not it then return nil end
    return { name = it.name, desc = it.desc, icon = it.icon, price = it.price, count = M.count(id) }
end
function M.list()
    local out = {}
    for id, it in pairs(load().items) do
        local n = M.count(id)
        if n > 0 then
            out[#out + 1] = { id = id, name = it.name, desc = it.desc, icon = it.icon, count = n, price = it.price }
        end
    end
    table.sort(out, function(a, b) return a.name < b.name end)
    return out
end
-- перечитать описания (если другой мод в этом же состоянии Lua уже поменял — данные общие, файл один)
function M.reload() data = nil; return load() end

return M
