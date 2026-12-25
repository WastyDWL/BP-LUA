#include "native_call.h"
#include "fault_scope.h"
#include <array>
#include <cstdio>
#include <utility>
#if defined(_MSC_VER)
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#endif

#if defined(_MSC_VER)
  #define BP_CDECL    __cdecl
  #define BP_STDCALL  __stdcall
  #define BP_FASTCALL __fastcall
#else
  #define BP_CDECL    __attribute__((cdecl))
  #define BP_STDCALL  __attribute__((stdcall))
  #define BP_FASTCALL __attribute__((fastcall))
#endif

namespace bp {

bool parse_conv(const std::string& s, Conv& out) {
    if (s == "cdecl"    || s == "c") { out = Conv::Cdecl;    return true; }
    if (s == "stdcall"  || s == "s") { out = Conv::Stdcall;  return true; }
    if (s == "thiscall" || s == "t") { out = Conv::Thiscall; return true; }
    if (s == "fastcall" || s == "f") { out = Conv::Fastcall; return true; }
    return false;
}

int param_words(char c) { return (c == 'd' || c == 'q') ? 2 : 1; }

// Что fastcall кладёт в ECX/EDX (целые и указатели; float/double идут через стек)
static bool reg_eligible(char c) {
    return c == 'i' || c == 'u' || c == 'h' || c == 'c' || c == 'b' || c == 'p' || c == 's';
}

bool parse_sig(const std::string& s, NativeSig& out, std::string& err) {
    out.params.clear();
    out.ret = Ret::Void;
    size_t gt = s.find('>');
    std::string ps = s.substr(0, gt);
    std::string rs = (gt == std::string::npos) ? std::string() : s.substr(gt + 1);
    for (char c : ps) {
        if (c == ' ') continue;
        switch (c) {
            case 'i': case 'u': case 'h': case 'c': case 'b':
            case 'f': case 'd': case 'q': case 'p': case 's':
                out.params.push_back(c);
                break;
            default:
                err = std::string("неизвестный код параметра '") + c + "'";
                return false;
        }
    }
    if (rs.size() > 1) { err = "в результате должен быть один символ"; return false; }
    if (!rs.empty()) {
        switch (rs[0]) {
            case 'v': out.ret = Ret::Void; break;
            case 'i': out.ret = Ret::I32;  break;
            case 'u': out.ret = Ret::U32;  break;
            case 'f': out.ret = Ret::F32;  break;
            case 'd': out.ret = Ret::F64;  break;
            case 'q': out.ret = Ret::I64;  break;
            case 'p': out.ret = Ret::Ptr;  break;
            case 'b': out.ret = Ret::Bool; break;
            case 'B': out.ret = Ret::U8;   break;
            case 'c': out.ret = Ret::I8;   break;
            case 'h': out.ret = Ret::I16;  break;
            case 'H': out.ret = Ret::U16;  break;
            default:
                err = std::string("неизвестный код результата '") + rs[0] + "'";
                return false;
        }
    }
    int w = 0;
    for (char c : out.params) w += param_words(c);
    if (w > kMaxWords) { err = "слишком много аргументов"; return false; }
    return true;
}

// ---------------- диспетчер: фиксированное число слов 0..kMaxWords ----------------
template<size_t> using W = uint32_t;

struct PCdecl   { template<class R, class... A> using F = R (BP_CDECL*)(A...);    static constexpr bool Reg = false; };
struct PStdcall { template<class R, class... A> using F = R (BP_STDCALL*)(A...);  static constexpr bool Reg = false; };
struct PFast    { template<class R, class... A> using F = R (BP_FASTCALL*)(A...); static constexpr bool Reg = true;  };

template<class R, class P, size_t... I>
static R call_n(void* fn, uint32_t ecx, uint32_t edx, const uint32_t* s, std::index_sequence<I...>) {
    if constexpr (P::Reg) {
        using Fn = typename P::template F<R, uint32_t, uint32_t, W<I>...>;
        return reinterpret_cast<Fn>(fn)(ecx, edx, s[I]...);
    } else {
        using Fn = typename P::template F<R, W<I>...>;
        return reinterpret_cast<Fn>(fn)(s[I]...);
    }
}

template<class R, class P, size_t N>
static R entry(void* fn, uint32_t ecx, uint32_t edx, const uint32_t* s) {
    return call_n<R, P>(fn, ecx, edx, s, std::make_index_sequence<N>{});
}

template<class R, class P, size_t... N>
static auto make_table(std::index_sequence<N...>) {
    using E = R (*)(void*, uint32_t, uint32_t, const uint32_t*);
    return std::array<E, sizeof...(N)>{ &entry<R, P, N>... };
}

template<class R, class P>
static R dispatch(void* fn, uint32_t ecx, uint32_t edx, const uint32_t* s, int n) {
    static const auto table = make_table<R, P>(std::make_index_sequence<kMaxWords + 1>{});
    return table[n](fn, ecx, edx, s);
}

template<class R>
static R by_conv(Conv c, void* fn, uint32_t ecx, uint32_t edx, const uint32_t* s, int n) {
    switch (c) {
        case Conv::Cdecl:   return dispatch<R, PCdecl>(fn, ecx, edx, s, n);
        case Conv::Stdcall: return dispatch<R, PStdcall>(fn, ecx, edx, s, n);
        default:            return dispatch<R, PFast>(fn, ecx, edx, s, n);   // thiscall и fastcall
    }
}

// Вызов под SEH: если игра упадёт внутри (удалённый NPC, плохой указатель), вызов вернёт ошибку в Lua,
// а не уронит процесс. Ловятся нарушение доступа, деление на ноль, недопустимая инструкция; C++-исключения игры
// и прочее идут дальше, как обычно.
static void do_invoke(const NativeSig& sig, void* fn, uint32_t ecx, uint32_t edx, const uint32_t* s, int n, NativeResult& out) {
    switch (sig.ret) {
        case Ret::F32: out.f32 = by_conv<float>(sig.conv, fn, ecx, edx, s, n); break;
        case Ret::F64: out.f64 = by_conv<double>(sig.conv, fn, ecx, edx, s, n); break;
        case Ret::I64: out.u64 = by_conv<uint64_t>(sig.conv, fn, ecx, edx, s, n); break;
        default:       out.u32 = by_conv<uint32_t>(sig.conv, fn, ecx, edx, s, n); break;
    }
}
#if defined(_MSC_VER)
static int crash_filter(EXCEPTION_POINTERS* ep, uint32_t& code, uintptr_t& where, uintptr_t& what) {
    code = ep->ExceptionRecord->ExceptionCode;
    where = (uintptr_t)ep->ExceptionRecord->ExceptionAddress;
    what = ep->ExceptionRecord->NumberParameters >= 2 ? (uintptr_t)ep->ExceptionRecord->ExceptionInformation[1] : 0;
    switch (code) {
        case EXCEPTION_ACCESS_VIOLATION: case EXCEPTION_INT_DIVIDE_BY_ZERO: case EXCEPTION_ILLEGAL_INSTRUCTION:
        case EXCEPTION_PRIV_INSTRUCTION: case EXCEPTION_ARRAY_BOUNDS_EXCEEDED: case EXCEPTION_DATATYPE_MISALIGNMENT:
            return EXCEPTION_EXECUTE_HANDLER;
    }
    return EXCEPTION_CONTINUE_SEARCH;
}
#endif
static bool guarded_call(const NativeSig& sig, void* fn, uint32_t ecx, uint32_t edx, const uint32_t* s, int n,
                         NativeResult& out, uint32_t& code, uintptr_t& where, uintptr_t& what) {
#if defined(_MSC_VER)
    unsigned short cw = 0;
    __asm fnstcw cw
    __try { do_invoke(sig, fn, ecx, edx, s, n, out); return true; }
    __except (crash_filter(GetExceptionInformation(), code, where, what)) {
        __asm fninit                 // функция могла оставить значения в стеке x87
        __asm fldcw cw               // вернуть режим точности, который выставила игра
        return false;
    }
#else
    do_invoke(sig, fn, ecx, edx, s, n, out);
    return true;
#endif
}

bool native_invoke(void* fn, const NativeSig& sig, const uint32_t* words, int nwords,
                   NativeResult& out, std::string& err) {
    if (!fn) { err = "нулевой адрес функции"; return false; }
    if(nwords<0 || (nwords && !words)){err="неверный буфер аргументов";return false;}
    if (sig.conv == Conv::Thiscall && sig.params.empty()) { err = "thiscall: нужен параметр this"; return false; }

    // Раскладка слов по регистрам и стеку
    uint32_t ecx = 0, edx = 0;
    uint32_t stack[kMaxWords + 2];
    int ns = 0, wi = 0, regs = 0;
    for (char c : sig.params) {
        int w = param_words(c);
        if (wi + w > nwords) { err = "не хватает слов аргументов"; return false; }
        if (sig.conv == Conv::Thiscall && wi == 0) {
            if (!reg_eligible(c)) { err = "thiscall: первым параметром должен быть this (p)"; return false; }
            ecx = words[wi++];
            continue;
        }
        if (sig.conv == Conv::Fastcall && reg_eligible(c) && regs < 2) {
            (regs == 0 ? ecx : edx) = words[wi++];
            ++regs;
            continue;
        }
        if (ns + w > kMaxWords) { err = "слишком много аргументов"; return false; }
        for (int k = 0; k < w; ++k) stack[ns++] = words[wi++];
    }

    if(wi!=nwords){err="лишние слова аргументов";return false;}
    uint32_t code = 0;
    uintptr_t where = 0, what = 0;
    fault_scope::NativeCall protected_call;
    if (!guarded_call(sig, fn, ecx, edx, stack, ns, out, code, where, what)) {
        char buf[400];
        if (code == 0xC0000005u)
            snprintf(buf, sizeof(buf), "функция игры %p упала: нарушение доступа по адресу %p (в %p) — "
                     "скорее всего, объект уже удалён", fn, (void*)what, (void*)where);
        else
            snprintf(buf, sizeof(buf), "функция игры %p упала: исключение 0x%08X в %p", fn, code, (void*)where);
        err = buf;
        return false;
    }
    return true;
}

} // namespace bp
