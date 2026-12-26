> Ветка RC3: экспериментальный установщик. Для обычной установки используйте опубликованный RC2.

# BP-LUA Setup

Самостоятельный установщик Windows на Rust/Win32. Встраивает готовые файлы ядра RC3 EXPERIMENTAL, официальный ASI Loader и выбранные пользовательские моды. Не зависит от Python или PowerShell при запуске.

## Сборка

Скачайте архивы RC3 EXPERIMENTAL (ядро) и RC1 (официальные моды) (`BP-LUA-0.1.0-rc.3-experimental-Windows-x86.zip`, GTA HUD, Modern UI, Gunplay) и `BP-LUA-Ragdoll-Experimental.zip` в одну папку. Из корня репозитория запустите:

```powershell
python tools/prepare_setup_payload.py "D:\Downloads\BP-LUA"
```

Скрипт сверяет SHA-256 опубликованных архивов и готовит локальную папку payload. Исходные игровые файлы не нужны. В x86 Native Tools Command Prompt:

```bat
cd installer-rust
set RUSTFLAGS=-C target-feature=+crt-static
cargo build --release --target i686-pc-windows-msvc
```

Результат `target/i686-pc-windows-msvc/release/bp-lua-setup.exe`. Windows SDK нужен для встраивания иконки и манифеста.

Установщик проверяет наличие `XENUS.EXE`, не требует Steam, не устанавливает ядро в произвольную папку, сохраняет настройки и резервные копии изменяемых файлов. Экспериментальные моды не выбраны по умолчанию. При разработке можно проверять установку в тестовую папку через `--install-to <папка> --mods gta_hud,modern_ui`.
