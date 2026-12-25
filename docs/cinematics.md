# Кат-сцены RF2 и AVI

Экспериментальный Cutscene Viewer 0.1.3 для BP-LUA RC1. Нужен установленный мод. Оригинальные AVI из заставок не импортируются.

[Скачать отдельный архив 0.1.3](https://wastydwl.github.io/BP-LUA/assets/BP-LUA-Cutscene-Viewer-0.1.3-test.zip).

## Установка
- RF2: зарегистрированная папка RF2/CUTSCENES/SCENE-ID с BP-LUA-SCENE.INI (SMID, Title, Audio).
- AVI: WMV3 800×600 или 640×480 / 25 FPS, PCM16, в AVI/BP-LUA/. Проверьте DISABLEAVIPLAYER=0.
- В одиночной игре NumPad − открывает каталог. Esc останавливает AVI, RF2 завершает родной менеджер.

## Справочник дополнения

- **bp.cinematics.list(kind) -> table | nil, reason** — Список зарегистрированных RF2 или AVI с результатом проверки. kind = «rf2» или «avi». Читает папки и заголовки; не вызывайте каждый кадр.
- **bp.cinematics.play_rf2(id) -> boolean, reason?** — Ставит в очередь RF2-сцену, зарегистрированную BP-LUA-SCENE.INI. ID без SCENE- или полное имя папки. Нативный вызов произойдёт на следующем кадре; SMID проверяется и загружается.
- **bp.cinematics.play_avi(filename) -> boolean, reason?** — Ставит в очередь AVI (WMV3) из AVI/BP-LUA/. При подготовке и показе приобретает собственную паузу мира и захват ввода; освобождает после окончания или Esc. true — принятие запроса, не завершение.
- **bp.cinematics.state() -> state, kind?, id?** — Текущее состояние: idle, menu, queued, loading или playing. Тип и ID возвращаются при подготовке и воспроизведении.
- **bp.cinematics.is_busy() -> boolean** — true, когда открыт каталог, есть очередь, подготовка или воспроизведение. Используйте перед созданием триггера.
- **bp.cinematics.stop_avi() -> boolean, reason?** — Отменяет ожидающий или текущий AVI. Только собственный просмотр, без остановки произвольной RF2-сцены.
- **bp.cinematics.status() -> string, boolean** — Текущее текстовое состояние и флаг ошибки (последняя диагностика просмотрщика).

## Нативный RF2 API ядра

Внутри безопасный просмотрщик проверяет cutscene.available(), состояние сюжета и загруженность SMID, при необходимости вызывает bp.game.mapLoadSM(smid), затем cutscene.play(id, smid, -1, 0). Последние аргументы — без телепорта к миссионной точке, проверенный режим. Сырой вызов без проверок может остановить игру. cutscene.play не запускает AVI и не возвращает подтверждение завершения. Пользуйтесь bp.cinematics.play_rf2 / play_avi для собственных триггеров.

## RF2: запустить игровую кат-сцену по клавише

**Куда поместить:** plugins/bp-lua/mods/my_scene_trigger/main.lua.

Запустить зарегистрированную нативную сцену одним вызовом из собственного мода. По однократному нажатию F6 мод проверяет активную игру, наличие просмотрщика и передаёт ID. Просмотрщик проверяет файлы, загружает SMID и запускает родной менеджер.

**Параметры:** VITAL_DEMO — пример ID. Замените на ID из вашей папки SCENE-VITAL_DEMO. Не указывайте CAMERА.RF2.

**Результат:** Камера, актёры, события и WAV воспроизводятся игровым движком; Esc — штатное завершение.

**Код Lua:**

~~~lua
local bp = require("bp")

function love.keypressed(key, scancode, isrepeat)
    if isrepeat or key ~= "f6" or not bp.in_game() then return end
    local api = bp.cinematics
    if not api then log.warn("Установите Cutscene Viewer 0.1.3"); return end
    if api.is_busy() then return end

    local ok, reason = api.play_rf2("VITAL_DEMO")
    if not ok then log.warn(reason) end
end
~~~

Требуется установленный экспериментальный Cutscene Viewer 0.1.3 и BP-LUA RC1. API вызван из отдельного тестового мода в песочнице; родное воспроизведение RF2 проверено в Xenus. Точные значения SMID относятся к вашему экспорту.

## AVI: открыть видеоролик по клавише

**Куда поместить:** plugins/bp-lua/mods/my_video_trigger/main.lua.

Добавить видеозаставку, которая проигрывается поверх игры, а мир на время просмотра приостанавливается. F7 передаёт имя AVI из AVI/BP-LUA. Мод проверяет заголовок, показывает загрузку, ставит мир на паузу, запускает декодер. После окончания или Esc восстанавливает управление и паузу.

**Параметры:** Intro.avi — имя вашего файла; WMV3 800×600/640×480, 25 FPS, PCM16 при наличии звука.

**Результат:** Полноценный видеоролик со звуком; в процессе просмотра симуляция приостановлена. Возврат true значит принятие запроса, не завершение ролика.

**Код Lua:**

~~~lua
local bp = require("bp")

function love.keypressed(key, scancode, isrepeat)
    if isrepeat or key ~= "f7" or not bp.in_game() then return end
    local api = bp.cinematics
    if not api then log.warn("Установите Cutscene Viewer 0.1.3"); return end
    if api.is_busy() then return end
    local ok, reason = api.play_avi("Intro.avi")
    if not ok then log.warn(reason) end
end
~~~

В песочнице проверена передача запроса из другого Lua-мода. В игре подтверждены запуск AVI из меню, 15 секунд и возврат состояния паузы; здоровье не менялось. Установите Cutscene Viewer 0.1.3, включите DISABLEAVIPLAYER=0 в GAME.INI при необходимости.

## Триггер зоны: запустить кат-сцену при входе игрока

**Куда поместить:** plugins/bp-lua/mods/zone_story/main.lua.

Создать одноразовый сюжетный триггер вокруг заданной точки карты без постоянного перезапуска сцены. Каждые 0.25 секунды читается позиция игрока в метрах. При входе в радиус 3 м запрашивается сцена; флаг fired ставится только при принятии запроса. Для AVI замените одну строку.

**Параметры:** X,Y,Z — координаты нужной точки в метрах; ID вашей RF2-сцены или имя AVI. Учебные координаты замените на реальные.

**Результат:** Локальный триггер срабатывает один раз за загрузку мода. Если другой ролик идёт, он не прерывается.

**Код Lua:**

~~~lua
local bp = require("bp")
local center = { x=100, y=5, z=100 } -- пример, замените
local radius = 3
local fired = false
local next_check = 0

events.on("frame", function()
    if fired or not bp.in_game() or not ui.gameplay() then return end
    local api = bp.cinematics
    if not api or api.is_busy() then return end
    local now = love.timer.getTime()
    if now < next_check then return end
    next_check = now + 0.25

    local x,y,z = bp.player.get_position_meters()
    if not x or not y or not z then return end
    local dx,dy,dz = x-center.x, y-center.y, z-center.z
    if dx*dx + dy*dy + dz*dz > radius*radius then return end

    local ok, reason = api.play_rf2("VITAL_DEMO")
    -- Для AVI: local ok, reason = api.play_avi("Intro.avi")
    if ok then fired = true
    else log.warn("Сцена: "..tostring(reason)); next_check=now+5 end
end)
~~~

Пример объясняет механику триггера; координаты условные. Для постоянного одноразового прохождения при загрузке сохранения используйте систему состояния мода. Удалите или измените fired только если нужен повтор.

## Проверка каталога и управление просмотром

**Куда поместить:** plugins/bp-lua/mods/scene_catalog/main.lua.

Понять, какие сцены увидел просмотрщик, готов ли каждый файл, и как остановить только собственный AVI. При первом кадре в игре читаются оба отдельных каталога. F8 пытается остановить AVI; RF2 при этом не останавливается принудительно.

**Параметры:** list('rf2' или 'avi') возвращает записи id, name, title, ready, error, duration (секунды), fps; state() возвращает состояние/тип/ID.

**Результат:** В журнале список сцен и причины ошибок; контролируемая остановка AVI. is_busy() учитывает также меню, очередь и подготовку.

**Код Lua:**

~~~lua
local bp = require("bp")
local printed = false
events.on("frame", function()
    local api = bp.cinematics
    if printed or not api or not bp.in_game() then return end
    printed = true
    for _, kind in ipairs({"rf2","avi"}) do
        for _, scene in ipairs(api.list(kind)) do
            log.info(kind.." "..scene.name.." — "
                ..(scene.ready and "готова" or tostring(scene.error)))
        end
    end
end)

function love.keypressed(key, scancode, isrepeat)
    local api = bp.cinematics
    if isrepeat or not api or key ~= "f8" then return end
    local state, kind, id = api.state()
    log.info(tostring(state).." "..tostring(kind).." "..tostring(id))
    if kind == "avi" then api.stop_avi() end
end
~~~

Не вызывайте list каждый кадр: он сканирует папки и заголовки. stop_avi() возвращает false, если AVI не запущен. Прямые вызовы API проверены в песочнице отдельно от нативной отрисовки.

## Проверка

В песочнице отдельный мод вызывает API и передаёт запросы RF2/AVI в обработчики. В реальной Xenus проверены старт RF2, AVI WMV3 15 секунд, 373 кадра, досрочная остановка Esc, пауза мира 2 → 0, неизменные показатели здоровья. Совместимость с произвольными сборками не гарантируется.
