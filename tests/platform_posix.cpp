// Реализация platform.h для тестов на 32-битном Linux. Модули и символы «игры» регистрируются тестом.
#include "../core/host/platform.h"
#include "test_support.h"

#include <cstdio>
#include <cstring>
#include <dirent.h>
#include <map>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <sys/uio.h>
#include <time.h>
#include <unistd.h>

namespace {
std::map<std::string, void*> g_modules;
std::map<std::string, uintptr_t> g_procs;      // "module!symbol"
bool g_keys[256];
bool g_focused = true;
std::string g_debug;
}

void test_register_module(const char* name, void* base) { g_modules[name] = base; }
void test_register_proc(const char* module, const char* symbol, uintptr_t addr) { g_procs[std::string(module) + "!" + symbol] = addr; }
void test_set_key(int vk, bool down) { g_keys[vk & 255] = down; }
void test_set_focus(bool f) { g_focused = f; }
const std::string& test_debug_output() { return g_debug; }

namespace bp { namespace plat {

double now_seconds() { timespec ts; clock_gettime(CLOCK_MONOTONIC, &ts); return ts.tv_sec + ts.tv_nsec * 1e-9; }
uint32_t thread_id() { return (uint32_t)syscall(SYS_gettid); }
void debug_out(const char* s) { g_debug += s; g_debug += "\n"; }

bool safe_read(uintptr_t addr, void* dst, size_t n) {
    if (!n) return true;
    iovec l{ dst, n }, r{ (void*)addr, n };
    return process_vm_readv(getpid(), &l, 1, &r, 1, 0) == (ssize_t)n;
}
bool safe_write(uintptr_t addr, const void* src, size_t n) {
    if (!n) return true;
    iovec l{ (void*)src, n }, r{ (void*)addr, n };
    return process_vm_writev(getpid(), &l, 1, &r, 1, 0) == (ssize_t)n;
}

void* module_handle(const char* name) { auto it = g_modules.find(name); return it == g_modules.end() ? nullptr : it->second; }
uintptr_t proc_address(const char* module, const char* symbol) {
    auto it = g_procs.find(std::string(module) + "!" + symbol);
    return it == g_procs.end() ? 0 : it->second;
}

std::string module_dir() { return "."; }

bool list_dir(const std::string& dir, std::vector<std::string>& names, bool& any_error) {
    any_error = false;
    DIR* d = opendir(dir.c_str());
    if (!d) return false;
    while (dirent* e = readdir(d)) names.push_back(e->d_name);
    closedir(d);
    return true;
}
bool is_dir(const std::string& p) { struct stat st; return stat(p.c_str(), &st) == 0 && S_ISDIR(st.st_mode); }
bool file_exists(const std::string& p) { struct stat st; return stat(p.c_str(), &st) == 0 && S_ISREG(st.st_mode); }

std::string to_game_text(const std::string& s) { return s; }
std::string from_game_text(const std::string& s) { return s; }

bool key_down(int vk) { return g_keys[vk & 255]; }
bool game_focused() { return g_focused; }

}} // namespace bp::plat
