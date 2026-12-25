-- Монитор памяти: 32-битной игре доступно ~4 ГБ адресов; кончились — игра молча закрывается (без краша и окна).
-- Раз в EVERY с — строка «[mem]» в журнал: сколько занимает процесс, сколько из них Lua, размеры контейнеров ядра,
-- и что выросло с прошлого раза. Адресов занято больше WARN — предупреждение на экране.
-- Консоль: MEM — сейчас; MEM gc — собрать мусор Lua.
local M = {}

local EVERY = 60              -- с
local WARN = 0.85             -- доля адресного пространства
local t, last, warned = 0, nil, false

local function snapshot()
    local s = {}
    local ok, p = pcall(mem.process)
    if ok and p then for k, v in pairs(p) do s[k] = v end end
    s.lua_mb = collectgarbage("count") / 1024
    local ok2, c = pcall(pose and pose.core_stats)
    if ok2 and c then for k, v in pairs(c) do s[k] = v end end
    return s
end

local function fmt(s, prev)
    local function d(k, unit)
        if not prev or not prev[k] or not s[k] then return "" end
        local v = s[k] - prev[k]
        if math.abs(v) < (unit and 0.5 or 1) then return "" end
        return ("(%+.0f)"):format(v)
    end
    return ("процесс %.0f МБ%s (адресов %.0f из %.0f МБ%s), Lua %.1f МБ%s; тел %s%s, скелетов %s%s (моделей %s%s), " ..
        "буферов mem.alloc %s%s, дескрипторов %s%s, GDI %s, USER %s")
        :format(s.private_mb or -1, d("private_mb", 1), s.virtual_mb or -1, s.virtual_total_mb or -1, d("virtual_mb", 1),
        s.lua_mb, d("lua_mb", 1), tostring(s.bodies), d("bodies"), tostring(s.skel), d("skel"), tostring(s.skel_models),
        d("skel_models"), tostring(s.lua_allocs), d("lua_allocs"), tostring(s.handles), d("handles"), tostring(s.gdi), tostring(s.user))
end

events.on("frame", function(dt)
    t = t + (dt or 0)
    if t < EVERY then return end
    t = 0
    local s = snapshot()
    log.info("[mem] " .. fmt(s, last))
    last = s
    if s.virtual_mb and s.virtual_total_mb and s.virtual_mb > s.virtual_total_mb * WARN then
        if not warned then
            warned = true
            log.warn(("[mem] адресов занято %.0f из %.0f МБ — игра скоро закроется сама: сохранись"):format(s.virtual_mb, s.virtual_total_mb))
            if bp.message then pcall(bp.message, "Память игры почти кончилась — сохранись", false) end
        end
    else
        warned = false
    end
end)

function M.snapshot() return snapshot() end

console.register("MEM", function(args)
    if (args or ""):lower():match("gc") then
        local before = collectgarbage("count")
        collectgarbage("collect")
        return ("Lua: %.1f -> %.1f МБ"):format(before / 1024, collectgarbage("count") / 1024)
    end
    return fmt(snapshot(), last)
end)

return M
