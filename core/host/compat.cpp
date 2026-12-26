#include "compat.h"
#include "compat_layout.h"
#include "platform.h"
#include "log.h"
#include <string>

namespace bp::compat {
namespace {
constexpr const char* modules[]={"xenus.exe","game.dll","vital.dll","verender2.dll","dx8render.dll"};
HMODULE module_handle(const char* module) {
    return _stricmp(module,"xenus.exe")==0 ? GetModuleHandleW(nullptr) : GetModuleHandleA(module);
}
bool loaded_identity(HMODULE h,Identity& id) {
    if(!h) return false;
    const uintptr_t base=reinterpret_cast<uintptr_t>(h);
    return identify([&](uint32_t off,void* dest,size_t n) {
        return off<=UINTPTR_MAX-base && n<=UINTPTR_MAX-base-off && plat::safe_read(base+off,dest,n);
    },true,id);
}
bool disk_identity(const std::wstring& path,Identity& id) {
    HANDLE h=CreateFileW(path.c_str(),GENERIC_READ,FILE_SHARE_READ|FILE_SHARE_WRITE|FILE_SHARE_DELETE,
                         nullptr,OPEN_EXISTING,FILE_ATTRIBUTE_NORMAL,nullptr);
    if(h==INVALID_HANDLE_VALUE) return false;
    LARGE_INTEGER size{};
    bool ok=GetFileSizeEx(h,&size) && size.QuadPart>0 && size.QuadPart<=0x20000000;
    if(ok) ok=identify([&](uint32_t off,void* dest,size_t n) {
        if(off>size.QuadPart || n>static_cast<uint64_t>(size.QuadPart-off)) return false;
        LARGE_INTEGER pos{}; pos.QuadPart=off;
        DWORD got=0;
        return SetFilePointerEx(h,pos,nullptr,FILE_BEGIN) &&
               ReadFile(h,dest,static_cast<DWORD>(n),&got,nullptr) && got==n;
    },false,id);
    CloseHandle(h);
    return ok;
}
void describe(const char* module,const Identity& id,const char* family,const char* kind) {
    logf("compat: %s %s layout=%s timestamp=%08x image=%08x exports=%016llx",
         kind,module,family?family:"UNKNOWN",id.timestamp,id.image_size,
         static_cast<unsigned long long>(id.export_hash));
}
}
bool known_loaded(const char* module) {
    Identity id{};
    return loaded_identity(module_handle(module),id) && recognize(module,id)!=nullptr;
}
bool preflight() {
    wchar_t exe[32768]{};
    DWORD n=GetModuleFileNameW(nullptr,exe,static_cast<DWORD>(sizeof exe/sizeof *exe));
    if(!n || n>=sizeof exe/sizeof *exe) { logf("compat: cannot resolve engine directory"); return false; }
    std::wstring path(exe,n);
    auto sep=path.find_last_of(L"\\/");
    if(sep==std::wstring::npos) return false;
    path.resize(sep+1);
    bool ok=true;
    for(const char* m:modules) {
        Identity id{};
        const std::string name(m);
        const auto* family=disk_identity(path+std::wstring(name.begin(),name.end()),id) ? recognize(m,id):nullptr;
        describe(m,id,family,"disk");
        ok &= family!=nullptr;
    }
    if(!known_loaded("xenus.exe")) ok=false;
    if(!ok) logf("compat: unsupported engine layout; BP-LUA native hooks and Lua startup disabled");
    return ok;
}
bool verify_loaded_core() {
    bool ok=true;
    for(const char* m:modules) {
        HMODULE h=module_handle(m);
        if(!h && (_stricmp(m,"verender2.dll")==0 || _stricmp(m,"dx8render.dll")==0)) continue;
        Identity id{};
        const auto* family=loaded_identity(h,id)?recognize(m,id):nullptr;
        describe(m,id,family,"loaded");
        ok &= family!=nullptr;
    }
    if(!ok) logf("compat: unsupported loaded engine; gameplay hooks and Lua startup disabled");
    return ok;
}
bool hook_target(const char* module,const char* symbol,uintptr_t target) {
    HMODULE h=module_handle(module);
    const auto base=reinterpret_cast<uintptr_t>(h);
    uint8_t code[32]{};
    MEMORY_BASIC_INFORMATION info{};
    if(h && known_loaded(module) && target>=base && target-base<=UINT32_MAX &&
       VirtualQuery(reinterpret_cast<const void*>(target),&info,sizeof info)==sizeof info &&
       info.AllocationBase==h && info.State==MEM_COMMIT &&
       !(info.Protect&(PAGE_GUARD|PAGE_NOACCESS)) &&
       (info.Protect&(PAGE_EXECUTE|PAGE_EXECUTE_READ|PAGE_EXECUTE_READWRITE|PAGE_EXECUTE_WRITECOPY)) &&
       plat::safe_read(target,code,sizeof code) && signed_entry(module,symbol,static_cast<uint32_t>(target-base),code))
        return true;
    logf("compat: skipped unverified entry %s!%s at %p",module,symbol,reinterpret_cast<void*>(target));
    return false;
}
}
