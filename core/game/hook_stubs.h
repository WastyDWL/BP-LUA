#pragma once
// «Прозрачные» хуки на ассемблере для функций с неизвестной точной сигнатурой.
//
// BP_NOTIFY_HOOK(NAME, NOTIFY, ORIG)
//   Сохраняет все регистры и флаги, вызывает void NOTIFY(void), восстанавливает регистры и прыгает в оригинал
//   (*ORIG). Аргументы на стеке, ECX/EDX и адрес возврата остаются нетронутыми, поэтому соглашение вызова и
//   число аргументов оригинала знать не нужно.
//
// BP_INTERCEPT_HOOK(NAME, INTERCEPT, ORIG)   (для cdecl-функции с одним аргументом-указателем)
//   Вызывает int INTERCEPT(const char* arg1). Если вернулось не 0 — сразу возвращает 1 (cdecl, вызывающий
//   сам уберёт аргумент); иначе передаёт управление оригиналу (*ORIG) с нетронутыми аргументами.
//
// NOTIFY / INTERCEPT / ORIG должны быть extern "C" (ORIG — переменная void*).
#include <string>

#if defined(_MSC_VER)

#define BP_NOTIFY_HOOK(NAME, NOTIFY, ORIG)                  \
    extern "C" __declspec(naked) void NAME() {              \
        __asm { pushad }                                    \
        __asm { pushfd }                                    \
        __asm { call NOTIFY }                               \
        __asm { popfd }                                     \
        __asm { popad }                                     \
        __asm { jmp dword ptr [ORIG] }                      \
    }

#define BP_INTERCEPT_HOOK(NAME, INTERCEPT, ORIG)            \
    extern "C" __declspec(naked) void NAME() {              \
        __asm { push dword ptr [esp + 4] }                  \
        __asm { call INTERCEPT }                            \
        __asm { add esp, 4 }                                \
        __asm { test eax, eax }                             \
        __asm { jz passthrough }                            \
        __asm { mov eax, 1 }                                \
        __asm { ret }                                       \
        __asm { passthrough: jmp dword ptr [ORIG] }         \
    }

#else  // GCC / MinGW (32-бит)

#define BP_STR2(x) #x
#define BP_STR(x) BP_STR2(x)
#define BP_UL BP_STR(__USER_LABEL_PREFIX__)    // "_" на MinGW-x86, "" на ELF

#define BP_NOTIFY_HOOK(NAME, NOTIFY, ORIG)                                      \
    extern "C" __attribute__((naked, used)) void NAME() {                       \
        __asm__ volatile(                                                       \
            "pushal\n\t"                                                        \
            "pushfl\n\t"                                                        \
            "call " BP_UL #NOTIFY "\n\t"                                        \
            "popfl\n\t"                                                         \
            "popal\n\t"                                                         \
            "jmp *" BP_UL #ORIG "\n\t");                                        \
    }

#define BP_INTERCEPT_HOOK(NAME, INTERCEPT, ORIG)                                \
    extern "C" __attribute__((naked, used)) void NAME() {                       \
        __asm__ volatile(                                                       \
            "pushl 4(%esp)\n\t"                                                 \
            "call " BP_UL #INTERCEPT "\n\t"                                     \
            "addl $4, %esp\n\t"                                                 \
            "testl %eax, %eax\n\t"                                              \
            "jz 1f\n\t"                                                         \
            "movl $1, %eax\n\t"                                                 \
            "ret\n\t"                                                           \
            "1: jmp *" BP_UL #ORIG "\n\t");                                     \
    }

#endif
