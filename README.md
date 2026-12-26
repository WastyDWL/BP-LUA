# BP-LUA

<img src="assets/bp-lua.png" width="88" alt="BP-LUA">

BP-LUA — ASI-плагин для **Xenus: Точка кипения**, который позволяет писать моды на Lua. Плагин использует оригинальный движок игры. Инфраструктура Lua-модов частично перенесена на Rust; большая часть взаимодействия с движком пока реализована на C++. Через него можно менять HUD и игровые окна, создавать персонажей, диалоги и задания, работать с инвентарём, транспортом и событиями игры.

## Скачать и установить

**[Скачать установщик BP-LUA 0.1.0 RC2 (EXE)](https://github.com/WastyDWL/BP-LUA/releases/download/v0.1.0-rc.2/BP-LUA-Setup-0.1.0-rc.2.exe)**

1. Запустите установщик и укажите папку с `XENUS.EXE`.
2. Отметьте моды, которые хотите установить. Экспериментальные моды находятся отдельно.
3. Нажмите «Установить». В конце можно открыть GitHub для просмотра обновлений и модов.
4. Запустите Xenus.

Ядро, ASI-загрузчик, Lua-библиотеки и песочница включены. Установщик сохраняет настройки, моды, сохранения и резервные копии заменяемых файлов. Отдельно устанавливать Lua не нужно.

[ZIP-архив для ручной установки](https://github.com/WastyDWL/BP-LUA/releases/download/v0.1.0-rc.2/BP-LUA-0.1.0-rc.2-Windows-x86.zip).

RC2 — предварительная версия для Windows x86 и одиночной игры. Исправляет ошибку завершения игровых заданий и несовместимость адресов мыши Steam/SDK; владельцам RC1 рекомендуется обновить ядро. [Описание исправлений и проверок](docs/rc2-hotfix.md). Совместимость с произвольными изменёнными DLL и Proton ещё не подтверждена.

> **RC3 Experimental:** [отдельный экспериментальный релиз](https://github.com/WastyDWL/BP-LUA/releases/tag/v0.1.0-rc.3-experimental) для проверки совместимости Steam, SDK/Gold, «Большой войны» и «Легенды жива». Тестируйте на копии; RC2 остаётся рекомендованным релизом. [Описание и матрица проверок](docs/rc3-compatibility.md).

> **RC4 Experimental:** [исправление сворачивания и разворачивания](https://github.com/WastyDWL/BP-LUA/releases/tag/v0.1.0-rc.4-experimental) · [девлог и проверки](docs/focus-recovery.md). RC2 остаётся рекомендованным релизом.

## Моды

| Название | Что делает |
|---|---|
| [GTA V HUD](https://github.com/WastyDWL/BP-LUA/releases/download/v0.1.0-rc.1/BP-LUA-GTA-HUD-0.1.0-rc.1.zip) | Миникарта, состояние игрока, колесо оружия, настройка прицела и диалоги. |
| [Modern UI](https://github.com/WastyDWL/BP-LUA/releases/download/v0.1.0-rc.1/BP-LUA-Modern-UI-0.1.0-rc.1.zip) | Новые окна инвентаря, миссий, карты, торговли и других игровых меню. |
| [Gunplay](https://github.com/WastyDWL/BP-LUA/releases/download/v0.1.0-rc.1/BP-LUA-Gunplay-0.1.0-rc.1.zip) | Хитмаркеры и обновлённая стрельба. |

[Скачать все три мода одним архивом](https://github.com/WastyDWL/BP-LUA/releases/download/v0.1.0-rc.1/BP-LUA-Official-Mods-0.1.0-rc.1.zip).

## Экспериментальные моды

- [Cutscene Viewer 0.1.3](mods/experimental/cutscene_viewer) — RF2 и AVI, [API и примеры триггеров](https://wastydwl.github.io/BP-LUA/#cinematics).

- [Рэгдолл](https://github.com/WastyDWL/BP-LUA/releases/download/ragdoll-experimental-v0.1.0/BP-LUA-Ragdoll-Experimental.zip) — физическое падение погибших персонажей. Отключён по умолчанию в ядре; архив включает отдельный мод для активации.
- [Угонщик и отмычки](mods/experimental/car_thief) — задания на доставку машин и вскрытие замков.
- [Угон транспорта с водителем](mods/experimental/carjack) — отдельная механика взаимодействия с водителем.

Эти моды не входят в официальный набор.

## Для модмейкеров

- [Документация BP-LUA](https://wastydwl.github.io/BP-LUA/) — справочник API, параметры функций и примеры из реальных модов.
- [BP-LUA Compiler](https://github.com/WastyDWL/BP-LUA-Compiler/releases) — редактор Lua-модов с автодополнением Lua, BP-LUA и встроенного LÖVE, проектами и живой проверкой кода. [Руководство по редактору](https://github.com/WastyDWL/BP-LUA-Compiler/blob/main/docs/usage.md).
- [Сборка ядра из исходников](docs/BUILD.md).
- [Из чего состоит ядро и что ещё переносится на Rust](docs/ARCHITECTURE.md).

F12 — перезагрузка Lua-модов, F10 — переключение GTA HUD. Если старая конфигурация ещё использует F10 для перезагрузки, укажите `ReloadKey=0x7B` в `plugins/bp-lua/bp-lua.ini`. Низкоуровневые игровые вызовы имеют разные статусы проверки; перед использованием смотрите описание в справочнике.

Игровые ресурсы, сохранения и файлы Xenus в комплект не входят. ASI-загрузчик — [Ultimate ASI Loader](https://github.com/ThirteenAG/Ultimate-ASI-Loader), лицензия MIT.
