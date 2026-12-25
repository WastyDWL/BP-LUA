#include "lua_bindings.h"
#include "lua_host.h"
#include "log.h"
#include "platform.h"
#include "gfx.h"

#include "lua.h"
#include "lauxlib.h"

#include <algorithm>
#include <cctype>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <mutex>
#include <set>
#include <string>
#include <vector>

#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>

namespace bp {

void bindings_open_native(lua_State* L);   // lua_native.cpp

namespace {

const char* kEvents   = "bplua.events";     // реестр: имя события -> список {fn, mod, fails}
const char* kCommands = "bplua.commands";   // реестр: ИМЯ_КОМАНДЫ -> {fn, help, mod}
const char* kHost     = "bplua.host";
const char* kLoveProxies = "bplua.love_proxies";   // реестр: список {name, love} — таблицы love модов

LuaHost* host_of(lua_State* L) {
    lua_getfield(L, LUA_REGISTRYINDEX, kHost);
    LuaHost* h = (LuaHost*)lua_touserdata(L, -1);
    lua_pop(L, 1);
    return h;
}

std::string g_current_mod = "(runtime)";
struct ModScope {
    std::string previous;
    explicit ModScope(std::string name) : previous(g_current_mod) { g_current_mod = std::move(name); }
    ~ModScope() { g_current_mod = std::move(previous); }
};
// Keep the event list identity stable during callbacks and nested emission.
void mark_event_dirty(lua_State* L,int list) {
    lua_pushboolean(L,1);lua_setfield(L,list,"dirty");
}
void compact_event_list(lua_State* L,int list) {
    const int n=(int)lua_rawlen(L,list);int j=1;
    for(int i=1;i<=n;++i){
        lua_rawgeti(L,list,i);
        bool alive=false;
        if(lua_istable(L,-1)){lua_getfield(L,-1,"fn");alive=lua_isfunction(L,-1);lua_pop(L,1);}
        if(alive)lua_rawseti(L,list,j++);else lua_pop(L,1);
    }
    for(int i=j;i<=n;++i){lua_pushnil(L);lua_rawseti(L,list,i);}
    lua_pushnil(L);lua_setfield(L,list,"dirty");
}
#ifndef BP_USE_RUST_RUNTIME
std::mutex g_alloc_mu;
std::set<void*> g_allocs;
#endif

constexpr int kMaxFailsBeforeDisable = 5;

// ---------------------------------------------------------------- log / print
int join_args(lua_State* L, int first, std::string& out) {
    int n = lua_gettop(L);
    for (int i = first; i <= n; ++i) {
        size_t len; const char* s = luaL_tolstring(L, i, &len);
        if (i > first) out += '\t';
        out.append(s, len);
        lua_pop(L, 1);
    }
    return n;
}

int l_print(lua_State* L) { std::string s; join_args(L, 1, s); log_line(s.c_str()); return 0; }
int l_log_info(lua_State* L)  { std::string s = "[lua] "; join_args(L, 1, s); log_line(s.c_str()); return 0; }
int l_log_warn(lua_State* L)  { std::string s = "[lua WARN] "; join_args(L, 1, s); log_line(s.c_str()); return 0; }
int l_log_error(lua_State* L) { std::string s = "[lua ERROR] "; join_args(L, 1, s); log_line(s.c_str()); return 0; }

// ---------------------------------------------------------------- time
int l_time_now(lua_State* L)   { lua_pushnumber(L, plat::now_seconds()); return 1; }
int l_time_dt(lua_State* L)    { lua_pushnumber(L, host_of(L)->last_dt()); return 1; }
int l_time_frame(lua_State* L) { lua_pushinteger(L, host_of(L)->frame_count()); return 1; }

// ---------------------------------------------------------------- input
int check_vk(lua_State* L, int i) {
    lua_Integer v = luaL_checkinteger(L, i);
    if (v < 1 || v > 254) luaL_error(L, "input: код клавиши %d вне диапазона 1..254", (int)v);
    return (int)v;
}
int l_input_down(lua_State* L)     { lua_pushboolean(L, host_of(L)->key_down_cached(check_vk(L, 1))); return 1; }
int l_input_pressed(lua_State* L)  { lua_pushboolean(L, host_of(L)->key_pressed(check_vk(L, 1))); return 1; }
int l_input_released(lua_State* L) { lua_pushboolean(L, host_of(L)->key_released(check_vk(L, 1))); return 1; }
int l_input_focused(lua_State* L)  { lua_pushboolean(L, plat::game_focused()); return 1; }
// input.background([вкл]) -> вкл: игра работает, когда окно не в фокусе (без аргумента — узнать)
int l_input_background(lua_State* L) {
    if (!lua_isnone(L, 1)) gfx::set_background_run(lua_toboolean(L, 1) != 0);
    lua_pushboolean(L, gfx::background_run());
    return 1;
}

void push_vk_table(lua_State* L) {
    lua_newtable(L);
    auto set = [&](const char* k, int v) { lua_pushinteger(L, v); lua_setfield(L, -2, k); };
    for (char c = 'A'; c <= 'Z'; ++c) { char k[2] = { c, 0 }; set(k, c); }
    for (char c = '0'; c <= '9'; ++c) { char k[3] = { 'N', c, 0 }; set(k, c); }   // N0..N9 (цифровой ряд)
    for (int i = 1; i <= 12; ++i) { char k[4]; snprintf(k, sizeof(k), "F%d", i); set(k, 0x6F + i); }
    set("LBUTTON", 0x01); set("RBUTTON", 0x02); set("MBUTTON", 0x04);
    set("BACK", 0x08); set("TAB", 0x09); set("ENTER", 0x0D); set("SHIFT", 0x10); set("CTRL", 0x11); set("ALT", 0x12);
    set("PAUSE", 0x13); set("ESC", 0x1B); set("SPACE", 0x20); set("PAGEUP", 0x21); set("PAGEDOWN", 0x22);
    set("END", 0x23); set("HOME", 0x24); set("LEFT", 0x25); set("UP", 0x26); set("RIGHT", 0x27); set("DOWN", 0x28);
    set("INSERT", 0x2D); set("DELETE", 0x2E);
    for (int i = 0; i <= 9; ++i) { char k[8]; snprintf(k, sizeof(k), "NUM%d", i); set(k, 0x60 + i); }
    set("TILDE", 0xC0);
}

// ---------------------------------------------------------------- mem
uintptr_t check_addr(lua_State* L, int i) {
    lua_Integer a = luaL_checkinteger(L, i);
    if (a <= 0 || a > 0xFFFFFFFFLL) luaL_error(L, "mem: недопустимый адрес %I", (long long)a);
    return (uintptr_t)a;
}

struct MemType { const char* name; int size; };
const MemType kTypes[] = {
    {"u8", 1}, {"i8", 1}, {"u16", 2}, {"i16", 2}, {"u32", 4}, {"i32", 4},
    {"i64", 8}, {"f32", 4}, {"f64", 8}, {"ptr", 4},
};

const MemType* find_type(lua_State* L, int i) {
    const char* t = luaL_checkstring(L, i);
    for (auto& m : kTypes) if (strcmp(m.name, t) == 0) return &m;
    luaL_error(L, "mem: неизвестный тип '%s' (u8 i8 u16 i16 u32 i32 i64 f32 f64 ptr)", t);
    return nullptr;
}

void push_value(lua_State* L, const MemType* t, const uint8_t* b) {
    const std::string n = t->name;
    if      (n == "u8")  lua_pushinteger(L, *b);
    else if (n == "i8")  lua_pushinteger(L, (int8_t)*b);
    else if (n == "u16") { uint16_t v; memcpy(&v, b, 2); lua_pushinteger(L, v); }
    else if (n == "i16") { int16_t v;  memcpy(&v, b, 2); lua_pushinteger(L, v); }
    else if (n == "u32") { uint32_t v; memcpy(&v, b, 4); lua_pushinteger(L, v); }
    else if (n == "i32") { int32_t v;  memcpy(&v, b, 4); lua_pushinteger(L, v); }
    else if (n == "i64") { int64_t v;  memcpy(&v, b, 8); lua_pushinteger(L, v); }
    else if (n == "f32") { float v;    memcpy(&v, b, 4); lua_pushnumber(L, v); }
    else if (n == "f64") { double v;   memcpy(&v, b, 8); lua_pushnumber(L, v); }
    else if (n == "ptr") { uint32_t v; memcpy(&v, b, 4); if (v) lua_pushinteger(L, v); else lua_pushnil(L); }
}

void store_value(lua_State* L, int idx, const MemType* t, uint8_t* b) {
    const std::string n = t->name;
    if (n == "f32") { float v = (float)luaL_checknumber(L, idx); memcpy(b, &v, 4); }
    else if (n == "f64") { double v = luaL_checknumber(L, idx); memcpy(b, &v, 8); }
    else if (n == "ptr") { uint32_t v = lua_isnil(L, idx) ? 0u : (uint32_t)luaL_checkinteger(L, idx); memcpy(b, &v, 4); }
    else {
        lua_Integer v = lua_isboolean(L, idx) ? lua_toboolean(L, idx) : luaL_checkinteger(L, idx);
        memcpy(b, &v, t->size);   // little-endian: берём младшие байты
    }
}

int l_mem_read(lua_State* L) {
    uintptr_t a = check_addr(L, 1);
    const MemType* t = find_type(L, 2);
    lua_Integer count_arg=luaL_optinteger(L,3,0);
    if(count_arg<0 || count_arg>4096)luaL_error(L,"mem.read: count должен быть 0..4096");
    const int count=(int)count_arg;
    int n = count ? count : 1;
    size_t bytes = (size_t)n * t->size;
    uint8_t small_buf[256];                                   // одиночные и короткие чтения — без кучи
    std::vector<uint8_t> big;
    uint8_t* buf = small_buf;
    if (bytes > sizeof(small_buf)) { big.resize(bytes); buf = big.data(); }
    if (!plat::safe_read(a, buf, bytes)) luaL_error(L, "mem.read: адрес %p недоступен для чтения", (void*)a);
    if (!count) { push_value(L, t, buf); return 1; }
    lua_createtable(L, n, 0);
    for (int i = 0; i < n; ++i) { push_value(L, t, buf + (size_t)i * t->size); lua_rawseti(L, -2, i + 1); }
    return 1;
}

// mem.ptrlist(адрес, n[, смещение, u32]) -> { индекс, указатель, индекс, указатель, … } — непустые указатели из
// массива n штук; с фильтром — только те, у кого по смещению лежит это u32 (тип сущности). Один вызов вместо
// тысяч mem.read при переборе sv_ent.
int l_mem_ptrlist(lua_State* L) {
    uintptr_t a = check_addr(L, 1);
    lua_Integer n = luaL_checkinteger(L, 2);
    if (n < 0 || n > 65536) luaL_error(L, "mem.ptrlist: n 0..65536");
    bool filter = !lua_isnoneornil(L, 3);
    lua_Integer off = filter ? luaL_checkinteger(L, 3) : 0;
    uint32_t want = filter ? (uint32_t)luaL_checkinteger(L, 4) : 0;
    std::vector<uint32_t> ptrs((size_t)n);
    if (n && !plat::safe_read(a, ptrs.data(), ptrs.size() * 4)) luaL_error(L, "mem.ptrlist: адрес %p недоступен", (void*)a);
    lua_createtable(L, 64, 0);
    int k = 0;
    for (lua_Integer i = 0; i < n; ++i) {
        uint32_t p = ptrs[(size_t)i];
        if (!p) continue;
        if (filter) {
            uint32_t v = 0;
            if (!plat::safe_read((uintptr_t)p + (uintptr_t)off, &v, 4) || v != want) continue;
        }
        lua_pushinteger(L, i); lua_rawseti(L, -2, ++k);
        lua_pushinteger(L, p); lua_rawseti(L, -2, ++k);
    }
    return 1;
}

int l_mem_write(lua_State* L) {
    uintptr_t a = check_addr(L, 1);
    const MemType* t = find_type(L, 2);
    int n = lua_gettop(L) - 2;
    if (n < 1) luaL_error(L, "mem.write: нужно хотя бы одно значение");
    std::vector<uint8_t> buf((size_t)n * t->size);
    for (int i = 0; i < n; ++i) store_value(L, 3 + i, t, buf.data() + (size_t)i * t->size);
    if (!plat::safe_write(a, buf.data(), buf.size())) luaL_error(L, "mem.write: адрес %p недоступен для записи", (void*)a);
    return 0;
}

int l_mem_bytes(lua_State* L) {
    uintptr_t a = check_addr(L, 1);
    lua_Integer n = luaL_checkinteger(L, 2);
    if (n < 0 || n > (1 << 24)) luaL_error(L, "mem.bytes: размер 0..16777216");
    std::vector<char> buf((size_t)n);
    if (n && !plat::safe_read(a, buf.data(), buf.size())) luaL_error(L, "mem.bytes: адрес %p недоступен", (void*)a);
    lua_pushlstring(L, buf.data(), buf.size());
    return 1;
}

int l_mem_patch(lua_State* L) {     // mem.patch(addr, "\x90\x90")
    uintptr_t a = check_addr(L, 1);
    size_t n; const char* s = luaL_checklstring(L, 2, &n);
    if (n && !plat::safe_write(a, s, n)) luaL_error(L, "mem.patch: адрес %p недоступен", (void*)a);
    return 0;
}

int l_mem_fill(lua_State* L) {      // mem.fill(addr, count, byte)
    uintptr_t a = check_addr(L, 1);
    lua_Integer n = luaL_checkinteger(L, 2);
    lua_Integer v = luaL_checkinteger(L, 3);
    if (n < 0 || n > (1 << 24)) luaL_error(L, "mem.fill: размер 0..16777216");
    std::vector<uint8_t> buf((size_t)n, (uint8_t)v);
    if (n && !plat::safe_write(a, buf.data(), buf.size())) luaL_error(L, "mem.fill: адрес %p недоступен", (void*)a);
    return 0;
}

int l_mem_copy(lua_State* L) {      // mem.copy(dst, src, n)
    uintptr_t d = check_addr(L, 1), s = check_addr(L, 2);
    lua_Integer n = luaL_checkinteger(L, 3);
    if (n < 0 || n > (1 << 24)) luaL_error(L, "mem.copy: размер 0..16777216");
    std::vector<uint8_t> buf((size_t)n);
    if (n && !plat::safe_read(s, buf.data(), buf.size())) luaL_error(L, "mem.copy: источник %p недоступен", (void*)s);
    if (n && !plat::safe_write(d, buf.data(), buf.size())) luaL_error(L, "mem.copy: приёмник %p недоступен", (void*)d);
    return 0;
}

int l_mem_read_string(lua_State* L) {
    uintptr_t a = check_addr(L, 1);
    lua_Integer maxlen = luaL_optinteger(L, 2, 256);
    if (maxlen < 0 || maxlen > (1 << 20)) luaL_error(L, "mem.read_string: maxlen 0..1048576");
    std::string out;
    // Read a string in chunks rather than one OS call per byte. If a chunk
    // crosses inaccessible memory, shrink it until the readable prefix is found.
    const uint64_t limit=std::min<uint64_t>((uint64_t)maxlen,0x100000000ULL-(uint64_t)a);
    char chunk[128];
    for(uint64_t offset=0;offset<limit;){
        size_t n=(size_t)std::min<uint64_t>(sizeof(chunk),limit-offset);
        while(n && !plat::safe_read(a+(uintptr_t)offset,chunk,n))n/=2;
        if(!n){if(!offset)luaL_error(L,"mem.read_string: адрес %p недоступен",(void*)a);break;}
        const char* zero=(const char*)memchr(chunk,0,n);
        out.append(chunk,zero?(size_t)(zero-chunk):n);
        if(zero)break;
        offset+=n;
    }
    lua_pushlstring(L, out.data(), out.size());
    return 1;
}

int l_mem_write_string(lua_State* L) {   // mem.write_string(addr, str [, with_nul=true])
    uintptr_t a = check_addr(L, 1);
    size_t n; const char* s = luaL_checklstring(L, 2, &n);
    bool nul = lua_isnone(L, 3) ? true : lua_toboolean(L, 3) != 0;
    std::string buf(s, n);
    if (nul) buf.push_back(0);
    if (!plat::safe_write(a, buf.data(), buf.size())) luaL_error(L, "mem.write_string: адрес %p недоступен", (void*)a);
    return 0;
}

int l_mem_alloc(lua_State* L) {
    lua_Integer n = luaL_checkinteger(L, 1);
    if (n <= 0 || n > (1 << 26)) luaL_error(L, "mem.alloc: размер 1..67108864");
    void* p = calloc((size_t)n, 1);
    if (!p) luaL_error(L, "mem.alloc: нет памяти");
#ifdef BP_USE_RUST_RUNTIME
    if(!bp_rs_alloc_register(reinterpret_cast<uintptr_t>(p),static_cast<size_t>(n))){free(p);return luaL_error(L,"allocation registry failed");}
#else
    { std::lock_guard<std::mutex> l(g_alloc_mu); g_allocs.insert(p); }
#endif
    lua_pushinteger(L, (lua_Integer)(uintptr_t)p);
    return 1;
}

int l_mem_free(lua_State* L) {
    uintptr_t a = check_addr(L, 1);
    void* p = (void*)a;
#ifdef BP_USE_RUST_RUNTIME
    if(!bp_rs_alloc_remove(a)) luaL_error(L, "mem.free: %p не выделен через mem.alloc", (void*)a);
#else
    std::lock_guard<std::mutex> l(g_alloc_mu);
    auto it = g_allocs.find(p);
    if (it == g_allocs.end()) luaL_error(L, "mem.free: %p не выделен через mem.alloc", (void*)a);
    g_allocs.erase(it);
#endif
    free(p);
    return 0;
}

// mem.process() -> { private_mb, working_mb, virtual_mb, virtual_total_mb, handles, gdi, user, lua_allocs } —
// сколько памяти занимает процесс (32-битной игре доступно ~4 ГБ адресов; кончились — игра молча закрывается)
int l_mem_process(lua_State* L) {
    struct PMC { DWORD cb, PageFaultCount; SIZE_T PeakWorkingSetSize, WorkingSetSize, QuotaPeakPagedPoolUsage,
                 QuotaPagedPoolUsage, QuotaPeakNonPagedPoolUsage, QuotaNonPagedPoolUsage, PagefileUsage,
                 PeakPagefileUsage, PrivateUsage; };
    typedef BOOL(WINAPI* GPMI_t)(HANDLE, void*, DWORD);
    static GPMI_t gpmi = (GPMI_t)GetProcAddress(GetModuleHandleA("kernel32.dll"), "K32GetProcessMemoryInfo");
    lua_newtable(L);
    lua_pushinteger(L, (lua_Integer)GetCurrentProcessId()); lua_setfield(L, -2, "pid");
    PMC pmc = {}; pmc.cb = sizeof(pmc);
    if (gpmi && gpmi(GetCurrentProcess(), &pmc, sizeof(pmc))) {
        lua_pushnumber(L, pmc.PrivateUsage / 1048576.0); lua_setfield(L, -2, "private_mb");
        lua_pushnumber(L, pmc.WorkingSetSize / 1048576.0); lua_setfield(L, -2, "working_mb");
    }
    MEMORYSTATUSEX ms = {}; ms.dwLength = sizeof(ms);
    if (GlobalMemoryStatusEx(&ms)) {
        lua_pushnumber(L, (ms.ullTotalVirtual - ms.ullAvailVirtual) / 1048576.0); lua_setfield(L, -2, "virtual_mb");
        lua_pushnumber(L, ms.ullTotalVirtual / 1048576.0); lua_setfield(L, -2, "virtual_total_mb");
    }
    DWORD hc = 0;
    if (GetProcessHandleCount(GetCurrentProcess(), &hc)) { lua_pushinteger(L, hc); lua_setfield(L, -2, "handles"); }
    lua_pushinteger(L, GetGuiResources(GetCurrentProcess(), 0)); lua_setfield(L, -2, "gdi");
    lua_pushinteger(L, GetGuiResources(GetCurrentProcess(), 1)); lua_setfield(L, -2, "user");
#ifdef BP_USE_RUST_RUNTIME
    lua_pushinteger(L,(lua_Integer)bp_rs_alloc_count());lua_setfield(L,-2,"lua_allocs");
    lua_pushinteger(L,(lua_Integer)bp_rs_alloc_bytes());lua_setfield(L,-2,"lua_alloc_bytes");
#else
    { std::lock_guard<std::mutex> l(g_alloc_mu); lua_pushinteger(L, (lua_Integer)g_allocs.size()); lua_setfield(L, -2, "lua_allocs"); }
#endif
    return 1;
}

// Паттерн "8B 44 24 ?? C3" -> байты + маска
bool parse_pattern(const char* s, std::vector<uint8_t>& bytes, std::vector<uint8_t>& mask) {
    std::string tok;
    auto flush = [&]() -> bool {
        if (tok.empty()) return true;
        if (tok == "?" || tok == "??") { bytes.push_back(0); mask.push_back(0); }
        else {
            if (tok.size() != 2 || !isxdigit((unsigned char)tok[0]) || !isxdigit((unsigned char)tok[1])) return false;
            bytes.push_back((uint8_t)strtoul(tok.c_str(), nullptr, 16)); mask.push_back(1);
        }
        tok.clear();
        return true;
    };
    for (const char* p = s; ; ++p) {
        if (*p == 0 || isspace((unsigned char)*p)) { if (!flush()) return false; if (!*p) break; }
        else tok.push_back(*p);
    }
    return !bytes.empty();
}

// mem.scan(base, size, "AA BB ?? CC" [, all]) -> адрес | nil | таблица адресов
int l_mem_scan(lua_State* L) {
    uintptr_t base = check_addr(L, 1);
    lua_Integer size = luaL_checkinteger(L, 2);
    const char* pat = luaL_checkstring(L, 3);
    bool all = lua_toboolean(L, 4) != 0;
    if (size <= 0 || size > (lua_Integer)0x40000000) luaL_error(L, "mem.scan: недопустимый размер");
    std::vector<uint8_t> bytes, mask;
    if (!parse_pattern(pat, bytes, mask)) luaL_error(L, "mem.scan: неверный паттерн '%s' (пример: 8B 44 24 ?? C3)", pat);
    const size_t plen = bytes.size();
    const size_t chunk = 0x10000;
    std::vector<uint8_t> buf(chunk + plen);
    std::vector<uintptr_t> found;
    uintptr_t pos = base, end = base + (uintptr_t)size;
    while (pos < end) {
        size_t want = (size_t)std::min<uintptr_t>(chunk + plen - 1, end - pos);
        size_t got = 0;
        if (plat::safe_read(pos, buf.data(), want)) got = want;
        else {                                    // недоступный участок: пробуем постранично, недоступное пропускаем
            for (size_t off = 0; off < want; off += 0x1000) {
                size_t n = std::min<size_t>(0x1000 + plen - 1, want - off);
                if (plat::safe_read(pos + off, buf.data() + off, n)) got = off + n; else break;
            }
        }
        if (got >= plen) {
            for (size_t i = 0; i + plen <= got; ++i) {
                size_t k = 0;
                while (k < plen && (!mask[k] || buf[i + k] == bytes[k])) ++k;
                if (k == plen) {
                    found.push_back(pos + i);
                    if (!all) { lua_pushinteger(L, (lua_Integer)found[0]); return 1; }
                }
            }
        }
        pos += chunk;
    }
    if (!all) { lua_pushnil(L); return 1; }
    lua_createtable(L, (int)found.size(), 0);
    for (size_t i = 0; i < found.size(); ++i) { lua_pushinteger(L, (lua_Integer)found[i]); lua_rawseti(L, -2, (int)i + 1); }
    return 1;
}

// ---------------------------------------------------------------- module
int l_module_base(lua_State* L) {
    void* h = plat::module_handle(luaL_checkstring(L, 1));
    if (!h) lua_pushnil(L); else lua_pushinteger(L, (lua_Integer)(uintptr_t)h);
    return 1;
}

int l_module_proc(lua_State* L) {
    uintptr_t a = plat::proc_address(luaL_checkstring(L, 1), luaL_checkstring(L, 2));
    if (!a) lua_pushnil(L); else lua_pushinteger(L, (lua_Integer)a);
    return 1;
}

int l_module_size(lua_State* L) {     // SizeOfImage из PE-заголовка
    const char* name = luaL_checkstring(L, 1);
    uintptr_t base = (uintptr_t)plat::module_handle(name);
    if (!base) { lua_pushnil(L); return 1; }
    uint32_t e_lfanew = 0, sig = 0, size = 0;
    if (!plat::safe_read(base + 0x3C, &e_lfanew, 4) || !plat::safe_read(base + e_lfanew, &sig, 4) || sig != 0x00004550u ||
        !plat::safe_read(base + e_lfanew + 0x50, &size, 4)) { lua_pushnil(L); return 1; }
    lua_pushinteger(L, size);
    return 1;
}

// ---------------------------------------------------------------- console / events / player / host
int l_console_register(lua_State* L) {
    const char* name = luaL_checkstring(L, 1);
    luaL_checktype(L, 2, LUA_TFUNCTION);
    std::string up = name;
    for (auto& c : up) c = (char)toupper((unsigned char)c);
    if (up.empty() || up.find_first_of(" \t") != std::string::npos) luaL_error(L, "console.register: имя команды не должно быть пустым или содержать пробелы");
    lua_getfield(L, LUA_REGISTRYINDEX, kCommands);
    lua_newtable(L);
    lua_pushvalue(L, 2); lua_setfield(L, -2, "fn");
    if (lua_isstring(L, 3)) { lua_pushvalue(L, 3); lua_setfield(L, -2, "help"); }
    lua_pushstring(L, g_current_mod.c_str()); lua_setfield(L, -2, "mod");
    lua_setfield(L, -2, up.c_str());
    return 0;
}

int l_console_unregister(lua_State* L) {
    std::string up = luaL_checkstring(L, 1);
    for (auto& c : up) c = (char)toupper((unsigned char)c);
    lua_getfield(L, LUA_REGISTRYINDEX, kCommands);
    lua_pushnil(L); lua_setfield(L, -2, up.c_str());
    return 0;
}

// Всё, что печатается в консоль (console.print, ответы команд, сообщения ядра), копится здесь для консоли
// ядра (bp.devconsole): console.output() забирает накопленное.
} // namespace
std::mutex g_save_mu;
std::string g_save_path;
void set_save_path(const std::string& path) { std::lock_guard<std::mutex> l(g_save_mu); g_save_path = path; }
std::string save_path() { std::lock_guard<std::mutex> l(g_save_mu); return g_save_path; }
std::mutex g_con_mu;
std::vector<std::string> g_con_out;
void console_tap(const char* s) {
    if (!s) return;
    std::lock_guard<std::mutex> l(g_con_mu);
    if (g_con_out.size() < 500) g_con_out.emplace_back(s);
}
namespace {
int l_console_output(lua_State* L) {
    std::vector<std::string> out;
    { std::lock_guard<std::mutex> l(g_con_mu); out.swap(g_con_out); }
    lua_createtable(L, (int)out.size(), 0);
    for (size_t i = 0; i < out.size(); ++i) { lua_pushstring(L, out[i].c_str()); lua_rawseti(L, -2, (lua_Integer)i + 1); }
    return 1;
}
// console.run(строка) -> "bp" | "game" | nil: команды ядра и модов, иначе — консоль игры (gameConParseCmd)
int l_console_run(lua_State* L) {
    const char* cmd = luaL_checkstring(L, 1);
    LuaHost* h = host_of(L);
    if (h->console(cmd)) { lua_pushstring(L, "bp"); return 1; }
    if (h->providers().console_exec) { h->providers().console_exec(cmd); lua_pushstring(L, "game"); return 1; }
    return 0;
}

// console.list() -> { имя, … } — команды, зарегистрированные модами (console.register)
int l_console_list(lua_State* L) {
    lua_newtable(L);
    if (lua_getfield(L, LUA_REGISTRYINDEX, kCommands) == LUA_TTABLE) {
        int n = 0;
        lua_pushnil(L);
        while (lua_next(L, -2)) {
            lua_pop(L, 1);
            if (lua_type(L, -1) == LUA_TSTRING) { lua_pushvalue(L, -1); lua_rawseti(L, -4, ++n); }
        }
    }
    lua_pop(L, 1);
    return 1;
}

int l_console_exec(lua_State* L) {
    const char* cmd = luaL_checkstring(L, 1);
    LuaHost* h = host_of(L);
    if (!h->providers().console_exec) { lua_pushnil(L); lua_pushstring(L, "gameConParseCmd недоступна"); return 2; }
    lua_pushinteger(L, h->providers().console_exec(cmd));
    return 1;
}

int l_console_encode(lua_State* L) {   // console.encode(s): UTF-8 -> кодировка игры (cp1251)
    size_t n = 0; const char* s = luaL_checklstring(L, 1, &n);
    std::string out = plat::to_game_text(std::string(s, n));
    lua_pushlstring(L, out.data(), out.size());
    return 1;
}

int l_console_decode(lua_State* L) {   // console.decode(s): кодировка игры (cp1251) -> UTF-8
    size_t n = 0; const char* s = luaL_checklstring(L, 1, &n);
    std::string out = plat::from_game_text(std::string(s, n));
    lua_pushlstring(L, out.data(), out.size());
    return 1;
}

int l_console_print(lua_State* L) {
    std::string s; join_args(L, 1, s);
    LuaHost* h = host_of(L);
    if (h->providers().console_print) h->providers().console_print(s.c_str());
    else { console_tap((s + "\n").c_str()); log_line(("[console] " + s).c_str()); }
    return 0;
}

int l_events_on(lua_State* L) {
    const char* name = luaL_checkstring(L, 1);
    luaL_checktype(L, 2, LUA_TFUNCTION);
#ifdef BP_USE_RUST_RUNTIME
    auto identity=reinterpret_cast<uintptr_t>(lua_topointer(L,2));
    lua_pushvalue(L,2);int ref=luaL_ref(L,LUA_REGISTRYINDEX);
    if(!bp_rs_event_on(name,g_current_mod.c_str(),identity,ref)){luaL_unref(L,LUA_REGISTRYINDEX,ref);return luaL_error(L,"cannot register event");}
#else
    lua_getfield(L, LUA_REGISTRYINDEX, kEvents);
    lua_getfield(L, -1, name);
    if (!lua_istable(L, -1)) { lua_pop(L, 1); lua_newtable(L); lua_pushvalue(L, -1); lua_setfield(L, -3, name); }
    lua_newtable(L);
    lua_pushvalue(L, 2); lua_setfield(L, -2, "fn");
    lua_pushstring(L, g_current_mod.c_str()); lua_setfield(L, -2, "mod");
    lua_pushinteger(L, 0); lua_setfield(L, -2, "fails");
    lua_rawseti(L, -2, (lua_Integer)lua_rawlen(L, -2) + 1);
#endif
    return 0;
}

int l_events_off(lua_State* L) {     // events.off(name, fn): помечает запись удалённой, список уплотнится при следующей отправке
    const char* name = luaL_checkstring(L, 1);
    luaL_checktype(L, 2, LUA_TFUNCTION);
#ifdef BP_USE_RUST_RUNTIME
    auto identity=reinterpret_cast<uintptr_t>(lua_topointer(L,2));
    int ref=bp_rs_event_off(name,identity);if(ref>0)luaL_unref(L,LUA_REGISTRYINDEX,ref);
#else
    lua_getfield(L, LUA_REGISTRYINDEX, kEvents);
    lua_getfield(L, -1, name);
    if (!lua_istable(L, -1)) return 0;
    int n = (int)lua_rawlen(L, -1);
    for (int i = 1; i <= n; ++i) {
        lua_rawgeti(L, -1, i);
        lua_getfield(L, -1, "fn");
        if (lua_rawequal(L, -1, 2)) {
            lua_pop(L, 1); lua_pushnil(L); lua_setfield(L, -2, "fn"); lua_pop(L, 1);
            mark_event_dirty(L,lua_gettop(L));break;
        }
        lua_pop(L, 2);
    }
#endif
    return 0;
}

int l_events_emit(lua_State* L) {   // events.emit(name, ...): вызвать обработчики события (для связи модов и тестов)
    const char* name = luaL_checkstring(L, 1);
    int n = lua_gettop(L) - 1;
    bindings_fire(L, name, [n](lua_State* S) { for (int i = 0; i < n; ++i) lua_pushvalue(S, 2 + i); return n; });
    return 0;
}

int l_player_ptr(lua_State* L) {
    LuaHost* h = host_of(L);
    uintptr_t p = h->providers().player_ptr ? h->providers().player_ptr() : 0;
    if (!p) lua_pushnil(L); else lua_pushinteger(L, (lua_Integer)p);
    return 1;
}

int l_host_love_proxies(lua_State* L) { lua_getfield(L, LUA_REGISTRYINDEX, kLoveProxies); return 1; }

int l_host_save_path(lua_State* L) { lua_pushstring(L, save_path().c_str()); return 1; }
int l_host_reload(lua_State* L) { host_of(L)->request_reload(); return 0; }

int l_host_mods(lua_State* L) {
    LuaHost* h = host_of(L);
    lua_newtable(L);
    int i = 1;
    for (auto& m : h->mods()) {
        lua_newtable(L);
        lua_pushstring(L, m.name.c_str()); lua_setfield(L, -2, "name");
        lua_pushstring(L, m.dir.c_str());  lua_setfield(L, -2, "dir");
        lua_pushboolean(L, m.loaded);      lua_setfield(L, -2, "loaded");
        lua_rawseti(L, -2, i++);
    }
    return 1;
}

int l_mod_include(lua_State* L) {   // MOD.include("file.lua"): выполнить файл мода в окружении этого мода
    const char* rel = luaL_checkstring(L, 1);
    std::string path = std::string(lua_tostring(L, lua_upvalueindex(1))) + "/" + rel;
    if (luaL_loadfile(L, path.c_str()) != LUA_OK) return lua_error(L);
    lua_pushvalue(L, lua_upvalueindex(2));
    lua_setupvalue(L, -2, 1);
    int base = lua_gettop(L) - 1;
    lua_call(L, 0, LUA_MULTRET);
    return lua_gettop(L) - base;
}

int l_msgh(lua_State* L) {
    const char* m = lua_tostring(L, 1);
    if (!m) {
        if (luaL_callmeta(L, 1, "__tostring") && lua_type(L, -1) == LUA_TSTRING) return 1;
        m = lua_pushfstring(L, "(объект ошибки: %s)", luaL_typename(L, 1));
    }
    luaL_traceback(L, L, m, 1);
    return 1;
}

void split_args(const std::string& s, std::vector<std::string>& out) {
    size_t i = 0;
    while (i < s.size()) {
        while (i < s.size() && isspace((unsigned char)s[i])) ++i;
        if (i >= s.size()) break;
        std::string t;
        if (s[i] == '"') {
            ++i;
            while (i < s.size() && s[i] != '"') t.push_back(s[i++]);
            if (i < s.size()) ++i;
        } else {
            while (i < s.size() && !isspace((unsigned char)s[i])) t.push_back(s[i++]);
        }
        out.push_back(t);
    }
}

} // namespace

// ================================================================= публичное
int bindings_checkpoint_commands(lua_State* L) {
    const int top=lua_gettop(L);
    lua_getfield(L,LUA_REGISTRYINDEX,kCommands);int original=lua_gettop(L);
    lua_newtable(L);int copy=lua_gettop(L);
    lua_pushnil(L);
    while(lua_next(L,original)){
        lua_pushvalue(L,-2);lua_pushvalue(L,-2);lua_rawset(L,copy);lua_pop(L,1);
    }
    int ref=luaL_ref(L,LUA_REGISTRYINDEX);lua_settop(L,top);return ref;
}
void bindings_finish_mod_load(lua_State* L,const std::string& name,int commands,bool ok) {
    const int top=lua_gettop(L);
    if(!ok){
        // Failed startup cannot leave callbacks, overridden commands or LÖVE
        // proxies active. Arbitrary native side effects are not reversible.
        lua_rawgeti(L,LUA_REGISTRYINDEX,commands);lua_setfield(L,LUA_REGISTRYINDEX,kCommands);
#ifdef BP_USE_RUST_RUNTIME
        while(int ref=bp_rs_event_rollback(name.c_str()))luaL_unref(L,LUA_REGISTRYINDEX,ref);
#else
        lua_getfield(L,LUA_REGISTRYINDEX,kEvents);int events=lua_gettop(L);
        lua_pushnil(L);
        while(lua_next(L,events)){
            if(lua_istable(L,-1)){
                int list=lua_gettop(L),n=(int)lua_rawlen(L,list);
                for(int i=1;i<=n;++i){
                    lua_rawgeti(L,list,i);
                    if(lua_istable(L,-1)){
                        lua_getfield(L,-1,"mod");const char* mod=lua_tostring(L,-1);
                        bool match=mod && name==mod;lua_pop(L,1);
                        if(match){lua_pushnil(L);lua_setfield(L,-2,"fn");mark_event_dirty(L,list);}
                    }
                    lua_pop(L,1);
                }
                lua_getfield(L,list,"depth");int depth=(int)lua_tointeger(L,-1);lua_pop(L,1);
                if(!depth)compact_event_list(L,list);
            }
            lua_pop(L,1);
        }
        lua_pop(L,1);
#endif
        lua_getfield(L,LUA_REGISTRYINDEX,kLoveProxies);
        if(lua_istable(L,-1)){
            int list=lua_gettop(L),n=(int)lua_rawlen(L,list),j=1;
            for(int i=1;i<=n;++i){
                lua_rawgeti(L,list,i);bool remove=false;
                if(lua_istable(L,-1)){lua_getfield(L,-1,"name");const char* mod=lua_tostring(L,-1);remove=mod && name==mod;lua_pop(L,1);}
                if(remove)lua_pop(L,1);else lua_rawseti(L,list,j++);
            }
            for(int i=j;i<=n;++i){lua_pushnil(L);lua_rawseti(L,list,i);}
        }
    }
    luaL_unref(L,LUA_REGISTRYINDEX,commands);lua_settop(L,top);
}
void bindings_set_current_mod(const std::string& name) { g_current_mod = name; }

void bindings_close() {
#ifdef BP_USE_RUST_RUNTIME
    bp_rs_event_clear();
    while(uintptr_t addr=bp_rs_alloc_take())free(reinterpret_cast<void*>(addr));
#else
    std::lock_guard<std::mutex> l(g_alloc_mu);
    for (void* p : g_allocs) free(p);
    g_allocs.clear();
#endif
}

namespace {
constexpr int kBudgetTick=4096;
struct InstructionBudget;
thread_local InstructionBudget* active_budget=nullptr;
void budget_hook(lua_State* L,lua_Debug*);
struct InstructionBudget {
    lua_State* state;InstructionBudget* parent=nullptr;int remaining=0;bool enabled=false,installed=false;
    lua_Hook previous=nullptr;int previous_mask=0,previous_count=0;
    InstructionBudget(lua_State* L,int budget):state(L){
        if(budget<=0)return;
        previous=lua_gethook(L);
        // Debugger hooks belong to the author; this is a reliability limit,
        // not an attempt to sandbox trusted native/OS-capable mods.
        if(previous && previous!=budget_hook)return;
        parent=active_budget;remaining=budget;enabled=true;active_budget=this;
        if(previous!=budget_hook){previous_mask=lua_gethookmask(L);previous_count=lua_gethookcount(L);lua_sethook(L,budget_hook,LUA_MASKCOUNT,kBudgetTick);installed=true;}
    }
    ~InstructionBudget(){
        if(!enabled)return;
        active_budget=parent;
        if(installed && lua_gethook(state)==budget_hook)lua_sethook(state,previous,previous_mask,previous_count);
    }
};
void budget_hook(lua_State* L,lua_Debug*) {
    bool expired=false;
    for(auto* b=active_budget;b;b=b->parent){b->remaining-=kBudgetTick;expired|=b->remaining<=0;}
    if(expired)luaL_error(L,"BP-Lua: превышен лимит инструкций Lua (возможен бесконечный цикл)");
}
}
bool bindings_call(lua_State* L, int nargs, int nres, const char* what, int instruction_budget) {
    int base = lua_gettop(L) - nargs;
    lua_pushcfunction(L, l_msgh);
    lua_insert(L, base);
    int st;
    { InstructionBudget guard(L,instruction_budget);st=lua_pcall(L,nargs,nres,base); }
    lua_remove(L, base);
    if (st != LUA_OK) {
        const char* e = lua_tostring(L, -1);
        logf("Lua ошибка (%s): %s", what, e ? e : "?");
        lua_pop(L, 1);
        return false;
    }
    return true;
}

void bindings_open(lua_State* L, LuaHost* host) {
    lua_pushlightuserdata(L, host); lua_setfield(L, LUA_REGISTRYINDEX, kHost);
    lua_newtable(L); lua_setfield(L, LUA_REGISTRYINDEX, kEvents);
    lua_newtable(L); lua_setfield(L, LUA_REGISTRYINDEX, kCommands);
    lua_newtable(L); lua_setfield(L, LUA_REGISTRYINDEX, kLoveProxies);

    lua_pushcfunction(L, l_print); lua_setglobal(L, "print");

    auto fn = [&](const char* k, lua_CFunction f) { lua_pushcfunction(L, f); lua_setfield(L, -2, k); };

    lua_newtable(L);                                            // log
    fn("info", l_log_info); fn("warn", l_log_warn); fn("error", l_log_error);
    lua_setglobal(L, "log");

    lua_newtable(L);                                            // time
    fn("now", l_time_now); fn("dt", l_time_dt); fn("frame", l_time_frame);
    lua_setglobal(L, "time");

    lua_newtable(L);                                            // input
    fn("down", l_input_down); fn("pressed", l_input_pressed); fn("released", l_input_released); fn("focused", l_input_focused); fn("background", l_input_background);
    push_vk_table(L); lua_setfield(L, -2, "VK");
    lua_setglobal(L, "input");

    lua_newtable(L);                                            // mem
    fn("read", l_mem_read); fn("ptrlist", l_mem_ptrlist); fn("write", l_mem_write); fn("bytes", l_mem_bytes); fn("patch", l_mem_patch);
    fn("fill", l_mem_fill); fn("copy", l_mem_copy); fn("read_string", l_mem_read_string); fn("write_string", l_mem_write_string);
    fn("alloc", l_mem_alloc); fn("free", l_mem_free); fn("scan", l_mem_scan); fn("process", l_mem_process);
    lua_setglobal(L, "mem");

    lua_newtable(L);                                            // module
    fn("base", l_module_base); fn("proc", l_module_proc); fn("size", l_module_size);
    lua_setglobal(L, "module");

    bindings_open_native(L);                                    // native

    lua_newtable(L);                                            // console
    fn("register", l_console_register); fn("unregister", l_console_unregister);
    fn("exec", l_console_exec); fn("run", l_console_run); fn("list", l_console_list); fn("output", l_console_output); fn("print", l_console_print); fn("encode", l_console_encode); fn("decode", l_console_decode);
    lua_setglobal(L, "console");

    lua_newtable(L);                                            // events
    fn("on", l_events_on); fn("off", l_events_off); fn("emit", l_events_emit);
    lua_setglobal(L, "events");

    lua_newtable(L);                                            // player
    fn("ptr", l_player_ptr);
    lua_setglobal(L, "player");

    lua_newtable(L);                                            // host
    fn("reload", l_host_reload); fn("save_path", l_host_save_path); fn("mods", l_host_mods); fn("love_proxies", l_host_love_proxies);
    lua_pushstring(L, host->root().c_str()); lua_setfield(L, -2, "root");
    lua_pushstring(L, "0.1.0"); lua_setfield(L, -2, "version");
#ifdef BP_USE_RUST_RUNTIME
    lua_pushstring(L,"rust+lua");
#else
    lua_pushstring(L,"cpp+lua");
#endif
    lua_setfield(L,-2,"runtime");
    lua_setglobal(L, "host");
}

void bindings_make_mod_env(lua_State* L, const std::string& name, const std::string& dir) {
    lua_newtable(L);                                            // env
    lua_newtable(L);                                            // метатаблица
    lua_pushglobaltable(L); lua_setfield(L, -2, "__index");
    lua_setmetatable(L, -2);

    lua_newtable(L);                                            // MOD
    lua_pushstring(L, name.c_str()); lua_setfield(L, -2, "name");
    lua_pushstring(L, dir.c_str());  lua_setfield(L, -2, "dir");
    lua_pushstring(L, dir.c_str());
    lua_pushvalue(L, -3);                                       // env как второй upvalue
    lua_pushcclosure(L, l_mod_include, 2);
    lua_setfield(L, -2, "include");
    lua_setfield(L, -2, "MOD");

    // Своя таблица love у каждого мода: колбэки (love.draw, love.update...) пишутся в неё, а функции API
    // (love.graphics и т.д.) читаются из общей через __index. Раздаёт колбэки lib/bp/love.lua.
    lua_getglobal(L, "love");
    if (lua_istable(L, -1)) {
        lua_newtable(L);                                        // proxy
        lua_newtable(L);
        lua_pushvalue(L, -3); lua_setfield(L, -2, "__index");
        lua_setmetatable(L, -2);
        lua_pushvalue(L, -1); lua_setfield(L, -4, "love");      // env.love = proxy
        lua_getfield(L, LUA_REGISTRYINDEX, kLoveProxies);
        lua_createtable(L, 0, 2);
        lua_pushstring(L, name.c_str()); lua_setfield(L, -2, "name");
        lua_pushvalue(L, -3);            lua_setfield(L, -2, "love");
        lua_rawseti(L, -2, (lua_Integer)lua_rawlen(L, -2) + 1);
        lua_pop(L, 2);                                          // список, proxy
    }
    lua_pop(L, 1);                                              // love
}

void bindings_fire(lua_State* L, const char* name, const PushArgs& push) {
    if (!L || !name) return;
    const int top = lua_gettop(L);
#ifdef BP_USE_RUST_RUNTIME
    // Rust snapshots listener IDs and owns recursion/failure policy. Only the
    // native adapter touches lua_State, references, and Lua's C++ exceptions.
    uint8_t rejected=0;void* dispatch=bp_rs_event_begin(name,&rejected);
    if(!dispatch){if(rejected)logf("Lua: event recursion limit reached: %s",name);return;}
    struct EndDispatch{void* ptr;~EndDispatch(){bp_rs_event_end(ptr);}} guard{dispatch};
    uint64_t id=0;const char* mod=nullptr;
    while(int ref=bp_rs_event_next(dispatch,&id,&mod)){
        lua_rawgeti(L,LUA_REGISTRYINDEX,ref);
        if(!lua_isfunction(L,-1)){lua_pop(L,1);continue;}
        std::string owner=mod?mod:"?",what=std::string(name)+" @ "+owner;bool ok=false;
        {ModScope scope(owner);int nargs=push?push(L):0;ok=bindings_call(L,nargs,0,what.c_str(),host_of(L)->callback_instruction_budget());}
        if(int disabled=bp_rs_event_result(id,ok?1:0)){luaL_unref(L,LUA_REGISTRYINDEX,disabled);logf("Lua: обработчик '%s' отключён после %d ошибок подряд",what.c_str(),5);}
    }
    lua_settop(L,top);
#else
    lua_getfield(L, LUA_REGISTRYINDEX, kEvents);
    lua_getfield(L, -1, name);
    if (!lua_istable(L, -1)) { lua_settop(L, top); return; }
    const int list = lua_gettop(L);
    lua_getfield(L,list,"depth");const int depth=(int)lua_tointeger(L,-1);lua_pop(L,1);
    // Prevent event recursion from exhausting the native stack. Ordinary nested
    // emit() still works; only an unbounded same-event recursion is rejected.
    if(depth>=32){logf("Lua: слишком глубокая рекурсия события '%s'",name);lua_settop(L,top);return;}
    lua_pushinteger(L,depth+1);lua_setfield(L,list,"depth");
    const int n = (int)lua_rawlen(L, list); // additions run on the next emission
    for (int i = 1; i <= n; ++i) {
        lua_rawgeti(L, list, i);
        if (!lua_istable(L, -1)) { lua_pop(L, 1); mark_event_dirty(L,list); continue; }
        lua_getfield(L, -1, "mod");
        std::string owner=lua_tostring(L,-1)?lua_tostring(L,-1):"?";
        std::string what=std::string(name)+" @ "+owner;
        lua_pop(L,1);
        lua_getfield(L, -1, "fn");
        if (!lua_isfunction(L, -1)) { lua_pop(L, 2); mark_event_dirty(L,list); continue; }
        bool ok;
        {
            ModScope scope(owner);
            int nargs=push?push(L):0;
            ok=bindings_call(L,nargs,0,what.c_str(),host_of(L)->callback_instruction_budget());
        }
        lua_getfield(L,-1,"fails");int fails=(int)lua_tointeger(L,-1);lua_pop(L,1);
        if(ok){if(fails){lua_pushinteger(L,0);lua_setfield(L,-2,"fails");}}
        else{
            lua_pushinteger(L,++fails);lua_setfield(L,-2,"fails");
            if(fails>=kMaxFailsBeforeDisable){
                logf("Lua: обработчик '%s' отключён после %d ошибок подряд",what.c_str(),fails);
                lua_pushnil(L);lua_setfield(L,-2,"fn");mark_event_dirty(L,list);
            }
        }
        lua_pop(L,1);
    }
    lua_pushinteger(L,depth);lua_setfield(L,list,"depth");
    if(depth==0){
        lua_getfield(L,list,"dirty");bool dirty=lua_toboolean(L,-1)!=0;lua_pop(L,1);
        // Include all callbacks added while dispatching, not just the original n.
        if(dirty)compact_event_list(L,list);
    }
    lua_settop(L,top);
#endif
}

int bindings_console_dispatch(lua_State* L, const char* cmdline) {
    std::string s = cmdline ? cmdline : "";
    size_t a = 0;
    while (a < s.size() && isspace((unsigned char)s[a])) ++a;
    size_t b = a;
    while (b < s.size() && !isspace((unsigned char)s[b])) ++b;
    if (a == b) return 0;
    std::string up = s.substr(a, b - a);
    for (auto& c : up) c = (char)toupper((unsigned char)c);
    std::string rest = s.substr(b);
    size_t r0 = 0; while (r0 < rest.size() && isspace((unsigned char)rest[r0])) ++r0;
    size_t r1 = rest.size(); while (r1 > r0 && isspace((unsigned char)rest[r1 - 1])) --r1;
    rest = rest.substr(r0, r1 - r0);

    int top = lua_gettop(L);
    lua_getfield(L, LUA_REGISTRYINDEX, kCommands);
    lua_getfield(L, -1, up.c_str());
    if (!lua_istable(L, -1)) { lua_settop(L, top); return 0; }
    lua_getfield(L,-1,"mod");std::string owner=lua_tostring(L,-1)?lua_tostring(L,-1):"?";lua_pop(L,1);
    lua_getfield(L, -1, "fn");
    if (!lua_isfunction(L, -1)) { lua_settop(L, top); return 0; }
    ModScope scope(owner);
    lua_pushlstring(L, rest.data(), rest.size());
    std::vector<std::string> argv; split_args(rest, argv);
    lua_createtable(L, (int)argv.size(), 0);
    for (size_t i = 0; i < argv.size(); ++i) { lua_pushlstring(L, argv[i].data(), argv[i].size()); lua_rawseti(L, -2, (lua_Integer)i + 1); }
    std::string what = "команда " + up;
    int handled = 1;
    if (bindings_call(L, 2, 1, what.c_str(),host_of(L)->callback_instruction_budget())) {
        if (lua_isboolean(L, -1) && !lua_toboolean(L, -1)) handled = 0;
        else if (lua_type(L, -1) == LUA_TSTRING || lua_type(L, -1) == LUA_TNUMBER) {   // ответ команды — в консоль
            std::string out = lua_tostring(L, -1);
            log_line((std::string("консоль: ") + cmdline + " -> " + out).c_str());   // ответ команды — и в журнал
            if (out.empty() || out.back() != '\n') out += "\n";
            LuaHost* h = host_of(L);
            if (h->providers().console_print) h->providers().console_print(out.c_str()); else { console_tap(out.c_str()); log_line(out.c_str()); }
        }
    }
    lua_settop(L, top);
    return handled;
}

void bindings_list(lua_State* L, std::vector<std::string>& lines) {
    int top = lua_gettop(L);
    lua_getfield(L, LUA_REGISTRYINDEX, kCommands);
    lua_pushnil(L);
    while (lua_next(L, -2)) {
        std::string line = std::string("  ") + lua_tostring(L, -2);
        if (lua_istable(L, -1)) {
            lua_getfield(L, -1, "mod");  if (lua_isstring(L, -1)) line += std::string("  [") + lua_tostring(L, -1) + "]";  lua_pop(L, 1);
            lua_getfield(L, -1, "help"); if (lua_isstring(L, -1)) line += std::string("  ") + lua_tostring(L, -1);        lua_pop(L, 1);
        }
        lines.push_back(line);
        lua_pop(L, 1);
    }
    lua_settop(L, top);
    std::sort(lines.begin(), lines.end());
}

} // namespace bp
