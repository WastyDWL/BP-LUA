#pragma once
#include <cstdint>
#include <cstddef>
extern "C" {
struct BpRustCallbacks {
    void* ctx;
    uint8_t (__cdecl *create)(void*);
    uint8_t (__cdecl *load)(void*);
    void (__cdecl *shutdown)(void*);
    void (__cdecl *destroy)(void*);
    double (__cdecl *now)(void*);
    void (__cdecl *input)(void*,uint8_t*);
    void (__cdecl *game_start)(void*,const char*);
    void (__cdecl *frame)(void*,double);
};
uint8_t __cdecl bp_rs_start(const BpRustCallbacks*,int32_t);
void __cdecl bp_rs_stop(const BpRustCallbacks*);
void __cdecl bp_rs_frame(const BpRustCallbacks*);
uint8_t __cdecl bp_rs_running();
uint32_t __cdecl bp_rs_frames();
double __cdecl bp_rs_dt();
uint8_t __cdecl bp_rs_key(int32_t,uint32_t);
void __cdecl bp_rs_reload();
void __cdecl bp_rs_reload_key(int32_t);
void __cdecl bp_rs_reset(const char*);
struct BpRustModInputs {
    const char* root; uint8_t explicit_paths;
    const char* const* paths; size_t paths_len;
    const char* const* extras; size_t extras_len;
    const char* const* names; size_t names_len;
    void* ctx;
    uint8_t (__cdecl *kind)(void*,const char*);
    void (__cdecl *warn)(void*,const char*);
    uint8_t (__cdecl *add)(void*,const char*,const char*,const char*);
};
uint8_t __cdecl bp_rs_discover_mods(const BpRustModInputs*);
struct BpRustIniConfig {
    int32_t reload_vk;
    int32_t disable_frame_hook;
    int32_t disable_console_hook;
    int32_t disable_event_hooks;
    int32_t disable_gui;
    int32_t disable_hud_hooks;
    int32_t disable_file_override;
    int32_t reset_on_new_game;
    int32_t log_first_calls;
    int32_t wait_game_seconds;
    int32_t callback_instruction_budget;
    int32_t load_instruction_budget;
    int32_t lua_unsafe_os;
    int32_t safe_fullscreen;
};
uint8_t __cdecl bp_rs_event_on(const char*,const char*,uintptr_t,int32_t);
int32_t __cdecl bp_rs_event_off(const char*,uintptr_t);
int32_t __cdecl bp_rs_event_rollback(const char*);
void* __cdecl bp_rs_event_begin(const char*,uint8_t*);
int32_t __cdecl bp_rs_event_next(void*,uint64_t*,const char**);
int32_t __cdecl bp_rs_event_result(uint64_t,uint8_t);
void __cdecl bp_rs_event_end(void*);
void __cdecl bp_rs_event_clear();
uint8_t __cdecl bp_rs_alloc_register(uintptr_t,size_t);
uint8_t __cdecl bp_rs_alloc_remove(uintptr_t);
uintptr_t __cdecl bp_rs_alloc_take();
size_t __cdecl bp_rs_alloc_count();
uint64_t __cdecl bp_rs_alloc_bytes();
uint8_t __cdecl bp_rs_parse_ini(const uint8_t*,size_t,BpRustIniConfig*,void*,void (__cdecl *)(void*,const char*,uint8_t));
}
