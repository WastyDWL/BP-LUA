// Защита разбора пакетов клиента от недопустимого номера сущности (краш P-06).
//
// vital.dll, функция RVA 0x3B6A0 (без экспорта; зовёт clNewFrame сразу после msgClSend(2, 0, 0)): netReceive ->
// по записям пакета: номер = netReadShort (RVA 0x3B855). Для номера >= 0 (ветка RVA 0x3B94C) читаются 3 бита флагов,
// затем создание (cl_ent[номер] == 0: EN_New, readmsg(1)), обновление (флаг 4: readmsg(2), RVA 0x3BB72) или
// удаление (флаг 2). Проверки номера < 4096 нет: cl_ent[18100] читает память за массивом, не нуль -> readmsg у
// мусора -> падение (crash.txt 15.10: EBX = 0x46B4, ESI = 0x02020001, EIP = vital+0x3BB72). Записи идут подряд без
// длины, поэтому неверный номер значит, что предыдущая запись прочитана не тем числом бит (или пакет испорчен):
// продолжать разбор нельзя.
//
// Перехват: на RVA 0x3B94C (push 3; lea eax, [esp+0x13] — 6 байт) переход на заглушку. Номер < 4096 — запомнить
// его и выполнить затёртые команды; иначе — записать в журнал (номер, предыдущая запись и её тип) и бросить остаток
// пакета: переход на RVA 0x3BCAC (следующий netReceive). Регистры и флаги сохраняются.
#include "clguard.h"
#include "log.h"
#include "lua.h"
#include "lauxlib.h"
#include <windows.h>
#include <cstdint>
#include <cstring>

namespace bp::clguard {
namespace {

constexpr uint32_t kSite = 0x3B94C;      // ветка номера >= 0
constexpr uint32_t kBail = 0x3BCAC;      // следующий пакет (netReceive)
constexpr uint8_t kSiteBytes[6] = { 0x6A, 0x03, 0x8D, 0x44, 0x24, 0x13 };     // push 3; lea eax, [esp+0x13]
constexpr uint8_t kReadBytes[8] = { 0xE8, 0x96, 0x36, 0x00, 0x00, 0x0F, 0xBF, 0xD8 };   // RVA 0x3B855: call netReadShort; movsx ebx, ax
constexpr uint32_t kRead = 0x3B855;
constexpr int kMaxEnt = 4096;

bool g_installed = false;
uintptr_t g_resume = 0, g_bail = 0;
uintptr_t* g_cl_ent = nullptr;
// последняя принятая запись пакета (номер >= 0, < 4096) — подозреваемая, если следующий номер испорчен
volatile int32_t g_last_pid = -1;
volatile uint32_t g_records = 0;

struct Bad { int pid, prev, machine; uint32_t prev_type; uint8_t prev_flags; };
uint32_t g_bad = 0;
Bad g_last_bad = {};

uint32_t fourcc_of(int pid) {
    if (!g_cl_ent || pid < 0 || pid >= kMaxEnt) return 0;
    uintptr_t e = g_cl_ent[pid];
    if (!e) return 0;
    __try { return *(uint32_t*)(e + 8); } __except (EXCEPTION_EXECUTE_HANDLER) { return 0xFFFFFFFF; }
}

void fourcc_str(uint32_t t, char out[5]) {
    for (int i = 0; i < 4; ++i) { char c = (char)(t >> (8 * (3 - i))); out[i] = (c >= 32 && c < 127) ? c : '?'; }
    out[4] = 0;
}

// стек функции разбора на месте перехвата: пакет [esp+0x20] (t_netpacket), флаги прошлой записи [esp+0xF]
extern "C" void __cdecl clguard_bad(int pid, int machine, uint8_t* frame) {
    Bad b;
    b.pid = pid;
    b.machine = machine;
    b.prev = g_last_pid;
    b.prev_type = fourcc_of(b.prev);
    b.prev_flags = frame[0xF];
    g_last_bad = b;
    ++g_bad;
    if (g_bad <= 20 || g_bad % 100 == 0) {
        const uint32_t* bit = (const uint32_t*)(frame + 0x20 + 0x408);    // t_netpacket: чтение +0x408, запись +0x414
        char t[5];
        fourcc_str(b.prev_type, t);
        bp::logf("clguard: номер сущности %d (0x%X) в пакете машины %d — остаток пакета отброшен (раз %u). "
                 "Предыдущая запись: номер %d, тип '%s', флаги %u; позиция чтения %08X %08X %08X, записи %08X %08X %08X",
                 pid, (unsigned)(pid & 0xFFFF), machine, g_bad, b.prev, t, b.prev_flags,
                 bit[0], bit[1], bit[2], bit[3], bit[4], bit[5]);
    }
    g_last_pid = -1;
}

extern "C" __declspec(naked) void clguard_stub() {
    __asm {
        cmp ebx, 0x1000
        jae bad
        mov g_last_pid, ebx
        inc g_records
        push 3                          // затёртые команды
        lea eax, [esp + 0x13]
        jmp dword ptr [g_resume]
    bad:
        pushfd
        pushad
        lea eax, [esp + 0x24]           // esp функции до pushfd/pushad
        push eax
        push edi                        // номер машины (отправителя)
        push ebx
        call clguard_bad
        add esp, 12
        popad
        popfd
        jmp dword ptr [g_bail]
    }
}

bool same(uintptr_t at, const uint8_t* want, size_t n) {
    __try { return std::memcmp((const void*)at, want, n) == 0; } __except (EXCEPTION_EXECUTE_HANDLER) { return false; }
}

int l_stats(lua_State* L) {
    lua_newtable(L);
    lua_pushboolean(L, g_installed); lua_setfield(L, -2, "installed");
    lua_pushinteger(L, (lua_Integer)g_records); lua_setfield(L, -2, "records");
    lua_pushinteger(L, (lua_Integer)g_bad); lua_setfield(L, -2, "bad");
    if (g_bad) {
        char t[5];
        fourcc_str(g_last_bad.prev_type, t);
        lua_newtable(L);
        lua_pushinteger(L, g_last_bad.pid); lua_setfield(L, -2, "pid");
        lua_pushinteger(L, g_last_bad.machine); lua_setfield(L, -2, "machine");
        lua_pushinteger(L, g_last_bad.prev); lua_setfield(L, -2, "prev");
        lua_pushstring(L, t); lua_setfield(L, -2, "prev_type");
        lua_pushinteger(L, g_last_bad.prev_flags); lua_setfield(L, -2, "prev_flags");
        lua_setfield(L, -2, "last");
    }
    return 1;
}

} // namespace

void install() {
    if (g_installed) return;
    HMODULE vital = GetModuleHandleA("vital.dll");
    if (!vital) return;
    uintptr_t base = (uintptr_t)vital;
    g_cl_ent = (uintptr_t*)GetProcAddress(vital, "?cl_ent@@3PAPAVt_entity@@A");
    uintptr_t site = base + kSite;
    if (!same(site, kSiteBytes, sizeof kSiteBytes) || !same(base + kRead, kReadBytes, sizeof kReadBytes)) {
        bp::logf("clguard: байты vital.dll+0x%X не совпали (другая сборка?) — защита номеров НЕ поставлена", kSite);
        return;
    }
    g_resume = site + sizeof kSiteBytes;
    g_bail = base + kBail;
    uint8_t patch[6];
    patch[0] = 0xE9;
    int32_t rel = (int32_t)((uintptr_t)&clguard_stub - (site + 5));
    std::memcpy(patch + 1, &rel, 4);
    patch[5] = 0x90;
    DWORD old;
    if (!VirtualProtect((void*)site, sizeof patch, PAGE_EXECUTE_READWRITE, &old)) {
        bp::logf("clguard: VirtualProtect не удался — защита номеров НЕ поставлена");
        return;
    }
    std::memcpy((void*)site, patch, sizeof patch);
    VirtualProtect((void*)site, sizeof patch, old, &old);
    FlushInstructionCache(GetCurrentProcess(), (void*)site, sizeof patch);
    g_installed = true;
    bp::logf("clguard: разбор пакетов клиента (vital.dll+0x%X, база %p) — номер сущности >= %d отбрасывает остаток пакета",
             kSite, (void*)vital, kMaxEnt);
}

void open_lua(lua_State* L) {
    lua_newtable(L);
    lua_pushcfunction(L, l_stats); lua_setfield(L, -2, "stats");
    lua_setglobal(L, "clguard");
}

} // namespace bp::clguard
