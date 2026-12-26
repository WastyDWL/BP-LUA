// Тесты библиотеки bp (сгенерированное API): разбор всех подписей и вызовы через поддельные экспорты game.dll/vital.dll.
#include "../core/host/lua_host.h"
#include "../core/host/config.h"
#include "../core/host/log.h"
#include "test_support.h"
#include <cstdio>
#include <cstring>
#include <map>
#include <string>
#include <vector>
#if defined(_MSC_VER)
#define CC(x) __##x
#define BP_TEST_THIS __fastcall
#define BP_TEST_EDX , void*
#else
#define CC(x) __attribute__((x))
#define BP_TEST_THIS __attribute__((thiscall))
#define BP_TEST_EDX
#endif
static std::map<std::string, std::vector<int>> g_reports;
static float g_last_exp = 0; static int g_last_exp_id = 0; static int g_nobloodvar = 0;
extern "C" {
void CC(cdecl) t_report(const char* n, int ok) { g_reports[n].push_back(ok); }
int  CC(cdecl) f_enemy1(int a) { return 100 + a; }
int  CC(cdecl) f_enemy2(int a, int b) { return a * 1000 + b; }
void CC(cdecl) f_addexp(int id, float v) { g_last_exp_id = id; g_last_exp = v; }
void BP_TEST_THIS f_select(int* self BP_TEST_EDX, int w) { *self = w; }
unsigned char CC(cdecl) f_pause() { return 1; }
float CC(cdecl) f_mass(int id) { return id * 2.25f; }
int CC(cdecl) f_focus(int a) { return a+65536; }
double CC(cdecl) f_time() { return 1000000000.125; }
int CC(cdecl) f_msg(int a,int b,void* c,void* d) { return a==3 && b==7 && c==(void*)0x1234 && d==nullptr ? 91 : -1; }
unsigned char* CC(cdecl) f_pw(int v) { return v==-1 ? reinterpret_cast<unsigned char*>(0x12345) : nullptr; }
#if defined(_MSC_VER) && defined(_M_IX86)
// Return signed AL with deliberately dirty upper EAX, as permitted by the x86 ABI.
__declspec(naked) char CC(cdecl) f_level(int) { __asm { mov eax, 0x123456FE } __asm { ret } }
__declspec(naked) char CC(cdecl) f_param(int,int) { __asm { mov eax, 0x76543205 } __asm { ret } }
#else
char CC(cdecl) f_level(int) { return -2; }
char CC(cdecl) f_param(int,int) { return 5; }
#endif
}
static int fails = 0;
int main(int argc, char** argv) {
    bp::log_init(nullptr);
    test_register_module("test", (void*)1);
    test_register_proc("test", "t_report", (uintptr_t)&t_report);
    test_register_module("game.dll", (void*)2); test_register_module("vital.dll", (void*)3);
    test_register_proc("game.dll", "?sideGetEnemyCount@@YAHH@Z", (uintptr_t)&f_enemy1);
    test_register_proc("game.dll", "?sideGetEnemyCount@@YAHHH@Z", (uintptr_t)&f_enemy2);
    test_register_proc("game.dll", "?hpAddExperience@@YAXHM@Z", (uintptr_t)&f_addexp);
    test_register_proc("game.dll", "?SelectWeapon@t_player@@QAEXF@Z", (uintptr_t)&f_select);
    test_register_proc("game.dll", "?bGameNoBlood@@3HA", (uintptr_t)&g_nobloodvar);
    test_register_proc("game.dll", "gameNewFrame", (uintptr_t)&f_pause);
    test_register_proc("vital.dll", "?stGetPause@@YAEXZ", (uintptr_t)&f_pause);
    test_register_proc("vital.dll", "?sidGetMass@@YAMH@Z", (uintptr_t)&f_mass);
    test_register_proc("vital.dll","clGetFocus",(uintptr_t)&f_focus);
    test_register_proc("vital.dll","GetCurTime",(uintptr_t)&f_time);
    test_register_proc("vital.dll","msgSendOutside",(uintptr_t)&f_msg);
    test_register_proc("vital.dll","pwNewInitBuffer",(uintptr_t)&f_pw);
    test_register_proc("game.dll","upgradeGetLevel",(uintptr_t)&f_level);
    test_register_proc("game.dll","upgradeGetParameterLevel",(uintptr_t)&f_param);
    bp::Config cfg;
    bp::Providers prov; prov.player_ptr = []() -> uintptr_t { return 0; };
    auto& host = bp::LuaHost::get();
    if (!host.start(argc > 1 ? argv[1] : "tests/api_root", cfg, prov)) { printf("FAIL: start\n"); return 1; }
    if(host.run_string(R"lua(
        assert(bp.vital.clGetFocus(10)==65546)
        assert(bp.vital.GetCurTime()==1000000000.125)
        assert(bp.vital.msgSendOutside(3,7,0x1234,nil)==91)
        assert(bp.vital.pwNewInitBuffer(-1)==0x12345)
        assert(bp.game.upgradeGetLevel(1)==-2)
        assert(bp.game.upgradeGetParameterLevel(1,2)==5)
    )lua","=sdk_abi_regression")!=0){printf("FAIL: six SDK ABI regressions\n");++fails;}
    if(host.run_string(R"lua(
        assert(bp.game.sideGetEnemyCount_with_integer(2)==102)
        assert(bp.game.sideGetEnemyCount_with_integer_and_integer(4,5)==4005)
        assert(bp.game.sideGetEnemyCount_with_integer == bp.game.sideGetEnemyCount__i)
        assert(bp.player.get_money == bp.player.money and bp.player.get_position() == nil)
        assert(bp.entity.get_position == bp.entity.pos)
        assert(bp.vehicle.get_speed() == nil)
        assert(bp.inventory.get_items == bp.inventory.list)
        assert(bp.dialog.select_choice == bp.dialog.select)
        assert(bp.time.set_time == bp.time.set)
    )lua","=readable_api")!=0){printf("FAIL: readable API\n");++fails;}
    if(host.run_string(R"lua(
        assert(type(events.on)=="function", "missing catalog function: events.on")
        assert(type(events.off)=="function", "missing catalog function: events.off")
        assert(type(log.info)=="function", "missing catalog function: log.info")
        assert(type(host.reload)=="function", "missing catalog function: host.reload")
        assert(type(bp.in_game)=="function", "missing catalog function: bp.in_game")
        assert(type(bp.message)=="function", "missing catalog function: bp.message")
        assert(type(bp.player.is_alive)=="function", "missing catalog function: bp.player.is_alive")
        assert(type(bp.player.get_pointer)=="function", "missing catalog function: bp.player.get_pointer")
        assert(type(bp.player.get_id)=="function", "missing catalog function: bp.player.get_id")
        assert(type(bp.player.get_money)=="function", "missing catalog function: bp.player.get_money")
        assert(type(bp.player.set_money)=="function", "missing catalog function: bp.player.set_money")
        assert(type(bp.player.add_money)=="function", "missing catalog function: bp.player.add_money")
        assert(type(bp.player.get_health)=="function", "missing catalog function: bp.player.get_health")
        assert(type(bp.player.get_body_health)=="function", "missing catalog function: bp.player.get_body_health")
        assert(type(bp.player.heal_fully)=="function", "missing catalog function: bp.player.heal_fully")
        assert(type(bp.player.get_armor)=="function", "missing catalog function: bp.player.get_armor")
        assert(type(bp.player.set_armor)=="function", "missing catalog function: bp.player.set_armor")
        assert(type(bp.player.get_position)=="function", "missing catalog function: bp.player.get_position")
        assert(type(bp.player.get_position_meters)=="function", "missing catalog function: bp.player.get_position_meters")
        assert(type(bp.player.get_stats)=="function", "missing catalog function: bp.player.get_stats")
        assert(type(bp.entity.find_by_id)=="function", "missing catalog function: bp.entity.find_by_id")
        assert(type(bp.entity.get_id)=="function", "missing catalog function: bp.entity.get_id")
        assert(type(bp.entity.is_valid)=="function", "missing catalog function: bp.entity.is_valid")
        assert(type(bp.entity.get_position)=="function", "missing catalog function: bp.entity.get_position")
        assert(type(bp.entity.get_rotation)=="function", "missing catalog function: bp.entity.get_rotation")
        assert(type(bp.entity.get_sid)=="function", "missing catalog function: bp.entity.get_sid")
        assert(type(bp.entity.get_name)=="function", "missing catalog function: bp.entity.get_name")
        assert(type(bp.entity.get_distance)=="function", "missing catalog function: bp.entity.get_distance")
        assert(type(bp.entity.teleport)=="function", "missing catalog function: bp.entity.teleport")
        assert(type(bp.entity.iterate)=="function", "missing catalog function: bp.entity.iterate")
        assert(type(bp.vehicle.get_current)=="function", "missing catalog function: bp.vehicle.get_current")
        assert(type(bp.vehicle.get_kind)=="function", "missing catalog function: bp.vehicle.get_kind")
        assert(type(bp.vehicle.get_health)=="function", "missing catalog function: bp.vehicle.get_health")
        assert(type(bp.vehicle.get_fuel)=="function", "missing catalog function: bp.vehicle.get_fuel")
        assert(type(bp.vehicle.get_speed)=="function", "missing catalog function: bp.vehicle.get_speed")
        assert(type(bp.vehicle.get_speed_kmh)=="function", "missing catalog function: bp.vehicle.get_speed_kmh")
        assert(type(bp.inventory.get_items)=="function", "missing catalog function: bp.inventory.get_items")
        assert(type(bp.inventory.get_count)=="function", "missing catalog function: bp.inventory.get_count")
        assert(type(bp.inventory.add_item)=="function", "missing catalog function: bp.inventory.add_item")
        assert(type(bp.inventory.remove_item)=="function", "missing catalog function: bp.inventory.remove_item")
        assert(type(bp.inventory.get_weight)=="function", "missing catalog function: bp.inventory.get_weight")
        assert(type(bp.inventory.get_max_weight)=="function", "missing catalog function: bp.inventory.get_max_weight")
        assert(type(bp.time.get_date_and_time)=="function", "missing catalog function: bp.time.get_date_and_time")
        assert(type(bp.time.set_time)=="function", "missing catalog function: bp.time.set_time")
        assert(type(bp.time.add_hours)=="function", "missing catalog function: bp.time.add_hours")
        assert(type(bp.time.set_date)=="function", "missing catalog function: bp.time.set_date")
        assert(type(bp.map.set_target)=="function", "missing catalog function: bp.map.set_target")
        assert(type(bp.map.clear_target)=="function", "missing catalog function: bp.map.clear_target")
        assert(type(bp.map.get_route)=="function", "missing catalog function: bp.map.get_route")
        assert(type(bp.map.add_marker)=="function", "missing catalog function: bp.map.add_marker")
        assert(type(bp.map.remove_marker)=="function", "missing catalog function: bp.map.remove_marker")
        assert(type(bp.dialog.show)=="function", "missing catalog function: bp.dialog.show")
        assert(type(bp.dialog.is_active)=="function", "missing catalog function: bp.dialog.is_active")
        assert(type(bp.dialog.select_choice)=="function", "missing catalog function: bp.dialog.select_choice")
        assert(type(bp.dialog.close)=="function", "missing catalog function: bp.dialog.close")
        assert(type(bp.journal.get_entries)=="function", "missing catalog function: bp.journal.get_entries")
        assert(type(bp.missions.get_list)=="function", "missing catalog function: bp.missions.get_list")
        assert(type(bp.missions.get_active)=="function", "missing catalog function: bp.missions.get_active")
        assert(type(bp.side.get_name)=="function", "missing catalog function: bp.side.get_name")
        assert(type(bp.side.get_rank)=="function", "missing catalog function: bp.side.get_rank")
        assert(type(bp.npc.spawn_actor)=="function", "missing catalog function: bp.npc.spawn_actor")
        assert(type(bp.npc.remove_actor)=="function", "missing catalog function: bp.npc.remove_actor")
        assert(type(bp.npc.move_to)=="function", "missing catalog function: bp.npc.move_to")
        assert(type(bp.texture.get_list)=="function", "missing catalog function: bp.texture.get_list")
        assert(type(bp.texture.find_by_name)=="function", "missing catalog function: bp.texture.find_by_name")
        assert(type(bp.sid.get_name)=="function", "missing catalog function: bp.sid.get_name")
        assert(type(bp.sid.get_model)=="function", "missing catalog function: bp.sid.get_model")
    )lua","=public_catalog")!=0){printf("FAIL: API catalog\n");++fails;}
    host.stop();
    for (auto& kv : g_reports) for (int v : kv.second) if (!v) { printf("FAIL: '%s'\n", kv.first.c_str()); ++fails; }
    const char* req[] = {"api.game_signatures_valid","api.vital_signatures_valid","api.free_function","api.overload_ii",
        "api.overload_error_lists_variants","api.float_param","api.thiscall_method","api.unknown_name_nil","api.data_address",
        "api.raw_address","api.vital_uchar_return","api.vital_float_return","api.missing_symbol_error","api.player_helper_nil_ptr"};
    for (auto n : req) if (!g_reports.count(n)) { printf("FAIL: '%s' не выполнялась\n", n); ++fails; }
    if (g_last_exp_id != 3 || g_last_exp != 2.5f) { printf("FAIL: hpAddExperience получил (%d, %f)\n", g_last_exp_id, g_last_exp); ++fails; }
    printf(fails ? "API TESTS: %d FAILED\n--- журнал ---\n%s\n" : "API TESTS: all passed\n", fails, test_debug_output().c_str());
    return fails != 0;
}
