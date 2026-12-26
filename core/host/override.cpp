// Подмена файлов игры без правки её файлов: если в plugins\bp-lua\override\ или в override\ мода лежит файл по
// тому же относительному пути (например TEXTURES\HUD\menudetail.tga), игра читает его вместо своего.
//
// Файловая система игры — vital.dll (gfOpen/gfSize/gfRead/gfSeek/gfTell/gfClose, индекс файлов из папок и
// архивов .dlv). Дескриптор GFILE: +0 HANDLE, +4 смещение в архиве, +8 размер, +0xC позиция, +0x10 запись
// индекса, +0x14 ключ XOR. Ядро открывает оригинал как обычно (дескриптор настоящий, остальные функции игры
// работают), а размер, позицию и данные для него берёт из файла-подмены.
// Текстуры DX8RENDER кэширует в CACHE\ (*.dt1/*.dt2) и сверяет время исходника — gfGetFileInfo(имя)->+0x14
// (секунды от 1601 г.). Для подменённых файлов ядро отдаёт копию записи со временем файла-подмены: кэш
// устаревает, текстура собирается из подмены и кэшируется заново. Без подмены время снова не совпадёт —
// игра пересоберёт кэш из своего файла.
#include "override.h"
#include "compat.h"
#include "log.h"
#include "MinHook.h"

#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>

#include <atomic>
#include <cstring>
#include <mutex>
#include <string>
#include <unordered_map>
#include <vector>

namespace bp {
namespace fileov {
namespace {

typedef void* (__cdecl *Open_t)(const char*);
typedef int   (__cdecl *Size_t)(void*);
typedef int   (__cdecl *Read_t)(void*, void*, int);
typedef int   (__cdecl *Seek_t)(void*, int, int);
typedef int   (__cdecl *Tell_t)(void*);
typedef void  (__cdecl *Close_t)(void*);
typedef uint8_t* (__cdecl *Info_t)(const char*);

Open_t o_open = nullptr; Size_t o_size = nullptr; Read_t o_read = nullptr;
Seek_t o_seek = nullptr; Tell_t o_tell = nullptr; Close_t o_close = nullptr; Info_t o_info = nullptr;

struct OvFile { std::string path; uint32_t time; };
std::mutex g_mu;
std::atomic<bool> g_accept_overrides{true};
std::unordered_map<std::string, OvFile> g_files;        // относительный путь (строчные, '\') -> подмена
struct OpenOv { std::vector<uint8_t> data; uint32_t pos = 0; };
std::unordered_map<void*, OpenOv> g_open;              // открытые дескрипторы с подменой
std::atomic<int> g_open_count{ 0 };
std::unordered_map<std::string, std::vector<uint8_t>> g_info_copies;   // копии записей индекса со своим временем
std::unordered_map<std::string, bool> g_logged;

std::string norm(const char* s) {
    std::string r = s ? s : "";
    for (auto& c : r) { if (c == '/') c = '\\'; c = (char)tolower((unsigned char)c); }
    while (r.compare(0, 2, ".\\") == 0) r.erase(0, 2);
    while (!r.empty() && r[0] == '\\') r.erase(0, 1);
    return r;
}

uint32_t packed_time(const FILETIME& ft) {
    ULARGE_INTEGER u; u.LowPart = ft.dwLowDateTime; u.HighPart = ft.dwHighDateTime;
    return (uint32_t)(u.QuadPart / 10000000ull);
}

void scan_dir(const std::string& root, const std::string& rel) {
    WIN32_FIND_DATAA fd;
    HANDLE h = FindFirstFileA((root + "\\" + rel + (rel.empty() ? "" : "\\") + "*").c_str(), &fd);
    if (h == INVALID_HANDLE_VALUE) return;
    do {
        std::string n = fd.cFileName;
        if (n == "." || n == "..") continue;
        std::string r = rel.empty() ? n : rel + "\\" + n;
        if (fd.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) scan_dir(root, r);
        else g_files[norm(r.c_str())] = OvFile{ root + "\\" + r, packed_time(fd.ftLastWriteTime) };
    } while (FindNextFileA(h, &fd));
    FindClose(h);
}

const OvFile* find(const char* name) {
    if (!g_accept_overrides.load() || !name || g_files.empty()) return nullptr;
    auto it = g_files.find(norm(name));
    return it == g_files.end() ? nullptr : &it->second;
}

bool read_all(const std::string& path, std::vector<uint8_t>& out) {
    HANDLE f = CreateFileA(path.c_str(), GENERIC_READ, FILE_SHARE_READ, nullptr, OPEN_EXISTING, 0, nullptr);
    if (f == INVALID_HANDLE_VALUE) return false;
    DWORD size = GetFileSize(f, nullptr), got = 0;
    out.resize(size);
    BOOL ok = size == 0 || ReadFile(f, out.data(), size, &got, nullptr);
    CloseHandle(f);
    return ok && got == size;
}

OpenOv* ov_of(void* h) {
    if (!h || g_open_count.load() == 0) return nullptr;
    auto it = g_open.find(h);
    return it == g_open.end() ? nullptr : &it->second;
}

void* __cdecl h_open(const char* name) {
    void* h = o_open(name);
    if (!h || g_files.empty()) return h;
    std::lock_guard<std::mutex> l(g_mu);
    const OvFile* ov = find(name);
    if (!ov) return h;
    OpenOv o;
    if (!read_all(ov->path, o.data)) { logf("override: не прочитать %s", ov->path.c_str()); return h; }
    g_open[h] = std::move(o);
    ++g_open_count;
    std::string key = norm(name);
    if (!g_logged[key]) { g_logged[key] = true; logf("override: %s <- %s", name, ov->path.c_str()); }
    return h;
}
int __cdecl h_size(void* h) {
    if (g_open_count.load()) { std::lock_guard<std::mutex> l(g_mu); if (OpenOv* o = ov_of(h)) return (int)o->data.size(); }
    return o_size(h);
}
int __cdecl h_tell(void* h) {
    if (g_open_count.load()) { std::lock_guard<std::mutex> l(g_mu); if (OpenOv* o = ov_of(h)) return (int)o->pos; }
    return o_tell(h);
}
int __cdecl h_seek(void* h, int off, int origin) {
    if (g_open_count.load()) {
        std::lock_guard<std::mutex> l(g_mu);
        if (OpenOv* o = ov_of(h)) {
            long long base = origin == 0 ? 0 : origin == 1 ? (long long)o->pos : (long long)o->data.size();
            long long p = base + off;
            if (p < 0) p = 0;
            if (p > (long long)o->data.size()) p = (long long)o->data.size();
            o->pos = (uint32_t)p;
            return (int)o->pos;
        }
    }
    return o_seek(h, off, origin);
}
int __cdecl h_read(void* h, void* buf, int n) {
    if (g_open_count.load()) {
        std::lock_guard<std::mutex> l(g_mu);
        if (OpenOv* o = ov_of(h)) {
            if (n <= 0 || !buf) return 0;
            size_t left = o->data.size() - o->pos;
            size_t k = (size_t)n < left ? (size_t)n : left;
            if (k) memcpy(buf, o->data.data() + o->pos, k);
            o->pos += (uint32_t)k;
            return (int)k;
        }
    }
    return o_read(h, buf, n);
}
void __cdecl h_close(void* h) {
    if (g_open_count.load()) {
        std::lock_guard<std::mutex> l(g_mu);
        auto it = g_open.find(h);
        if (it != g_open.end()) { g_open.erase(it); --g_open_count; }
    }
    o_close(h);
}
const int kInfoSize = 0x5C;
uint8_t* __cdecl h_info(const char* name) {
    uint8_t* e = o_info(name);
    if (!e || g_files.empty()) return e;
    std::lock_guard<std::mutex> l(g_mu);
    const OvFile* ov = find(name);
    if (!ov) return e;
    auto& copy = g_info_copies[norm(name)];
    copy.assign(e, e + kInfoSize);
    uint32_t t = ov->time;
    uint32_t orig = 0;
    memcpy(&orig, e + 0x14, 4);
    if (t == orig) ++t;                                   // время должно отличаться от оригинала
    memcpy(copy.data() + 0x14, &t, 4);
    return copy.data();
}

struct HookDef { const char* sym; void* detour; void** orig; void* target; };
} // namespace

int install(const std::string& bp_root) {
    {
        std::lock_guard<std::mutex> l(g_mu);
        g_files.clear();
        scan_dir(bp_root + "\\override", "");
        // override\ внутри модов: mods\<мод>\override\...
        WIN32_FIND_DATAA fd;
        HANDLE h = FindFirstFileA((bp_root + "\\mods\\*").c_str(), &fd);
        if (h != INVALID_HANDLE_VALUE) {
            do {
                std::string n = fd.cFileName;
                if (n == "." || n == ".." || !(fd.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY)) continue;
                scan_dir(bp_root + "\\mods\\" + n + "\\override", "");
            } while (FindNextFileA(h, &fd));
            FindClose(h);
        }
    }
    if (g_files.empty()) { log_line("override: файлов-подмен нет"); return 0; }
    for (auto& f : g_files) logf("override: %s -> %s", f.first.c_str(), f.second.path.c_str());
    MH_STATUS st = MH_Initialize();
    if (st != MH_OK && st != MH_ERROR_ALREADY_INITIALIZED) { logf("override: MH_Initialize -> %d", (int)st); return 0; }
    // все семь или ни одного: частичный перехват сломал бы чтение файлов
    HookDef defs[] = {
        { "gfOpen", (void*)&h_open, (void**)&o_open, nullptr }, { "gfSize", (void*)&h_size, (void**)&o_size, nullptr },
        { "gfRead", (void*)&h_read, (void**)&o_read, nullptr }, { "gfSeek", (void*)&h_seek, (void**)&o_seek, nullptr },
        { "gfTell", (void*)&h_tell, (void**)&o_tell, nullptr }, { "gfClose", (void*)&h_close, (void**)&o_close, nullptr },
        { "?gfGetFileInfo@@YAPAUt_gfFileInfo@@PAD@Z", (void*)&h_info, (void**)&o_info, nullptr },
    };
    HMODULE vital = GetModuleHandleA("vital.dll");
    bool ok = vital != nullptr;
    int made = 0;
    for (auto& d : defs) {
        if (!ok) break;
        d.target = (void*)GetProcAddress(vital, d.sym);
        if (!d.target || !bp::compat::hook_target("vital.dll",d.sym,reinterpret_cast<uintptr_t>(d.target)) || MH_CreateHook(d.target, d.detour, d.orig) != MH_OK) { logf("override: vital.dll!%s не перехвачена", d.sym); ok = false; break; }
        ++made;
    }
    if (ok) for (auto& d : defs) if (MH_EnableHook(d.target) != MH_OK) ok = false;
    if (!ok) for (int i = 0; i < made; ++i) { MH_DisableHook(defs[i].target); MH_RemoveHook(defs[i].target); }
    logf("override: подмена файлов %s, файлов: %u", ok ? "включена" : "НЕ включена", (unsigned)g_files.size());
    return ok ? (int)g_files.size() : 0;
}

void stop_new_overrides() { g_accept_overrides.store(false); }

std::vector<std::string> list() {
    std::lock_guard<std::mutex> l(g_mu);
    std::vector<std::string> r;
    for (auto& f : g_files) r.push_back(f.first);
    return r;
}

} // namespace fileov
} // namespace bp
