// ИИ юнитов (docs/reverse-notes.md «Состояния ИИ пеших», «Бой бойцов»).
//
// game.dll!t_mhitman::AutomatSetState(int) (vtable +0xC8, thiscall, ret 4) — единственная смена состояния у t_mhitman и
// t_npc: её зовут обработчики состояний, сигналы (выстрел, ранение), восприятие (увидел врага — атака). Мод, который
// ведёт юнита сам (бег в укрытие в «пустом» состоянии 36, удержание позиции в 46), без замка теряет его через кадр.
//   ai.lock(id, состояние, секунд)  — пока не истекло, любые смены состояния этого юнита, кроме смерти, игнорируются
//                                     (сама смена на «состояние» проходит); ai.unlock(id)
//   ai.locked(id) -> состояние, осталось секунд | nil
//   ai.vetoes() -> сколько смен состояния отклонено (всего), ai.last_veto(id) -> какое состояние игра хотела последним
//   ai.allow_enemies(id, {id, …}) — юнит может внести во враги только этих (по виду и по звуку: перехват
//   t_unit::SetEnemyInfoLo / SetSndEnemyInfoLo, через которые проходят все способы узнать о враге); ai.allow_enemies(id)
//   — снять ограничение. Бойцы активностей: только противники, Сол — нет (иначе игра каждый кадр наводит на Сола).
//   ai.blocked() -> сколько попыток внести «чужого» врага отклонено
//   ai.script(id, true|false) — бой юнита ведёт мод: когда игре нужна новая боевая программа
//     (t_mhitman::MakeAttackProgram — программа пуста, истёк таймер перестроения, мало патронов), вместо неё событие
//     "attack_plan" {id}; обработчик ставит ev.handled = true и сам даёт программу (ai.stand, путь навигатора).
//     Стреляет по-прежнему игра (FireFrame — каждый кадр в бою по цели из таблицы врагов).
//   ai.stand(юнит, секунд, присесть, спокойно) — в программу юнита: стоять (или присев) столько, оружие наготове
//   (спокойно = true — руки опущены, как у прохожего)
#include "ai.h"
#include "compat.h"
#include "log.h"
#include "platform.h"
#include "MinHook.h"
#include "mh_batch.h"
#include "lua.h"
#include "lauxlib.h"
#include "lua_host.h"

#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>

#include <atomic>
#include <cstdint>
#include <cstring>
#include <map>
#include <set>
#include <mutex>

namespace bp {
namespace ai {
namespace {

const int kOffId = 0x14;          // i16 номер сущности
const int kOffState = 0x938;      // i32 состояние
const int kDead = 10, kInitDead = 31;

struct Lock { int state; double until; int last_veto = 0; };
std::mutex g_mu;
std::map<int, Lock> g_locks;
std::atomic<unsigned> g_vetoes{ 0 };
std::map<int, std::set<int>> g_allow;      // [id юнита] = кого можно вносить во враги
std::set<int> g_scripted;                  // бой ведёт мод (MakeAttackProgram -> событие attack_plan)
std::atomic<unsigned> g_plans{ 0 }, g_plans_default{ 0 };

typedef void(__fastcall* Plan_t)(void* self, void* edx);
Plan_t g_orig_plan = nullptr;
void __fastcall hook_plan(void* self, void* edx) {
    int16_t id = -1;
    bool scripted = false;
    if (self && plat::safe_read((uintptr_t)self + kOffId, &id, 2)) {
        std::lock_guard<std::mutex> l(g_mu);
        scripted = g_scripted.count(id) != 0;
    }
    if (scripted) {
        bool handled = false;
        bp::LuaHost::get().fire_event_table("attack_plan", [&](lua_State* L) {
            lua_pushinteger(L, id); lua_setfield(L, -2, "id");
        }, [&](lua_State* L) {
            lua_getfield(L, -1, "handled"); handled = lua_toboolean(L, -1) != 0; lua_pop(L, 1);
        });
        ++g_plans;
        if (handled) return;
        ++g_plans_default;
    }
    g_orig_plan(self, edx);
}

// команда программы ходьбы (t_walkanimcmd, 0x70 байт): +0 код, +4 ноги/торс, +8 торс, +0xC время — как у игры
typedef void* (__cdecl* MemNew_t)(unsigned);
typedef void* (__fastcall* ListAdd_t)(void* list, void* data);
bool add_cmd(uintptr_t unit, uint32_t code, uint32_t a4, uint32_t a8, float t) {
    static MemNew_t mem_new = (MemNew_t)plat::proc_address("vital.dll", "?memNew@@YAPAXI@Z");
    static ListAdd_t list_add = (ListAdd_t)plat::proc_address("vital.dll", "?List_AddToEnd@@YIPAUstruct_list@@AAPAU1@PAX@Z");
    if (!mem_new || !list_add || !unit) return false;
    uint8_t* c = (uint8_t*)mem_new(0x70);
    if (!c) return false;
    memset(c, 0, 0x70);
    *(uint32_t*)(c + 0) = code;
    *(uint32_t*)(c + 4) = a4;
    *(uint32_t*)(c + 8) = a8;
    *(float*)(c + 0xC) = t;
    list_add((void*)(unit + 0xACC), c);
    return true;
}
std::atomic<unsigned> g_blocked{ 0 };

// можно ли юниту self внести enemy во враги
bool enemy_allowed(void* self, void* enemy) {
    if (!self || !enemy) return true;
    int16_t id = 0, eid = 0;
    if (!plat::safe_read((uintptr_t)self + kOffId, &id, 2) || !plat::safe_read((uintptr_t)enemy + kOffId, &eid, 2)) return true;
    std::lock_guard<std::mutex> l(g_mu);
    auto it = g_allow.find(id);
    if (it == g_allow.end()) return true;
    if (it->second.count(eid)) return true;
    ++g_blocked;
    return false;
}
typedef void(__fastcall* EnemyLo_t)(void* self, void* edx, void* enemy, float t, float* pos, void* u2, float f);
typedef void(__fastcall* SndEnemyLo_t)(void* self, void* edx, void* enemy, float* pos);
EnemyLo_t g_orig_enemy_lo = nullptr;
SndEnemyLo_t g_orig_snd_lo = nullptr;
void __fastcall hook_enemy_lo(void* self, void* edx, void* enemy, float t, float* pos, void* u2, float f) {
    if (enemy_allowed(self, enemy)) g_orig_enemy_lo(self, edx, enemy, t, pos, u2, f);
}
void __fastcall hook_snd_lo(void* self, void* edx, void* enemy, float* pos) {
    if (enemy_allowed(self, enemy)) g_orig_snd_lo(self, edx, enemy, pos);
}

double now() {
    static LARGE_INTEGER f = [] { LARGE_INTEGER x; QueryPerformanceFrequency(&x); return x; }();
    LARGE_INTEGER c; QueryPerformanceCounter(&c);
    return (double)c.QuadPart / (double)f.QuadPart;
}

typedef void(__fastcall* SetState_t)(void* self, void* edx, int st);
SetState_t g_orig = nullptr, g_orig_walk = nullptr, g_orig_unit = nullptr;

// состояние можно менять? (нет замка, замок истёк, это смерть или то самое состояние)
bool allowed(void* self, int st) {
    if (!self || st == kDead || st == kInitDead) return true;
    int16_t id = 0;
    if (!plat::safe_read((uintptr_t)self + kOffId, &id, 2)) return true;
    std::lock_guard<std::mutex> l(g_mu);
    auto it = g_locks.find(id);
    if (it == g_locks.end()) return true;
    if (now() > it->second.until) { g_locks.erase(it); return true; }
    if (st == it->second.state) return true;
    it->second.last_veto = st;
    ++g_vetoes;
    return false;
}
void __fastcall hook_set_state_walk(void* self, void* edx, int st) { if (allowed(self, st)) g_orig_walk(self, edx, st); }
void __fastcall hook_set_state_unit(void* self, void* edx, int st) { if (allowed(self, st)) g_orig_unit(self, edx, st); }

void __fastcall hook_set_state(void* self, void* edx, int st) {
    if (allowed(self, st)) g_orig(self, edx, st);           // игра хочет другое — держим решение мода
}

int l_lock(lua_State* L) {
    int id = (int)luaL_checkinteger(L, 1), st = (int)luaL_checkinteger(L, 2);
    double sec = luaL_optnumber(L, 3, 5.0);
    std::lock_guard<std::mutex> l(g_mu);
    Lock& k = g_locks[id];
    k.state = st; k.until = now() + sec;
    return 0;
}
int l_unlock(lua_State* L) {
    int id = (int)luaL_checkinteger(L, 1);
    std::lock_guard<std::mutex> l(g_mu);
    g_locks.erase(id);
    return 0;
}
int l_locked(lua_State* L) {
    int id = (int)luaL_checkinteger(L, 1);
    std::lock_guard<std::mutex> l(g_mu);
    auto it = g_locks.find(id);
    if (it == g_locks.end() || now() > it->second.until) return 0;
    lua_pushinteger(L, it->second.state);
    lua_pushnumber(L, it->second.until - now());
    return 2;
}
int l_last_veto(lua_State* L) {
    int id = (int)luaL_checkinteger(L, 1);
    std::lock_guard<std::mutex> l(g_mu);
    auto it = g_locks.find(id);
    if (it == g_locks.end() || !it->second.last_veto) return 0;
    lua_pushinteger(L, it->second.last_veto);
    return 1;
}
int l_vetoes(lua_State* L) { lua_pushinteger(L, g_vetoes.load()); return 1; }
int l_allow_enemies(lua_State* L) {
    int id = (int)luaL_checkinteger(L, 1);
    std::lock_guard<std::mutex> l(g_mu);
    if (lua_isnoneornil(L, 2)) { g_allow.erase(id); return 0; }
    luaL_checktype(L, 2, LUA_TTABLE);
    std::set<int>& s = g_allow[id];
    s.clear();
    int n = (int)lua_rawlen(L, 2);
    for (int i = 1; i <= n; ++i) { lua_rawgeti(L, 2, i); s.insert((int)lua_tointeger(L, -1)); lua_pop(L, 1); }
    return 0;
}
int l_blocked(lua_State* L) { lua_pushinteger(L, g_blocked.load()); return 1; }
int l_script(lua_State* L) {
    int id = (int)luaL_checkinteger(L, 1);
    bool on = lua_isnoneornil(L, 2) ? true : lua_toboolean(L, 2) != 0;
    std::lock_guard<std::mutex> l(g_mu);
    if (on) g_scripted.insert(id); else g_scripted.erase(id);
    return 0;
}
int l_stand(lua_State* L) {
    uintptr_t unit = (uintptr_t)luaL_checkinteger(L, 1);   // указатель юнита
    float t = (float)luaL_optnumber(L, 2, 2.0);
    bool crouch = lua_toboolean(L, 3) != 0;
    bool calm = lua_toboolean(L, 4) != 0;      // спокойно (0x200), а не «оружие наготове» (0x201)
    int pose = calm ? 0x200 : 0x201;
    // 0x200 — стоять (оружие наготове 0x201, как в атаке игры); 0xE — присесть (так игра «прицеливается» из укрытия)
    bool ok = crouch ? add_cmd(unit, 0xE, pose, 0, t) : add_cmd(unit, 0x200, pose, pose, t);
    lua_pushboolean(L, ok);
    return 1;
}
int l_plans(lua_State* L) { lua_pushinteger(L, g_plans.load()); lua_pushinteger(L, g_plans_default.load()); return 2; }
int l_available(lua_State* L) { lua_pushboolean(L, g_orig != nullptr); return 1; }

} // namespace

bool hook_one(const char* sym, void* detour, void** orig) {
    uintptr_t fn = plat::proc_address("game.dll", sym);
    if (!fn) { logf("ai: %s не найден", sym); return false; }
    if (!bp::compat::hook_target("game.dll",sym,fn)) return false;
    if (MH_CreateHook((void*)fn, detour, orig) != MH_OK || bp::mh::enable((void*)fn) != MH_OK) {
        logf("ai: хук %s не встал", sym); *orig = nullptr; return false;
    }
    logf("хук ai_state установлен (%s = %p)", sym, (void*)fn);
    return true;
}

void install() {
    // все три смены состояния пеших: своя у t_mhitman (её зовут через таблицу методов) и базовые, которые зовут напрямую
    hook_one("?AutomatSetState@t_mhitman@@UAEXH@Z", (void*)&hook_set_state, (void**)&g_orig);
    hook_one("?AutomatSetState@t_walkunit@@UAEXH@Z", (void*)&hook_set_state_walk, (void**)&g_orig_walk);
    hook_one("?AutomatSetState@t_unit@@UAEXH@Z", (void*)&hook_set_state_unit, (void**)&g_orig_unit);
    // враги: все пути «узнать о враге» (увидел, сообщили, услышал)
    hook_one("?SetEnemyInfoLo@t_unit@@QAEXPAV1@MQAM1M@Z", (void*)&hook_enemy_lo, (void**)&g_orig_enemy_lo);
    hook_one("?SetSndEnemyInfoLo@t_unit@@QAEXPAV1@QAM@Z", (void*)&hook_snd_lo, (void**)&g_orig_snd_lo);
    // боевая программа: для юнитов «под модом» — решает Lua
    hook_one("?MakeAttackProgram@t_mhitman@@QAEXXZ", (void*)&hook_plan, (void**)&g_orig_plan);
}

void open_lua(lua_State* L) {
    static const luaL_Reg fns[] = {
        { "lock", l_lock }, { "unlock", l_unlock }, { "locked", l_locked }, { "last_veto", l_last_veto },
        { "vetoes", l_vetoes }, { "available", l_available }, { "allow_enemies", l_allow_enemies }, { "blocked", l_blocked },
        { "script", l_script }, { "stand", l_stand }, { "plans", l_plans },
        { nullptr, nullptr } };
    luaL_newlib(L, fns);
    lua_setglobal(L, "ai");
    std::lock_guard<std::mutex> l(g_mu);
    g_locks.clear();                                          // новое состояние Lua — старые замки прочь
    g_allow.clear();
    g_scripted.clear();
}

} // namespace ai
} // namespace bp
