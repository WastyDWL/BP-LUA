// Глобал love (LÖVE 11.5): graphics, mouse, keyboard, timer, window, system, filesystem, math, event; и ui.
// Колбэки love.load/update/draw/mousepressed/... у каждого мода свои: их раздаёт lib/bp/love.lua.
#include "gfx.h"
#include "log.h"
#include "lua_host.h"

#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>

#include <algorithm>
#include <cmath>
#include <cstring>
#include <new>
#include <fstream>
#include <string>
#include <vector>

#include "lua.h"
#include "lauxlib.h"

namespace bp {
namespace gfx {
namespace {

double g_t0 = 0;
double g_fps = 0, g_fps_acc = 0;
int    g_fps_frames = 0;
double g_last_draw = 0;

// ---------------------------------------------------------------- utf8 <-> utf16 (буфер обмена, пути)
std::wstring widen(const std::string& s) {
    int n = MultiByteToWideChar(CP_UTF8, 0, s.data(), (int)s.size(), nullptr, 0);
    std::wstring w((size_t)n, L' ');
    if (n) MultiByteToWideChar(CP_UTF8, 0, s.data(), (int)s.size(), &w[0], n);
    return w;
}
std::string narrow(const wchar_t* w, int len = -1) {
    int n = WideCharToMultiByte(CP_UTF8, 0, w, len, nullptr, 0, nullptr, nullptr);
    if (n <= 0) return std::string();
    std::string s((size_t)n, ' ');
    WideCharToMultiByte(CP_UTF8, 0, w, len, &s[0], n, nullptr, nullptr);
    if (len < 0 && !s.empty() && s.back() == '\0') s.pop_back();
    return s;
}

// ---------------------------------------------------------------- love.timer
int t_getTime(lua_State* L) { lua_pushnumber(L, time_now()); return 1; }
int t_getDelta(lua_State* L) { lua_pushnumber(L, frame_delta()); return 1; }
int t_getFPS(lua_State* L) { lua_pushinteger(L, (lua_Integer)(fps() + 0.5)); return 1; }
int t_getAverageDelta(lua_State* L) { double f = fps(); lua_pushnumber(L, f > 0 ? 1.0 / f : 0); return 1; }
int t_step(lua_State* L) { lua_pushnumber(L, frame_delta()); return 1; }
int t_sleep(lua_State*) { return 0; }      // кадр игры не останавливаем

// ---------------------------------------------------------------- love.window
int w_getMode(lua_State* L) {
    lua_pushinteger(L, screen_width());
    lua_pushinteger(L, screen_height());
    lua_createtable(L, 0, 4);
    lua_pushboolean(L, 0); lua_setfield(L, -2, "fullscreen");
    lua_pushinteger(L, 1); lua_setfield(L, -2, "vsync");
    lua_pushinteger(L, 0); lua_setfield(L, -2, "msaa");
    lua_pushboolean(L, 0); lua_setfield(L, -2, "resizable");
    return 3;
}
int w_getDimensions(lua_State* L) { lua_pushinteger(L, screen_width()); lua_pushinteger(L, screen_height()); return 2; }
int w_true(lua_State* L) { lua_pushboolean(L, 1); return 1; }
int w_false(lua_State* L) { lua_pushboolean(L, 0); return 1; }
int w_one(lua_State* L) { lua_pushnumber(L, 1); return 1; }
int w_same(lua_State* L) { lua_settop(L, 2); if (lua_isnil(L, 2)) { lua_pop(L, 1); return 1; } return 2; }
int w_noop(lua_State*) { return 0; }
int w_getTitle(lua_State* L) { lua_pushstring(L, "Boiling Point"); return 1; }
int w_hasFocus(lua_State* L) {
    DWORD pid = 0;
    HWND f = GetForegroundWindow();
    if (f) GetWindowThreadProcessId(f, &pid);
    lua_pushboolean(L, pid == GetCurrentProcessId());
    return 1;
}

// ---------------------------------------------------------------- love.system
int s_getOS(lua_State* L) { lua_pushstring(L, "Windows"); return 1; }
int s_getProcessorCount(lua_State* L) { SYSTEM_INFO si; GetSystemInfo(&si); lua_pushinteger(L, si.dwNumberOfProcessors); return 1; }
int s_getClipboardText(lua_State* L) {
    std::string out;
    if (OpenClipboard(nullptr)) {
        HANDLE h = GetClipboardData(CF_UNICODETEXT);
        if (h) { const wchar_t* w = (const wchar_t*)GlobalLock(h); if (w) { out = narrow(w); GlobalUnlock(h); } }
        CloseClipboard();
    }
    lua_pushlstring(L, out.data(), out.size());
    return 1;
}
int s_setClipboardText(lua_State* L) {
    std::wstring w = widen(luaL_checkstring(L, 1));
    if (!OpenClipboard(nullptr)) return 0;
    EmptyClipboard();
    HGLOBAL h = GlobalAlloc(GMEM_MOVEABLE, (w.size() + 1) * sizeof(wchar_t));
    if (h) {
        wchar_t* p = (wchar_t*)GlobalLock(h);
        memcpy(p, w.c_str(), (w.size() + 1) * sizeof(wchar_t));
        GlobalUnlock(h);
        if (!SetClipboardData(CF_UNICODETEXT, h)) GlobalFree(h);
    }
    CloseClipboard();
    return 0;
}
int s_openURL(lua_State* L) { lua_pushboolean(L, 0); return 1; }   // из игры ссылки не открываем
int s_getPowerInfo(lua_State* L) { lua_pushstring(L, "unknown"); return 1; }

// ---------------------------------------------------------------- love.filesystem
// Чтение: сначала bp-lua/save (как каталог сохранений LÖVE), потом bp-lua. Запись: только в bp-lua/save.
std::string save_dir() { return root_dir() + "\\save"; }
bool is_abs(const std::string& p) { return p.size() > 1 && (p[1] == ':' || p[0] == '\\' || p[0] == '/'); }
std::string fix(std::string p) { for (auto& c : p) if (c == '/') c = '\\'; return p; }

std::string find_path(const std::string& name) {
    if (is_abs(name)) return fix(name);
    std::string a = save_dir() + "\\" + fix(name);
    if (GetFileAttributesW(widen(a).c_str()) != INVALID_FILE_ATTRIBUTES) return a;
    return root_dir() + "\\" + fix(name);
}
DWORD attrs(const std::string& p) { return GetFileAttributesW(widen(p).c_str()); }

bool make_dirs(const std::string& path) {
    std::string cur;
    for (size_t i = 0; i < path.size(); ++i) {
        cur += path[i];
        if ((path[i] == '\\' || i + 1 == path.size()) && cur.size() > 3) CreateDirectoryW(widen(cur).c_str(), nullptr);
    }
    return attrs(path) != INVALID_FILE_ATTRIBUTES;
}

int f_read(lua_State* L) {
    int a = (lua_type(L, 1) == LUA_TSTRING && lua_type(L, 2) == LUA_TSTRING) ? 2 : 1;   // read([container,] name, [size])
    std::string p = find_path(luaL_checkstring(L, a));
    std::ifstream f(widen(p).c_str(), std::ios::binary);
    if (!f) { lua_pushnil(L); lua_pushfstring(L, "Could not open file %s", lua_tostring(L, a)); return 2; }
    std::string data((std::istreambuf_iterator<char>(f)), std::istreambuf_iterator<char>());
    if (lua_isinteger(L, a + 1)) data.resize(std::min(data.size(), (size_t)lua_tointeger(L, a + 1)));
    lua_pushlstring(L, data.data(), data.size());
    lua_pushinteger(L, (lua_Integer)data.size());
    return 2;
}
int write_impl(lua_State* L, bool append) {
    std::string name = luaL_checkstring(L, 1);
    size_t len = 0;
    const char* data = luaL_checklstring(L, 2, &len);
    if (lua_isinteger(L, 3)) len = std::min(len, (size_t)lua_tointeger(L, 3));
    std::string p = is_abs(name) ? fix(name) : save_dir() + "\\" + fix(name);
    size_t slash = p.find_last_of('\\');
    if (slash != std::string::npos) make_dirs(p.substr(0, slash));
    std::ofstream f(widen(p).c_str(), std::ios::binary | (append ? std::ios::app : std::ios::trunc));
    if (!f) { lua_pushboolean(L, 0); lua_pushfstring(L, "Could not open file %s", name.c_str()); return 2; }
    f.write(data, (std::streamsize)len);
    lua_pushboolean(L, 1);
    return 1;
}
int f_write(lua_State* L) { return write_impl(L, false); }
int f_append(lua_State* L) { return write_impl(L, true); }
int f_getInfo(lua_State* L) {
    std::string p = find_path(luaL_checkstring(L, 1));
    WIN32_FILE_ATTRIBUTE_DATA d;
    if (!GetFileAttributesExW(widen(p).c_str(), GetFileExInfoStandard, &d)) { lua_pushnil(L); return 1; }
    bool dir = (d.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) != 0;
    const char* type = dir ? "directory" : "file";
    if (lua_type(L, 2) == LUA_TSTRING && strcmp(lua_tostring(L, 2), type) != 0) { lua_pushnil(L); return 1; }
    lua_createtable(L, 0, 3);
    lua_pushstring(L, type); lua_setfield(L, -2, "type");
    if (!dir) { lua_pushinteger(L, (lua_Integer)d.nFileSizeLow); lua_setfield(L, -2, "size"); }
    ULARGE_INTEGER t; t.LowPart = d.ftLastWriteTime.dwLowDateTime; t.HighPart = d.ftLastWriteTime.dwHighDateTime;
    lua_pushinteger(L, (lua_Integer)((t.QuadPart - 116444736000000000ULL) / 10000000ULL)); lua_setfield(L, -2, "modtime");
    return 1;
}
int f_exists(lua_State* L) { lua_pushboolean(L, attrs(find_path(luaL_checkstring(L, 1))) != INVALID_FILE_ATTRIBUTES); return 1; }
int f_isFile(lua_State* L) { DWORD a = attrs(find_path(luaL_checkstring(L, 1))); lua_pushboolean(L, a != INVALID_FILE_ATTRIBUTES && !(a & FILE_ATTRIBUTE_DIRECTORY)); return 1; }
int f_isDirectory(lua_State* L) { DWORD a = attrs(find_path(luaL_checkstring(L, 1))); lua_pushboolean(L, a != INVALID_FILE_ATTRIBUTES && (a & FILE_ATTRIBUTE_DIRECTORY)); return 1; }
int f_getDirectoryItems(lua_State* L) {
    std::string dir = luaL_checkstring(L, 1);
    lua_newtable(L);
    int k = 1;
    std::vector<std::string> seen;
    for (const std::string& base : { save_dir() + "\\" + fix(dir), (is_abs(dir) ? fix(dir) : root_dir() + "\\" + fix(dir)) }) {
        WIN32_FIND_DATAW fd;
        HANDLE h = FindFirstFileW(widen(base + "\\*").c_str(), &fd);
        if (h == INVALID_HANDLE_VALUE) continue;
        do {
            std::string n = narrow(fd.cFileName);
            if (n == "." || n == ".." || std::find(seen.begin(), seen.end(), n) != seen.end()) continue;
            seen.push_back(n);
            lua_pushstring(L, n.c_str());
            lua_rawseti(L, -2, k++);
        } while (FindNextFileW(h, &fd));
        FindClose(h);
    }
    return 1;
}
int f_createDirectory(lua_State* L) {
    std::string n = luaL_checkstring(L, 1);
    lua_pushboolean(L, make_dirs(is_abs(n) ? fix(n) : save_dir() + "\\" + fix(n)));
    return 1;
}
int f_remove(lua_State* L) {
    std::string p = save_dir() + "\\" + fix(luaL_checkstring(L, 1));   // удалять можно только в save
    BOOL ok = DeleteFileW(widen(p).c_str()) || RemoveDirectoryW(widen(p).c_str());
    lua_pushboolean(L, ok);
    return 1;
}
int f_load(lua_State* L) {
    std::string name = luaL_checkstring(L, 1);
    std::string p = find_path(name);
    if (luaL_loadfilex(L, p.c_str(), "t") != LUA_OK) { lua_pushnil(L); lua_insert(L, -2); return 2; }
    return 1;
}
int f_lines_iter(lua_State* L) {
    std::string* data = (std::string*)lua_touserdata(L, lua_upvalueindex(1));
    size_t pos = (size_t)lua_tointeger(L, lua_upvalueindex(2));
    if (pos >= data->size()) return 0;
    size_t e = data->find('\n', pos);
    if (e == std::string::npos) e = data->size();
    size_t end = (e > pos && (*data)[e - 1] == '\r') ? e - 1 : e;
    lua_pushlstring(L, data->data() + pos, end - pos);
    lua_pushinteger(L, (lua_Integer)(e + 1));
    lua_replace(L, lua_upvalueindex(2));
    return 1;
}
int f_str_gc(lua_State* L) { ((std::string*)lua_touserdata(L, 1))->~basic_string(); return 0; }
int f_lines(lua_State* L) {
    std::string p = find_path(luaL_checkstring(L, 1));
    std::ifstream f(widen(p).c_str(), std::ios::binary);
    if (!f) return luaL_error(L, "Could not open file %s", lua_tostring(L, 1));
    void* mem = lua_newuserdatauv(L, sizeof(std::string), 0);
    new (mem) std::string((std::istreambuf_iterator<char>(f)), std::istreambuf_iterator<char>());
    if (luaL_newmetatable(L, "bp.lines")) { lua_pushcfunction(L, f_str_gc); lua_setfield(L, -2, "__gc"); }
    lua_setmetatable(L, -2);
    lua_pushinteger(L, 0);
    lua_pushcclosure(L, f_lines_iter, 2);
    return 1;
}
int f_getSource(lua_State* L) { lua_pushstring(L, root_dir().c_str()); return 1; }
int f_getSaveDirectory(lua_State* L) { lua_pushstring(L, save_dir().c_str()); return 1; }
int f_getIdentity(lua_State* L) { lua_pushstring(L, "bp-lua"); return 1; }
int f_getRealDirectory(lua_State* L) {
    std::string p = find_path(luaL_checkstring(L, 1));
    lua_pushstring(L, p.rfind(save_dir(), 0) == 0 ? save_dir().c_str() : root_dir().c_str());
    return 1;
}

// ---------------------------------------------------------------- love.math
int mth_colorFromBytes(lua_State* L) { int n = lua_gettop(L); for (int i = 1; i <= n; ++i) lua_pushnumber(L, luaL_checknumber(L, i) / 255.0); return n; }
int mth_colorToBytes(lua_State* L) {
    int n = lua_gettop(L);
    for (int i = 1; i <= n; ++i) lua_pushinteger(L, (lua_Integer)std::floor(std::min(std::max(luaL_checknumber(L, i), 0.0), 1.0) * 255.0 + 0.5));
    return n;
}
double to_linear(double c) { return c <= 0.04045 ? c / 12.92 : std::pow((c + 0.055) / 1.055, 2.4); }
double to_gamma(double c) { return c <= 0.0031308 ? c * 12.92 : 1.055 * std::pow(c, 1 / 2.4) - 0.055; }
int mth_gammaToLinear(lua_State* L) { int n = lua_gettop(L); for (int i = 1; i <= n; ++i) lua_pushnumber(L, to_linear(luaL_checknumber(L, i))); return n; }
int mth_linearToGamma(lua_State* L) { int n = lua_gettop(L); for (int i = 1; i <= n; ++i) lua_pushnumber(L, to_gamma(luaL_checknumber(L, i))); return n; }

// ---------------------------------------------------------------- ui (своё, не из LÖVE)
// ui.capture(true | false | "mouse") — "mouse": забрать у игры только мышь (камера стоит), клавиатура остаётся игре
int ui_capture(lua_State* L) {
    if (lua_type(L, 1) == LUA_TSTRING && strcmp(lua_tostring(L, 1), "mouse") == 0) { set_capture_mode(true, true); return 0; }
    set_capture_mode(lua_isnone(L, 1) ? true : lua_toboolean(L, 1) != 0, false);
    return 0;
}
int ui_captured(lua_State* L) { lua_pushboolean(L, captured()); return 1; }
// ui.screenshot("имя.bmp") — снимок экрана в bp-lua/save (или по абсолютному пути) в ближайшем кадре
int ui_screenshot(lua_State* L) {
    std::string n = luaL_checkstring(L, 1);
    std::string p = (n.size() > 1 && n[1] == ':') ? n : save_dir() + "\\" + n;
    request_screenshot(p.c_str());
    lua_pushstring(L, p.c_str());
    return 1;
}
int ui_cursor(lua_State* L) { set_cursor_visible(lua_toboolean(L, 1) != 0); return 0; }

int love_getVersion(lua_State* L) { lua_pushinteger(L, 11); lua_pushinteger(L, 5); lua_pushinteger(L, 0); lua_pushstring(L, "Mysterious Mysteries"); return 4; }
int love_noop(lua_State*) { return 0; }

double qpc_now() {
    static LARGE_INTEGER f = {};
    if (!f.QuadPart) QueryPerformanceFrequency(&f);
    LARGE_INTEGER c; QueryPerformanceCounter(&c);
    return (double)c.QuadPart / (double)f.QuadPart;
}

} // namespace

double time_now() { if (!g_t0) g_t0 = qpc_now(); return qpc_now() - g_t0; }
double frame_delta() { return LuaHost::get().last_dt(); }
double fps() { return g_fps; }
void count_frame() {
    double now = time_now();
    if (g_last_draw > 0) { g_fps_acc += now - g_last_draw; ++g_fps_frames; }
    g_last_draw = now;
    if (g_fps_acc >= 1.0) { g_fps = g_fps_frames / g_fps_acc; g_fps_acc = 0; g_fps_frames = 0; }
}

void open_lua(lua_State* L) {
    set_capture(false);                         // новое состояние Lua (перезагрузка) — захват снят
    set_cursor_visible(true);
    time_now();

    lua_newtable(L);                            // love
    open_graphics(L);       lua_setfield(L, -2, "graphics");
    open_image(L);          lua_setfield(L, -2, "image");
    open_mouse_keyboard(L);

    static const luaL_Reg timer[] = { { "getTime", t_getTime }, { "getDelta", t_getDelta }, { "getFPS", t_getFPS },
        { "getAverageDelta", t_getAverageDelta }, { "step", t_step }, { "sleep", t_sleep }, { nullptr, nullptr } };
    static const luaL_Reg window[] = { { "getMode", w_getMode }, { "getDimensions", w_getDimensions },
        { "hasFocus", w_hasFocus }, { "hasMouseFocus", w_hasFocus }, { "isVisible", w_true }, { "isOpen", w_true },
        { "isMinimized", w_false }, { "isMaximized", w_false }, { "getFullscreen", w_false }, { "getDPIScale", w_one },
        { "getPixelScale", w_one }, { "toPixels", w_same }, { "fromPixels", w_same }, { "getTitle", w_getTitle },
        { "setTitle", w_noop }, { "setMode", w_false }, { "updateMode", w_false }, { "setFullscreen", w_false },
        { "setIcon", w_false }, { "getVSync", w_one }, { "setVSync", w_noop }, { "requestAttention", w_noop },
        { "showMessageBox", w_false }, { "close", w_noop }, { nullptr, nullptr } };
    static const luaL_Reg sys[] = { { "getOS", s_getOS }, { "getProcessorCount", s_getProcessorCount },
        { "getClipboardText", s_getClipboardText }, { "setClipboardText", s_setClipboardText },
        { "openURL", s_openURL }, { "getPowerInfo", s_getPowerInfo }, { "vibrate", w_noop }, { nullptr, nullptr } };
    static const luaL_Reg fs[] = { { "read", f_read }, { "write", f_write }, { "append", f_append },
        { "getInfo", f_getInfo }, { "exists", f_exists }, { "isFile", f_isFile }, { "isDirectory", f_isDirectory },
        { "getDirectoryItems", f_getDirectoryItems }, { "createDirectory", f_createDirectory }, { "remove", f_remove },
        { "load", f_load }, { "lines", f_lines }, { "getSource", f_getSource }, { "getSourceBaseDirectory", f_getSource },
        { "getWorkingDirectory", f_getSource }, { "getSaveDirectory", f_getSaveDirectory }, { "getUserDirectory", f_getSaveDirectory },
        { "getAppdataDirectory", f_getSaveDirectory }, { "getIdentity", f_getIdentity }, { "setIdentity", w_noop },
        { "getRealDirectory", f_getRealDirectory }, { "mount", w_false }, { "unmount", w_false }, { "isFused", w_false },
        { "setSymlinksEnabled", w_noop }, { "areSymlinksEnabled", w_false }, { nullptr, nullptr } };
    static const luaL_Reg math[] = { { "colorFromBytes", mth_colorFromBytes }, { "colorToBytes", mth_colorToBytes },
        { "gammaToLinear", mth_gammaToLinear }, { "linearToGamma", mth_linearToGamma }, { nullptr, nullptr } };
    static const luaL_Reg event[] = { { "quit", love_noop }, { "push", love_noop }, { "pump", love_noop },
        { "clear", love_noop }, { nullptr, nullptr } };

    lua_newtable(L); luaL_setfuncs(L, timer, 0);  lua_setfield(L, -2, "timer");
    lua_newtable(L); luaL_setfuncs(L, window, 0); lua_setfield(L, -2, "window");
    lua_newtable(L); luaL_setfuncs(L, sys, 0);    lua_setfield(L, -2, "system");
    lua_newtable(L); luaL_setfuncs(L, fs, 0);     lua_setfield(L, -2, "filesystem");
    lua_newtable(L); luaL_setfuncs(L, math, 0);   lua_setfield(L, -2, "math");
    lua_newtable(L); luaL_setfuncs(L, event, 0);  lua_setfield(L, -2, "event");
    lua_pushcfunction(L, love_getVersion); lua_setfield(L, -2, "getVersion");
    lua_pushstring(L, "bp-lua"); lua_setfield(L, -2, "_os_host");
    lua_setglobal(L, "love");

    static const luaL_Reg ui[] = { { "capture", ui_capture }, { "captured", ui_captured }, { "screenshot", ui_screenshot }, { "cursor", ui_cursor }, { nullptr, nullptr } };
    lua_newtable(L); luaL_setfuncs(L, ui, 0); lua_setglobal(L, "ui");
}

void shutdown() {
    set_capture(false);
    input_detach();
}

} // namespace gfx
} // namespace bp
