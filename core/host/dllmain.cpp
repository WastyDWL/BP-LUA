// bp-lua.asi — Lua-ядро для модов Boiling Point (Xenus). Загружается ASI-загрузчиком (например, Ultimate ASI Loader).
//
// Раскладка рядом с .asi:
//   bp-lua.asi
//   bp-lua.log            — журнал (создаётся)
//   bp-lua/bp-lua.ini     — необязательные настройки
//   bp-lua/lib/           — библиотека bp (генерируемое API), общие модули для require
//   bp-lua/mods/          — моды: <имя>/main.lua или <имя>.lua
#include "config.h"
#include "gfx.h"
#include "hooks.h"
#include "log.h"
#include "lua_host.h"
#include "platform.h"

#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#include <string>

#include "override.h"
#include "netfix.h"
#include "plrhook.h"
#include "clguard.h"
#include "crashlog.h"
#include "compat.h"

static volatile LONG g_started = 0;
static bp::Config g_cfg;

static DWORD WINAPI InitThread(LPVOID) {
    HMODULE pinned = nullptr;
    if (!GetModuleHandleExA(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_PIN,
                            reinterpret_cast<LPCSTR>(&InitThread), &pinned)) return 0;
    std::string dir  = bp::plat::module_dir();
    std::string root = dir + "\\bp-lua";
    bp::log_init((dir + "\\bp-lua.log").c_str());
    g_cfg = bp::load_config(root + "\\bp-lua.ini");
    bp::logf("bp-lua 0.1.0: старт, папка %s", dir.c_str());
    if (!bp::compat::preflight()) return 0;
    bp::gfx::install_safe_fullscreen(g_cfg.safe_fullscreen && !g_cfg.disable_gui);
    bp::netfix::report();
    bp::crashlog::install((dir + "\\bp-lua.log").c_str());   // падения: место и цепочка вызовов в журнал

    // Подмена файлов — как можно раньше: текстуры интерфейса движок грузит при запуске
    if (!g_cfg.disable_file_override) {
        for (int i = 0; i < 5000 && !GetModuleHandleA("vital.dll"); ++i) Sleep(1);
        if (bp::compat::known_loaded("vital.dll")) bp::fileov::install(root);
    }

    // game.dll загружает сам движок (vital.dll); ждём её появления
    DWORD t0 = GetTickCount();
    int tries = g_cfg.wait_game_seconds * 10;
    for (int i = 0; i < tries; ++i) {
        if (GetModuleHandleA("game.dll") && GetModuleHandleA("vital.dll")) break;
        Sleep(100);
    }
    if (!GetModuleHandleA("game.dll") || !GetModuleHandleA("vital.dll")) {
        bp::logf("game.dll или vital.dll не появились за %d с: плагин не активирован", g_cfg.wait_game_seconds);
        return 0;
    }
    bp::logf("game.dll=%p vital.dll=%p (ожидание %lu мс)", (void*)GetModuleHandleA("game.dll"),
             (void*)GetModuleHandleA("vital.dll"), (unsigned long)(GetTickCount() - t0));
    if (!bp::compat::verify_loaded_core()) { bp::fileov::stop_new_overrides(); return 0; }
    bp::netfix::install_netlog();
    bp::plrhook::install();       // t_player «чужих» игроков (куклы мультиплеера)
    bp::clguard::install();       // разбор пакетов клиента: номер сущности >= 4096 не роняет игру (P-06)
    bp::netfix::install_late();   // клиент на одном ПК с сервером: свободный порт (до включения сети)
    bp::netfix::report();
    Sleep(300);   // дать движку закончить инициализацию

    bp::gfx::set_root_dir(root);
    {
        char exe[MAX_PATH] = {};
        GetModuleFileNameA(nullptr, exe, MAX_PATH);
        std::string game = exe;
        size_t s = game.find_last_of("\\/");
        bp::gfx::set_game_dir(s == std::string::npos ? dir : game.substr(0, s));   // папка Xenus.exe
    }
    if (!bp::LuaHost::get().start(root, g_cfg, bp::hooks_providers())) {
        bp::logf("Lua-хост не запущен: игровые хуки скриптов не устанавливаются");
        return 0;
    }
    bp::hooks_install(g_cfg);
    return 0;
}

// Ядро — только в самой игре. ASI-загрузчик (dinput.dll в папке игры) грузит плагины и в RF2 Viewer,
// редакторы SDK (_levedit2, _qre…): там ядру делать нечего, а перехваты отрисовки им мешают.
static bool in_game_process() {
    char exe[MAX_PATH] = {};
    GetModuleFileNameA(nullptr, exe, MAX_PATH);
    const char* name = strrchr(exe, 92);              // последний '\'
    name = name ? name + 1 : exe;
    return _stricmp(name, "Xenus.exe") == 0;
}

static void StartOnce() {
    if (!in_game_process()) return;
    if (InterlockedCompareExchange(&g_started, 1, 0) != 0) return;
    if (bp::compat::known_loaded("xenus.exe")) bp::netfix::install_early();      // сразу, до WinMain: мьютекс «уже запущено» проверяется в его начале
    HANDLE h = CreateThread(nullptr, 0, InitThread, nullptr, 0, nullptr);
    if (h) CloseHandle(h); else InterlockedExchange(&g_started, 0);
}

// Вызывается ASI-загрузчиком
extern "C" __declspec(dllexport) void InitializeASI() { StartOnce(); }

BOOL APIENTRY DllMain(HMODULE hModule, DWORD reason, LPVOID reserved) {
    if (reason == DLL_PROCESS_ATTACH) {
        DisableThreadLibraryCalls(hModule);
        StartOnce();                      // на случай загрузчика, который не вызывает InitializeASI
    } else if (reason == DLL_PROCESS_DETACH && reserved == nullptr) {
        // Выгрузка через FreeLibrary: снимаем хуки. При завершении процесса (reserved != nullptr)
        // под loader lock ничего не освобождаем.
        if (g_started) {
            bp::crashlog::uninstall();
            bp::hooks_shutdown();
            bp::LuaHost::get().stop();
        }
    }
    return TRUE;
}
