// Перехваты t_player (game.dll) для «чужих» игроков — сущностей t_player, которые Lua отметило (playerhook.watch).
// Логики здесь нет: ядро только сообщает Lua о вызовах, решает Lua (bp.mpsync).
//
// t_player рассчитан на одного игрока в процессе: кадр (AutomatFrame -> StateManual) и сетевая таблица
// (UpdateNetTable: оружие в руках, вид камеры) читают ГЛОБАЛЬНЫЕ данные игрока — оружие в руках game+0x11F72C и др.
// Для отмеченных сущностей:
//   событие "player_hook" (ptr, what, true)  — до вызова (Lua подменяет глобальные данные на данные куклы),
//   событие "player_hook" (ptr, what, false) — после (Lua возвращает свои). what: "frame" | "net".
//   событие "player_model" {ptr, model} — после t_player::GetModelName; ev.model = новая строка модели
//   (скин команды: родная функция добавляет его только в сетевом режиме).
//   событие "player_fire" {ptr, kind = "cl" | "sv", a, b, c} — до t_player::clDoFire (вспышка, звук) / svDoFire
//   (пуля, урон); ev.cancel = true — не вызывать. Кукле флаги стрельбы приходят сетевой таблицей: readmsg ->
//   AdjustAnimation -> clDoFire -> svDoFire -> DoCreateBullet падал (владелец оружия куклы не найден).
#include "plrhook.h"
#include "compat.h"
#include "log.h"
#include "lua_host.h"
#include "MinHook.h"
#include "lua.h"
#include "lauxlib.h"
#include <windows.h>
#include <cstring>
#include <cstdint>

namespace bp::plrhook {
namespace {

constexpr int MAX_ENT = 4096;
uint8_t g_watch[MAX_ENT] = {};
int g_count = 0;

bool watched(void* self) {
    if (!g_count || !self) return false;
    int16_t id = *(int16_t*)((uint8_t*)self + 0x14);
    return id >= 0 && id < MAX_ENT && g_watch[id];
}

void fire(void* self, const char* what, bool before) {
    try {
        bp::LuaHost::get().fire_event_args("player_hook", [&](lua_State* L) {
            lua_pushinteger(L, (lua_Integer)(uintptr_t)self);
            lua_pushstring(L, what);
            lua_pushboolean(L, before);
            return 3;
        });
    } catch (...) { bp::log_line("исключение C++ в событии player_hook"); }
}

using Method_t = void(__fastcall*)(void*, void*);
using ModelName_t = void(__fastcall*)(void*, void*, char*);
using DoFire_t = void(__fastcall*)(void*, void*, unsigned short, int, int);
Method_t o_automat = nullptr, o_net = nullptr, o_wnet = nullptr;
ModelName_t o_model = nullptr;
DoFire_t o_clfire = nullptr, o_svfire = nullptr;

bool fire_cancelled(void* self, const char* kind, unsigned short a, int b, int c) {
    bool cancel = false;
    try {
        cancel = bp::LuaHost::get().fire_event_cancelable("player_fire", [&](lua_State* L) {
            lua_pushinteger(L, (lua_Integer)(uintptr_t)self); lua_setfield(L, -2, "ptr");
            lua_pushstring(L, kind); lua_setfield(L, -2, "kind");
            lua_pushinteger(L, a); lua_setfield(L, -2, "a");
            lua_pushinteger(L, b); lua_setfield(L, -2, "b");
            lua_pushinteger(L, c); lua_setfield(L, -2, "c");
        });
    } catch (...) { bp::log_line("исключение C++ в событии player_fire"); }
    return cancel;
}
void __fastcall h_clfire(void* self, void* edx, unsigned short a, int b, int c) {
    if (watched(self) && fire_cancelled(self, "cl", a, b, c)) return;
    o_clfire(self, edx, a, b, c);
}
void __fastcall h_svfire(void* self, void* edx, unsigned short a, int b, int c) {
    if (watched(self) && fire_cancelled(self, "sv", a, b, c)) return;
    o_svfire(self, edx, a, b, c);
}

void __fastcall h_automat(void* self, void* edx) {
    if (!watched(self)) { o_automat(self, edx); return; }
    fire(self, "frame", true);
    o_automat(self, edx);
    fire(self, "frame", false);
}

void __fastcall h_net(void* self, void* edx) {
    if (!watched(self)) { o_net(self, edx); return; }
    fire(self, "net", true);
    o_net(self, edx);
    fire(self, "net", false);
}

// t_wpnmodel::UpdateNetTable — сетевая таблица модели оружия (оружие в руках, выстрел, перезарядка): what = "wnet"
void __fastcall h_wnet(void* self, void* edx) {
    if (!watched(self)) { o_wnet(self, edx); return; }
    fire(self, "wnet", true);
    o_wnet(self, edx);
    fire(self, "wnet", false);
}

void __fastcall h_model(void* self, void* edx, char* out) {
    o_model(self, edx, out);
    if (!out || !watched(self)) return;
    try {
        bp::LuaHost::get().fire_event_table("player_model", [&](lua_State* L) {
            lua_pushinteger(L, (lua_Integer)(uintptr_t)self); lua_setfield(L, -2, "ptr");
            lua_pushstring(L, out); lua_setfield(L, -2, "model");
        }, [&](lua_State* L) {
            lua_getfield(L, -1, "model");
            size_t n = 0;
            const char* v = lua_type(L, -1) == LUA_TSTRING ? lua_tolstring(L, -1, &n) : nullptr;
            if (v && n < 255 && strcmp(v, out) != 0) memcpy(out, v, n + 1);   // буфер вызывающего — не меньше 256
            lua_pop(L, 1);
        });
    } catch (...) { bp::log_line("исключение C++ в событии player_model"); }
}

bool hook(HMODULE m, const char* sym, void* detour, void** orig) {
    void* t = (void*)GetProcAddress(m, sym);
    if (!t || !bp::compat::hook_target("game.dll",sym,reinterpret_cast<uintptr_t>(t))) return false;
    return MH_CreateHook(t, detour, orig) == MH_OK && MH_EnableHook(t) == MH_OK;
}

// playerhook.watch(id, on) — отметить сущность (номер в sv_ent): её вызовы идут в Lua
int l_watch(lua_State* L) {
    lua_Integer id = luaL_checkinteger(L, 1);
    bool on = lua_isnone(L, 2) ? true : lua_toboolean(L, 2) != 0;
    if (id < 0 || id >= MAX_ENT) return luaL_error(L, "playerhook.watch: номер %d вне 0..4095", (int)id);
    if (on != (g_watch[id] != 0)) g_count += on ? 1 : -1;
    g_watch[id] = on ? 1 : 0;
    return 0;
}
int l_watched(lua_State* L) {
    lua_Integer id = luaL_checkinteger(L, 1);
    lua_pushboolean(L, id >= 0 && id < MAX_ENT && g_watch[id]);
    return 1;
}
int l_clear(lua_State*) { memset(g_watch, 0, sizeof g_watch); g_count = 0; return 0; }

} // namespace

void install() {
    HMODULE game = GetModuleHandleA("game.dll");
    if (!game) return;
    MH_STATUS st = MH_Initialize();
    if (st != MH_OK && st != MH_ERROR_ALREADY_INITIALIZED) return;
    bool a = hook(game, "?AutomatFrame@t_player@@UAEXXZ", (void*)&h_automat, (void**)&o_automat);
    bool b = hook(game, "?UpdateNetTable@t_player@@UAEXXZ", (void*)&h_net, (void**)&o_net);
    bool c = hook(game, "?GetModelName@t_player@@UAEXPAD@Z", (void*)&h_model, (void**)&o_model);
    bool w = hook(game, "?UpdateNetTable@t_wpnmodel@@UAEXXZ", (void*)&h_wnet, (void**)&o_wnet);
    if (!w) bp::log_line("plrhook: t_wpnmodel::UpdateNetTable НЕ перехвачена");
    bool d = hook(game, "?clDoFire@t_player@@QAEXGHH@Z", (void*)&h_clfire, (void**)&o_clfire);
    bool e = hook(game, "?svDoFire@t_player@@QAEXGHH@Z", (void*)&h_svfire, (void**)&o_svfire);
    bp::logf("plrhook: t_player кадр %s, сетевая таблица %s, модель %s, выстрел %s/%s", a ? "да" : "НЕТ", b ? "да" : "НЕТ",
             c ? "да" : "НЕТ", d ? "да" : "НЕТ", e ? "да" : "НЕТ");
}

void open_lua(lua_State* L) {
    l_clear(L);                     // новое состояние Lua — старые отметки недействительны
    lua_newtable(L);
    lua_pushcfunction(L, l_watch); lua_setfield(L, -2, "watch");
    lua_pushcfunction(L, l_watched); lua_setfield(L, -2, "watched");
    lua_pushcfunction(L, l_clear); lua_setfield(L, -2, "clear");
    lua_setglobal(L, "playerhook");
}

} // namespace bp::plrhook
