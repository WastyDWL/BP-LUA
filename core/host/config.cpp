#include "config.h"
#include "log.h"
#ifdef BP_USE_RUST_RUNTIME
#include "rust_runtime.h"
#include <iterator>
#endif
#include <cctype>
#include <cstdio>
#include <cstdlib>
#include <cerrno>
#include <fstream>
#include <string>

namespace bp {

#ifndef BP_USE_RUST_RUNTIME
static std::string trim(const std::string& s) {
    size_t a = 0, b = s.size();
    while (a < b && isspace((unsigned char)s[a])) ++a;
    while (b > a && isspace((unsigned char)s[b - 1])) --b;
    return s.substr(a, b - a);
}

static std::string lower(std::string s) {
    for (auto& c : s) c = (char)tolower((unsigned char)c);
    return s;
}

static bool to_bool(const std::string& v,bool def,const std::string& key) {
    std::string l=lower(v);
    if(l=="1"||l=="true"||l=="yes"||l=="on")return true;
    if(l=="0"||l=="false"||l=="no"||l=="off")return false;
    logf("config: некорректное значение '%s', используется %d",key.c_str(),def?1:0);return def;
}
static int to_int(const std::string& v,int def,int lo,int hi,const std::string& key) {
    char* end=nullptr;errno=0;long x=strtol(v.c_str(),&end,0);
    if(errno==ERANGE || !end || end==v.c_str() || *end!=0 || x<lo || x>hi){
        logf("config: '%s' вне допустимого диапазона %d..%d, используется %d",key.c_str(),lo,hi,def);return def;
    }
    return (int)x;
}

#endif
Config load_config(const std::string& ini_path) {
    Config c;
    std::ifstream f(ini_path);
    if (!f) return c;
#ifdef BP_USE_RUST_RUNTIME
    // Preserve native file-path semantics; Rust handles parsing and validation.
    std::string bytes((std::istreambuf_iterator<char>(f)),std::istreambuf_iterator<char>());
    BpRustIniConfig parsed{};
    if(!bp_rs_parse_ini(reinterpret_cast<const uint8_t*>(bytes.data()),bytes.size(),&parsed,nullptr,
        [](void*,const char* key,uint8_t kind){try{logf("config: %s '%s'",kind==1?"invalid value":"unknown key",key);}catch(...){}})) return c;
    c.reload_vk=parsed.reload_vk;
    c.disable_frame_hook=parsed.disable_frame_hook!=0;
    c.disable_console_hook=parsed.disable_console_hook!=0;
    c.disable_event_hooks=parsed.disable_event_hooks!=0;
    c.disable_gui=parsed.disable_gui!=0;
    c.disable_hud_hooks=parsed.disable_hud_hooks!=0;
    c.disable_file_override=parsed.disable_file_override!=0;
    c.reset_on_new_game=parsed.reset_on_new_game!=0;
    c.log_first_calls=parsed.log_first_calls;
    c.wait_game_seconds=parsed.wait_game_seconds;
    c.callback_instruction_budget=parsed.callback_instruction_budget;
    c.load_instruction_budget=parsed.load_instruction_budget;
    c.lua_unsafe_os=parsed.lua_unsafe_os!=0;
    c.safe_fullscreen=parsed.safe_fullscreen!=0;
#else
    std::string line;
    while (std::getline(f, line)) {
        line = trim(line);
        if (line.empty() || line[0] == ';' || line[0] == '#' || line[0] == '[') continue;
        size_t eq = line.find('=');
        if (eq == std::string::npos) continue;
        std::string k = lower(trim(line.substr(0, eq)));
        std::string v = trim(line.substr(eq + 1));
        if      (k == "reloadkey")           c.reload_vk = to_int(v,c.reload_vk,0,254,k);
        else if (k == "disableframehook")    c.disable_frame_hook = to_bool(v,c.disable_frame_hook,k);
        else if (k == "disableconsolehook")  c.disable_console_hook = to_bool(v,c.disable_console_hook,k);
        else if (k == "disableeventhooks")   c.disable_event_hooks = to_bool(v,c.disable_event_hooks,k);
        else if (k == "disablegui")          c.disable_gui = to_bool(v,c.disable_gui,k);
        else if (k == "safefullscreen")      c.safe_fullscreen = to_bool(v,c.safe_fullscreen,k);
        else if (k == "disablehudhooks")     c.disable_hud_hooks = to_bool(v,c.disable_hud_hooks,k);
        else if (k == "disablefileoverride") c.disable_file_override = to_bool(v,c.disable_file_override,k);
        else if (k == "resetonnewgame")      c.reset_on_new_game = to_bool(v,c.reset_on_new_game,k);
        else if (k == "logfirstcalls")       c.log_first_calls = to_int(v,c.log_first_calls,0,100,k);
        else if (k == "waitgameseconds")     c.wait_game_seconds = to_int(v,c.wait_game_seconds,0,300,k);
        else if (k == "callbackinstructionbudget") c.callback_instruction_budget=to_int(v,c.callback_instruction_budget,0,100000000,k);
        else if (k == "loadinstructionbudget") c.load_instruction_budget=to_int(v,c.load_instruction_budget,0,100000000,k);
        else if (k == "luaunsafeos")         c.lua_unsafe_os = to_bool(v,c.lua_unsafe_os,k);
        else logf("config: неизвестный ключ '%s'", k.c_str());
    }
#endif
    return c;
}

} // namespace bp
