#pragma once
#include <string>
#include <vector>

namespace bp {

// bp-lua.ini лежит в папке bp-lua рядом с .asi. Все ключи необязательны.
struct Config {
    int  reload_vk            = 0x79;   // клавиша перезагрузки скриптов, 0x79 = F10, 0 = выключена
    bool disable_frame_hook   = false;  // не хукать gameNewFrame (события "frame" не будут приходить)
    bool disable_console_hook = false;  // не хукать gameConParseCmd (свои консольные команды не работают)
    bool disable_event_hooks  = false;  // не хукать gameLaunch / gameLoad / gameSave / hpObjectDestroyed
    bool disable_hud_hooks    = false;  // не трогать родной HUD (hud.* не работает)
    bool disable_file_override = false; // не подменять файлы игры из папок override
    bool disable_gui          = false;  // не хукать Present/Reset (love.graphics и ui не работают)
    int  log_first_calls      = 3;      // сколько первых вызовов каждого хука писать в лог (диагностика потоков)
    int  wait_game_seconds    = 60;     // сколько ждать появления game.dll
    bool lua_unsafe_os        = false;  // оставить os.execute / io.popen и т.п. (по умолчанию убраны)
    bool reset_on_new_game    = true;
    bool safe_fullscreen      = true; // requested exclusive mode becomes borderless windowed on known renderers
    int callback_instruction_budget = 5000000; // 0 = выключить; защита от бесконечных циклов Lua
    int load_instruction_budget = 30000000;
    // Для песочницы: свои папки библиотеки и модов (пусто — <корень>/lib и <корень>/mods)
    std::string lib_dir;
    bool explicit_mod_paths = false;  // пустой явный список означает «без модов», а не автопоиск
    std::vector<std::string> mod_paths;   // папка мода (с main.lua) или файл .lua — каждая
    std::vector<std::string> extra_mods;  // всегда загружаются последними (интерфейс песочницы)   // новая игра / загрузка сохранения — пересоздать Lua (состояние модов с нуля)
};

Config load_config(const std::string& ini_path);

} // namespace bp
