# Сборка BP-LUA из исходников

Игрокам сборка не нужна: [установщик EXE](https://github.com/WastyDWL/BP-LUA/releases/download/v0.1.0-rc.1/BP-LUA-Setup-0.1.0-rc.1.exe) или [готовый RC1 с ASI Loader и Lua](https://github.com/WastyDWL/BP-LUA/releases/download/v0.1.0-rc.1/BP-LUA-0.1.0-rc.1-Windows-x86.zip).

Ядро рассчитано на Windows x86 (32-битную игру). BP-LUA — гибридный проект. Rust обрабатывает часть инфраструктуры: жизненный цикл Lua-модов, события, конфигурацию и управление ресурсами. C++ пока реализует значительную часть взаимодействия с движком: хуки, Lua C API, вызовы нативных функций, Direct3D 9 и игровые подсистемы. Полный перенос на Rust не завершён.

## Инструменты

- Visual Studio Build Tools с компонентом «Разработка классических приложений на C++», MSVC x86 и Windows SDK.
- CMake 3.15 или новее.
- Rust через rustup: `rustup target add i686-pc-windows-msvc`.

## Сборка

В x86 Native Tools Command Prompt из корня репозитория:

```bat
cmake -S . -B build -A Win32 -DBP_BUILD_TESTS=ON
cmake --build build --config Release --target bp-lua bp-lua-sandbox bp-lua-files bp-host-tests
ctest --test-dir build -C Release --output-on-failure
```

Если используется NMake вместо генератора Visual Studio, выполните:

```bat
cmake -S . -B build -G "NMake Makefiles" -DCMAKE_BUILD_TYPE=Release -DBP_BUILD_TESTS=ON
cmake --build build --target bp-lua bp-lua-sandbox bp-lua-files bp-host-tests
ctest --test-dir build --output-on-failure
```

Скопируйте `bp-lua.asi` из `build/Release/` (Visual Studio) или `build/` (NMake) и папку `build/bp-lua/` в каталог `plugins/` игры с ASI-загрузчиком. `bp-lua-sandbox.exe` предназначен для проверки интерфейсов.

```text
XENUS.EXE
plugins/
  bp-lua.asi
  bp-lua/
    bp-lua.ini
    lib/
    mods/
      hello/
        main.lua
```

F12 — горячая перезагрузка Lua, F10 — переключение GTA HUD. Официальные моды включаются отдельно, экспериментальные не активированы автоматически.

## Данные и права

Репозиторий не включает исполняемые файлы игры, её ресурсы, ASI-загрузчик, персональные сохранения и журналы. Modern UI генерирует тематические атласы локально из вашей копии игры (см. [инструкцию](../mods/README-official.md)). Компоненты Lua, MinHook, ENet и stb находятся в `third_party/` вместе с их лицензиями.

Сетевые моды, отдельный сервер и лаунчер не входят в эту открытую подборку; внутренние сетевые интерфейсы, необходимые для сборки ядра, сохранены, но не заявляются официально поддерживаемыми.

## Сборка архивов официальных модов

После локальной генерации оформления Modern UI выполните:

```powershell
python tools/package_official_mods.py build/packages
```

Скрипт подготовит отдельные ZIP-моды и общий официальный комплект в `build/packages/archives/`. Экспериментальный `carjack` в этот комплект не входит. RC1 ядра доступен в Releases; длительная игровая обкатка продолжается.
