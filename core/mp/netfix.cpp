// Сетевая игра на одном ПК (сервер + клиент): две помехи движка.
//  1. Xenus.exe (0x590582F0) создаёт мьютекс «XenusMutex»; если он уже есть — «The game is already running» и выход.
//     При сетевых ключах (-CTFSERVER / -CONNECT / -DEDICATED) имя мьютекса делается своим для процесса.
//  2. vital.dll udp-открытие (0x5503FC80, из protoSetActive) — bind на порт игры (15011); занят — сеть не включается.
//     У клиента (-CONNECT) при «порт занят» берётся следующий свободный: сервер отвечает на адрес отправителя.
//  3. vital.dll открывает архивы (gfStartLo, resource.qrc и др.) на чтение+запись с FILE_SHARE_READ: пока они открыты
//     первой копией, вторая не открывает их вовсе («'resource.qrc' not found or invalid file format»). При сетевых
//     ключах существующие файлы открываются с общим доступом на чтение и запись; занят — повтор только на чтение.
// Перехваты — через таблицы импорта, ставятся из DllMain (до WinMain игры), только при сетевых ключах.
#include "netfix.h"
#include "log.h"

#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <winsock2.h>
#include <windows.h>
#include "MinHook.h"
#include "lua_host.h"
#include "lua.h"
#include <string>
#include <cstring>
#include <cstdarg>
#include <cstdio>

namespace bp::netfix {
namespace {

bool g_net = false, g_client = false;
bool g_mutex_done = false, g_bind_done = false;
int g_files_patched = 0;
volatile LONG g_file_retries = 0;
void* g_cf_foreign = nullptr;   // в таблице стоял не kernel32!CreateFileA (чужой перехват) — его и зовём

using CreateMutexA_t = HANDLE(WINAPI*)(LPSECURITY_ATTRIBUTES, BOOL, LPCSTR);
using bind_t = int(PASCAL*)(SOCKET, const sockaddr*, int);
using CreateFileA_t = HANDLE(WINAPI*)(LPCSTR, DWORD, DWORD, LPSECURITY_ATTRIBUTES, DWORD, DWORD, HANDLE);
CreateMutexA_t o_create_mutex = nullptr;
bind_t o_bind = nullptr;

bool has_key(const std::string& cmd, const char* key) {
    std::string up = cmd;
    for (auto& c : up) c = (char)toupper((unsigned char)c);
    return up.find(key) != std::string::npos;
}

HANDLE WINAPI h_create_mutex(LPSECURITY_ATTRIBUTES sa, BOOL own, LPCSTR name) {
    if (name && strcmp(name, "XenusMutex") == 0) {
        char buf[64];
        wsprintfA(buf, "XenusMutex_net_%lu", GetCurrentProcessId());
        bp::logf("netfix: мьютекс XenusMutex -> %s (сетевая игра: второй экземпляр на этом ПК разрешён)", buf);
        return o_create_mutex(sa, own, buf);
    }
    return o_create_mutex(sa, own, name);
}

HANDLE share_open(CreateFileA_t real, LPCSTR name, DWORD access, DWORD share, LPSECURITY_ATTRIBUTES sa, DWORD disp,
                  DWORD flags, HANDLE tmpl) {
    if (disp != OPEN_EXISTING) return real(name, access, share, sa, disp, flags, tmpl);
    HANDLE h = real(name, access, share | FILE_SHARE_READ | FILE_SHARE_WRITE, sa, disp, flags, tmpl);
    if (h == INVALID_HANDLE_VALUE && GetLastError() == ERROR_SHARING_VIOLATION && (access & GENERIC_WRITE)) {
        h = real(name, GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE, sa, disp, flags, tmpl);
        if (h != INVALID_HANDLE_VALUE && InterlockedIncrement(&g_file_retries) <= 20)
            bp::logf("netfix: %s занят другой копией игры — открыт только на чтение", name ? name : "?");
    }
    return h;
}
// свой перехват на каждый модуль: исходные записи таблиц могут различаться (чужие перехваты)
constexpr int kFileMods = 5;
CreateFileA_t o_cf[kFileMods] = {};
template <int I>
HANDLE WINAPI h_cf(LPCSTR n, DWORD a, DWORD sh, LPSECURITY_ATTRIBUTES sa, DWORD d, DWORD f, HANDLE t) {
    return share_open(o_cf[I], n, a, sh, sa, d, f, t);
}
void* const k_cf_hooks[kFileMods] = { (void*)&h_cf<0>, (void*)&h_cf<1>, (void*)&h_cf<2>, (void*)&h_cf<3>, (void*)&h_cf<4> };

int PASCAL h_bind(SOCKET s, const sockaddr* addr, int len) {
    int r = o_bind(s, addr, len);
    if (r == 0 || !g_client || !addr || addr->sa_family != AF_INET || len < (int)sizeof(sockaddr_in)) return r;
    if (WSAGetLastError() != WSAEADDRINUSE) return r;
    sockaddr_in a;
    memcpy(&a, addr, sizeof(a));
    unsigned short base = ntohs(a.sin_port);
    for (int i = 1; i <= 32; ++i) {
        a.sin_port = htons((unsigned short)(base + i));
        if (o_bind(s, (const sockaddr*)&a, sizeof(a)) == 0) {
            bp::logf("netfix: порт %u занят (сервер на этом ПК) — клиент взял %u", base, base + i);
            return 0;
        }
    }
    bp::logf("netfix: порты %u..%u заняты — сеть клиента не откроется", base, base + 32);
    return r;
}

// Подмена в таблице импорта: запись, указывающая на target (имя или ординал — неважно)
bool patch_import(HMODULE mod, void* target, void* hook, void** orig) {
    if (!mod || !target) return false;
    BYTE* base = (BYTE*)mod;
    auto* nt = (IMAGE_NT_HEADERS*)(base + ((IMAGE_DOS_HEADER*)base)->e_lfanew);
    auto& dir = nt->OptionalHeader.DataDirectory[IMAGE_DIRECTORY_ENTRY_IMPORT];
    if (!dir.VirtualAddress) return false;
    bool done = false;
    for (auto* d = (IMAGE_IMPORT_DESCRIPTOR*)(base + dir.VirtualAddress); d->Name; ++d) {
        for (auto* t = (IMAGE_THUNK_DATA*)(base + d->FirstThunk); t->u1.Function; ++t) {
            if ((void*)t->u1.Function != target) continue;
            DWORD old;
            if (!VirtualProtect(&t->u1.Function, sizeof(void*), PAGE_READWRITE, &old)) continue;
            if (orig && !*orig) *orig = (void*)t->u1.Function;
            t->u1.Function = (ULONG_PTR)hook;
            VirtualProtect(&t->u1.Function, sizeof(void*), old, &old);
            done = true;
        }
    }
    return done;
}

// То же, но по имени импорта (адрес в таблице может быть переходником: слой совместимости, KERNELBASE)
bool patch_import_name(HMODULE mod, const char* fn, void* hook, void** orig) {
    if (!mod) return false;
    BYTE* base = (BYTE*)mod;
    auto* nt = (IMAGE_NT_HEADERS*)(base + ((IMAGE_DOS_HEADER*)base)->e_lfanew);
    auto& dir = nt->OptionalHeader.DataDirectory[IMAGE_DIRECTORY_ENTRY_IMPORT];
    if (!dir.VirtualAddress) return false;
    bool done = false;
    for (auto* d = (IMAGE_IMPORT_DESCRIPTOR*)(base + dir.VirtualAddress); d->Name; ++d) {
        if (!d->OriginalFirstThunk) continue;
        auto* names = (IMAGE_THUNK_DATA*)(base + d->OriginalFirstThunk);
        auto* t = (IMAGE_THUNK_DATA*)(base + d->FirstThunk);
        for (; names->u1.AddressOfData; ++names, ++t) {
            if (IMAGE_SNAP_BY_ORDINAL(names->u1.Ordinal)) continue;
            auto* ibn = (IMAGE_IMPORT_BY_NAME*)(base + names->u1.AddressOfData);
            if (strcmp((const char*)ibn->Name, fn) != 0 || (void*)t->u1.Function == hook) continue;
            DWORD old;
            if (orig && *orig && *orig != (void*)t->u1.Function) continue;   // в одном модуле — одна исходная
            if (orig) *orig = (void*)t->u1.Function;
            if (!VirtualProtect(&t->u1.Function, sizeof(void*), PAGE_READWRITE, &old)) continue;
            t->u1.Function = (ULONG_PTR)hook;
            VirtualProtect(&t->u1.Function, sizeof(void*), old, &old);
            done = true;
        }
    }
    return done;
}

void patch_files() {
    static bool seen[kFileMods] = {};
    const char* mods[kFileMods] = { nullptr, "vital.dll", "verender2.dll", "veloader.dll", "game.dll" };
    void* k = (void*)GetProcAddress(GetModuleHandleA("kernel32.dll"), "CreateFileA");
    for (int i = 0; i < kFileMods; ++i) {
        if (seen[i]) continue;
        HMODULE h = mods[i] ? GetModuleHandleA(mods[i]) : GetModuleHandleA(nullptr);
        if (!h) continue;
        seen[i] = true;
        if (patch_import_name(h, "CreateFileA", k_cf_hooks[i], (void**)&o_cf[i])) {
            ++g_files_patched;
            if ((void*)o_cf[i] != k) g_cf_foreign = (void*)o_cf[i];
        }
    }
}

// ---- сетевой журнал: консоль игры и надёжные сообщения (только при сетевом запуске)
using Printf_t = void(__cdecl*)(char*, ...);
Printf_t o_conprintf = nullptr, o_debugprintf = nullptr;
using ParseReliable_t = int(__cdecl*)(int, int, void*);   // (пакет, номер, отправитель)
ParseReliable_t o_parse_reliable = nullptr;
bool g_netlog_done = false;

void log_game_text(const char* tag, const char* fmt, va_list ap) {
    char buf[1024];
    vsnprintf(buf, sizeof(buf), fmt ? fmt : "", ap);
    size_t n = strlen(buf);
    while (n && (buf[n - 1] == 10 || buf[n - 1] == 13)) buf[--n] = 0;
    if (n) bp::logf("%s %s", tag, buf);
}
void __cdecl h_conprintf(char* fmt, ...) {
    char buf[1024];
    va_list ap; va_start(ap, fmt);
    vsnprintf(buf, sizeof(buf), fmt ? fmt : "", ap);
    va_end(ap);
    va_list ap2; va_start(ap2, fmt); log_game_text("[con]", fmt, ap2); va_end(ap2);
    o_conprintf((char*)"%s", buf);
}
void __cdecl h_debugprintf(char* fmt, ...) {
    char buf[1024];
    va_list ap; va_start(ap, fmt);
    vsnprintf(buf, sizeof(buf), fmt ? fmt : "", ap);
    va_end(ap);
    va_list ap2; va_start(ap2, fmt); log_game_text("[dbg]", fmt, ap2); va_end(ap2);
    o_debugprintf((char*)"%s", buf);
}
// game.dll!gameParseReliable(отправитель, номер сообщения, пакет) — надёжные сообщения между машинами
// Аргументы: (пакет t_netpacket*, номер сообщения, отправитель). Номера kBpMsgFirst..kBpMsgLast игра не использует
// (её — до 0xA1): это канал ядра. Сообщения в надёжном пакете идут подряд без длины — каждый обработчик дочитывает
// свои поля сам, и непрочитанные байты сбивают разбор следующих (игра падает). Поэтому у сообщений ядра первый байт —
// длина данных: Lua получает событие «netmsg» {id, packet, len}, отмечает t.consumed, остаток ядро пропускает.
constexpr int kBpMsgFirst = 0xF0, kBpMsgLast = 0xFE;
using NetReadByte_t = unsigned char(__cdecl*)(void*);
using NetReadSkip_t = void(__cdecl*)(void*, int);
NetReadByte_t p_net_read_byte = nullptr;
NetReadSkip_t p_net_read_skip = nullptr;
int __cdecl h_parse_reliable(int packet, int msg, void* from) {
    if (msg >= kBpMsgFirst && msg <= kBpMsgLast && p_net_read_byte && p_net_read_skip) {
        int len = p_net_read_byte((void*)(uintptr_t)packet);
        int consumed = 0;
        try {
            bp::LuaHost::get().fire_event_table("netmsg", [&](lua_State* L) {
                lua_pushinteger(L, msg); lua_setfield(L, -2, "id");
                lua_pushinteger(L, (lua_Integer)(unsigned)packet); lua_setfield(L, -2, "packet");
                lua_pushinteger(L, len); lua_setfield(L, -2, "len");
            }, [&](lua_State* L) {
                lua_getfield(L, -1, "consumed");
                if (lua_isinteger(L, -1)) consumed = (int)lua_tointeger(L, -1);
                lua_pop(L, 1);
            });
        } catch (...) { bp::log_line("исключение C++ в событии netmsg"); }
        if (consumed < 0 || consumed > len) consumed = len;     // прочитали больше — уже не поправить
        if (consumed < len) p_net_read_skip((void*)(uintptr_t)packet, len - consumed);
        return 1;
    }
    return o_parse_reliable(packet, msg, from);
}

// vital.dll!resGetString(номер, имя, данные): строки ресурсов. Группа 2 (номер & 0xFF0000 == 0x20000) — меню покупки
// сетевой игры: у раздела в «данных» — номера пунктов через запятую, у товара — «код,a,цена» (t_player::svNetBuy).
// Данные меню в ресурсах игры вырезаны (пустые) — Lua подставляет свои: событие «res_string» {id, name, data},
// обработчик меняет t.name / t.data.
using ResGetString_t = int(__cdecl*)(int, char*, char*);
ResGetString_t o_res_get_string = nullptr;
void copy_field(lua_State* L, const char* key, char* dst, size_t cap) {
    lua_getfield(L, -1, key);
    if (dst && lua_type(L, -1) == LUA_TSTRING) {
        size_t n = 0;
        const char* v = lua_tolstring(L, -1, &n);
        if (n >= cap) n = cap - 1;
        memcpy(dst, v, n);
        dst[n] = 0;
    }
    lua_pop(L, 1);
}
int __cdecl h_res_get_string(int id, char* name, char* data) {
    int r = o_res_get_string(id, name, data);
    if (((id >> 16) & 0xFF) != 2) return r;
    bool changed = false;
    try {
        bp::LuaHost::get().fire_event_table("res_string", [&](lua_State* L) {
            lua_pushinteger(L, id & 0xFFFF); lua_setfield(L, -2, "id");
            lua_pushinteger(L, (id >> 24) & 0xFF); lua_setfield(L, -2, "lang");
            if (name) { lua_pushstring(L, name); lua_setfield(L, -2, "name"); }
            if (data) { lua_pushstring(L, data); lua_setfield(L, -2, "data"); }
        }, [&](lua_State* L) {
            lua_getfield(L, -1, "changed");
            changed = lua_toboolean(L, -1) != 0;
            lua_pop(L, 1);
            if (!changed) return;
            copy_field(L, "name", name, 120);   // поле имени в пункте меню — 0x84 байта
            copy_field(L, "data", data, 250);
        });
    } catch (...) { bp::log_line("исключение C++ в событии res_string"); }
    return changed ? 1 : r;
}

// game.dll!buymenuCreate() — родное меню покупки (F3). Если Lua взяло магазин на себя (событие «buymenu_create»,
// t.cancel = true) — родное меню не создаётся вовсе (иначе оно успевает мелькнуть на кадр).
using VoidFn_t = void(__cdecl*)();
VoidFn_t o_buymenu_create = nullptr;
void __cdecl h_buymenu_create() {
    bool cancel = false;
    try { cancel = bp::LuaHost::get().fire_event_cancelable("buymenu_create", nullptr); }
    catch (...) { bp::log_line("исключение C++ в событии buymenu_create"); }
    if (!cancel) o_buymenu_create();
}

bool hook_export(HMODULE mod, const char* sym, void* detour, void** orig) {
    void* t = mod ? (void*)GetProcAddress(mod, sym) : nullptr;
    if (!t) { bp::logf("netfix: %s не найдена", sym); return false; }
    if (MH_CreateHook(t, detour, orig) != MH_OK || MH_EnableHook(t) != MH_OK) {
        bp::logf("netfix: перехват %s не встал", sym);
        return false;
    }
    return true;
}

} // namespace

void install_netlog() {
    if (!g_net || g_netlog_done) return;
    HMODULE vital = GetModuleHandleA("vital.dll"), game = GetModuleHandleA("game.dll");
    if (!vital || !game) return;
    g_netlog_done = true;
    MH_STATUS st = MH_Initialize();
    if (st != MH_OK && st != MH_ERROR_ALREADY_INITIALIZED) return;
    bool a = hook_export(vital, "?ConPrintf@@YAXPADZZ", (void*)&h_conprintf, (void**)&o_conprintf);
    bool b = hook_export(vital, "?DebugPrintf@@YAXPADZZ", (void*)&h_debugprintf, (void**)&o_debugprintf);
    p_net_read_byte = (NetReadByte_t)GetProcAddress(vital, "?netReadByte@@YAEPAUt_netpacket@@@Z");
    p_net_read_skip = (NetReadSkip_t)GetProcAddress(vital, "?netReadSkip@@YAXPAUt_netpacket@@H@Z");
    bool c = hook_export(game, "gameParseReliable", (void*)&h_parse_reliable, (void**)&o_parse_reliable);
    hook_export(game, "?buymenuCreate@@YAXXZ", (void*)&h_buymenu_create, (void**)&o_buymenu_create);
    bool d = hook_export(vital, "?resGetString@@YAHHPAD0@Z", (void*)&h_res_get_string, (void**)&o_res_get_string);
    bp::logf("netfix: меню покупки (resGetString) %s", d ? "перехвачено" : "НЕ перехвачено");
    bp::logf("netfix: сетевой журнал — консоль %s, отладка %s, надёжные сообщения %s", a ? "да" : "нет",
             b ? "да" : "нет", c ? "да" : "нет");
}

void install_early() {
    std::string cmd = GetCommandLineA();
    g_client = has_key(cmd, "-CONNECT");
    // -mp адрес — клиент своего сервера bp-server.exe (одиночная игра): тоже может быть второй копией на этом ПК
    g_net = g_client || has_key(cmd, "-CTFSERVER") || has_key(cmd, "-DEDICATED") || has_key(cmd + " ", "-MP ");
    // запуск ярлыком «Boiling Point Multiplayer» (bp-launcher: BP_MPMENU=1, без ключей) — тот же клиент bp-server:
    // без общего доступа к файлам вторая копия на этом ПК не открывала файл, занятый первой (CreateFileA -> -1), и
    // vital!gfCacheFile падал в gfReadStart на пустом описателе (2026-10-19, звук диалога при двух копиях)
    char env[8] = {};
    if (GetEnvironmentVariableA("BP_MPMENU", env, sizeof env) > 0 && env[0] == '1') g_net = true;
    if (!g_net) return;
    if (!g_mutex_done) {
        void* t = (void*)GetProcAddress(GetModuleHandleA("kernel32.dll"), "CreateMutexA");
        g_mutex_done = patch_import(GetModuleHandleA(nullptr), t, (void*)&h_create_mutex, (void**)&o_create_mutex);
    }
    patch_files();
    install_late();
}

void install_late() {
    if (g_net) patch_files();
    if (!g_client || g_bind_done) return;
    HMODULE vital = GetModuleHandleA("vital.dll"), ws = GetModuleHandleA("wsock32.dll");
    if (!vital || !ws) return;
    void* t = (void*)GetProcAddress(ws, "bind");
    g_bind_done = patch_import(vital, t, (void*)&h_bind, (void**)&o_bind);
    if (!g_bind_done) {   // wsock32!bind — переходник на ws2_32: в таблице может стоять сразу ws2_32!bind
        HMODULE ws2 = GetModuleHandleA("ws2_32.dll");
        if (ws2) g_bind_done = patch_import(vital, (void*)GetProcAddress(ws2, "bind"), (void*)&h_bind, (void**)&o_bind);
    }
}

void report() {
    if (!g_net) return;
    bp::logf("netfix: сетевой запуск (%s); мьютекс %s, общий доступ к файлам в %d модулях%s, bind %s",
             g_client ? "клиент" : "сервер", g_mutex_done ? "перехвачен" : "НЕ перехвачен", g_files_patched,
             g_cf_foreign ? " (поверх чужого перехвата CreateFileA)" : "", g_client ? (g_bind_done ? "перехвачен" : "НЕ перехвачен") : "не нужен");
}

} // namespace bp::netfix
