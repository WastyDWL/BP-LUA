// Родной HUD игры (Xenus.exe): прятать элементы, выключать целиком, перехватывать сообщения.
//
// Разбор Xenus.exe (база 0x59000000, без ASLR, но адреса глобалов берём из операндов):
//   +0x4B740  int __cdecl HUD_SetElements(int mask)  — для каждого бита (0x4, 0x10, 0x40, 0x100, 0x10000,
//             0x200000) создаёт или прячет элемент; текущая маска в [mask_ptr], запрещённые биты в [mask_ptr+4].
//             Игра вызывает её из ~150 мест (смена режимов, диалоги, инвентарь), в игре обычно 0x10150.
//   +0x54D8E  cmp byte ptr [drawflag], bl — пока байт 0, каждый кадр рисуются все части HUD; 1 — не рисуются
//             (консольная команда drawhud1 переключает этот байт).
// verender2.dll: HUD — список объектов (линии 1, меш 2, модель 3, текст 4) с номерами 0..2999, таблица
//   t_hudobj* objs[3000] (адрес из HUD_GetObjectType). Объект: +4 номер (u16), +6 слой, +7 тип, +8/+0xC позиция,
//   у текста +0x44 char*. Цикл рисования (без экспорта) для каждого объекта вызывает obj->vtbl[1]() —
//   туда ставится вставка, пропускающая спрятанные номера: объект живёт, игра его обновляет, но он не рисуется.
// game.dll+0xB3400  logAddMessage(short, char* text, BYTE flags, BYTE) — строка в журнал сообщений на экране.
// Компас и миникарта (Xenus.exe, рисуются каждый кадр напрямую, без объектов HUD):
//   +0x31410  void Compass_Draw()  — компас вверху справа; молчит, если в маске 0x2000 (миникарта) или 0x89
//   +0x47C80  void Minimap_Draw()  — миникарта 255x255: центр (ширина экрана − 134.5, 132); только при 0x2000
//   Бит маски 0x2000 — режим миникарты. Его ставит обработчик сообщения 0x806F (Xenus+0x56608) по состоянию
//   game.dll+0x7F5650 (int 0/1): действие клавиш №0x72 «Mini Map/Net Players» (Tab) переключает это число
//   (game.dll+0x13284), а игра каждый кадр шлёт msgSendOutside(3, 0x806F, состояние, 0).
// Окно инвентаря и вкладок (Xenus.exe):
//   HUD_ShowInventory(int вкладка, int параметр) — экспорт; вкладки 0 инвентарь, 1 модификация, 2 миссии, 3 карта,
//   4 параметры, 5 блокнот, 6/7 обмен с другим владельцем (параметр — его номер: обыск, торговля). Открывает окно:
//   kmDisable(1) (управление игрой выключено), маска HUD |= 0x403|0x100, вкладка — в [tab] (mov [tab], esi).
//   Закрытие — функция без экспорта (Xenus+0x4E3D0, cdecl(int 0)): [tab] = -1, kmEnable(1). Вызывают её клавиша
//   окна, смерть, диалоги. Все пути открытия (клавиша, сообщение msgShowInventory из game.dll, обыск) идут
//   через HUD_ShowInventory — ядро перехватывает её для своих окон модов (hud.override_inventory).
#include "hud.h"
#include "compat.h"
#include "gfx.h"
#include "log.h"
#include "lua_host.h"
#include "platform.h"
#include "MinHook.h"
#include "mh_batch.h"

#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>

#include <atomic>
#include <cstring>
#include <mutex>
#include <string>
#include <vector>

#include "lua.h"
#include "lauxlib.h"

// Номера объектов HUD, которые моды попросили не рисовать (читает вставка в цикле рисования verender2)
extern "C" { uint8_t bp_hud_hidden_ids[3000]; }
// Перед первым объектом HUD в кадре — слой модов «под HUD» (love.draw_under)
extern "C" void __cdecl bp_hud_before_draw();

#if defined(_MSC_VER)
// Замена «mov edx,[ebp]; mov ecx,ebp; call [edx+4]» в цикле рисования: ebp = объект HUD
extern "C" __declspec(naked) void bp_hud_draw_stub() {
    __asm {
        pushad
        call  bp_hud_before_draw
        popad
        movzx eax, word ptr [ebp + 4]
        cmp   eax, 3000
        jae   draw
        cmp   byte ptr bp_hud_hidden_ids[eax], 0
        jne   skip
    draw:
        mov   edx, dword ptr [ebp]
        mov   ecx, ebp
        call  dword ptr [edx + 4]
    skip:
        ret
    }
}
#endif

namespace bp {
namespace hud {
namespace {

const int kMaxObjects = 3000;
uintptr_t g_objs = 0;               // verender2: адрес таблицы objs[3000]
uintptr_t g_site = 0;               // место вставки в цикле рисования
uint8_t   g_site_orig[8];
bool      g_patch_tried = false;
const char* kDrawSite = "8B 55 00 8B CD FF 52 04 8B 6D 3C 3B EB 75 E9";

typedef int  (__cdecl *SetElements_t)(int);
typedef void (__cdecl *LogAdd_t)(int, const char*, int, int);

typedef void (__cdecl *Void_t)();
Void_t o_compass = nullptr, o_minimap = nullptr;
std::atomic<bool> g_hide_compass{ false }, g_hide_minimap{ false }, g_capture_minimap{ false };
volatile int* g_minimap_mode = nullptr;           // game.dll: 1 — Tab включил миникарту вместо компаса
std::atomic<int> g_force_minimap{ -1 };            // -1 — как решил игрок, 0/1 — держать выключенной/включённой

// Рамка и полоса масштаба миникарты — объект HUD 0x716 (Quads), его создаёт сама Minimap_Draw, а рисует общий
// проход объектов HUD. Когда миникарта спрятана или уходит в картинку, ядро прячет и его.
const int kMinimapFrame = 0x716;
bool g_core_hid_frame = false;
void sync_minimap_frame() {
    bool want = g_hide_minimap || g_capture_minimap;
    if (want == g_core_hid_frame) return;
    bp_hud_hidden_ids[kMinimapFrame] = want ? 1 : 0;
    g_core_hid_frame = want;
}

void __cdecl h_compass() { if (!g_hide_compass) o_compass(); }

// Значок фракции слева (портрет из hud\signal_g.tga, полоса отношений, «?»/«!») и панель изменения отношений —
// Xenus+0x1C0F0, каждый кадр; состояние — [0x5B59427C] сторона−1, [0x5B594280] уровень (сообщение 0x807D).
Void_t o_signal = nullptr;
std::atomic<bool> g_hide_signal{ false };
void __cdecl h_signal() { if (!g_hide_signal) o_signal(); }

// ---------------------------------------------------------------- окно инвентаря
typedef void (__cdecl *ShowInv_t)(int, int);
typedef void (__cdecl *HideInv_t)(int);
ShowInv_t o_showinv = nullptr;
HideInv_t p_hideinv = nullptr;
volatile int* g_inv_tab = nullptr;
std::atomic<uint32_t> g_inv_override{ 0 };     // бит на вкладку 0..31: окно рисует мод
struct InvEvent { int tab, arg; };
std::mutex g_inv_mu;
std::vector<InvEvent> g_inv_events;
// Такси: игра (обработчик Xenus+0x57083) ставит байт «окно в режиме такси» и открывает вкладку 5 (карта с точками
// такси, mapGetTaxiPoints/taxiGetPriceToSMID) — такое окно не перехватываем, у модов его нет.
// hud.override_taxi(true): окно такси тоже не открывается — событие "taxi_open"; байт режима такси ядро снимает (как
// закрытие окна, но без сообщения игре): ответ игре — bp.taxi.go(SMID) / bp.taxi.cancel() (0x808B, затем 0x8014).
volatile uint8_t* g_taxi_flag = nullptr;
std::atomic<bool> g_taxi_override{ false };
const int kTaxiEvent = -1;
void __cdecl h_showinv(int tab, int arg) {
    if (g_taxi_flag && *g_taxi_flag) {
        if (!g_taxi_override) { o_showinv(tab, arg); return; }
        *g_taxi_flag = 0;
        std::lock_guard<std::mutex> l(g_inv_mu);
        if (g_inv_events.size() < 16) g_inv_events.push_back(InvEvent{ kTaxiEvent, arg });
        return;
    }
    if (tab >= 0 && tab < 32 && ((g_inv_override.load() >> tab) & 1)) {
        std::lock_guard<std::mutex> l(g_inv_mu);
        if (g_inv_events.size() < 16) g_inv_events.push_back(InvEvent{ tab, arg });
        return;
    }
    o_showinv(tab, arg);
}
bool seh_show(ShowInv_t f, int tab, int arg) { __try { f(tab, arg); return true; } __except (EXCEPTION_EXECUTE_HANDLER) { return false; } }
bool seh_hide(HideInv_t f) { __try { f(0); return true; } __except (EXCEPTION_EXECUTE_HANDLER) { return false; } }
void __cdecl h_minimap() {
    sync_minimap_frame();
    if (g_hide_minimap) return;
    if (g_capture_minimap && gfx::capture_begin(0)) { o_minimap(); gfx::capture_end(0); }
    else o_minimap();
}

SetElements_t o_set = nullptr;
LogAdd_t      o_log = nullptr;
uintptr_t     g_set_addr = 0;
volatile int* g_mask = nullptr;        // текущая маска (после нашей фильтрации)
volatile uint8_t* g_drawflag = nullptr;
std::atomic<int>  g_wanted{ -1 };      // что игра просила в последний раз (-1 = ещё не просила)
std::atomic<int>  g_hidden{ 0 };       // биты, которые прячут моды
std::atomic<int>  g_had{ 0 };          // из спрятанных битов — те, что игра сейчас хочет видеть включёнными
std::atomic<bool> g_we_hid_all{ false };
std::atomic<bool> g_suppress_msgs{ false };
std::atomic<int>  g_menu_frames{ 0 };  // сколько кадров подряд игра не вызывала gameNewFrame

std::mutex g_msg_mu;
struct Msg { std::string text; int flags; };
std::vector<Msg> g_msgs;

int __cdecl h_set(int mask) {
    g_wanted = mask;
    g_had = mask & g_hidden.load();
    return o_set(mask & ~g_hidden.load());
}

std::string cp1251_to_utf8(const char* s) {
    if (!s) return std::string();
    int wn = MultiByteToWideChar(1251, 0, s, -1, nullptr, 0);
    if (wn <= 0) return s;
    std::wstring w((size_t)wn, L'?');
    MultiByteToWideChar(1251, 0, s, -1, &w[0], wn);
    for (wchar_t& c : w) if (c == 0x00A4) c = 0x20B1;        // «¤» — знак песо ₱ (так его пишет ядро, plat::to_game_text)
    int n = WideCharToMultiByte(CP_UTF8, 0, w.c_str(), -1, nullptr, 0, nullptr, nullptr);
    std::string out((size_t)(n > 0 ? n : 1), '?');
    WideCharToMultiByte(CP_UTF8, 0, w.c_str(), -1, &out[0], n, nullptr, nullptr);
    if (!out.empty() && out.back() == '\0') out.pop_back();
    return out;
}

void __cdecl h_log(int id, const char* text, int flags, int x) {
    {
        std::lock_guard<std::mutex> l(g_msg_mu);
        if (g_msgs.size() < 256) g_msgs.push_back(Msg{ cp1251_to_utf8(text), flags & 0xFF });
    }
    if (g_suppress_msgs) return;
    o_log(id, text, flags, x);
}

bool bytes_match(uintptr_t a, const char* pat) {    // "A1 ?? ?? 53": ?? — любой байт
    for (const char* p = pat; *p;) {
        while (*p == ' ') ++p;
        if (!*p) break;
        uint8_t b = 0;
        if (!plat::safe_read(a, &b, 1)) return false;
        if (p[0] != '?') { unsigned v; sscanf(p, "%2x", &v); if (b != (uint8_t)v) return false; }
        p += 2; ++a;
    }
    return true;
}

// Скрыть/вернуть биты маски. Опора — текущая маска в памяти игры (её меняют ~150 мест, не только наш хук),
// а возвращаются только те биты, которые игра держала включёнными, пока они были спрятаны.
void hide_bits(int bits) {
    if (!o_set || !g_mask) return;
    int cur = *g_mask;
    g_had |= cur & bits;
    g_hidden |= bits;
    if (cur & bits) o_set(cur & ~g_hidden.load());
}
void show_bits(int bits) {
    if (!o_set || !g_mask) return;
    int restore = g_had & bits;
    g_hidden &= ~bits;
    g_had &= ~bits;
    if (restore) o_set((*g_mask | restore) & ~g_hidden.load());
}

// ---------------------------------------------------------------- объекты HUD (verender2)
uintptr_t scan_module(const char* mod, const char* pat, size_t pat_len) {
    HMODULE h = GetModuleHandleA(mod);
    if (!h) return 0;
    auto* dos = (IMAGE_DOS_HEADER*)h;
    auto* nt = (IMAGE_NT_HEADERS*)((uint8_t*)h + dos->e_lfanew);
    auto* sec = IMAGE_FIRST_SECTION(nt);
    for (int i = 0; i < nt->FileHeader.NumberOfSections; ++i, ++sec) {
        if (!(sec->Characteristics & IMAGE_SCN_MEM_EXECUTE)) continue;
        uintptr_t a = (uintptr_t)h + sec->VirtualAddress, end = a + sec->Misc.VirtualSize;
        for (; a + pat_len < end; ++a) if (bytes_match(a, pat)) return a;
    }
    return 0;
}

void find_objects() {
    uintptr_t f = plat::proc_address("verender2.dll", "HUD_GetObjectType");
    if (f && bytes_match(f + 0x1C, "8B 04 8D")) {
        uint32_t p = 0;
        plat::safe_read(f + 0x1F, &p, 4);
        g_objs = p;
        logf("hud: таблица объектов HUD в %p", (void*)g_objs);
    } else log_line("hud: таблица объектов HUD не найдена (другая сборка verender2.dll?)");
}

// Ставит вставку в цикл рисования. Вызывать из потока игры между кадрами (цикл в этот момент не выполняется).
void patch_draw_loop() {
    if (g_patch_tried) return;
    g_patch_tried = true;
#if defined(_MSC_VER)
    uintptr_t a = scan_module("verender2.dll", kDrawSite, 15);
    if (!a) { log_line("hud: цикл рисования HUD не найден: скрытие объектов недоступно"); return; }
    plat::safe_read(a, g_site_orig, 8);
    uint8_t code[8] = { 0xE8, 0, 0, 0, 0, 0x90, 0x90, 0x90 };
    int32_t rel = (int32_t)((uintptr_t)&bp_hud_draw_stub - (a + 5));
    memcpy(code + 1, &rel, 4);
    if (plat::safe_write(a, code, 8)) {
        g_site = a;
        FlushInstructionCache(GetCurrentProcess(), (void*)a, 8);
        logf("hud: скрытие объектов HUD включено (%p)", (void*)a);
    }
#else
    log_line("hud: скрытие объектов HUD есть только в сборке MSVC");
#endif
}

void unpatch_draw_loop() {
    if (!g_site) return;
    plat::safe_write(g_site, g_site_orig, 8);
    FlushInstructionCache(GetCurrentProcess(), (void*)g_site, 8);
    g_site = 0;
}

const char* type_name(int t) {
    switch (t) { case 1: return "lines"; case 2: return "mesh"; case 3: return "model"; case 4: return "text"; }
    return "object";
}

int check_id(lua_State* L, int i) {
    lua_Integer id = luaL_checkinteger(L, i);
    if (id < 0 || id >= kMaxObjects) luaL_error(L, "номер объекта HUD должен быть 0..2999, а не %d", (int)id);
    return (int)id;
}

int l_objects(lua_State* L) {           // hud.objects() -> { {id, type, layer, x, y, text, hidden}, ... }
    lua_newtable(L);
    if (!g_objs) return 1;
    int k = 1;
    for (int i = 0; i < kMaxObjects; ++i) {
        uint32_t o = 0;
        if (!plat::safe_read(g_objs + i * 4, &o, 4) || !o) continue;
        uint8_t hdr[0x48] = {};
        if (!plat::safe_read(o, hdr, sizeof(hdr))) continue;
        int type = hdr[7];
        float x, y;
        memcpy(&x, hdr + 8, 4);
        memcpy(&y, hdr + 0xC, 4);
        lua_createtable(L, 0, 7);
        lua_pushinteger(L, i);              lua_setfield(L, -2, "id");
        lua_pushstring(L, type_name(type)); lua_setfield(L, -2, "type");
        lua_pushinteger(L, hdr[6]);         lua_setfield(L, -2, "layer");
        lua_pushnumber(L, x);               lua_setfield(L, -2, "x");
        lua_pushnumber(L, y);               lua_setfield(L, -2, "y");
        lua_pushboolean(L, bp_hud_hidden_ids[i]); lua_setfield(L, -2, "hidden");
        if (type == 4) {
            uint32_t tp = 0;
            char buf[256] = {};
            if (plat::safe_read(o + 0x44, &tp, 4) && tp) {
                for (int j = 0; j < 255; ++j) { if (!plat::safe_read(tp + j, &buf[j], 1) || !buf[j]) break; }
                std::string u = cp1251_to_utf8(buf);
                lua_pushlstring(L, u.data(), u.size());
                lua_setfield(L, -2, "text");
            }
        }
        lua_rawseti(L, -2, k++);
    }
    return 1;
}
int l_hide_object(lua_State* L) {
    int id = check_id(L, 1);
    bp_hud_hidden_ids[id] = (lua_isnone(L, 2) || lua_toboolean(L, 2)) ? 1 : 0;
    return 0;
}
int l_object_exists(lua_State* L) {     // объект создан игрой (спрятанный модом тоже существует)
    int id = check_id(L, 1);
    uint32_t o = 0;
    lua_pushboolean(L, g_objs && plat::safe_read(g_objs + id * 4, &o, 4) && o != 0);
    return 1;
}
int l_game_menu(lua_State* L) { lua_pushboolean(L, g_menu_frames.load() >= 3); return 1; }

// Маска хранит не только элементы игрового HUD, но и открытые экраны/окна (меню, диалоги, вкладки):
// в 150 вызовах HUD_SetElements игра включает и выключает ещё 21 бит. Игровой экран — когда «оконных» битов
// нет. 0x20000 связан с командой drawhud1 и экраном не считается.
const int kElementBits = 0x4 | 0x10 | 0x40 | 0x100 | 0x2000 | 0x10000 | 0x200000;   // 0x2000 — миникарта (Tab)
const int kIgnoreBits  = 0x20000;
int l_screen_bits(lua_State* L) {
    if (!g_mask) return 0;
    lua_pushinteger(L, *g_mask & ~(kElementBits | kIgnoreBits));
    return 1;
}
// Какой экран сейчас у игры. Без хуков HUD (песочница, другая сборка) — всегда "game".
//   loading — идёт загрузка сохранения (vital.dll!lsmIsLoading)
//   menu    — главное меню и загрузка уровня (элементов игрового HUD нет, маска 0), открытые окна и вкладки
//             (биты окон в маске), меню игры без кадра мира (нет gameNewFrame), пауза мира (любой бит stGetPause:
//             меню паузы, окна — 0x2, загрузка мира после сохранения — 0x0A)
//   game    — обычная игра, причём устойчиво не меньше kGameSettle: при загрузке игра на кадр-другой включает маску
//             HUD без паузы — эти проскоки игрой не считаются
typedef int (__cdecl *IntFn)();
typedef unsigned char (__cdecl *ByteFn)();
const ULONGLONG kGameSettle = 500;     // мс
const char* raw_screen_state() {
    if (!o_set || !g_mask) return "game";
    static IntFn  lsm_loading = (IntFn)plat::proc_address("vital.dll", "?lsmIsLoading@@YAHXZ");
    static ByteFn get_pause   = (ByteFn)plat::proc_address("vital.dll", "?stGetPause@@YAEXZ");
    if (lsm_loading && lsm_loading()) return "loading";
    int m = *g_mask;
    if ((m & kElementBits) == 0) return "menu";
    if (m & ~(kElementBits | kIgnoreBits)) return "menu";
    if (g_menu_frames.load() >= 3) return "menu";
    if (get_pause && get_pause() != 0) return "menu";
    return "game";
}
const char* screen_state() {
    static ULONGLONG game_since = 0;
    const char* raw = raw_screen_state();
    if (strcmp(raw, "game") != 0 || !o_set) { game_since = 0; return raw; }
    ULONGLONG now = GetTickCount64();
    if (!game_since) game_since = now;
    return now - game_since >= kGameSettle ? "game" : "menu";
}
int l_screen(lua_State* L) { lua_pushstring(L, screen_state()); return 1; }

// Журнал смены экрана игры (для разбора новых экранов): маска, пауза, загрузка, кадры меню и тексты объектов HUD.
// Пишется при каждой смене этих признаков, не больше 300 строк за запуск.
void log_screen_changes() {
    static int last_mask = -1, last_pause = -1, last_lsm = -1, last_menu = -1, lines = 0;
    if (!g_mask || lines >= 300) return;
    static IntFn  lsm_loading = (IntFn)plat::proc_address("vital.dll", "?lsmIsLoading@@YAHXZ");
    static ByteFn get_pause   = (ByteFn)plat::proc_address("vital.dll", "?stGetPause@@YAEXZ");
    int mask = *g_mask, pause = get_pause ? get_pause() : -1, lsm = lsm_loading ? lsm_loading() : -1;
    int menu = g_menu_frames.load() >= 3 ? 1 : 0;
    if (mask == last_mask && pause == last_pause && lsm == last_lsm && menu == last_menu) return;
    last_mask = mask; last_pause = pause; last_lsm = lsm; last_menu = menu;
    std::string texts;
    int objs = 0;
    if (g_objs) {
        for (int i = 0; i < kMaxObjects; ++i) {
            uint32_t o = 0;
            if (!plat::safe_read(g_objs + i * 4, &o, 4) || !o) continue;
            ++objs;
            uint8_t type = 0;
            uint32_t tp = 0;
            if (!plat::safe_read(o + 7, &type, 1) || type != 4 || texts.size() > 300) continue;
            if (!plat::safe_read(o + 0x44, &tp, 4) || !tp) continue;
            char buf[64] = {};
            for (int j = 0; j < 63; ++j) { if (!plat::safe_read(tp + j, &buf[j], 1) || !buf[j]) break; }
            if (buf[0]) { char id[16]; snprintf(id, sizeof(id), " #%X:", i); texts += id; texts += cp1251_to_utf8(buf); }
        }
    }
    ++lines;
    logf("hud: экран %s — маска %X, пауза %d, загрузка %d, меню %d, объектов HUD %d;%s",
         screen_state(), mask, pause, lsm, menu, objs, texts.c_str());
}
int l_gameplay(lua_State* L) { lua_pushboolean(L, strcmp(screen_state(), "game") == 0); return 1; }
int l_show_object(lua_State* L) { bp_hud_hidden_ids[check_id(L, 1)] = 0; return 0; }
int l_object_hidden(lua_State* L) { lua_pushboolean(L, bp_hud_hidden_ids[check_id(L, 1)]); return 1; }
int l_hidden_objects(lua_State* L) {
    lua_newtable(L);
    int k = 1;
    for (int i = 0; i < kMaxObjects; ++i) if (bp_hud_hidden_ids[i]) { lua_pushinteger(L, i); lua_rawseti(L, -2, k++); }
    return 1;
}
int l_show_all_objects(lua_State*) { memset(bp_hud_hidden_ids, 0, sizeof(bp_hud_hidden_ids)); return 0; }
int l_objects_available(lua_State* L) { lua_pushboolean(L, g_objs != 0 && (g_site != 0 || !g_patch_tried)); return 1; }

// ---------------------------------------------------------------- Lua: hud.*
int l_available(lua_State* L) { lua_pushboolean(L, o_set != nullptr); lua_pushboolean(L, g_drawflag != nullptr); return 2; }
int l_mask(lua_State* L) { if (!g_mask) return 0; lua_pushinteger(L, *g_mask); return 1; }
int l_requested(lua_State* L) { int w = g_wanted; if (w < 0) return 0; lua_pushinteger(L, w); return 1; }
int l_hidden(lua_State* L) { lua_pushinteger(L, g_hidden.load()); return 1; }
int l_hide(lua_State* L) {
    if (!o_set) return luaL_error(L, "hud.hide: HUD игры не найден (другая сборка Xenus.exe?)");
    hide_bits((int)luaL_checkinteger(L, 1));
    return 0;
}
int l_show(lua_State* L) {
    if (!o_set) return luaL_error(L, "hud.show: HUD игры не найден (другая сборка Xenus.exe?)");
    show_bits((int)luaL_checkinteger(L, 1));
    return 0;
}
int l_set_visible(lua_State* L) {
    if (!g_drawflag) return luaL_error(L, "hud.set_visible: флаг HUD не найден (другая сборка Xenus.exe?)");
    bool vis = lua_toboolean(L, 1) != 0;
    uint8_t v = vis ? 0 : 1;
    plat::safe_write((uintptr_t)g_drawflag, &v, 1);
    g_we_hid_all = !vis;
    return 0;
}
int l_visible(lua_State* L) { lua_pushboolean(L, g_drawflag ? *g_drawflag == 0 : 1); return 1; }
int l_message(lua_State* L) {          // hud.message(text[, sound]): в журнал сообщений, минуя перехват
    std::string t = plat::to_game_text(luaL_checkstring(L, 1));
    LogAdd_t fn = o_log ? o_log : (LogAdd_t)plat::proc_address("game.dll", "logAddMessage");
    if (!fn) return luaL_error(L, "hud.message: game.dll!logAddMessage не найдена");
    fn(0, t.c_str(), lua_toboolean(L, 2) ? 3 : 1, 0);
    return 0;
}
int l_suppress_messages(lua_State* L) { g_suppress_msgs = lua_toboolean(L, 1) != 0; return 0; }

// ---- компас и миникарта
int l_compass_available(lua_State* L) { lua_pushboolean(L, o_compass != nullptr); lua_pushboolean(L, o_minimap != nullptr); return 2; }
int l_set_compass(lua_State* L) { g_hide_compass = !lua_toboolean(L, 1); return 0; }          // hud.set_compass(false) — спрятать
int l_compass(lua_State* L) { lua_pushboolean(L, !g_hide_compass); return 1; }
// hud.set_faction_signal(false) — не рисовать значок фракции игры (мод рисует свой, данные — bp.side.alert)
int l_set_faction_signal(lua_State* L) {
    if (!o_signal) return luaL_error(L, "hud.set_faction_signal: функция значка фракции не найдена (другая сборка Xenus.exe?)");
    g_hide_signal = !lua_toboolean(L, 1);
    return 0;
}
int l_faction_signal(lua_State* L) { lua_pushboolean(L, o_signal != nullptr); lua_pushboolean(L, !g_hide_signal); return 2; }
int l_set_minimap(lua_State* L) { g_hide_minimap = !lua_toboolean(L, 1); sync_minimap_frame(); return 0; }   // hud.set_minimap(false) — спрятать
int l_minimap(lua_State* L) { lua_pushboolean(L, !g_hide_minimap); return 1; }
// hud.minimap_mode() -> true, если сейчас вместо компаса миникарта; hud.minimap_mode(true|false|nil) — держать
// режим включённым/выключенным (Tab не переключает), nil — снова решает игрок
int l_minimap_mode(lua_State* L) {
    if (lua_gettop(L) >= 1) g_force_minimap = lua_isnil(L, 1) ? -1 : (lua_toboolean(L, 1) ? 1 : 0);
    if (g_force_minimap >= 0 && g_minimap_mode) *g_minimap_mode = g_force_minimap;
    if (!g_minimap_mode) return 0;
    lua_pushboolean(L, *g_minimap_mode != 0);
    return 1;
}
// hud.capture_minimap(true) — рисовать миникарту игры не на экран, а в картинку (love.graphics._captureImage(0))
int l_capture_minimap(lua_State* L) { g_capture_minimap = lua_toboolean(L, 1) != 0; sync_minimap_frame(); return 0; }
// ---- патроны текущего оружия: игра шлёт msgSendOutside(3, 0x800C, {1, u8, i32}), Xenus+0x560D9 кладёт
// u8 в [0x59DE37C8] и i32 в [0x59DE37CC]; родной HUD выводит их как «%d/%d» (бит 0x10)
volatile uint8_t* g_ammo_clip = nullptr;
volatile int*     g_ammo_rest = nullptr;
int l_ammo(lua_State* L) {
    if (!g_ammo_clip || !g_ammo_rest) return 0;
    lua_pushinteger(L, *g_ammo_clip);
    lua_pushinteger(L, *g_ammo_rest);
    return 2;
}

// ---- модели (иконки предметов — модели inventory\*.rf2, HUD рисует их объектами типа «модель»)
typedef void (__cdecl *AddModel_t)(int id, int layer, const float* pos, const float* matrix, int rf2, int color);
typedef int  (__cdecl *GetRF2_t)(const char* name);
typedef void (__cdecl *RemoveObj_t)(int id);
typedef void (__cdecl *SmallModel_t)(int sid, char* out);
AddModel_t   p_add_model = nullptr;
GetRF2_t     p_rf2_id = nullptr;
RemoveObj_t  p_remove = nullptr;
SmallModel_t p_small_model = nullptr;
const int kOwnFirst = 2900, kOwnLast = 2999;     // номера объектов для модов (игра использует меньше 0x900)
bool g_own[kOwnLast - kOwnFirst + 1] = {};

bool models_ready() {
    if (!p_add_model) {
        p_add_model = (AddModel_t)plat::proc_address("verender2.dll", "HUD_AddObject_Model");
        p_rf2_id = (GetRF2_t)plat::proc_address("verender2.dll", "VE_GetRF2Id");
        p_remove = (RemoveObj_t)plat::proc_address("verender2.dll", "HUD_RemoveObject");
        p_small_model = (SmallModel_t)plat::proc_address("vital.dll", "sidGetSmallModel");
    }
    return p_add_model && p_rf2_id && p_remove && g_objs;
}
bool object_alive(int id) { uint32_t o = 0; return g_objs && plat::safe_read(g_objs + id * 4, &o, 4) && o != 0; }

// hud.item_model(SID) -> имя модели иконки ("inventory\i_deagle_small.rf2"), номер модели (или nil)
int l_item_model(lua_State* L) {
    int sid = (int)luaL_checkinteger(L, 1);
    if (!models_ready() || !p_small_model) return 0;
    char name[260] = {};
    p_small_model(sid, name);
    if (!name[0]) return 0;
    std::string base = name, small_name = base;
    size_t dot = small_name.rfind('.');
    if (dot != std::string::npos) small_name.insert(dot, "_small");     // как родная панель оружия (Xenus+0x10690)
    int id = p_rf2_id(small_name.c_str());
    if (id >= 0) { lua_pushstring(L, small_name.c_str()); lua_pushinteger(L, id); return 2; }
    id = p_rf2_id(base.c_str());
    lua_pushstring(L, base.c_str());
    if (id >= 0) lua_pushinteger(L, id); else lua_pushnil(L);
    return 2;
}
// hud.add_model(номер 2900..2999, модель (имя .rf2 или номер), x, y[, масштаб = 1[, слой = 2[, цвет ARGB = белый]]])
// Ставит или двигает свой объект-модель HUD (так игра рисует иконки предметов). false — модель не загружена.
int l_add_model(lua_State* L) {
    int id = (int)luaL_checkinteger(L, 1);
    if (id < kOwnFirst || id > kOwnLast) return luaL_error(L, "hud.add_model: номер %d, а свои объекты — %d..%d", id, kOwnFirst, kOwnLast);
    if (!models_ready()) return luaL_error(L, "hud.add_model: verender2.dll не найдена");
    int rf2 = lua_isinteger(L, 2) ? (int)lua_tointeger(L, 2) : p_rf2_id(luaL_checkstring(L, 2));
    if (rf2 < 0) { lua_pushboolean(L, 0); return 1; }
    if (!g_own[id - kOwnFirst] && object_alive(id)) return luaL_error(L, "hud.add_model: номер %d занят игрой", id);
    float pos[2] = { (float)luaL_checknumber(L, 3), (float)luaL_checknumber(L, 4) };
    float s = (float)luaL_optnumber(L, 5, 1.0);
    float m[16] = { s, 0, 0, 0,  0, s, 0, 0,  0, 0, s, 0,  0, 0, 0, 1 };
    int layer = (int)luaL_optinteger(L, 6, 2);
    int color = (int)(uint32_t)luaL_optinteger(L, 7, -1);
    p_add_model(id, layer, pos, m, rf2, color);
    g_own[id - kOwnFirst] = true;
    lua_pushboolean(L, 1);
    return 1;
}
int l_remove_model(lua_State* L) {     // hud.remove_model(номер) — только свои
    int id = (int)luaL_checkinteger(L, 1);
    if (id < kOwnFirst || id > kOwnLast || !g_own[id - kOwnFirst]) return 0;
    if (models_ready() && object_alive(id)) p_remove(id);
    g_own[id - kOwnFirst] = false;
    return 0;
}
void remove_own_objects() {
    for (int i = 0; i <= kOwnLast - kOwnFirst; ++i) {
        if (!g_own[i]) continue;
        if (models_ready() && object_alive(kOwnFirst + i)) p_remove(kOwnFirst + i);
        g_own[i] = false;
    }
}

// ---- подсказки (окно «Подсказка» с флажком «Не показывать»)
// game.dll!tutorialShow(int номер): если подсказки включены ([enabled]), ищет запись в таблице (шаг 0x90:
// -0x88 номер, -4 номер текста, +0 «не показывать», +4 время следующего показа; признак записи — байт по -8),
// берёт текст (функция game.dll+0xCA700(номер текста, буфер): resGetString и подстановка клавиш {…}) и шлёт
// msgSendOutside(3, 0x80E0, текст, номер) — Xenus открывает окно. Повтор — не раньше чем через 30 с.
typedef int  (__cdecl *TutShow_t)(int id);
typedef void (__cdecl *TutText_t)(int text_id, char* out);
TutShow_t o_tut = nullptr;
TutText_t p_tut_text = nullptr;
volatile int*   g_tut_enabled = nullptr;
uintptr_t       g_tut_tbl = 0;              // адрес поля «не показывать» первой записи
volatile float* g_frame_time = nullptr;     // vital.dll!DrawFrameTime
std::atomic<bool> g_tut_override{ false }, g_tut_once{ false };
struct Tut { int id; std::string text; };
std::mutex g_tut_mu;
std::vector<Tut> g_tuts;
// отдельные подсказки выключены (hud.block_tutorial): окна нет, события нет. Пишет и читает поток игры.
constexpr int kTutBlockedMax = 32;
int g_tut_blocked[kTutBlockedMax];
int g_tut_blocked_n = 0;
volatile bool g_tut_block_all = false;   // hud.block_all_tutorials: ни одной подсказки (мультиплеер)

int __cdecl h_tut(int id) {
    if (g_tut_block_all) return 0;
    for (int i = 0; i < g_tut_blocked_n; ++i) if (g_tut_blocked[i] == id) return 0;
    if (!g_tut_override || !p_tut_text || !g_tut_tbl || !g_frame_time) return o_tut(id);
    if (!g_tut_enabled || !*g_tut_enabled) return 0;
    uint8_t exists = 0;
    if (!plat::safe_read(g_tut_tbl - 8, &exists, 1) || !exists) return 0;
    for (uintptr_t e = g_tut_tbl; ; e += 0x90) {
        int eid = 0, off = 1; float next = 0;
        plat::safe_read(e - 0x88, &eid, 4);
        plat::safe_read(e, &off, 4);
        plat::safe_read(e + 4, &next, 4);
        if (eid == id && off == 0 && next < *g_frame_time) {
            int text_id = 0;
            plat::safe_read(e - 4, &text_id, 4);
            static char buf[4096];
            buf[0] = 0;
            p_tut_text(text_id, buf);
            float t = *g_frame_time + 30.0f;
            plat::safe_write(e + 4, &t, 4);
            if (g_tut_once) { int one = 1; plat::safe_write(e, &one, 4); }   // как флажок «Не показывать»
            std::lock_guard<std::mutex> l(g_tut_mu);
            if (g_tuts.size() < 16) g_tuts.push_back(Tut{ id, cp1251_to_utf8(buf) });
            return 1;
        }
        uint8_t more = 0;
        if (!plat::safe_read(e + 0x88, &more, 1) || !more) break;
    }
    return 0;
}
// Xenus+0x4C440: построить содержимое вкладки [0x5B565420] (объекты HUD панели). Обработчик сообщения окна
// (Xenus+0x561E8) зовёт её сразу после HUD_ShowInventory для вкладок 1..5 — и когда окно перехвачено модом.
// Без открытого окна (бит 0x400 маски) содержимое не строим: иначе панель родной вкладки висит поверх окна мода.
typedef void (__cdecl *TabBuild_t)();
TabBuild_t o_tabbuild = nullptr;
void __cdecl h_tabbuild() {
    if (g_inv_override.load() && g_mask && !(*g_mask & 0x400)) return;
    o_tabbuild();
}
// hud.override_inventory(true | false | {вкладки}) — родное окно на этих вкладках не открывается, вместо него
// событие "inventory_open"(вкладка, параметр). true — все (0..7).
int l_taxi_window(lua_State* L) { lua_pushboolean(L, g_taxi_flag && *g_taxi_flag); return 1; }   // hud.taxi_window()
int l_override_taxi(lua_State* L) {
    if (!g_taxi_flag) { lua_pushboolean(L, 0); return 1; }
    g_taxi_override = lua_toboolean(L, 1) != 0;
    lua_pushboolean(L, 1);
    return 1;
}
int l_override_inventory(lua_State* L) {
    uint32_t bits = 0;
    if (lua_istable(L, 1)) {
        for (lua_Integer i = 1; ; ++i) {
            lua_rawgeti(L, 1, i);
            if (lua_isnil(L, -1)) { lua_pop(L, 1); break; }
            lua_Integer t = lua_tointeger(L, -1);
            lua_pop(L, 1);
            if (t >= 0 && t < 32) bits |= 1u << t;
        }
    } else if (lua_toboolean(L, 1)) bits = 0xFF;
    g_inv_override = bits;
    lua_pushboolean(L, o_showinv != nullptr);
    return 1;
}
// hud.show_inventory(вкладка[, параметр]) — открыть родное окно (в обход override_inventory)
int l_show_inventory(lua_State* L) {
    if (!o_showinv) return luaL_error(L, "hud.show_inventory: HUD_ShowInventory не найдена");
    int tab = (int)luaL_checkinteger(L, 1), arg = (int)luaL_optinteger(L, 2, 0);
    if (tab < 0 || tab > 7) return luaL_error(L, "hud.show_inventory: вкладка 0..7");
    if (!seh_show(o_showinv, tab, arg)) return luaL_error(L, "hud.show_inventory: ошибка в игре");
    return 0;
}
// hud.hide_inventory() — закрыть родное окно
int l_hide_inventory(lua_State* L) {
    if (!p_hideinv) return luaL_error(L, "hud.hide_inventory: функция закрытия окна не найдена");
    if (g_inv_tab && *g_inv_tab < 0) return 0;
    seh_hide(p_hideinv);
    return 0;
}
// hud.inventory_tab() -> открытая вкладка родного окна или nil
int l_inventory_tab(lua_State* L) {
    if (!g_inv_tab || *g_inv_tab < 0) return 0;
    lua_pushinteger(L, *g_inv_tab);
    return 1;
}

// hud.override_tutorial(true[, один_раз]) — окна подсказок нет, вместо него событие "tutorial"(номер, текст).
// один_раз — после показа отметить «Не показывать» (как флажок в окне игры).
int l_override_tutorial(lua_State* L) {
    g_tut_override = lua_toboolean(L, 1) != 0;
    g_tut_once = lua_toboolean(L, 2) != 0;
    lua_pushboolean(L, o_tut != nullptr);
    return 1;
}

// hud.block_tutorial(номер | "four", выключить) -> true | nil — одну подсказку не показывать (номер — FourCC:
// 'deth' — «очнулись в больнице» после смерти, game.dll 0x62013194). Флажок «не показывать» в сейве не трогается.
int l_block_tutorial(lua_State* L) {
    int id;
    if (lua_type(L, 1) == LUA_TSTRING) {
        size_t n = 0;
        const char* s = lua_tolstring(L, 1, &n);
        if (n != 4) return luaL_argerror(L, 1, "FourCC из 4 букв");
        id = (int)((uint32_t)(uint8_t)s[0] << 24 | (uint32_t)(uint8_t)s[1] << 16 | (uint32_t)(uint8_t)s[2] << 8 | (uint8_t)s[3]);
    } else id = (int)luaL_checkinteger(L, 1);
    bool on = lua_toboolean(L, 2) != 0;
    int at = -1;
    for (int i = 0; i < g_tut_blocked_n; ++i) if (g_tut_blocked[i] == id) at = i;
    if (on && at < 0) {
        if (g_tut_blocked_n == kTutBlockedMax) { lua_pushnil(L); return 1; }
        g_tut_blocked[g_tut_blocked_n++] = id;
    } else if (!on && at >= 0) {
        g_tut_blocked[at] = g_tut_blocked[--g_tut_blocked_n];
    }
    lua_pushboolean(L, o_tut != nullptr);
    return 1;
}

// hud.block_all_tutorials(выключить) -> true | nil — все подсказки (окно «Подсказка»: вертолёт, катер, больница…)
// не показывать; флажки «не показывать» в сейве не трогаются, выключить — снова как в игре.
int l_block_all_tutorials(lua_State* L) {
    g_tut_block_all = lua_toboolean(L, 1) != 0;
    lua_pushboolean(L, o_tut != nullptr);
    return 1;
}

// ---- диалоги
// Реплика: game.dll шлёт msgSendOutside(3, 0x8011, {char* текст, int SID говорящего}); Xenus+0x4C2C0 переносит
// текст по строкам, портрет — sidGetSmallModel(SID), имя — sidGetName, и включает бит маски 0x8 (панель реплики,
// Xenus+0x3ADF0 строит её, +0x48410 убирает). SID 0 — реплика кончилась (бит 0x8 снимается).
// Варианты: msgSendOutside(3, 0x800F, {u8 выбор, i32 число, char* строки[20], …, +0x58 SID}, 0) — Xenus+0x4BBD0
// заполняет список и включает бит 0x200 (панель вариантов, Xenus+0x2C620 строит, +0x18F70 убирает).
// Выбор — game.dll!dlgSelectItem(номер с 0) снимает 0x200. Голос, логику диалога и маску ядро не трогает:
// при hud.override_dialog(true) панели просто не строятся, а тексты уходят в Lua событиями.
typedef void (__cdecl *MsgFn_t)(const uint8_t* msg);
typedef void (__cdecl *PanelFn_t)(int arg);
MsgFn_t   o_dlg_line = nullptr, o_dlg_choices = nullptr;
PanelFn_t o_line_panel = nullptr, o_choice_panel = nullptr;
Void_t    p_line_hide = nullptr, p_choice_hide = nullptr;
std::atomic<bool> g_dlg_override{ false };
struct DlgEvent { bool choices; int sid; int mode; std::vector<std::string> texts; };
std::mutex g_dlg_mu;
std::vector<DlgEvent> g_dlg;

std::string read_cstr(uint32_t p) {
    std::string s;
    if (!p) return s;
    char c = 0;
    for (int i = 0; i < 4096 && plat::safe_read(p + i, &c, 1) && c; ++i) s.push_back(c);
    return cp1251_to_utf8(s.c_str());
}
void push_dlg(DlgEvent&& e) {
    std::lock_guard<std::mutex> l(g_dlg_mu);
    if (g_dlg.size() < 64) g_dlg.push_back(std::move(e));
}
void __cdecl h_dlg_line(const uint8_t* msg) {
    DlgEvent e{ false, 0, 0, {} };
    uint32_t text = 0;
    plat::safe_read((uintptr_t)msg, &text, 4);
    plat::safe_read((uintptr_t)msg + 4, &e.sid, 4);
    if (e.sid) e.texts.push_back(read_cstr(text));
    push_dlg(std::move(e));
    o_dlg_line(msg);
}
void __cdecl h_dlg_choices(const uint8_t* msg) {
    DlgEvent e{ true, 0, 0, {} };
    uint8_t mode = 0; int n = 0;
    plat::safe_read((uintptr_t)msg, &mode, 1);
    plat::safe_read((uintptr_t)msg + 4, &n, 4);
    plat::safe_read((uintptr_t)msg + 0x58, &e.sid, 4);
    e.mode = mode;
    for (int i = 0; i < n && i < 20; ++i) {
        uint32_t p = 0;
        plat::safe_read((uintptr_t)msg + 8 + i * 4, &p, 4);
        e.texts.push_back(read_cstr(p));
    }
    push_dlg(std::move(e));
    o_dlg_choices(msg);
}
void __cdecl h_line_panel(int a) { if (g_dlg_override) { if (p_line_hide) p_line_hide(); return; } o_line_panel(a); }
void __cdecl h_choice_panel(int a) { if (g_dlg_override) { if (p_choice_hide) p_choice_hide(); return; } o_choice_panel(a); }

// hud.override_dialog(true) — родные панели диалога не строятся; события "dialog_line"(текст, SID) (SID 0 — реплика
// кончилась) и "dialog_choices"({строки}, SID, выбор). true — перехват на месте.
int l_override_dialog(lua_State* L) {
    g_dlg_override = lua_toboolean(L, 1) != 0;
    if (g_dlg_override) { if (p_line_hide) p_line_hide(); if (p_choice_hide) p_choice_hide(); }
    lua_pushboolean(L, o_dlg_line && o_dlg_choices && o_line_panel && o_choice_panel);
    return 1;
}
// hud.dialog_select(номер с 1) — выбрать вариант (как F1, F2…), hud.dialog_skip() — пропустить реплику
typedef void (__cdecl *IntArg_t)(int);
int l_dialog_select(lua_State* L) {
    static IntArg_t sel = (IntArg_t)plat::proc_address("game.dll", "?dlgSelectItem@@YAXH@Z");
    if (!sel) return luaL_error(L, "hud.dialog_select: game.dll!dlgSelectItem не найдена");
    sel((int)luaL_checkinteger(L, 1) - 1);
    return 0;
}
// hud.dialog_cancel() — Esc в разговоре, как у игры: game.dll!dlgCancelKeyPressed (прерывает, если разговор не
// обязательный — [0x621421EC] = 0; обязательный Esc не прерывает и у игры). Игра сама получает Esc только без
// захвата ввода модом, поэтому окно диалога мода зовёт её само.
int l_dialog_cancel(lua_State* L) {
    static Void_t cancel = (Void_t)plat::proc_address("game.dll", "?dlgCancelKeyPressed@@YAXXZ");
    if (!cancel) return luaL_error(L, "hud.dialog_cancel: game.dll!dlgCancelKeyPressed не найдена");
    cancel();
    return 0;
}
int l_dialog_skip(lua_State* L) {
    static Void_t skip = (Void_t)plat::proc_address("game.dll", "?dlgSkip@@YAXXZ");
    if (!skip) return luaL_error(L, "hud.dialog_skip: game.dll!dlgSkip не найдена");
    skip();
    return 0;
}

// Прямоугольник миникарты игры на экране (и в захваченной картинке): x, y, w, h
int l_minimap_rect(lua_State* L) {
    float w = (float)gfx::screen_width();
    lua_pushnumber(L, w - 7.0f - 255.0f); lua_pushnumber(L, 132.0f - 127.5f);
    lua_pushnumber(L, 255); lua_pushnumber(L, 255);
    return 4;
}

} // namespace

bool install() {
    uintptr_t exe = (uintptr_t)GetModuleHandleA(nullptr);
    uintptr_t a = exe + 0x4B740;
    if (bytes_match(a, "A1 ?? ?? ?? ?? 53 8B 5C 24 08 F6 C3 40") && bp::compat::hook_target("xenus.exe","@hud_set",a)) {
        uint32_t p = 0;
        plat::safe_read(a + 1, &p, 4);
        g_mask = (volatile int*)(uintptr_t)p;
        if (MH_CreateHook((void*)a, (void*)&h_set, (void**)&o_set) == MH_OK && bp::mh::enable((void*)a) == MH_OK) {
            g_set_addr = a;
            logf("hud: HUD_SetElements перехвачена (%p), маска в %p", (void*)a, (void*)g_mask);
        } else { o_set = nullptr; log_line("hud: не удалось перехватить HUD_SetElements"); }
    } else log_line("hud: HUD_SetElements не найдена по ожидаемым байтам (другая сборка Xenus.exe?)");

    uintptr_t c = exe + 0x54D8E;
    if (bytes_match(c, "38 1D ?? ?? ?? ?? 0F 85")) {
        uint32_t p = 0;
        plat::safe_read(c + 2, &p, 4);
        g_drawflag = (volatile uint8_t*)(uintptr_t)p;
        logf("hud: флаг отрисовки HUD в %p", (void*)g_drawflag);
    } else log_line("hud: флаг отрисовки HUD не найден (другая сборка Xenus.exe?)");

    uintptr_t lg = plat::proc_address("game.dll", "logAddMessage");
    if (lg && bp::compat::hook_target("game.dll","logAddMessage",lg) && bytes_match(lg, "A1 ?? ?? ?? ?? 8B 04 C5")) {
        if (MH_CreateHook((void*)lg, (void*)&h_log, (void**)&o_log) == MH_OK && bp::mh::enable((void*)lg) == MH_OK)
            logf("hud: logAddMessage перехвачена (%p)", (void*)lg);
        else o_log = nullptr;
    } else log_line("hud: logAddMessage не найдена по ожидаемым байтам");
    find_objects();

    uintptr_t cp = exe + 0x31410, mm = exe + 0x47C80;
    if (bp::compat::hook_target("xenus.exe","@hud_compass",cp) && bytes_match(cp, "A1 ?? ?? ?? ?? 81 EC A0 00 00 00 F6 C4 20") &&
        MH_CreateHook((void*)cp, (void*)&h_compass, (void**)&o_compass) == MH_OK && bp::mh::enable((void*)cp) == MH_OK)
        logf("hud: компас перехвачен (%p)", (void*)cp);
    else { o_compass = nullptr; log_line("hud: функция компаса не найдена (другая сборка Xenus.exe?)"); }
    uintptr_t sg = exe + 0x1C0F0;
    if (bp::compat::hook_target("xenus.exe","@hud_signal",sg) && bytes_match(sg, "A1 ?? ?? ?? ?? 85 C0 0F 84 ?? ?? ?? ?? F6 05 ?? ?? ?? ?? 09 0F 85") &&
        MH_CreateHook((void*)sg, (void*)&h_signal, (void**)&o_signal) == MH_OK && bp::mh::enable((void*)sg) == MH_OK)
        logf("hud: значок фракции перехвачен (%p)", (void*)sg);
    else { o_signal = nullptr; log_line("hud: функция значка фракции не найдена (другая сборка Xenus.exe?)"); }
    if (bp::compat::hook_target("xenus.exe","@hud_minimap",mm) && bytes_match(mm, "55 8B EC 83 E4 F8 B8 80 24 00 00 E8") &&
        MH_CreateHook((void*)mm, (void*)&h_minimap, (void**)&o_minimap) == MH_OK && bp::mh::enable((void*)mm) == MH_OK)
        logf("hud: миникарта перехвачена (%p)", (void*)mm);
    else { o_minimap = nullptr; log_line("hud: функция миникарты не найдена (другая сборка Xenus.exe?)"); }
    struct { uintptr_t at; const char* sig; void* hook; void** orig; const char* what; } dlg_hooks[] = {
        { exe + 0x4C2C0, "81 EC 88 00 00 00 56 8B B4 24 90 00 00 00 8B 46 04 85 C0 0F", (void*)&h_dlg_line, (void**)&o_dlg_line, "реплика" },
        { exe + 0x4BBD0, "81 EC 80 00 00 00 53 55 56 57 BE ?? ?? ?? ?? 90 BF 05 00 00", (void*)&h_dlg_choices, (void**)&o_dlg_choices, "варианты" },
        { exe + 0x3ADF0, "55 8B EC 83 E4 F8 B8 0C 24 00 00 E8 ?? ?? ?? ?? 8A 45 08 8B", (void*)&h_line_panel, (void**)&o_line_panel, "панель реплики" },
        { exe + 0x2C620, "55 8B EC 83 E4 F8 B8 24 24 00 00 E8 ?? ?? ?? ?? 8A 45 08 8B", (void*)&h_choice_panel, (void**)&o_choice_panel, "панель вариантов" },
    };
    for (auto& d : dlg_hooks) {
        if (bytes_match(d.at, d.sig) && bp::compat::hook_target("xenus.exe","@hud_dialog",d.at) && MH_CreateHook((void*)d.at, d.hook, d.orig) == MH_OK && bp::mh::enable((void*)d.at) == MH_OK)
            logf("hud: диалог — %s перехвачена (%p)", d.what, (void*)d.at);
        else { *d.orig = nullptr; logf("hud: диалог — %s не найдена (другая сборка Xenus.exe?)", d.what); }
    }
    if (bytes_match(exe + 0x48410, "56 6A 02 E8")) p_line_hide = (Void_t)(exe + 0x48410);
    if (bytes_match(exe + 0x18F70, "53 56 6A 3B E8")) p_choice_hide = (Void_t)(exe + 0x18F70);
    uintptr_t am = exe + 0x560D9;
    if (bytes_match(am, "8B 84 24 DC 02 00 00 8A 48 04 88 0D ?? ?? ?? ?? 8B 50 08 89 15")) {
        uint32_t c = 0, r = 0;
        plat::safe_read(am + 12, &c, 4);
        plat::safe_read(am + 21, &r, 4);
        g_ammo_clip = (volatile uint8_t*)(uintptr_t)c;
        g_ammo_rest = (volatile int*)(uintptr_t)r;
        logf("hud: патроны в %p / %p", (void*)g_ammo_clip, (void*)g_ammo_rest);
    } else log_line("hud: счётчик патронов не найден (другая сборка Xenus.exe?)");
    // окно инвентаря: HUD_ShowInventory (экспорт) и закрытие (ищем по записи -1 в ту же ячейку вкладки)
    uintptr_t si = plat::proc_address(nullptr, "?HUD_ShowInventory@@YAXHH@Z");
    if (si && bp::compat::hook_target("xenus.exe","?HUD_ShowInventory@@YAXHH@Z",si) && bytes_match(si, "53 56 8B 74 24 0C 57 6A 01 89 35")) {
        uint32_t tab = 0;
        plat::safe_read(si + 11, &tab, 4);
        g_inv_tab = (volatile int*)(uintptr_t)tab;
        uint8_t pat[10] = { 0xC7, 0x05, 0, 0, 0, 0, 0xFF, 0xFF, 0xFF, 0xFF };
        memcpy(pat + 2, &tab, 4);
        auto* dos = (IMAGE_DOS_HEADER*)exe;
        auto* nt = (IMAGE_NT_HEADERS*)(exe + dos->e_lfanew);
        uintptr_t end = exe + nt->OptionalHeader.SizeOfImage - 16;
        for (uintptr_t a = exe + 0x1000; a < end && !p_hideinv; ++a) {
            uint8_t b[10];
            if (!plat::safe_read(a, b, 10) || memcmp(b, pat, 10) != 0) continue;
            // начало функции: после выравнивания int3 (CC) перед ней
            for (uintptr_t f = a; f > a - 0x200; --f) {
                uint8_t prev = 0;
                plat::safe_read(f - 1, &prev, 1);
                if (prev == 0xCC) { if (bytes_match(f, "53 68")) p_hideinv = (HideInv_t)f; break; }
            }
        }
        uintptr_t tb = exe + 0x4C440;
        if (bp::compat::hook_target("xenus.exe","@hud_tab",tb) && bytes_match(tb, "A0 20 54 56 5B 0F B6 C8 83 F9 05 0F 87") &&
            MH_CreateHook((void*)tb, (void*)&h_tabbuild, (void**)&o_tabbuild) == MH_OK && bp::mh::enable((void*)tb) == MH_OK)
            logf("hud: построение вкладки окна перехвачено (%p)", (void*)tb);
        else { o_tabbuild = nullptr; log_line("hud: построение вкладки окна не найдено (другая сборка Xenus.exe?)"); }
        uintptr_t tx = exe + 0x57088;
        if (bytes_match(tx, "C6 05 ?? ?? ?? ?? 01 89 1D ?? ?? ?? ?? E8 ?? ?? ?? ?? 53 6A 05 E8")) {
            uint32_t p = 0;
            plat::safe_read(tx + 2, &p, 4);
            g_taxi_flag = (volatile uint8_t*)(uintptr_t)p;
            logf("hud: режим такси окна — байт %p", (void*)g_taxi_flag);
        } else log_line("hud: режим такси окна не найден (другая сборка Xenus.exe?) — такси может открыть окно мода");
        if (MH_CreateHook((void*)si, (void*)&h_showinv, (void**)&o_showinv) == MH_OK && bp::mh::enable((void*)si) == MH_OK)
            logf("hud: окно инвентаря перехвачено (%p), вкладка в %p, закрытие %p", (void*)si, (void*)g_inv_tab, (void*)p_hideinv);
        else o_showinv = nullptr;
    } else log_line("hud: HUD_ShowInventory не найдена по ожидаемым байтам");
    uintptr_t gd = (uintptr_t)GetModuleHandleA("game.dll");
    uintptr_t ts = plat::proc_address("game.dll", "tutorialShow");
    if (ts && bp::compat::hook_target("game.dll","tutorialShow",ts) && bytes_match(ts, "B8 00 10 00 00 E8 ?? ?? ?? ?? A1 ?? ?? ?? ?? 85 C0 75 09 33 C0 81 C4 00 10 00 00 C3 A0 ?? ?? ?? ?? 56 33 D2 84 C0 57 74 41 8B BC 24 0C 10 00 00 8B 35 ?? ?? ?? ?? B9")
        && bytes_match(ts + 0x87, "E8")) {
        uint32_t en = 0, ft = 0, tbl = 0; int32_t rel = 0;
        plat::safe_read(ts + 0xB, &en, 4);
        plat::safe_read(ts + 0x32, &ft, 4);          // адрес ячейки импорта DrawFrameTime
        plat::safe_read(ts + 0x37, &tbl, 4);
        plat::safe_read(ts + 0x88, &rel, 4);
        uint32_t ftp = 0;
        plat::safe_read(ft, &ftp, 4);
        g_tut_enabled = (volatile int*)(uintptr_t)en;
        g_frame_time = (volatile float*)(uintptr_t)ftp;
        g_tut_tbl = tbl;
        p_tut_text = (TutText_t)(ts + 0x87 + 5 + rel);
        if (MH_CreateHook((void*)ts, (void*)&h_tut, (void**)&o_tut) == MH_OK && bp::mh::enable((void*)ts) == MH_OK)
            logf("hud: подсказки (tutorialShow) перехвачены (%p)", (void*)ts);
        else o_tut = nullptr;
    } else log_line("hud: tutorialShow не найдена по ожидаемым байтам");
    if (gd && bytes_match(gd + 0x13284, "8B 0D ?? ?? ?? ?? B8 01 00 00 00 2B C1 A3")) {
        uint32_t p = 0;
        plat::safe_read(gd + 0x13286, &p, 4);
        g_minimap_mode = (volatile int*)(uintptr_t)p;
        logf("hud: режим миникарты (Tab) в %p", (void*)g_minimap_mode);
    } else log_line("hud: переключатель миникарты не найден (другая сборка game.dll?)");
    return o_set != nullptr;
}

void reset() {
    // новое состояние Lua: всё, что прятали моды, возвращаем
    if (g_hidden) show_bits(g_hidden);
    if (g_we_hid_all && g_drawflag) { uint8_t v = 0; plat::safe_write((uintptr_t)g_drawflag, &v, 1); g_we_hid_all = false; }
    g_suppress_msgs = false;
    memset(bp_hud_hidden_ids, 0, sizeof(bp_hud_hidden_ids));
    g_hide_compass = false; g_hide_minimap = false; g_capture_minimap = false; g_hide_signal = false;
    g_force_minimap = -1;
    g_core_hid_frame = false;
    remove_own_objects();
    g_tut_override = false; g_tut_once = false;
    g_tut_blocked_n = 0;
    g_dlg_override = false;
    g_inv_override = 0;
    g_taxi_override = false;
    { std::lock_guard<std::mutex> l(g_inv_mu); g_inv_events.clear(); }
}

void dispatch() {
    if (g_objs && !g_patch_tried) patch_draw_loop();     // из потока игры: цикл рисования сейчас не идёт
    log_screen_changes();
    int f = g_force_minimap;
    if (f >= 0 && g_minimap_mode && *g_minimap_mode != f) *g_minimap_mode = f;   // Tab не переключает
    std::vector<DlgEvent> dlg;
    { std::lock_guard<std::mutex> l(g_dlg_mu); dlg.swap(g_dlg); }
    for (const DlgEvent& e : dlg) {
        if (e.choices)
            LuaHost::get().fire_event_args("dialog_choices", [&e](lua_State* L) {
                lua_createtable(L, (int)e.texts.size(), 0);
                for (size_t i = 0; i < e.texts.size(); ++i) { lua_pushlstring(L, e.texts[i].data(), e.texts[i].size()); lua_rawseti(L, -2, (lua_Integer)i + 1); }
                lua_pushinteger(L, e.sid);
                lua_pushboolean(L, e.mode != 0);
                return 3;
            });
        else
            LuaHost::get().fire_event_args("dialog_line", [&e](lua_State* L) {
                if (e.texts.empty()) lua_pushstring(L, ""); else lua_pushlstring(L, e.texts[0].data(), e.texts[0].size());
                lua_pushinteger(L, e.sid);
                return 2;
            });
    }
    std::vector<InvEvent> inv;
    { std::lock_guard<std::mutex> l(g_inv_mu); inv.swap(g_inv_events); }
    for (const InvEvent& e : inv)
        if (e.tab == kTaxiEvent) LuaHost::get().fire_event_args("taxi_open", [](lua_State*) { return 0; });
        else LuaHost::get().fire_event_args("inventory_open", [&e](lua_State* L) {
            lua_pushinteger(L, e.tab);
            lua_pushinteger(L, e.arg);
            return 2;
        });
    std::vector<Tut> tuts;
    { std::lock_guard<std::mutex> l(g_tut_mu); tuts.swap(g_tuts); }
    for (const Tut& t : tuts)
        LuaHost::get().fire_event_args("tutorial", [&t](lua_State* L) {
            lua_pushinteger(L, t.id);
            lua_pushlstring(L, t.text.data(), t.text.size());
            return 2;
        });
    std::vector<Msg> msgs;
    { std::lock_guard<std::mutex> l(g_msg_mu); msgs.swap(g_msgs); }
    for (const Msg& m : msgs)
        LuaHost::get().fire_event_args("hudmessage", [&m](lua_State* L) {
            lua_pushlstring(L, m.text.data(), m.text.size());
            lua_pushinteger(L, m.flags);
            return 2;
        });
}

void open_lua(lua_State* L) {
    reset();
    static const luaL_Reg fns[] = {
        { "available", l_available }, { "mask", l_mask }, { "requested", l_requested }, { "hidden", l_hidden },
        { "hide", l_hide }, { "show", l_show }, { "set_visible", l_set_visible }, { "visible", l_visible },
        { "suppress_messages", l_suppress_messages }, { "message", l_message },
        { "objects", l_objects }, { "hide_object", l_hide_object }, { "show_object", l_show_object },
        { "object_hidden", l_object_hidden }, { "hidden_objects", l_hidden_objects }, { "object_exists", l_object_exists }, { "game_menu", l_game_menu }, { "screen_bits", l_screen_bits }, { "gameplay", l_gameplay }, { "screen", l_screen },
        { "show_all_objects", l_show_all_objects }, { "objects_available", l_objects_available },
        { "compass_available", l_compass_available }, { "set_compass", l_set_compass }, { "compass", l_compass },
        { "set_faction_signal", l_set_faction_signal }, { "faction_signal", l_faction_signal },
        { "set_minimap", l_set_minimap }, { "minimap", l_minimap }, { "minimap_mode", l_minimap_mode },
        { "capture_minimap", l_capture_minimap }, { "minimap_rect", l_minimap_rect },
        { "override_tutorial", l_override_tutorial },
        { "block_tutorial", l_block_tutorial }, { "block_all_tutorials", l_block_all_tutorials },
        { "override_inventory", l_override_inventory }, { "show_inventory", l_show_inventory },
        { "hide_inventory", l_hide_inventory }, { "inventory_tab", l_inventory_tab },
        { "override_dialog", l_override_dialog }, { "dialog_select", l_dialog_select }, { "dialog_skip", l_dialog_skip }, { "dialog_cancel", l_dialog_cancel }, { "taxi_window", l_taxi_window }, { "override_taxi", l_override_taxi },
        { "ammo", l_ammo }, { "item_model", l_item_model }, { "add_model", l_add_model }, { "remove_model", l_remove_model },
        { nullptr, nullptr } };
    lua_newtable(L);
    luaL_setfuncs(L, fns, 0);
    lua_setglobal(L, "hud");
    // ui.screen() / ui.gameplay(): по ним ядро решает, звать ли love.draw модов
    lua_getglobal(L, "ui");
    if (lua_istable(L, -1)) {
        lua_pushcfunction(L, l_screen);   lua_setfield(L, -2, "screen");
        lua_pushcfunction(L, l_gameplay); lua_setfield(L, -2, "gameplay");
    }
    lua_pop(L, 1);
}

void shutdown() { reset(); unpatch_draw_loop(); }

void note_frame(bool game_frame) { if (game_frame) g_menu_frames = 0; else ++g_menu_frames; }

} // namespace hud
} // namespace bp

// Из вставки в цикле рисования HUD: один раз за кадр, до первого объекта — слой модов «под HUD»
extern "C" void __cdecl bp_hud_before_draw() { bp::gfx::render_under_hud(); }
