// Кэш файлов ресурсов мультиплеера по SHA-256 (описание — rescache.h, спецификация —
// docs/multiplayer/SPEC-res-delivery.md). Куски пишутся сразу на диск (гигабайтные файлы не держатся в памяти).
#include "rescache.h"
#include "sha256_win.h"
#include <windows.h>
#include <cstdio>
#include <map>
#include <string>

#include "lua.h"
#include "lauxlib.h"

namespace bp::rescache {
namespace {

std::string g_dir;
std::map<std::string, FILE*> g_open;      // sha -> открытый <sha>.part

bool valid_sha(const char* s, size_t n) {
    if (n != 64) return false;
    for (size_t i = 0; i < n; ++i) if (!((s[i] >= '0' && s[i] <= '9') || (s[i] >= 'a' && s[i] <= 'f'))) return false;
    return true;
}
std::string check_sha(lua_State* L, int i) {
    size_t n = 0;
    const char* s = luaL_checklstring(L, i, &n);
    if (!valid_sha(s, n)) luaL_error(L, "rescache: неверный sha256");
    if (g_dir.empty()) luaL_error(L, "rescache: папка не задана (rescache.dir)");
    return std::string(s, n);
}
std::string final_path(const std::string& sha) { return g_dir + "\\" + sha; }
std::string part_path(const std::string& sha) { return g_dir + "\\" + sha + ".part"; }
long long file_size(const std::string& p) {
    WIN32_FILE_ATTRIBUTE_DATA a;
    if (!GetFileAttributesExA(p.c_str(), GetFileExInfoStandard, &a) || (a.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY)) return -1;
    return ((long long)a.nFileSizeHigh << 32) | a.nFileSizeLow;
}
void close_part(const std::string& sha) {
    auto it = g_open.find(sha);
    if (it != g_open.end()) { std::fclose(it->second); g_open.erase(it); }
}
void make_dirs(const std::string& path) {
    for (size_t i = 3; i <= path.size(); ++i) {
        if (i == path.size() || path[i] == '\\' || path[i] == '/') CreateDirectoryA(path.substr(0, i).c_str(), nullptr);
    }
}

int l_dir(lua_State* L) {
    std::string d = luaL_checkstring(L, 1);
    for (char& c : d) if (c == '/') c = '\\';
    while (!d.empty() && d.back() == '\\') d.pop_back();
    if (d.empty()) return luaL_error(L, "rescache.dir: пустой путь");
    shutdown();
    g_dir = d;
    make_dirs(g_dir);
    lua_pushstring(L, g_dir.c_str());
    return 1;
}
int l_has(lua_State* L) { lua_pushboolean(L, file_size(final_path(check_sha(L, 1))) >= 0); return 1; }
int l_partial(lua_State* L) {
    std::string sha = check_sha(L, 1);
    auto it = g_open.find(sha);
    if (it != g_open.end()) std::fflush(it->second);
    long long n = file_size(part_path(sha));
    lua_pushinteger(L, n > 0 ? n : 0);
    return 1;
}
int l_write(lua_State* L) {
    std::string sha = check_sha(L, 1);
    lua_Integer off = luaL_checkinteger(L, 2);
    size_t n = 0;
    const char* data = luaL_checklstring(L, 3, &n);
    FILE* f = nullptr;
    auto it = g_open.find(sha);
    if (off == 0) {                                     // с начала
        close_part(sha);
        f = std::fopen(part_path(sha).c_str(), "wb");
        if (!f) { lua_pushnil(L); lua_pushstring(L, "не создаётся .part"); return 2; }
        g_open[sha] = f;
    } else {
        if (it != g_open.end()) f = it->second;
        else {
            f = std::fopen(part_path(sha).c_str(), "ab");
            if (!f) { lua_pushnil(L); lua_pushstring(L, "нет .part для докачки"); return 2; }
            _fseeki64(f, 0, SEEK_END);                  // у "ab" до первой записи позиция 0 (MSVC) — сверка ниже
            g_open[sha] = f;
        }
        long long cur = _ftelli64(f);
        if (cur != off) { lua_pushnil(L); lua_pushfstring(L, "смещение %I не совпадает с .part (%I)", (lua_Integer)off, (lua_Integer)cur); return 2; }
    }
    if (n && std::fwrite(data, 1, n, f) != n) { lua_pushnil(L); lua_pushstring(L, "ошибка записи (диск полон?)"); return 2; }
    lua_pushboolean(L, 1);
    return 1;
}
int l_finish(lua_State* L) {
    std::string sha = check_sha(L, 1);
    close_part(sha);
    std::string part = part_path(sha), hex, err;
    uint64_t size = 0;
    if (!bp::sha256_file(part, hex, size, err)) { lua_pushnil(L); lua_pushstring(L, err.c_str()); return 2; }
    if (hex != sha) {
        DeleteFileA(part.c_str());
        lua_pushnil(L); lua_pushfstring(L, "хэш не совпал (%s)", hex.c_str());
        return 2;
    }
    std::string fin = final_path(sha);
    if (!MoveFileExA(part.c_str(), fin.c_str(), MOVEFILE_REPLACE_EXISTING)) {
        lua_pushnil(L); lua_pushstring(L, "не переименовывается .part"); return 2;
    }
    lua_pushboolean(L, 1);
    return 1;
}
int l_drop(lua_State* L) {
    std::string sha = check_sha(L, 1);
    close_part(sha);
    DeleteFileA(part_path(sha).c_str());
    DeleteFileA(final_path(sha).c_str());
    return 0;
}
int l_path(lua_State* L) { lua_pushstring(L, final_path(check_sha(L, 1)).c_str()); return 1; }

} // namespace

void open(lua_State* L) {
    static const luaL_Reg f[] = {
        { "dir", l_dir }, { "has", l_has }, { "partial", l_partial }, { "write", l_write }, { "finish", l_finish },
        { "drop", l_drop }, { "path", l_path }, { nullptr, nullptr } };
    lua_newtable(L);
    luaL_setfuncs(L, f, 0);
    lua_setglobal(L, "rescache");
}

void shutdown() {
    for (auto& kv : g_open) std::fclose(kv.second);
    g_open.clear();
}

} // namespace bp::rescache
