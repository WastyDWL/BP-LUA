// Запись падений в журнал: окно игры (VEDebug) показывает лишь один кадр, без вызвавших. Векторный обработчик
// (первым узнаёт об исключении) пишет в bp-lua.log: код, место (модуль+смещение), регистры и цепочку вызовов —
// значения стека, похожие на адреса возврата (внутри модуля, перед ними инструкция call). Исключение не гасится:
// дальше его обрабатывает игра как обычно. Не больше kMaxReports записей за запуск (первые шансы, которые игра
// перехватывает сама, тоже попадают — потому лимит).
#include "crashlog.h"
#include "fault_scope.h"

#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#include <cstring>
#include <cstdio>
#include <initializer_list>

namespace bp::crashlog {
namespace {

constexpr LONG kMaxReports = 8;
constexpr int kStackScan = 2048;    // двойных слов стека
constexpr int kMaxFrames = 24;
volatile LONG g_reports = 0;
PVOID g_handler = nullptr;

char g_log_path[MAX_PATH]{};
// Do not take the normal logger mutex, allocate std::strings, or call Lua
// from a vectored exception handler. It may have interrupted any of them.
void emergency(const char* line){
    OutputDebugStringA(line);OutputDebugStringA("\n");
    if(!g_log_path[0])return;
    HANDLE f=CreateFileA(g_log_path,FILE_APPEND_DATA,FILE_SHARE_READ|FILE_SHARE_WRITE|FILE_SHARE_DELETE,nullptr,OPEN_ALWAYS,FILE_ATTRIBUTE_NORMAL,nullptr);
    if(f==INVALID_HANDLE_VALUE)return;
    DWORD written=0;WriteFile(f,line,(DWORD)strlen(line),&written,nullptr);WriteFile(f,"\n",1,&written,nullptr);CloseHandle(f);
}
bool readable(const void* p,size_t n){
    MEMORY_BASIC_INFORMATION mi{};
    if(!VirtualQuery(p,&mi,sizeof(mi)) || mi.State!=MEM_COMMIT || (mi.Protect&(PAGE_NOACCESS|PAGE_GUARD)))return false;
    return (uintptr_t)p+n>=(uintptr_t)p && (uintptr_t)p+n<=(uintptr_t)mi.BaseAddress+mi.RegionSize;
}
bool executable(DWORD addr){
    MEMORY_BASIC_INFORMATION mi{};
    if(!VirtualQuery((void*)(uintptr_t)addr,&mi,sizeof(mi)) || mi.State!=MEM_COMMIT || (mi.Protect&PAGE_GUARD))return false;
    return (mi.Protect&(PAGE_EXECUTE|PAGE_EXECUTE_READ|PAGE_EXECUTE_READWRITE|PAGE_EXECUTE_WRITECOPY))!=0;
}
bool read_own(const void* p,void* out,size_t n){SIZE_T got=0;return readable(p,n)&&ReadProcessMemory(GetCurrentProcess(),p,out,n,&got)&&got==n;}
bool after_call(DWORD ret){
    BYTE b[7]{};if(ret<7 || !read_own((const void*)(uintptr_t)(ret-7),b,sizeof(b)))return false;
    if(b[2]==0xE8 || (b[1]==0xFF && b[2]==0x15))return true;
    for(int k: {5,4,1,0})if(b[k]==0xFF && (b[k+1]&0x38)==0x10)return true;
    return false;
}
void where(DWORD addr,char* out,size_t size){
    MEMORY_BASIC_INFORMATION m{};
    if(VirtualQuery((const void*)(uintptr_t)addr,&m,sizeof(m)) && m.Type==MEM_IMAGE){
        char file[MAX_PATH]{};
        if(GetModuleFileNameA((HMODULE)m.AllocationBase,file,MAX_PATH)){
            const char* base=strrchr(file,'\\');snprintf(out,size,"%s+0x%lX",base?base+1:file,(unsigned long)(addr-(DWORD)(uintptr_t)m.AllocationBase));return;
        }
    }
    snprintf(out,size,"%08lX",(unsigned long)addr);
}
#if defined(_M_IX86) || defined(__i386__)
__declspec(noinline) void report_detail(EXCEPTION_POINTERS* ep,LONG report){
    const CONTEXT* c=ep->ContextRecord;char line[512],loc[MAX_PATH+32];
    where(c->Eip,loc,sizeof(loc));DWORD code=ep->ExceptionRecord->ExceptionCode;
    uintptr_t target=ep->ExceptionRecord->NumberParameters>=2?ep->ExceptionRecord->ExceptionInformation[1]:0;
    snprintf(line,sizeof(line),"BP-Lua first-chance exception #%ld: 0x%08lX at %s address 0x%08lX thread %lu",report,(unsigned long)code,loc,(unsigned long)target,(unsigned long)GetCurrentThreadId());emergency(line);
    snprintf(line,sizeof(line)," EAX=%08lX EBX=%08lX ECX=%08lX EDX=%08lX ESI=%08lX EDI=%08lX EBP=%08lX ESP=%08lX",c->Eax,c->Ebx,c->Ecx,c->Edx,c->Esi,c->Edi,c->Ebp,c->Esp);emergency(line);
    int frames=0;const DWORD* sp=(const DWORD*)(uintptr_t)c->Esp;
    for(int i=0;i<kStackScan && frames<kMaxFrames;++i){
        DWORD value=0;if(!read_own(sp+i,&value,sizeof(value)))break;
        if(value<0x10000 || !executable(value) || !after_call(value))continue;
        where(value,loc,sizeof(loc));snprintf(line,sizeof(line)," [esp+%03X] %s",i*4,loc);emergency(line);++frames;
    }
}
#endif
LONG CALLBACK on_exception(EXCEPTION_POINTERS* ep){
    DWORD code=ep->ExceptionRecord->ExceptionCode;
    if(code!=EXCEPTION_ACCESS_VIOLATION && code!=EXCEPTION_ILLEGAL_INSTRUCTION && code!=EXCEPTION_INT_DIVIDE_BY_ZERO && code!=EXCEPTION_STACK_OVERFLOW)return EXCEPTION_CONTINUE_SEARCH;
    // The guarded native bridge catches these codes and reports them as Lua errors.
    if(fault_scope::native_depth && code!=EXCEPTION_STACK_OVERFLOW)return EXCEPTION_CONTINUE_SEARCH;
    static thread_local bool reporting=false;if(reporting)return EXCEPTION_CONTINUE_SEARCH;
    LONG count=InterlockedIncrement(&g_reports);if(count>kMaxReports)return EXCEPTION_CONTINUE_SEARCH;
    reporting=true;
    if(code==EXCEPTION_STACK_OVERFLOW){emergency("BP-Lua first-chance exception: stack overflow");}
#if defined(_M_IX86) || defined(__i386__)
    else report_detail(ep,count);
#endif
    reporting=false;return EXCEPTION_CONTINUE_SEARCH;
}

} // namespace

void install(const char* log_path) {
    if(g_handler)return;
    if(log_path)snprintf(g_log_path,sizeof(g_log_path),"%s",log_path);
    g_reports=0;g_handler=AddVectoredExceptionHandler(1,on_exception);
}

void uninstall() {
    if (g_handler) { RemoveVectoredExceptionHandler(g_handler); g_handler = nullptr; }
}

} // namespace bp::crashlog
