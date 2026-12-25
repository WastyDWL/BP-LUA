#include "hooks.h"
#include "game_tex.h"
#include "hook_stubs.h"
#include "config.h"
#include "gfx.h"
#include "hud.h"
#include "pose.h"
#include "ai.h"
#include "combat.h"
#include "nav.h"
#include "net_lua.h"
#include "rescache.h"
#include "frontend.h"
#include "aseq.h"
#include "plrhook.h"
#include "gameblock.h"
#include "clguard.h"
#include "ragdoll.h"
#include "log.h"
#include "lua_bindings.h"
#include "platform.h"
#include "MinHook.h"
#include "mh_batch.h"
#include "lua.h"
#include "lauxlib.h"
#include <intrin.h>

#include <algorithm>
#include <atomic>
#include <cstdlib>
#include <cstring>
#include <mutex>
#include <string>
#include <vector>

// ------------------------------------------------------------------ состояние хуков
namespace {
bp::Config g_cfg_copy;
std::atomic<int> g_calls_frame{0}, g_calls_launch{0}, g_calls_load{0}, g_calls_save{0}, g_calls_con{0}, g_calls_kill{0},
                 g_calls_car_use{0}, g_calls_dealer{0}, g_calls_create{0};

void log_first(std::atomic<int>& counter, const char* name) {
    int n = ++counter;
    if (n <= g_cfg_copy.log_first_calls)
        bp::logf("хук %s: вызов #%d из потока %u", name, n, (unsigned)bp::plat::thread_id());
}
// ------------------------------------------------------------------ убийства
// game.dll!hpObjectDestroyed(DWORD type, short sid, short extra, int weapon) начисляет игроку опыт за убитого.
// Её вызывают MakeAllDeadActions всех классов (t_npc, t_dog, t_car, t_helicopter...) только при
// victim+0xB00 == 9, т.е. когда последний урон нанёс игрок. Событие Lua "kill" отдаём на следующем кадре,
// чтобы моды не меняли игру посреди обработки чужой смерти.
struct KillInfo { uint32_t type; int sid; int extra; int weapon; };
std::mutex g_kill_mu;
std::vector<KillInfo> g_kills;

typedef void (__cdecl *ObjDestroyed_t)(unsigned long, short, short, int);
ObjDestroyed_t g_orig_objdestroyed = nullptr;

void __cdecl hook_objdestroyed(unsigned long type, short sid, short extra, int weapon) {
    log_first(g_calls_kill, "hpObjectDestroyed");
    {
        std::lock_guard<std::mutex> l(g_kill_mu);
        if (g_kills.size() < 256) g_kills.push_back({ (uint32_t)type, sid, extra, weapon });
    }
    g_orig_objdestroyed(type, sid, extra, weapon);
}

// ------------------------------------------------------------------ попадания
// game.dll!t_player::shot(ushort, ushort, float* const, float* const, float, short, short, short) (0x6206D080,
// thiscall, ret 0x20) — попадание по персонажу. 7-й аргумент — часть тела (индекс здоровья +0x10104: 4, 5 — жизненно
// важные), по 4-му (x, z) игра считает сторону удара. Запоминаем для рагдолла (bp::ragdoll::on_shot).
typedef void (__fastcall *Shot_t)(void*, void*, unsigned short, unsigned short, float*, float*, float, short, short, short);
// у каждого класса свой shot: t_player — по Солу, t_npc — прохожие (enpc), t_mhitman — бойцы (mhtm)
Shot_t g_orig_shot_player = nullptr, g_orig_shot_npc = nullptr, g_orig_shot_mhitman = nullptr, g_orig_shot_robot = nullptr;
std::atomic<int> g_calls_shot{ 0 };
void record_shot(void* self, unsigned short a1, unsigned short a2, float* a3, float* a4, float a5, short a6, short a7, short a8) {
    log_first(g_calls_shot, "shot");
    try {
        bp::ragdoll::Shot s = {};
        int16_t id = -1;
        bp::plat::safe_read((uintptr_t)self + 0x14, &id, 2);
        s.victim = id; s.part = a7; s.power = a5;
        if (a3) bp::plat::safe_read((uintptr_t)a3, s.a, 12);
        if (a4) bp::plat::safe_read((uintptr_t)a4, s.b, 12);
        s.arg1 = a1; s.arg2 = a2; s.arg6 = a6; s.arg8 = a8;
        bp::ragdoll::on_shot(s);
    } catch (...) { bp::log_line("исключение C++ в shot"); }
}
// жив до попадания, мёртв после (+0x938 == 10) — смерть от этого попадания: рагдолл сразу (до анимации смерти)
void after_shot(void* self, int state_before) {
    try {
        int state = 0; int16_t id = -1; uint8_t weapon = 0;
        bp::plat::safe_read((uintptr_t)self + 0x938, &state, 4);
        if (state_before == 10 || state != 10) return;
        bp::plat::safe_read((uintptr_t)self + 0x14, &id, 2);
        bp::plat::safe_read((uintptr_t)self + 0xB01, &weapon, 1);
        bp::ragdoll::on_death(id, weapon);
    } catch (...) { bp::log_line("исключение C++ в after_shot"); }
}
// Lua-событие "hit" после попадания: { victim, part (5 голова, 4 торс, 0..3 конечности), shooter, by_player,
// killed (жив до — мёртв после), distance (см) }. Поток игры, синхронно — для хит-маркеров и т.п.
void hit_event(void* self, int state_before, short part, short shooter, float distance) {
    try {
        int state = 0; int16_t id = -1;
        bp::plat::safe_read((uintptr_t)self + 0x938, &state, 4);
        bp::plat::safe_read((uintptr_t)self + 0x14, &id, 2);
        typedef int (__cdecl *Focus_t)(int);
        static Focus_t focus = (Focus_t)bp::plat::proc_address("vital.dll", "clGetFocus");
        int pid = focus ? (short)focus(10) : -1;
        bool killed = state_before != 10 && state == 10;
        bp::LuaHost::get().fire_event_table("hit", [&](lua_State* L) {
            lua_pushinteger(L, id); lua_setfield(L, -2, "victim");
            lua_pushinteger(L, part); lua_setfield(L, -2, "part");
            lua_pushinteger(L, shooter); lua_setfield(L, -2, "shooter");
            lua_pushboolean(L, shooter == pid && pid >= 0); lua_setfield(L, -2, "by_player");
            lua_pushboolean(L, killed); lua_setfield(L, -2, "killed");
            lua_pushnumber(L, distance); lua_setfield(L, -2, "distance");
        }, nullptr);
    } catch (...) { bp::log_line("исключение C++ в hit_event"); }
}
#define BP_SHOT_HOOK(name, orig, death) \
    void __fastcall name(void* self, void* edx, unsigned short a1, unsigned short a2, float* a3, float* a4, float a5, \
                         short a6, short a7, short a8) { \
        record_shot(self, a1, a2, a3, a4, a5, a6, a7, a8); \
        int before = 0; bp::plat::safe_read((uintptr_t)self + 0x938, &before, 4); \
        orig(self, edx, a1, a2, a3, a4, a5, a6, a7, a8); \
        if (death) after_shot(self, before); \
        hit_event(self, before, a6, a8, a5); \
    }
BP_SHOT_HOOK(hook_shot_player, g_orig_shot_player, false)   // Сол — пока без рагдолла
BP_SHOT_HOOK(hook_shot_npc, g_orig_shot_npc, true)
BP_SHOT_HOOK(hook_shot_mhitman, g_orig_shot_mhitman, true)
BP_SHOT_HOOK(hook_shot_robot, g_orig_shot_robot, true)        // солдаты ('robo')

// game.dll!t_car::shot (0x62031910, thiscall, ret 0x20, аргументы как у t_player::shot) — попадание по машине:
// прочность +0x934 -= множитель(тип оружия, класс машины +0x10F8) — без случайности; <= 0 — пожар (+0xC78 |= 0x4000,
// таймер +0x10B8), затем взрыв; попадание по сидящему внутри — его vfunc +0x90 (bmGetHitPoint). Lua-событие
// "car_shot" {car, weapon, a2, x, y, z, dx, dy, dz, dist, part, by_player, shooter} — ДО попадания, ev.cancel = true —
// не применять (мультиплеер: урон по машине сервера решает сервер). carshot.apply(машина, …те же…) — применить
// родным кодом мимо события (так клиенты применяют DAMAGE сервера).
Shot_t g_orig_shot_car = nullptr;
std::atomic<int> g_calls_shot_car{ 0 };
// событие "car_shot" (любая техника: машина, вертолёт, самолёт, катер, танк, ЗРК, ЗСУ) — true: отменить попадание
bool fire_car_shot(void* self, unsigned short a1, unsigned short a2, float* a3, float* a4, float a5, short a6, short a7,
                   short a8) {
    bool cancel = false;
    try {
        float o[3] = {}, d[3] = {};
        if (a3) bp::plat::safe_read((uintptr_t)a3, o, 12);
        if (a4) bp::plat::safe_read((uintptr_t)a4, d, 12);
        int16_t id = -1;
        bp::plat::safe_read((uintptr_t)self + 0x14, &id, 2);
        cancel = bp::LuaHost::get().fire_event_cancelable("car_shot", [&](lua_State* L) {
            lua_pushinteger(L, id);    lua_setfield(L, -2, "car");
            lua_pushinteger(L, a1);    lua_setfield(L, -2, "weapon");
            lua_pushinteger(L, a2);    lua_setfield(L, -2, "a2");
            lua_pushnumber(L, o[0]);   lua_setfield(L, -2, "x");
            lua_pushnumber(L, o[1]);   lua_setfield(L, -2, "y");
            lua_pushnumber(L, o[2]);   lua_setfield(L, -2, "z");
            lua_pushnumber(L, d[0]);   lua_setfield(L, -2, "dx");
            lua_pushnumber(L, d[1]);   lua_setfield(L, -2, "dy");
            lua_pushnumber(L, d[2]);   lua_setfield(L, -2, "dz");
            lua_pushnumber(L, a5);     lua_setfield(L, -2, "dist");
            lua_pushinteger(L, a6);    lua_setfield(L, -2, "part");
            lua_pushinteger(L, a7);    lua_setfield(L, -2, "by_player");
            lua_pushinteger(L, a8);    lua_setfield(L, -2, "shooter");
        });
    } catch (...) { bp::log_line("исключение C++ в car_shot"); }
    return cancel;
}
void __fastcall hook_shot_car(void* self, void* edx, unsigned short a1, unsigned short a2, float* a3, float* a4, float a5,
                              short a6, short a7, short a8) {
    log_first(g_calls_shot_car, "t_car::shot");
    if (!fire_car_shot(self, a1, a2, a3, a4, a5, a6, a7, a8)) g_orig_shot_car(self, edx, a1, a2, a3, a4, a5, a6, a7, a8);
}
// vital.dll!svNewFrame (0x55042040, void()) — кадр серверной половины: в clDrawFrameEnd идёт ПОСЛЕ wldNewFrame
// (физика: твёрдые тела, столкновения) и до отрисовки; здесь сущности заполняют сетевые таблицы, из которых
// клиентские копии (cl_ent, их видно на экране) берут положение. Lua-событие "sv_frame" — до svNewFrame: поставить
// то, что должно быть видно в этом кадре, уже после физики (мультиплеер: машины других клиентов — точно по сети,
// без отскока от столкновения в своей физике).
typedef void (__cdecl *Void_fn)();
Void_fn g_orig_sv_frame = nullptr;
void __cdecl hook_sv_frame() {
    try {
        bp::LuaHost::get().fire_event_args("sv_frame", [](lua_State*) { return 0; });
    } catch (...) { bp::log_line("исключение C++ в sv_frame"); }
    g_orig_sv_frame();
}

// «Машина игрока»: t_car::shot и t_car::Explode сравнивают clGetFocus(4) (техника Сола) с номером машины — у своей
// машины игра режет урон (множитель 0x620F7910 вместо 0x620F79E8) и с шансом frand отменяет прокол колеса (часть
// -> 0, 0x62031AA0). В мультиплеере урон от ДРУГОГО игрока применяет синхронизатор — часто водитель этой машины, и
// защита срабатывала против чужой стрельбы (урон ~0.01, колёса не пробивались). Пока carshot.apply / explode
// применяют чужое попадание (g_foreign_car = номер машины), clGetFocus(4), вызванная из самих t_car::shot / Explode
// (адрес возврата в их коде), отвечает «не эта машина» — дальше обычная ветка игры. Вложенные вызовы (попадание по
// водителю и т.п.) получают настоящий ответ.
typedef int (__cdecl *Focus_t)(int);
Focus_t g_orig_focus = nullptr;
volatile int g_foreign_car = -1;
typedef void (__fastcall *CarExplode_t)(void*, void*, float*, float, short, short, int);
// Техника, у которой урон синхронизирует мультиплеер: shot и Explode класса (одна сигнатура с t_car), их границы в
// game.dll (RVA, до следующего экспорта) — для защиты «своей техники» (hook_focus). t_tank и t_newtank — одни функции.
struct VehClass {
    const char* label; uint32_t fcc1, fcc2; const char* shot_sym; const char* expl_sym;
    uint32_t shot_from, shot_to, expl_from, expl_to;
    Shot_t shot; CarExplode_t expl;
};
VehClass g_veh[] = {
    { "t_car", 0x65636172u, 0, "?shot@t_car@@UAEXGGQAM0MFFF@Z", "?Explode@t_car@@UAEXQAMMFFH@Z",
      0x31910, 0x31E22, 0x31F20, 0x32455, nullptr, nullptr },
    { "t_helicopter", 0x6568656Cu, 0, "?shot@t_helicopter@@UAEXGGQAM0MFFF@Z", "?Explode@t_helicopter@@UAEXQAMMFFH@Z",
      0x43EA0, 0x44220, 0x40D40, 0x40F80, nullptr, nullptr },
    { "t_plane", 0x65706C6Eu, 0, "?shot@t_plane@@UAEXGGQAM0MFFF@Z", "?Explode@t_plane@@UAEXQAMMFFH@Z",
      0x61E60, 0x620E0, 0x5FE30, 0x60000, nullptr, nullptr },
    { "t_ship", 0x65736870u, 0, "?shot@t_ship@@UAEXGGQAM0MFFF@Z", "?Explode@t_ship@@UAEXQAMMFFH@Z",
      0x88A30, 0x88C30, 0x86800, 0x86BE0, nullptr, nullptr },
    { "t_tank", 0x65746E6Bu, 0x6E746E6Bu, "?shot@t_newtank@@UAEXGGQAM0MFFF@Z", "?Explode@t_newtank@@UAEXQAMMFFH@Z",
      0x55980, 0x55A60, 0x90C70, 0x90EC0, nullptr, nullptr },
    { "t_sam", 0x6573616Du, 0, "?shot@t_sam@@UAEXGGQAM0MFFF@Z", "?Explode@t_sam@@UAEXQAMMFFH@Z",
      0x81270, 0x81370, 0x82020, 0x82200, nullptr, nullptr },
    { "t_vulcan", 0x6576756Cu, 0, "?shot@t_vulcan@@UAEXGGQAM0MFFF@Z", "?Explode@t_vulcan@@UAEXQAMMFFH@Z",
      0x96660, 0x967E0, 0x971B0, 0x973C0, nullptr, nullptr },
};
constexpr int kVehClasses = sizeof(g_veh) / sizeof(g_veh[0]);
// класс техники сущности (по FourCC +8) | nullptr
VehClass* veh_class_of(void* ent) {
    uint32_t type = 0;
    if (!ent || !bp::plat::safe_read((uintptr_t)ent + 8, &type, 4)) return nullptr;
    for (auto& c : g_veh) if (type == c.fcc1 || (c.fcc2 && type == c.fcc2)) return &c;
    return nullptr;
}
int __cdecl hook_focus(int kind) {
    int r = g_orig_focus(kind);
    if (kind == 4 && g_foreign_car >= 0 && (short)r == g_foreign_car) {
        static uintptr_t game = (uintptr_t)GetModuleHandleA("game.dll");
        uintptr_t ra = (uintptr_t)_ReturnAddress() - game;
        for (auto& c : g_veh)
            if ((ra >= c.shot_from && ra < c.shot_to) || (ra >= c.expl_from && ra < c.expl_to)) return -1;
    }
    return r;
}
struct ForeignCar {
    explicit ForeignCar(void* car, bool on) {
        if (!on) return;
        int16_t id = -1;
        bp::plat::safe_read((uintptr_t)car + 0x14, &id, 2);
        g_foreign_car = id;
    }
    ~ForeignCar() { g_foreign_car = -1; }
};

// carshot.apply(машина, оружие, a2, x, y, z, dx, dy, dz, расстояние, часть, игрок, стрелок[, чужое]) — t_car::shot без
// события; чужое = true — попадание другого игрока (защита «машины игрока» не действует, см. hook_focus)
int l_carshot_apply(lua_State* L) {
    void* car = (void*)(uintptr_t)luaL_checkinteger(L, 1);
    VehClass* vc = veh_class_of(car);
    if (!vc) return luaL_argerror(L, 1, "не техника (ecar, ehel, epln, eshp, etnk, esam, evul)");
    if (!vc->shot) { lua_pushboolean(L, 0); return 1; }
    float o[3] = { (float)luaL_checknumber(L, 4), (float)luaL_checknumber(L, 5), (float)luaL_checknumber(L, 6) };
    float d[3] = { (float)luaL_checknumber(L, 7), (float)luaL_checknumber(L, 8), (float)luaL_checknumber(L, 9) };
    ForeignCar fc(car, lua_toboolean(L, 14) != 0);
    vc->shot(car, nullptr, (unsigned short)luaL_checkinteger(L, 2), (unsigned short)luaL_optinteger(L, 3, 0), o, d,
                    (float)luaL_checknumber(L, 10), (short)luaL_checkinteger(L, 11), (short)luaL_optinteger(L, 12, 0),
                    (short)luaL_optinteger(L, 13, 0));
    lua_pushboolean(L, 1);
    return 1;
}
// game.dll!t_car::Explode(float* точка, float сила, short стрелял_игрок, short стрелок, int) — thiscall, ret 0x14
// (0x62031F20): урон по машине от взрыва (ракета, граната — doCreateExplosion зовёт Explode у всех рядом):
// +0xAFD = стрелял_игрок, +0xAFE = стрелок, толчок AddImpulse, прочность +0x934 (смертельный — -1 и взрыв машины
// svCreateEntity), флаги пожара +0xC78. Lua-событие "car_explode" {car, x, y, z, power, by_player, shooter, flag} —
// ДО, ev.cancel = true — не применять; carshot.explode(машина, x, y, z, сила, игрок, стрелок, флаг) — мимо события.
CarExplode_t g_orig_car_explode = nullptr;
std::atomic<int> g_calls_car_explode{ 0 };
bool fire_car_explode(void* self, float* pt, float power, short byp, short shooter, int flag) {
    bool cancel = false;
    try {
        float p[3] = {};
        if (pt) bp::plat::safe_read((uintptr_t)pt, p, 12);
        int16_t id = -1;
        bp::plat::safe_read((uintptr_t)self + 0x14, &id, 2);
        cancel = bp::LuaHost::get().fire_event_cancelable("car_explode", [&](lua_State* L) {
            lua_pushinteger(L, id);       lua_setfield(L, -2, "car");
            lua_pushnumber(L, p[0]);      lua_setfield(L, -2, "x");
            lua_pushnumber(L, p[1]);      lua_setfield(L, -2, "y");
            lua_pushnumber(L, p[2]);      lua_setfield(L, -2, "z");
            lua_pushnumber(L, power);     lua_setfield(L, -2, "power");
            lua_pushinteger(L, byp);      lua_setfield(L, -2, "by_player");
            lua_pushinteger(L, shooter);  lua_setfield(L, -2, "shooter");
            lua_pushinteger(L, flag);     lua_setfield(L, -2, "flag");
        });
    } catch (...) { bp::log_line("исключение C++ в car_explode"); }
    return cancel;
}
void __fastcall hook_car_explode(void* self, void* edx, float* pt, float power, short byp, short shooter, int flag) {
    log_first(g_calls_car_explode, "t_car::Explode");
    if (!fire_car_explode(self, pt, power, byp, shooter, flag)) g_orig_car_explode(self, edx, pt, power, byp, shooter, flag);
}
// Та же пара для остальной техники (g_veh[1..]): события "car_shot" / "car_explode" (поле car — номер сущности любой
// техники), оригинал — g_veh[I].shot / expl.
std::atomic<int> g_calls_veh_shot{ 0 }, g_calls_veh_expl{ 0 };
template <int I>
void __fastcall hook_veh_shot(void* self, void* edx, unsigned short a1, unsigned short a2, float* a3, float* a4, float a5,
                              short a6, short a7, short a8) {
    log_first(g_calls_veh_shot, "техника::shot");
    if (!fire_car_shot(self, a1, a2, a3, a4, a5, a6, a7, a8)) g_veh[I].shot(self, edx, a1, a2, a3, a4, a5, a6, a7, a8);
}
template <int I>
void __fastcall hook_veh_expl(void* self, void* edx, float* pt, float power, short byp, short shooter, int flag) {
    log_first(g_calls_veh_expl, "техника::Explode");
    if (!fire_car_explode(self, pt, power, byp, shooter, flag)) g_veh[I].expl(self, edx, pt, power, byp, shooter, flag);
}
int l_carshot_explode(lua_State* L) {
    void* car = (void*)(uintptr_t)luaL_checkinteger(L, 1);
    VehClass* vc = veh_class_of(car);
    if (!vc) return luaL_argerror(L, 1, "не техника (ecar, ehel, epln, eshp, etnk, esam, evul)");
    if (!vc->expl) { lua_pushboolean(L, 0); return 1; }
    float p[3] = { (float)luaL_checknumber(L, 2), (float)luaL_checknumber(L, 3), (float)luaL_checknumber(L, 4) };
    ForeignCar fc(car, lua_toboolean(L, 9) != 0);
    vc->expl(car, nullptr, p, (float)luaL_checknumber(L, 5), (short)luaL_optinteger(L, 6, 0),
                       (short)luaL_optinteger(L, 7, 0), (int)luaL_optinteger(L, 8, 0));
    lua_pushboolean(L, 1);
    return 1;
}

// game.dll!t_virtualweapon::DoCreateBullet(short стрелок, int оружие, float* откуда, float* углы, float, int флаги)
// (0x620238C0, thiscall, ret 0x18) — пули техники (машина с пулемётом, вертолёт, самолёт, катер, танк, Вулкан) и NPC:
// 1-й — номер сущности-стрелка (sv_ent), 2-й — слово оружия (bmAdd -> t_*::shot), 4-й — углы камеры (MatrixForCamera,
// как у t_weapon), 5-й игра заменяет временем. Lua-событие "vehicle_shot" {owner, weapon, x, y, z, a, b, c}.
typedef void (__fastcall *VBullet_t)(void*, void*, short, int, float*, float*, float, int);
VBullet_t g_orig_vbullet = nullptr;
std::atomic<int> g_calls_vbullet{ 0 };
void __fastcall hook_vbullet(void* self, void* edx, short owner, int weapon, float* origin, float* ang, float f5, int flags) {
    log_first(g_calls_vbullet, "t_virtualweapon::DoCreateBullet");
    try {
        float o[3] = {}, a[3] = {};
        if (origin && ang && bp::plat::safe_read((uintptr_t)origin, o, 12) && bp::plat::safe_read((uintptr_t)ang, a, 12)) {
            bp::LuaHost::get().fire_event_table("vehicle_shot", [&](lua_State* L) {
                lua_pushinteger(L, owner);  lua_setfield(L, -2, "owner");
                lua_pushinteger(L, weapon & 0xFFFF); lua_setfield(L, -2, "weapon");
                lua_pushnumber(L, o[0]);    lua_setfield(L, -2, "x");
                lua_pushnumber(L, o[1]);    lua_setfield(L, -2, "y");
                lua_pushnumber(L, o[2]);    lua_setfield(L, -2, "z");
                lua_pushnumber(L, a[0]);    lua_setfield(L, -2, "a");
                lua_pushnumber(L, a[1]);    lua_setfield(L, -2, "b");
                lua_pushnumber(L, a[2]);    lua_setfield(L, -2, "c");
            }, nullptr);
        }
    } catch (...) { bp::log_line("исключение C++ в vehicle_shot"); }
    g_orig_vbullet(self, edx, owner, weapon, origin, ang, f5, flags);
}

// game.dll!t_car::CheckProximity (0x620336C0, thiscall, без аргументов) — машина с ИИ смотрит, кто перед ней: список
// ближних +0xB04 (номера в sv_ent); 'play' / 'enpc' спереди ближе 1200 см -> +0x10C4 = 1 (стоять, ИИ тормозит;
// +0x10C8 ≠ 0 — не останавливаться). Кукол мультиплеера (только cl_ent) она не видит — после неё Lua-событие
// "car_proximity" {car} (указатель): обработчик сам ставит +0x10C4 по куклам.
typedef void (__fastcall *Prox_t)(void*, void*);
Prox_t g_orig_prox = nullptr;
std::atomic<int> g_calls_prox{ 0 };
void __fastcall hook_prox(void* self, void* edx) {
    g_orig_prox(self, edx);
    log_first(g_calls_prox, "t_car::CheckProximity");
    try {
        bp::LuaHost::get().fire_event_table("car_proximity", [&](lua_State* L) {
            lua_pushinteger(L, (lua_Integer)(uintptr_t)self); lua_setfield(L, -2, "car");
        }, nullptr);
    } catch (...) { bp::log_line("исключение C++ в car_proximity"); }
}

// game.dll+0xB5A60 (без экспорта; пишет «LOAD OBJECTS in mapLoadDone() smid=%d», зовёт её 0x620B492D) — подгрузка клетки
// карты закончена: FinishCreation меша, затем объекты клетки (0x620B62D0) — в т.ч. NPC карты (stCreateEntity).
// cdecl, без аргументов. Lua-событие "map_cell" {phase = "begin" | "end"}: NPC, созданные между ними, — NPC карты
// (мультиплеер: общие элементы сервера), а не прохожие систем заселения.
typedef void (__cdecl *VoidCdecl_t)();
VoidCdecl_t g_orig_mapcell = nullptr;
void fire_map_cell(const char* phase) {
    try {
        bp::LuaHost::get().fire_event_table("map_cell", [&](lua_State* L) {
            lua_pushstring(L, phase); lua_setfield(L, -2, "phase");
        }, nullptr);
    } catch (...) { bp::log_line("исключение C++ в map_cell"); }
}
void __cdecl hook_mapcell() {
    fire_map_cell("begin");
    g_orig_mapcell();
    fire_map_cell("end");
}

// vital.dll!TrigerSet(u16 вид, u32 номер, u8 значение), cdecl: триггеры игры — вид 0 глобальные (разговоры, сценарии
// миссий: «DLG GLOBAL TRIGER»), 1 — триггеры объектов. Хранилище — список [0x5940DB24] {i16 вид, u32 номер, u8};
// значение не изменилось — ничего; глобальный рассылается клиентам родной сети (сообщение 0x1A), у клиента —
// сообщение игре 0x134/0x135 (сценарии миссий). TrigerSetInTime ставит позже тем же TrigerSet.
// Lua-событие "trigger_set" {kind, id, value, old} — после установки, только если значение изменилось.
typedef unsigned short (__cdecl *TrigGet_t)(unsigned short, unsigned long);
typedef void (__cdecl *TrigSet_t)(unsigned short, unsigned long, unsigned char);
TrigSet_t g_orig_trigset = nullptr;
TrigGet_t g_trigget = nullptr;
void __cdecl hook_trigset(unsigned short kind, unsigned long id, unsigned char value) {
    unsigned short old = g_trigget ? g_trigget(kind, id) : 0xFFFF;
    g_orig_trigset(kind, id, value);
    if (old == value) return;
    try {
        bp::LuaHost::get().fire_event_table("trigger_set", [&](lua_State* L) {
            lua_pushinteger(L, kind);  lua_setfield(L, -2, "kind");
            lua_pushinteger(L, (lua_Integer)id); lua_setfield(L, -2, "id");
            lua_pushinteger(L, value); lua_setfield(L, -2, "value");
            lua_pushinteger(L, old);   lua_setfield(L, -2, "old");
        }, nullptr);
    } catch (...) { bp::log_line("исключение C++ в trigger_set"); }
}

// game.dll!doCreateExplosion(float* точка, int вид, short, short) (0x620AD900, cdecl) — взрыв: эффект (сущность 'emdl'
// по виду: 0 граната, 4 тротил, 10 кокос…) и урон (0x620ADE70: юнитам t_*::Explode(точка, сила, 3-й, 4-й) — у игрока
// слот +0x108 -> ExplodeEx, у машины / танка +0x110). 3-й/4-й — стрелял ли игрок и стрелок (как у t_car::Explode).
// Lua-событие "explosion" {x, y, z, kind, by_player, shooter} — до взрыва, отменяемое. carshot.explosion(x, y, z, вид,
// 3-й, 4-й) — взрыв без события (мультиплеер: повторить чужой взрыв у себя).
typedef void (__cdecl *Explosion_t)(float*, int, short, short);
Explosion_t g_orig_explosion = nullptr;
std::atomic<int> g_calls_explosion{ 0 };
void __cdecl hook_explosion(float* pt, int kind, short byp, short shooter) {
    log_first(g_calls_explosion, "doCreateExplosion");
    bool cancel = false;
    try {
        float p[3] = {};
        if (pt) bp::plat::safe_read((uintptr_t)pt, p, 12);
        cancel = bp::LuaHost::get().fire_event_cancelable("explosion", [&](lua_State* L) {
            lua_pushnumber(L, p[0]);     lua_setfield(L, -2, "x");
            lua_pushnumber(L, p[1]);     lua_setfield(L, -2, "y");
            lua_pushnumber(L, p[2]);     lua_setfield(L, -2, "z");
            lua_pushinteger(L, kind);    lua_setfield(L, -2, "kind");
            lua_pushinteger(L, byp);     lua_setfield(L, -2, "by_player");
            lua_pushinteger(L, shooter); lua_setfield(L, -2, "shooter");
        });
    } catch (...) { bp::log_line("исключение C++ в explosion"); }
    if (!cancel) g_orig_explosion(pt, kind, byp, shooter);
}
int l_carshot_explosion(lua_State* L) {
    if (!g_orig_explosion) { lua_pushboolean(L, 0); return 1; }
    float p[3] = { (float)luaL_checknumber(L, 1), (float)luaL_checknumber(L, 2), (float)luaL_checknumber(L, 3) };
    g_orig_explosion(p, (int)luaL_checkinteger(L, 4), (short)luaL_optinteger(L, 5, 0), (short)luaL_optinteger(L, 6, 0));
    lua_pushboolean(L, 1);
    return 1;
}

// ------------------------------------------------------------------ катсцены
// game.dll+0xC4780 (без экспорта) — проиграть катсцену: модели rf2\cutscenes\Scene-<имя>, звук
// sounds\cutscenes\<имя>.wav, сообщение 0x806F; зовут её код миссий (0x620C48B0: миссия 0x255B — «14-1», затем шаг
// автомата сюжета game+0x7F585C = 0xF, +0x7F5860 = 2) и сюжетные шаги — 17 мест. Аргументы в регистрах:
// eax = char* имя, ebx = int, edi = int (≥ 0 — затем 0x620C3D90(ebx, edi)), на стеке int (снимает вызывающий).
// ebx — SMID куска карты сцены (TCutSceneManager::Play; не загружен — VE_FatalError «Invalid smId»).
// Lua-событие "cutscene" {name, a = ebx, b = edi, c = стек} — до проигрывания; cutscene.play(имя, a, b, c) —
// проиграть так же (без события; кусок карты a должен быть загружен — иначе ошибка Lua).
uintptr_t g_cs_orig = 0;
extern "C" void __cdecl bp_cutscene_event(const char* name, int a, int b, int c) {
    char buf[64] = {};
    if (!name || !bp::plat::safe_read((uintptr_t)name, buf, sizeof(buf) - 1)) return;
    buf[sizeof(buf) - 1] = 0;
    try {
        bp::LuaHost::get().fire_event_table("cutscene", [&](lua_State* L) {
            lua_pushstring(L, buf); lua_setfield(L, -2, "name");
            lua_pushinteger(L, a);  lua_setfield(L, -2, "a");
            lua_pushinteger(L, b);  lua_setfield(L, -2, "b");
            lua_pushinteger(L, c);  lua_setfield(L, -2, "c");
        }, nullptr);
    } catch (...) { bp::log_line("исключение C++ в cutscene"); }
}
__declspec(naked) void hook_cutscene() {
    __asm {
        pushad
        push dword ptr [esp + 36]      // стековый аргумент (над адресом возврата; pushad — 32 байта)
        push edi
        push ebx
        push eax
        call bp_cutscene_event
        add esp, 16
        popad
        jmp dword ptr [g_cs_orig]
    }
}
void play_cutscene_raw(const char* name, int a, int b, int c) {
    uintptr_t f = g_cs_orig;
    __asm {
        push c
        mov eax, name
        mov ebx, a
        mov edi, b
        call f
        add esp, 4
    }
}
int l_cutscene_play(lua_State* L) {
    const char* name = luaL_checkstring(L, 1);
    int a = (int)luaL_optinteger(L, 2, 0), b = (int)luaL_optinteger(L, 3, -1), c = (int)luaL_optinteger(L, 4, 0);
    if (!g_cs_orig) return luaL_error(L, "cutscene.play: перехват катсцен не установлен");
    // a (ebx) — SMID куска карты сцены: TCutSceneManager::Play при незагруженном валит игру (VE_FatalError «Invalid
    // smId», 2026-10-21) — код миссий грузит его заранее (mapLoadSM); здесь — только проверка
    static uintptr_t sm_ptr = bp::plat::proc_address("vital.dll", "?SmPtr@@3PAPAVt_staticmesh@@A");
    uintptr_t sm = 0;
    if (!sm_ptr || a < 0 || a >= 128 * 128 || !bp::plat::safe_read(sm_ptr + (uintptr_t)a * 4, &sm, 4) || !sm)
        return luaL_error(L, "cutscene.play: кусок карты %d не загружен", a);
    play_cutscene_raw(name, a, b, c);
    return 0;
}
int l_cutscene_available(lua_State* L) { lua_pushboolean(L, g_cs_orig != 0); return 1; }
// ------------------------------------------------------------------ журнал заданий
// game.dll (cdecl): missionTake(миссия) 0x620B73E0 — взять (уже есть — выход), missionAccomplish(миссия, подзадача)
// 0x620B77D0 — подзадача выполнена (+0x218 у подзадачи; уже — выход), missionFailed(миссия, подзадача) 0x620B7720,
// missionRemove(миссия) 0x620B7630. Зовут их действия диалогов и сценарии миссий у того, кто выполняет задание.
// Lua-событие "mission" {fn = "take"|"accomplish"|"failed"|"remove", a, b} — после вызова; mission.call(fn, a, b) —
// вызвать так же, без события.
typedef void (__cdecl *Mis1_t)(int);
typedef void (__cdecl *Mis2_t)(int, int);
Mis1_t g_orig_mtake = nullptr, g_orig_mremove = nullptr;
Mis2_t g_orig_maccomplish = nullptr, g_orig_mfailed = nullptr;
void fire_mission(const char* fn, int a, int b) {
    try {
        bp::LuaHost::get().fire_event_table("mission", [&](lua_State* L) {
            lua_pushstring(L, fn); lua_setfield(L, -2, "fn");
            lua_pushinteger(L, a);  lua_setfield(L, -2, "a");
            lua_pushinteger(L, b);  lua_setfield(L, -2, "b");
        }, nullptr);
    } catch (...) { bp::log_line("исключение C++ в mission"); }
}
void __cdecl hook_mtake(int a) { g_orig_mtake(a); fire_mission("take", a, 0); }
void __cdecl hook_mremove(int a) { g_orig_mremove(a); fire_mission("remove", a, 0); }
void __cdecl hook_maccomplish(int a, int b) { g_orig_maccomplish(a, b); fire_mission("accomplish", a, b); }
void __cdecl hook_mfailed(int a, int b) { g_orig_mfailed(a, b); fire_mission("failed", a, b); }
int l_mission_call(lua_State* L) {
    std::string fn = luaL_checkstring(L, 1);
    int a = (int)luaL_checkinteger(L, 2), b = (int)luaL_optinteger(L, 3, 0);
    if (fn == "take" && g_orig_mtake) g_orig_mtake(a);
    else if (fn == "remove" && g_orig_mremove) g_orig_mremove(a);
    else if (fn == "accomplish" && g_orig_maccomplish) g_orig_maccomplish(a, b);
    else if (fn == "failed" && g_orig_mfailed) g_orig_mfailed(a, b);
    else return luaL_error(L, "mission.call: %s не перехвачена", fn.c_str());
    return 0;
}

void open_carshot(lua_State* L) {
    lua_newtable(L);
    lua_pushcfunction(L, l_mission_call); lua_setfield(L, -2, "call");
    lua_setglobal(L, "mission");
    lua_newtable(L);
    lua_pushcfunction(L, l_cutscene_play); lua_setfield(L, -2, "play");
    lua_pushcfunction(L, l_cutscene_available); lua_setfield(L, -2, "available");
    lua_setglobal(L, "cutscene");
    lua_newtable(L);
    lua_pushcfunction(L, l_carshot_apply); lua_setfield(L, -2, "apply");
    lua_pushcfunction(L, l_carshot_explode); lua_setfield(L, -2, "explode");
    lua_pushcfunction(L, l_carshot_explosion); lua_setfield(L, -2, "explosion");
    lua_setglobal(L, "carshot");
}

// game.dll!t_weapon::DoCreateBullet(ushort, float* origin, float* dir, float разброс, int) — thiscall, ret 0x14
// (0x620244B0; у t_laserweapon тот же адрес). Рагдолл сам проверяет пулю по лежащим телам (bp::ragdoll::on_bullet).
typedef void (__fastcall *Bullet_t)(void*, void*, unsigned short, float*, float*, float, int);
Bullet_t g_orig_bullet = nullptr;
std::atomic<int> g_calls_bullet{ 0 };
// Выстрел Сола (оружие — внутри t_player: +0x1A09C основное, +0x1A108 второе): Lua-событие "player_shot"
// {x,y,z, dx,dy,dz, spread, weapon} — обработчик может изменить spread и dx,dy,dz; затем «магнетизм» пули
// (pose.gun_assist(градусы, см)) — направление доводится до кости живого человека рядом с лучом.
void __fastcall hook_bullet(void* self, void* edx, unsigned short a1, float* origin, float* dir, float spread, int a5) {
    log_first(g_calls_bullet, "t_weapon::DoCreateBullet");
    float o[3] = {}, d[3] = {};
    bool ok = origin && dir && bp::plat::safe_read((uintptr_t)origin, o, 12) && bp::plat::safe_read((uintptr_t)dir, d, 12);
    float* use_dir = dir;
    float nd[3];
    try {
        typedef int (__cdecl *Focus_t)(int);
        static Focus_t focus = (Focus_t)bp::plat::proc_address("vital.dll", "clGetFocus");
        static uintptr_t sv_ent = bp::plat::proc_address("vital.dll", "?sv_ent@@3PAPAVt_entity@@A");
        uint32_t pl = 0;
        int pid = focus ? (short)focus(10) : -1;
        if (ok && sv_ent && pid >= 0) bp::plat::safe_read(sv_ent + (uintptr_t)pid * 4, &pl, 4);
        bool by_player = pl && ((uintptr_t)self == pl + 0x1A09C || (uintptr_t)self == pl + 0x1A108);
        if (by_player) {
            memcpy(nd, d, 12);
            bp::LuaHost::get().fire_event_table("player_shot", [&](lua_State* L) {
                lua_pushnumber(L, o[0]); lua_setfield(L, -2, "x");
                lua_pushnumber(L, o[1]); lua_setfield(L, -2, "y");
                lua_pushnumber(L, o[2]); lua_setfield(L, -2, "z");
                lua_pushnumber(L, d[0]); lua_setfield(L, -2, "dx");
                lua_pushnumber(L, d[1]); lua_setfield(L, -2, "dy");
                lua_pushnumber(L, d[2]); lua_setfield(L, -2, "dz");
                lua_pushnumber(L, spread); lua_setfield(L, -2, "spread");
                lua_pushinteger(L, a1); lua_setfield(L, -2, "weapon");
            }, [&](lua_State* L) {
                lua_getfield(L, -1, "spread"); if (lua_isnumber(L, -1)) spread = (float)lua_tonumber(L, -1); lua_pop(L, 1);
                lua_getfield(L, -1, "dx"); if (lua_isnumber(L, -1)) nd[0] = (float)lua_tonumber(L, -1); lua_pop(L, 1);
                lua_getfield(L, -1, "dy"); if (lua_isnumber(L, -1)) nd[1] = (float)lua_tonumber(L, -1); lua_pop(L, 1);
                lua_getfield(L, -1, "dz"); if (lua_isnumber(L, -1)) nd[2] = (float)lua_tonumber(L, -1); lua_pop(L, 1);
            });
            bp::ragdoll::bullet_assist(o, nd, pid, bp::ragdoll::g_gun_assist, bp::ragdoll::g_gun_assist_max);
            use_dir = nd;
            if (spread < 0) spread = 0;
        } else if (ok) {
            // выстрел NPC: оружие юнита лежит в нём на +0x10178 (t_virtualweapon) — стрелок = оружие − 0x10178.
            // Событие "npc_shot" {x, y, z, dx, dy, dz, shooter, weapon} — чтобы мирные слышали перестрелки NPC
            int16_t shooter = -1;
            uintptr_t unit = (uintptr_t)self - 0x10178;
            uint32_t type = 0;
            if (bp::plat::safe_read(unit + 8, &type, 4) && (type == 0x656E7063u || type == 0x6D68746Du))   // enpc / mhtm
                bp::plat::safe_read(unit + 0x14, &shooter, 2);
            bp::LuaHost::get().fire_event_table("npc_shot", [&](lua_State* L) {
                lua_pushnumber(L, o[0]); lua_setfield(L, -2, "x");
                lua_pushnumber(L, o[1]); lua_setfield(L, -2, "y");
                lua_pushnumber(L, o[2]); lua_setfield(L, -2, "z");
                lua_pushnumber(L, d[0]); lua_setfield(L, -2, "dx");
                lua_pushnumber(L, d[1]); lua_setfield(L, -2, "dy");
                lua_pushnumber(L, d[2]); lua_setfield(L, -2, "dz");
                lua_pushinteger(L, shooter); lua_setfield(L, -2, "shooter");
                lua_pushinteger(L, a1); lua_setfield(L, -2, "weapon");
            }, nullptr);
        }
    } catch (...) { bp::log_line("исключение C++ в bullet"); }
    g_orig_bullet(self, edx, a1, origin, use_dir, spread, a5);
    try {
        if (ok) bp::ragdoll::on_bullet(o, use_dir == nd ? nd : d);
        if (ok) bp::combat::on_bullet(o, use_dir == nd ? nd : d, -1);   // подавление тех, рядом с кем прошла пуля
    } catch (...) { bp::log_line("исключение C++ в bullet"); }
}

// game.dll!t_hitweapon::svHit(short владелец, float* откуда, float* углы камеры) — thiscall, ret 0xC (0x6201D520):
// удар холодным оружием (нож). Строит точку удара по MatrixForCamera (как пуля) и заводит короткую «пулю» bmAdd
// с оружием типа 5 (таблица 0x627EF1B2) — мимо DoCreateBullet. Lua-событие "player_melee" {x, y, z, a, b, c, owner}
// (a, b, c — углы камеры: тангаж, рыскание, крен) — только удар Сола. Мультиплеер (bp.mpcombat) считает по нему удар.
typedef void (__fastcall *SvHit_t)(void*, void*, short, float*, float*);
SvHit_t g_orig_svhit = nullptr;
std::atomic<int> g_calls_svhit{ 0 };
void __fastcall hook_svhit(void* self, void* edx, short owner, float* origin, float* angles) {
    log_first(g_calls_svhit, "t_hitweapon::svHit");
    try {
        typedef int (__cdecl *Focus_t)(int);
        static Focus_t focus = (Focus_t)bp::plat::proc_address("vital.dll", "clGetFocus");
        float o[3] = {}, a[3] = {};
        int pid = focus ? (short)focus(10) : -1;
        if (owner == pid && pid >= 0 && origin && angles && bp::plat::safe_read((uintptr_t)origin, o, 12) &&
            bp::plat::safe_read((uintptr_t)angles, a, 12)) {
            bp::LuaHost::get().fire_event_table("player_melee", [&](lua_State* L) {
                lua_pushnumber(L, o[0]); lua_setfield(L, -2, "x");
                lua_pushnumber(L, o[1]); lua_setfield(L, -2, "y");
                lua_pushnumber(L, o[2]); lua_setfield(L, -2, "z");
                lua_pushnumber(L, a[0]); lua_setfield(L, -2, "a");
                lua_pushnumber(L, a[1]); lua_setfield(L, -2, "b");
                lua_pushnumber(L, a[2]); lua_setfield(L, -2, "c");
                lua_pushinteger(L, owner); lua_setfield(L, -2, "owner");
            }, nullptr);
        }
    } catch (...) { bp::log_line("исключение C++ в svHit"); }
    g_orig_svhit(self, edx, owner, origin, angles);
}

// game.dll!bmTraceRayInObjSpace(short пропустить, float* откуда, float* направление, float длина) -> short номер
// (0x620A6B00, cdecl) — луч по объектам; его зовёт t_player::SetInfocusPID: цель под прицелом (рамка, «Обыскать»).
// Лежащие тела игра проверяет по позе анимации смерти — ответ правит рагдолл (bp::ragdoll::focus_pick).
typedef short (__cdecl *RayObj_t)(short, float*, float*, float);
RayObj_t g_orig_rayobj = nullptr;
short __cdecl hook_rayobj(short ignore, float* origin, float* dir, float length) {
    short r = g_orig_rayobj(ignore, origin, dir, length);
    try {
        float o[3], d[3];
        if (origin && dir && bp::plat::safe_read((uintptr_t)origin, o, 12) && bp::plat::safe_read((uintptr_t)dir, d, 12))
            r = (short)bp::ragdoll::focus_pick(ignore, o, d, length, r);
    } catch (...) { bp::log_line("исключение C++ в rayobj"); }
    return r;
}

// ------------------------------------------------------------------ куда идёт NPC
// game.dll!t_walkunit::MakeGoProgram(float* откуда, t_wpath* путь, int начало, int точек, int ноги (0x201 шаг /
// 0x202 бег), int, int торс, int) — thiscall, ret 0x20 (0x6209EEE0): программа ходьбы по точкам пути
// (путь +0x1000 + i*12 — точки, float[3]). Lua-событие "walk_goal" {id, x, y, z, legs, points} — последняя точка:
// куда юнит идёт (для «сторожа застреваний» и т.п.).
typedef void (__fastcall *GoProgram_t)(void*, void*, float*, void*, int, int, int, int, int, int);
GoProgram_t g_orig_goprog = nullptr;
std::atomic<int> g_calls_goprog{ 0 };
void __fastcall hook_goprog(void* self, void* edx, float* from, void* path, int start, int count, int legs, int a6, int torso, int a8) {
    log_first(g_calls_goprog, "t_walkunit::MakeGoProgram");
    g_orig_goprog(self, edx, from, path, start, count, legs, a6, torso, a8);
    try {
        if (!path || count <= 0 || start < 0 || start + count > 1024) return;   // точки — с +0x1000 до +0x4000
        float g[3];
        int16_t id = -1;
        if (!bp::plat::safe_read((uintptr_t)path + 0x1000 + (uintptr_t)(start + count - 1) * 12, g, 12)) return;
        bp::plat::safe_read((uintptr_t)self + 0x14, &id, 2);
        bp::LuaHost::get().fire_event_table("walk_goal", [&](lua_State* L) {
            lua_pushinteger(L, id); lua_setfield(L, -2, "id");
            lua_pushnumber(L, g[0]); lua_setfield(L, -2, "x");
            lua_pushnumber(L, g[1]); lua_setfield(L, -2, "y");
            lua_pushnumber(L, g[2]); lua_setfield(L, -2, "z");
            lua_pushinteger(L, legs); lua_setfield(L, -2, "legs");
            lua_pushinteger(L, count); lua_setfield(L, -2, "points");
        }, nullptr);
    } catch (...) { bp::log_line("исключение C++ в walk_goal"); }
}

// ------------------------------------------------------------------ машины: «использовать»
// game.dll!t_car::UseCommand(short seat, short user, ushort cmd, uchar) — реакция машины на команду сущности user
// (индекс в sv_ent, ВТОРОЙ аргумент; первый игра приводит к >= 1 — видимо, место/дверь). cmd 2 = сесть, 5/6/7 — другие действия (выйти и т.п.). Внутри — проверки замка:
// Key SID (t_car+0xB40) и предмет с ним в инвентаре user; флаг 0x40 в t_car+0x930 («машину можно брать»).
// Lua получает отменяемое событие "car_use": ev.cancel = true — игра команду не выполнит (и не напишет
// «заперто»). Вызывается на потоке игры во время кадра сервера, синхронно.
typedef void (__fastcall *CarUse_t)(void*, void*, short, short, unsigned short, unsigned char);
CarUse_t g_orig_car_use = nullptr;
typedef int (__cdecl *FocusFn_t)(int);

void __fastcall hook_car_use(void* car, void* edx, short seat, short user, unsigned short cmd, unsigned char arg4) {
    log_first(g_calls_car_use, "t_car::UseCommand");
    bool cancel = false;
    try {
        typedef int (__cdecl *Focus_t)(int);
        static Focus_t focus = (Focus_t)bp::plat::proc_address("vital.dll", "clGetFocus");
        int player = focus ? (short)focus(10) : -1;
        int16_t car_id = 0, key = 0;
        bp::plat::safe_read((uintptr_t)car + 0x14, &car_id, 2);
        bp::plat::safe_read((uintptr_t)car + 0xB40, &key, 2);
        cancel = bp::LuaHost::get().fire_event_cancelable("car_use", [&](lua_State* L) {
            lua_pushinteger(L, (lua_Integer)(uintptr_t)car); lua_setfield(L, -2, "car");      // адрес t_car
            lua_pushinteger(L, car_id);    lua_setfield(L, -2, "car_id");                    // индекс в sv_ent
            lua_pushinteger(L, user);      lua_setfield(L, -2, "user");                      // кто использует
            lua_pushboolean(L, user == player); lua_setfield(L, -2, "by_player");
            lua_pushinteger(L, cmd);       lua_setfield(L, -2, "cmd");                       // 2 = сесть
            lua_pushinteger(L, key);       lua_setfield(L, -2, "key_sid");
            lua_pushinteger(L, seat);      lua_setfield(L, -2, "seat");                      // 1-й аргумент
            lua_pushinteger(L, arg4);      lua_setfield(L, -2, "arg4");
        });
    } catch (...) { bp::log_line("исключение C++ в car_use"); }
    if (cancel) return;
    g_orig_car_use(car, edx, seat, user, cmd, arg4);
}

// ------------------------------------------------------------------ файлы сохранений
// vital.dll!lsmSaveFile(имя) / lsmLoadFile(имя) — записать / прочитать сохранение (внутри — gameSave / gameLoad по
// блокам). Ядро запоминает имя файла (host.save_path() в Lua — данные модов «по сохранению», bp.state) и перед
// записью шлёт синхронное событие "game_saving"(имя), перед чтением — "game_loading"(имя). Новая игра
// (gameLaunch не во время загрузки) — имя пустое.
typedef int (__cdecl *LsmFile_t)(char*);
LsmFile_t g_orig_lsm_save = nullptr, g_orig_lsm_load = nullptr;

int __cdecl hook_lsm_save(char* name) {
    std::string n = name ? name : "";
    bp::set_save_path(n);
    bp::logf("сохранение: %s", n.c_str());
    try {
        bp::LuaHost::get().fire_event_args("game_saving", [&n](lua_State* L) { lua_pushstring(L, n.c_str()); return 1; });
    } catch (...) { bp::log_line("исключение C++ в game_saving"); }
    return g_orig_lsm_save(name);
}
int __cdecl hook_lsm_load(char* name) {
    std::string n = name ? name : "";
    bp::set_save_path(n);
    bp::logf("загрузка сохранения: %s", n.c_str());
    try {
        bp::LuaHost::get().fire_event_args("game_loading", [&n](lua_State* L) { lua_pushstring(L, n.c_str()); return 1; });
    } catch (...) { bp::log_line("исключение C++ в game_loading"); }
    return g_orig_lsm_load(name);
}

// ------------------------------------------------------------------ начало разговора
// game.dll!dlgStart(SID собеседника, его индекс в sv_ent, вид): 0 — игрок нажал «Поговорить» (t_player, действие
// над юнитом под прицелом), 1 и 2 — NPC сам заговорил с игроком. Возвращает 1, если разговор начат.
// Lua получает отменяемое событие "dialog_start" {sid, id, kind}: ev.cancel = true — разговор игры не начнётся
// (мод покажет свой, bp.dialog). Синхронно, на потоке игры.
typedef int (__cdecl *DlgStart_t)(int, int, int);
DlgStart_t g_orig_dlg_start = nullptr;

int __cdecl hook_dlg_start(int sid, int id, int kind) {
    bool cancel = false;
    try {
        cancel = bp::LuaHost::get().fire_event_cancelable("dialog_start", [&](lua_State* L) {
            lua_pushinteger(L, sid);  lua_setfield(L, -2, "sid");
            lua_pushinteger(L, id);   lua_setfield(L, -2, "id");
            lua_pushinteger(L, kind); lua_setfield(L, -2, "kind");
        });
    } catch (...) { bp::log_line("исключение C++ в dialog_start"); }
    if (cancel) return 0;
    return g_orig_dlg_start(sid, id, kind);
}

// ------------------------------------------------------------------ авторынок: какую машину предложит купить торговец
// Внутренняя функция game.dll (без экспорта, +0xACAC0 в Steam-сборке): перед диалогом с торговцем ищет
// ближайшую к игроку машину 'ecar' с флагом 0x40 (+0x930) в радиусе 5000 (≈50 м), не занятую миссией
// (missionIsCarUsed), и пишет её индекс в short-глобал (0x621905F4) — его потом берёт действие «продать»:
// EN_Delete + VehicleStackSold. Ищем по шаблону байтов; адрес глобала берём из самой инструкции.
// События Lua (синхронные): "dealer_scan_begin" — до поиска (можно временно убрать флаг 0x40 у машин,
// которые торговец не должен видеть), "dealer_scan_end" {car_id} — после (вернуть флаги; car_id — выбранная
// машина или 0).
const char* kDealerScanPattern =
    "83 EC 08 53 57 8B 3D ?? ?? ?? ?? 6A 00 68 23 24 00 00 6A 00 C7 44 24 14 F9 02 15 50 66 C7 05 ?? ?? ?? ?? 00 00";
const int kDealerOfferImmOffset = 0x1F;     // адрес глобала внутри "66 C7 05 imm32 00 00"
typedef void (__cdecl *DealerScan_t)();
DealerScan_t g_orig_dealer_scan = nullptr;
uintptr_t    g_dealer_offer = 0;            // short: индекс машины, которую купит торговец

uintptr_t find_pattern(const char* module, const char* pattern) {
    uintptr_t base = (uintptr_t)bp::plat::module_handle(module);
    uint32_t e_lfanew = 0, size = 0;
    if (!base || !bp::plat::safe_read(base + 0x3C, &e_lfanew, 4) || !bp::plat::safe_read(base + e_lfanew + 0x50, &size, 4))
        return 0;
    std::vector<int> pat;
    for (const char* s = pattern; *s; ) {
        if (*s == ' ') { ++s; continue; }
        if (*s == '?') { pat.push_back(-1); while (*s == '?') ++s; continue; }
        pat.push_back((int)strtol(std::string(s, 2).c_str(), nullptr, 16));
        s += 2;
    }
    std::vector<uint8_t> img(size);
    size_t got = 0;
    for (size_t off = 0; off < size; off += 0x1000) {           // по страницам: в образе бывают дыры
        size_t n = std::min<size_t>(0x1000, size - off);
        if (!bp::plat::safe_read(base + off, img.data() + off, n)) memset(img.data() + off, 0, n); else got += n;
    }
    if (!got) return 0;
    for (size_t i = 0; i + pat.size() <= size; ++i) {
        size_t k = 0;
        while (k < pat.size() && (pat[k] < 0 || img[i + k] == (uint8_t)pat[k])) ++k;
        if (k == pat.size()) return base + i;
    }
    return 0;
}

void __cdecl hook_dealer_scan() {
    log_first(g_calls_dealer, "dealer_scan");
    try { bp::LuaHost::get().fire_event("dealer_scan_begin"); } catch (...) { bp::log_line("исключение C++ в dealer_scan_begin"); }
    g_orig_dealer_scan();
    int16_t car = 0;
    bp::plat::safe_read(g_dealer_offer, &car, 2);
    try {
        bp::LuaHost::get().fire_event_args("dealer_scan_end", [car](lua_State* L) {
            lua_createtable(L, 0, 1);
            lua_pushinteger(L, car); lua_setfield(L, -2, "car_id");
            return 1;
        });
    } catch (...) { bp::log_line("исключение C++ в dealer_scan_end"); }
}

void install_dealer_hook() {
    uintptr_t fn = find_pattern("game.dll", kDealerScanPattern);
    if (!fn) { bp::log_line("хук dealer_scan: функция торговца не найдена по шаблону (другая сборка?), пропущен"); return; }
    uint32_t glob = 0;
    bp::plat::safe_read(fn + kDealerOfferImmOffset, &glob, 4);
    g_dealer_offer = glob;
    if (MH_CreateHook((void*)fn, (void*)&hook_dealer_scan, (void**)&g_orig_dealer_scan) != MH_OK ||
        bp::mh::enable((void*)fn) != MH_OK) { bp::log_line("хук dealer_scan: MinHook не смог поставить хук"); return; }
    bp::logf("хук dealer_scan установлен (%p, предложение торговца в %p)", (void*)fn, (void*)g_dealer_offer);
}

// ------------------------------------------------------------------ создание сущностей
// vital.dll!stCreateEntity(int, BYTE* buf) создаёт сущность по буферу свойств (pwNewInitBuffer + pwSetBuffer*):
// так игра спавнит прохожих (game.dll+0xBE210, Init State 5), водителей, животных, предметы миссий.
// Событие Lua "entity_create" {buf, type, arg} приходит ДО создания: свойства можно прочитать и поменять
// (bp.npc.prop / set_prop), ev.cancel = true — не создавать. После — "entity_created" {buf, type, id}
// (id — PID из свойства "pid", индекс в sv_ent).
typedef void (__cdecl *CreateEntity_t)(int, unsigned char*);
typedef long (__cdecl *BufType_t)(unsigned char*);
typedef long (__cdecl *BufLong_t)(unsigned char*, const char*);
CreateEntity_t g_orig_create = nullptr;

void push_fourcc(lua_State* L, uint32_t t) {
    char s[5] = { (char)(t >> 24), (char)(t >> 16), (char)(t >> 8), (char)t, 0 };
    lua_pushstring(L, s);
}

// Создание по буферу: событие до (можно отменить) и после. orig — настоящая функция (stCreateEntity / svCreateEntity).
void create_with_events(int arg, unsigned char* buf, CreateEntity_t orig) {
    static BufType_t get_type = (BufType_t)bp::plat::proc_address("vital.dll", "?pwGetBufferType@@YAJPAE@Z");
    static BufLong_t get_long = (BufLong_t)bp::plat::proc_address("vital.dll", "pwGetBufferLong");
    uint32_t type = (get_type && buf) ? (uint32_t)get_type(buf) : 0;
    bool cancel = false;
    try {
        cancel = bp::LuaHost::get().fire_event_cancelable("entity_create", [&](lua_State* L) {
            lua_pushinteger(L, (lua_Integer)(uintptr_t)buf); lua_setfield(L, -2, "buf");
            push_fourcc(L, type);                            lua_setfield(L, -2, "type");
            lua_pushinteger(L, arg);                         lua_setfield(L, -2, "arg");
        });
    } catch (...) { bp::log_line("исключение C++ в entity_create"); }
    if (cancel) return;
    long pid = (get_long && buf) ? get_long(buf, "pid") : 0;   // до вызова: буфер потом освобождает вызывающий
    orig(arg, buf);
    try {
        bp::LuaHost::get().fire_event_args("entity_created", [&](lua_State* L) {
            lua_createtable(L, 0, 3);
            lua_pushinteger(L, (lua_Integer)(uintptr_t)buf); lua_setfield(L, -2, "buf");
            push_fourcc(L, type);                            lua_setfield(L, -2, "type");
            lua_pushinteger(L, (short)pid);                  lua_setfield(L, -2, "id");
            return 1;
        });
    } catch (...) { bp::log_line("исключение C++ в entity_created"); }
}

// stCreateEntity = stCreateStaticEntity, иначе svCreateEntity (vital.dll 0x550582E7). Часть сущностей игра создаёт
// через svCreateEntity напрямую (в журнале 2026-10-18 героя 'play' через stCreateEntity не было) — событие
// и для них; вызов изнутри stCreateEntity второй раз не сообщается.
CreateEntity_t g_orig_sv_create = nullptr;
int g_in_st_create = 0;

void __cdecl hook_create_entity(int arg, unsigned char* buf) {
    log_first(g_calls_create, "stCreateEntity");
    ++g_in_st_create;
    create_with_events(arg, buf, g_orig_create);
    --g_in_st_create;
}

void __cdecl hook_sv_create_entity(int arg, unsigned char* buf) {
    if (g_in_st_create) { g_orig_sv_create(arg, buf); return; }
    static std::atomic<int> calls{ 0 };
    log_first(calls, "svCreateEntity (напрямую)");
    create_with_events(arg, buf, g_orig_sv_create);
}

void install_create_hook() {
    uintptr_t fn = bp::plat::proc_address("vital.dll", "?stCreateEntity@@YAXHPAE@Z");
    if (!fn) { bp::log_line("хук entity_create: vital.dll!stCreateEntity не найдена, пропущен"); return; }
    if (MH_CreateHook((void*)fn, (void*)&hook_create_entity, (void**)&g_orig_create) != MH_OK ||
        bp::mh::enable((void*)fn) != MH_OK) { bp::log_line("хук entity_create: MinHook не смог поставить хук"); return; }
    bp::logf("хук entity_create установлен (vital.dll!stCreateEntity = %p)", (void*)fn);
    uintptr_t sv = bp::plat::proc_address("vital.dll", "?svCreateEntity@@YAXHPAE@Z");
    if (!sv || MH_CreateHook((void*)sv, (void*)&hook_sv_create_entity, (void**)&g_orig_sv_create) != MH_OK ||
        bp::mh::enable((void*)sv) != MH_OK) { bp::log_line("хук entity_create: svCreateEntity не перехвачена"); return; }
    bp::logf("хук entity_create: и прямые вызовы vital.dll!svCreateEntity = %p", (void*)sv);
}

void dispatch_kills() {
    std::vector<KillInfo> kills;
    { std::lock_guard<std::mutex> l(g_kill_mu); kills.swap(g_kills); }
    for (const KillInfo& k : kills) {
        bp::LuaHost::get().fire_event_args("kill", [&k](lua_State* L) {
            char t[5] = { (char)(k.type >> 24), (char)(k.type >> 16), (char)(k.type >> 8), (char)k.type, 0 };
            lua_createtable(L, 0, 5);
            lua_pushstring(L, t);           lua_setfield(L, -2, "type");      // 'enpc', 'mdog', 'ecar'...
            lua_pushinteger(L, k.type);     lua_setfield(L, -2, "type_id");
            lua_pushinteger(L, k.sid);      lua_setfield(L, -2, "sid");       // для bp.vital.sid*(sid)
            lua_pushinteger(L, k.weapon);   lua_setfield(L, -2, "weapon");    // victim+0xB01, смысл не разобран
            lua_pushinteger(L, k.extra);    lua_setfield(L, -2, "extra");     // у t_npc: victim+0x100E4
            return 1;
        });
    }
}

} // namespace

extern "C" {
void* bp_orig_newframe = nullptr;
void* bp_orig_launch   = nullptr;
void* bp_orig_load     = nullptr;
void* bp_orig_save     = nullptr;
void* bp_orig_console  = nullptr;

// Тик Lua: ввод, событие "frame", убийства, сообщения HUD. Обычно его даёт gameNewFrame, но в модальных
// окнах игры (подсказки и т.п.) gameNewFrame не вызывается — тогда тик даёт Present (тот же поток игры),
// иначе открытое окно мода не получило бы клавиш и не смогло бы закрыться.
std::atomic<bool> g_ticked{ false };
std::atomic<int>  g_present_ticks{ 0 };

void game_tick() {
    try {
        if (!g_cfg_copy.disable_gui) { bp::gfx::input_poll_game(); bp::gfx::dispatch_input(); }
        bp::LuaHost::get().frame();
        dispatch_kills();
        bp::hud::dispatch();
    } catch (...) { bp::log_line("исключение C++ в frame()"); }
}

// ReShade (ReShade_DX11.asi) подменяет в таблице импорта DINPUT.dll функции хуков окна user32, а его обёртка
// SetWindowsHookExW зовёт оригинал по нулевому адресу (ReShade_DX11.asi+0x5D28C, EIP = 0). DINPUT ставит хук окна
// при захвате мыши и клавиатуры (Acquire — vital!kmEnable, DINPUT+0x54E6: SetWindowsHookExW(4…); поток DINPUT
// +0x8A1B — низкоуровневые хуки) — краш клиента «в Xenus.exe по адресу 0» (подтверждено логом падений 2026-10-19).
// Исправление: записи импорта dinput.dll / dinput8.dll для этих функций, указывающие в модуль ReShade, — обратно на
// настоящие user32 (ReShade теряет только слежку за хуками DINPUT; свой ввод он берёт иначе). Проверка — при установке
// и раз в 60 кадров (ReShade может поставить подмену позже).
void fix_reshade_dinput_iat() {
    static const char* const kNames[] = { "SetWindowsHookExW", "SetWindowsHookExA", "UnhookWindowsHookEx", "CallNextHookEx" };
    HMODULE u32 = GetModuleHandleA("user32.dll");
    if (!u32) return;
    for (const char* dll : { "dinput.dll", "dinput8.dll" }) {
        auto base = (uint8_t*)GetModuleHandleA(dll);
        if (!base) continue;
        auto dos = (IMAGE_DOS_HEADER*)base;
        auto nt = (IMAGE_NT_HEADERS*)(base + dos->e_lfanew);
        auto& dir = nt->OptionalHeader.DataDirectory[IMAGE_DIRECTORY_ENTRY_IMPORT];
        if (!dir.VirtualAddress) continue;
        for (auto imp = (IMAGE_IMPORT_DESCRIPTOR*)(base + dir.VirtualAddress); imp->Name; ++imp) {
            if (_stricmp((const char*)(base + imp->Name), "user32.dll") != 0 || !imp->OriginalFirstThunk) continue;
            auto names = (IMAGE_THUNK_DATA*)(base + imp->OriginalFirstThunk);
            auto iat = (IMAGE_THUNK_DATA*)(base + imp->FirstThunk);
            for (; names->u1.AddressOfData; ++names, ++iat) {
                if (IMAGE_SNAP_BY_ORDINAL(names->u1.Ordinal)) continue;
                auto ibn = (IMAGE_IMPORT_BY_NAME*)(base + names->u1.AddressOfData);
                for (const char* want : kNames) {
                    if (strcmp((const char*)ibn->Name, want) != 0) continue;
                    uintptr_t real = (uintptr_t)GetProcAddress(u32, want);
                    uintptr_t cur = (uintptr_t)iat->u1.Function;
                    if (!real || cur == real) break;
                    HMODULE owner = nullptr;
                    char path[MAX_PATH] = {};
                    if (!GetModuleHandleExA(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT,
                                            (LPCSTR)cur, &owner) || !owner || !GetModuleFileNameA(owner, path, MAX_PATH)) break;
                    std::string p(path);
                    std::transform(p.begin(), p.end(), p.begin(), [](char c) { return (char)tolower((unsigned char)c); });
                    if (p.find("reshade") == std::string::npos) break;
                    DWORD old = 0;
                    if (VirtualProtect(&iat->u1.Function, sizeof(void*), PAGE_READWRITE, &old)) {
                        iat->u1.Function = real;
                        VirtualProtect(&iat->u1.Function, sizeof(void*), old, &old);
                        bp::log_line((std::string("ReShade: ") + dll + "!" + want + " снова указывает в user32 (обход краша ReShade)").c_str());
                    }
                    break;
                }
            }
        }
    }
}

void bp_notify_newframe() {
    log_first(g_calls_frame, "gameNewFrame");
    static int iat_check = 0;
    if (iat_check++ % 60 == 0) { try { fix_reshade_dinput_iat(); } catch (...) {} }
    g_ticked = true;
    bp::hud::note_frame(true);
    game_tick();
}

void present_tick() {
    if (!g_ticked.exchange(false)) {
        bp::hud::note_frame(false);
        static int logged = 0;
        if (++g_present_ticks == 30 && logged < 5) { ++logged; bp::log_line("тик из Present: игра не вызывает gameNewFrame (модальное окно?)"); }
        // Игра открыла своё модальное окно, а мод держит ввод — отдаём ввод игре, иначе окно не закрыть
        if (g_present_ticks == 10 && bp::gfx::captured()) {
            bp::gfx::set_capture(false);
            bp::log_line("ui: игра открыла своё окно — захват ввода снят, чтобы им можно было пользоваться");
        }
        game_tick();
    } else g_present_ticks = 0;
}
void bp_notify_launch() {
    log_first(g_calls_launch, "gameLaunch");
    try {
        typedef int (__cdecl *IsLoading_t)();
        static IsLoading_t loading = (IsLoading_t)bp::plat::proc_address("vital.dll", "?lsmIsLoading@@YAHXZ");
        if (!loading || !loading()) bp::set_save_path("");           // новая игра — данные модов с чистого листа
        bp::LuaHost::get().fire_event("launch");
        if (g_cfg_copy.reset_on_new_game) bp::LuaHost::get().request_reset("new");
    } catch (...) { bp::log_line("исключение C++ в launch"); }
}
void bp_notify_load() {
    log_first(g_calls_load, "gameLoad");
    try {
        bp::LuaHost::get().fire_event("load");
        if (g_cfg_copy.reset_on_new_game) bp::LuaHost::get().request_reset("load");
    } catch (...) { bp::log_line("исключение C++ в load"); }
}
void bp_notify_save() {
    log_first(g_calls_save, "gameSave");
    try { bp::LuaHost::get().fire_event("save"); } catch (...) { bp::log_line("исключение C++ в save"); }
}
int bp_intercept_console(const char* cmd) {
    log_first(g_calls_con, "gameConParseCmd");
    try { return bp::LuaHost::get().console(cmd) ? 1 : 0; } catch (...) { bp::log_line("исключение C++ в console"); return 0; }
}
}

BP_NOTIFY_HOOK(bp_hook_newframe, bp_notify_newframe, bp_orig_newframe)
BP_NOTIFY_HOOK(bp_hook_launch,   bp_notify_launch,   bp_orig_launch)
BP_NOTIFY_HOOK(bp_hook_load,     bp_notify_load,     bp_orig_load)
BP_NOTIFY_HOOK(bp_hook_save,     bp_notify_save,     bp_orig_save)
BP_INTERCEPT_HOOK(bp_hook_console, bp_intercept_console, bp_orig_console)

namespace bp {

// ------------------------------------------------------------------ провайдеры для Lua
namespace {

typedef void (__cdecl *ConPrintf_t)(char*, ...);
ConPrintf_t g_conprintf = nullptr;

void con_print(const char* s) {
    bp::console_tap(s);                                   // копия для консоли ядра (bp.devconsole)
    if (!g_conprintf) { log_line(s); return; }
    // ConPrintf игры собирает строку в буфер фиксированного размера: длинный текст переполняет его и роняет игру
    // (EIP = 0). Печатаем построчно, кусками не длиннее kChunk байт.
    const size_t kChunk = 200;
    std::string t = plat::to_game_text(s);
    size_t i = 0;
    while (i < t.size()) {
        size_t nl = t.find('\n', i);
        size_t end = nl == std::string::npos ? t.size() : nl + 1;
        while (i < end) {
            size_t n = end - i < kChunk ? end - i : kChunk;
            std::string part = t.substr(i, n);
            if (n == kChunk && part.back() != '\n') part += '\n';
            g_conprintf((char*)"%s", (char*)part.c_str());
            i += n;
        }
    }
}

int con_exec(const char* cmd) {
    if (!bp_orig_console) return 0;
    return ((int (__cdecl*)(const char*))bp_orig_console)(cmd);
}

// Игрок ищется так же, как это делает сама игра (game.dll+0x10020, вызывается из 20 мест, в т.ч. ADDHEALTH/KILL):
//   t_entity* e = sv_ent[(short)clGetFocus(10)];  if (e && e->type == 'play') ...
// sv_ent: массив из 4096 указателей в vital.dll (до cl_ent ровно 0x4000 байт); type: FourCC по смещению +8.
// Хук t_player::RecalcGeneralHealth для этого не годится: он срабатывает и для NPC.
typedef int (__cdecl *clGetFocus_t)(int);
clGetFocus_t g_clGetFocus = nullptr;
uintptr_t    g_sv_ent = 0;
const int      kMaxEntities = 4096;
const uint32_t kTypePlayer  = 0x706c6179;   // 'play'
const int      kFocusPlayer = 10;

uintptr_t player_ptr() {
    if (!g_clGetFocus || !g_sv_ent) return 0;
    int id = (short)g_clGetFocus(kFocusPlayer);
    if (id < 0 || id >= kMaxEntities) return 0;
    uint32_t p = 0, type = 0;
    if (!plat::safe_read(g_sv_ent + id * 4, &p, 4) || !p) return 0;
    if (!plat::safe_read(p + 8, &type, 4) || type != kTypePlayer) return 0;
    return p;
}

std::vector<void*> g_enabled;

bool make_hook(const char* label, const char* symbol, void* detour, void** orig, const char* dll = "game.dll") {
    uintptr_t target = plat::proc_address(dll, symbol);
    if (!target) { logf("хук %s: символ %s не найден в %s, пропущен", label, symbol, dll); return false; }
    MH_STATUS st = MH_CreateHook((void*)target, detour, orig);
    if (st != MH_OK) { logf("хук %s: MH_CreateHook -> %s", label, MH_StatusToString(st)); return false; }
    st = bp::mh::enable((void*)target);
    if (st != MH_OK) { logf("хук %s: MH_EnableHook -> %s", label, MH_StatusToString(st)); return false; }
    g_enabled.push_back((void*)target);
    logf("хук %s установлен (%s = %p)", label, symbol, (void*)target);
    return true;
}

} // namespace

Providers hooks_providers() {
    Providers p;
    p.player_ptr = player_ptr;
    p.console_print = con_print;
    p.console_exec = con_exec;
    p.open_libs = [](lua_State* L) { gfx::open_lua(L); hud::open_lua(L); gametex::open_lua(L); pose::open_lua(L); ai::open_lua(L); combat::open_lua(L); nav::open_lua(L); frontend::reset(); frontend::open_lua(L); aseq::open(L); mpnet::open(L); rescache::open(L); plrhook::open_lua(L); gameblock::open_lua(L); clguard::open_lua(L); open_carshot(L); };
    return p;
}


bool hooks_install(const Config& cfg) {
    g_cfg_copy = cfg;
    MH_STATUS st = MH_Initialize();
    if (st != MH_OK && st != MH_ERROR_ALREADY_INITIALIZED) { logf("MH_Initialize -> %s", MH_StatusToString(st)); return false; }
    // хуки — в очередь, включение одним MH_ApplyQueued при выходе (см. mh_batch.h); RAII — и на ранних return
    struct Batch {
        Batch() { bp::mh::g_batch = true; }
        ~Batch() {
            bp::mh::g_batch = false;
            MH_STATUS a = MH_ApplyQueued();
            if (a != MH_OK) logf("хуки: MH_ApplyQueued -> %s", MH_StatusToString(a));
        }
    } batch;

    fix_reshade_dinput_iat();
    uintptr_t cp = plat::proc_address("vital.dll", "?ConPrintf@@YAXPADZZ");
    g_conprintf = (ConPrintf_t)cp;
    logf("vital.dll!ConPrintf = %p", (void*)cp);
    g_clGetFocus = (clGetFocus_t)plat::proc_address("vital.dll", "clGetFocus");
    g_sv_ent     = plat::proc_address("vital.dll", "?sv_ent@@3PAPAVt_entity@@A");
    logf("vital.dll!clGetFocus = %p, sv_ent = %p", (void*)g_clGetFocus, (void*)g_sv_ent);

    if (!cfg.disable_frame_hook)
        make_hook("frame", "gameNewFrame", (void*)&bp_hook_newframe, &bp_orig_newframe);
    if (!cfg.disable_console_hook)
        make_hook("console", "gameConParseCmd", (void*)&bp_hook_console, &bp_orig_console);
    if (!cfg.disable_event_hooks) {
        make_hook("launch", "gameLaunch", (void*)&bp_hook_launch, &bp_orig_launch);
        make_hook("load",   "gameLoad",   (void*)&bp_hook_load,   &bp_orig_load);
        make_hook("save",   "gameSave",   (void*)&bp_hook_save,   &bp_orig_save);
        make_hook("kill",   "?hpObjectDestroyed@@YAXKFFH@Z", (void*)&hook_objdestroyed, (void**)&g_orig_objdestroyed);
        make_hook("car_use", "?UseCommand@t_car@@UAEXFFGE@Z", (void*)&hook_car_use, (void**)&g_orig_car_use);
        make_hook("walk_goal", "?MakeGoProgram@t_walkunit@@QAEXQAMPAUt_wpath@@HHHHHH@Z", (void*)&hook_goprog, (void**)&g_orig_goprog);
        make_hook("focus_ray", "?bmTraceRayInObjSpace@@YAFFQAM0M@Z", (void*)&hook_rayobj, (void**)&g_orig_rayobj);
        make_hook("bullet", "?DoCreateBullet@t_weapon@@QAEXGQAM0MH@Z", (void*)&hook_bullet, (void**)&g_orig_bullet);
        make_hook("melee", "?svHit@t_hitweapon@@QAEXFQAM0@Z", (void*)&hook_svhit, (void**)&g_orig_svhit);
        make_hook("shot_player", "?shot@t_player@@UAEXGGQAM0MFFF@Z", (void*)&hook_shot_player, (void**)&g_orig_shot_player);
        make_hook("shot_npc", "?shot@t_npc@@UAEXGGQAM0MFFF@Z", (void*)&hook_shot_npc, (void**)&g_orig_shot_npc);
        make_hook("shot_mhitman", "?shot@t_mhitman@@UAEXGGQAM0MFFF@Z", (void*)&hook_shot_mhitman, (void**)&g_orig_shot_mhitman);
        make_hook("shot_robot", "?shot@t_robot@@UAEXGGQAM0MFFF@Z", (void*)&hook_shot_robot, (void**)&g_orig_shot_robot);
        make_hook("shot_car", "?shot@t_car@@UAEXGGQAM0MFFF@Z", (void*)&hook_shot_car, (void**)&g_orig_shot_car);
        make_hook("explode_car", "?Explode@t_car@@UAEXQAMMFFH@Z", (void*)&hook_car_explode, (void**)&g_orig_car_explode);
        g_veh[0].shot = g_orig_shot_car; g_veh[0].expl = g_orig_car_explode;
        make_hook("shot_heli", g_veh[1].shot_sym, (void*)&hook_veh_shot<1>, (void**)&g_veh[1].shot);
        make_hook("explode_heli", g_veh[1].expl_sym, (void*)&hook_veh_expl<1>, (void**)&g_veh[1].expl);
        make_hook("shot_plane", g_veh[2].shot_sym, (void*)&hook_veh_shot<2>, (void**)&g_veh[2].shot);
        make_hook("explode_plane", g_veh[2].expl_sym, (void*)&hook_veh_expl<2>, (void**)&g_veh[2].expl);
        make_hook("shot_ship", g_veh[3].shot_sym, (void*)&hook_veh_shot<3>, (void**)&g_veh[3].shot);
        make_hook("explode_ship", g_veh[3].expl_sym, (void*)&hook_veh_expl<3>, (void**)&g_veh[3].expl);
        make_hook("shot_tank", g_veh[4].shot_sym, (void*)&hook_veh_shot<4>, (void**)&g_veh[4].shot);
        make_hook("explode_tank", g_veh[4].expl_sym, (void*)&hook_veh_expl<4>, (void**)&g_veh[4].expl);
        make_hook("shot_sam", g_veh[5].shot_sym, (void*)&hook_veh_shot<5>, (void**)&g_veh[5].shot);
        make_hook("explode_sam", g_veh[5].expl_sym, (void*)&hook_veh_expl<5>, (void**)&g_veh[5].expl);
        make_hook("shot_vulcan", g_veh[6].shot_sym, (void*)&hook_veh_shot<6>, (void**)&g_veh[6].shot);
        make_hook("explode_vulcan", g_veh[6].expl_sym, (void*)&hook_veh_expl<6>, (void**)&g_veh[6].expl);
        make_hook("vehicle_bullet", "?DoCreateBullet@t_virtualweapon@@QAEXFHQAM0MH@Z", (void*)&hook_vbullet, (void**)&g_orig_vbullet);
        make_hook("explosion", "?doCreateExplosion@@YAXQAMHFF@Z", (void*)&hook_explosion, (void**)&g_orig_explosion);
        make_hook("car_proximity", "?CheckProximity@t_car@@UAEXXZ", (void*)&hook_prox, (void**)&g_orig_prox);
        {   // mapLoadDone без экспорта — по адресу (проверка начала функции: mov eax, [0x627F57B0])
            uintptr_t game = (uintptr_t)GetModuleHandleA("game.dll");
            uint8_t head[5] = {};
            if (game && bp::plat::safe_read(game + 0xB5A60, head, 5) && head[0] == 0xA1) {
                void* target = (void*)(game + 0xB5A60);
                if (MH_CreateHook(target, (void*)&hook_mapcell, (void**)&g_orig_mapcell) == MH_OK && bp::mh::enable(target) == MH_OK) {
                    g_enabled.push_back(target);
                    logf("хук map_cell установлен (game.dll+0xB5A60 = %p)", target);
                } else logf("хук map_cell: не установлен");
            } else logf("хук map_cell: начало функции не совпало — пропущен");
        }
        make_hook("focus", "clGetFocus", (void*)&hook_focus, (void**)&g_orig_focus, "vital.dll");
        make_hook("sv_frame", "?svNewFrame@@YAXXZ", (void*)&hook_sv_frame, (void**)&g_orig_sv_frame, "vital.dll");
        make_hook("dialog_start", "?dlgStart@@YAHHHH@Z", (void*)&hook_dlg_start, (void**)&g_orig_dlg_start);
        g_trigget = (TrigGet_t)GetProcAddress(GetModuleHandleA("vital.dll"), "?TrigerGet@@YAGGK@Z");
        {   // катсцены: game.dll+0xC4780 без экспорта — по адресу (проверка начала: sub esp, 0x200)
            uintptr_t game = (uintptr_t)GetModuleHandleA("game.dll");
            uint8_t head[6] = {};
            if (game && bp::plat::safe_read(game + 0xC4780, head, 6) && head[0] == 0x81 && head[1] == 0xEC && head[2] == 0x00 && head[3] == 0x02) {
                void* target = (void*)(game + 0xC4780);
                if (MH_CreateHook(target, (void*)&hook_cutscene, (void**)&g_cs_orig) == MH_OK && bp::mh::enable(target) == MH_OK) {
                    g_enabled.push_back(target);
                    logf("хук cutscene установлен (game.dll+0xC4780 = %p)", target);
                } else { g_cs_orig = 0; logf("хук cutscene: не установлен"); }
            } else logf("хук cutscene: начало функции не совпало — пропущен");
        }
        make_hook("trigger_set", "?TrigerSet@@YAXGKE@Z", (void*)&hook_trigset, (void**)&g_orig_trigset, "vital.dll");
        make_hook("mission_take", "?missionTake@@YAXH@Z", (void*)&hook_mtake, (void**)&g_orig_mtake);
        make_hook("mission_failed", "?missionFailed@@YAXHH@Z", (void*)&hook_mfailed, (void**)&g_orig_mfailed);
        make_hook("mission_remove", "missionRemove", (void*)&hook_mremove, (void**)&g_orig_mremove);
        make_hook("mission_accomplish", "missionAccomplish", (void*)&hook_maccomplish, (void**)&g_orig_maccomplish);
        make_hook("save_file", "?lsmSaveFile@@YAHPAD@Z", (void*)&hook_lsm_save, (void**)&g_orig_lsm_save, "vital.dll");
        make_hook("load_file", "?lsmLoadFile@@YAHPAD@Z", (void*)&hook_lsm_load, (void**)&g_orig_lsm_load, "vital.dll");
        install_dealer_hook();
        install_create_hook();
        ai::install();
        combat::install();
    }
    if (!cfg.disable_gui) { gfx::set_present_tick(present_tick); gfx::install_game_hooks(); }
    if (!cfg.disable_hud_hooks) { hud::install(); pose::install(); }
    frontend::install();                               // меню мультиплеера вместо главного меню Xenus (-mpmenu)
    logf("хуков установлено: %u", (unsigned)g_enabled.size());
    return true;
}

void hooks_shutdown() {
    gfx::shutdown();
    hud::shutdown();
    pose::shutdown();
    MH_DisableHook(MH_ALL_HOOKS);
    MH_Uninitialize();
    g_enabled.clear();
}

} // namespace bp
