-- Файлы ресурсов сервера (bp.mpres, M4 res-delivery; docs/multiplayer/SPEC-res-delivery.md).
--
-- Сервер шлёт "__reslist" — запущенные ресурсы с файлами для клиента (shared, client, files из meta.lua: путь,
-- размер, SHA-256) в порядке запуска. Чего нет в кэше (rescache, ядро: plugins/bp-lua/cache/res/<sha256>), качается
-- по одному файлу: "__resget"(номер, sha, смещение = длина .part — докачка), куски RES_CHUNK (канал 2) пишутся сразу
-- на диск, каждые 256 КБ "__resack"(принято всего) — сервер держит окно 1 МБ. Файл докачан — проверка хэша
-- (rescache.finish); не сошёлся — заново (2 попытки), потом ресурс — с ошибкой.
-- Все файлы ресурса есть — событие "mp_resource_ready"(имя, { [путь] = файл в кэше }, ресурс из списка);
-- "__resstop" / пропал из списка — "mp_resource_stop"(имя). Их берёт client-runtime (скрипты ресурса).
-- Прогресс — полоса внизу экрана. Консоль: MPRES.
local M = {}

M.ACK_EVERY = 256 * 1024
M.STALL = 15                 -- с без кусков — запросить снова с места обрыва
M.RETRIES = 2

local res = {}               -- [имя] = { name, version, files, shared, client, ready, failed, need = {sha=true} }
local order = {}             -- имена в порядке сервера
local queue = {}             -- { {sha, size, res, path}, … } — что качать
local cur = nil              -- { id, sha, size, got, res, path, t, tries }
local next_id = 1
local recv_total = 0         -- принято байт за соединение (для __resack)
local acked = 0
local tries = {}             -- [sha] = неудачных проверок хэша
local cache_ready = false
local stats = { files = 0, bytes = 0, cached = 0, failed = 0, t0 = nil }

local function clock() return love and love.timer and love.timer.getTime() or os.clock() end
local function online() return bp.mp and bp.mp.state() == "online" end

local function ensure_cache()
    if cache_ready or not rescache then return cache_ready end
    local root = love and love.filesystem and love.filesystem.getSource and love.filesystem.getSource()
    if not root or root == "" then return false end
    local ok, err = pcall(rescache.dir, root .. "\\cache\\res")
    if not ok then log.error("[mpres] кэш: " .. tostring(err)); return false end
    cache_ready = true
    return true
end

local function files_map(r)
    local m = {}
    for _, f in ipairs(r.files) do m[f.path] = rescache.path(f.sha256) end
    return m
end

local function check_ready(r)
    if r.ready or r.failed or next(r.need) then return end
    r.ready = true
    log.info(("[mpres] ресурс %s %s: файлы готовы (%d)"):format(r.name, r.version or "", #r.files))
    events.emit("mp_resource_ready", r.name, files_map(r), r)
end

local function stop_res(name, why)
    local r = res[name]
    if not r then return end
    res[name] = nil
    for i = #queue, 1, -1 do if queue[i].res == name then table.remove(queue, i) end end
    if cur and cur.res == name then cur = nil end
    log.info(("[mpres] ресурс %s: %s"):format(name, why))
    if r.ready then events.emit("mp_resource_stop", name) end
end

local function request(item)
    local part = rescache.partial(item.sha)
    if part > item.size then rescache.drop(item.sha); part = 0 end
    cur = { id = next_id, sha = item.sha, size = item.size, got = part, res = item.res, path = item.path, t = clock() }
    next_id = (next_id % 0x7FFFFFFF) + 1
    bp.mp.trigger("__resget", cur.id, cur.sha, part)
    stats.t0 = stats.t0 or clock()
    if part > 0 then log.info(("[mpres] %s/%s: докачка с %d из %d байт"):format(item.res, item.path, part, item.size)) end
end

local function file_done(ok, err)
    local c = cur
    cur = nil
    local r = res[c.res]
    if ok then
        stats.files = stats.files + 1
        tries[c.sha] = nil
        -- тот же файл может быть нужен нескольким ресурсам
        for _, rr in pairs(res) do
            if rr.need[c.sha] then rr.need[c.sha] = nil; check_ready(rr) end
        end
        return
    end
    tries[c.sha] = (tries[c.sha] or 0) + 1
    log.error(("[mpres] %s/%s: %s (попытка %d)"):format(c.res, c.path, tostring(err), tries[c.sha]))
    rescache.drop(c.sha)
    if tries[c.sha] <= M.RETRIES and r then
        table.insert(queue, 1, { sha = c.sha, size = c.size, res = c.res, path = c.path })
    elseif r then
        r.failed = true
        stats.failed = stats.failed + 1
        log.error(("[mpres] ресурс %s: файл %s не скачан — ресурс не запускается"):format(c.res, c.path))
    end
end

local function ack(force)
    if force or recv_total - acked >= M.ACK_EVERY then
        acked = recv_total
        bp.mp.trigger("__resack", recv_total)
    end
end

-- кусок RES_CHUNK: B тип, u32 номер, I8 смещение, байты
function M._on_chunk(data)
    local _, id, off, pos = string.unpack("<BI4I8", data)
    local c = cur
    if not c or id ~= c.id then return end
    local n = #data - pos + 1
    if off ~= c.got then return end                       -- не тот кусок (старая передача) — пропустить
    if n > 0 then
        local ok, err = rescache.write(c.sha, off, data:sub(pos))
        if not ok then file_done(false, err); return end
    elseif off == 0 then
        rescache.write(c.sha, 0, "")                      -- пустой файл
    end
    c.got = c.got + n
    c.t = clock()
    recv_total = recv_total + n
    stats.bytes = stats.bytes + n
    ack(false)
    if c.got >= c.size then
        ack(true)
        file_done(rescache.finish(c.sha))
    end
end

require("bp.mp.client").on("__reslist", function(list)
    if type(list) ~= "table" or not ensure_cache() then return end
    local seen = {}
    order = {}
    for _, e in ipairs(list) do
        if type(e) == "table" and type(e.name) == "string" and type(e.files) == "table" then
            seen[e.name] = true
            order[#order + 1] = e.name
            local old = res[e.name]
            local same = old and old.version == e.version and #old.files == #e.files
            if same then
                for i, f in ipairs(e.files) do if old.files[i].sha256 ~= f.sha256 then same = false end end
            end
            if not same then
                if old then stop_res(e.name, "обновлён на сервере") end
                local r = { name = e.name, version = e.version or "", files = {}, shared = e.shared or {}, client = e.client or {},
                            need = {} }
                for _, f in ipairs(e.files) do
                    local sha = type(f.sha256) == "string" and f.sha256:lower() or ""
                    if #sha == 64 and type(f.path) == "string" then
                        r.files[#r.files + 1] = { path = f.path, size = math.tointeger(f.size) or 0, sha256 = sha }
                        if rescache.has(sha) then
                            stats.cached = stats.cached + 1
                        elseif not r.need[sha] then
                            r.need[sha] = true
                            local queued = cur and cur.sha == sha
                            for _, q in ipairs(queue) do if q.sha == sha then queued = true end end
                            if not queued then queue[#queue + 1] = { sha = sha, size = math.tointeger(f.size) or 0, res = r.name, path = f.path } end
                        end
                    end
                end
                res[e.name] = r
                local need = 0
                for _ in pairs(r.need) do need = need + 1 end
                log.info(("[mpres] ресурс %s %s: файлов %d, скачать %d"):format(r.name, r.version, #r.files, need))
                check_ready(r)
            end
        end
    end
    for name in pairs(res) do if not seen[name] then stop_res(name, "нет в списке сервера") end end
end)
require("bp.mp.client").on("__resstop", function(name)
    if type(name) == "string" then stop_res(name, "остановлен на сервере") end
end)

events.on("frame", function()
    if not online() then return end
    if cur and clock() - cur.t > M.STALL then
        log.info(("[mpres] %s/%s: нет данных %d с — запрос заново"):format(cur.res, cur.path, M.STALL))
        local item = cur
        cur = nil
        request(item)
        return
    end
    if not cur and #queue > 0 then request(table.remove(queue, 1)) end
end)

events.on("mp_status", function(st)
    if st == "online" then return end
    -- соединение пропало: всё заново при следующем входе (недокачанное останется в .part — докачка)
    for name in pairs(res) do stop_res(name, "нет соединения") end
    res, order, queue, cur, recv_total, acked = {}, {}, {}, nil, 0, 0
    stats.t0 = nil
end)

-- ---------------------------------------------------------------- прогресс
local font
-- состояние связи (раньше показывал мод mp_chat; чат теперь — ресурс сервера и до входа его ещё нет)
local lost_reason, lost_t = nil, 0
events.on("mp_status", function(st, reason)
    if st == "off" and reason then lost_reason, lost_t = tostring(reason), clock() end
    if st == "online" then lost_reason = nil end
end)
events.on("draw", function()
    if not love or not love.graphics or not bp.mp then return end
    local st = bp.mp.state()
    if st == "connecting" or (st == "off" and lost_reason and clock() - lost_t < 8) then
        local g = love.graphics
        g.reset()
        local _, H = g.getDimensions()
        local s = H / 1080
        font = font or love.graphics.newFont(18)
        g.setFont(font)
        g.setColor(1, 0.8, 0.3, 1)
        g.print(st == "connecting" and ("Подключение к серверу… " .. tostring(bp.mp.reason() or ""))
            or ("Нет связи с сервером: " .. lost_reason), 24 * s, 154 * s)
    end
end)
events.on("draw", function()
    if not online() or (not cur and #queue == 0) or not love or not love.graphics then return end
    local g = love.graphics
    g.reset()
    local W, H = g.getDimensions()
    local s = H / 1080
    local left = 0
    for _, q in ipairs(queue) do left = left + q.size end
    if cur then left = left + (cur.size - cur.got) end
    local done = stats.bytes
    local total = done + left
    local frac = total > 0 and done / total or 0
    local el = stats.t0 and math.max(clock() - stats.t0, 0.1) or 1
    local speed = done / el
    local w, h = math.min(W * 0.6, 900 * s), 54 * s
    local x, y = (W - w) / 2, H - h - 120 * s
    font = font or love.graphics.newFont(18)
    g.setColor(0.03, 0.035, 0.04, 0.85); g.rectangle("fill", x, y, w, h, 6 * s, 6 * s)
    g.setColor(0.93, 0.66, 0.24, 1); g.rectangle("fill", x + 10 * s, y + h - 16 * s, (w - 20 * s) * frac, 8 * s)
    g.setColor(1, 1, 1, 1)
    g.setFont(font)
    local name = cur and (cur.res .. "/" .. cur.path) or ""
    g.print(("Загрузка ресурсов: %s  —  %.1f / %.1f МБ, %.1f МБ/с, файлов осталось %d"):format(name, done / 1048576,
        total / 1048576, speed / 1048576, #queue + (cur and 1 or 0)), x + 12 * s, y + 8 * s)
end)

-- ---------------------------------------------------------------- API
function M.ready(name) local r = res[name]; return r and r.ready or false end
function M.resources() return res, order end
function M.stats() return stats end

console.register("MPRES", function()
    local out = { ("кэш: %s; скачано файлов %d (%.1f МБ), из кэша %d, ошибок %d, в очереди %d%s"):format(
        cache_ready and "есть" or "нет", stats.files, stats.bytes / 1048576, stats.cached, stats.failed, #queue,
        cur and (", качается " .. cur.res .. "/" .. cur.path .. (" %d/%d"):format(cur.got, cur.size)) or "") }
    for _, name in ipairs(order) do
        local r = res[name]
        if r then
            local need = 0
            for _ in pairs(r.need) do need = need + 1 end
            out[#out + 1] = ("%s %s: файлов %d, не хватает %d — %s"):format(name, r.version, #r.files, need,
                r.ready and "готов" or r.failed and "ОШИБКА" or "качается")
        end
    end
    return table.concat(out, "\n")
end)

return M
