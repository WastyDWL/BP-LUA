#include "lua_host.h"
#include "lua_bindings.h"
#include "config.h"
#include "log.h"
#include "platform.h"

#include "lua.h"
#include "lauxlib.h"
#include "lualib.h"

#include <algorithm>
#include <cctype>
#include <cstring>

namespace bp {

// печать в консоль игры; без неё (песочница) — в журнал. Консоль ядра (bp.devconsole) видит и то, и другое.
static void cprint(const Providers& p, const char* s) {
    if (p.console_print) p.console_print(s);
    else { console_tap(s); log_line(s); }
}

LuaHost& LuaHost::get() {
    static LuaHost h;
    return h;
}

static std::string join_path(const std::string& a, const std::string& b) {
    if (a.empty()) return b;
    char last = a.back();
    return (last == '/' || last == '\\') ? a + b : a + "/" + b;
}

static bool ends_with(const std::string& s, const char* suf) {
    size_t n = strlen(suf);
    return s.size() >= n && s.compare(s.size() - n, n, suf) == 0;
}

static std::string upper(std::string s) {
    for (auto& c : s) c = (char)toupper((unsigned char)c);
    return s;
}

#ifdef BP_USE_RUST_RUNTIME
// Native Xenus/Lua bridge: all callbacks are C ABI and contain C++ exceptions.
// Rust never holds its state lock while calling back into game/Lua code.
BpRustCallbacks LuaHost::rust_callbacks(){
    BpRustCallbacks c{};c.ctx=this;
    c.create=[](void* p)->uint8_t{auto* h=(LuaHost*)p;try{return h->create_state_locked()?1:0;}catch(...){try{h->destroy_state_locked();}catch(...){}return 0;}};
    c.load=[](void* p)->uint8_t{try{((LuaHost*)p)->load_mods_locked();return 1;}catch(...){return 0;}};
    c.shutdown=[](void* p){try{((LuaHost*)p)->fire_locked("shutdown",false,0);}catch(...){}};
    c.destroy=[](void* p){try{((LuaHost*)p)->destroy_state_locked();}catch(...){}};
    c.now=[](void*)->double{try{return plat::now_seconds();}catch(...){return 0.;}};
    c.input=[](void*,uint8_t* keys){try{bool focused=plat::game_focused();for(int i=1;i<255;++i)keys[i]=focused && plat::key_down(i)?1:0;}catch(...){}};
    c.game_start=[](void* p,const char* why){try{((LuaHost*)p)->fire_args_locked("game_start",[why](lua_State* L){lua_pushstring(L,why);return 1;});}catch(...){}};
    c.frame=[](void* p,double dt){try{((LuaHost*)p)->fire_locked("frame",true,dt);}catch(...){}};
    return c;
}
#endif
// ------------------------------------------------------------------ жизненный цикл
bool LuaHost::start(const std::string& root, const Config& cfg, const Providers& prov) {
    std::lock_guard<std::recursive_mutex> l(mu_);
    if (L_) return true;
    root_ = root;
    cfg_ = cfg;
    prov_ = prov;
#ifdef BP_USE_RUST_RUNTIME
    auto callbacks=rust_callbacks();
    return bp_rs_start(&callbacks,cfg_.reload_vk)!=0;
#else
    frames_ = 0;
    last_time_ = 0;
    dt_ = 0; depth_ = 0;
    reload_pending_ = false; reset_reason_.clear(); reload_key_prev_ = false;
    key_cur_.fill(0); key_prev_.fill(0);
    if (!create_state_locked()) return false;
    load_mods_locked();
    return true;
#endif
}

void LuaHost::stop() {
    std::lock_guard<std::recursive_mutex> l(mu_);
    if (!L_) return;
#ifdef BP_USE_RUST_RUNTIME
    auto callbacks=rust_callbacks();bp_rs_stop(&callbacks);
#else
    fire_locked("shutdown", false, 0);
    destroy_state_locked();
    reload_pending_ = false; reset_reason_.clear(); reload_key_prev_ = false;
#endif
}

bool LuaHost::create_state_locked() {
    L_ = luaL_newstate();
    if (!L_) { logf("Lua: не удалось создать состояние (нет памяти)"); return false; }
    lua_atpanic(L_, [](lua_State* L) -> int {
        const char* m = lua_tostring(L, -1);
        logf("Lua PANIC: %s", m ? m : "?");
        return 0;
    });
    lua_pushlightuserdata(L_,this);
    lua_pushcclosure(L_,[](lua_State* L)->int{
        auto* host=static_cast<LuaHost*>(lua_touserdata(L,lua_upvalueindex(1)));
        host->configure_state_locked();return 0;
    },1);
    if(!bindings_call(L_,0,0,"инициализация Lua")){
        lua_close(L_);L_=nullptr;bindings_close();return false;
    }
    running_.store(true,std::memory_order_release);
    return true;
}
void LuaHost::configure_state_locked() {
    luaL_requiref(L_, "_G", luaopen_base, 1);          lua_pop(L_, 1);
    luaL_requiref(L_, "package", luaopen_package, 1);  lua_pop(L_, 1);
    luaL_requiref(L_, "coroutine", luaopen_coroutine, 1); lua_pop(L_, 1);
    luaL_requiref(L_, "table", luaopen_table, 1);      lua_pop(L_, 1);
    luaL_requiref(L_, "io", luaopen_io, 1);            lua_pop(L_, 1);
    luaL_requiref(L_, "os", luaopen_os, 1);            lua_pop(L_, 1);
    luaL_requiref(L_, "string", luaopen_string, 1);    lua_pop(L_, 1);
    luaL_requiref(L_, "math", luaopen_math, 1);        lua_pop(L_, 1);
    luaL_requiref(L_, "utf8", luaopen_utf8, 1);        lua_pop(L_, 1);
    luaL_requiref(L_, "debug", luaopen_debug, 1);      lua_pop(L_, 1);

    // Гигиена: загрузка C-модулей и запуск процессов отключены (это НЕ граница безопасности:
    // через mem/native скрипт и так может всё; ставьте только моды, которым доверяете).
    std::string lib = cfg_.lib_dir.empty() ? join_path(root_, "lib") : cfg_.lib_dir;
    std::string path = join_path(lib, "?.lua") + ";" + join_path(lib, "?/init.lua");
    lua_getglobal(L_, "package");
    lua_pushstring(L_, path.c_str()); lua_setfield(L_, -2, "path");
    lua_pushstring(L_, "");           lua_setfield(L_, -2, "cpath");
    lua_pushnil(L_); lua_setfield(L_, -2, "loadlib");
    lua_pop(L_, 1);
    if (!cfg_.lua_unsafe_os) {
        lua_getglobal(L_, "os");
        for (const char* k : { "execute", "exit", "remove", "rename", "tmpname", "setlocale", "getenv" }) { lua_pushnil(L_); lua_setfield(L_, -2, k); }
        lua_pop(L_, 1);
        lua_getglobal(L_, "io");
        lua_pushnil(L_); lua_setfield(L_, -2, "popen");
        lua_pop(L_, 1);
    }

    bindings_open(L_, this);
    if (prov_.open_libs) prov_.open_libs(L_);
}

void LuaHost::destroy_state_locked() {
    if (!L_) return;
    running_.store(false,std::memory_order_release);
    lua_close(L_);
    L_ = nullptr;
    bindings_close();
    mods_.clear();
}

// ------------------------------------------------------------------ загрузка модов
bool LuaHost::load_one_mod_locked(const ModInfo& mod, const std::string& main_file) {
    bindings_set_current_mod(mod.name);
    int top = lua_gettop(L_);
    if (luaL_loadfile(L_, main_file.c_str()) != LUA_OK) {
        logf("мод '%s': ошибка загрузки: %s", mod.name.c_str(), lua_tostring(L_, -1));
        lua_settop(L_, top);
        bindings_set_current_mod("(runtime)");
        return false;
    }
    const int commands=bindings_checkpoint_commands(L_);
    bindings_make_mod_env(L_, mod.name, mod.dir);          // [chunk, env]
    lua_setupvalue(L_, -2, 1);                              // _ENV чанка = env
    bool ok = bindings_call(L_, 0, 0, ("загрузка мода " + mod.name).c_str(),cfg_.load_instruction_budget);
    bindings_finish_mod_load(L_,mod.name,commands,ok);
    lua_settop(L_, top);
    bindings_set_current_mod("(runtime)");
    return ok;
}

void LuaHost::load_mods_locked() {
    // Библиотека bp (генерируемое API + помощники). Отсутствие файла не ошибка.
    {
        int top = lua_gettop(L_);
        std::string lib = cfg_.lib_dir.empty() ? join_path(root_, "lib") : cfg_.lib_dir;
        if (plat::file_exists(join_path(lib,"bp.lua")) || plat::file_exists(join_path(lib,"bp/init.lua"))) {
            int commands=bindings_checkpoint_commands(L_);
            bindings_set_current_mod("(runtime)");
            lua_getglobal(L_, "require");lua_pushstring(L_, "bp");
            bool ok=bindings_call(L_,1,1,"require bp",cfg_.load_instruction_budget);
            if(ok)lua_setglobal(L_,"bp");
            bindings_finish_mod_load(L_,"(runtime)",commands,ok);
            lua_settop(L_,top);
            if(!ok){logf("Библиотека bp не загружена; моды пропущены. Исправьте библиотеку и нажмите F10.");return;}
        }
    }

    // Явный список модов (песочница): папка с main.lua или файл .lua
#ifdef BP_USE_RUST_RUNTIME
    // Win32 keeps ANSI path access; Rust owns selection, ordering and names.
    std::vector<std::string> names; bool err=false;
    if(!cfg_.explicit_mod_paths && cfg_.mod_paths.empty() && !plat::list_dir(join_path(root_,"mods"),names,err))
        logf("Lua: cannot list mods in %s",root_.c_str());
    auto pointers=[](const std::vector<std::string>& values){std::vector<const char*> ptrs;for(const auto& v:values)ptrs.push_back(v.c_str());return ptrs;};
    auto paths=pointers(cfg_.mod_paths),extras=pointers(cfg_.extra_mods),entries=pointers(names);
    BpRustModInputs input{};input.root=root_.c_str();input.explicit_paths=cfg_.explicit_mod_paths?1:0;
    input.paths=paths.data();input.paths_len=paths.size();input.extras=extras.data();input.extras_len=extras.size();input.names=entries.data();input.names_len=entries.size();input.ctx=this;
    input.kind=[](void*,const char* p)->uint8_t{try{return plat::is_dir(p)?2:plat::file_exists(p)?1:0;}catch(...){return 0;}};
    input.warn=[](void*,const char* p){try{logf("Lua: mod skipped (missing main.lua or file): %s",p);}catch(...){}};
    input.add=[](void* context,const char* name,const char* dir,const char* main)->uint8_t{try{auto* h=static_cast<LuaHost*>(context);ModInfo mod;mod.name=name;mod.dir=dir;mod.loaded=h->load_one_mod_locked(mod,main);logf("Lua: mod '%s': %s",name,mod.loaded?"loaded":"failed");h->mods_.push_back(std::move(mod));return 1;}catch(...){return 0;}};
    if(!bp_rs_discover_mods(&input))logf("Lua: Rust mod discovery failed");
#else
    auto unique_name = [&](ModInfo& mod) {
        std::string base=mod.name;size_t suffix=1;
        while(std::any_of(mods_.begin(),mods_.end(),[&](const ModInfo& m){return m.name==mod.name;}))
            mod.name=base+"_"+std::to_string(suffix++);
    };
    auto load_path = [&](const std::string& path) {
        std::string p = path;
        while (!p.empty() && (p.back() == '\\' || p.back() == '/')) p.pop_back();
        size_t s = p.find_last_of("\\/");
        std::string base = s == std::string::npos ? p : p.substr(s + 1);
        std::string parent = s == std::string::npos ? std::string(".") : p.substr(0, s);
        ModInfo mod;
        std::string main_file;
        if (plat::is_dir(p)) {
            main_file = join_path(p, "main.lua");
            if (!plat::file_exists(main_file)) { logf("мод '%s': нет main.lua, пропущен", p.c_str()); return; }
            mod.name = base; mod.dir = p;
        } else if (ends_with(p, ".lua") && plat::file_exists(p)) {
            main_file = p;
            if (base == "main.lua") {                       // .../имя_мода/main.lua
                size_t s2 = parent.find_last_of("\\/");
                mod.name = s2 == std::string::npos ? parent : parent.substr(s2 + 1);
            } else mod.name = base.substr(0, base.size() - 4);
            mod.dir = parent;
        } else { logf("мод '%s': не найден", p.c_str()); return; }
        unique_name(mod);
        mod.loaded = load_one_mod_locked(mod, main_file);
        logf("мод '%s': %s", mod.name.c_str(), mod.loaded ? "загружен" : "ОШИБКА (см. выше)");
        mods_.push_back(mod);
    };

    std::string mods_dir = join_path(root_, "mods");
    std::vector<std::string> names; bool err = false;
    if (cfg_.explicit_mod_paths || !cfg_.mod_paths.empty()) {
        for (auto& mp : cfg_.mod_paths) load_path(mp);
    } else if (!plat::list_dir(mods_dir, names, err)) {
        logf("модов нет: папка не найдена: %s", mods_dir.c_str());
    } else {
        std::sort(names.begin(), names.end());
        for (auto& n : names) {
            if (n.empty() || n[0] == '_' || n[0] == '.') continue;
            std::string full = join_path(mods_dir, n);
            ModInfo mod;
            std::string main_file;
            if (plat::is_dir(full)) {
                main_file = join_path(full, "main.lua");
                if (!plat::file_exists(main_file)) { logf("мод '%s': нет main.lua, пропущен", n.c_str()); continue; }
                mod.name = n; mod.dir = full;
            } else if (ends_with(n, ".lua")) {
                main_file = full;
                mod.name = n.substr(0, n.size() - 4); mod.dir = mods_dir;
            } else continue;
            unique_name(mod);
            mod.loaded = load_one_mod_locked(mod, main_file);
            logf("мод '%s': %s", mod.name.c_str(), mod.loaded ? "загружен" : "ОШИБКА (см. выше)");
            mods_.push_back(mod);
        }
    }
    for (auto& em : cfg_.extra_mods) load_path(em);
#endif
    logf("Lua-хост запущен: модов %u, корень %s", (unsigned)mods_.size(), root_.c_str());
    fire_locked("init", false, 0);
}

void LuaHost::do_reload_locked() {
    logf("перезагрузка скриптов...");
    fire_locked("shutdown", false, 0);
    destroy_state_locked();
    if (create_state_locked()) load_mods_locked();
}

void LuaHost::request_reload() {
    std::lock_guard<std::recursive_mutex> l(mu_);
#ifdef BP_USE_RUST_RUNTIME
    if(L_)bp_rs_reload();
#else
    if (L_) reload_pending_ = true;
#endif
}
void LuaHost::request_reload(const Config& cfg) {
    std::lock_guard<std::recursive_mutex> l(mu_);
    if (!L_) return;
    cfg_=cfg;
#ifdef BP_USE_RUST_RUNTIME
    bp_rs_reload_key(cfg_.reload_vk);bp_rs_reload();
#else
    reload_pending_=true;
#endif
}

// ------------------------------------------------------------------ ввод
void LuaHost::update_input_locked() {
    key_prev_ = key_cur_;
    bool focused = plat::game_focused();
    for (int vk = 1; vk < 255; ++vk) key_cur_[vk] = focused && plat::key_down(vk) ? 1 : 0;
}

#ifdef BP_USE_RUST_RUNTIME
bool LuaHost::key_down_cached(int vk) const {return bp_rs_key(vk,0)!=0;}
bool LuaHost::key_pressed(int vk) const {return bp_rs_key(vk,1)!=0;}
bool LuaHost::key_released(int vk) const {return bp_rs_key(vk,2)!=0;}
#else
bool LuaHost::key_down_cached(int vk) const { std::lock_guard<std::recursive_mutex> l(mu_); return vk > 0 && vk < 256 && key_cur_[vk]; }
bool LuaHost::key_pressed(int vk) const     { std::lock_guard<std::recursive_mutex> l(mu_); return vk > 0 && vk < 256 && key_cur_[vk] && !key_prev_[vk]; }
bool LuaHost::key_released(int vk) const    { std::lock_guard<std::recursive_mutex> l(mu_); return vk > 0 && vk < 256 && !key_cur_[vk] && key_prev_[vk]; }

#endif

// ------------------------------------------------------------------ события
void LuaHost::fire_locked(const char* name, bool has_num, double num) {
    if (!has_num) { fire_args_locked(name, nullptr); return; }
    fire_args_locked(name, [num](lua_State* L) { lua_pushnumber(L, num); return 1; });
}

void LuaHost::fire_args_locked(const char* name, const std::function<int(lua_State*)>& push) {
    if (!L_) return;
    bindings_fire(L_, name, push);
}

void LuaHost::fire_event_args(const char* name, const std::function<int(lua_State*)>& push) {
    std::lock_guard<std::recursive_mutex> l(mu_);
    fire_args_locked(name, push);
}

bool LuaHost::fire_event_table(const char* name, const std::function<void(lua_State*)>& fill,
                               const std::function<void(lua_State*)>& read) {
    std::lock_guard<std::recursive_mutex> l(mu_);
    if (!L_) return false;
    lua_State* L = L_;
    int top = lua_gettop(L);
    lua_newtable(L);
    if (fill) fill(L);
    lua_pushboolean(L, 0);
    lua_setfield(L, -2, "cancel");
    int ref = luaL_ref(L, LUA_REGISTRYINDEX);
    fire_args_locked(name, [ref](lua_State* S) { lua_rawgeti(S, LUA_REGISTRYINDEX, ref); return 1; });
    lua_rawgeti(L, LUA_REGISTRYINDEX, ref);
    if (read) read(L);
    lua_settop(L, top);
    luaL_unref(L, LUA_REGISTRYINDEX, ref);
    return true;
}

bool LuaHost::fire_event_cancelable(const char* name, const std::function<void(lua_State*)>& fill) {
    std::lock_guard<std::recursive_mutex> l(mu_);
    if (!L_) return false;
    lua_State* L = L_;
    int top = lua_gettop(L);
    lua_newtable(L);
    if (fill) fill(L);
    lua_pushboolean(L, 0);
    lua_setfield(L, -2, "cancel");
    int ref = luaL_ref(L, LUA_REGISTRYINDEX);
    fire_args_locked(name, [ref](lua_State* S) { lua_rawgeti(S, LUA_REGISTRYINDEX, ref); return 1; });
    lua_rawgeti(L, LUA_REGISTRYINDEX, ref);
    lua_getfield(L, -1, "cancel");
    bool cancel = lua_toboolean(L, -1) != 0;
    luaL_unref(L, LUA_REGISTRYINDEX, ref);
    lua_settop(L, top);
    return cancel;
}

void LuaHost::request_reset(const char* reason) {
    std::lock_guard<std::recursive_mutex> l(mu_);
    if (!L_) return;
#ifdef BP_USE_RUST_RUNTIME
    bp_rs_reset(reason);logf("сброс состояния модов (%s): Rust-планировщик пересоздаст Lua",reason?reason:"");
#else
    reload_pending_ = true;
    reset_reason_ = reason ? reason : "";
    logf("сброс состояния модов (%s): Lua будет пересоздан в начале следующего кадра", reset_reason_.c_str());
#endif
}

void LuaHost::fire_event(const char* name) {
    std::lock_guard<std::recursive_mutex> l(mu_);
    fire_locked(name, false, 0);
}

void LuaHost::fire_event_num(const char* name, double arg) {
    std::lock_guard<std::recursive_mutex> l(mu_);
    fire_locked(name, true, arg);
}

void LuaHost::frame() {
    std::lock_guard<std::recursive_mutex> l(mu_);
#ifdef BP_USE_RUST_RUNTIME
    auto callbacks=rust_callbacks();bp_rs_frame(&callbacks);
#else
    if (!L_ || depth_ > 0) return;
    ++depth_;
    struct FrameGuard { int& depth; ~FrameGuard(){ --depth; } } guard{depth_};
    if (reload_pending_) {
        reload_pending_ = false;
        do_reload_locked();
        last_time_ = 0.;
        if (!L_) { reset_reason_.clear(); return; }
        if (!reset_reason_.empty()) {
            std::string why = reset_reason_;
            reset_reason_.clear();
            fire_args_locked("game_start", [why](lua_State* S) { lua_pushstring(S, why.c_str()); return 1; });
        }
    }

    double now = plat::now_seconds();
    dt_ = last_time_ > 0 ? now - last_time_ : 0.0;
    last_time_ = now;
    ++frames_;

    update_input_locked();
    if (cfg_.reload_vk > 0 && cfg_.reload_vk < 255) {
        bool down = key_cur_[cfg_.reload_vk] != 0;
        if (down && !reload_key_prev_) reload_pending_ = true;     // выполнится в начале следующего кадра
        reload_key_prev_ = down;
    }
    fire_locked("frame", true, dt_);
#endif
}

// ------------------------------------------------------------------ консоль
bool LuaHost::builtin_console_locked(const std::string& name, const std::string& rest) {
    if (name == "BPLUA_RELOAD") {
        request_reload();
        cprint(prov_, "[bp-lua] перезагрузка скриптов при следующем кадре\n");
        return true;
    }
    if (name == "BPLUA_LIST") {
        std::vector<std::string> lines;
        bindings_list(L_, lines);
        std::string out = "[bp-lua] модов: " + std::to_string(mods_.size()) + ", команд: " + std::to_string(lines.size()) + "\n";
        for (auto& m : mods_) out += "  мод " + m.name + (m.loaded ? "" : " (ОШИБКА)") + "\n";
        for (auto& s : lines) out += s + "\n";
        cprint(prov_, out.c_str());
        return true;
    }
    if (name == "BPLUA") {
        if (rest.empty()) { cprint(prov_, "использование: BPLUA <код Lua>\n"); return true; }
        run_string(rest.c_str(), "=console");
        return true;
    }
    return false;
}

bool LuaHost::console(const char* cmd) {
    std::lock_guard<std::recursive_mutex> l(mu_);
    if (!L_ || !cmd) return false;
    std::string s = cmd;
    size_t a = 0; while (a < s.size() && isspace((unsigned char)s[a])) ++a;
    size_t b = a; while (b < s.size() && !isspace((unsigned char)s[b])) ++b;
    if (a == b) return false;
    std::string name = upper(s.substr(a, b - a));
    if (name.rfind("BPLUA", 0) == 0) {
        std::string rest = s.substr(b);
        size_t r = 0; while (r < rest.size() && isspace((unsigned char)rest[r])) ++r;
        if (builtin_console_locked(name, rest.substr(r))) return true;
    }
    return bindings_console_dispatch(L_, cmd) != 0;
}

int LuaHost::run_string(const char* code, const char* chunk_name) {
    std::lock_guard<std::recursive_mutex> l(mu_);
    if (!L_ || !code) return 1;
    if (!chunk_name) chunk_name = "=runtime";
    int top = lua_gettop(L_);
    if (luaL_loadbuffer(L_, code, strlen(code), chunk_name) != LUA_OK) {
        logf("Lua: синтаксическая ошибка: %s", lua_tostring(L_, -1));
        { std::string m = std::string("[bp-lua] ") + lua_tostring(L_, -1) + "\n"; cprint(prov_, m.c_str()); }
        lua_settop(L_, top);
        return 1;
    }
    bool ok = bindings_call(L_, 0, 0, chunk_name,cfg_.load_instruction_budget);
    lua_settop(L_, top);
    return ok ? 0 : 1;
}

} // namespace bp
