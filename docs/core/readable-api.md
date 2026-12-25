# BP-Lua: понятный API для модов

Lua остаётся языком игровых модификаций. Rust обслуживает ядро. Новичкам не требуется обращаться к памяти игры или знать названия экспортов DLL.

```lua
local bp = require("bp")

events.on("init", function()
    log.info("Мой мод запущен")
end)

events.on("frame", function()
    if not bp.player.is_alive() then return end
    local x, y, z = bp.player.get_position_meters()
    local speed = bp.vehicle.get_speed_kmh() -- nil, если нет транспорта
end)
```

Функции, работающие с игроком, следует вызывать после загрузки мира; в меню игрок ещё может отсутствовать.

| Функция | Назначение |
|---|---|
| `bp.player.get_money()` | Деньги игрока |
| `bp.player.add_money(amount)` | Изменить сумму денег |
| `bp.player.get_health()` | Общее здоровье |
| `bp.player.get_position_meters()` | X, Y, Z в метрах или nil |
| `bp.entity.find_by_id(id)` | Найти объект по идентификатору |
| `bp.entity.get_position(entity)` | X, Y, Z в игровых единицах (100 = 1 метр) |
| `bp.entity.get_name(entity)` | Название объекта |
| `bp.vehicle.get_speed_kmh(vehicle)` | Скорость в км/ч; без аргумента — текущий транспорт |
| `bp.inventory.get_items(owner)` | Содержимое инвентаря |
| `bp.time.set_time(hour, minute)` | Установить игровое время |
| `bp.dialog.select_choice(index)` | Выбрать вариант открытого диалога |

Оригинальные короткие имена продолжают работать. Для расширенного доступа к движку перегрузка `bp.game.sideGetEnemyCount__i(1)` также доступна под именем `bp.game.sideGetEnemyCount_with_integer(1)`. Это не новые функции движка, а более читаемые названия тех же сигнатур. Низкоуровневый доступ остаётся расширенным инструментом, не основным API.

## Слои материалов

[bp.texture.list_layers](../texture-layers.md) — перечисление цветовых слоёв LAYERED/TERRAIN и подмена конкретной загруженной текстуры. Новый кандидат ядра; опубликованный RC1 ещё содержит только старое перечисление.
