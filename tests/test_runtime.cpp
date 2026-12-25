// Проверка поставляемых модов (runtime/mods и runtime/examples): загружаются, команды отвечают.
#include "../core/host/lua_host.h"
#include "../core/host/config.h"
#include "../core/host/log.h"
#include "test_support.h"
#include <cstdio>
#include <string>
#include <vector>
static std::vector<std::string> con;
static int g_flag = 0;
static void con_print(const char* s) { con.push_back(s); }
#if !defined(_MSC_VER)
static float k_state(int, int) __attribute__((cdecl));
#endif
static float k_state(int a, int) { return (float)a; }
static int fails = 0;
#define CHECK(c, m) do { if (!(c)) { printf("FAIL: %s\n", m); ++fails; } } while (0)
static bool said(const char* sub) { for (auto& s : con) if (s.find(sub) != std::string::npos) return true; return false; }
int main(int argc, char** argv) {
    const char* root = argc > 1 ? argv[1] : "/tmp/bplua_rt";    // копия runtime/ + examples в mods/
    bp::log_init(nullptr);
    test_register_module("game.dll", (void*)2); test_register_module("vital.dll", (void*)3);
    test_register_proc("game.dll", "?bGameNoBlood@@3HA", (uintptr_t)&g_flag);
    test_register_proc("vital.dll", "?kmGetKeyState@@YAMHH@Z", (uintptr_t)&k_state);
    bp::Config cfg; bp::Providers prov; prov.console_print = con_print; prov.player_ptr = []() -> uintptr_t { return 0; };
    auto& host = bp::LuaHost::get();
    CHECK(host.start(root, cfg, prov), "start");
    for (auto& m : host.mods()) { printf("мод %s: %s\n", m.name.c_str(), m.loaded ? "ok" : "ОШИБКА"); CHECK(m.loaded, "мод загружен"); }
    CHECK(host.mods().size() >= 5, "diagnostics + 4 примера");
    host.frame(); host.frame();
    CHECK(host.console("BPDIAG"), "BPDIAG"); CHECK(said("диагностика записана"), "BPDIAG печатает в консоль");
    CHECK(host.console("hello мир"), "HELLO"); CHECK(said("Привет, мир"), "HELLO печатает");
    CHECK(host.console("KEYSTATE 7"), "KEYSTATE"); CHECK(said("kmGetKeyState(7, 0) = 7.0"), "KEYSTATE вызывает нативную функцию (float)");
    CHECK(host.console("ADDMONEY 5"), "ADDMONEY"); CHECK(said("игрок не найден (уровень не загружен?)"), "ADDMONEY сообщает, что игрока ещё нет");
    test_set_key(0x75, true); host.frame(); test_set_key(0x75, false); host.frame();     // F6
    CHECK(g_flag == 1, "F6 переключил флаг"); CHECK(said("bGameNoBlood: 0 -> 1"), "F6 печатает");
    host.stop();
    printf(fails ? "RUNTIME TESTS: %d FAILED\n--- журнал ---\n%s\n" : "RUNTIME TESTS: all passed\n", fails, test_debug_output().c_str());
    return fails != 0;
}
