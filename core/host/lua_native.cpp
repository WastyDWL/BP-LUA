// Модуль native: вызов функций по адресу с типизированной подписью (см. native_call.h).
#include "lua_bindings.h"
#include "native_call.h"
#include "log.h"

// Lua собирается как C++ (ошибки через исключения, деструкторы работают): заголовки без extern "C"
#include "lua.h"
#include "lauxlib.h"

#include <cstring>
#include <deque>
#include <new>
#include <string>
#include <vector>

namespace bp {

namespace {

const char* kFnMeta = "bplua.nativefn";

struct FnData {
    void*     fn;
    NativeSig sig;
};

uint32_t float_bits(float f) { uint32_t u; memcpy(&u, &f, 4); return u; }

// Собирает слова аргументов из стека Lua, начиная с индекса first
bool marshal(lua_State* L, const NativeSig& sig, int first, std::vector<uint32_t>& words,
             std::deque<std::string>& strs) {
    int idx = first;
    int argi = 1;
    for (char c : sig.params) {
        switch (c) {
            case 'i': case 'u': case 'h': case 'c': {
                lua_Integer v;
                if (lua_isinteger(L, idx)) v = lua_tointeger(L, idx);
                else if (lua_isnumber(L, idx)) {
                    lua_Number n = lua_tonumber(L, idx);
                    v = (lua_Integer)n;
                    if ((lua_Number)v != n) { luaL_error(L, "аргумент %d: ожидалось целое, получено %f", argi, n); }
                }
                else if (lua_isboolean(L, idx)) v = lua_toboolean(L, idx);
                else { luaL_error(L, "аргумент %d: ожидалось целое, получено %s", argi, luaL_typename(L, idx)); return false; }
                words.push_back((uint32_t)v);
                break;
            }
            case 'b':
                if (lua_isboolean(L, idx)) words.push_back(lua_toboolean(L, idx) ? 1u : 0u);
                else if (lua_isnumber(L, idx)) words.push_back(lua_tointeger(L, idx) ? 1u : 0u);
                else { luaL_error(L, "аргумент %d: ожидалось boolean, получено %s", argi, luaL_typename(L, idx)); return false; }
                break;
            case 'f':
                if (!lua_isnumber(L, idx)) { luaL_error(L, "аргумент %d: ожидалось число, получено %s", argi, luaL_typename(L, idx)); return false; }
                words.push_back(float_bits((float)lua_tonumber(L, idx)));
                break;
            case 'd': {
                if (!lua_isnumber(L, idx)) { luaL_error(L, "аргумент %d: ожидалось число, получено %s", argi, luaL_typename(L, idx)); return false; }
                double d = lua_tonumber(L, idx);
                uint32_t w[2]; memcpy(w, &d, 8);
                words.push_back(w[0]); words.push_back(w[1]);
                break;
            }
            case 'q': {
                if (!lua_isinteger(L, idx)) { luaL_error(L, "аргумент %d: ожидалось целое 64-бит, получено %s", argi, luaL_typename(L, idx)); return false; }
                uint64_t q = (uint64_t)lua_tointeger(L, idx);
                words.push_back((uint32_t)(q & 0xFFFFFFFFu)); words.push_back((uint32_t)(q >> 32));
                break;
            }
            case 'p': case 's': {
                int t = lua_type(L, idx);
                if (t == LUA_TNIL || t == LUA_TNONE) words.push_back(0);
                else if (t == LUA_TSTRING) {
                    size_t len; const char* s = lua_tolstring(L, idx, &len);
                    strs.emplace_back(s, len);
                    words.push_back((uint32_t)(uintptr_t)strs.back().c_str());
                }
                else if (lua_isinteger(L, idx)) words.push_back((uint32_t)lua_tointeger(L, idx));
                else if (t == LUA_TBOOLEAN) words.push_back(lua_toboolean(L, idx) ? 1u : 0u);
                else { luaL_error(L, "аргумент %d: ожидался адрес (целое), строка или nil, получено %s", argi, luaL_typename(L, idx)); return false; }
                break;
            }
        }
        ++idx; ++argi;
    }
    return true;
}

int push_result(lua_State* L, const NativeSig& sig, const NativeResult& r) {
    switch (sig.ret) {
        case Ret::Void: return 0;
        case Ret::I32:  lua_pushinteger(L, (int32_t)r.u32); return 1;
        case Ret::U32:  lua_pushinteger(L, (lua_Integer)r.u32); return 1;
        case Ret::F32:  lua_pushnumber(L, r.f32); return 1;
        case Ret::F64:  lua_pushnumber(L, r.f64); return 1;
        case Ret::I64:  lua_pushinteger(L, (lua_Integer)(int64_t)r.u64); return 1;
        case Ret::U8:   lua_pushinteger(L, (lua_Integer)(r.u32 & 0xFFu)); return 1;
        case Ret::I8:   lua_pushinteger(L, (lua_Integer)(int8_t)(r.u32 & 0xFFu)); return 1;
        case Ret::U16:  lua_pushinteger(L, (lua_Integer)(r.u32 & 0xFFFFu)); return 1;
        case Ret::I16:  lua_pushinteger(L, (lua_Integer)(int16_t)(r.u32 & 0xFFFFu)); return 1;
        case Ret::Bool: lua_pushboolean(L, (r.u32 & 0xFFu) != 0); return 1;
        case Ret::Ptr:  if (r.u32 == 0) lua_pushnil(L); else lua_pushinteger(L, (lua_Integer)r.u32); return 1;
    }
    return 0;
}

int do_call(lua_State* L, void* fn, const NativeSig& sig, int first) {
    int have = lua_gettop(L) - first + 1;
    int want = (int)sig.params.size();
    if (have != want) return luaL_error(L, "ожидалось аргументов: %d, передано: %d (подпись описывает ровно %d)", want, have, want);
    std::vector<uint32_t> words;
    std::deque<std::string> strs;
    marshal(L, sig, first, words, strs);
    NativeResult r; std::string err;
    if (!native_invoke(fn, sig, words.data(), (int)words.size(), r, err))
        return luaL_error(L, "native: %s", err.c_str());
    return push_result(L, sig, r);
}

void* check_addr(lua_State* L, int idx) {
    lua_Integer a = luaL_checkinteger(L, idx);
    if (a == 0) luaL_error(L, "native: нулевой адрес функции (модуль не загружен или символ не найден?)");
    return (void*)(uintptr_t)(uint32_t)a;
}

NativeSig check_sig(lua_State* L, int conv_idx, int sig_idx) {
    NativeSig s; std::string err;
    Conv c = Conv::Cdecl;
    if (conv_idx > 0) {
        const char* cs = luaL_checkstring(L, conv_idx);
        if (!parse_conv(cs, c)) luaL_error(L, "native: неизвестное соглашение вызова '%s' (cdecl, stdcall, thiscall, fastcall)", cs);
    }
    const char* ss = luaL_checkstring(L, sig_idx);
    if (!parse_sig(ss, s, err)) luaL_error(L, "native: подпись '%s': %s", ss, err.c_str());
    s.conv = c;
    return s;
}

// native.call(addr, conv, sig, ...)
int l_call(lua_State* L) {
    void* fn = check_addr(L, 1);
    NativeSig s = check_sig(L, 2, 3);
    return do_call(L, fn, s, 4);
}

// native.cdecl(addr, sig, ...) и т.д.
template<Conv C>
int l_call_conv(lua_State* L) {
    void* fn = check_addr(L, 1);
    NativeSig s = check_sig(L, 0, 2);
    s.conv = C;
    return do_call(L, fn, s, 3);
}

int l_fn_invoke(lua_State* L) {
    FnData* d = (FnData*)lua_touserdata(L, lua_upvalueindex(1));
    return do_call(L, d->fn, d->sig, 1);
}

int l_fn_gc(lua_State* L) {
    FnData* d = (FnData*)lua_touserdata(L, 1);
    d->~FnData();
    return 0;
}

// native.fn(addr, conv, sig) -> функция Lua
int l_fn(lua_State* L) {
    void* fn = check_addr(L, 1);
    NativeSig s = check_sig(L, 2, 3);
    FnData* d = (FnData*)lua_newuserdatauv(L, sizeof(FnData), 0);
    new (d) FnData{ fn, s };
    if (luaL_newmetatable(L, kFnMeta)) {
        lua_pushcfunction(L, l_fn_gc);
        lua_setfield(L, -2, "__gc");
    }
    lua_setmetatable(L, -2);
    lua_pushcclosure(L, l_fn_invoke, 1);
    return 1;
}

} // namespace

void bindings_open_native(lua_State* L) {
    lua_newtable(L);
    lua_pushcfunction(L, l_call);                 lua_setfield(L, -2, "call");
    lua_pushcfunction(L, l_fn);                   lua_setfield(L, -2, "fn");
    lua_pushcfunction(L, l_call_conv<Conv::Cdecl>);    lua_setfield(L, -2, "cdecl");
    lua_pushcfunction(L, l_call_conv<Conv::Stdcall>);  lua_setfield(L, -2, "stdcall");
    lua_pushcfunction(L, l_call_conv<Conv::Thiscall>); lua_setfield(L, -2, "thiscall");
    lua_pushcfunction(L, l_call_conv<Conv::Fastcall>); lua_setfield(L, -2, "fastcall");
    lua_setglobal(L, "native");
}

} // namespace bp
