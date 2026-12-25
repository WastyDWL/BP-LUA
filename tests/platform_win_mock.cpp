// Deterministic Win32 host tests: fake game modules and keys, real process-local memory.
#include "../core/host/platform.h"
#include "test_support.h"
#include <windows.h>
#include <chrono>
#include <filesystem>
#include <map>
#include <mutex>
namespace {
std::map<std::string,void*> modules;
std::map<std::string,uintptr_t> procs;
bool keys[256]{}; bool focused=true, background=false;
std::string debug_text;
}
void test_register_module(const char* name,void* base){modules[name]=base;}
void test_register_proc(const char* mod,const char* sym,uintptr_t addr){procs[std::string(mod)+"!"+sym]=addr;}
void test_set_key(int vk,bool down){keys[vk&255]=down;}
void test_set_focus(bool f){focused=f;}
const std::string& test_debug_output(){return debug_text;}
namespace bp { namespace gfx {
void set_background_run(bool v){background=v;}
bool background_run(){return background;}
} namespace plat {
double now_seconds(){return std::chrono::duration<double>(std::chrono::steady_clock::now().time_since_epoch()).count();}
uint32_t thread_id(){return GetCurrentThreadId();}
void debug_out(const char* s){debug_text+=s;debug_text+='\n';}
bool safe_read(uintptr_t addr,void* dst,size_t n){SIZE_T done=0;return !n || (ReadProcessMemory(GetCurrentProcess(),reinterpret_cast<const void*>(addr),dst,n,&done) && done==n);}
bool safe_write(uintptr_t addr,const void* src,size_t n){SIZE_T done=0;return !n || (WriteProcessMemory(GetCurrentProcess(),reinterpret_cast<void*>(addr),src,n,&done) && done==n);}
void* module_handle(const char* name){auto it=modules.find(name);return it==modules.end()?nullptr:it->second;}
uintptr_t proc_address(const char* name,const char* sym){auto it=procs.find(std::string(name)+"!"+sym);return it==procs.end()?0:it->second;}
std::string module_dir(){return ".";}
bool list_dir(const std::string& name,std::vector<std::string>& names,bool& error){
    std::error_code ec;std::filesystem::directory_iterator it(name,ec),end; if(ec){error=true;return false;}
    for(;it!=end;it.increment(ec)){if(ec)break;names.push_back(it->path().filename().string());}error=bool(ec);return !error;
}
bool is_dir(const std::string& p){std::error_code ec;return std::filesystem::is_directory(p,ec);}
bool file_exists(const std::string& p){std::error_code ec;return std::filesystem::is_regular_file(p,ec);}
std::string to_game_text(const std::string& s){return s;}
std::string from_game_text(const std::string& s){return s;}
bool key_down(int vk){return keys[vk&255];}
bool game_focused(){return focused;}
}}
