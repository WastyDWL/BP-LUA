// bp-lua-sandbox.exe — просмотр Lua-интерфейсов без игры: своё окно и устройство D3D9, тот же код графики,
// ввода и Lua-хоста, что в плагине.
//
// Как открыть мод:
//   * перетащить папку мода (с main.lua) или файл .lua на окно или на сам exe ("Открыть с помощью");
//   * Ctrl+O — выбрать main.lua / .lua, Ctrl+Shift+O — выбрать папку мода;
//   * в командной строке: bp-lua-sandbox.exe <папка мода | файл.lua> [ещё...]
// Перетащите картинку (PNG/JPG/BMP/TGA, например скриншот игры) — она станет фоном; Ctrl+B — убрать фон.
// Моды перезагружаются сами, когда сохраняется любой их .lua (и библиотека bp); F5 — перезагрузить вручную.
// Shift при перетаскивании — добавить мод к открытым, без Shift — заменить. F1 — строка состояния.
// Окно можно растягивать; Ctrl+1/2/3 — 1280×720, 1600×900, 1920×1080.
//
// Библиотека bp ищется рядом: <exe>\lib, <exe>\..\lib (в игре), <exe>\bp-lua\lib (сборка в build\).
// Папка игры (для картинок "game:...") — переменная BP_GAME_DIR, иначе вверх от exe до Xenus.exe.
// Сохранения модов (love.filesystem) — %LOCALAPPDATA%\bp-lua-sandbox.
// Для IDE: --data-dir <абсолютная папка> для отдельной сессии, --log <абсолютный файл> для её журнала.
// --log дописывает в файл; для каждого запуска IDE следует выбирать новый файл. --data-dir несовместим с --root.
//
// Для тестов (как раньше): --root <папка с lib и mods> [--size WxH] [--frames N --shot out.bmp]
//                          [--move X,Y@F] [--click X,Y@F] [--down/--up X,Y@F] [--wheel D@F]
//                          [--key NAME@F] [--text STR@F] [--bg R,G,B] [--background картинка]
#include "config.h"
#include "gfx.h"
#include "hud.h"
#include "log.h"
#include "lua_host.h"
#include "platform.h"
#include "lua.h"
#include "lauxlib.h"

#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#include <shellapi.h>
#include <shlobj.h>
#include <commdlg.h>
#include <d3d9.h>

#include <algorithm>
#include <cstdio>
#include <cstdlib>
#include <mutex>
#include <string>
#include <vector>

extern "C" {
unsigned char* stbi_load_from_memory(const unsigned char* buf, int len, int* x, int* y, int* comp, int req_comp);   // из gfx_render.cpp
void stbi_image_free(void* retval_from_stbi_load);
}

namespace {

// ------------------------------------------------------------------ строки
std::string to_utf8(const std::wstring& w) {
    int n = WideCharToMultiByte(CP_UTF8, 0, w.c_str(), -1, nullptr, 0, nullptr, nullptr);
    std::string s((size_t)(n > 0 ? n - 1 : 0), ' ');
    if (n > 1) WideCharToMultiByte(CP_UTF8, 0, w.c_str(), -1, &s[0], n, nullptr, nullptr);
    return s;
}
std::wstring to_wide(const std::string& s) {
    int n = MultiByteToWideChar(CP_UTF8, 0, s.c_str(), -1, nullptr, 0);
    std::wstring w((size_t)(n > 0 ? n - 1 : 0), L' ');
    if (n > 1) MultiByteToWideChar(CP_UTF8, 0, s.c_str(), -1, &w[0], n);
    return w;
}
// Путь для fopen/CreateFileA и Lua: короткое ANSI-имя, если в пути есть не-ANSI символы
std::string to_ansi_path(const std::wstring& w) {
    // Сохраняем читаемое имя, если системная кодировка представляет его без потерь.
    // Короткое имя требуется только для несовместимого или слишком длинного пути.
    auto convert = [](const std::wstring& p, bool strict) -> std::string {
        const UINT cp = GetACP();
        BOOL used = FALSE;
        DWORD flags = strict && cp != CP_UTF8 ? WC_NO_BEST_FIT_CHARS : 0;
        BOOL* used_ptr = strict && cp != CP_UTF8 ? &used : nullptr;
        int n = WideCharToMultiByte(cp, flags, p.c_str(), -1, nullptr, 0, nullptr, used_ptr);
        if (n <= 1 || used) return {};
        std::string out((size_t)n, '\0');
        used = FALSE;
        if (!WideCharToMultiByte(cp, flags, p.c_str(), -1, &out[0], n, nullptr, used_ptr) || used) return {};
        out.pop_back();
        return out;
    };
    if (w.size() < MAX_PATH) {
        std::string exact = convert(w, true);
        if (!exact.empty()) return exact;
    }
    wchar_t sh[MAX_PATH * 2] = {};
    DWORD len = GetShortPathNameW(w.c_str(), sh, MAX_PATH * 2);
    if (len && len < MAX_PATH * 2) {
        std::string short_name = convert(sh, true);
        if (!short_name.empty()) return short_name;
    }
    return convert(w, false);
}

bool is_dir_w(const std::wstring& p) { DWORD a = GetFileAttributesW(p.c_str()); return a != INVALID_FILE_ATTRIBUTES && (a & FILE_ATTRIBUTE_DIRECTORY); }
bool is_file_w(const std::wstring& p) { DWORD a = GetFileAttributesW(p.c_str()); return a != INVALID_FILE_ATTRIBUTES && !(a & FILE_ATTRIBUTE_DIRECTORY); }
std::wstring lower(std::wstring s) { for (auto& c : s) c = (wchar_t)towlower(c); return s; }
bool ends_with(const std::wstring& s, const std::wstring& e) { return s.size() >= e.size() && lower(s.substr(s.size() - e.size())) == e; }
bool is_image(const std::wstring& p) {
    for (const wchar_t* e : { L".png", L".jpg", L".jpeg", L".bmp", L".tga" }) if (ends_with(p, e)) return true;
    return false;
}
std::wstring parent_of(const std::wstring& p) { size_t s = p.find_last_of(L"\\/"); return s == std::wstring::npos ? p : p.substr(0, s); }
std::wstring exe_dir() { wchar_t b[MAX_PATH]; GetModuleFileNameW(nullptr, b, MAX_PATH); return parent_of(b); }
std::wstring full_path(const std::wstring& p) { wchar_t b[MAX_PATH * 2]; return GetFullPathNameW(p.c_str(), MAX_PATH * 2, b, nullptr) ? std::wstring(b) : p; }

// ------------------------------------------------------------------ состояние песочницы
struct Sandbox {
    bp::Config cfg;
    std::vector<std::wstring> mods;          // открытые моды (папки или .lua)
    std::wstring lib_dir, game_dir, data_dir, ui_file, background;
    HWND hwnd = nullptr;
    std::wstring session_log;
    std::mutex session_log_mu;
    std::mutex err_mu;
    std::vector<std::string> errors;         // последние ошибки Lua (для экрана)
    bool want_reload = false, want_open = false, want_open_dir = false, show_ui = true;
    int new_w = 0, new_h = 0;                // изменение размера окна
    unsigned long long stamp = 0;            // «отпечаток» времён изменения файлов для автоперезагрузки
} g;

void on_log_line(const char* s) {
    // В отдельной IDE-сессии не используем ANSI-путь общего журнала. Wide fopen
    // позволяет записывать даже имя с Unicode вне системной кодировки Windows.
    if (!g.session_log.empty()) {
        std::lock_guard<std::mutex> lk(g.session_log_mu);
        if (FILE* f = _wfopen(g.session_log.c_str(), L"ab")) {
            ::fprintf(f, "[%9.3f t%u] %s\n", bp::plat::now_seconds(), (unsigned)bp::plat::thread_id(), s);
            fclose(f);
        }
    }
    std::string l = s;
    bool err = l.find("ERROR") != std::string::npos || l.find("ошибка") != std::string::npos ||
               l.find("ОШИБКА") != std::string::npos || l.find("PANIC") != std::string::npos;
    if (!err) return;
    size_t nl = l.find('\n');                          // трассировку стека не показываем — она в журнале
    if (nl != std::string::npos) l = l.substr(0, nl);
    std::lock_guard<std::mutex> lk(g.err_mu);
    if (!g.errors.empty()) {                           // повтор той же ошибки каждый кадр — одна строка со счётчиком
        std::string& last = g.errors.back();
        size_t x = last.rfind("  (x");
        std::string base = x == std::string::npos ? last : last.substr(0, x);
        if (base == l) {
            int n = x == std::string::npos ? 1 : atoi(last.c_str() + x + 4);
            last = l + "  (x" + std::to_string(n + 1) + ")";
            return;
        }
    }
    g.errors.push_back(l);
    if (g.errors.size() > 6) g.errors.erase(g.errors.begin());
}

unsigned long long current_stamp();
void apply_mods() {
    g.cfg.explicit_mod_paths = true;
    g.cfg.mod_paths.clear();
    for (auto& m : g.mods) g.cfg.mod_paths.push_back(to_ansi_path(m));
    std::string title = "bp-lua sandbox";
    if (!g.mods.empty()) {
        title += " — ";
        for (size_t i = 0; i < g.mods.size(); ++i) {
            std::wstring m = g.mods[i];
            std::wstring name = ends_with(m, L"\\main.lua") ? parent_of(m) : m;
            size_t s = name.find_last_of(L"\\/");
            title += (i ? ", " : "") + to_utf8(s == std::wstring::npos ? name : name.substr(s + 1));
        }
    }
    if (g.hwnd) SetWindowTextW(g.hwnd, to_wide(title).c_str());
    { std::lock_guard<std::mutex> lk(g.err_mu); g.errors.clear(); }
    g.want_reload = true;
    g.stamp = current_stamp();                     // новые файлы — не повод для второй перезагрузки
}

void open_paths(const std::vector<std::wstring>& paths, bool add) {
    std::vector<std::wstring> mods;
    for (auto& p0 : paths) {
        std::wstring p = full_path(p0);
        if (is_image(p)) { g.background = p; continue; }
        if (is_dir_w(p) || (is_file_w(p) && ends_with(p, L".lua"))) mods.push_back(p);
    }
    if (mods.empty()) return;
    if (!add) g.mods.clear();
    for (auto& m : mods) if (std::find(g.mods.begin(), g.mods.end(), m) == g.mods.end()) g.mods.push_back(m);
    apply_mods();
}

// ------------------------------------------------------------------ диалоги
void dialog_open_file(HWND h) {
    wchar_t file[MAX_PATH * 4] = {};
    OPENFILENAMEW of = {};
    of.lStructSize = sizeof(of);
    of.hwndOwner = h;
    of.lpstrFilter = L"Мод (main.lua, *.lua)\0*.lua\0Картинка-фон\0*.png;*.jpg;*.jpeg;*.bmp;*.tga\0Все файлы\0*.*\0";
    of.lpstrFile = file;
    of.nMaxFile = MAX_PATH * 4;
    of.lpstrTitle = L"Открыть мод (main.lua) или картинку для фона";
    of.Flags = OFN_FILEMUSTEXIST | OFN_EXPLORER | OFN_NOCHANGEDIR;
    if (GetOpenFileNameW(&of)) open_paths({ file }, (GetKeyState(VK_SHIFT) & 0x8000) != 0);
}
void dialog_open_folder(HWND h) {
    IFileOpenDialog* dlg = nullptr;
    if (FAILED(CoCreateInstance(CLSID_FileOpenDialog, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&dlg)))) return;
    DWORD opt = 0;
    dlg->GetOptions(&opt);
    dlg->SetOptions(opt | FOS_PICKFOLDERS | FOS_FORCEFILESYSTEM);
    dlg->SetTitle(L"Папка мода (с main.lua)");
    if (SUCCEEDED(dlg->Show(h))) {
        IShellItem* it = nullptr;
        if (SUCCEEDED(dlg->GetResult(&it))) {
            PWSTR p = nullptr;
            if (SUCCEEDED(it->GetDisplayName(SIGDN_FILESYSPATH, &p))) { open_paths({ p }, false); CoTaskMemFree(p); }
            it->Release();
        }
    }
    dlg->Release();
}

// ------------------------------------------------------------------ автоперезагрузка: времена изменения .lua
void stamp_dir(const std::wstring& dir, unsigned long long& acc, int depth) {
    WIN32_FIND_DATAW fd;
    HANDLE h = FindFirstFileW((dir + L"\\*").c_str(), &fd);
    if (h == INVALID_HANDLE_VALUE) return;
    do {
        std::wstring n = fd.cFileName;
        if (n == L"." || n == L"..") continue;
        if (fd.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) { if (depth < 4 && n != L"save") stamp_dir(dir + L"\\" + n, acc, depth + 1); }
        else if (ends_with(n, L".lua") || is_image(n) || ends_with(n, L".ttf") || ends_with(n, L".dds")) {
            acc = acc * 31 + (((unsigned long long)fd.ftLastWriteTime.dwHighDateTime << 32) | fd.ftLastWriteTime.dwLowDateTime) + fd.nFileSizeLow;
        }
    } while (FindNextFileW(h, &fd));
    FindClose(h);
}
unsigned long long current_stamp() {
    unsigned long long acc = 1469598103934665603ull;
    for (auto& m : g.mods) {
        if (is_dir_w(m)) stamp_dir(m, acc, 0);
        else {
            // Для отдельного файла не сканируем всё дерево Документов каждые 500 мс.
            // Зависимости многофайлового мода отслеживаются при открытии его папки.
            WIN32_FILE_ATTRIBUTE_DATA fd = {};
            if (GetFileAttributesExW(m.c_str(), GetFileExInfoStandard, &fd))
                acc = acc * 31 + (((unsigned long long)fd.ftLastWriteTime.dwHighDateTime << 32) | fd.ftLastWriteTime.dwLowDateTime) + fd.nFileSizeLow;
        }
    }
    stamp_dir(g.lib_dir, acc, 0);
    return acc;
}

// ------------------------------------------------------------------ фон-картинка
struct Backdrop {
    std::wstring path;
    IDirect3DTexture9* tex = nullptr;
    int w = 0, h = 0;
    void release() { if (tex) { tex->Release(); tex = nullptr; } }
    void load(IDirect3DDevice9* dev, const std::wstring& p) {
        release();
        path = p;
        if (p.empty()) return;
        int n = 0;
        std::string bytes;
        {
            HANDLE f = CreateFileW(p.c_str(), GENERIC_READ, FILE_SHARE_READ, nullptr, OPEN_EXISTING, 0, nullptr);
            if (f != INVALID_HANDLE_VALUE) {
                DWORD size = GetFileSize(f, nullptr), got = 0;
                bytes.resize(size);
                if (!ReadFile(f, &bytes[0], size, &got, nullptr)) bytes.clear();
                CloseHandle(f);
            }
        }
        unsigned char* px = bytes.empty() ? nullptr :
            stbi_load_from_memory((const unsigned char*)bytes.data(), (int)bytes.size(), &w, &h, &n, 4);
        if (!px) { bp::logf("sandbox: не удалось открыть картинку %s", to_utf8(p).c_str()); return; }
        if (SUCCEEDED(dev->CreateTexture(w, h, 1, 0, D3DFMT_A8R8G8B8, D3DPOOL_MANAGED, &tex, nullptr))) {
            D3DLOCKED_RECT lr;
            if (SUCCEEDED(tex->LockRect(0, &lr, nullptr, 0))) {
                for (int y = 0; y < h; ++y) {
                    uint32_t* row = (uint32_t*)((char*)lr.pBits + (size_t)y * lr.Pitch);
                    for (int x = 0; x < w; ++x) {
                        const unsigned char* c = px + ((size_t)y * w + x) * 4;
                        row[x] = ((uint32_t)c[3] << 24) | ((uint32_t)c[0] << 16) | ((uint32_t)c[1] << 8) | c[2];
                    }
                }
                tex->UnlockRect(0);
            }
        }
        stbi_image_free(px);
    }
    void draw(IDirect3DDevice9* dev, int W, int H) {
        if (!tex) return;
        float s = std::max((float)W / w, (float)H / h);           // заполнить окно, сохраняя пропорции
        float dw = w * s, dh = h * s, x0 = (W - dw) / 2, y0 = (H - dh) / 2;
        struct V { float x, y, z, rhw, u, v; } q[4] = {
            { x0 - 0.5f, y0 - 0.5f, 0, 1, 0, 0 }, { x0 + dw - 0.5f, y0 - 0.5f, 0, 1, 1, 0 },
            { x0 - 0.5f, y0 + dh - 0.5f, 0, 1, 0, 1 }, { x0 + dw - 0.5f, y0 + dh - 0.5f, 0, 1, 1, 1 } };
        dev->SetRenderState(D3DRS_ALPHABLENDENABLE, FALSE);
        dev->SetRenderState(D3DRS_ZENABLE, FALSE);
        dev->SetRenderState(D3DRS_CULLMODE, D3DCULL_NONE);
        dev->SetRenderState(D3DRS_LIGHTING, FALSE);
        dev->SetTexture(0, tex);
        dev->SetTextureStageState(0, D3DTSS_COLOROP, D3DTOP_SELECTARG1);
        dev->SetTextureStageState(0, D3DTSS_COLORARG1, D3DTA_TEXTURE);
        dev->SetSamplerState(0, D3DSAMP_MINFILTER, D3DTEXF_LINEAR);
        dev->SetSamplerState(0, D3DSAMP_MAGFILTER, D3DTEXF_LINEAR);
        dev->SetFVF(D3DFVF_XYZRHW | D3DFVF_TEX1);
        dev->DrawPrimitiveUP(D3DPT_TRIANGLESTRIP, 2, q, sizeof(V));
        dev->SetTexture(0, nullptr);
    }
} g_backdrop;

// ------------------------------------------------------------------ Lua: таблица sandbox для интерфейса песочницы
int l_mods(lua_State* L) {
    lua_newtable(L);
    int i = 1;
    for (auto& m : g.mods) { lua_pushstring(L, to_utf8(m).c_str()); lua_rawseti(L, -2, i++); }
    return 1;
}
int l_errors(lua_State* L) {
    std::lock_guard<std::mutex> lk(g.err_mu);
    lua_newtable(L);
    int i = 1;
    for (auto& e : g.errors) { lua_pushstring(L, e.c_str()); lua_rawseti(L, -2, i++); }
    return 1;
}
int l_info(lua_State* L) {
    lua_newtable(L);
    lua_pushstring(L, to_utf8(g.lib_dir).c_str());    lua_setfield(L, -2, "lib");
    lua_pushstring(L, to_utf8(g.game_dir).c_str());   lua_setfield(L, -2, "game");
    lua_pushstring(L, to_utf8(g.data_dir).c_str());   lua_setfield(L, -2, "data");
    lua_pushstring(L, to_utf8(g.background).c_str()); lua_setfield(L, -2, "background");
    lua_pushboolean(L, g.show_ui);                    lua_setfield(L, -2, "show_ui");
    return 1;
}
int l_clear_errors(lua_State*) { std::lock_guard<std::mutex> lk(g.err_mu); g.errors.clear(); return 0; }

// Где искать моды для меню: папка игры (plugins\bp-lua\mods, examples) и папки рядом с библиотекой
int l_sources(lua_State* L) {
    std::vector<std::pair<std::string, std::wstring>> src;
    auto add = [&](const char* title, const std::wstring& dir) {
        if (dir.empty() || !is_dir_w(dir)) return;
        std::wstring f = lower(full_path(dir));
        for (auto& s : src) if (lower(full_path(s.second)) == f) return;
        src.push_back({ title, full_path(dir) });
    };
    if (!g.game_dir.empty()) {
        add("Установленные моды (игра)", g.game_dir + L"\\plugins\\bp-lua\\mods");
        add("Примеры (игра)", g.game_dir + L"\\plugins\\bp-lua\\examples");
    }
    std::wstring base = parent_of(g.lib_dir);
    add("Моды рядом с библиотекой", base + L"\\mods");
    add("Примеры рядом с библиотекой", base + L"\\examples");
    lua_newtable(L);
    int i = 1;
    for (auto& s : src) {
        lua_createtable(L, 0, 2);
        lua_pushstring(L, s.first.c_str());          lua_setfield(L, -2, "title");
        lua_pushstring(L, to_utf8(s.second).c_str()); lua_setfield(L, -2, "path");
        lua_rawseti(L, -2, i++);
    }
    return 1;
}
// Моды в папке: подпапки с main.lua и файлы .lua -> { {name, path, is_dir}, ... } по алфавиту
int l_list(lua_State* L) {
    std::wstring dir = to_wide(luaL_checkstring(L, 1));
    std::vector<std::pair<std::wstring, bool>> items;
    WIN32_FIND_DATAW fd;
    HANDLE h = FindFirstFileW((dir + L"\\*").c_str(), &fd);
    if (h != INVALID_HANDLE_VALUE) {
        do {
            std::wstring n = fd.cFileName;
            if (n.empty() || n[0] == L'.' || n[0] == L'_') continue;
            bool d = (fd.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) != 0;
            if (d ? is_file_w(dir + L"\\" + n + L"\\main.lua") : ends_with(n, L".lua")) items.push_back({ n, d });
        } while (FindNextFileW(h, &fd));
        FindClose(h);
    }
    std::sort(items.begin(), items.end(), [](auto& a, auto& b) { return lower(a.first) < lower(b.first); });
    lua_newtable(L);
    int i = 1;
    for (auto& it : items) {
        std::wstring name = it.second ? it.first : it.first.substr(0, it.first.size() - 4);
        lua_createtable(L, 0, 3);
        lua_pushstring(L, to_utf8(name).c_str());                    lua_setfield(L, -2, "name");
        lua_pushstring(L, to_utf8(dir + L"\\" + it.first).c_str()); lua_setfield(L, -2, "path");
        lua_pushboolean(L, it.second);                               lua_setfield(L, -2, "is_dir");
        lua_rawseti(L, -2, i++);
    }
    return 1;
}
// Открыть мод(ы): sandbox.open(путь | {пути}[, добавить]); пустая таблица — закрыть все
std::vector<std::wstring> g_pending_open;
bool g_pending_add = false, g_pending = false;
int l_open(lua_State* L) {
    g_pending_open.clear();
    if (lua_istable(L, 1)) {
        for (lua_Integer i = 1; ; ++i) {
            lua_rawgeti(L, 1, i);
            if (!lua_isstring(L, -1)) { lua_pop(L, 1); break; }
            g_pending_open.push_back(to_wide(lua_tostring(L, -1)));
            lua_pop(L, 1);
        }
    } else g_pending_open.push_back(to_wide(luaL_checkstring(L, 1)));
    g_pending_add = lua_toboolean(L, 2) != 0;
    g_pending = true;
    return 0;
}
int l_dialog(lua_State* L) {
    const char* k = luaL_optstring(L, 1, "file");
    if (strcmp(k, "folder") == 0) g.want_open_dir = true; else g.want_open = true;
    return 0;
}
// Текст файла (UTF-8) — меню ищет в коде мода клавиши, которыми он открывает окно
int l_read(lua_State* L) {
    std::wstring p = to_wide(luaL_checkstring(L, 1));
    HANDLE f = CreateFileW(p.c_str(), GENERIC_READ, FILE_SHARE_READ, nullptr, OPEN_EXISTING, 0, nullptr);
    if (f == INVALID_HANDLE_VALUE) { lua_pushnil(L); return 1; }
    DWORD size = GetFileSize(f, nullptr), got = 0;
    std::string s(std::min<DWORD>(size, 1 << 20), '\0');
    if (!s.empty() && !ReadFile(f, &s[0], (DWORD)s.size(), &got, nullptr)) got = 0;
    CloseHandle(f);
    lua_pushlstring(L, s.data(), got);
    return 1;
}

void open_sandbox_lib(lua_State* L) {
    static const luaL_Reg fns[] = { { "mods", l_mods }, { "errors", l_errors }, { "info", l_info },
                                    { "clear_errors", l_clear_errors }, { "sources", l_sources }, { "list", l_list },
                                    { "open", l_open }, { "dialog", l_dialog }, { "read", l_read }, { nullptr, nullptr } };
    lua_newtable(L);
    luaL_setfuncs(L, fns, 0);
    lua_setglobal(L, "sandbox");
}

// ------------------------------------------------------------------ окно
LRESULT CALLBACK base_proc(HWND h, UINT m, WPARAM w, LPARAM l) {
    switch (m) {
    case WM_DESTROY: PostQuitMessage(0); return 0;
    case WM_DROPFILES: {
        HDROP d = (HDROP)w;
        UINT n = DragQueryFileW(d, 0xFFFFFFFF, nullptr, 0);
        std::vector<std::wstring> paths;
        for (UINT i = 0; i < n; ++i) {
            wchar_t b[MAX_PATH * 4];
            if (DragQueryFileW(d, i, b, MAX_PATH * 4)) paths.push_back(b);
        }
        DragFinish(d);
        open_paths(paths, (GetKeyState(VK_SHIFT) & 0x8000) != 0);
        return 0;
    }
    case WM_SIZE:
        if (w != SIZE_MINIMIZED && LOWORD(l) > 0 && HIWORD(l) > 0) { g.new_w = LOWORD(l); g.new_h = HIWORD(l); }
        break;
    case WM_KEYDOWN: {
        bool ctrl = (GetKeyState(VK_CONTROL) & 0x8000) != 0, shift = (GetKeyState(VK_SHIFT) & 0x8000) != 0;
        if (w == VK_F5) g.want_reload = true;
        else if (w == VK_F1) g.show_ui = !g.show_ui;
        else if (ctrl && w == 'O') { if (shift) g.want_open_dir = true; else g.want_open = true; }
        else if (ctrl && w == 'B') g.background.clear();
        else if (ctrl && (w == '1' || w == '2' || w == '3')) {
            int W = w == '1' ? 1280 : w == '2' ? 1600 : 1920, H = w == '1' ? 720 : w == '2' ? 900 : 1080;
            RECT r = { 0, 0, W, H };
            AdjustWindowRect(&r, WS_OVERLAPPEDWINDOW, FALSE);
            SetWindowPos(h, nullptr, 0, 0, r.right - r.left, r.bottom - r.top, SWP_NOMOVE | SWP_NOZORDER);
        }
        break;
    }
    }
    return DefWindowProcW(h, m, w, l);
}

struct Inject { int frame; UINT msg; WPARAM w; LPARAM l; std::wstring text; };
int parse_at(const std::string& s, std::string& body) {
    size_t at = s.rfind('@');
    body = s.substr(0, at);
    return at == std::string::npos ? 1 : atoi(s.c_str() + at + 1);
}
UINT vk_from_name(const std::string& n) {
    if (n.size() == 1 && isalnum((unsigned char)n[0])) return (UINT)toupper((unsigned char)n[0]);
    if (n == "escape") return VK_ESCAPE;
    if (n == "return") return VK_RETURN;
    if (n == "backspace") return VK_BACK;
    if (n == "tab") return VK_TAB;
    if (n == "space") return VK_SPACE;
    if (n == "left") return VK_LEFT;
    if (n == "right") return VK_RIGHT;
    if (n == "up") return VK_UP;
    if (n == "down") return VK_DOWN;
    if (n.size() >= 2 && n[0] == 'f') return VK_F1 + atoi(n.c_str() + 1) - 1;
    return 0;
}

bool save_bmp(IDirect3DDevice9* dev, const char* path) {
    IDirect3DSurface9* bb = nullptr;
    if (FAILED(dev->GetBackBuffer(0, 0, D3DBACKBUFFER_TYPE_MONO, &bb))) return false;
    D3DSURFACE_DESC d;
    bb->GetDesc(&d);
    IDirect3DSurface9* sys = nullptr;
    bool ok = false;
    if (SUCCEEDED(dev->CreateOffscreenPlainSurface(d.Width, d.Height, d.Format, D3DPOOL_SYSTEMMEM, &sys, nullptr)) &&
        SUCCEEDED(dev->GetRenderTargetData(bb, sys))) {
        D3DLOCKED_RECT lr;
        if (SUCCEEDED(sys->LockRect(&lr, nullptr, D3DLOCK_READONLY))) {
            FILE* f = fopen(path, "wb");
            if (f) {
                BITMAPFILEHEADER fh = {};
                BITMAPINFOHEADER ih = {};
                ih.biSize = sizeof(ih); ih.biWidth = (LONG)d.Width; ih.biHeight = -(LONG)d.Height;
                ih.biPlanes = 1; ih.biBitCount = 32; ih.biCompression = BI_RGB;
                fh.bfType = 0x4D42; fh.bfOffBits = sizeof(fh) + sizeof(ih);
                fh.bfSize = fh.bfOffBits + d.Width * d.Height * 4;
                fwrite(&fh, sizeof(fh), 1, f); fwrite(&ih, sizeof(ih), 1, f);
                for (UINT y = 0; y < d.Height; ++y) fwrite((char*)lr.pBits + y * lr.Pitch, 4, d.Width, f);
                fclose(f);
                ok = true;
            }
            sys->UnlockRect();
        }
    }
    if (sys) sys->Release();
    bb->Release();
    return ok;
}

std::wstring find_lib() {
    std::wstring e = exe_dir();
    for (const wchar_t* rel : { L"\\lib", L"\\..\\lib", L"\\bp-lua\\lib", L"\\..\\bp-lua\\lib" }) {
        std::wstring p = full_path(e + rel);
        if (is_file_w(p + L"\\bp\\init.lua")) return p;
    }
    return full_path(e + L"\\lib");
}
std::wstring find_game() {
    wchar_t env[MAX_PATH * 2];
    if (GetEnvironmentVariableW(L"BP_GAME_DIR", env, MAX_PATH * 2)) return env;
    std::wstring d = exe_dir();
    for (int i = 0; i < 6; ++i) {
        if (is_file_w(d + L"\\Xenus.exe")) return d;
        std::wstring p = parent_of(d);
        if (p == d) break;
        d = p;
    }
    return L"";
}
std::wstring find_ui() {
    std::wstring e = exe_dir();
    for (const wchar_t* rel : { L"\\sandbox_ui.lua", L"\\..\\tests\\sandbox\\sandbox_ui.lua", L"\\..\\..\\tests\\sandbox\\sandbox_ui.lua" }) {
        std::wstring p = full_path(e + rel);
        if (is_file_w(p)) return p;
    }
    return L"";
}

} // namespace

int main(int, char**) {
    int argc = 0;
    LPWSTR* wargv = CommandLineToArgvW(GetCommandLineW(), &argc);
    std::vector<std::wstring> wargs(wargv, wargv + argc);
    LocalFree(wargv);
    CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

    std::wstring root_arg, log_arg, data_arg;
    std::string shot;
    int W = 1280, H = 720, frames = 0;
    float bg[3] = { 0.16f, 0.20f, 0.18f };
    std::vector<Inject> inj;
    std::vector<std::wstring> open_list;
    for (int i = 1; i < argc; ++i) {
        std::string a = to_utf8(wargs[i]), v = i + 1 < argc ? to_utf8(wargs[i + 1]) : "";
        std::string body;
        auto xy = [&](const std::string& b) { int x = 0, y = 0; sscanf(b.c_str(), "%d,%d", &x, &y); return MAKELPARAM(x, y); };
        if (a == "--root" || a == "--log" || a == "--data-dir") {
            if (i + 1 >= argc || wargs[i + 1].empty() || wargs[i + 1].rfind(L"--", 0) == 0) {
                fwprintf(stderr, L"Missing path after %ls\n", wargs[i].c_str());
                CoUninitialize(); return 2;
            }
            std::wstring value = wargs[++i];
            if (a == "--root") root_arg = value;
            else if (a == "--log") log_arg = value;
            else data_arg = value;
        }
        else if (a == "--size") { sscanf(v.c_str(), "%dx%d", &W, &H); ++i; }
        else if (a == "--frames") { frames = atoi(v.c_str()); ++i; }
        else if (a == "--shot") { shot = v; ++i; }
        else if (a == "--bg") { sscanf(v.c_str(), "%f,%f,%f", &bg[0], &bg[1], &bg[2]); ++i; }
        else if (a == "--background") { g.background = full_path(wargs[++i]); }
        else if (a == "--move") { int f = parse_at(v, body); inj.push_back({ f, WM_MOUSEMOVE, 0, xy(body) }); ++i; }
        else if (a == "--down") { int f = parse_at(v, body); inj.push_back({ f, WM_LBUTTONDOWN, MK_LBUTTON, xy(body) }); ++i; }
        else if (a == "--up") { int f = parse_at(v, body); inj.push_back({ f, WM_LBUTTONUP, 0, xy(body) }); ++i; }
        else if (a == "--click") {
            int f = parse_at(v, body);
            inj.push_back({ f, WM_MOUSEMOVE, 0, xy(body) });
            inj.push_back({ f, WM_LBUTTONDOWN, MK_LBUTTON, xy(body) });
            inj.push_back({ f + 1, WM_LBUTTONUP, 0, xy(body) });
            ++i;
        }
        else if (a == "--wheel") { int f = parse_at(v, body); inj.push_back({ f, WM_MOUSEWHEEL, MAKEWPARAM(0, (short)(atoi(body.c_str()) * WHEEL_DELTA)), 0 }); ++i; }
        else if (a == "--key") {
            int f = parse_at(v, body);
            UINT vk = vk_from_name(body);
            UINT sc = MapVirtualKeyW(vk, MAPVK_VK_TO_VSC);
            inj.push_back({ f, WM_KEYDOWN, vk, (LPARAM)(1 | (sc << 16)) });
            inj.push_back({ f + 1, WM_KEYUP, vk, (LPARAM)(1 | (sc << 16) | (3u << 30)) });
            ++i;
        }
        else if (a == "--text") {
            int f = parse_at(v, body);
            inj.push_back({ f, WM_CHAR, 0, 0, to_wide(body) });
            ++i;
        }
        else if (a.rfind("--", 0) != 0) open_list.push_back(wargs[i]);     // папка мода / .lua / картинка
    }

    // Отклоняем неоднозначные флаги, не подменяем корень/журнал незаметно.
    auto absolute_path = [](const std::wstring& p) {
        return p.size() >= 3 && ((p[1] == L':' && (p[2] == L'\\' || p[2] == L'/')) ||
            (p[0] == L'\\' && p[1] == L'\\'));
    };
    auto argument_error = [](const wchar_t* message) {
        fwprintf(stderr, L"bp-lua sandbox: %ls\n", message);
        CoUninitialize(); return 2;
    };
    if (!data_arg.empty() && (!root_arg.empty() || !absolute_path(data_arg)))
        return argument_error(L"--data-dir must be absolute and cannot be used with --root");
    if (!log_arg.empty()) {
        if (!absolute_path(log_arg)) return argument_error(L"--log requires an absolute path");
        g.session_log = full_path(log_arg);
        FILE* f = _wfopen(g.session_log.c_str(), L"ab");
        if (!f) return argument_error(L"cannot open --log; check its parent directory and permissions");
        fclose(f);
    }

    // Папки: корень (save/ для love.filesystem), библиотека, игра, интерфейс песочницы.
    std::string root;
    if (!root_arg.empty()) {
        root = to_ansi_path(full_path(root_arg));
        g.lib_dir = full_path(root_arg) + L"\\lib";
        g.data_dir = full_path(root_arg);
    } else {
        if (!data_arg.empty()) g.data_dir = full_path(data_arg);
        else {
            wchar_t la[MAX_PATH] = {};
            GetEnvironmentVariableW(L"LOCALAPPDATA", la, MAX_PATH);
            g.data_dir = std::wstring(la) + L"\\bp-lua-sandbox";
        }
        if (!is_dir_w(g.data_dir) && !CreateDirectoryW(g.data_dir.c_str(), nullptr) &&
            !is_dir_w(g.data_dir)) return argument_error(L"cannot create data directory; create its parent first");
        root = to_ansi_path(g.data_dir);
        g.lib_dir = find_lib();
        g.ui_file = find_ui();
    }
    g.game_dir = find_game();
    if (g.session_log.empty()) bp::log_init((root + "\\..\\bp-lua-sandbox.log").c_str());
    else bp::log_init(nullptr);
    bp::log_set_listener(on_log_line);
    bp::logf("sandbox: данные %s, библиотека %s, игра %s", root.c_str(), to_utf8(g.lib_dir).c_str(),
             g.game_dir.empty() ? "(не найдена)" : to_utf8(g.game_dir).c_str());

    WNDCLASSW wc = {};
    wc.lpfnWndProc = base_proc;
    wc.hInstance = GetModuleHandleW(nullptr);
    wc.hCursor = LoadCursor(nullptr, IDC_ARROW);
    wc.hIcon = LoadIcon(nullptr, IDI_APPLICATION);
    wc.lpszClassName = L"bp_lua_sandbox";
    RegisterClassW(&wc);
    RECT r = { 0, 0, W, H };
    AdjustWindowRect(&r, WS_OVERLAPPEDWINDOW, FALSE);
    HWND hwnd = CreateWindowW(wc.lpszClassName, L"bp-lua sandbox", WS_OVERLAPPEDWINDOW | WS_VISIBLE,
                              60, 60, r.right - r.left, r.bottom - r.top, nullptr, nullptr, wc.hInstance, nullptr);
    g.hwnd = hwnd;
    DragAcceptFiles(hwnd, TRUE);

    IDirect3D9* d3d = Direct3DCreate9(D3D_SDK_VERSION);
    D3DPRESENT_PARAMETERS pp = {};
    pp.Windowed = TRUE;
    pp.SwapEffect = D3DSWAPEFFECT_DISCARD;
    pp.BackBufferFormat = D3DFMT_X8R8G8B8;
    pp.BackBufferWidth = W; pp.BackBufferHeight = H;
    pp.hDeviceWindow = hwnd;
    pp.PresentationInterval = D3DPRESENT_INTERVAL_ONE;
    IDirect3DDevice9* dev = nullptr;
    if (!d3d || FAILED(d3d->CreateDevice(D3DADAPTER_DEFAULT, D3DDEVTYPE_HAL, hwnd, D3DCREATE_HARDWARE_VERTEXPROCESSING, &pp, &dev))) {
        bp::log_line("sandbox: не удалось создать устройство D3D9");
        MessageBoxW(hwnd, L"Не удалось создать устройство Direct3D 9", L"bp-lua sandbox", MB_ICONERROR);
        return 1;
    }

    g.cfg.lib_dir = to_ansi_path(g.lib_dir);
    if (!g.ui_file.empty()) g.cfg.extra_mods.push_back(to_ansi_path(g.ui_file));
    bp::Providers prov;
    prov.console_print = [](const char* s) { bp::logf("[console] %s", s); };
    prov.open_libs = [](lua_State* L) { bp::gfx::open_lua(L); bp::hud::open_lua(L); open_sandbox_lib(L); };
    bp::gfx::set_root_dir(root);
    if (!g.game_dir.empty()) bp::gfx::set_game_dir(to_ansi_path(g.game_dir));
    bp::gfx::input_attach(hwnd);
    if (!open_list.empty()) open_paths(open_list, false);
    else if (!root_arg.empty()) { g.cfg.explicit_mod_paths=false;g.cfg.mod_paths.clear(); }          // --root: моды из <root>/mods, как в игре
    bp::LuaHost::get().start(root, g.cfg, prov);
    g.want_reload = false;
    g.stamp = current_stamp();

    int frame = 0;
    bool quit = false;
    DWORD last_poll = GetTickCount();
    while (!quit) {
        MSG msg;
        while (PeekMessageW(&msg, nullptr, 0, 0, PM_REMOVE)) {
            if (msg.message == WM_QUIT) quit = true;
            TranslateMessage(&msg);
            DispatchMessageW(&msg);
        }
        if (g_pending) {
            g_pending = false;
            if (g_pending_open.empty()) { g.mods.clear(); apply_mods(); }
            else open_paths(g_pending_open, g_pending_add);
        }
        if (g.want_open) { g.want_open = false; dialog_open_file(hwnd); }
        if (g.want_open_dir) { g.want_open_dir = false; dialog_open_folder(hwnd); }
        if (GetTickCount() - last_poll > 500) {                    // сохранили файл мода — перезагрузить
            last_poll = GetTickCount();
            unsigned long long s = current_stamp();
            if (s != g.stamp) { g.stamp = s; g.want_reload = true; bp::log_line("sandbox: файлы изменились — перезагрузка"); }
        }
        if (g.want_reload) {
            g.want_reload = false;
            { std::lock_guard<std::mutex> lk(g.err_mu); g.errors.clear(); }
            bp::LuaHost::get().request_reload(g.cfg);
        }
        if (g.background != g_backdrop.path) g_backdrop.load(dev, g.background);
        if (g.new_w && (g.new_w != (int)pp.BackBufferWidth || g.new_h != (int)pp.BackBufferHeight)) {
            pp.BackBufferWidth = g.new_w; pp.BackBufferHeight = g.new_h;
            bp::gfx::before_reset(dev);
            if (FAILED(dev->Reset(&pp))) bp::log_line("sandbox: Reset не удался");
        }
        ++frame;
        for (const Inject& e : inj) {
            if (e.frame != frame) continue;
            if (e.msg == WM_CHAR) for (wchar_t c : e.text) SendMessageW(hwnd, WM_CHAR, c, 1);
            else SendMessageW(hwnd, e.msg, e.w, e.l);
        }
        bp::gfx::dispatch_input();
        bp::LuaHost::get().frame();

        dev->Clear(0, nullptr, D3DCLEAR_TARGET, D3DCOLOR_COLORVALUE(bg[0], bg[1], bg[2], 1.0f), 1.0f, 0);
        if (SUCCEEDED(dev->BeginScene())) { g_backdrop.draw(dev, pp.BackBufferWidth, pp.BackBufferHeight); dev->EndScene(); }
        bp::gfx::render_overlay(dev);
        if (frames && frame == frames) {
            if (!shot.empty()) bp::logf("sandbox: кадр %d -> %s (%s)", frame, shot.c_str(), save_bmp(dev, shot.c_str()) ? "ok" : "ошибка");
            quit = true;
        }
        dev->Present(nullptr, nullptr, nullptr, nullptr);
    }
    bp::LuaHost::get().stop();
    bp::gfx::shutdown();
    g_backdrop.release();
    dev->Release();
    d3d->Release();
    CoUninitialize();
    return 0;
}

// ui.screenshot в песочнице: снимки делает сама песочница (--shot)
namespace bp { namespace gfx { void request_screenshot(const char* path) { (void)path; } } }
