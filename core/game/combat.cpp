// Стрельба NPC — своя логика, родное исполнение (docs/reverse-notes.md «Бой бойцов», «Стрельба NPC»).
//
// game.dll!t_mhitman::FireFrame (vtable +0x1FC, у t_npc та же) и t_robot::FireFrame (солдаты, тип 'robo': оружие
// устроено так же, свои таймеры +0x103D0 / +0x10354, выстрел — t_virtualweapon::DoFire прямо на оружии) каждый кадр
// в бою решают, стрелять ли. Родная логика:
// стрелять можно только через 3 с после записи о цели (каждое обновление записи сдвигает отсчёт) и не раньше 2 с после
// каждого перестроения боевой программы — отсюда «смотрят друг на друга и не стреляют», выстрелы «раз через раз».
// Здесь решение — своё:
//   * цель — первая запись таблицы врагов (флаг 8 «знает, где»); видит ли — своя трасса от глаз к груди цели;
//   * реакция: увидел (снова) — через 0.25–0.7 с (дальше — дольше; уже в перестрелке — быстрее);
//   * очереди по оружию: магазин ≤ 8 — одиночные / двойки, ≥ 20 — очереди 3–6, дробовик — одиночные с паузой;
//     темп выстрелов внутри очереди — у оружия (svFire);
//   * ПОПАДАНИЕ — модель, а не случайный разброс: на каждый выстрел — вероятность попасть (мастерство стрелка ×
//     дальность оружия × движение стрелка / цели × цель присела × прицелился / отдача в очереди × подавление ×
//     темнота × сложность игры × сколько тела цели видно из-за укрытия; вслепую — почти ноль). Попал — часть тела по
//     весам (голова / грудь / живот / руки / ноги; близко и метко — чаще голова, далеко — центр массы, присевшему —
//     реже ноги, за укрытием — только видимые), пуля — точно в эту точку (кости цели — bp::ragdoll::body_points,
//     нет отрисовки — смещения от точки юнита). Промах — пуля мимо, в 35–110 см от цели (свист, рикошет по стене).
//     Урон по части считает игра по месту попадания. Пулю делает игра (DoFire → DoCreateBullet), разброс юнита на
//     время выстрела — почти ноль (у дробовика — конус дроби);
//   * потерял из виду — до BLIND_TIME стреляет туда, где видел (на подавление), шире;
//   * подавление: пули рядом (игрока и NPC) — хуже целится, реже стреляет (а модули Lua прячут его в укрытие);
//   * корпус не к цели (больше ±25°) — кадр родному коду (он разворачивает бойца).
// Исполнение — как у игры: код оружия (+0x101C2), svFire — темп, патроны, звук; бит 4 — выстрел: DoFire (vtable
// +0x1F8) и смена кадра анимации выстрела (+0x101C0, +0x10248); бит 8 — перезарядка (команда 0x200/0xA8 на длину
// анимации); бит 1 — конец очереди оружия. В конце кадра — vtable +0x3C (как у игры).
//   combat.enable(true|false), combat.enabled()
//   combat.set(ключ, значение) — reaction_min/max, spread, blind_time, range, burst_auto_min/max, pause_min/max …
//   combat.stats() -> { frames, own, fired, reloads, blind, held_reaction, passed }
//   combat.suppression(id) -> 0..2
#include "combat.h"
#include "compat.h"
#include "ragdoll.h"
#include "lua_host.h"
#include "log.h"
#include "platform.h"
#include "MinHook.h"
#include "mh_batch.h"
#include "lua.h"
#include "lauxlib.h"

#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>

#include <atomic>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <map>
#include <mutex>
#include <random>
#include <string>

namespace bp {
namespace combat {
namespace {

// ---------------------------------------------------------------- поля юнита (bp.known.entity)
const int O_ID = 0x14, O_POS = 0x20, O_STATE = 0x938, O_YAW = 0xBA4, O_ALERT = 0x6488;
const int O_ENEMY_COUNT = 0xAC8, O_ENEMIES = 0x94C, O_ENEMY_FLAGS = 0x950, O_ENEMY_POS = 0x95C;
const int O_KIND = 0x100E4, O_WEAPON = 0x10178, O_MAG = 0x10180, O_MAG_SIZE = 0x1017C, O_DISP = 0x10194;
const int O_ANIMBITS = 0x101C0, O_WPNCODE = 0x101C2, O_SHOTS = 0x10248, O_MELEE = 0x1022C, O_MODEL = 0xAD8;
const int O_RIGID = 0x928, O_RB_VEL = 0x1BC;

// ---------------------------------------------------------------- настройки
struct Cfg {
    bool on = false;                 // по умолчанию родная стрельба (своя — COMBAT on)
    float range = 15000.0f;         // см
    float reaction_min = 0.25f, reaction_max = 0.7f;
    float reaction_far = 0.35f;      // + к реакции на дальних (за 40 м)
    float spread = 0.018f;           // рад: базовый разброс (стоит, близко, прицелился)
    float aim_h = 20.0f;             // см над точкой цели (+0x20 — уровень таза; FireFrame целит +20 — 0x620F7C30)
    float spread_far = 1.0f;         // множитель за каждые 30 м
    float spread_moving = 1.9f, spread_target_moving = 1.3f, spread_settle = 1.8f, settle_time = 0.8f;
    float spread_supp = 1.2f;        // × (1 + подавление × это)
    float blind_time = 1.5f, blind_spread = 2.6f;
    int burst_semi_min = 1, burst_semi_max = 2;
    int burst_auto_min = 3, burst_auto_max = 6;
    float pause_semi_min = 0.35f, pause_semi_max = 0.8f;
    float pause_auto_min = 0.45f, pause_auto_max = 1.1f;
    float pause_shotgun_min = 0.8f, pause_shotgun_max = 1.3f;
    float pause_supp = 0.6f;         // + к паузе × подавление
    float supp_near = 250.0f, supp_add = 0.35f, supp_decay = 0.35f;
    float speak_chance = 0.25f;
    // модель попаданий
    float acc = 0.6f;                // базовая вероятность попасть (стоит, близко, прицелился, всё видно)
    float acc_elite = 1.25f;         // «меткий» по модели игры (mdlGetVarInt(модель, 1) == 1)
    float range_pistol = 2200, range_shotgun = 1100, range_auto = 3500, range_rifle = 5000;   // см: дальность «вдвое хуже»
    float acc_moving = 0.55f, acc_target_moving = 0.75f, acc_target_crouch = 0.8f;
    float acc_first = 0.7f;          // первый выстрел после реакции (прицел ещё «садится» settle_time)
    float acc_recoil = 0.88f;        // × на каждый следующий выстрел очереди
    float acc_supp = 0.4f;           // × (1 − подавление × это)
    float acc_blind = 0.12f;         // вслепую
    float acc_min = 0.02f, acc_max = 0.92f;
    float w_head = 8, w_chest = 32, w_belly = 20, w_arm = 9, w_leg = 11;   // веса частей тела
    float miss_min = 35, miss_max = 110;   // см: промах — мимо на столько
} g_cfg;
std::map<int, float> g_side_skill;   // [фракция] = множитель меткости
std::map<int, float> g_unit_skill;   // [номер] = множитель меткости (моды, активности)

struct State {
    int target = -1;
    double seen_since = -1, last_seen = -100, next_burst = 0, aim_since = 0;
    int burst_left = 0;
    int burst_shot = 0;              // какой по счёту выстрел очереди (отдача)
    float lx = 0, ly = 0, lz = 0;    // где цель видели последний раз (грудь)
    bool spoke = false;
};
std::recursive_mutex g_mu;   // повторно: DoFire -> DoCreateBullet -> наш hook_vbullet -> on_bullet
std::map<int, State> g_state;
struct Supp { float v = 0; double t = 0; };
std::map<int, Supp> g_supp;
std::mt19937 g_rng{ 12345 };
struct Stats { unsigned frames = 0, own = 0, fired = 0, reloads = 0, blind = 0, held = 0, passed = 0, robot = 0,
               hits = 0, misses = 0, part[7] = {}, at_player = 0, hits_player = 0; } g_stats;
const char* PART_NAMES[7] = { "голова", "грудь", "живот", "лев. рука", "пр. рука", "лев. нога", "пр. нога" };

float frand(float a, float b) { std::uniform_real_distribution<float> d(a, b); return d(g_rng); }
int irand(int a, int b) { std::uniform_int_distribution<int> d(a, b); return d(g_rng); }

// ---------------------------------------------------------------- игра
typedef void(__fastcall* Frame_t)(void* self, void* edx);
Frame_t g_orig_frame = nullptr, g_orig_frame_robot = nullptr;
typedef void(__fastcall* WpnDoFire_t)(void* wpn, void* edx, float* from, float* dir, int a3);
WpnDoFire_t g_wpn_dofire = nullptr;
const int O_ROBOT_SHOTS = 0x10354, O_ROBOT_LAST = 0x103D0;
typedef int(__fastcall* SvFire_t)(void* wpn, void* edx);
typedef int(__cdecl* WpnCode_t)(int kind);
typedef int(__fastcall* LegsClass_t)(void* self, void* edx, unsigned cls);
typedef void(__fastcall* PrgClear_t)(void* self, void* edx, int);
typedef void(__fastcall* PrgAdd_t)(void* self, void* edx, void* cmd);
typedef float(__fastcall* Speak_t)(void* self, void* edx, int phrase, int a, int b);
typedef void* (__cdecl* MemNew_t)(unsigned);
typedef float(__cdecl* TimeLen_t)(int model, int anim);
typedef void(__fastcall* DoFire_t)(void* self, void* edx, float* from, float* dir);
typedef void(__fastcall* Vfn_t)(void* self, void* edx);
SvFire_t g_svfire = nullptr; WpnCode_t g_wpncode = nullptr; LegsClass_t g_legs = nullptr; PrgClear_t g_prgclear = nullptr;
PrgAdd_t g_prgadd = nullptr; Speak_t g_speak = nullptr; MemNew_t g_memnew = nullptr; TimeLen_t g_timelen = nullptr;
float* g_now = nullptr;               // время игры (то же, что FireFrame читает через [0x620E9440])
uintptr_t g_sv_ent = 0;

template <class T> bool rd(uintptr_t a, T& v) { return plat::safe_read(a, &v, sizeof(T)); }
template <class T> T get(uintptr_t a) { T v{}; plat::safe_read(a, &v, sizeof(T)); return v; }
template <class T> void put(uintptr_t a, T v) { *(T*)a = v; }

uintptr_t unit_by_id(int id) {
    if (!g_sv_ent || id <= 0 || id >= 0x1000) return 0;
    uint32_t p = 0;
    if (!rd(g_sv_ent + (uintptr_t)id * 4, p)) return 0;
    return p;
}

float supp_of(int id, double now) {
    auto it = g_supp.find(id);
    if (it == g_supp.end()) return 0;
    float v = it->second.v - (float)(now - it->second.t) * g_cfg.supp_decay;
    if (v <= 0) { g_supp.erase(it); return 0; }
    return v;
}

float speed_of(uintptr_t u) {
    uint32_t rb = get<uint32_t>(u + O_RIGID);
    if (!rb) return 0;
    float v[3];
    if (!plat::safe_read(rb + O_RB_VEL, v, 12)) return 0;
    return std::sqrt(v[0] * v[0] + v[2] * v[2]);
}

// высота глаз / дула над точкой юнита — как у FireFrame: присел (0x2000) +50, лёжа (0x40) −40, стоя +120
float eye_h(uintptr_t u) {
    if (g_legs && g_legs((void*)u, nullptr, 0x2000)) return 50.0f;
    if (g_legs && g_legs((void*)u, nullptr, 0x40)) return -40.0f;
    return 120.0f;
}

// случайное отклонение направления в конусе angle (рад)
void jitter(float* d, float angle) {
    float ux = -d[2], uz = d[0];                              // вбок (в горизонтали)
    float ul = std::sqrt(ux * ux + uz * uz); if (ul < 1e-5f) { ux = 1; uz = 0; ul = 1; }
    ux /= ul; uz /= ul;
    float vx = -d[1] * uz, vy = d[2] * ux - d[0] * uz, vz = d[1] * ux;   // вверх (перпендикуляр)
    float r = angle * std::sqrt(frand(0, 1)), a = frand(0, 6.2831853f);
    float s = std::sin(a) * r, c = std::cos(a) * r;
    d[0] += ux * c + vx * s; d[1] += vy * s; d[2] += uz * c + vz * s;
    float l = std::sqrt(d[0] * d[0] + d[1] * d[1] + d[2] * d[2]);
    d[0] /= l; d[1] /= l; d[2] /= l;
}

// ---------------------------------------------------------------- модель попаданий
typedef int(__cdecl* VarInt_t)(int model, int var);
VarInt_t g_varint = nullptr;
uintptr_t g_game = 0;

// точки тела цели: по костям, иначе — от точки юнита (уровень таза): голова +62, грудь +30, живот +5, руки — грудь ±22
// вбок, ноги −45 ±12; присел — ниже
void target_points(uintptr_t t, int tid, const float* tp, const float* from, float pts[7][3], bool crouch) {
    ragdoll::BodyPoints b;
    if (ragdoll::body_points(tid, b)) {
        const float* src[7] = { b.head, b.chest, b.belly, b.larm, b.rarm, b.lleg, b.rleg };
        for (int i = 0; i < 7; ++i) memcpy(pts[i], src[i], 12);
        return;
    }
    float sx = -(tp[2] - from[2]), sz = tp[0] - from[0];              // вбок от линии стрелок — цель
    float sl = std::sqrt(sx * sx + sz * sz); if (sl < 1) { sx = 1; sz = 0; sl = 1; }
    sx /= sl; sz /= sl;
    float k = crouch ? 0.55f : 1.0f;
    float off[7][2] = { { 0, 62 }, { 0, 30 }, { 0, 5 }, { 22, 28 }, { -22, 28 }, { 12, -45 }, { -12, -45 } };
    for (int i = 0; i < 7; ++i) {
        float h = off[i][1] * (off[i][1] > 0 ? k : 0.6f);
        pts[i][0] = tp[0] + sx * off[i][0]; pts[i][1] = tp[1] + h; pts[i][2] = tp[2] + sz * off[i][0];
    }
}

// видна ли точка тела из глаз (конец луча — за 25 см до точки: в само тело луч упирается)
bool part_visible(const float* eye, const float* pt, int shooter) {
    float d[3] = { pt[0] - eye[0], pt[1] - eye[1], pt[2] - eye[2] };
    float l = std::sqrt(d[0] * d[0] + d[1] * d[1] + d[2] * d[2]);
    if (l < 80) return true;
    float a[3] = { eye[0] + d[0] * (60 / l), eye[1] + d[1] * (60 / l), eye[2] + d[2] * (60 / l) };
    float b[3] = { eye[0] + d[0] * ((l - 25) / l), eye[1] + d[1] * ((l - 25) / l), eye[2] + d[2] * ((l - 25) / l) };
    return ragdoll::line_clear(a, b, (short)shooter);
}

float weapon_range(uint8_t kind, int mag_size) {
    if (kind == 8) return g_cfg.range_shotgun;
    if (mag_size >= 20) return g_cfg.range_auto;
    if (mag_size > 0 && mag_size <= 8) return g_cfg.range_pistol;
    return g_cfg.range_rifle;
}

// ---------------------------------------------------------------- своя FireFrame
// true — кадр обработан (родная не нужна)
bool own_frame(uintptr_t u, bool robot) {
    if (!g_now || !g_svfire || !g_wpncode) return false;
    double now = *g_now;
    uint8_t kind = get<uint8_t>(u + O_KIND);
    if (kind == 0x1D || kind == 9) return false;                         // копьё / без оружия — как в игре
    if (!robot && get<int>(u + O_MELEE)) return false;                  // рукопашная — родная (у солдат поле другое)
    if (get<int>(u + O_ENEMY_COUNT) < 1) return false;
    uint16_t flags = get<uint16_t>(u + O_ENEMY_FLAGS);
    if (!(flags & 8)) return false;                                      // не знает, где враг — пусть ищет (родная)
    int tid = get<int>(u + O_ENEMIES);
    uintptr_t t = unit_by_id(tid);
    if (!t || get<int>(t + O_STATE) == 10) return false;
    int id = get<int16_t>(u + O_ID);
    float me[3], tp[3];
    plat::safe_read(u + O_POS, me, 12);
    plat::safe_read(t + O_POS, tp, 12);
    float dx = tp[0] - me[0], dz = tp[2] - me[2];
    float dist = std::sqrt(dx * dx + dz * dz);
    if (dist > g_cfg.range) return false;
    // корпус к цели? (как у игры: cos ≥ 0.9) — нет: разворачивает родная
    float yaw = get<float>(u + O_YAW);
    float tyaw = std::atan2(dx, dz);
    if (std::cos(tyaw - yaw) < 0.9f && std::cos(std::atan2(dz, dx) - yaw) < 0.9f) { ++g_stats.passed; return false; }

    std::lock_guard<std::recursive_mutex> l(g_mu);
    State& st = g_state[id];
    if (st.target != tid) { st = State(); st.target = tid; }
    float eye[3] = { me[0], me[1] + eye_h(u), me[2] };
    // точка юнита (+0x20) — на уровне таза (у Сола 100 см над землёй): грудь — +20, как целится сама игра
    float chest[3] = { tp[0], tp[1] + g_cfg.aim_h, tp[2] };
    // видит ли: трасса, концы — на 60 см от тел
    float ex = chest[0] - eye[0], ey = chest[1] - eye[1], ez = chest[2] - eye[2];
    float el = std::sqrt(ex * ex + ey * ey + ez * ez);
    bool visible = false;
    if (el > 1.0f) {
        float k0 = 60.0f / el, k1 = (el - 60.0f) / el;
        float a[3] = { eye[0] + ex * k0, eye[1] + ey * k0, eye[2] + ez * k0 };
        float b[3] = { eye[0] + ex * k1, eye[1] + ey * k1, eye[2] + ez * k1 };
        visible = ragdoll::line_clear(a, b, (short)id);
    }
    float supp = supp_of(id, now);
    float* aim = chest;
    bool blind = false;
    if (visible) {
        if (now - st.last_seen > 0.6) {                                   // увидел (снова) — реакция
            st.seen_since = now;
            st.aim_since = now;
            st.spoke = false;
        }
        st.last_seen = now;
        st.lx = chest[0]; st.ly = chest[1]; st.lz = chest[2];
        float react = g_cfg.reaction_min + (g_cfg.reaction_max - g_cfg.reaction_min) * frand(0, 1)
                    + (dist > 4000 ? g_cfg.reaction_far : 0) + supp * 0.3f;
        if (get<uint8_t>(u + O_ALERT) == 2 && st.burst_left == 0 && now - st.next_burst < 3) react *= 0.5f;   // уже в перестрелке
        if (now - st.seen_since < react) { ++g_stats.held; goto done; }
    } else if (now - st.last_seen < g_cfg.blind_time) {
        blind = true;                                                     // туда, где видел, — на подавление
        static float lp[3]; lp[0] = st.lx; lp[1] = st.ly; lp[2] = st.lz;
        aim = lp;
    } else {
        goto done;                                                        // не видит — не стреляет вслепую
    }
    if (now < st.next_burst) goto done;
    {
        int mag_size = get<int>(u + O_MAG_SIZE);
        bool shotgun = kind == 8;
        bool autow = mag_size >= 20;
        if (st.burst_left <= 0) {
            st.burst_shot = 0;
            st.burst_left = shotgun ? 1 : autow ? irand(g_cfg.burst_auto_min, g_cfg.burst_auto_max)
                                                : irand(g_cfg.burst_semi_min, g_cfg.burst_semi_max);
            if (blind) st.burst_left = std::max(1, st.burst_left / 2);
        }
        // код оружия — как у игры
        int code = g_wpncode(kind) | (get<uint16_t>(u + O_ANIMBITS) & 0xFFE0);
        put<uint16_t>(u + O_WPNCODE, (uint16_t)code);
        int r = g_svfire((void*)(u + O_WEAPON), nullptr);
        if (r & 4) {
            // ---- модель попадания: вероятность -> часть тела -> точка (попал) / мимо (промах)
            bool crouch = g_legs && g_legs((void*)t, nullptr, 0x2000);
            float pts[7][3];
            target_points(t, tid, tp, eye, pts, crouch);
            float w[7] = { g_cfg.w_head, g_cfg.w_chest, g_cfg.w_belly, g_cfg.w_arm, g_cfg.w_arm, g_cfg.w_leg, g_cfg.w_leg };
            float skill = 1.0f;
            if (g_varint && g_varint(get<uint16_t>(u + 0xAD8), 1) == 1) skill *= g_cfg.acc_elite;
            { auto it = g_side_skill.find(get<uint8_t>(u + 0xAFC)); if (it != g_side_skill.end()) skill *= it->second; }
            { auto it = g_unit_skill.find(id); if (it != g_unit_skill.end()) skill *= it->second; }
            if (dist < 1000 && skill > 1.1f) w[0] *= 1.6f;                 // близко и метко — чаще в голову
            if (dist > 4000) { w[0] *= 0.5f; w[3] *= 0.8f; w[4] *= 0.8f; w[5] *= 0.8f; w[6] *= 0.8f; }   // далеко — центр массы
            if (crouch) { w[5] *= 0.4f; w[6] *= 0.4f; }
            float wsum = 0, wvis = 0;
            for (int i = 0; i < 7; ++i) {
                wsum += w[i];
                if (!blind && !part_visible(eye, pts[i], id)) w[i] = 0;   // за укрытием — не выбрать
                wvis += w[i];
            }
            float p = g_cfg.acc * skill;
            float range = weapon_range(kind, mag_size);
            p *= 1.0f / (1.0f + (dist / range) * (dist / range));
            if (speed_of(u) > 150) p *= g_cfg.acc_moving;
            if (speed_of(t) > 250) p *= g_cfg.acc_target_moving;
            if (crouch) p *= g_cfg.acc_target_crouch;
            float settle = (float)std::min(1.0, (now - st.aim_since) / std::max(0.05f, g_cfg.settle_time));
            p *= g_cfg.acc_first + (1.0f - g_cfg.acc_first) * settle;
            p *= std::pow(g_cfg.acc_recoil, (float)st.burst_shot);
            p *= 1.0f - std::min(1.0f, supp) * g_cfg.acc_supp;
            if (g_game) {
                float light = get<float>(g_game + 0x116CDC);                    // время суток игры: 1 день … 0.5 ночь
                if (light > 0 && light <= 1) p *= 0.55f + 0.45f * light;
                uint8_t diff = get<uint8_t>(g_game + 0x11F6F8);
                p *= diff == 0 ? 0.8f : diff >= 2 ? 1.15f : 1.0f;
            }
            if (blind) p *= g_cfg.acc_blind;
            else p *= 0.4f + 0.6f * (wsum > 0 ? wvis / wsum : 0);             // сколько тела видно из-за укрытия
            p = std::max(g_cfg.acc_min, std::min(g_cfg.acc_max, p));
            bool hit = (blind || wvis > 0) && frand(0, 1) < p;
            int part = 1;
            if (hit && wvis > 0) {
                float rr = frand(0, wvis);
                for (int i = 0; i < 7; ++i) { if (rr < w[i]) { part = i; break; } rr -= w[i]; }
            }
            float target_pt[3];
            memcpy(target_pt, blind ? aim : pts[part], 12);
            if (!hit) {
                // промах: мимо цели на 35–110 см — вбок / вверх, не в тело
                float vx = target_pt[0] - eye[0], vz = target_pt[2] - eye[2];
                float vl = std::sqrt(vx * vx + vz * vz); if (vl < 1) vl = 1;
                float sx = -vz / vl, sz = vx / vl;
                float a = frand(-1.2f, 1.2f) + (frand(0, 1) < 0.5f ? 0 : 3.14159f);   // вправо / влево, чуть вверх-вниз
                float r = frand(g_cfg.miss_min, g_cfg.miss_max);
                target_pt[0] += sx * std::cos(a) * r; target_pt[2] += sz * std::cos(a) * r;
                target_pt[1] += std::fabs(std::sin(a)) * r * 0.8f - 10;
                ++g_stats.misses;
            } else {
                ++g_stats.hits;
                if (!blind) ++g_stats.part[part];
            }
            bool at_player = get<uint32_t>(t + 8) == 0x706C6179u;              // 'play'
            if (at_player) { ++g_stats.at_player; if (hit) ++g_stats.hits_player; }
            st.burst_shot++;
            float d[3] = { target_pt[0] - eye[0], target_pt[1] - eye[1], target_pt[2] - eye[2] };
            float dl = std::sqrt(d[0] * d[0] + d[1] * d[1] + d[2] * d[2]);
            if (dl < 1) dl = 1;
            d[0] /= dl; d[1] /= dl; d[2] /= dl;
            float muzzle[3] = { eye[0] + d[0] * 100, eye[1] + d[1] * 100, eye[2] + d[2] * 100 };
            jitter(d, 0.0015f);                                              // точно в точку (почти)
            float disp = get<float>(u + O_DISP);
            put<float>(u + O_DISP, kind == 8 ? 0.035f : 0.0005f);            // у дробовика — конус дроби
            if (robot) {
                // солдат — как t_robot::FireFrame: выстрел самим оружием, флаг выстрела, его счётчик и время
                if (g_wpn_dofire) g_wpn_dofire((void*)(u + O_WEAPON), nullptr, muzzle, d, 0);
                put<uint8_t>(u + O_WPNCODE + 1, get<uint8_t>(u + O_WPNCODE + 1) | 4);
                put<float>(u + O_ROBOT_LAST, (float)now);
                put<int>(u + O_ROBOT_SHOTS, get<int>(u + O_ROBOT_SHOTS) + 1);
            } else {
                uintptr_t vt = get<uint32_t>(u);
                DoFire_t dofire = (DoFire_t)get<uint32_t>(vt + 0x1F8);
                if (dofire) dofire((void*)u, nullptr, muzzle, d);
                put<int>(u + O_SHOTS, get<int>(u + O_SHOTS) + 1);
            }
            put<float>(u + O_DISP, disp);
            // кадр анимации выстрела — как у игры
            uint16_t ab = get<uint16_t>(u + O_ANIMBITS);
            uint16_t nb = (uint16_t)((((ab & 0xFFFC) + 4) ^ ab) & 0x1C ^ ab);
            put<uint16_t>(u + O_ANIMBITS, nb);
            ++g_stats.fired;
            if (blind) ++g_stats.blind;
            if (false && !st.spoke && g_speak && frand(0, 1) < g_cfg.speak_chance) {   // реплики 0x17FA.. — про гранату: выкл
                st.spoke = true;
                g_speak((void*)u, nullptr, 0x17FA + irand(0, 3), 0, tid);
            }
            if (--st.burst_left <= 0) {
                float pmin = shotgun ? g_cfg.pause_shotgun_min : autow ? g_cfg.pause_auto_min : g_cfg.pause_semi_min;
                float pmax = shotgun ? g_cfg.pause_shotgun_max : autow ? g_cfg.pause_auto_max : g_cfg.pause_semi_max;
                st.next_burst = now + frand(pmin, pmax) + supp * g_cfg.pause_supp;
            }
        }
        if (r & 8) {                                                      // перезарядка — как у игры
            ++g_stats.reloads;
            put<int>(u + (robot ? O_ROBOT_SHOTS : O_SHOTS), 0);
            if (g_prgclear && g_prgadd && g_memnew && g_timelen) {
                g_prgclear((void*)u, nullptr, 0);
                uint8_t* c = (uint8_t*)g_memnew(0x70);
                if (c) {
                    memset(c, 0, 0x70);
                    *(uint32_t*)c = 0x200; *(uint32_t*)(c + 4) = 0xA8;
                    *(float*)(c + 0xC) = g_timelen(get<uint16_t>(u + O_MODEL), 0xA8);
                    g_prgadd((void*)u, nullptr, c);
                }
            }
            st.burst_left = 0;
            st.next_burst = now + 0.3;
        }
        if (r & 1) put<int>(u + (robot ? O_ROBOT_SHOTS : O_SHOTS), 0);
    }
done:
    {
        uintptr_t vt = get<uint32_t>(u);
        Vfn_t fn = (Vfn_t)get<uint32_t>(vt + 0x3C);
        if (fn) fn((void*)u, nullptr);
    }
    ++g_stats.own;
    return true;
}

void __fastcall hook_frame(void* self, void* edx) {
    ++g_stats.frames;
    bool done = false;
    if (g_cfg.on && self) {
        try { done = own_frame((uintptr_t)self, false); } catch (...) { done = false; }
    }
    if (!done) g_orig_frame(self, edx);
}
void __fastcall hook_frame_robot(void* self, void* edx) {
    ++g_stats.frames;
    ++g_stats.robot;
    bool done = false;
    if (g_cfg.on && self && g_wpn_dofire) {
        try { done = own_frame((uintptr_t)self, true); } catch (...) { done = false; }
    }
    if (!done) g_orig_frame_robot(self, edx);
}

// ---------------------------------------------------------------- пули NPC: событие и подавление
typedef void(__fastcall* VBullet_t)(void* self, void* edx, short a1, int a2, float* from, float* dir, float spread, int a6);
VBullet_t g_orig_vbullet = nullptr;
void __fastcall hook_vbullet(void* self, void* edx, short a1, int a2, float* from, float* dir, float spread, int a6) {
    g_orig_vbullet(self, edx, a1, a2, from, dir, spread, a6);
    float o[3], d[3];
    if (!from || !dir || !plat::safe_read((uintptr_t)from, o, 12) || !plat::safe_read((uintptr_t)dir, d, 12)) return;
    int shooter = -1;
    uintptr_t unit = (uintptr_t)self - O_WEAPON;
    uint32_t type = 0;
    if (plat::safe_read(unit + 8, &type, 4) && (type == 0x656E7063u || type == 0x6D68746Du || type == 0x726F626Fu))   // enpc / mhtm / robo
        shooter = get<int16_t>(unit + O_ID);
    try {
        on_bullet(o, d, shooter);
        LuaHost::get().fire_event_table("npc_shot", [&](lua_State* L) {
            lua_pushnumber(L, o[0]); lua_setfield(L, -2, "x");
            lua_pushnumber(L, o[1]); lua_setfield(L, -2, "y");
            lua_pushnumber(L, o[2]); lua_setfield(L, -2, "z");
            lua_pushnumber(L, d[0]); lua_setfield(L, -2, "dx");
            lua_pushnumber(L, d[1]); lua_setfield(L, -2, "dy");
            lua_pushnumber(L, d[2]); lua_setfield(L, -2, "dz");
            lua_pushinteger(L, shooter); lua_setfield(L, -2, "shooter");
        }, nullptr);
    } catch (...) {}
}

// ---------------------------------------------------------------- Lua
int l_enable(lua_State* L) { g_cfg.on = lua_toboolean(L, 1) != 0; return 0; }
int l_enabled(lua_State* L) { lua_pushboolean(L, g_cfg.on && g_orig_frame); return 1; }
int l_set(lua_State* L) {
    std::string k = luaL_checkstring(L, 1);
    float v = (float)luaL_checknumber(L, 2);
    std::lock_guard<std::recursive_mutex> l(g_mu);
    struct F { const char* n; float* p; } fl[] = {
        { "range", &g_cfg.range }, { "aim_h", &g_cfg.aim_h }, { "reaction_min", &g_cfg.reaction_min }, { "reaction_max", &g_cfg.reaction_max },
        { "reaction_far", &g_cfg.reaction_far }, { "spread", &g_cfg.spread }, { "spread_far", &g_cfg.spread_far },
        { "spread_moving", &g_cfg.spread_moving }, { "spread_target_moving", &g_cfg.spread_target_moving },
        { "spread_settle", &g_cfg.spread_settle }, { "settle_time", &g_cfg.settle_time }, { "spread_supp", &g_cfg.spread_supp },
        { "blind_time", &g_cfg.blind_time }, { "blind_spread", &g_cfg.blind_spread }, { "pause_semi_min", &g_cfg.pause_semi_min },
        { "pause_semi_max", &g_cfg.pause_semi_max }, { "pause_auto_min", &g_cfg.pause_auto_min }, { "pause_auto_max", &g_cfg.pause_auto_max },
        { "pause_shotgun_min", &g_cfg.pause_shotgun_min }, { "pause_shotgun_max", &g_cfg.pause_shotgun_max },
        { "pause_supp", &g_cfg.pause_supp }, { "supp_near", &g_cfg.supp_near }, { "supp_add", &g_cfg.supp_add },
        { "supp_decay", &g_cfg.supp_decay }, { "speak_chance", &g_cfg.speak_chance },
        { "acc", &g_cfg.acc }, { "acc_elite", &g_cfg.acc_elite }, { "range_pistol", &g_cfg.range_pistol },
        { "range_shotgun", &g_cfg.range_shotgun }, { "range_auto", &g_cfg.range_auto }, { "range_rifle", &g_cfg.range_rifle },
        { "acc_moving", &g_cfg.acc_moving }, { "acc_target_moving", &g_cfg.acc_target_moving },
        { "acc_target_crouch", &g_cfg.acc_target_crouch }, { "acc_first", &g_cfg.acc_first }, { "acc_recoil", &g_cfg.acc_recoil },
        { "acc_supp", &g_cfg.acc_supp }, { "acc_blind", &g_cfg.acc_blind }, { "acc_min", &g_cfg.acc_min }, { "acc_max", &g_cfg.acc_max },
        { "w_head", &g_cfg.w_head }, { "w_chest", &g_cfg.w_chest }, { "w_belly", &g_cfg.w_belly }, { "w_arm", &g_cfg.w_arm },
        { "w_leg", &g_cfg.w_leg }, { "miss_min", &g_cfg.miss_min }, { "miss_max", &g_cfg.miss_max } };
    for (auto& f : fl) if (k == f.n) { *f.p = v; lua_pushboolean(L, 1); return 1; }
    struct I { const char* n; int* p; } il[] = { { "burst_semi_min", &g_cfg.burst_semi_min }, { "burst_semi_max", &g_cfg.burst_semi_max },
        { "burst_auto_min", &g_cfg.burst_auto_min }, { "burst_auto_max", &g_cfg.burst_auto_max } };
    for (auto& i : il) if (k == i.n) { *i.p = (int)v; lua_pushboolean(L, 1); return 1; }
    lua_pushboolean(L, 0);
    return 1;
}
int l_stats(lua_State* L) {
    lua_newtable(L);
    lua_pushinteger(L, g_stats.frames); lua_setfield(L, -2, "frames");
    lua_pushinteger(L, g_stats.own); lua_setfield(L, -2, "own");
    lua_pushinteger(L, g_stats.fired); lua_setfield(L, -2, "fired");
    lua_pushinteger(L, g_stats.reloads); lua_setfield(L, -2, "reloads");
    lua_pushinteger(L, g_stats.blind); lua_setfield(L, -2, "blind");
    lua_pushinteger(L, g_stats.held); lua_setfield(L, -2, "held_reaction");
    lua_pushinteger(L, g_stats.passed); lua_setfield(L, -2, "turning");
    lua_pushinteger(L, g_stats.robot); lua_setfield(L, -2, "soldier_frames");
    lua_pushinteger(L, g_stats.hits); lua_setfield(L, -2, "hits");
    lua_pushinteger(L, g_stats.misses); lua_setfield(L, -2, "misses");
    lua_pushinteger(L, g_stats.at_player); lua_setfield(L, -2, "at_player");
    lua_pushinteger(L, g_stats.hits_player); lua_setfield(L, -2, "hits_player");
    lua_newtable(L);
    for (int i = 0; i < 7; ++i) { lua_pushinteger(L, g_stats.part[i]); lua_setfield(L, -2, PART_NAMES[i]); }
    lua_setfield(L, -2, "parts");
    return 1;
}
// combat.side_skill(фракция, множитель) / combat.unit_skill(номер, множитель | nil) — меткость
int l_side_skill(lua_State* L) {
    std::lock_guard<std::recursive_mutex> l(g_mu);
    g_side_skill[(int)luaL_checkinteger(L, 1)] = (float)luaL_checknumber(L, 2);
    return 0;
}
int l_unit_skill(lua_State* L) {
    std::lock_guard<std::recursive_mutex> l(g_mu);
    int id = (int)luaL_checkinteger(L, 1);
    if (lua_isnoneornil(L, 2)) g_unit_skill.erase(id); else g_unit_skill[id] = (float)luaL_checknumber(L, 2);
    return 0;
}

int l_suppression(lua_State* L) {
    int id = (int)luaL_checkinteger(L, 1);
    std::lock_guard<std::recursive_mutex> l(g_mu);
    lua_pushnumber(L, g_now ? supp_of(id, *g_now) : 0);
    return 1;
}

} // namespace

void on_bullet(const float* origin, const float* dir, int shooter) {
    if (!g_now) return;
    ragdoll::NearHit hits[16];
    int n = ragdoll::near_ray(origin, dir, g_cfg.supp_near, hits, 16);
    if (n <= 0) return;
    double now = *g_now;
    std::lock_guard<std::recursive_mutex> l(g_mu);
    for (int i = 0; i < n; ++i) {
        if (hits[i].id == shooter) continue;
        Supp& s = g_supp[hits[i].id];
        float v = supp_of(hits[i].id, now);
        Supp& s2 = g_supp[hits[i].id];
        s2.v = std::min(2.0f, v + g_cfg.supp_add * (1.0f - hits[i].dist / g_cfg.supp_near * 0.5f));
        s2.t = now;
        (void)s;
    }
}

void install() {
    HMODULE gm = GetModuleHandleA("game.dll");
    if ((uintptr_t)gm != 0x62000000) { logf("combat: game.dll другой сборки — стрельба NPC родная"); return; }
    const uintptr_t fire=plat::proc_address("game.dll","?FireFrame@t_mhitman@@UAEXXZ");
    if (!bp::compat::hook_target("game.dll","?FireFrame@t_mhitman@@UAEXXZ",fire)) return;
    float* now=nullptr; float probe=0;
    if (!plat::safe_read(0x620E9440,&now,sizeof now) || !now ||
        !plat::safe_read(reinterpret_cast<uintptr_t>(now),&probe,sizeof probe)) {
        logf("compat: combat timer address unavailable"); return;
    }
    g_now = now;
    g_game = (uintptr_t)gm;
    g_varint = (VarInt_t)plat::proc_address("vital.dll", "?mdlGetVarInt@@YAHHH@Z");                                           // как FireFrame: [0x620E9440] -> время
    g_sv_ent = plat::proc_address("vital.dll", "?sv_ent@@3PAPAVt_entity@@A");
    g_svfire = (SvFire_t)plat::proc_address("game.dll", "?svFire@t_virtualweapon@@QAEHXZ");
    g_wpncode = (WpnCode_t)plat::proc_address("game.dll", "?upgradeGetWeaponCodeByKind@@YAHH@Z");
    g_legs = (LegsClass_t)plat::proc_address("game.dll", "?IsLegsClass@t_walkunit@@QAEHK@Z");
    g_prgclear = (PrgClear_t)plat::proc_address("game.dll", "?prgClear@t_walkunit@@QAEXH@Z");
    g_prgadd = (PrgAdd_t)plat::proc_address("game.dll", "?prgAddCmd@t_walkunit@@QAEXPAUt_walkanimcmd@@@Z");
    g_speak = (Speak_t)plat::proc_address("game.dll", "?Speak@t_walkunit@@UAEMHHH@Z");
    g_memnew = (MemNew_t)plat::proc_address("vital.dll", "?memNew@@YAPAXI@Z");
    g_timelen = (TimeLen_t)plat::proc_address("vital.dll", "?mdlGetTimeLen@@YAMHH@Z");
    uintptr_t ff = plat::proc_address("game.dll", "?FireFrame@t_mhitman@@UAEXXZ");
    if (ff && g_now && g_svfire && g_wpncode &&
        MH_CreateHook((void*)ff, (void*)&hook_frame, (void**)&g_orig_frame) == MH_OK && bp::mh::enable((void*)ff) == MH_OK)
        logf("хук combat установлен (t_mhitman::FireFrame = %p) — стрельба NPC своя", (void*)ff);
    else { logf("combat: FireFrame не перехвачен — стрельба NPC родная"); g_orig_frame = nullptr; }
    // солдаты (t_robot)
    g_wpn_dofire = (WpnDoFire_t)plat::proc_address("game.dll", "?DoFire@t_virtualweapon@@QAEXQAM0H@Z");
    uintptr_t rf = plat::proc_address("game.dll", "?FireFrame@t_robot@@UAEXXZ");
    if (rf && bp::compat::hook_target("game.dll","?FireFrame@t_robot@@UAEXXZ",rf) && g_now && g_svfire && g_wpncode && g_wpn_dofire &&
        MH_CreateHook((void*)rf, (void*)&hook_frame_robot, (void**)&g_orig_frame_robot) == MH_OK && bp::mh::enable((void*)rf) == MH_OK)
        logf("хук combat_soldier установлен (t_robot::FireFrame = %p) — стрельба солдат своя", (void*)rf);
    uintptr_t vb = plat::proc_address("game.dll", "?DoCreateBullet@t_virtualweapon@@QAEXFHQAM0MH@Z");
    if (vb && MH_CreateHook((void*)vb, (void*)&hook_vbullet, (void**)&g_orig_vbullet) == MH_OK && bp::mh::enable((void*)vb) == MH_OK)
        logf("хук npc_bullet установлен (t_virtualweapon::DoCreateBullet = %p)", (void*)vb);
}

void open_lua(lua_State* L) {
    static const luaL_Reg fns[] = {
        { "enable", l_enable }, { "enabled", l_enabled }, { "set", l_set }, { "stats", l_stats },
        { "suppression", l_suppression }, { "side_skill", l_side_skill }, { "unit_skill", l_unit_skill }, { nullptr, nullptr } };
    luaL_newlib(L, fns);
    lua_setglobal(L, "combat");
    std::lock_guard<std::recursive_mutex> l(g_mu);
    g_state.clear();
}

} // namespace combat
} // namespace bp
