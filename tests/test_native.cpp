// Проверка native_invoke на 32-битном Linux (GCC): cdecl/stdcall/thiscall/fastcall, int/float/double/int64.
#include "../core/host/native_call.h"
#include <cstdio>
#include <cstring>
#include <cmath>
using namespace bp;
#if defined(_MSC_VER)
#define CC(x) __##x
#define BP_TEST_THIS __fastcall
#define BP_TEST_EDX , void*
#else
#define CC(x) __attribute__((x))
#define BP_TEST_THIS __attribute__((thiscall))
#define BP_TEST_EDX
#endif
extern "C" {
int    CC(cdecl)    t_add3(int a, int b, int c)            { return a + b * 10 + c * 100; }
float  CC(cdecl)    t_fmul(float a, float b)               { return a * b; }
double CC(cdecl)    t_dmix(double a, int b, double c)      { return a * b + c; }
long long CC(cdecl) t_q(long long a, int b)                { return a * 3 + b; }
int    CC(stdcall)  t_std(int a, int b)                    { return a - b; }
int    CC(fastcall) t_fast(int a, int b, int c, int d)     { return a + 2 * b + 3 * c + 4 * d; }
int    CC(fastcall) t_fastf(int a, float f, int b)         { return a * 100 + (int)f * 10 + b; }
struct Obj { int v; };
int    BP_TEST_THIS t_this(Obj* self BP_TEST_EDX, int a, int b)        { return self->v * 1000 + a * 10 + b; }
void   CC(cdecl)    t_out(int* o, float f)                 { o[0] = 7; o[1] = (int)(f * 2); }
unsigned char CC(cdecl) t_u8(int x)                        { return (unsigned char)x; }
int    CC(cdecl)    t_many(int a,int b,int c,int d,int e,int f,int g,int h,int i,int j) { return a+b+c+d+e+f+g+h+i+j; }
}
static int fails = 0;
#define CHECK(c) do { if (!(c)) { printf("FAIL line %d: %s\n", __LINE__, #c); ++fails; } } while (0)
static NativeSig S(const char* conv, const char* sig) {
    NativeSig s; std::string e; Conv c; parse_conv(conv, c); s.conv = c; CHECK(parse_sig(sig, s, e)); s.conv = c; return s;
}
static uint32_t fw(float f) { uint32_t u; memcpy(&u, &f, 4); return u; }
static void dw(double d, uint32_t* w) { memcpy(w, &d, 8); }
int main() {
    NativeResult r; std::string err;
    { uint32_t w[] = {1, 2, 3};   CHECK(native_invoke((void*)t_add3, S("cdecl", "iii>i"), w, 3, r, err)); CHECK((int)r.u32 == 321); }
    { uint32_t w[] = {fw(1.5f), fw(4.f)}; CHECK(native_invoke((void*)t_fmul, S("cdecl", "ff>f"), w, 2, r, err)); CHECK(r.f32 == 6.0f); }
    { uint32_t w[5]; dw(2.5, w); w[2] = 4; dw(0.25, w + 3);
      CHECK(native_invoke((void*)t_dmix, S("cdecl", "did>d"), w, 5, r, err)); CHECK(r.f64 == 10.25); }
    { long long a = 5000000000LL; uint32_t w[3]; memcpy(w, &a, 8); w[2] = 9;
      CHECK(native_invoke((void*)t_q, S("cdecl", "qi>q"), w, 3, r, err)); CHECK((long long)r.u64 == 15000000009LL); }
    { uint32_t w[] = {10, 3};     CHECK(native_invoke((void*)t_std, S("stdcall", "ii>i"), w, 2, r, err)); CHECK((int)r.u32 == 7); }
    { uint32_t w[] = {1, 2, 3, 4}; CHECK(native_invoke((void*)t_fast, S("fastcall", "iiii>i"), w, 4, r, err)); CHECK((int)r.u32 == 1+4+9+16); }
    { uint32_t w[] = {5, fw(3.f), 8}; CHECK(native_invoke((void*)t_fastf, S("fastcall", "ifi>i"), w, 3, r, err)); CHECK((int)r.u32 == 538); }
    { Obj o{4}; uint32_t w[] = {(uint32_t)(uintptr_t)&o, 5, 6}; CHECK(native_invoke((void*)t_this, S("thiscall", "pii>i"), w, 3, r, err)); CHECK((int)r.u32 == 4056); }
    { int out[2] = {0, 0}; uint32_t w[] = {(uint32_t)(uintptr_t)out, fw(4.f)}; CHECK(native_invoke((void*)t_out, S("cdecl", "pf>"), w, 2, r, err)); CHECK(out[0] == 7 && out[1] == 8); }
    { uint32_t w[] = {0x1234}; CHECK(native_invoke((void*)t_u8, S("cdecl", "i>B"), w, 1, r, err)); CHECK((r.u32 & 0xFF) == 0x34); }
    { uint32_t w[] = {1,2,3,4,5,6,7,8,9,10}; CHECK(native_invoke((void*)t_many, S("cdecl", "iiiiiiiiii>i"), w, 10, r, err)); CHECK((int)r.u32 == 55); }
    { uint32_t words[]={1,2};CHECK(!native_invoke((void*)t_add3,S("cdecl","i>i"),words,2,r,err));CHECK(!native_invoke((void*)t_add3,S("cdecl","i>i"),nullptr,1,r,err)); }
    // отказы
    { NativeSig s; std::string e; CHECK(!parse_sig("iz>i", s, e)); CHECK(!parse_sig("i>zz", s, e)); }
    { uint32_t w[] = {1}; CHECK(!native_invoke(nullptr, S("cdecl", "i>i"), w, 1, r, err)); }
    { uint32_t w[] = {1}; CHECK(!native_invoke((void*)t_add3, S("cdecl", "iii>i"), w, 1, r, err)); }
    printf(fails ? "NATIVE TESTS: %d FAILED\n" : "NATIVE TESTS: all passed\n", fails);
    return fails != 0;
}
