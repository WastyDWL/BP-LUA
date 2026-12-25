// Тесты хоста Lua на 32-битном Linux: загрузка модов, native, mem, события, консоль, перезагрузка, изоляция ошибок.
#include "../core/host/lua_host.h"
#include "../core/host/config.h"
#include "../core/host/log.h"
#include "../core/host/platform.h"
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
static std::vector<std::string> g_con;
extern "C" {
void CC(cdecl) t_report(const char* name, int ok) { g_reports[name].push_back(ok); }
int  CC(cdecl) t_add3(int a, int b, int c) { return a + b * 10 + c * 100; }
float CC(cdecl) t_fmul(float a, float b) { return a * b; }
double CC(cdecl) t_dmix(double a, int b, double c) { return a * b + c; }
int  CC(cdecl) t_strlen(const char* s) { return s ? (int)strlen(s) : -1; }
long long CC(cdecl) t_q(long long a, int b) { return a * 3 + b; }
bool CC(cdecl) t_isbig(int x) { return x > 50; }
void* CC(cdecl) t_retptr(int x) { return (void*)(uintptr_t)x; }
void CC(cdecl) t_fill(int* o, int n) { for (int i = 0; i < n; ++i) o[i] = i + 1; }
struct Obj { int v; };
int  BP_TEST_THIS t_this(Obj* s BP_TEST_EDX, int a, int b) { return s->v * 1000 + a * 10 + b; }
}
static void con_print(const char* s) { g_con.push_back(s); }
static int  con_exec(const char* s) { g_con.push_back(std::string("exec:") + s); return 1; }

static int fails = 0;
#define CHECK(c, msg) do { if (!(c)) { printf("FAIL: %s  (%s:%d)\n", msg, __FILE__, __LINE__); ++fails; } } while (0)
static bool ok(const char* n, size_t min_count = 1) {
    auto it = g_reports.find(n);
    if (it == g_reports.end() || it->second.size() < min_count) return false;
    for (int v : it->second) if (!v) return false;
    return true;
}
static void expect(const char* n, size_t min_count = 1) {
    if (!ok(n, min_count)) {
        auto it = g_reports.find(n);
        printf("FAIL: проверка '%s' %s\n", n, it == g_reports.end() ? "не выполнялась" : "провалена или выполнена реже ожидаемого");
        ++fails;
    }
}

int main(int argc, char** argv) {
    const char* root = argc > 1 ? argv[1] : "tests/fixture";
    bp::log_init(nullptr);
    test_register_module("test", (void*)0x1);
    #define REG(f) test_register_proc("test", #f, (uintptr_t)&f)
    REG(t_report); REG(t_add3); REG(t_fmul); REG(t_dmix); REG(t_strlen); REG(t_q); REG(t_isbig); REG(t_retptr); REG(t_fill); REG(t_this);

    bp::Config cfg; cfg.reload_vk = 0x79;
    bp::Providers prov; prov.console_print = con_print; prov.console_exec = con_exec; prov.player_ptr = []() -> uintptr_t { return 0; };
    auto& host = bp::LuaHost::get();
    CHECK(host.start(root, cfg, prov), "host.start");
    CHECK(host.running(), "running");

    // загрузка: t_core, t_include загрузились, t_errors упал, t_flaky загрузился
    int loaded = 0, failed = 0;
    for (auto& m : host.mods()) (m.loaded ? loaded : failed)++;
    CHECK(loaded == 3 && failed == 1, "моды: 3 загружены, 1 с ошибкой");
    expect("event.init"); expect("mod.include");
    CHECK(test_debug_output().find("ошибка при загрузке") != std::string::npos, "ошибка загрузки мода записана в лог");

    // кадры
    for (int i = 0; i < 3; ++i) host.frame();
    expect("event.frame_x3"); expect("event.frame_dt_number", 3);
    CHECK(test_debug_output().find("отключён после 5") == std::string::npos, "flaky ещё не отключён после 3 кадров");
    for (int i = 0; i < 3; ++i) host.frame();
    CHECK(test_debug_output().find("отключён после 5") != std::string::npos, "flaky отключён после 5 ошибок");
    CHECK(host.frame_count() == 6, "frame_count");

    // ввод
    test_set_key(0x41, true);  host.frame();
    expect("input.pressed");
    test_set_key(0x41, false); host.frame();
    expect("input.released");

    // события без аргументов
    host.fire_event("launch");
    expect("event.launch");

    // консоль
    CHECK(host.console("testcmd a b \"c d\""), "console: известная команда обработана");
    expect("console.args");
    CHECK(host.console("  TESTCMD   a b \"c d\"  "), "console: регистр и пробелы");
    CHECK(!host.console("nosuchcmd"), "console: неизвестная не обработана");
    CHECK(!host.console("declined"), "console: обработчик вернул false -> не обработана");
    CHECK(host.console("boom"), "console: ошибка в обработчике не пробрасывается, команда считается обработанной");
    CHECK(!host.console(""), "console: пустая строка");
    CHECK(host.console("BPLUA host_test_value = 42"), "BPLUA <код>");
    CHECK(host.run_string("assert(host_test_value == 42)", "=t") == 0, "BPLUA выполнил код в глобальном окружении");
    CHECK(host.run_string("this is not lua", "=bad") != 0, "синтаксическая ошибка возвращает код");
    CHECK(host.console("BPLUA_LIST"), "BPLUA_LIST");
    bool saw_list = false, saw_hello = false;
    for (auto& s : g_con) { if (s.find("testcmd") != std::string::npos || s.find("TESTCMD") != std::string::npos) saw_list = true; if (s.find("hello console") != std::string::npos) saw_hello = true; }
    CHECK(saw_list, "BPLUA_LIST показывает команды"); CHECK(saw_hello, "console.print дошёл до провайдера");

    // перезагрузка: shutdown, новые состояния, моды снова загружены
    host.request_reload(); host.frame();
    expect("event.shutdown");
    expect("event.init", 2);
    CHECK(host.run_string("assert(host_test_value == nil)", "=t") == 0, "после перезагрузки глобалы чистые");
    CHECK(host.console("testcmd a b \"c d\""), "после перезагрузки команды зарегистрированы заново");

    // горячая клавиша F10
    test_set_key(0x79, true); host.frame(); test_set_key(0x79, false); host.frame(); host.frame();
    expect("event.init", 3);

    host.stop();
    CHECK(!host.running(), "stopped");
    // Любая проверка из Lua со значением 0 = провал; все обязательные проверки должны быть выполнены
    for (auto& kv : g_reports) for (int v : kv.second) if (!v) { printf("FAIL: Lua-проверка '%s' провалена\n", kv.first.c_str()); ++fails; }
    const char* required[] = {
        "console.bad_name",
        "env.MOD",
        "env.isolated_globals",
        "lib.os_execute_removed",
        "lib.package_cpath_disabled",
        "mem.bad_read_errors",
        "mem.bad_type_errors",
        "mem.copy",
        "mem.double_free_errors",
        "mem.f32_array",
        "mem.fill",
        "mem.i16_neg",
        "mem.ptr_null_nil",
        "mem.scan",
        "mem.scan_all",
        "mem.string",
        "mem.u32",
        "module.base_missing",
        "module.proc_found",
        "native.bool_ret",
        "native.cdecl_int",
        "native.cdecl_shortcut",
        "native.double",
        "native.err_argcount",
        "native.err_badsig",
        "native.err_badtype",
        "native.err_nilfn",
        "native.float",
        "native.int64",
        "native.out_buffer",
        "native.ptr_ret_nil",
        "native.string",
        "native.thiscall",
        "player.ptr_nil" };
    for (const char* n : required) expect(n);
    { size_t t = 0; for (auto& kv : g_reports) t += kv.second.size(); printf("проверок из Lua выполнено: %u, различных: %u\n", (unsigned)t, (unsigned)g_reports.size()); }
    printf(fails ? "HOST TESTS: %d FAILED\n" : "HOST TESTS: all passed\n", fails);
    if (fails) printf("--- журнал ---\n%s\n", test_debug_output().c_str());
    return fails != 0;
}
