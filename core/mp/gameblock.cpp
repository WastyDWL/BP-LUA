// Выключение функций игры без аргументов (void f(), cdecl) по адресу: системы кадра одиночной игры и т.п.
// Логики здесь нет: что выключать, решает Lua (bp.mpworld — мир мультиплеера, как родная сеть игры).
//   gameblock.set(адрес, выключить) -> true | nil, ошибка      gameblock.blocked(адрес) -> bool
// Перехват ставится один раз на адрес и остаётся; выключенная функция просто не вызывается.
#include "gameblock.h"
#include "log.h"
#include "MinHook.h"
#include "lua.h"
#include "lauxlib.h"
#include <windows.h>
#include <cstdint>

namespace bp::gameblock {
namespace {

using Fn = void(__cdecl*)();
constexpr int kSlots = 48;

struct Slot { uintptr_t addr = 0; Fn orig = nullptr; volatile bool blocked = false; };
Slot g_slots[kSlots];

template <int I> void __cdecl detour() { if (!g_slots[I].blocked) g_slots[I].orig(); }

template <int I> constexpr Fn make() { return &detour<I>; }
template <int... I> struct Table { static constexpr Fn fns[] = { make<I>()... }; };
template <int N, int... I> struct Gen : Gen<N - 1, N - 1, I...> {};
template <int... I> struct Gen<0, I...> { using type = Table<I...>; };
using Detours = Gen<kSlots>::type;

Slot* find(uintptr_t a) {
    for (auto& s : g_slots) if (s.addr == a) return &s;
    return nullptr;
}

int l_set(lua_State* L) {
    uintptr_t a = (uintptr_t)luaL_checkinteger(L, 1);
    bool on = lua_toboolean(L, 2) != 0;
    Slot* s = find(a);
    if (!s) {
        if (!on) { lua_pushboolean(L, 1); return 1; }
        int i = 0;
        while (i < kSlots && g_slots[i].addr) ++i;
        if (i == kSlots) { lua_pushnil(L); lua_pushstring(L, "нет свободных мест для перехвата"); return 2; }
        MH_STATUS st = MH_Initialize();
        if (st != MH_OK && st != MH_ERROR_ALREADY_INITIALIZED) { lua_pushnil(L); lua_pushstring(L, "MinHook"); return 2; }
        void* orig = nullptr;
        if (MH_CreateHook((void*)a, (void*)Detours::fns[i], &orig) != MH_OK || MH_EnableHook((void*)a) != MH_OK) {
            lua_pushnil(L);
            lua_pushfstring(L, "перехват %p не поставлен", (void*)a);
            return 2;
        }
        g_slots[i].addr = a;
        g_slots[i].orig = (Fn)orig;
        s = &g_slots[i];
    }
    s->blocked = on;
    lua_pushboolean(L, 1);
    return 1;
}

int l_blocked(lua_State* L) {
    Slot* s = find((uintptr_t)luaL_checkinteger(L, 1));
    lua_pushboolean(L, s && s->blocked);
    return 1;
}

} // namespace

void open_lua(lua_State* L) {
    lua_newtable(L);
    lua_pushcfunction(L, l_set); lua_setfield(L, -2, "set");
    lua_pushcfunction(L, l_blocked); lua_setfield(L, -2, "blocked");
    lua_setglobal(L, "gameblock");
}

} // namespace bp::gameblock
