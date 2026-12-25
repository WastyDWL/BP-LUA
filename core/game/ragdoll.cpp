// Рагдолл (docs/reverse-notes.md «Анимация персонажей», bp.known.render).
//
// Данные модели — из объекта анимации рисуемой сущности (арг. 1 расчёта позы verender2):
//   +8  байт — число узлов N; +0xC — таблица узлов по 43 байта (байт +0 — родитель, 0xFF — нет; +1 — имя);
//   +0x24 — пары матриц 4×3 на узел по 96 байт: B⁻¹ (обратная исходной) и B (исходная поза кости в модели).
// Матрицы скиннинга S (12 float, строки поворота 0..8 и сдвиг 9..11, вектор-строка: p' = p·R + t) связаны
// с мировой матрицей кости W как S = B⁻¹·W, т. е. W = B·S.
//
// Физика — твёрдые тела (XPBD: Müller и др., «Detailed Rigid Body Simulation with Extended Position Based
// Dynamics»): 11 частей тела — капсулы с массой и инерцией (таз, грудь, голова, плечи, предплечья с кистями,
// бёдра, голени со стопами); суставы — точки крепления + пределы: колени и локти — шарниры (сгиб 0..150°),
// бёдра, плечи, шея, поясница — конус отклонения и предел скручивания. Пол и стены — трассировка мира
// (vital.dll!wldTraceSegment) раз в кадр; на земле — трение покоя, без отскока. Каждая кость игры повторяет
// движение своей части (пальцы — кисти, лицо и шляпа — головы, ключицы — груди).
//
// Lua (таблица pose):
//   pose.ragdoll(id [, vx, vy, vz [, часть]]) — сделать тело рагдоллом (толчок, см/с; часть — номер тела,
//       по умолчанию грудь); pose.ragdoll_stop(id | nil); pose.ragdolls() -> число; pose.ragdoll_info(id)
#include "ragdoll.h"
#include "log.h"
#include "platform.h"
#include "lua.h"
#include "lauxlib.h"

#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>

#include <algorithm>
#include <cctype>
#include <cmath>
#include <cstring>
#include <initializer_list>
#include <map>
#include <mutex>
#include <string>
#include <vector>

namespace bp {
namespace ragdoll {
namespace {

// ---------------------------------------------------------------- векторы, кватернионы, матрицы
struct V { float x = 0, y = 0, z = 0; };
inline V operator+(V a, V b) { return { a.x + b.x, a.y + b.y, a.z + b.z }; }
inline V operator-(V a, V b) { return { a.x - b.x, a.y - b.y, a.z - b.z }; }
inline V operator*(V a, float k) { return { a.x * k, a.y * k, a.z * k }; }
inline float dot(V a, V b) { return a.x * b.x + a.y * b.y + a.z * b.z; }
inline V cross(V a, V b) { return { a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x }; }
inline float len(V a) { return std::sqrt(dot(a, a)); }
inline V norm(V a) { float l = len(a); return l > 1e-6f ? a * (1.0f / l) : V{ 0, 1, 0 }; }
const float PI = 3.14159265f, DEG = PI / 180.0f;

struct Q { float w = 1, x = 0, y = 0, z = 0; };
Q qmul(Q a, Q b) {
    return { a.w * b.w - a.x * b.x - a.y * b.y - a.z * b.z, a.w * b.x + a.x * b.w + a.y * b.z - a.z * b.y,
             a.w * b.y - a.x * b.z + a.y * b.w + a.z * b.x, a.w * b.z + a.x * b.y - a.y * b.x + a.z * b.w };
}
Q qnorm(Q q) { float l = std::sqrt(q.w * q.w + q.x * q.x + q.y * q.y + q.z * q.z); if (l < 1e-9f) return Q(); return { q.w / l, q.x / l, q.y / l, q.z / l }; }
Q qconj(Q q) { return { q.w, -q.x, -q.y, -q.z }; }
V qrot(Q q, V v) {                                    // q·v·q*
    V u{ q.x, q.y, q.z };
    V t = cross(u, v) * 2.0f;
    return v + t * q.w + cross(u, t);
}
// q += 0.5·[0, ω]·q (поворот на малый вектор ω)
Q qadd(Q q, V w, float k) {
    Q d = qmul(Q{ 0, w.x * k, w.y * k, w.z * k }, q);
    q.w += 0.5f * d.w; q.x += 0.5f * d.x; q.y += 0.5f * d.y; q.z += 0.5f * d.z;
    return qnorm(q);
}

struct M { float r[9]; V t; };                       // строки r[0..2], r[3..5], r[6..8] (вектор-строка); сдвиг t
M from12(const float* f) { M m; memcpy(m.r, f, 36); m.t = { f[9], f[10], f[11] }; return m; }
void to12(const M& m, float* f) { memcpy(f, m.r, 36); f[9] = m.t.x; f[10] = m.t.y; f[11] = m.t.z; }
V xform(V p, const M& m) {
    return { p.x * m.r[0] + p.y * m.r[3] + p.z * m.r[6] + m.t.x,
             p.x * m.r[1] + p.y * m.r[4] + p.z * m.r[7] + m.t.y,
             p.x * m.r[2] + p.y * m.r[5] + p.z * m.r[8] + m.t.z };
}
M mul(const M& a, const M& b) {
    M o;
    for (int i = 0; i < 3; ++i)
        for (int j = 0; j < 3; ++j)
            o.r[i * 3 + j] = a.r[i * 3] * b.r[j] + a.r[i * 3 + 1] * b.r[3 + j] + a.r[i * 3 + 2] * b.r[6 + j];
    o.t = xform(a.t, b);
    return o;
}
// обратная аффинная (вектор-строка: p' = p·R + t  ->  p = (p' − t)·R⁻¹)
M inverse(const M& m) {
    const float* a = m.r;
    float c0 = a[4] * a[8] - a[5] * a[7], c1 = a[5] * a[6] - a[3] * a[8], c2 = a[3] * a[7] - a[4] * a[6];
    float det = a[0] * c0 + a[1] * c1 + a[2] * c2;
    M o;
    if (std::fabs(det) < 1e-12f) { o = m; return o; }
    float k = 1.0f / det;
    o.r[0] = c0 * k; o.r[1] = (a[2] * a[7] - a[1] * a[8]) * k; o.r[2] = (a[1] * a[5] - a[2] * a[4]) * k;
    o.r[3] = c1 * k; o.r[4] = (a[0] * a[8] - a[2] * a[6]) * k; o.r[5] = (a[2] * a[3] - a[0] * a[5]) * k;
    o.r[6] = c2 * k; o.r[7] = (a[1] * a[6] - a[0] * a[7]) * k; o.r[8] = (a[0] * a[4] - a[1] * a[3]) * k;
    M tmp = o; tmp.t = { 0, 0, 0 };
    V t = xform(m.t, tmp);
    o.t = { -t.x, -t.y, -t.z };
    return o;
}
// 3×3 (столбцовая): умножение на вектор, транспонирование
struct M3 { float m[9]; };
V mv(const M3& a, V v) { return { a.m[0] * v.x + a.m[1] * v.y + a.m[2] * v.z, a.m[3] * v.x + a.m[4] * v.y + a.m[5] * v.z, a.m[6] * v.x + a.m[7] * v.y + a.m[8] * v.z }; }

// ---------------------------------------------------------------- тела и суставы
enum Part { B_PELVIS, B_CHEST, B_HEAD, B_LUA, B_LFA, B_RUA, B_RFA, B_LTH, B_LCA, B_RTH, B_RCA, B_LFT, B_RFT, B_BELLY, B_COUNT };
inline bool is_foot(int i) { return i == B_LFT || i == B_RFT; }
inline bool is_leg(int i) { return i == B_LTH || i == B_LCA || i == B_RTH || i == B_RCA || is_foot(i); }

struct Rigid {
    V x, xp, v;                    // центр масс, прошлый, скорость
    Q q, qp; V w;                  // ориентация (из положения в момент старта), прошлая, угловая скорость
    float inv_m = 0;
    M3 inv_I;                      // обратная инерция в локальной системе (= мировой в момент старта)
    float inv_m0 = 0; M3 inv_I0 = {};  // до закрепления (сидящий): вернуть, если тело подняли
    V a, b; float rad = 5;         // капсула: концы относительно центра (локально), радиус
    float floor_a = -1e9f, floor_b = -1e9f, floor_m = -1e9f;
    V fa0, fb0, fm0;               // концы и середина в начале кадра (стены)
    V cx0;                         // центр в момент старта (для перевода костей)
};
// сустав: точки крепления ra (в теле a), rb (в теле b) — локально; оси для пределов — локально в своих телах
struct Joint {
    int a, b; V ra, rb;
    int kind;                      // 0 — шаровой (конус + скручивание), 1 — шарнир (сгиб)
    V axis_a, axis_b;              // шаровой: ось конуса в a и ось кости в b; шарнир: ось шарнира в a и в b
    V ref_a, ref_b;                // перпендикуляры к оси (скручивание / угол сгиба)
    float swing, twist;            // шаровой: пределы (рад)
    V fwd_a, side_a;               // шаровой: «вперёд» и «наружу» в теле A (перпендикулярно оси конуса)
    float sf, sb, so, si;          // шаровой: отклонение вперёд / назад / наружу / внутрь (рад)
    float slack = 0;               // поза в момент смерти уже за пределом — на столько шире
    float lo, hi;                  // шарнир: угол сгиба
};
struct WallPlane { int body; int end; V p, n; float life; };   // плоскость упора для точки капсулы (живёт life с)

struct Body {
    double seen = 0;               // когда последний раз приходила палитра (тело рисовалось)
    int id = -1;
    int stage = 0;                 // 0 — ждём кадр, 1 — первый кадр снят, 2 — физика, 3 — спит
    int n = 0;
    std::vector<int> parent, driver;
    std::vector<std::string> names;
    std::vector<M> Binv, B, W0;
    // матрицы костей самой игры (объект анимации +0x1C, 12 float на кость): от них тень, коллизия, попадания.
    // Отличаются от наших W0 постоянным для кости переходом: игра_i = Cinv_i ∘ W0_i (в локальных, без org)
    std::vector<M> Cinv;
    bool game_bones = false;
    std::vector<float> S1;
    double t1 = 0, last = 0;
    Rigid r[B_COUNT];
    std::vector<Joint> joints;
    // вещи на кости GRH_* (шляпа, кепка, каска, очки, бутылка, кейс, сигарета…): при смерти слетают / выпадают
    // и падают сами. driver узла = B_COUNT + номер вещи.
    // pts — точки формы в теле вещи (шляпа: край полей и верх тульи; прочее — «ёжик» вокруг центра):
    // каждая касается пола сама — вещь ложится плашмя и может откатиться, а не тонет и не стоит на ребре
    struct Prop { int node; int parent_part; Rigid r; float floor; bool hat; std::vector<V> pts; };
    std::vector<Prop> props;
    struct Pair { int a, b; float min; };
    std::vector<Pair> pairs;       // части без общего сустава: не проходят друг сквозь друга (min — допуск, см)
    std::vector<WallPlane> walls;
    float ground = 0;
    V org;                         // начало локальных координат тел (мир = локальные + org)
    V impulse; int impulse_part = B_CHEST;
    float tone_k = 1.0f;           // сила тонуса: при сильном ударе слабее (не летит жёсткой палкой)
    bool auto_part = true;
    bool vehicle = false;          // сбит машиной: толчок всему телу, ногам сильнее, тело переворачивает
    // машина-препятствие первые car_t с: ящик, едет со своей скоростью (мир; центр — car_p, вперёд — по скорости)
    V car_p, car_v; float car_t = 0;
    bool grab = false; V grab_at;  // держит игрок (pose.ragdoll_grab): грудь тянется к точке (мир), тело висит
    uintptr_t inst0 = 0;           // объект анимации, с которого собрано тело (сменился — номер отдан другому)
    double created = 0;            // когда заведена запись (старт из перехвата shot не перебивается Lua)         // часть и направление — по последнему попаданию (t_*::shot), если оно свежее
    float calm = 0, acc = 0, down = 0;
    float vmax = 0;                // самая быстрая часть на последнем шаге (см/с, вращение — как 20 см плеча)
    bool seated = false;
    unsigned writes = 0, steps = 0, palettes = 0, traces = 0;
    unsigned seq = 0;
};

const float kStep = 1.0f / 240.0f;               // подшаг XPBD (фиксированный)
std::mutex g_mu;
std::map<int, Body> g_bodies;
std::map<int, Shot> g_shots;            // последнее попадание по жертве (под g_mu)
bool g_auto = false;                     // рагдолл в момент смерти от попадания (pose.ragdoll_config)
// кости, которые при смерти отцепляются и летят как головной убор (подстроки имени, без регистра):
// для моделей, где шляпа — часть сетки на своей кости без GRH_ (pose.ragdoll_detach, RAGDOLL detach)
std::vector<std::string> g_detach;
float g_force_default = 400;            // сила удара (см/с) по типу оружия (+0xB01), если нет в таблице
std::map<int, float> g_force;
int g_shot_log = 0;

double now() {
    static LARGE_INTEGER f = {}; if (!f.QuadPart) QueryPerformanceFrequency(&f);
    LARGE_INTEGER c; QueryPerformanceCounter(&c); return (double)c.QuadPart / (double)f.QuadPart;
}

// ---------------------------------------------------------------- трассировка мира
// vital.dll!wldTraceSegment(точка, направление (единичное), длина, t_trace*, short пропустить[], их число, int*, int,
// флаги) -> не 0, если что-то задето; t_trace: +0 что задето, +0x10 расстояние до удара (см).
// Флаги (vital 0x55023090): 4 — без объектов; 2 — и объекты с пометкой 8 (лавочки, урны — декор);
// 8 — мимо полигонов с пометкой 0x10; 0x40 — мимо полигонов 0x40; 1 — и полигоны с пометкой 4.
struct Trace { int what; float n[3]; float dist; uint8_t pad[64]; };
typedef int (__cdecl *WldTrace_t)(const float*, const float*, float, Trace*, short*, int, int*, int, int);
WldTrace_t g_trace = nullptr;
int g_trace_flags = 0x8 | 0x2;      // мир + все объекты, включая декор (лавочки)
bool trace(V from, V dir, float length, float& dist, short ignore) {
    if (!g_trace) {
        static bool tried = false;
        if (tried) return false;
        tried = true;
        g_trace = (WldTrace_t)plat::proc_address("vital.dll", "?wldTraceSegment@@YAHQAM0MPAUt_trace@@PAFHPAHHH@Z");
        if (!g_trace) { log_line("рагдолл: wldTraceSegment не найдена — только плоская земля"); return false; }
    }
    Trace t = {};
    float a[3] = { from.x, from.y, from.z }, d[3] = { dir.x, dir.y, dir.z };
    short ig = ignore;
    int r = g_trace(a, d, length, &t, &ig, 1, nullptr, 0, g_trace_flags);
    if (!r || t.dist >= length || t.dist < 0) return false;
    dist = t.dist;
    // разбор: во что упёрся луч, если это объект (ближе, чем мир без объектов) — первые 30 случаев в журнал
    static int diag = 0;
    if (diag < 30 && (g_trace_flags & 0x4) == 0) {
        Trace w = {};
        int rw = g_trace(a, d, length, &w, &ig, 1, nullptr, 0, (g_trace_flags | 0x4) & ~0x2);
        if (!rw || w.dist > t.dist + 2.0f) {
            ++diag;
            const uint32_t* u = (const uint32_t*)&t;
            logf("рагдолл: луч в объект (%.0f %.0f %.0f) dir (%.2f %.2f %.2f): %.1f см, мир %s %.1f; t: %08X %08X %08X %08X %08X %08X %08X %08X",
                 from.x, from.y, from.z, dir.x, dir.y, dir.z, t.dist, rw ? "" : "нет", rw ? w.dist : 0.0f,
                 u[0], u[1], u[2], u[3], u[4], u[5], u[6], u[7]);
        }
    }
    return true;
}

// ---------------------------------------------------------------- скелет модели
int find_any(const std::vector<std::string>& names, std::initializer_list<const char*> parts) {
    for (const char* part : parts) {
        std::string pl = part;
        for (auto& ch : pl) ch = (char)tolower((unsigned char)ch);
        for (size_t i = 0; i < names.size(); ++i) {
            std::string n = names[i];
            for (auto& ch : n) ch = (char)tolower((unsigned char)ch);
            if (n.compare(0, 3, "gr_") == 0 || n.compare(0, 4, "grh_") == 0) continue;
            if (n.find(pl) != std::string::npos) return (int)i;
        }
    }
    return -1;
}

bool read_model(Body& b, uintptr_t inst) {
    uint8_t h[0x30];
    if (!plat::safe_read(inst, h, sizeof(h))) return false;
    int n = h[8];
    uint32_t nodes = *(uint32_t*)(h + 0xC), bind = *(uint32_t*)(h + 0x24);
    if (n <= 0 || n > 200 || !nodes || !bind) return false;
    std::vector<uint8_t> nd((size_t)n * 43), bd((size_t)n * 96);
    if (!plat::safe_read(nodes, nd.data(), nd.size()) || !plat::safe_read(bind, bd.data(), bd.size())) return false;
    b.n = n;
    b.parent.resize(n); b.names.resize(n); b.Binv.resize(n); b.B.resize(n);
    for (int i = 0; i < n; ++i) {
        b.parent[i] = nd[i * 43] == 0xFF ? -1 : nd[i * 43];
        char nm[33] = {}; memcpy(nm, &nd[i * 43 + 1], 32);
        b.names[i] = nm;
        b.Binv[i] = from12((const float*)&bd[i * 96]);
        b.B[i] = from12((const float*)&bd[i * 96 + 48]);
    }
    return true;
}

V world_of(const Body& b, const float* S, int k, V q) { return xform(q, from12(S + k * 12)); }

// инерция капсулы (цилиндр) с осью ax: локальная обратная инерция
M3 capsule_inv_inertia(V ax, float mass, float r, float L) {
    float Ia = 0.5f * mass * r * r, Ip = mass * (3 * r * r + L * L) / 12.0f;
    float ia = 1.0f / Ia, ip = 1.0f / Ip;
    // I⁻¹ = ip·E + (ia − ip)·ax·axᵀ
    M3 m;
    float k = ia - ip;
    m.m[0] = ip + k * ax.x * ax.x; m.m[1] = k * ax.x * ax.y; m.m[2] = k * ax.x * ax.z;
    m.m[3] = k * ax.y * ax.x; m.m[4] = ip + k * ax.y * ax.y; m.m[5] = k * ax.y * ax.z;
    m.m[6] = k * ax.z * ax.x; m.m[7] = k * ax.z * ax.y; m.m[8] = ip + k * ax.z * ax.z;
    return m;
}
// обратная инерция в мире: R·I⁻¹·Rᵀ, применённая к вектору
V inv_I_world(const Rigid& r, V v) { return qrot(r.q, mv(r.inv_I, qrot(qconj(r.q), v))); }

// концы капсулы в мире
V end_a(const Rigid& r) { return r.x + qrot(r.q, r.a); }
V end_b(const Rigid& r) { return r.x + qrot(r.q, r.b); }

// ближайшие точки отрезков p0-p1 и q0-q1 (s, t в 0..1)
void closest_seg(V p0, V p1, V q0, V q1, V& cp, V& cq) {
    V d1 = p1 - p0, d2 = q1 - q0, r = p0 - q0;
    float a = dot(d1, d1), e = dot(d2, d2), f = dot(d2, r);
    float s = 0, t = 0;
    if (a < 1e-6f && e < 1e-6f) { cp = p0; cq = q0; return; }
    if (a < 1e-6f) { t = std::max(0.0f, std::min(1.0f, f / e)); }
    else {
        float c = dot(d1, r);
        if (e < 1e-6f) { s = std::max(0.0f, std::min(1.0f, -c / a)); }
        else {
            float bb = dot(d1, d2), den = a * e - bb * bb;
            s = den > 1e-6f ? std::max(0.0f, std::min(1.0f, (bb * f - c * e) / den)) : 0.0f;
            t = (bb * s + f) / e;
            if (t < 0) { t = 0; s = std::max(0.0f, std::min(1.0f, -c / a)); }
            else if (t > 1) { t = 1; s = std::max(0.0f, std::min(1.0f, (bb - c) / a)); }
        }
    }
    cp = p0 + d1 * s; cq = q0 + d2 * t;
}

bool build(Body& b, const float* S) {
    const auto& N = b.names;
    int pel = find_any(N, { "pelvis", "pelv" });
    int head = find_any(N, { " head", "head" });
    if (head < 0) for (int i = 0; i < b.n; ++i) {
        std::string n = b.names[i]; for (auto& ch : n) ch = (char)tolower((unsigned char)ch);
        if (n.find("head") != std::string::npos) { head = i; break; }
    }
    int neck = find_any(N, { "neck" });
    if (neck < 0) neck = find_any(N, { "spine2", "spine1" });
    if (neck < 0 && head >= 0) neck = b.parent[head];
    int spine = find_any(N, { " spine", "spine" });
    int spine2 = find_any(N, { "spine2", "spine1" });   // верх позвоночника (у Bip01 — Spine2): граница живота и груди
    int lua = find_any(N, { "l uppe", "lupperarm", "l_upperarm" }), lfa = find_any(N, { "l fore", "lforearm", "l_forearm" });
    int lha = find_any(N, { "l hand", "lhand", "l_hand" });
    int rua = find_any(N, { "r uppe", "rupperarm", "r_upperarm" }), rfa = find_any(N, { "r fore", "rforearm", "r_forearm" });
    int rha = find_any(N, { "r hand", "rhand", "r_hand" });
    int lth = find_any(N, { "l thig", "lthigh", "l_thigh" }), lca = find_any(N, { "l calf", "lcalf", "l_calf" });
    int lft = find_any(N, { "l foot", "lfoot", "l_foot" }), lto = find_any(N, { "l toe", "ltoe", "l_toe" });
    int rth = find_any(N, { "r thig", "rthigh", "r_thigh" }), rca = find_any(N, { "r calf", "rcalf", "r_calf" });
    int rft = find_any(N, { "r foot", "rfoot", "r_foot" }), rto = find_any(N, { "r toe", "rtoe", "r_toe" });
    int need[] = { pel, neck, lua, lfa, lha, rua, rfa, rha, lth, lca, lft, rth, rca, rft };
    for (int x : need) if (x < 0) {
        std::string all;
        for (int i = 0; i < b.n && all.size() < 900; ++i) { all += b.names[i]; all += "|"; }
        logf("рагдолл #%d: в скелете нет нужных костей; узлы: %s", b.id, all.c_str());
        return false;
    }
    if (head < 0) head = neck;
    if (spine < 0 || spine == pel) spine = pel;
    auto J = [&](int k) { return world_of(b, S, k, b.B[k].t); };
    auto ext = [&](int k, int from, float d) {
        V a = b.B[from].t, c = b.B[k].t; V dir = norm(c - a);
        return world_of(b, S, k, c + dir * d);
    };
    V Ppel = J(pel), Pneck = J(neck), Pspine = J(spine);
    // середина позвоночника: Spine2, если она между Spine и шеей; иначе — посередине
    V Pmid = (Pspine + Pneck) * 0.5f;
    if (spine2 >= 0 && spine2 != spine && spine2 != neck) {
        V c = J(spine2);
        float t = dot(c - Pspine, Pneck - Pspine) / std::max(1.0f, dot(Pneck - Pspine, Pneck - Pspine));
        if (t > 0.2f && t < 0.8f) Pmid = c;
    }
    V Phead = world_of(b, S, head, b.B[head].t + V{ 0, 24, 0 });
    V Plsh = J(lua), Plel = J(lfa), Plwr = J(lha), Plht = ext(lha, lfa, 12);
    V Prsh = J(rua), Prel = J(rfa), Prwr = J(rha), Prht = ext(rha, rfa, 12);
    V Plhip = J(lth), Plkn = J(lca), Plan = J(lft), Plto = lto >= 0 ? ext(lto, lft, 8) : ext(lft, lca, 14);
    V Prhip = J(rth), Prkn = J(rca), Pran = J(rft), Prto = rto >= 0 ? ext(rto, rft, 8) : ext(rft, rca, 14);
    // земля
    {
        float g = std::min(Plan.y, Pran.y) - 11.0f;
        if (lto >= 0) g = std::min(g, J(lto).y - 1.5f);
        if (rto >= 0) g = std::min(g, J(rto).y - 1.5f);
        b.ground = g;
    }
    // анатомические оси корпуса в момент старта
    V up = norm(Pneck - Ppel);
    V lft_ax = Plhip - Prhip; lft_ax = norm(lft_ax - up * dot(lft_ax, up));
    V fwd = cross(up, lft_ax);
    // части: концы капсул (мир), радиус, масса
    struct Def { V p0, p1; float rad, mass; };
    V hipmid = (Plhip + Prhip) * 0.5f;
    Def def[B_COUNT] = {
        { Plhip, Prhip, 13, 12 },          // таз — капсула поперёк, между суставами бёдер
        { Pmid, Pneck, 14, 15 },           // грудь (с плечевым поясом — основная масса верха)
        { Pneck, Phead, 11, 5 },           // голова
        { Plsh, Plel, 6, 2.5f }, { Plel, Plht, 5, 2.0f },
        { Prsh, Prel, 6, 2.5f }, { Prel, Prht, 5, 2.0f },
        { Plhip, Plkn, 8, 7 }, { Plkn, Plan, 6, 2.0f },
        { Prhip, Prkn, 8, 7 }, { Prkn, Pran, 6, 2.0f },
        { Plan, Plto, 5, 2.0f }, { Pran, Prto, 5, 2.0f },   // ступни: голеностоп -> носок (тяжелее настоящих — устойчивее)
        { Pspine, Pmid, 13, 9 },           // живот: поясница -> середина позвоночника (гнётся и скручивается)
    };
    (void)hipmid;
    for (int i = 0; i < B_COUNT; ++i) {
        Rigid& r = b.r[i];
        V c = (def[i].p0 + def[i].p1) * 0.5f;
        if (i == B_PELVIS) c = (Ppel + (def[i].p0 + def[i].p1) * 0.5f) * 0.5f;
        r.x = r.xp = r.cx0 = c; r.v = {}; r.q = r.qp = Q(); r.w = {};
        r.a = def[i].p0 - c; r.b = def[i].p1 - c; r.rad = def[i].rad;
        float L = len(def[i].p1 - def[i].p0);
        r.inv_m = 1.0f / def[i].mass;
        r.inv_I = capsule_inv_inertia(norm(def[i].p1 - def[i].p0), def[i].mass, std::max(is_foot(i) ? 7.0f : 4.0f, def[i].rad),
                                      std::max(is_foot(i) ? 20.0f : 10.0f, L));   // ступни — инерция с запасом: не дрожат
        r.floor_a = r.floor_b = r.floor_m = b.ground;
    }
    // суставы
    b.joints.clear();
    // предел отклонения — эллипс: вперёд f, назад bk, наружу o, внутрь in (градусы); side_out — «наружу»
    auto ball = [&](int pa, int pb, V at, V axis_a, V axis_b, V side_out, float f, float bk, float o, float in, float twist) {
        Joint j; j.a = pa; j.b = pb; j.kind = 0;
        j.ra = at - b.r[pa].x; j.rb = at - b.r[pb].x;               // q = 1 в момент старта: локально = мир
        j.axis_a = norm(axis_a); j.axis_b = norm(axis_b);
        j.fwd_a = norm(fwd - j.axis_a * dot(fwd, j.axis_a));
        j.side_a = norm(cross(j.axis_a, j.fwd_a));
        if (dot(j.side_a, side_out) < 0) j.side_a = j.side_a * -1.0f;
        j.sf = f * DEG; j.sb = bk * DEG; j.so = o * DEG; j.si = in * DEG;
        float swing = std::max(std::max(j.sf, j.sb), std::max(j.so, j.si));
        V ref = std::fabs(dot(j.axis_b, fwd)) < 0.9f ? fwd : lft_ax;
        ref = norm(ref - j.axis_b * dot(ref, j.axis_b));
        j.ref_a = ref; j.ref_b = ref;
        j.swing = swing; j.twist = twist * DEG; j.lo = j.hi = 0;
        // поза в момент смерти уже за пределом — шире на разницу (иначе в первый кадр тело дёрнет)
        {
            float cur = std::acos(std::max(-1.0f, std::min(1.0f, dot(j.axis_a, j.axis_b))));
            float cf = dot(j.axis_b, j.fwd_a), cs = dot(j.axis_b, j.side_a), rr = std::sqrt(cf * cf + cs * cs);
            float lim = j.sf;
            if (rr > 1e-4f) {
                cf /= rr; cs /= rr;
                float mf = cf >= 0 ? j.sf : j.sb, ms = cs >= 0 ? j.so : j.si;
                lim = 1.0f / std::sqrt((cf / mf) * (cf / mf) + (cs / ms) * (cs / ms));
            }
            j.slack = std::max(0.0f, cur - lim + 3 * DEG);
        }
        b.joints.push_back(j);
    };
    auto hinge = [&](int pa, int pb, V at, V u, V w, V fallback_w) {
        Joint j; j.a = pa; j.b = pb; j.kind = 1;
        j.ra = at - b.r[pa].x; j.rb = at - b.r[pb].x;
        V n = cross(u, w);
        if (len(n) < 0.15f * len(u) * len(w)) n = cross(u, fallback_w);
        n = norm(n);
        j.axis_a = n; j.axis_b = n;
        j.ref_a = norm(u); j.ref_b = norm(w);                            // угол сгиба — от плеча (бедра) к предплечью (голени)
        float cur = std::atan2(dot(cross(j.ref_a, j.ref_b), n), dot(j.ref_a, j.ref_b));
        j.lo = std::min(0.0f, cur); j.hi = std::max(150 * DEG, cur);
        j.swing = j.twist = 0;
        b.joints.push_back(j);
    };
    // голеностоп: от угла в момент смерти — носок на себя до 25°, от себя до 40°
    auto ankle = [&](int pa, int pb, V at, V u, V w, V side) {
        Joint j; j.a = pa; j.b = pb; j.kind = 1;
        j.ra = at - b.r[pa].x; j.rb = at - b.r[pb].x;
        V n = norm(side);
        j.axis_a = n; j.axis_b = n;
        j.ref_a = norm(u - n * dot(u, n)); j.ref_b = norm(w - n * dot(w, n));
        float cur = std::atan2(dot(cross(j.ref_a, j.ref_b), n), dot(j.ref_a, j.ref_b));
        j.lo = cur - 25 * DEG; j.hi = cur + 40 * DEG;
        j.swing = j.twist = 0;
        b.joints.push_back(j);
    };
    V down = up * -1.0f, rgt = lft_ax * -1.0f;
    //                                                          вперёд назад наружу внутрь скручивание
    ball(B_PELVIS, B_BELLY, Pspine, up, Pmid - Pspine, lft_ax,      25,    12,    15,    15,   15);   // поясница
    ball(B_BELLY, B_CHEST, Pmid, Pmid - Pspine, Pneck - Pmid, lft_ax, 25,  12,    18,    18,   20);   // грудной отдел
    ball(B_CHEST, B_HEAD, Pneck, up, Phead - Pneck, lft_ax,         60,    40,    45,    45,   50);   // шея
    ball(B_CHEST, B_LUA, Plsh, down, Plel - Plsh, lft_ax,          140,    50,   120,    40,   60);   // плечи
    ball(B_CHEST, B_RUA, Prsh, down, Prel - Prsh, rgt,             140,    50,   120,    40,   60);
    ball(B_PELVIS, B_LTH, Plhip, down, Plkn - Plhip, lft_ax,        95,    20,    22,     8,   15);   // бёдра
    ball(B_PELVIS, B_RTH, Prhip, down, Prkn - Prhip, rgt,           95,    20,    22,     8,   15);
    hinge(B_LUA, B_LFA, Plel, Plel - Plsh, Plht - Plel, fwd);                                    // локти: предплечье вперёд
    hinge(B_RUA, B_RFA, Prel, Prel - Prsh, Prht - Prel, fwd);
    hinge(B_LTH, B_LCA, Plkn, Plkn - Plhip, Plan - Plkn, fwd * -1.0f);                           // колени: голень назад
    hinge(B_RTH, B_RCA, Prkn, Prkn - Prhip, Pran - Prkn, fwd * -1.0f);
    ankle(B_LCA, B_LFT, Plan, Plan - Plkn, Plto - Plan, lft_ax);                                 // голеностопы
    ankle(B_RCA, B_RFT, Pran, Pran - Prkn, Prto - Pran, lft_ax);
    // кости игры -> части
    std::map<int, int> part_of = { { pel, B_PELVIS }, { lth, B_LTH }, { rth, B_RTH }, { lca, B_LCA }, { rca, B_RCA },
                                   { lua, B_LUA }, { rua, B_RUA }, { lfa, B_LFA }, { rfa, B_RFA }, { neck, B_HEAD }, { head, B_HEAD } };
    if (spine != pel) part_of[spine] = B_BELLY;
    if (spine2 >= 0 && spine2 != spine && spine2 != neck) part_of[spine2] = B_CHEST;
    if (lft >= 0) part_of[lft] = B_LFT;
    if (rft >= 0) part_of[rft] = B_RFT;
    // вещи: что слетает (головные уборы — чаще всего, очки — иногда), что выпадает из рук (всегда)
    b.props.clear();
    {
        unsigned rnd = (unsigned)b.id * 2654435761u ^ (unsigned)(now() * 1000.0);
        auto chance = [&](float p) { rnd = rnd * 1664525u + 1013904223u; return (rnd >> 8) % 1000 < (unsigned)(p * 1000); };
        static const char* hats[] = { "hat", "kepka", "beret", "kaska", "platok", "cap", "helmet" };
        static const char* held[] = { "stakan", "bottle", "guitar", "newspaper", "briefcase", "stick", "colt", "sigara",
                                      "phone", "cigar", "glass_", "knife", "gun", "pistol", "kirka", "udo4ka", "udochka", "axe", "shovel", "lopata" };
        for (int i = 0; i < b.n; ++i) {
            std::string nm = b.names[i];
            for (auto& ch : nm) ch = (char)tolower((unsigned char)ch);
            bool forced = false;
            for (const auto& d : g_detach) if (!d.empty() && nm.find(d) != std::string::npos) forced = true;
            if (!forced && nm.compare(0, 4, "grh_") != 0) continue;
            // на голове (предок в 1..4 шагах — кость головы): головной убор, как бы ни назывался
            bool on_head = false;
            for (int k = b.parent[i], g = 0; k >= 0 && g < 4; k = b.parent[k], ++g)
                if (k == head || k == neck) { on_head = true; break; }
            float p = 0;
            bool is_hat = false;
            for (const char* h : hats) if (nm.find(h) != std::string::npos) { p = 1.0f; is_hat = true; }
            if (on_head) { p = 1.0f; is_hat = true; }
            if (nm.find("glasses") != std::string::npos || nm.find("ochki") != std::string::npos) { p = 0.6f; is_hat = false; }
            for (const char* h : held) if (nm.find(h) != std::string::npos && nm.find("glasses") == std::string::npos) { p = 1.0f; is_hat = false; }
            if (forced) { p = 1.0f; is_hat = true; }
            if (p <= 0 || !chance(p)) continue;
            Body::Prop pr;
            pr.node = i;
            Rigid& r = pr.r;
            V c = J(i);
            r.x = r.xp = r.cx0 = c; r.v = {}; r.q = r.qp = Q(); r.w = {};
            r.a = r.b = V{ 0, 0, 0 };
            bool hat = is_hat;
            pr.hat = hat;
            r.rad = hat ? 1.0f : 2.0f;
            V up = norm(Phead - Pneck);                     // как сидела на голове (q = 1 на старте: локально = мир)
            V e1 = norm(cross(up, std::fabs(up.y) < 0.9f ? V{ 0, 1, 0 } : V{ 1, 0, 0 })), e2 = cross(up, e1);
            if (hat) {
                const float RIM = 14.0f, CROWN = 12.0f;     // поля и тулья, см
                for (int k = 0; k < 10; ++k) {
                    float a = k * (2 * PI / 10);
                    pr.pts.push_back((e1 * std::cos(a) + e2 * std::sin(a)) * RIM);
                }
                pr.pts.push_back(up * CROWN);
                for (int k = 0; k < 4; ++k) {               // и край тульи — шляпа «вверх дном» тоже лежит
                    float a = k * (PI / 2) + 0.4f;
                    pr.pts.push_back(up * CROWN + (e1 * std::cos(a) + e2 * std::sin(a)) * 7.0f);
                }
                r.inv_m = 1.0f / 0.3f;
                r.inv_I = capsule_inv_inertia(up, 0.3f, 12.0f, 6.0f);   // как диск: вертится вокруг оси охотно
            } else {
                const float R = 5.0f;
                V ax[6] = { e1, e1 * -1.0f, e2, e2 * -1.0f, up, up * -1.0f };
                for (V a : ax) pr.pts.push_back(a * R);
                r.inv_m = 1.0f / 0.5f;
                r.inv_I = capsule_inv_inertia(up, 0.5f, 5.0f, 10.0f);
            }
            pr.floor = b.ground;
            part_of[i] = B_COUNT + (int)b.props.size();
            b.props.push_back(pr);
        }
    }
    b.driver.assign(b.n, B_CHEST);
    for (int i = 0; i < b.n; ++i) {
        int k = i, guard = 0;
        bool found = false;
        while (k >= 0 && guard++ < 64) {
            auto it = part_of.find(k);
            if (it != part_of.end()) { b.driver[i] = it->second; found = true; break; }
            k = b.parent[k];
        }
        if (!found) b.driver[i] = B_PELVIS;
    }
    for (auto& pr : b.props) {                           // кто держал вещь (голова, рука)
        int pn = b.parent[pr.node];
        pr.parent_part = pn >= 0 && b.driver[pn] < B_COUNT ? b.driver[pn] : B_HEAD;
    }
    // позвоночник выше таза (Spine, Torse, Spine2…) и ключицы — грудь; ноги/таз — как найдено
    b.W0.resize(b.n);
    for (int i = 0; i < b.n; ++i) b.W0[i] = mul(b.B[i], from12(S + i * 12));
    // сидит: бёдра почти горизонтальны, таз заметно выше пола — закреплены всё, кроме головы и рук
    {
        V tl = norm(Plkn - Plhip), tr = norm(Prkn - Prhip);
        float h = Ppel.y - b.ground;
        b.seated = tl.y > -0.55f && tr.y > -0.55f && h > 25.0f && h < 90.0f;
        if (b.seated) {
            float dist;
            // опора — именно сиденье: выше земли хотя бы на 20 см (присевший у земли — не сидит, а падает)
            bool seat = trace(Ppel + V{ 0, 5.0f, 0 }, V{ 0, -1, 0 }, 60.0f, dist, (short)b.id) && dist - 5.0f < 35.0f &&
                        (Ppel.y + 5.0f - dist) - b.ground > 20.0f;
            if (!seat) { b.seated = false; logf("рагдолл #%d: поза сидя, но опоры нет — падает", b.id); }
        }
        if (b.seated) {
            int pin[] = { B_PELVIS, B_BELLY, B_CHEST, B_LTH, B_LCA, B_RTH, B_RCA, B_LFT, B_RFT };
            for (int k : pin) { b.r[k].inv_m0 = b.r[k].inv_m; b.r[k].inv_I0 = b.r[k].inv_I; b.r[k].inv_m = 0; M3 z = {}; b.r[k].inv_I = z; }
            logf("рагдолл #%d: сидит — падают голова и руки", b.id);
        }
    }
    // части без общего сустава — пары для столкновений между собой
    b.pairs.clear();
    for (int i = 0; i < B_COUNT; ++i)
        for (int k = i + 1; k < B_COUNT; ++k) {
            bool linked = false;
            for (const Joint& j : b.joints) if ((j.a == i && j.b == k) || (j.a == k && j.b == i)) linked = true;
            if (linked) continue;
            if ((i == B_PELVIS && k == B_CHEST) || (i == B_CHEST && k == B_BELLY)) continue;
            // плечо и голова, бедро и другое бедро у таза — рядом по устройству тела: только при глубоком сближении
            V cp, cq;
            closest_seg(end_a(b.r[i]), end_b(b.r[i]), end_a(b.r[k]), end_b(b.r[k]), cp, cq);
            float d0 = len(cq - cp), R = b.r[i].rad + b.r[k].rad;
            float mn = std::min(R, d0 - 1.0f);          // уже ближе в позе смерти — допуск до неё (иначе рывок)
            if (mn < 2.0f) continue;
            b.pairs.push_back({ i, k, mn });
        }
    b.org = V{ Ppel.x, 0, Ppel.z };
    for (Rigid& r : b.r) { r.x = r.x - b.org; r.xp = r.x; }
    for (auto& pr : b.props) { pr.r.x = pr.r.x - b.org; pr.r.xp = pr.r.x; }
    return true;
}

// ---------------------------------------------------------------- решатель XPBD
// точечная поправка: точки pa (тело A) и pb (тело B) в мире сводятся; corr — вектор от pa к pb, который надо убрать
void apply_pos(Rigid* A, Rigid* B, V pa, V pb, V corr, float compliance = 0.0f) {
    float c = len(corr); if (c < 1e-6f) return;
    V n = corr * (1.0f / c);
    float w = 0;
    V ra, rb, ia, ib;
    if (A && A->inv_m > 0) { ra = pa - A->x; V rn = cross(ra, n); ia = inv_I_world(*A, rn); w += A->inv_m + dot(rn, ia); }
    if (B && B->inv_m > 0) { rb = pb - B->x; V rn = cross(rb, n); ib = inv_I_world(*B, rn); w += B->inv_m + dot(rn, ib); }
    if (w <= 0) return;
    float lambda = c / (w + compliance / (kStep * kStep));
    V P = n * lambda;
    if (A && A->inv_m > 0) { A->x = A->x + P * A->inv_m; A->q = qadd(A->q, inv_I_world(*A, cross(ra, P)), 1.0f); }
    if (B && B->inv_m > 0) { B->x = B->x - P * B->inv_m; B->q = qadd(B->q, inv_I_world(*B, cross(rb, P)) * -1.0f, 1.0f); }
}
// угловая поправка: повернуть A на +dphi, B на −dphi (по обратным инерциям)
void apply_rot(Rigid& A, Rigid& B, V dphi, float max_k = 1.0f) {
    float th = len(dphi); if (th < 1e-6f) return;
    V n = dphi * (1.0f / th);
    float w = dot(n, inv_I_world(A, n)) + dot(n, inv_I_world(B, n));
    if (w <= 0) return;
    V P = n * (th / w * max_k);
    A.q = qadd(A.q, inv_I_world(A, P), 1.0f);
    B.q = qadd(B.q, inv_I_world(B, P) * -1.0f, 1.0f);
}
// предел угла между n1 и n2 вокруг оси n (как в статье: limitAngle)
void limit_angle(Rigid& A, Rigid& B, V n, V n1, V n2, float lo, float hi) {
    float phi = std::asin(std::max(-1.0f, std::min(1.0f, dot(cross(n1, n2), n))));
    if (dot(n1, n2) < 0) phi = PI - phi;
    if (phi > PI) phi -= 2 * PI;
    if (phi < -PI) phi += 2 * PI;
    if (phi >= lo && phi <= hi) return;
    phi = std::max(lo, std::min(hi, phi));
    // n1, повёрнутый на допустимый угол вокруг n
    Q r{ std::cos(phi * 0.5f), n.x * std::sin(phi * 0.5f), n.y * std::sin(phi * 0.5f), n.z * std::sin(phi * 0.5f) };
    V n1r = qrot(r, n1);
    apply_rot(A, B, cross(n1r, n2));                         // B: n2 к допустимому n1r
}

const float TONE_T = 0.3f;                      // за столько секунд тонус спадает до нуля (быстро — не «столбик»)
// доля поправки за проход в начале (по суставу: часть B); спадает как квадрат — к середине падения уже слабый
float tone_of(int part) {
    switch (part) {
    case B_CHEST: return 0.10f;                 // грудной отдел
    case B_BELLY: return 0.10f;                 // поясница — держит корпус, но гнётся
    case B_HEAD:  return 0.04f;
    case B_LTH: case B_RTH: return 0.04f;       // бёдра — тело не «складывается» в тазу пополам
    case B_LCA: case B_RCA: return 0.0f;        // колени — без тонуса: подламываются
    case B_LUA: case B_RUA: return 0.02f;       // руки — почти свободны
    default: return 0.01f;
    }
}
void solve_tone(Body& b, const Joint& j, float k) {
    Rigid& A = b.r[j.a]; Rigid& B = b.r[j.b];
    Q rel = qmul(qconj(A.q), B.q);
    if (rel.w < 0) rel = { -rel.w, -rel.x, -rel.y, -rel.z };
    V v{ rel.x, rel.y, rel.z };
    float sn = len(v);
    if (sn < 1e-5f) return;
    float ang = 2.0f * std::asin(std::min(1.0f, sn));
    V axis = qrot(A.q, v * (1.0f / sn));
    apply_rot(A, B, axis * (ang * k));
}

void solve_joint(Body& b, const Joint& j) {
    Rigid& A = b.r[j.a]; Rigid& B = b.r[j.b];
    // точка крепления
    V pa = A.x + qrot(A.q, j.ra), pb = B.x + qrot(B.q, j.rb);
    apply_pos(&A, &B, pa, pb, pb - pa);
    if (j.kind == 1) {
        // шарнир: оси совпадают, угол сгиба в пределах
        V a1 = qrot(A.q, j.axis_a), a2 = qrot(B.q, j.axis_b);
        apply_rot(A, B, cross(a1, a2));                      // A: a1 к a2, B: a2 к a1
        a1 = qrot(A.q, j.axis_a);
        V n1 = qrot(A.q, j.ref_a), n2 = qrot(B.q, j.ref_b);
        limit_angle(A, B, a1, n1, n2, j.lo, j.hi);
    } else {
        // шаровой: эллиптический конус отклонения кости B от оси A, скручивание
        V a1 = qrot(A.q, j.axis_a), a2 = qrot(B.q, j.axis_b);
        V nsw = cross(a1, a2);
        if (len(nsw) > 1e-4f) {
            V fw = qrot(A.q, j.fwd_a), sd = qrot(A.q, j.side_a);
            float cf = dot(a2, fw), cs = dot(a2, sd), rr = std::sqrt(cf * cf + cs * cs);
            float lim = j.swing;
            if (rr > 1e-4f) {
                cf /= rr; cs /= rr;
                float mf = cf >= 0 ? j.sf : j.sb, ms = cs >= 0 ? j.so : j.si;
                lim = 1.0f / std::sqrt((cf / mf) * (cf / mf) + (cs / ms) * (cs / ms));
            }
            limit_angle(A, B, norm(nsw), a1, a2, 0.0f, std::min(PI * 0.95f, lim + j.slack));
        }
        a1 = qrot(A.q, j.axis_a); a2 = qrot(B.q, j.axis_b);
        V nt = norm(a1 + a2);
        V r1 = qrot(A.q, j.ref_a), r2 = qrot(B.q, j.ref_b);
        r1 = norm(r1 - nt * dot(nt, r1)); r2 = norm(r2 - nt * dot(nt, r2));
        limit_angle(A, B, nt, r1, r2, -j.twist, j.twist);
    }
}

// контакт конца капсулы с полом (плоскость y = floor): вытолкнуть вверх на глубину
bool contact_floor(Rigid& r, V local_end, float floor) {
    V p = r.x + qrot(r.q, local_end);
    float d = floor + r.rad - p.y;
    if (d <= 0) return false;
    V cp = p - V{ 0, r.rad, 0 };
    apply_pos(&r, nullptr, cp, cp + V{ 0, d, 0 }, V{ 0, d, 0 });
    return true;
}

void step(Body& b, float h) {
    const V g{ 0, -980.0f, 0 };
    if (b.car_t > 0) { b.car_p = b.car_p + b.car_v * h; b.car_t -= h; }   // машина едет дальше
    bool fallen = b.down > 0;
    for (int i = 0; i < B_COUNT; ++i) {
        Rigid& r = b.r[i];
        r.xp = r.x; r.qp = r.q;
        if (r.inv_m == 0) { r.v = {}; r.w = {}; continue; }
        r.v = r.v + g * h;
        float vl = len(r.v); if (vl > 700) r.v = r.v * (700 / vl);
        float wl = len(r.w); if (wl > 25) r.w = r.w * (25 / wl);
        r.x = r.x + r.v * h;
        r.q = qadd(r.q, r.w, h);
    }
    // суставы и контакты — вместе, в несколько проходов: иначе суставы «утягивают» тело в пол
    bool touching[B_COUNT] = {};
    V wall_n[B_COUNT] = {};                              // сумма нормалей упоров, в которые точка упёрлась
    if (b.grab) {                                        // держат: грудь к точке, пол и стены как обычно
        Rigid& C = b.r[B_CHEST];
        V target = b.grab_at - b.org;
        V d = target - C.x;
        float L = len(d);
        if (L > 1e-3f) {
            V step = d * std::min(1.0f, 12.0f * h);          // мягко: ~12 1/с — без рывков
            C.x = C.x + step;
        }
        for (int i = 0; i < B_COUNT; ++i) b.r[i].v = b.r[i].v * 0.995f;   // гасим раскачку
    }
    float tone = b.seated ? 0.0f : std::max(0.0f, 1.0f - b.steps * kStep / TONE_T);
    tone *= tone * b.tone_k;
    for (int it = 0; it < 3; ++it) {
        if (tone > 0)
            for (const Joint& j : b.joints) solve_tone(b, j, tone_of(j.b) * tone);
        for (const Joint& j : b.joints) solve_joint(b, j);
        for (int i = 0; i < B_COUNT; ++i) {
            Rigid& r = b.r[i];
            if (r.inv_m == 0) continue;
            if (contact_floor(r, r.a, r.floor_a)) touching[i] = true;
            if (contact_floor(r, r.b, r.floor_b)) touching[i] = true;
            if (contact_floor(r, (r.a + r.b) * 0.5f, r.floor_m)) touching[i] = true;
        }
        for (const Body::Pair& pr : b.pairs) {           // части тела друг сквозь друга не проходят
            Rigid& A = b.r[pr.a]; Rigid& B = b.r[pr.b];
            if (A.inv_m == 0 && B.inv_m == 0) continue;
            V cp, cq;
            closest_seg(end_a(A), end_b(A), end_a(B), end_b(B), cp, cq);
            V d = cq - cp; float L = len(d);
            if (L >= pr.min || L < 1e-4f) continue;
            V n = d * (1.0f / L);
            apply_pos(A.inv_m > 0 ? &A : nullptr, B.inv_m > 0 ? &B : nullptr, cp, cq, n * (L - pr.min));
        }
        if (b.car_t > 0 && len(b.car_v) > 1.0f) {        // машина: части внутри ящика — вперёд, со скоростью машины
            V fw{ b.car_v.x, 0, b.car_v.z }; fw = norm(fw);
            V sd{ -fw.z, 0, fw.x };
            for (int i = 0; i < B_COUNT; ++i) {
                Rigid& r = b.r[i];
                if (r.inv_m == 0) continue;
                V pts[3] = { r.a, r.b, (r.a + r.b) * 0.5f };
                for (V lp : pts) {
                    V p = r.x + qrot(r.q, lp), d = p - b.car_p;
                    float lon = dot(d, fw), lat = dot(d, sd), h = p.y - b.ground;
                    if (std::fabs(lat) > 95.0f + r.rad || lon < -250.0f || lon > 230.0f + r.rad) continue;
                    float top = (lon > -130.0f && lon < 70.0f) ? 145.0f : 95.0f;   // крыша / капот и багажник
                    if (h - r.rad > top) continue;
                    float push_f = 230.0f + r.rad - lon;                         // вперёд, перед бампер
                    float push_u = top + r.rad - h;                              // вверх, лежит на капоте
                    // на капот/крышу — только то, что было над ней в начале шага (упало сверху); въехавшее — вперёд
                    V pp = r.xp + qrot(r.qp, lp);
                    bool from_above = pp.y - b.ground - r.rad >= top - 2.0f;
                    V corr = from_above ? V{ 0, push_u, 0 } : fw * push_f;
                    apply_pos(&r, nullptr, p, p + corr, corr);   // скорость машины тело получает само: ящик едет каждый шаг
                }
            }
        }
        if (tone > 0) {                                  // трение покоя ступней: пока тонус — стоят, тело валится вокруг них
            for (int i : { B_LFT, B_RFT }) {
                Rigid& r = b.r[i];
                if (!touching[i] || r.inv_m == 0) continue;
                V c = (r.a + r.b) * 0.5f;
                V p = r.x + qrot(r.q, c), p0 = r.xp + qrot(r.qp, c);
                V slip{ p.x - p0.x, 0, p.z - p0.z };
                if (len(slip) > 1e-4f) apply_pos(&r, nullptr, p, p - slip, slip * -1.0f);
            }
        }
        for (const WallPlane& wp : b.walls) {            // стены этого кадра
            Rigid& r = b.r[wp.body];
            if (r.inv_m == 0) continue;
            V p = r.x + qrot(r.q, wp.end == 2 ? (r.a + r.b) * 0.5f : wp.end ? r.b : r.a);
            float d = dot(p - wp.p, wp.n);
            if (d < 0) {
                apply_pos(&r, nullptr, p, p - wp.n * d, wp.n * (-d));
                touching[wp.body] = true;
                wall_n[wp.body] = wall_n[wp.body] + wp.n;
            }
        }
    }

    // скорости из положений
    float vmax = 0;
    for (int i = 0; i < B_COUNT; ++i) {
        Rigid& r = b.r[i];
        if (r.inv_m == 0) continue;
        r.v = (r.x - r.xp) * (1.0f / h);
        Q dq = qmul(r.q, qconj(r.qp));
        V w{ dq.x, dq.y, dq.z }; w = w * (2.0f / h);
        r.w = dq.w >= 0 ? w : w * -1.0f;
        float dv = fallen ? 0.99f : b.seated ? 0.995f : 0.998f, dw = fallen ? 0.98f : b.seated ? 0.985f : 0.99f;  // лёжа — гасим
        r.v = r.v * dv; r.w = r.w * dw;
        if (is_foot(i)) r.w = r.w * 0.97f;               // ступни: вращение гасим сильнее
        if (len(wall_n[i]) > 1e-3f) {                         // упор: скорость «из поверхности» убрать — без отскока
            V n = norm(wall_n[i]);
            float vn = dot(r.v, n);
            if (vn > 0) r.v = r.v - n * vn;
            V vt = r.v - n * dot(r.v, n);                    // и трение вдоль неё (машина — опора, не каток)
            r.v = r.v - vt * 0.08f;
        }
        if (touching[i]) {                                   // трение о пол — через скорость (не спорит с суставами)
            float k = 0.94f;
            if ((i == B_LFT || i == B_RFT) && tone > 0) k = 0.6f;
            r.v.x *= k; r.v.z *= k;
            if (r.v.y > 0) r.v.y *= 0.3f;                    // без отскока
            r.w = r.w * 0.85f;
        }
        vmax = std::max(vmax, len(r.v) + len(r.w) * 20.0f);
    }
    for (const Joint& j : b.joints) {
        float k = (j.b == B_LTH || j.b == B_RTH) ? 0.10f : (j.b == B_LCA || j.b == B_RCA) ? 0.05f : 0.0f;
        if (k == 0) continue;
        Rigid& A = b.r[j.a]; Rigid& B = b.r[j.b];
        if (B.inv_m == 0) continue;
        float mb = 1.0f / B.inv_m, ma = A.inv_m > 0 ? 1.0f / A.inv_m : 1e9f, sb = ma / (ma + mb), sa = mb / (ma + mb);
        V rel = B.w - A.w;
        B.w = B.w - rel * (k * sb);
        if (A.inv_m > 0) A.w = A.w + rel * (k * sa);
    }
    for (auto& pr : b.props) {                           // вещи: тяжесть, пол по точкам формы, трение
        Rigid& r = pr.r;
        r.xp = r.x; r.qp = r.q;
        r.v = r.v + V{ 0, -980.0f, 0 } * h;
        float vl = len(r.v); if (vl > 900) r.v = r.v * (900 / vl);
        float wl = len(r.w); if (wl > 30) r.w = r.w * (30 / wl);
        r.x = r.x + r.v * h;
        r.q = qadd(r.q, r.w, h);
        bool touch = false;
        for (int it = 0; it < 3; ++it)
            for (const V& lp : pr.pts) {
                V p = r.x + qrot(r.q, lp);
                float d = pr.floor + r.rad - p.y;
                if (d <= 0) continue;
                apply_pos(&r, nullptr, p, p + V{ 0, d, 0 }, V{ 0, d, 0 });
                touch = true;
            }
        r.v = (r.x - r.xp) * (1.0f / h);
        Q dq = qmul(r.q, qconj(r.qp));
        V w{ dq.x, dq.y, dq.z }; w = w * (2.0f / h);
        r.w = dq.w >= 0 ? w : w * -1.0f;
        if (touch) {                                     // на земле: без отскока; катится, но затихает
            if (r.v.y > 0) r.v.y *= 0.2f;
            r.v.x *= 0.95f; r.v.z *= 0.95f;              // скользит недолго, откатывается на метр-другой
            r.w = r.w * 0.96f;
        }
        r.w = r.w * 0.998f;
    }
    b.calm = vmax < 8.0f ? b.calm + h : 0;
    b.vmax = vmax;
    // «лежит» — когда земли коснулась грудь (на одном тазе тело ещё оседает на колени и заваливается)
    const Rigid& C = b.r[B_CHEST];
    bool touch = std::min(end_a(C).y, end_b(C).y) < std::min(C.floor_a, C.floor_b) + C.rad + 3.0f;
    if (b.down > 0 || touch) b.down += h;
}

// раз в кадр: пол под концами капсул, стены по пути
void frame_world_props(Body& b, short entity) {
    for (auto& pr : b.props) {
        float dist;
        V from = pr.r.x + b.org + V{ 0, 5.0f, 0 };
        if (trace(from, V{ 0, -1, 0 }, 600.0f, dist, entity)) {
            float f = from.y - dist;
            if (f <= pr.r.x.y + 1.0f) pr.floor = f;
        }
    }
}

void frame_world(Body& b, short entity) {
    frame_world_props(b, entity);
    // упоры прошлых кадров живут ещё 0.5 с: прислонившееся тело не «проваливается» и не отскакивает
    {
        float dt = 1.0f / 60.0f;
        size_t k = 0;
        for (size_t i = 0; i < b.walls.size(); ++i) {
            b.walls[i].life -= dt;
            if (b.walls[i].life > 0) b.walls[k++] = b.walls[i];
        }
        b.walls.resize(k);
    }
    for (int i = 0; i < B_COUNT; ++i) {
        Rigid& r = b.r[i];
        if (r.inv_m == 0) continue;
        V ea = end_a(r) + b.org, eb = end_b(r) + b.org;          // мир
        V ends[3] = { ea, eb, (ea + eb) * 0.5f };
        float* fl[3] = { &r.floor_a, &r.floor_b, &r.floor_m };
        V* f0[3] = { &r.fa0, &r.fb0, &r.fm0 };
        for (int e = 0; e < 3; ++e) {
            float dist;
            // луч — от высоты прошлого кадра, если точка падала (быстро провалилась в край за один кадр)
            V from = ends[e] + V{ 0, 5.0f + (b.steps > 0 ? std::max(0.0f, (*f0[e]).y - ends[e].y) : 0.0f), 0 };
            if (trace(from, V{ 0, -1, 0 }, 600.0f, dist, entity)) {
                ++b.traces;
                float f = from.y - dist;
                bool above = b.steps > 0 && (*f0[e]).y - r.rad >= f - 3.0f;
                if (above) *fl[e] = f;
                else if (f <= ends[e].y + 1.0f) *fl[e] = std::min(f, *fl[e] + 5.0f);
            } else {
                *fl[e] = std::min(*fl[e], ends[e].y - r.rad);
            }
            // стена: от положения в прошлом кадре к нынешнему
            V mvv = ends[e] - *f0[e];
            float L = len(mvv);
            if (b.steps > 0 && L > 0.5f) {
                V dir = mvv * (1.0f / L);
                if (trace(*f0[e], dir, L + r.rad, dist, entity) && dist > 1.0f) {
                    ++b.traces;
                    V hit = *f0[e] + dir * dist;
                    // нормаль: ещё два луча рядом, параллельно; плоскость через три точки удара
                    V n = dir * -1.0f;
                    {
                        V u = norm(cross(dir, std::fabs(dir.y) < 0.9f ? V{ 0, 1, 0 } : V{ 1, 0, 0 }));
                        V w = cross(dir, u);
                        float d1, d2;
                        if (trace(*f0[e] + u * 3.0f, dir, L + r.rad + 10.0f, d1, entity) &&
                            trace(*f0[e] + w * 3.0f, dir, L + r.rad + 10.0f, d2, entity)) {
                            b.traces += 2;
                            V h1 = *f0[e] + u * 3.0f + dir * d1, h2 = *f0[e] + w * 3.0f + dir * d2;
                            V c = cross(h1 - hit, h2 - hit);
                            if (len(c) > 1e-4f) {
                                c = norm(c);
                                if (dot(c, dir) > 0) c = c * -1.0f;
                                if (dot(c, dir) < -0.15f) n = c;   // почти вдоль луча — не верим
                            }
                        }
                    }
                    V stop = hit + n * r.rad;
                    for (size_t k = 0; k < b.walls.size(); ++k)      // у этой точки — один упор, самый свежий
                        if (b.walls[k].body == i && b.walls[k].end == e) { b.walls.erase(b.walls.begin() + k); break; }
                    b.walls.push_back({ i, e, stop - b.org, n, 0.5f });
                }
            }
            *f0[e] = ends[e];
        }
    }
}

void write(Body& b, float* mats, uintptr_t inst) {
    std::vector<float> game;
    if (b.game_bones && (int)b.Cinv.size() == b.n) game.resize((size_t)b.n * 12);
    for (int i = 0; i < b.n; ++i) {
        int dv = b.driver[i];
        const Rigid& r = dv < B_COUNT ? b.r[dv] : b.props[dv - B_COUNT].r;
        // поворот тела (столбцовый Rq) -> для вектора-строки: R_row = Rqᵀ; точка: (p0 − c0)·R_row + c
        V ex = qrot(r.q, V{ 1, 0, 0 }), ey = qrot(r.q, V{ 0, 1, 0 }), ez = qrot(r.q, V{ 0, 0, 1 });
        // строка-вектор v·R_row = Rq·v: строки R_row — образы базисных векторов
        const M& w = b.W0[i];
        M W;
        for (int k = 0; k < 3; ++k) {
            V row{ w.r[k * 3], w.r[k * 3 + 1], w.r[k * 3 + 2] };
            V rr = ex * row.x + ey * row.y + ez * row.z;
            W.r[k * 3] = rr.x; W.r[k * 3 + 1] = rr.y; W.r[k * 3 + 2] = rr.z;
        }
        V d = w.t - r.cx0;
        W.t = ex * d.x + ey * d.y + ez * d.z + (r.x + b.org);
        to12(mul(b.Binv[i], W), mats + i * 12);
        if (!game.empty()) {
            M wl = W; wl.t = wl.t - b.org;
            M g = mul(b.Cinv[i], wl); g.t = g.t + b.org;
            to12(g, &game[i * 12]);
        }
    }
    if (!game.empty()) {                                   // кости игры — тоже позой рагдолла (тень, коллизия)
        uint32_t arr = 0;
        if (plat::safe_read(inst + 0x1C, &arr, 4) && arr) plat::safe_write(arr, game.data(), game.size() * 4);
    }
}

} // namespace

// попадание: луч пули (стрелок + направление) — часть, ближайшая к нему, среди частей класса, который назвала
// игра (6-й аргумент shot: 5 голова, 4 торс, 0..3 конечности). Возвращает направление удара (почти горизонтально).
static V pick_hit(Body& b, const Shot& s, int& part, V& hit_at, float& best) {
    V ro = V{ s.a[0], s.a[1], s.a[2] } - b.org, rd = norm(V{ s.b[0], s.b[1], s.b[2] });
    std::vector<int> cand;
    if (s.arg6 == 5) cand = { B_HEAD };
    else if (s.arg6 == 4) cand = { B_CHEST, B_BELLY, B_PELVIS };
    else if (s.arg6 >= 0 && s.arg6 <= 3) cand = { B_LUA, B_LFA, B_RUA, B_RFA, B_LTH, B_LCA, B_RTH, B_RCA, B_LFT, B_RFT };
    else cand = { B_PELVIS, B_BELLY, B_CHEST, B_HEAD, B_LUA, B_LFA, B_RUA, B_RFA, B_LTH, B_LCA, B_RTH, B_RCA, B_LFT, B_RFT };
    best = 1e30f;
    for (int i : cand) {
        V e0 = end_a(b.r[i]), e1 = end_b(b.r[i]);
        for (int k = 0; k <= 8; ++k) {
            V q = e0 + (e1 - e0) * (k / 8.0f), d = q - ro;
            V off = d - rd * dot(d, rd);
            float dl = len(off) - b.r[i].rad;
            if (i == B_PELVIS) dl += 12.0f;          // торс — скорее грудь: таз берём, только если луч явно ниже
            if (dl < best) { best = dl; part = i; hit_at = q - off * std::min(1.0f, b.r[i].rad / std::max(1e-3f, len(off))); }
        }
    }
    V dir = rd; dir.y = std::max(-0.25f, std::min(0.05f, dir.y));
    return norm(dir);
}
// основной удар — в точку попадания, с закруткой. В таз и ноги слабее: это почти центр масс, тело улетало
// «столбиком»; в верх тела — полностью: корпус откидывается, ступни держат, тело поворачивается
static void hit_part(Body& b, int part, V hit_at, V impulse) {
    Rigid& h = b.r[part];
    if (h.inv_m == 0) return;
    float m = 1.0f / h.inv_m;
    float k = part == B_PELVIS ? 0.35f : (is_leg(part) ? 0.5f : 0.8f);
    V J = impulse * (m * k);
    h.v = h.v + J * h.inv_m;
    h.w = h.w + inv_I_world(h, cross(hit_at - h.x, J));
    float wl = len(h.w); if (wl > 20) h.w = h.w * (20 / wl);
}

// тела, которые давно не рисуются (труп убран игрой, ушли далеко) и лишние — забыть (память за долгую игру)
const double BODY_FORGET = 600.0;
const size_t BODY_MAX = 96;
void prune_bodies(double t) {
    for (auto it = g_bodies.begin(); it != g_bodies.end();) {
        if (it->second.stage >= 1 && it->second.seen > 0 && t - it->second.seen > BODY_FORGET) it = g_bodies.erase(it);
        else ++it;
    }
    while (g_bodies.size() > BODY_MAX) {                   // самое давно не виденное
        auto old = g_bodies.begin();
        for (auto it = g_bodies.begin(); it != g_bodies.end(); ++it) if (it->second.seen < old->second.seen) old = it;
        g_bodies.erase(old);
    }
}

void on_palette(int entity, uintptr_t inst, float* mats, unsigned seq) {
    std::lock_guard<std::mutex> l(g_mu);
    static double last_prune = 0;
    double tp = now();
    if (tp - last_prune > 5.0) { last_prune = tp; prune_bodies(tp); }
    auto it = g_bodies.find(entity);
    if (it == g_bodies.end()) return;
    Body& b = it->second;
    b.seen = tp;
    ++b.palettes;
    // номер сущности отдан другому объекту (бутылка, другой человек): иная модель — тело забыть, НЕ писать матрицы
    // (поза из n узлов старого тела в буфер нового — запись за конец, порча памяти и краш в verender2)
    if (b.stage >= 1) {
        uint8_t n = 0;
        if (!plat::safe_read(inst + 8, &n, 1) || n != (uint8_t)b.n) {
            logf("рагдолл #%d: число костей сменилось (%d -> %d) — тело забыто", entity, b.n, (int)n);
            g_bodies.erase(it);
            return;
        }
    }
    if (b.seq != seq) {
        b.seq = seq;
        double t = now();
        if (b.stage == 0) {
            if (!read_model(b, inst)) { logf("рагдолл #%d: модель не прочитана", entity); g_bodies.erase(it); return; }
            b.inst0 = inst;
            b.S1.assign(mats, mats + b.n * 12);
            b.t1 = t; b.stage = 1;
            return;
        }
        if (b.stage == 1) {
            if (!build(b, mats)) { g_bodies.erase(it); return; }
            // начальная скорость частей — половина скорости анимации смерти (по двум кадрам), не больше 2.5 м/с
            float fdt = (float)std::max(1e-3, t - b.t1);
            if (!b.seated) {
                Body prev = b;
                prev.names = b.names;
                if (build(prev, b.S1.data())) {
                    for (int i = 0; i < B_COUNT; ++i) {
                        V v = ((b.r[i].x - prev.r[i].x) + (b.org - prev.org)) * (0.5f / fdt);
                        if (len(v) > 250) v = norm(v) * 250;
                        if (v.y > 0) v.y = 0;            // анимация смерти (в голову) дёргает вверх — тело «подпрыгивало»
                        b.r[i].v = v;
                    }
                }
                V hit_at = b.r[b.impulse_part].x;
                {
                    auto sh = g_shots.find(entity);
                    if (b.auto_part && sh != g_shots.end() && now() - sh->second.time < 1.5) {
                        float best = 0;
                        V dir = pick_hit(b, sh->second, b.impulse_part, hit_at, best);
                        b.impulse = dir * len(b.impulse);
                        logf("рагдолл #%d: попадание, часть игры %d -> тело %d (%.0f см от луча), удар %.0f", entity, sh->second.arg6,
                             b.impulse_part, best, len(b.impulse));
                    }
                }
                if (b.vehicle) {
                    // бампер бьёт по ногам: ноги — быстрее всего, корпус отстаёт — тело переворачивает через капот
                    static const float car_share[B_COUNT] = {
                        1.0f, 0.85f, 0.8f, 0.85f, 0.85f, 0.85f, 0.85f, 1.1f, 1.15f, 1.1f, 1.15f, 1.15f, 1.15f, 0.9f };
                    b.car_p = b.car_p - b.org;               // в локальные координаты тела
                    for (int i = 0; i < B_COUNT; ++i) b.r[i].v = b.r[i].v + b.impulse * car_share[i];
                    b.tone_k = 0.3f;
                    logf("рагдолл #%d: сбит машиной, удар %.0f", entity, len(b.impulse));
                } else {
                static const float share[B_COUNT] = {
                    0.25f, 1.0f, 0.9f,                   // таз, грудь, голова
                    0.5f, 0.3f, 0.5f, 0.3f,              // плечи, предплечья — отстают и раскидываются
                    0.05f, 0.0f, 0.05f, 0.0f,            // ноги — опора: тело валится вокруг ступней
                    0.0f, 0.0f,                          // ступни
                    0.6f };                              // живот
                for (int i = 0; i < B_COUNT; ++i) b.r[i].v = b.r[i].v + b.impulse * (share[i] * 0.5f);
                b.tone_k = std::max(0.25f, std::min(1.0f, 280.0f / std::max(1.0f, len(b.impulse))));
                hit_part(b, b.impulse_part, hit_at, b.impulse);
                }
                // ноги подкашиваются: таз и бёдра сразу идут вниз — колени подламываются, тело оседает и валится
                b.r[B_PELVIS].v.y -= 200.0f; b.r[B_LTH].v.y -= 110.0f; b.r[B_RTH].v.y -= 110.0f; b.r[B_CHEST].v.y -= 60.0f;
            } else {
                b.r[B_HEAD].v = b.impulse * 0.3f;
            }
            {
                uint32_t arr = 0;
                plat::safe_read(inst + 0x1C, &arr, 4);
                std::vector<float> g((size_t)b.n * 12);
                // ВЫКЛ: размер массива костей игры не проверен — запись n×12 float портила память, краш в verender2
                // (VE_GetRF2PartsCount+0x144). Тень и попадания от него всё равно не зависят (см. reverse-notes).
                b.game_bones = false && arr && plat::safe_read(arr, g.data(), g.size() * 4);
                if (b.game_bones) {
                    b.Cinv.resize(b.n);
                    for (int i = 0; i < b.n; ++i) {
                        M a = from12(&g[i * 12]); a.t = a.t - b.org;
                        M w = b.W0[i]; w.t = w.t - b.org;
                        b.Cinv[i] = mul(a, inverse(w));
                    }
                }
            }
            // разбор: матрицы костей самой игры (объект анимации +0x1C) против наших W0 — тень и попадания
            // идут от них; первые 3 тела — в журнал (узел таза: 16 float подряд)
            static int arr_log = 0;
            if (arr_log < 3) {
                ++arr_log;
                uint32_t arr = 0; float f[32] = {};
                plat::safe_read(inst + 0x1C, &arr, 4);
                int pn = 0;
                for (int i = 0; i < b.n; ++i) if (b.driver[i] == B_PELVIS) { pn = i; break; }
                if (arr) plat::safe_read(arr + pn * 64, f, sizeof(f));
                const M& w = b.W0[pn];
                logf("рагдолл #%d: узел %d, W0 строки (%.2f %.2f %.2f | %.2f %.2f %.2f | %.2f %.2f %.2f) t (%.1f %.1f %.1f)", entity, pn,
                     w.r[0], w.r[1], w.r[2], w.r[3], w.r[4], w.r[5], w.r[6], w.r[7], w.r[8], w.t.x, w.t.y, w.t.z);
                logf("рагдолл #%d: +0x1C=%08X [%d*64]: %.2f %.2f %.2f %.2f | %.2f %.2f %.2f %.2f | %.2f %.2f %.2f %.2f | %.1f %.1f %.1f %.2f | %.2f %.2f %.2f %.2f",
                     entity, arr, pn, f[0], f[1], f[2], f[3], f[4], f[5], f[6], f[7], f[8], f[9], f[10], f[11], f[12], f[13], f[14], f[15],
                     f[16], f[17], f[18], f[19]);
            }
            // вещи: скорость того, кто держал; шляпа — ещё вверх и по удару, с закруткой
            for (auto& pr : b.props) {
                const Rigid& par = b.r[pr.parent_part];
                pr.r.v = par.v * 0.6f;                   // часть скорости — вещь «отстаёт» от тела
                std::string nm = b.names[pr.node];
                for (auto& ch : nm) ch = (char)tolower((unsigned char)ch);
                bool hat = pr.hat;
                if (hat) {
                    pr.r.v = pr.r.v + b.impulse * 0.25f + V{ 0, 120.0f, 0 };
                    pr.r.w = V{ 6.0f, 2.0f, -4.0f };
                } else {
                    pr.r.v = pr.r.v + b.impulse * 0.1f + V{ 0, 30.0f, 0 };
                    pr.r.w = V{ 3.0f, -5.0f, 2.0f };
                }
            }
            if (!b.props.empty()) {
                std::string list;
                for (auto& pr : b.props) { list += b.names[pr.node]; list += pr.hat ? "(убор) " : " "; }
                logf("рагдолл #%d: вещей слетает/выпадает: %d — %s", entity, (int)b.props.size(), list.c_str());
            }
            b.last = t; b.stage = 2;
            logf("рагдолл #%d: старт, узлов %d, земля %.1f%s", entity, b.n, b.ground, b.seated ? ", сидит" : "");
        } else if (b.stage == 2) {
            b.acc += (float)std::min(0.1, t - b.last);
            b.last = t;
            frame_world(b, (short)entity);
            int steps = 0;
            while (b.acc >= kStep && steps < 40) { step(b, kStep); b.acc -= kStep; ++steps; ++b.steps; }
            if (steps == 40) b.acc = 0;
            if (b.grab) { b.calm = 0; b.down = 0; b.steps = std::min(b.steps, 300u); }
            else if (b.calm > 0.3f || (!b.seated && b.down > 1.0f && b.vmax < 25.0f) || (b.seated && b.steps > 720) || b.steps > 960) {
                b.stage = 3; logf("рагдолл #%d: успокоился", entity);
            }
        }
    }
    if (b.stage >= 2) { write(b, mats, inst); ++b.writes; }
}

void on_shot(const Shot& s0) {
    Shot s = s0; s.time = now();
    std::lock_guard<std::mutex> l(g_mu);
    if (g_shot_log < 40) {                                // первые попадания — в журнал (разбор аргументов)
        ++g_shot_log;
        logf("попадание #%d: часть %d, a (%.1f %.1f %.1f), b (%.2f %.2f %.2f), сила %.2f, арг1 %d арг2 %d арг6 %d арг8 %d",
             s.victim, s.part, s.a[0], s.a[1], s.a[2], s.b[0], s.b[1], s.b[2], s.power, s.arg1, s.arg2, s.arg6, s.arg8);
    }
    if (g_shots.size() > 512) g_shots.clear();
    g_shots[s.victim] = s;
    // по лежащему телу: выстрел будит его и дёргает часть, в которую попали
    auto it = g_bodies.find(s.victim);
    if (it != g_bodies.end() && it->second.stage >= 2 && !it->second.seated) {
        Body& b = it->second;
        int part = B_CHEST; V at = b.r[part].x; float best = 0;
        V dir = pick_hit(b, s, part, at, best);
        hit_part(b, part, at, dir * (g_force_default * 0.6f));
        if (b.stage == 3) logf("рагдолл #%d: попадание по телу — проснулось (часть %d)", s.victim, part);
        b.stage = 2; b.calm = 0; b.acc = 0; b.last = now();
        b.steps = 200;                                   // тонуса уже нет (0.83 с); «застыть не позже 4 с» — отсчёт почти заново
    }
}

static int ray_bodies(V ro, V rd, float maxlen, int ignore, float& t_out, int* part, V* at);

void on_bullet(const float* o, const float* d) {
    V ro{ o[0], o[1], o[2] }, rd{ d[0], d[1], d[2] };
    if (len(rd) < 1e-4f) return;
    rd = norm(rd);
    std::lock_guard<std::mutex> l(g_mu);
    float best_t; int best_part = -1; V best_at;
    int bid = ray_bodies(ro, rd, 5000.0f, -1, best_t, &best_part, &best_at);   // луч до 50 м
    if (bid < 0) return;
    Body* best_b = &g_bodies[bid];
    if (best_b->seated) return;
    float wd;                                            // стена между стрелком и телом — не попал
    if (best_t > 70.0f && trace(ro + rd * 60.0f, rd, best_t - 65.0f, wd, (short)best_b->id)) return;   // от ствола 60 см — мимо самого стрелка
    Body& b = *best_b;
    V dir = rd; dir.y = std::max(-0.25f, std::min(0.05f, dir.y)); dir = norm(dir);
    hit_part(b, best_part, best_at, dir * (g_force_default * 0.7f));
    if (b.stage == 3) logf("рагдолл #%d: пуля по телу — проснулось (часть %d, %.0f см)", b.id, best_part, best_t);
    b.stage = 2; b.calm = 0; b.acc = 0; b.last = now();
    b.steps = 200;
}

// ближайшее попадание луча в капсулы лежащих тел: номер тела или -1, t — расстояние
static int ray_bodies(V ro, V rd, float maxlen, int ignore, float& t_out, int* part, V* at) {
    int best = -1; float best_t = maxlen;
    for (auto& kv : g_bodies) {
        Body& b = kv.second;
        if (b.stage < 2 || b.id == ignore) continue;
        V lo = ro - b.org;
        for (int i = 0; i < B_COUNT; ++i) {
            V cp, cq;
            closest_seg(lo, lo + rd * maxlen, end_a(b.r[i]), end_b(b.r[i]), cp, cq);
            if (len(cq - cp) > b.r[i].rad + 2.0f) continue;   // +2 см — навести легче
            float t = dot(cp - lo, rd);
            if (t > 0 && t < best_t) {
                best_t = t; best = b.id;
                if (part) *part = i;
                if (at) *at = cq + norm(cp - cq) * b.r[i].rad;
            }
        }
    }
    t_out = best_t;
    return best;
}

int focus_pick(int ignore, const float* o, const float* d, float length, int orig) {
    V ro{ o[0], o[1], o[2] }, rd{ d[0], d[1], d[2] };
    if (len(rd) < 1e-4f || length <= 0) return orig;
    rd = norm(rd);
    std::lock_guard<std::mutex> l(g_mu);
    if (g_bodies.empty()) return orig;
    auto ob = g_bodies.find(orig);
    bool orig_is_body = ob != g_bodies.end() && ob->second.stage >= 2;
    float t;
    int mine = ray_bodies(ro, rd, length, ignore, t, nullptr, nullptr);
    if (mine >= 0) {
        float wd;
        if (t > 70.0f && trace(ro + rd * 60.0f, rd, t - 65.0f, wd, (short)mine)) mine = -1;   // за стеной
    }
    if (mine < 0) return orig_is_body ? 0 : orig;        // в «прямоугольник» анимации, но мимо тела — не цель
    if (orig <= 0 || orig_is_body) return mine;
    // игра нашла что-то другое: кто ближе (до сущности — по её позиции)
    static uintptr_t sv_ent = plat::proc_address("vital.dll", "?sv_ent@@3PAPAVt_entity@@A");
    uint32_t e = 0; float pos[3];
    if (sv_ent && plat::safe_read(sv_ent + (uintptr_t)orig * 4, &e, 4) && e && plat::safe_read(e + 0x20, pos, 12)) {
        float od = dot(V{ pos[0], pos[1], pos[2] } - ro, rd);
        if (od < t) return orig;
    }
    return mine;
}

// ---------------------------------------------------------------- кости живых (для «магнетизма» пуль)
struct SkelModel { std::vector<V> bt; std::vector<int> parent; int pel = -1, lft = -1, rft = -1, lth = -1, rth = -1, neck = -1, head = -1, lua = -1, rua = -1, lca = -1, rca = -1; M bhead{}; };
struct Skel { double time = 0; unsigned seq = 0; std::vector<V> pos; const SkelModel* model = nullptr; M whead{}; };
std::mutex g_skel_mu;
std::map<uintptr_t, SkelModel> g_skel_models;
std::map<int, Skel> g_skel;

void on_skel(int entity, uintptr_t inst, const float* mats, unsigned seq) {
    std::lock_guard<std::mutex> l(g_skel_mu);
    Skel& sk = g_skel[entity];
    if (sk.seq == seq && sk.time > 0) return;              // палитра грузится частями — раз на отрисовку
    auto mi = g_skel_models.find(inst);
    // экземпляр модели по этому адресу мог смениться (игра освободила и выделила заново под другую модель) —
    // число узлов не совпало: старую запись прочь (иначе чтение палитры за её концом)
    if (mi != g_skel_models.end()) {
        uint8_t n0 = 0;
        if (!plat::safe_read(inst + 8, &n0, 1) || n0 != (uint8_t)mi->second.bt.size()) {
            for (auto& kv : g_skel) if (kv.second.model == &mi->second) kv.second.model = nullptr;
            g_skel_models.erase(mi);
            mi = g_skel_models.end();
        }
    }
    if (mi == g_skel_models.end()) {
        if (g_skel_models.size() > 512) {                  // кэш полон — и ссылки скелетов на модели прочь
            g_skel_models.clear();
            for (auto& kv : g_skel) kv.second.model = nullptr;
        }
        Body tmp;
        if (!read_model(tmp, inst)) return;
        SkelModel m;
        m.bt.resize(tmp.n); m.parent.resize(tmp.n);
        for (int i = 0; i < tmp.n; ++i) {
            std::string nm = tmp.names[i];
            for (auto& ch : nm) ch = (char)tolower((unsigned char)ch);
            bool helper = nm.compare(0, 3, "gr_") == 0 || nm.compare(0, 4, "grh_") == 0;   // оружие в руке и т.п.
            m.bt[i] = tmp.B[i].t;
            m.parent[i] = helper ? -2 : tmp.parent[i];
        }
        m.pel = find_any(tmp.names, { "pelvis", "pelv" });
        m.lft = find_any(tmp.names, { "l foot", "lfoot", "l_foot" });
        m.rft = find_any(tmp.names, { "r foot", "rfoot", "r_foot" });
        m.lth = find_any(tmp.names, { "l thig", "lthigh", "l_thigh" });
        m.rth = find_any(tmp.names, { "r thig", "rthigh", "r_thigh" });
        m.neck = find_any(tmp.names, { "neck" });
        if (m.neck < 0) m.neck = find_any(tmp.names, { "spine2", "spine1" });
        m.head = find_any(tmp.names, { " head", "head" });
        m.lua = find_any(tmp.names, { "l uppe", "lupperarm", "l_upperarm" });
        m.rua = find_any(tmp.names, { "r uppe", "rupperarm", "r_upperarm" });
        m.lca = find_any(tmp.names, { "l calf", "lcalf", "l_calf" });
        m.rca = find_any(tmp.names, { "r calf", "rcalf", "r_calf" });
        if (m.head < 0) for (int i = 0; i < tmp.n; ++i) {   // у части моделей головы Bip01 нет — только GR_01_HEAD
            std::string nm = tmp.names[i]; for (auto& ch : nm) ch = (char)tolower((unsigned char)ch);
            if (nm.find("head") != std::string::npos && nm.find("forehead") == std::string::npos) { m.head = i; break; }
        }
        if (m.head >= 0) m.bhead = tmp.B[m.head];
        mi = g_skel_models.emplace(inst, std::move(m)).first;
    }
    const SkelModel& m = mi->second;
    int n = (int)m.bt.size();
    sk.pos.resize(n);
    for (int i = 0; i < n; ++i) sk.pos[i] = xform(m.bt[i], from12(mats + i * 12));
    if (m.head >= 0 && m.head < n) sk.whead = mul(m.bhead, from12(mats + m.head * 12));   // голова в мире
    sk.model = &m; sk.seq = seq; sk.time = now();
}

float g_gun_assist = 0.0f, g_gun_assist_max = 25.0f;
// pose.facing(id) -> fx, fz (единичный, куда смотрит корпус), hx, hy, hz (голова, мир) — по скелету последней
// отрисовки (не старше 0.5 с): вперёд = вверх (таз -> шея) × (левое бедро − правое). nil — не рисовался.
int l_facing(lua_State* L) {
    int id = (int)luaL_checkinteger(L, 1);
    std::lock_guard<std::mutex> l(g_skel_mu);
    auto it = g_skel.find(id);
    if (it == g_skel.end() || !it->second.model || now() - it->second.time > 0.5) return 0;
    const Skel& sk = it->second; const SkelModel& m = *sk.model;
    int n = (int)sk.pos.size();
    if (m.pel < 0 || m.lth < 0 || m.rth < 0 || m.neck < 0 || m.pel >= n || m.lth >= n || m.rth >= n || m.neck >= n) return 0;
    V up = norm(sk.pos[m.neck] - sk.pos[m.pel]);
    V lft = sk.pos[m.lth] - sk.pos[m.rth];
    V f = cross(up, lft); f.y = 0;
    float L0 = len(f);
    if (L0 < 1e-4f) return 0;
    V hd = (m.head >= 0 && m.head < n) ? sk.pos[m.head] : sk.pos[m.neck];
    lua_pushnumber(L, f.x / L0); lua_pushnumber(L, f.z / L0);
    lua_pushnumber(L, hd.x); lua_pushnumber(L, hd.y); lua_pushnumber(L, hd.z);
    return 5;
}

// pose.head_axes(id) -> 9 чисел: три оси кости головы в мире (единичные, строки матрицы), 10-е — число костей — по последней отрисовке
// (не старше 0.5 с); какая ось «лицо» — подбирает bp.look (сравнивает с pose.facing). nil — не рисовался.
int l_head_axes(lua_State* L) {
    int id = (int)luaL_checkinteger(L, 1);
    std::lock_guard<std::mutex> l(g_skel_mu);
    auto it = g_skel.find(id);
    if (it == g_skel.end() || !it->second.model || it->second.model->head < 0 || now() - it->second.time > 0.5) return 0;
    const M& w = it->second.whead;
    for (int k = 0; k < 3; ++k) {
        V a{ w.r[k * 3], w.r[k * 3 + 1], w.r[k * 3 + 2] };
        float L0 = len(a); if (L0 < 1e-6f) L0 = 1;
        lua_pushnumber(L, a.x / L0); lua_pushnumber(L, a.y / L0); lua_pushnumber(L, a.z / L0);
    }
    lua_pushinteger(L, (lua_Integer)it->second.pos.size());   // 10-е: костей в скелете (тип модели — для калибровки)
    return 10;
}

// pose.los(x1, y1, z1, x2, y2, z2 [, пропустить_id]) -> true, если между точками ничего нет (стены, предметы,
// машины — как видит физика тел); иначе false, расстояние до препятствия
int l_los(lua_State* L) {
    V a{ (float)luaL_checknumber(L, 1), (float)luaL_checknumber(L, 2), (float)luaL_checknumber(L, 3) };
    V b{ (float)luaL_checknumber(L, 4), (float)luaL_checknumber(L, 5), (float)luaL_checknumber(L, 6) };
    short ig = (short)luaL_optinteger(L, 7, -1);
    V d = b - a;
    float L0 = len(d);
    if (L0 < 1.0f) { lua_pushboolean(L, 1); return 1; }
    float dist;
    if (trace(a, d * (1.0f / L0), L0, dist, ig)) { lua_pushboolean(L, 0); lua_pushnumber(L, dist); return 2; }
    lua_pushboolean(L, 1);
    return 1;
}

static V bp_v(const float* f) { return V{ f[0], f[1], f[2] }; }

bool line_clear(const float* a, const float* b, short ignore) {
    V A{ a[0], a[1], a[2] }, B{ b[0], b[1], b[2] };
    V d = B - A;
    float L0 = len(d);
    if (L0 < 1.0f) return true;
    float dist;
    return !trace(A, d * (1.0f / L0), L0, dist, ignore);
}

bool body_points(int id, BodyPoints& bp) {
    std::lock_guard<std::mutex> l(g_skel_mu);
    auto it = g_skel.find(id);
    if (it == g_skel.end() || !it->second.model || now() - it->second.time > 0.5) return false;
    const Skel& sk = it->second; const SkelModel& m = *sk.model;
    int n = (int)sk.pos.size();
    auto ok = [&](int k) { return k >= 0 && k < n; };
    if (!ok(m.pel) || !ok(m.neck)) return false;
    auto put = [](float* o, V v) { o[0] = v.x; o[1] = v.y; o[2] = v.z; };
    V pel = sk.pos[m.pel], neck = sk.pos[m.neck];
    put(bp.head, ok(m.head) ? sk.pos[m.head] + V{ 0, 8, 0 } : neck + V{ 0, 20, 0 });
    put(bp.chest, pel + (neck - pel) * 0.7f);
    put(bp.belly, pel + (neck - pel) * 0.25f);
    V lth = ok(m.lth) ? sk.pos[m.lth] : pel, rth = ok(m.rth) ? sk.pos[m.rth] : pel;
    V lca = ok(m.lca) ? sk.pos[m.lca] : lth - V{ 0, 40, 0 }, rca = ok(m.rca) ? sk.pos[m.rca] : rth - V{ 0, 40, 0 };
    put(bp.lleg, (lth + lca) * 0.5f);
    put(bp.rleg, (rth + rca) * 0.5f);
    V side = norm(lth - rth);
    V lua = ok(m.lua) ? sk.pos[m.lua] : bp_v(bp.chest) + side * 22.0f;
    V rua = ok(m.rua) ? sk.pos[m.rua] : bp_v(bp.chest) - side * 22.0f;
    put(bp.larm, lua); put(bp.rarm, rua);
    return true;
}

int near_ray(const float* o, const float* d, float r, NearHit* out, int max) {
    V O{ o[0], o[1], o[2] }, D = norm(V{ d[0], d[1], d[2] });
    int n = 0;
    double t = now();
    std::lock_guard<std::mutex> l(g_skel_mu);
    for (auto& kv : g_skel) {
        const Skel& sk = kv.second;
        if (!sk.model || t - sk.time > 0.5 || n >= max) continue;
        const SkelModel& m = *sk.model;
        int k = m.neck >= 0 ? m.neck : m.pel;
        if (k < 0 || k >= (int)sk.pos.size()) continue;
        V c = sk.pos[k] - V{ 0, 20, 0 };                   // грудь
        V w = c - O;
        float along = dot(w, D);
        if (along <= 0) continue;
        float dd = len(w - D * along);
        if (dd < r) { out[n].id = kv.first; out[n].dist = dd; ++n; }
    }
    return n;
}

// pose.sit_check(id) -> высота таза над ступнями (см), глубина опоры под тазом (см; nil — пусто до 80 см)
// по последней отрисовке (не старше 0.5 с); nil — персонаж не рисовался / нет костей
int l_sit_check(lua_State* L) {
    int id = (int)luaL_checkinteger(L, 1);
    V pel, ft;
    {
        std::lock_guard<std::mutex> l(g_skel_mu);
        auto it = g_skel.find(id);
        if (it == g_skel.end() || !it->second.model || now() - it->second.time > 0.5) return 0;
        const Skel& sk = it->second; const SkelModel& m = *sk.model;
        if (m.pel < 0 || m.lft < 0 || m.rft < 0 || m.pel >= (int)sk.pos.size()) return 0;
        pel = sk.pos[m.pel];
        ft = sk.pos[m.lft].y < sk.pos[m.rft].y ? sk.pos[m.lft] : sk.pos[m.rft];
    }
    lua_pushnumber(L, pel.y - ft.y);
    float dist;
    if (trace(pel + V{ 0, 5.0f, 0 }, V{ 0, -1, 0 }, 85.0f, dist, (short)id)) lua_pushnumber(L, dist - 5.0f);
    else lua_pushnil(L);
    return 2;
}

int bullet_assist(const float* o, float* d, int ignore, float assist_deg, float max_cm) {
    V ro{ o[0], o[1], o[2] }, rd{ d[0], d[1], d[2] };
    if (len(rd) < 1e-4f || assist_deg <= 0) return -1;
    rd = norm(rd);
    static uintptr_t sv_ent = plat::proc_address("vital.dll", "?sv_ent@@3PAPAVt_entity@@A");
    const float BODY = 9.0f, MAXLEN = 15000.0f;            // «толщина» кости (см), луч до 150 м
    float tn = std::tan(assist_deg * DEG);
    int best = -1; float best_t = MAXLEN, best_dist = 0; V best_q;
    double tnow = now();
    {
        std::lock_guard<std::mutex> l(g_skel_mu);
        for (auto it = g_skel.begin(); it != g_skel.end();) {
            Skel& sk = it->second;
            if (tnow - sk.time > 2.0) { it = g_skel.erase(it); continue; }   // давно не рисовался
            int ent = it->first; ++it;
            if (ent == ignore || tnow - sk.time > 0.25 || !sk.model) continue;
            uint32_t e = 0; int state = 0; uint32_t type = 0;
            if (!sv_ent || !plat::safe_read(sv_ent + (uintptr_t)ent * 4, &e, 4) || !e) continue;
            plat::safe_read(e + 0x938, &state, 4);
            plat::safe_read(e + 0x08, &type, 4);
            if (state == 10) continue;                                            // мёртвые — рагдолл сам
            if (type != 0x656E7063 && type != 0x6D68746D) continue;              // люди: enpc, mhtm
            const SkelModel& m = *sk.model;
            for (int i = 0; i < (int)sk.pos.size(); ++i) {
                int p = m.parent[i];
                if (p < 0 || p >= (int)sk.pos.size() || m.parent[p] == -2) continue;
                V a = sk.pos[p], bb = sk.pos[i];
                float L = len(bb - a);
                if (L < 2.0f || L > 70.0f) continue;
                V cp, cq;
                closest_seg(ro, ro + rd * MAXLEN, a, bb, cp, cq);
                float t = dot(cp - ro, rd);
                if (t < 50.0f || t >= best_t) continue;
                float allow = BODY + std::min(max_cm, t * tn);
                float dist = len(cq - cp);
                if (dist > allow) continue;
                best = ent; best_t = t; best_dist = dist; best_q = cq;
            }
        }
    }
    if (best < 0 || best_dist <= BODY) return best < 0 ? -1 : best;   // и так попадает — не трогаем
    float wd;
    V nd = norm(best_q - ro);
    if (trace(ro + nd * 60.0f, nd, len(best_q - ro) - 70.0f, wd, (short)best)) return -1;   // за стеной
    d[0] = nd.x; d[1] = nd.y; d[2] = nd.z;
    return best;
}

void on_death(int victim, int weapon) {
    std::lock_guard<std::mutex> l(g_mu);
    if (!g_auto) return;
    auto ex = g_bodies.find(victim);
    if (ex != g_bodies.end() && now() - ex->second.created < 2.0) return;
    Body b; b.id = victim; b.created = now();
    auto f = g_force.find(weapon);
    float force = f != g_force.end() ? f->second : g_force_default;
    b.impulse = V{ force, 0, 0 };                        // направление — по лучу пули при сборке тела
    g_bodies[victim] = b;
    logf("рагдолл #%d: смерть от попадания (оружие %d) — старт сразу, сила %.0f", victim, weapon, force);
}

bool active(int entity) {
    std::lock_guard<std::mutex> l(g_mu);
    auto it = g_bodies.find(entity);
    return it != g_bodies.end() && it->second.stage >= 2;
}

void reset() { std::lock_guard<std::mutex> l(g_mu); g_bodies.clear(); }

namespace {
int l_ragdoll(lua_State* L) {
    int id = (int)luaL_checkinteger(L, 1);
    std::lock_guard<std::mutex> l(g_mu);
    auto ex = g_bodies.find(id);                         // только что заведена при смерти (перехват shot) — не трогать
    if (ex != g_bodies.end() && now() - ex->second.created < 2.0) return 0;
    Body b; b.id = id; b.created = now();                // запись с тем же номером — заменить (номера переиспользуются)
    b.impulse = { (float)luaL_optnumber(L, 2, 0), (float)luaL_optnumber(L, 3, 0), (float)luaL_optnumber(L, 4, 0) };
    int p = (int)luaL_optinteger(L, 5, -1);
    b.auto_part = p < 0;
    if (lua_type(L, 6) == LUA_TSTRING && std::string(lua_tostring(L, 6)) == "car") {
        b.vehicle = true; b.auto_part = false;
        // 7..12: позиция и скорость машины (мир) — машина толкает тело, а не проезжает сквозь
        if (lua_isnumber(L, 7)) {
            b.car_p = { (float)lua_tonumber(L, 7), (float)luaL_optnumber(L, 8, 0), (float)luaL_optnumber(L, 9, 0) };
            b.car_v = { (float)luaL_optnumber(L, 10, 0), (float)luaL_optnumber(L, 11, 0), (float)luaL_optnumber(L, 12, 0) };
            b.car_t = 0.8f;
        }
    }
    b.impulse_part = (p >= 0 && p < B_COUNT) ? p : B_CHEST;
    g_bodies[id] = b;
    return 0;
}
// pose.ragdoll_grab(id, x, y, z) — держать тело: грудь тянется к точке (мир); pose.ragdoll_grab(id) — отпустить.
// Тело будится (лежащее — снова в физику). Возвращает true, если рагдолл с таким номером есть.
int l_ragdoll_grab(lua_State* L) {
    int id = (int)luaL_checkinteger(L, 1);
    std::lock_guard<std::mutex> l(g_mu);
    auto it = g_bodies.find(id);
    if (it == g_bodies.end() || it->second.stage < 2) { lua_pushboolean(L, 0); return 1; }
    Body& b = it->second;
    if (lua_isnumber(L, 2)) {
        b.grab = true;
        b.grab_at = { (float)lua_tonumber(L, 2), (float)luaL_optnumber(L, 3, 0), (float)luaL_optnumber(L, 4, 0) };
        if (b.stage == 3) { b.stage = 2; b.acc = 0; b.last = now(); }
        b.seated = false;
        for (int i = 0; i < B_COUNT; ++i)                // сидящий — отцепить от скамьи (вернуть массы)
            if (b.r[i].inv_m == 0 && b.r[i].inv_m0 > 0) { b.r[i].inv_m = b.r[i].inv_m0; b.r[i].inv_I = b.r[i].inv_I0; }
    } else {
        b.grab = false;
    }
    lua_pushboolean(L, 1);
    return 1;
}
int l_ragdoll_stop(lua_State* L) {
    std::lock_guard<std::mutex> l(g_mu);
    if (lua_isnoneornil(L, 1)) g_bodies.clear(); else g_bodies.erase((int)luaL_checkinteger(L, 1));
    return 0;
}
// pose.core_stats() -> { bodies, skel, skel_models, shots } — размеры контейнеров ядра (монитор памяти)
int l_core_stats(lua_State* L) {
    lua_newtable(L);
    { std::lock_guard<std::mutex> l(g_mu);
      lua_pushinteger(L, (lua_Integer)g_bodies.size()); lua_setfield(L, -2, "bodies");
      lua_pushinteger(L, (lua_Integer)g_shots.size()); lua_setfield(L, -2, "shots"); }
    { std::lock_guard<std::mutex> l(g_skel_mu);
      lua_pushinteger(L, (lua_Integer)g_skel.size()); lua_setfield(L, -2, "skel");
      lua_pushinteger(L, (lua_Integer)g_skel_models.size()); lua_setfield(L, -2, "skel_models"); }
    return 1;
}

int l_ragdoll_info(lua_State* L) {
    int id = (int)luaL_checkinteger(L, 1);
    std::lock_guard<std::mutex> l(g_mu);
    auto it = g_bodies.find(id);
    if (it == g_bodies.end()) return 0;
    const Body& b = it->second;
    lua_newtable(L);
    lua_pushinteger(L, b.stage); lua_setfield(L, -2, "stage");
    lua_pushinteger(L, b.n); lua_setfield(L, -2, "n");
    lua_pushinteger(L, b.palettes); lua_setfield(L, -2, "palettes");
    lua_pushinteger(L, b.writes); lua_setfield(L, -2, "writes");
    lua_pushinteger(L, b.steps); lua_setfield(L, -2, "steps");
    lua_pushinteger(L, b.traces); lua_setfield(L, -2, "traces");
    lua_pushnumber(L, b.ground); lua_setfield(L, -2, "ground");
    lua_pushboolean(L, b.seated); lua_setfield(L, -2, "seated");
    lua_newtable(L);
    lua_pushnumber(L, b.r[B_PELVIS].x.x + b.org.x); lua_rawseti(L, -2, 1);
    lua_pushnumber(L, b.r[B_PELVIS].x.y + b.org.y); lua_rawseti(L, -2, 2);
    lua_pushnumber(L, b.r[B_PELVIS].x.z + b.org.z); lua_rawseti(L, -2, 3);
    lua_setfield(L, -2, "pelvis");
    return 1;
}
// pose.last_hit(id) -> {part, a = {x,y,z}, b = {x,y,z}, power, age (с), arg1, arg2, arg6, arg8} | nil
int l_last_hit(lua_State* L) {
    int id = (int)luaL_checkinteger(L, 1);
    std::lock_guard<std::mutex> l(g_mu);
    auto it = g_shots.find(id);
    if (it == g_shots.end()) return 0;
    const Shot& s = it->second;
    lua_newtable(L);
    lua_pushinteger(L, s.part); lua_setfield(L, -2, "part");
    lua_newtable(L); for (int k = 0; k < 3; ++k) { lua_pushnumber(L, s.a[k]); lua_rawseti(L, -2, k + 1); } lua_setfield(L, -2, "a");
    lua_newtable(L); for (int k = 0; k < 3; ++k) { lua_pushnumber(L, s.b[k]); lua_rawseti(L, -2, k + 1); } lua_setfield(L, -2, "b");
    lua_pushnumber(L, s.power); lua_setfield(L, -2, "power");
    lua_pushnumber(L, now() - s.time); lua_setfield(L, -2, "age");
    lua_pushinteger(L, s.arg1); lua_setfield(L, -2, "arg1");
    lua_pushinteger(L, s.arg2); lua_setfield(L, -2, "arg2");
    lua_pushinteger(L, s.arg6); lua_setfield(L, -2, "arg6");
    lua_pushinteger(L, s.arg8); lua_setfield(L, -2, "arg8");
    return 1;
}
// pose.ragdoll_trace_flags([флаги]) -> текущие флаги трассировки мира
int l_ragdoll_trace_flags(lua_State* L) {
    if (lua_isinteger(L, 1)) g_trace_flags = (int)lua_tointeger(L, 1);
    lua_pushinteger(L, g_trace_flags);
    return 1;
}
// pose.ragdoll_config{ auto = bool, default = сила, force = { [тип оружия] = сила } }
int l_ragdoll_config(lua_State* L) {
    luaL_checktype(L, 1, LUA_TTABLE);
    std::lock_guard<std::mutex> l(g_mu);
    lua_getfield(L, 1, "auto"); if (!lua_isnil(L, -1)) g_auto = lua_toboolean(L, -1) != 0; lua_pop(L, 1);
    lua_getfield(L, 1, "default"); if (lua_isnumber(L, -1)) g_force_default = (float)lua_tonumber(L, -1); lua_pop(L, 1);
    lua_getfield(L, 1, "force");
    if (lua_istable(L, -1)) {
        g_force.clear();
        lua_pushnil(L);
        while (lua_next(L, -2)) {
            if (lua_isinteger(L, -2) && lua_isnumber(L, -1)) g_force[(int)lua_tointeger(L, -2)] = (float)lua_tonumber(L, -1);
            lua_pop(L, 1);
        }
    }
    lua_pop(L, 1);
    return 0;
}
// pose.gun_assist([градусы, [см]]) -> градусы, см: «магнетизм» пуль Сола к костям людей рядом с лучом
int l_gun_assist(lua_State* L) {
    if (lua_isnumber(L, 1)) g_gun_assist = (float)lua_tonumber(L, 1);
    if (lua_isnumber(L, 2)) g_gun_assist_max = (float)lua_tonumber(L, 2);
    lua_pushnumber(L, g_gun_assist); lua_pushnumber(L, g_gun_assist_max);
    return 2;
}
// pose.ragdoll_detach([список подстрок]) -> текущий список: эти кости при смерти отцепляются и летят как шляпа
int l_ragdoll_detach(lua_State* L) {
    std::lock_guard<std::mutex> l(g_mu);
    if (lua_istable(L, 1)) {
        g_detach.clear();
        for (lua_Integer i = 1;; ++i) {
            lua_rawgeti(L, 1, i);
            if (!lua_isstring(L, -1)) { lua_pop(L, 1); break; }
            std::string v = lua_tostring(L, -1);
            for (auto& ch : v) ch = (char)tolower((unsigned char)ch);
            g_detach.push_back(v);
            lua_pop(L, 1);
        }
    }
    lua_newtable(L);
    for (size_t i = 0; i < g_detach.size(); ++i) { lua_pushstring(L, g_detach[i].c_str()); lua_rawseti(L, -2, (lua_Integer)i + 1); }
    return 1;
}
int l_ragdolls(lua_State* L) {
    std::lock_guard<std::mutex> l(g_mu);
    lua_pushinteger(L, (lua_Integer)g_bodies.size());
    return 1;
}
} // namespace

void register_lua(lua_State* L) {
    lua_pushcfunction(L, l_ragdoll); lua_setfield(L, -2, "ragdoll");
    lua_pushcfunction(L, l_ragdoll_stop); lua_setfield(L, -2, "ragdoll_stop");
    lua_pushcfunction(L, l_ragdolls); lua_setfield(L, -2, "ragdolls");
    lua_pushcfunction(L, l_ragdoll_trace_flags); lua_setfield(L, -2, "ragdoll_trace_flags");
    lua_pushcfunction(L, l_last_hit); lua_setfield(L, -2, "last_hit");
    lua_pushcfunction(L, l_ragdoll_config); lua_setfield(L, -2, "ragdoll_config");
    lua_pushcfunction(L, l_gun_assist); lua_setfield(L, -2, "gun_assist");
    lua_pushcfunction(L, l_ragdoll_detach); lua_setfield(L, -2, "ragdoll_detach");
    lua_pushcfunction(L, l_ragdoll_grab); lua_setfield(L, -2, "ragdoll_grab");
    lua_pushcfunction(L, l_sit_check); lua_setfield(L, -2, "sit_check");
    lua_pushcfunction(L, l_los); lua_setfield(L, -2, "los");
    lua_pushcfunction(L, l_facing); lua_setfield(L, -2, "facing");
    lua_pushcfunction(L, l_head_axes); lua_setfield(L, -2, "head_axes");
    lua_pushcfunction(L, l_core_stats); lua_setfield(L, -2, "core_stats");
    lua_pushcfunction(L, l_ragdoll_info); lua_setfield(L, -2, "ragdoll_info");
}

} // namespace ragdoll
} // namespace bp
