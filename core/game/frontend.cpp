// Меню мультиплеера вместо главного меню Xenus (как клиент MTA:SA поверх GTA SA). Спецификация:
// docs/multiplayer/FRONTEND-capability-map.md (модуль fe-shell).
//
// Xenus.exe (база 0x59000000, без ASLR):
//   0x59050D30 — кадр главного меню (зовёт обработчик кадра экрана меню 0x59051E1A): DrawBackgroundWithButtons,
//                пункты из GameData\menu.ini, kmMenuReadKey. Пока frontend.hide_native(true) — не вызывается: меню
//                игры не рисуется и не берёт клавиши, рисует Lua (bp.frontend).
//   ?NewGameChecked@@YAXXZ (экспорт, 0x5904E7E0) — «Новая игра»: GAME.INI, экран загрузки, map\world.map.
//                frontend.new_game() только ставит запрос: зовётся из перехвата кадра меню — там же, где её
//                зовёт родное меню (поток и состояние игры те же).
// Lua: frontend.menu_mode() (запуск ярлыком: BP_MPMENU=1 и новая игра ещё не начата), frontend.stash(строка) /
// frontend.unstash() — выбор меню через пересоздание Lua, frontend.native_open() / frontend.resume() — своё меню
// паузы вместо меню игры по Esc, frontend.available(), frontend.hide_native(вкл), frontend.native_frames() (кадров меню игры — для «мы в
// главном меню»), frontend.new_game(), frontend.quit() (закрыть окно игры), frontend.modes() -> {{w, h}, …} (режимы
// экрана для настроек), frontend.restart() — bp-launcher.exe --wait <pid> (дождётся выхода, применит
// save\mpsettings.ini к GAME.INI, снова Xenus.exe -mpmenu) и закрыть окно игры.
#include "frontend.h"
#include "compat.h"
#include "gfx.h"
#include "log.h"
#include "platform.h"

#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#include <algorithm>
#include <atomic>
#include <string>
#include <vector>
#include "MinHook.h"
#include "mh_batch.h"
#include "lua.h"
#include "lauxlib.h"

namespace bp::frontend {
namespace {

typedef void (__cdecl *Void_t)();
Void_t g_orig_menu = nullptr;
Void_t g_new_game = nullptr;
std::atomic<bool> g_hide{ false }, g_want_new_game{ false };
std::atomic<unsigned> g_frames{ 0 };
bool g_started = false;          // новая игра из меню уже начата — меню больше не нужно (до перезапуска процесса)
std::string g_stash;             // выбор в меню (сервер, ник) — переживает пересоздание Lua при новой игре

// Режим меню мультиплеера: bp-launcher.exe ставит переменную окружения BP_MPMENU=1. Не ключ командной строки:
// с любыми параметрами Xenus пропускает меню и сразу зовёт gameLaunch с картой из строки (без карты — пустой мир).
bool menu_env() {
    static int v = -1;
    if (v < 0) {
        char buf[8] = {};
        v = GetEnvironmentVariableA("BP_MPMENU", buf, sizeof buf) > 0 && buf[0] == '1';
    }
    return v != 0;
}

std::atomic<DWORD> g_last_menu{ 0 };   // GetTickCount последнего кадра меню игры (главного или паузы)

void __cdecl hook_menu() {
    ++g_frames;
    g_last_menu = GetTickCount();
    if (g_want_new_game.exchange(false) && g_new_game) {
        log_line("frontend: новая игра (Xenus!NewGameChecked) — вход на сервер");
        g_hide = false;
        g_started = true;
        g_new_game();
        return;
    }
    if (g_hide) return;                                 // меню игры не рисуется и не читает клавиши
    g_orig_menu();
}

int l_available(lua_State* L) { lua_pushboolean(L, g_orig_menu && g_new_game); return 1; }
int l_hide_native(lua_State* L) { g_hide = lua_toboolean(L, 1) != 0; return 0; }
int l_menu_mode(lua_State* L) { lua_pushboolean(L, menu_env() && !g_started && g_orig_menu && g_new_game); return 1; }
// запуск ярлыком и новая игра ещё не начата — без проверки перехвата: Lua стартует раньше frontend::install
// (подготовка меню во время загрузки игры)
int l_menu_launch(lua_State* L) { lua_pushboolean(L, menu_env() && !g_started); return 1; }
int l_stash(lua_State* L) {
    if (lua_isnoneornil(L, 1)) g_stash.clear();
    else { size_t n; const char* p = luaL_checklstring(L, 1, &n); g_stash.assign(p, n); }
    return 0;
}
int l_unstash(lua_State* L) { lua_pushlstring(L, g_stash.data(), g_stash.size()); return 1; }
// меню игры открыто сейчас (кадр меню был < 250 мс назад): пауза по Esc в игре — то же меню 0x59050D30
int l_native_open(lua_State* L) { lua_pushboolean(L, g_orig_menu && GetTickCount() - g_last_menu.load() < 250); return 1; }
// «Продолжить» из своего меню паузы: меню игры снова рисуется и получает Esc (WM_KEYDOWN) — его обработчик клавиш
// (Xenus 0x59052237: клавиша 0x1B) нажимает кнопку «Продолжить игру» (команда 998 в GameData\Menu.ini)
int l_resume(lua_State*) {
    g_hide = false;
    HWND w = (HWND)gfx::input_window();
    if (w) {
        PostMessageA(w, WM_KEYDOWN, VK_ESCAPE, 0x00010001);
        PostMessageA(w, WM_KEYUP, VK_ESCAPE, 0xC0010001);
    }
    return 0;
}
int l_native_frames(lua_State* L) { lua_pushinteger(L, g_frames.load()); return 1; }
int l_new_game(lua_State* L) {
    if (!g_new_game || !g_orig_menu) return luaL_error(L, "frontend.new_game: перехват меню не установлен");
    g_want_new_game = true;
    return 0;
}
int l_quit(lua_State*) {
    HWND w = (HWND)gfx::input_window();
    if (w) PostMessageA(w, WM_CLOSE, 0, 0);
    else PostQuitMessage(0);
    return 0;
}

int l_modes(lua_State* L) {
    lua_newtable(L);
    int n = 0;
    DEVMODEW dm = { };
    dm.dmSize = sizeof dm;
    std::vector<std::pair<int, int>> seen;
    for (DWORD i = 0; EnumDisplaySettingsW(nullptr, i, &dm); ++i) {
        int w = (int)dm.dmPelsWidth, h = (int)dm.dmPelsHeight;
        if (dm.dmBitsPerPel < 32 || w < 800 || h < 600) continue;
        bool dup = false;
        for (auto& p : seen) if (p.first == w && p.second == h) dup = true;
        if (dup) continue;
        seen.push_back({ w, h });
    }
    std::sort(seen.begin(), seen.end());
    for (auto& p : seen) {
        lua_createtable(L, 2, 0);
        lua_pushinteger(L, p.first); lua_rawseti(L, -2, 1);
        lua_pushinteger(L, p.second); lua_rawseti(L, -2, 2);
        lua_rawseti(L, -2, ++n);
    }
    return 1;
}
int l_restart(lua_State* L) {
    wchar_t path[MAX_PATH];
    GetModuleFileNameW(nullptr, path, MAX_PATH);
    std::wstring dir = path;
    dir = dir.substr(0, dir.find_last_of(L"\\/"));
    std::wstring exe = dir + L"\\bp-launcher.exe";
    std::wstring cmd = L"\"" + exe + L"\" --wait " + std::to_wstring(GetCurrentProcessId());
    STARTUPINFOW si = { sizeof si };
    PROCESS_INFORMATION pi = {};
    if (!CreateProcessW(exe.c_str(), &cmd[0], nullptr, nullptr, FALSE, 0, nullptr, dir.c_str(), &si, &pi)) {
        lua_pushboolean(L, 0);
        return 1;
    }
    CloseHandle(pi.hThread);
    CloseHandle(pi.hProcess);
    log_line("frontend: перезапуск через bp-launcher.exe --wait");
    l_quit(L);
    lua_pushboolean(L, 1);
    return 1;
}

} // namespace

void install() {
    HMODULE exe = GetModuleHandleA(nullptr);
    uintptr_t base = (uintptr_t)exe;
    g_new_game = (Void_t)GetProcAddress(exe, "?NewGameChecked@@YAXXZ");
    static const uint8_t want[] = { 0x81, 0xEC, 0xA0, 0x01, 0x00, 0x00, 0xFF, 0x15 };   // sub esp, 0x1A0; call [..]
    uint8_t head[sizeof want] = {};
    void* target = (void*)(base + 0x50D30);
    if (!g_new_game || !plat::safe_read((uintptr_t)target, head, sizeof head) || memcmp(head, want, sizeof want) != 0) {
        logf("frontend: кадр меню Xenus не опознан — меню мультиплеера недоступно");
        return;
    }
    if (!bp::compat::hook_target("xenus.exe","@frontend",reinterpret_cast<uintptr_t>(target))) return;
    if (MH_CreateHook(target, (void*)&hook_menu, (void**)&g_orig_menu) != MH_OK || bp::mh::enable(target) != MH_OK) {
        g_orig_menu = nullptr;
        logf("frontend: перехват кадра меню не установлен");
        return;
    }
    logf("frontend: кадр меню Xenus перехвачен (%p), NewGameChecked %p", target, (void*)g_new_game);
}

void open_lua(lua_State* L) {
    static const luaL_Reg f[] = {
        { "available", l_available }, { "hide_native", l_hide_native }, { "native_frames", l_native_frames },
        { "new_game", l_new_game }, { "quit", l_quit }, { "modes", l_modes }, { "restart", l_restart },
        { "menu_mode", l_menu_mode }, { "menu_launch", l_menu_launch }, { "native_open", l_native_open }, { "resume", l_resume }, { "stash", l_stash }, { "unstash", l_unstash },
        { nullptr, nullptr } };
    lua_newtable(L);
    luaL_setfuncs(L, f, 0);
    lua_setglobal(L, "frontend");
}

void reset() { g_hide = false; g_want_new_game = false; }

} // namespace bp::frontend
