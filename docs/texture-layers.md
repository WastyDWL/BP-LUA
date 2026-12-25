# Работа со слоями материалов

**Доступность:** исходники нового кандидата BP-LUA. Установщик 0.1.0 RC1, опубликованный 25 декабря, ещё не содержит нативного перечисления всех слоёв.

`bp.texture.list_layers(name_filter?)` возвращает таблицу записей. Фильтр необязателен: часть имени материала или файла, без учёта регистра. layer — номер цветового слоя начиная с 1; material — индекс материала, material_type — внутренний тип, file — имя текстуры, slot — индекс реальной текстуры D3D, w/h, changed и loaded описывают её состояние. Маска смешивания terrain не выдаётся как цветовой слой. До загрузки текстуры w/h могут отсутствовать.

bp.texture.get_list() показывает первый слой, bp.texture.list_layers() — все обнаруженные цветовые слои. При старом ядре Lua-обёртка возвращает прежний список, поэтому проверяйте наличие поля layer.

## Найти слои грунта
Поместите код в plugins/bp-lua/mods/material_probe/main.lua. При первом обновлении активной игры он выведет в журнал дополнительные слои, содержащие kir_gr_grass. Эта операция ничего не меняет.
```lua
local bp = require("bp")
local scanned = false
function love.update()
    if scanned or not bp.in_game() or not bp.texture.available() then return end
    scanned = true
    for _, layer in ipairs(bp.texture.list_layers("kir_gr_grass")) do
        if layer.layer and layer.layer > 1 then
            log.info(("material=%s layer=%d slot=%d file=%s"):format(
                layer.name, layer.layer, layer.slot, layer.file))
        end
    end
end
```

## Заменить только дополнительный слой покрытия
Создайте plugins/bp-lua/mods/my_snow/textures/snow.png (свою картинку) и следующий main.lua. Запись слоя передаётся непосредственно в write_image — не нужно повторно искать текстуру по имени первого слоя.
```lua
local bp = require("bp")
local changed, next_scan = {}, 0
function love.update()
    local now = love.timer.getTime()
    if not bp.in_game() or not bp.texture.available() or now < next_scan then return end
    next_scan = now + 2
    for _, layer in ipairs(bp.texture.list_layers("city2\\cty_plitka8")) do
        if layer.layer and layer.layer > 1 and layer.w and layer.h
            and not layer.changed and not changed[layer.slot] then
            local ok = pcall(bp.texture.write_image, layer, "mods/my_snow/textures/snow.png")
            if ok then changed[layer.slot] = layer end
        end
    end
end
events.on("shutdown", function()
    for _, layer in pairs(changed) do
        pcall(bp.texture.restore_original, layer)
    end
end)
```

Проверка раз в две секунды нужна, потому что текстуры загружаются по мере движения по карте. Проверка changed защищает подмены другого мода; таблица changed сохраняет только свои изменения. При выгрузке они восстанавливаются. Этот пример меняет текстуру в памяти; игровые файлы не меняются. Одна текстура может использоваться во многих материалах. Для подмен, требующих нативной загрузки PPR, нужен перезапуск игры.

## Что проверено
В Steam x86 с кандидатом ядра получено 3177 записей, включая 579 дополнительных цветовых слоёв; зимний мод использовал 54 поверхности. Шесть штатных тестов ядра прошли. Это подтверждает конкретные вызовы и отображение слоёв, но не является заявлением о полной стабильности будущего релиза.
