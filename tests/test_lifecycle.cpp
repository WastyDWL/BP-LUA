#include "../core/host/lua_host.h"
#include "../core/host/config.h"
#include "../core/host/log.h"
#include "test_support.h"
#include "lua.h"
#include "lauxlib.h"
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <fstream>
static int failed=0;
static int log_calls=0;
static void nested_log(const char*){++log_calls;bp::log_line("nested diagnostic");}
#define CHECK(x) do{if(!(x)){printf("FAIL line %d: %s\n",__LINE__,#x);++failed;}}while(0)
int main(int argc,char** argv){
    bp::log_init(nullptr); bp::Config cfg; bp::Providers prov;
    bp::log_set_listener(nested_log);bp::log_line("outer diagnostic");bp::log_set_listener(nullptr);
    CHECK(log_calls==1);CHECK(test_debug_output().find("nested diagnostic")!=std::string::npos);
    auto& h=bp::LuaHost::get();const char* root=argc>1?argv[1]:".";
    const std::string config_file=std::string(root)+"/invalid-test.ini";
    {std::ofstream f(config_file);f<<"ReloadKey=4294967296\nWaitGameSeconds=2147483647\nLogFirstCalls=-10\nResetOnNewGame=typo\nDisableGui=on\n";}
    auto parsed=bp::load_config(config_file);CHECK(parsed.reload_vk==0x79 && parsed.wait_game_seconds==60 && parsed.log_first_calls==3 && parsed.reset_on_new_game && parsed.disable_gui);
    bp::Providers broken;broken.open_libs=[](lua_State* L){luaL_error(L,"fixture: provider failure");};
    CHECK(!h.start(root,cfg,broken) && !h.running());
    cfg.callback_instruction_budget=20000;
    CHECK(h.start(root,cfg,prov));
#ifdef BP_USE_RUST_RUNTIME
    CHECK(h.run_string("assert(host.runtime=='rust+lua'); local p=mem.alloc(2048); assert(mem.process().lua_alloc_bytes==2048); mem.free(p); assert(mem.process().lua_alloc_bytes==0)","=rust_resources")==0);
#endif
    CHECK(h.run_string("assert(type(bp)=='table' and bp.capabilities.network==false)","=optional_network")==0);
    CHECK(h.run_string(nullptr,"=invalid")!=0);
    CHECK(h.mods().size()==2 && h.mods()[0].loaded && !h.mods()[1].loaded);
    h.fire_event("failed_load");CHECK(h.console("ROLLBACKCMD"));CHECK(!h.console("FAILEDONLY"));
    CHECK(h.run_string("assert(good_event_count==1 and good_command_count==1 and bad_event_count==nil and bad_command_count==nil)","=rollback") == 0);
    CHECK(h.run_string(R"lua(
        local new_calls=0
        local dead=function() error('removed handler ran') end
        local first=true
        local add=function() new_calls=new_calls+1 end
        events.on('mutation',function()
            if first then first=false; events.off('mutation',dead); events.on('mutation',add) end
        end)
        events.on('mutation',dead)
        events.emit('mutation'); assert(new_calls==0)
        events.emit('mutation'); assert(new_calls==1,'listener registered during dispatch was lost')
        local nested=false;local nested_calls=0
        local wrong=function() error('removed nested handler ran') end
        events.on('nested',function()
            if not nested then
                nested=true; events.off('nested',wrong); events.emit('nested')
                events.on('nested',function() nested_calls=nested_calls+1 end)
            end
        end)
        events.on('nested',wrong); events.emit('nested');events.emit('nested')
        assert(nested_calls==1,'nested dispatch lost newly registered listener')
    )lua","=event_mutation")==0);
    CHECK(h.run_string(R"lua(
        local p=mem.alloc(2048);local str=string.rep("abcd",256)
        mem.write_string(p,str);assert(mem.read_string(p,2048)==str);assert(mem.read_string(p,25)==str:sub(1,25));
        assert(not pcall(mem.read,p,"u8",4294967297));mem.free(p)
    )lua","=memory_chunks")==0);
    CHECK(h.run_string(R"lua(
        events.on("budget",function() while true do end end)
        events.on("budget",function() _G.budget_other=(_G.budget_other or 0)+1 end)
        events.emit("budget");assert(budget_other==1)
    )lua","=watchdog")==0);
    CHECK(test_debug_output().find("лимит инструкций Lua")!=std::string::npos);
    CHECK(lua_gettop(h.state())==0);
    h.request_reload();h.stop();CHECK(h.start(root,cfg,prov));
    CHECK(h.run_string("restart_marker=123","=restart")==0);h.frame();
    CHECK(h.run_string("assert(restart_marker==123)","=restart_check")==0);
    const auto t0=std::chrono::steady_clock::now();
    int cycles=20; if(const char* setting=std::getenv("BP_QA_RELOAD_CYCLES")){long n=std::strtol(setting,nullptr,10);if(n>=1&&n<=10000)cycles=(int)n;}
    for(int i=0;i<cycles;++i){
        CHECK(h.run_string("_G.leak_probe=mem.alloc(1024)","=stress_alloc")==0);
        h.request_reload();h.frame();CHECK(h.running());
        CHECK(h.run_string("assert(leak_probe==nil and mem.process().lua_allocs==0)","=stress_free")==0);
        CHECK(lua_gettop(h.state())==0);
    }
    printf("%d reloads: %.3f seconds\n",cycles,std::chrono::duration<double>(std::chrono::steady_clock::now()-t0).count());
    auto explicit_empty=cfg;explicit_empty.explicit_mod_paths=true;explicit_empty.mod_paths.clear();
    h.request_reload(explicit_empty);h.frame();CHECK(h.running() && h.mods().empty());
    h.request_reload(cfg);h.frame();CHECK(h.running() && h.mods().size()==2);
    h.stop();CHECK(!h.running());
    printf("LIFECYCLE: %d failures\n",failed);if(failed)puts(test_debug_output().c_str());return failed!=0;
}
