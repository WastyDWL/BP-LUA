-- Текстуры движка игры из Lua: найти по имени файла, прочитать пиксели, заменить своей картинкой, вернуть оригинал.
-- Замена работает на уровне D3D: везде, где игра рисует этой текстурой (окна, HUD, мир), рисуется картинка мода
-- в её собственном размере (UV те же, поэтому картинка должна повторять раскрой оригинала). Память движка не меняется.
--
--   local t = bp.texture.find("hud\menudetail.tga")   -- { file, name, material, slot, w, h, format, levels }
--   local img = bp.texture.read(t)                      -- ImageData (love.image): getPixel/setPixel/mapPixel…
--   img:mapPixel(function(x, y, r, g, b, a) return r * 0.5, g * 0.5, b * 0.5, a end)
--   bp.texture.write(t, img)                            -- ImageData любого размера (можно крупнее оригинала)
--   bp.texture.write("hud\menudetail.tga", "ui/menudetail.png")   -- или файл из папки мода
--   bp.texture.restore(t)                               -- вернуть как было
--
-- Изменения живут до выхода из игры; при перезагрузке скриптов (F5, новая игра) ядро само возвращает оригиналы —
-- мод применяет их заново в love.load. Текстуры загружаются движком не сразу: bp.texture.find вернёт nil, пока
-- материала нет, — пробуйте позже (bp.texture.when_ready) или сразу bp.texture.keep(файл, картинка): заменит, как
-- только текстура появится. Выгрузку/подгрузку текстуры движком ядро отслеживает само — замена держится.
-- bp.texture.hits(t) — сколько раз игра выбирала текстуру для рисования после замены (проверка, что она в деле).
-- Форматы: A8R8G8B8, X8R8G8B8, R5G6B5, X1R5G5B5, A1R5G5B5, A4R4G4B4, DXT1/3/5 (сжатие делает ядро).
local T = {}

function T.available() return gametex ~= nil and gametex.available() end

-- Список материалов с текстурами: часть имени файла или материала (без регистра), например "hud\\"
function T.list(part) return gametex and gametex.list(part or "") or {} end
-- All loaded/discovered colour layers (1-based), including layered and
-- terrain materials. Each entry can be passed directly to read/write/restore.
-- Older cores keep their primary-layer behavior as a compatibility fallback.
function T.list_layers(part)
    if not gametex then return {} end
    return (gametex.list_layers or gametex.list)(part or "")
end

-- Запись о текстуре по имени файла ("hud\menudetail.tga", можно с "textures\\" и "/") или nil
function T.find(file)
    if not gametex then return nil end
    if type(file) == "table" then return file end
    return gametex.find(file)
end

local function need(t)
    local e = T.find(t)
    if not e then error("bp.texture: текстура не найдена (ещё не загружена?): " .. tostring(t), 3) end
    return e
end

-- Пиксели текстуры игры (уровень 0, без замены) -> ImageData
function T.read(t) return gametex.read(need(t).slot) end
-- То же, что read: текстура игры не меняется
function T.original(t) return gametex.original(need(t).slot) end
-- Заменить ImageData или файлом картинки (путь — как у love.image.newImageData: папка мода, game:…)
function T.write(t, img)
    local e = need(t)
    if type(img) == "string" then img = love.image.newImageData(img) end
    return gametex.write(e.slot, img)
end
function T.restore(t) local e = T.find(t); return e ~= nil and gametex.restore(e.slot) end
-- Число, которое меняется при выгрузке/подгрузке текстуры движком (0 — текстуры сейчас нет)
function T.stamp(t) local e = T.find(t); return e and gametex.stamp(e.slot) or 0 end
-- Трассировка: какие текстуры игра выбирает для рисования за frames кадров (по умолчанию 30). fn(список) получит
-- { {ptr, count, order, w, h, format, rendertarget, slot, file}, … } в порядке первого появления в кадре;
-- slot/file — если текстура из таблицы материалов движка (slot = -1 — своя текстура игры вне таблицы).
-- Записи списка можно передавать в T.read_traced / T.write_traced / T.restore_traced.
local tracing
function T.trace(frames, fn)
    gametex.trace(frames or 30)
    tracing = fn
end
events.on("frame", function()
    if not tracing then return end
    local list = gametex.traced()
    if list then
        local fn = tracing
        tracing = nil
        local ok, err = pcall(fn, list)
        if not ok then log.error("bp.texture.trace: " .. tostring(err)) end
    end
end)
function T.read_traced(e) return gametex.read_ptr(e.ptr) end
function T.write_traced(e, img)
    if type(img) == "string" then img = love.image.newImageData(img) end
    return gametex.write_ptr(e.ptr, img)
end
function T.restore_traced(e) return gametex.restore_ptr(e.ptr) end
-- Сохранить все текстуры из трассировки в PNG (папка save ядра): <prefix>_NN_WxH_слот_файл.png; вернёт строки-описания
function T.dump(list, prefix)
    prefix = prefix or "texture_trace"
    local lines = {}
    for _, e in ipairs(list) do
        local name = ("%03d_%dx%d_%s_%s"):format(e.order, e.w, e.h, e.slot >= 0 and ("s" .. e.slot) or "x",
            (e.file ~= "" and e.file or (e.rendertarget and "rt" or "tex")):gsub("[%c%p]", "_"))
        local ok, img = pcall(T.read_traced, e)
        if ok then
            local ok2, err = pcall(img.encode, img, "png", prefix .. "_" .. name .. ".png")
            if not ok2 then name = name .. "  (не записан: " .. tostring(err) .. ")" end
        else
            name = name .. "  (не прочитан: " .. tostring(img) .. ")"
        end
        lines[#lines + 1] = ("%s  count=%d format=%s ptr=%X"):format(name, e.count, e.format, e.ptr)
    end
    return lines
end

-- Image текстуры игры для love.graphics.draw — без копирования, всегда текущая (движок может её пересоздать).
-- Подходит и для текстур, которые игра рисует сама (FULLMAP — карта, bp.map). Пока текстуры нет, ничего не рисует.
function T.image(t) return love.graphics._gameImage(need(t).slot) end
-- Подготовить текстуру, как движок перед рисованием: обычная подгрузится, процедурная (FULLMAP — карта)
-- перерисуется. Нужно, если текстуру рисует мод (bp.texture.image), а не движок своим материалом.
function T.prepare(t, a1) return gametex.prepare(need(t).slot, a1 or 1) end

-- Середина пикселей цвета (r, g, b 0..255, ± tol) в прямоугольнике текстуры игры -> x, y, число (nil, nil, 0 — нет)
function T.find_color(t, r, g, b, tol, x, y, w, h) return gametex.find_color(need(t).slot, r, g, b, tol, x, y, w, h) end

-- Сколько раз игра выбирала замену для рисования (-1 — замены нет)
function T.hits(t) local e = T.find(t); return e and gametex.hits(e.slot) or -1 end

-- Вызвать fn(запись), как только текстура появится у движка (проверка раз в полсекунды, до timeout секунд)
local waiting = {}
function T.when_ready(file, fn, timeout)
    waiting[#waiting + 1] = { file = file, fn = fn, until_t = love.timer.getTime() + (timeout or 120), next_t = 0 }
end
events.on("frame", function()
    if #waiting == 0 then return end
    local now = love.timer.getTime()
    for i = #waiting, 1, -1 do
        local w = waiting[i]
        if now >= w.next_t then
            w.next_t = now + 0.5
            local e = T.available() and T.find(w.file)
            if e then
                table.remove(waiting, i)
                local ok, err = pcall(w.fn, e)
                if not ok then log.error("bp.texture.when_ready(" .. w.file .. "): " .. tostring(err)) end
            elseif now > w.until_t then
                table.remove(waiting, i)
                log.warn("bp.texture: текстура так и не появилась: " .. w.file)
            end
        end
    end
end)

-- Заменить текстуру своей картинкой, как только движок её загрузит, и держать замену (вернуть — k.stop()).
-- img — ImageData или путь; on_apply(запись, сколько_текстур) — по желанию. Возвращает { stop = fn(restore?) }.
local kept = {}
function T.keep(file, img, on_apply)
    if type(img) == "string" then img = love.image.newImageData(img) end
    local k = { file = file, img = img, on_apply = on_apply, stamp = nil, entry = nil, next_t = 0, failed = false }
    function k.stop(restore)
        for i, x in ipairs(kept) do if x == k then table.remove(kept, i) break end end
        if restore ~= false and k.entry and k.stamp then gametex.restore(k.entry.slot) end
        k.stamp = nil
    end
    kept[#kept + 1] = k
    return k
end
events.on("frame", function()
    if #kept == 0 or not T.available() then return end
    local now = love.timer.getTime()
    for _, k in ipairs(kept) do
        if not k.entry then                              -- поиск по таблице материалов — не чаще раза в полсекунды
            if now >= k.next_t then k.next_t = now + 0.5; k.entry = T.find(k.file) end
        end
        if k.entry and not k.stamp and now >= k.next_t then
            local st = gametex.stamp(k.entry.slot)
            k.next_t = now + 0.5
            if st ~= 0 then
                k.stamp = st
                local ok, n = pcall(gametex.write, k.entry.slot, k.img)
                if ok then
                    k.failed = false
                    if k.on_apply then pcall(k.on_apply, k.entry, n) end
                else
                    k.stamp = nil                        -- повторить через полсекунды
                    if not k.failed then                 -- одна ошибка в журнал, без потока сообщений
                        k.failed = true
                        log.error("bp.texture.keep(" .. k.file .. "): " .. tostring(n))
                    end
                end
            end
        end
    end
end)

return T
