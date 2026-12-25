// Проверка naked-заглушек: аргументы, регистры ECX/EDX, возвращаемое значение и перехват команды.
#include "../core/game/hook_stubs.h"
#include <cstdio>
#include <cstring>
#define CC(x) __attribute__((x))

static int fails = 0;
#define CHECK(c) do { if (!(c)) { printf("FAIL line %d: %s\n", __LINE__, #c); ++fails; } } while (0)

extern "C" {
int   g_notify = 0;
void* g_orig_cdecl = nullptr;
void* g_orig_fast = nullptr;
void* g_orig_con = nullptr;
int   g_con_calls = 0;

void notify_hook() { ++g_notify; volatile double d = 1.5; d *= 3; (void)d; }   // портит регистры и FPU, как обычный C++
int  intercept_hook(const char* s) { ++g_con_calls; return s && strcmp(s, "mine") == 0; }

int CC(cdecl) orig_cdecl(int a, int b, int c, int d) { return a * 1000 + b * 100 + c * 10 + d; }
int CC(fastcall) orig_fast(int a, int b, int c) { return a * 100 + b * 10 + c; }
int CC(cdecl) orig_con(const char* s) { return s && strcmp(s, "builtin") == 0 ? 7 : 0; }
}

BP_NOTIFY_HOOK(stub_cdecl, notify_hook, g_orig_cdecl)
BP_NOTIFY_HOOK(stub_fast, notify_hook, g_orig_fast)
BP_INTERCEPT_HOOK(stub_con, intercept_hook, g_orig_con)

int main() {
    g_orig_cdecl = (void*)orig_cdecl; g_orig_fast = (void*)orig_fast; g_orig_con = (void*)orig_con;

    int (CC(cdecl) *f1)(int, int, int, int) = (int (CC(cdecl)*)(int, int, int, int))stub_cdecl;
    CHECK(f1(1, 2, 3, 4) == 1234);
    CHECK(g_notify == 1);

    int (CC(fastcall) *f2)(int, int, int) = (int (CC(fastcall)*)(int, int, int))stub_fast;   // a, b в ECX/EDX, c на стеке
    CHECK(f2(4, 5, 6) == 456);
    CHECK(g_notify == 2);
    for (int i = 0; i < 100; ++i) CHECK(f2(i % 9, 1, 2) == (i % 9) * 100 + 12);

    int (CC(cdecl) *f3)(const char*) = (int (CC(cdecl)*)(const char*))stub_con;
    CHECK(f3("mine") == 1);          // перехвачено: оригинал не вызывался
    CHECK(f3("builtin") == 7);       // не перехвачено: передано оригиналу
    CHECK(f3("other") == 0);
    CHECK(g_con_calls == 3);

    printf(fails ? "HOOKSTUB TESTS: %d FAILED\n" : "HOOKSTUB TESTS: all passed\n", fails);
    return fails != 0;
}
