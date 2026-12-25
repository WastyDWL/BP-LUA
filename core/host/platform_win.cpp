// Windows-реализация platform.h
#include "platform.h"
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#include <algorithm>
#include <vector>
#include <cstring>

namespace bp { namespace plat {

double now_seconds() {
    static LARGE_INTEGER freq = []{ LARGE_INTEGER f; QueryPerformanceFrequency(&f); return f; }();
    LARGE_INTEGER c; QueryPerformanceCounter(&c);
    return (double)c.QuadPart / (double)freq.QuadPart;
}

uint32_t thread_id() { return (uint32_t)GetCurrentThreadId(); }
void debug_out(const char* s) { OutputDebugStringA(s); }

// Быстрое копирование под SEH: без системных вызовов (ReadProcessMemory — сотни нс на каждое чтение, а моды
// читают память тысячи раз за кадр). Ловится только нарушение доступа; страницы-сторожа стека и прочие
// исключения идут дальше, как обычно.
// All reads use the OS validation path: invalid/guarded pages are rejected
// without firing the process's exception handler or clearing a guard page.
bool safe_read(uintptr_t addr, void* dst, size_t n) {
    if (!n) return true;
    if (addr < 0x10000 || addr + n < addr || !dst) return false;
    SIZE_T got=0;
    return ReadProcessMemory(GetCurrentProcess(),reinterpret_cast<const void*>(addr),dst,n,&got) && got==n;
}

namespace {
struct WriteSpan { uintptr_t start; size_t length; DWORD protection; DWORD old=0; bool changed=false; };
bool readable_page(DWORD prot) {
    return !(prot & (PAGE_GUARD | PAGE_NOACCESS)) && (prot & 0xff)!=0;
}
bool writable_page(DWORD prot) {
    switch(prot & 0xff){case PAGE_READWRITE:case PAGE_WRITECOPY:case PAGE_EXECUTE_READWRITE:case PAGE_EXECUTE_WRITECOPY:return true;default:return false;}
}
bool executable_page(DWORD prot) {
    switch(prot & 0xff){case PAGE_EXECUTE:case PAGE_EXECUTE_READ:case PAGE_EXECUTE_READWRITE:case PAGE_EXECUTE_WRITECOPY:return true;default:return false;}
}
bool copy_write(uintptr_t addr,const void* src,size_t n) {
    SIZE_T put=0;
    return WriteProcessMemory(GetCurrentProcess(),reinterpret_cast<void*>(addr),src,n,&put) && put==n;
}
}
bool safe_write(uintptr_t addr, const void* src, size_t n) {
    if (!n) return true;
    if(addr<0x10000 || addr+n<addr || !src)return false;
    const uintptr_t end=addr+n;
    MEMORY_BASIC_INFORMATION first{};
    if(!VirtualQuery(reinterpret_cast<const void*>(addr),&first,sizeof(first)) || first.State!=MEM_COMMIT || !readable_page(first.Protect))return false;
    const uintptr_t first_end=(uintptr_t)first.BaseAddress+first.RegionSize;
    // Typical game data writes need no protection changes or heap allocations.
    if(end<=first_end && writable_page(first.Protect)){
        bool ok=copy_write(addr,src,n);
        if(ok && executable_page(first.Protect))FlushInstructionCache(GetCurrentProcess(),reinterpret_cast<const void*>(addr),n);
        return ok;
    }
    std::vector<WriteSpan> spans;
    // Preflight the entire range before changing or writing any page.
    for(uintptr_t pos=addr;pos<end;){
        MEMORY_BASIC_INFORMATION m{};
        if(!VirtualQuery(reinterpret_cast<const void*>(pos),&m,sizeof(m)) || m.State!=MEM_COMMIT || !readable_page(m.Protect))return false;
        uintptr_t next=std::min<uintptr_t>(end,(uintptr_t)m.BaseAddress+(uintptr_t)m.RegionSize);
        if(next<=pos)return false;
        spans.push_back({pos,next-pos,m.Protect});pos=next;
    }
    bool ok=true,exec=false;
    for(auto& span:spans){
        exec|=executable_page(span.protection);
        if(writable_page(span.protection))continue;
        DWORD writable=executable_page(span.protection)?PAGE_EXECUTE_READWRITE:PAGE_READWRITE;
        if(!VirtualProtect(reinterpret_cast<void*>(span.start),span.length,writable,&span.old)){ok=false;break;}
        span.changed=true;
    }
    if(ok)ok=copy_write(addr,src,n);
    // Preserve the original protection of every individual region, including
    // when an intermediate protection change or the write itself fails.
    for(auto it=spans.rbegin();it!=spans.rend();++it){
        if(it->changed){DWORD ignored=0;if(!VirtualProtect(reinterpret_cast<void*>(it->start),it->length,it->old,&ignored))ok=false;}
    }
    if(exec)FlushInstructionCache(GetCurrentProcess(),reinterpret_cast<const void*>(addr),n);
    return ok;
}

void* module_handle(const char* name) { return (void*)GetModuleHandleA(name); }

uintptr_t proc_address(const char* module, const char* symbol) {
    HMODULE m = GetModuleHandleA(module);
    return m ? (uintptr_t)GetProcAddress(m, symbol) : 0;
}

std::string module_dir() {
    HMODULE hm = nullptr;
    GetModuleHandleExA(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT,
                       (LPCSTR)&module_dir, &hm);
    char path[MAX_PATH] = {};
    GetModuleFileNameA(hm, path, MAX_PATH);
    std::string s(path);
    size_t p = s.find_last_of("\\/");
    return p == std::string::npos ? std::string(".") : s.substr(0, p);
}

bool list_dir(const std::string& dir, std::vector<std::string>& names, bool& any_error) {
    any_error = false;
    WIN32_FIND_DATAA fd;
    HANDLE h = FindFirstFileA((dir + "\\*").c_str(), &fd);
    if (h == INVALID_HANDLE_VALUE) return false;
    do {
        if (strcmp(fd.cFileName, ".") && strcmp(fd.cFileName, "..")) names.push_back(fd.cFileName);
    } while (FindNextFileA(h, &fd));
    FindClose(h);
    return true;
}

bool is_dir(const std::string& p) {
    DWORD a = GetFileAttributesA(p.c_str());
    return a != INVALID_FILE_ATTRIBUTES && (a & FILE_ATTRIBUTE_DIRECTORY);
}

bool file_exists(const std::string& p) {
    DWORD a = GetFileAttributesA(p.c_str());
    return a != INVALID_FILE_ATTRIBUTES && !(a & FILE_ATTRIBUTE_DIRECTORY);
}

std::string to_game_text(const std::string& s) {
    bool ascii = true;
    for (unsigned char c : s) if (c >= 0x80) { ascii = false; break; }
    if (ascii || s.size() > (1 << 20)) return s;
    int wn = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, s.data(), (int)s.size(), nullptr, 0);
    if (wn <= 0) return s;                                   // не UTF-8: уже в кодировке игры
    std::wstring w((size_t)wn, L'?');
    MultiByteToWideChar(CP_UTF8, 0, s.data(), (int)s.size(), &w[0], wn);
    for (wchar_t& c : w) if (c == 0x20B1) c = 0x00A4;        // ₱ (песо) в cp1251 нет — пишем «¤» (0xA4)
    int n = WideCharToMultiByte(1251, 0, w.data(), wn, nullptr, 0, "?", nullptr);
    if (n <= 0) return s;
    std::string out((size_t)n, '?');
    WideCharToMultiByte(1251, 0, w.data(), wn, &out[0], n, "?", nullptr);
    return out;
}

std::string from_game_text(const std::string& s) {
    bool ascii = true;
    for (unsigned char c : s) if (c >= 0x80) { ascii = false; break; }
    if (ascii || s.size() > (1 << 20)) return s;
    int wn = MultiByteToWideChar(1251, 0, s.data(), (int)s.size(), nullptr, 0);
    if (wn <= 0) return s;
    std::wstring w((size_t)wn, L'?');
    MultiByteToWideChar(1251, 0, s.data(), (int)s.size(), &w[0], wn);
    for (wchar_t& c : w) if (c == 0x00A4) c = 0x20B1;        // «¤» обратно в ₱ (см. to_game_text)
    int n = WideCharToMultiByte(CP_UTF8, 0, w.data(), wn, nullptr, 0, nullptr, nullptr);
    if (n <= 0) return s;
    std::string out((size_t)n, '?');
    WideCharToMultiByte(CP_UTF8, 0, w.data(), wn, &out[0], n, nullptr, nullptr);
    return out;
}

bool key_down(int vk) { return (GetAsyncKeyState(vk) & 0x8000) != 0; }

bool game_focused() {
    HWND fg = GetForegroundWindow();
    if (!fg) return false;
    DWORD pid = 0;
    GetWindowThreadProcessId(fg, &pid);
    return pid == GetCurrentProcessId();
}

}} // namespace bp::plat
