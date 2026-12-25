#pragma once
// Типизированный вызов нативных функций x86 из Lua: cdecl / stdcall / thiscall / fastcall.
//
// Подпись:  "<параметры>><результат>",  например  "ii>f"  или  "pf>"  (результат по умолчанию v).
//   параметры:  i int32   u uint32   h/c короткие целые (передаются как 32-бит)   b bool
//               f float   d double (2 слова)   q int64 (2 слова)
//               p указатель (целое / nil / строка)   s C-строка (строка Lua)
//   результат:  v void  i int32  u uint32  f float  d double  q int64  p указатель
//               b bool (младший байт)  B uint8  c int8  h int16  H uint16
// Для thiscall первым параметром идёт this (обычно p).
// Число параметров в подписи ДОЛЖНО совпадать с реальным: иначе стек будет испорчен.
#include <cstdint>
#include <string>

namespace bp {

enum class Conv : uint8_t { Cdecl, Stdcall, Thiscall, Fastcall };
enum class Ret  : uint8_t { Void, I32, U32, F32, F64, I64, U8, I8, U16, I16, Ptr, Bool };

struct NativeSig {
    Conv        conv = Conv::Cdecl;
    std::string params;           // коды параметров
    Ret         ret  = Ret::Void;
};

constexpr int kMaxWords = 24;     // максимум 32-битных слов аргументов

bool parse_conv(const std::string& s, Conv& out);              // "cdecl" "stdcall" "thiscall" "fastcall" (и короткие c s t f)
bool parse_sig(const std::string& s, NativeSig& out, std::string& err);
int  param_words(char code);                                   // 1 или 2

struct NativeResult {
    uint32_t u32 = 0;
    uint64_t u64 = 0;
    float    f32 = 0;
    double   f64 = 0;
};

// words: слова параметров по порядку (d и q занимают по 2 слова, младшее первым).
// Возвращает false и пишет причину в err, если вызов невозможен.
bool native_invoke(void* fn, const NativeSig& sig, const uint32_t* words, int nwords,
                   NativeResult& out, std::string& err);

} // namespace bp
