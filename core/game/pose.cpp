// Поза персонажей (разведка для рагдолла, docs/reverse-notes.md «Анимация персонажей»).
//
// vital.dll!clGetEntityAnimParams(id, float pos[3], float rot[3], tMorphParams*, int число, BYTE*) — рендер
// (verender2) спрашивает у сущности, что рисовать: позицию, поворот и записи tMorphParams по 0x1C байт —
// слои анимации (+0 номер анимации, кадры, +0xE включено) и углы кости (+0x10/+0x14/+0x18, float: verender2
// строит из них поворот через sin/cos). Перехват:
//   pose.watch(id | nil)          — запоминать записи этой сущности (pose.last)
//   pose.last() -> { id, count, ret, calls, pos = {x,y,z}, rot = {…}, entries = { {w = {7 слов}, f = {3 угла}} , … } }
//   pose.set(id, запись, x, y, z) — каждый кадр подставлять углы записи (номер с 0); pose.clear([id])
//   pose.add(id, запись, x, y, z) — каждый кадр ПРИБАВЛЯТЬ к углам записи (анимация остаётся, поверх — поворот);
//   pose.unset(id, запись) — снять подмену одной записи
//   pose.calls() -> вызовов всего
#include "pose.h"
#include "compat.h"
#include "ragdoll.h"
#include "gfx.h"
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
#include <string>
#include <cstring>
#include <map>
#include <mutex>
#include <vector>

namespace bp {
namespace pose {
namespace {

const int kEntry = 0x1C;
const int kMaxEntries = 64;

typedef int (__cdecl *GetAnim_t)(int, float*, float*, uint8_t*, int, uint8_t*);
GetAnim_t g_orig = nullptr;
void* g_target = nullptr;

struct Override { int entry; float a[3]; bool add = false; };
std::mutex g_mu;
std::map<int, std::vector<Override>> g_over;      // [id] = подмены углов
int g_watch = -1;
struct Snap {
    int id = -1, count = 0, ret = 0;
    float pos[3] = {}, rot[3] = {};
    uint8_t raw[kEntry * kMaxEntries] = {};
} g_snap;
std::atomic<unsigned> g_calls{ 0 }, g_watch_calls{ 0 };

int __cdecl hook(int id, float* pos, float* rot, uint8_t* mp, int count, uint8_t* extra) {
    int r = g_orig(id, pos, rot, mp, count, extra);
    ++g_calls;
    if (!mp || count <= 0) return r;
    std::lock_guard<std::mutex> l(g_mu);
    auto it = g_over.find(id);
    if (it != g_over.end()) {
        for (const Override& o : it->second) {
            if (o.entry < 0 || o.entry >= count) continue;
            float* f = (float*)(mp + o.entry * kEntry + 0x10);
            if (o.add) { f[0] += o.a[0]; f[1] += o.a[1]; f[2] += o.a[2]; }
            else { f[0] = o.a[0]; f[1] = o.a[1]; f[2] = o.a[2]; }
        }
    }
    if (id == g_watch) {
        ++g_watch_calls;
        g_snap.id = id; g_snap.count = count; g_snap.ret = r;
        if (pos) memcpy(g_snap.pos, pos, sizeof(g_snap.pos));
        if (rot) memcpy(g_snap.rot, rot, sizeof(g_snap.rot));
        int n = count < kMaxEntries ? count : kMaxEntries;
        memcpy(g_snap.raw, mp, (size_t)n * kEntry);
    }
    return r;
}

int l_watch(lua_State* L) {
    std::lock_guard<std::mutex> l(g_mu);
    g_watch = lua_isnoneornil(L, 1) ? -1 : (int)luaL_checkinteger(L, 1);
    g_snap = Snap();
    g_watch_calls = 0;
    return 0;
}
int l_last(lua_State* L) {
    std::lock_guard<std::mutex> l(g_mu);
    if (g_snap.id < 0) { lua_pushnil(L); return 1; }
    lua_newtable(L);
    lua_pushinteger(L, g_snap.id); lua_setfield(L, -2, "id");
    lua_pushinteger(L, g_snap.count); lua_setfield(L, -2, "count");
    lua_pushinteger(L, g_snap.ret); lua_setfield(L, -2, "ret");
    lua_pushinteger(L, g_watch_calls.load()); lua_setfield(L, -2, "calls");
    lua_newtable(L); for (int i = 0; i < 3; ++i) { lua_pushnumber(L, g_snap.pos[i]); lua_rawseti(L, -2, i + 1); } lua_setfield(L, -2, "pos");
    lua_newtable(L); for (int i = 0; i < 3; ++i) { lua_pushnumber(L, g_snap.rot[i]); lua_rawseti(L, -2, i + 1); } lua_setfield(L, -2, "rot");
    lua_newtable(L);
    int n = g_snap.count < kMaxEntries ? g_snap.count : kMaxEntries;
    for (int e = 0; e < n; ++e) {
        const uint8_t* p = g_snap.raw + e * kEntry;
        lua_newtable(L);
        lua_newtable(L);
        for (int k = 0; k < 8; ++k) { uint16_t w; memcpy(&w, p + k * 2, 2); lua_pushinteger(L, w); lua_rawseti(L, -2, k + 1); }
        lua_setfield(L, -2, "w");
        lua_newtable(L);
        for (int k = 0; k < 3; ++k) { float f; memcpy(&f, p + 0x10 + k * 4, 4); lua_pushnumber(L, f); lua_rawseti(L, -2, k + 1); }
        lua_setfield(L, -2, "f");
        lua_rawseti(L, -2, e + 1);
    }
    lua_setfield(L, -2, "entries");
    return 1;
}
int set_impl(lua_State* L, bool add) {
    int id = (int)luaL_checkinteger(L, 1);
    Override o;
    o.add = add;
    o.entry = (int)luaL_checkinteger(L, 2);
    for (int i = 0; i < 3; ++i) o.a[i] = (float)luaL_optnumber(L, 3 + i, 0);
    std::lock_guard<std::mutex> l(g_mu);
    auto& v = g_over[id];
    for (auto& x : v) if (x.entry == o.entry) { x = o; return 0; }
    v.push_back(o);
    return 0;
}
int l_set(lua_State* L) { return set_impl(L, false); }
int l_add(lua_State* L) { return set_impl(L, true); }
int l_unset(lua_State* L) {
    int id = (int)luaL_checkinteger(L, 1), e = (int)luaL_checkinteger(L, 2);
    std::lock_guard<std::mutex> l(g_mu);
    auto it = g_over.find(id);
    if (it == g_over.end()) return 0;
    auto& v = it->second;
    for (size_t i = 0; i < v.size(); ++i) if (v[i].entry == e) { v.erase(v.begin() + i); break; }
    if (v.empty()) g_over.erase(it);
    return 0;
}
int l_clear(lua_State* L) {
    std::lock_guard<std::mutex> l(g_mu);
    if (lua_isnoneornil(L, 1)) g_over.clear(); else g_over.erase((int)luaL_checkinteger(L, 1));
    return 0;
}
int l_calls(lua_State* L) { lua_pushinteger(L, g_calls.load()); return 1; }

// ---------------------------------------------------------------- зонд расчёта позы (verender2)
// model_draw (0x69019CC0, stdcall 6: объект, id сущности, модель, матрица, tMorphParams*, флаг) — запоминаем id;
// pose (0x69042500, stdcall 6) — по pose.probe(n) n вызовов (для сущности pose.probe_id или любой): до и после
// снимаем по 4 КБ по аргументам 1–5 и пишем в журнал, какие байты изменились.
typedef int (__stdcall *Draw6_t)(int, int, int, int, int, int);
Draw6_t g_orig_draw = nullptr, g_orig_pose = nullptr;
void* g_draw_target = nullptr; void* g_pose_target = nullptr;
thread_local int t_cur_entity = -1;
std::atomic<int> g_probe_left{ 0 }, g_probe_id{ -1 };

thread_local bool t_probe = false;        // идёт отрисовка сущности под зондом
thread_local unsigned t_draw_seq = 0;      // номер отрисовки (захват — один раз на отрисовку)

int __stdcall hook_draw(int a1, int id, int a3, int a4, int a5, int a6) {
    int prev = t_cur_entity;
    t_cur_entity = id;
    ++t_draw_seq;
    bool probe = g_probe_left > 0 && (g_probe_id < 0 || g_probe_id == id);
    if (probe) { --g_probe_left; t_probe = true; logf("pose-зонд: отрисовка сущности %d — начало", id); }
    int r = g_orig_draw(a1, id, a3, a4, a5, a6);
    if (probe) { t_probe = false; logf("pose-зонд: отрисовка сущности %d — конец", id); }
    t_cur_entity = prev;
    return r;
}

// Direct3D во время отрисовки под зондом: куда уходят матрицы костей
typedef HRESULT (__stdcall *SetTransform_t)(void*, DWORD, const float*);
typedef HRESULT (__stdcall *SetVSConstF_t)(void*, UINT, const float*, UINT);
SetTransform_t o_settransform = nullptr;
SetVSConstF_t o_setvsconst = nullptr;
std::atomic<int> g_d3d_logged{ 0 };
HRESULT __stdcall h_settransform(void* dev, DWORD st, const float* m) {
    if (t_probe && m && g_d3d_logged < 400) {
        ++g_d3d_logged;
        logf("  SetTransform(%u): %7.3f %7.3f %7.3f | %7.3f %7.3f %7.3f | %7.3f %7.3f %7.3f | %9.2f %9.2f %9.2f",
             (unsigned)st, m[0], m[1], m[2], m[4], m[5], m[6], m[8], m[9], m[10], m[12], m[13], m[14]);
    }
    return o_settransform(dev, st, m);
}
HRESULT __stdcall h_setvsconst(void* dev, UINT start, const float* d, UINT n) {
    if (t_probe && d && g_d3d_logged < 400) {
        ++g_d3d_logged;
        int stack_probe = 0;
        logf("  SetVertexShaderConstantF(c%u, %u) из %p (стек ~%p): %7.3f %7.3f %7.3f %7.3f | %7.3f %7.3f %7.3f %7.3f", start, n,
             (const void*)d, (void*)&stack_probe,
             d[0], d[1], d[2], d[3], n > 1 ? d[4] : 0.f, n > 1 ? d[5] : 0.f, n > 1 ? d[6] : 0.f, n > 1 ? d[7] : 0.f);
    }
    return o_setvsconst(dev, start, d, n);
}

const size_t kSnap = 4096;
thread_local uintptr_t t_inst = 0;          // объект анимации рисуемой сущности (арг. 1 расчёта позы)

int __stdcall hook_pose(int a1, int a2, int a3, int a4, int a5, int a6) {
    t_inst = (uintptr_t)a1;
    if (!t_probe) return g_orig_pose(a1, a2, a3, a4, a5, a6);
    int args[5] = { a1, a2, a3, a4, a5 };
    std::vector<uint8_t> before[5], after[5];
    bool ok[5] = {};
    for (int i = 0; i < 5; ++i) {
        before[i].resize(kSnap);
        ok[i] = args[i] > 0x10000 && plat::safe_read((uintptr_t)args[i], before[i].data(), kSnap);
    }
    // вся .data verender2 (глобальные буферы)
    const uintptr_t kData = 0x69072000; const size_t kDataN = 0x1A7488;
    static std::vector<uint8_t> d0, d1;
    d0.resize(kDataN); d1.resize(kDataN);
    bool dok = plat::safe_read(kData, d0.data(), kDataN);
    int r = g_orig_pose(a1, a2, a3, a4, a5, a6);
    if (dok && plat::safe_read(kData, d1.data(), kDataN)) {
        int runs = 0; size_t k = 0;
        while (k < kDataN && runs < 40) {
            if (d0[k] == d1[k]) { ++k; continue; }
            size_t st = k, last = k;
            while (k < kDataN && k - last < 64) { if (d0[k] != d1[k]) last = k; ++k; }   // склеить близкие изменения
            ++runs;
            size_t b = st & ~(size_t)3;
            const float* f = (const float*)(d1.data() + b);
            logf("  .data %08X..%08X (%u байт): %8.3f %8.3f %8.3f %8.3f | %8.3f %8.3f %8.3f %8.3f | %8.3f %8.3f %8.3f %8.3f",
                 (unsigned)(kData + st), (unsigned)(kData + last), (unsigned)(last - st + 1),
                 f[0], f[1], f[2], f[3], f[4], f[5], f[6], f[7], f[8], f[9], f[10], f[11]);
        }
    }
    logf("pose-зонд: сущность %d, аргументы %08X %08X %08X %08X %08X %d -> %d", t_cur_entity, a1, a2, a3, a4, a5, a6, r);
    for (int i = 0; i < 2; ++i) {                     // первые поля объектов (набор анимаций, модель): указатели
        uint32_t w[24] = {};
        if (!plat::safe_read((uintptr_t)args[i], w, sizeof(w))) continue;
        char line[400]; int o = 0;
        for (int k = 0; k < 24; ++k) o += snprintf(line + o, sizeof(line) - o, " %08X", w[k]);
        logf("  поля аргумента %d:%s", i + 1, line);
    }
    for (int i = 0; i < 5; ++i) {
        if (!ok[i]) continue;
        after[i].resize(kSnap);
        if (!plat::safe_read((uintptr_t)args[i], after[i].data(), kSnap)) continue;
        size_t first = kSnap, last = 0, n = 0;
        for (size_t k = 0; k < kSnap; ++k) if (before[i][k] != after[i][k]) { if (first == kSnap) first = k; last = k; ++n; }
        if (!n) { logf("  аргумент %d: без изменений", i + 1); continue; }
        logf("  аргумент %d: изменено %u байт, +0x%X..+0x%X", i + 1, (unsigned)n, (unsigned)first, (unsigned)last);
        // первые 4 матрицы 3×4 от начала изменений — как float
        size_t base = first & ~(size_t)3;
        for (int m = 0; m < 4 && base + (m + 1) * 48 <= kSnap; ++m) {
            const float* f = (const float*)(after[i].data() + base + m * 48);
            logf("    +0x%03X: %7.3f %7.3f %7.3f %7.3f | %7.3f %7.3f %7.3f %7.3f | %7.3f %7.3f %7.3f %7.3f",
                 (unsigned)(base + m * 48), f[0], f[1], f[2], f[3], f[4], f[5], f[6], f[7], f[8], f[9], f[10], f[11]);
        }
    }
    return r;
}

// ---------------------------------------------------------------- палитра костей (DX8RENDER)
// DX8RENDER.DLL 0x6103B320: eax — состояние, ecx — первый регистр шейдера; стек: число костей, BYTE номера[],
// float матрицы[кость][12] (4×3: строки поворота 0..8, сдвиг 9..11); ret 0xC. Умножает выбранные матрицы на
// общую (вид) и отдаёт в SetVertexShaderConstantF. Здесь — полный массив матриц костей скелета рисуемой модели:
// подменив их до загрузки, управляем позой. Перехват — на ассемблере (регистровые параметры).
void* g_palette_orig = nullptr;
void* g_palette_target = nullptr;
struct Bend { int bone; float dx, dy, dz; };
std::map<int, std::vector<Bend>> g_bends;          // [id сущности] = сдвиги костей (проверка управления)
std::atomic<int> g_pal_logged{ 0 };

// Захват для разбора скелета: pose.capture(id, кадров) — в первой загрузке палитры каждой отрисовки сущности
// копируем матрицы всех узлов, таблицу узлов (+0xC, по 43 байта) и пары исходных поз (+0x24, по 96 байт).
std::atomic<int> g_cap_id{ -1 }, g_cap_left{ 0 };
std::vector<std::string> g_cap_frames;           // кадры: матрицы
std::string g_cap_nodes, g_cap_bind, g_cap_inst;
unsigned g_cap_last_seq = 0;

extern "C" void __cdecl palette_hook_c(int count, const uint8_t* idx, float* mats) {
    if (!idx || !mats || count <= 0 || count > 256) return;
    int ent = t_cur_entity;
    if (ent >= 0 && t_inst) {
        ragdoll::on_palette(ent, t_inst, mats, t_draw_seq);
        ragdoll::on_skel(ent, t_inst, mats, t_draw_seq);
    }
    if (g_cap_left > 0 && ent == g_cap_id && t_draw_seq != g_cap_last_seq && t_inst) {
        g_cap_last_seq = t_draw_seq;                  // одна копия на отрисовку (палитра грузится частями)
        uint8_t inst[0x60] = {};
        if (plat::safe_read(t_inst, inst, sizeof(inst))) {
            int n = inst[8];                       // число узлов (+8, байт)
            uint32_t nodes = *(uint32_t*)(inst + 0xC), bind = *(uint32_t*)(inst + 0x24), arr = *(uint32_t*)(inst + 0x1C);
            if (n > 0 && n <= 200) {
                std::string m((size_t)n * 48, '\0');
                if (plat::safe_read((uintptr_t)mats, &m[0], m.size())) {
                    std::lock_guard<std::mutex> l(g_mu);
                    g_cap_frames.push_back(m);
                    if (g_cap_nodes.empty()) {
                        g_cap_inst.assign((const char*)inst, sizeof(inst));
                        g_cap_nodes.assign((size_t)n * 43, '\0'); plat::safe_read(nodes, &g_cap_nodes[0], g_cap_nodes.size());
                        g_cap_bind.assign((size_t)n * 96, '\0'); plat::safe_read(bind, &g_cap_bind[0], g_cap_bind.size());
                    }
                    logf("pose: захват кадра %u: сущность %d, узлов %d, матрицы %p (в объекте %08X)",
                         (unsigned)g_cap_frames.size(), ent, n, (void*)mats, arr);
                    --g_cap_left;
                }
            }
        }
    }
    if (t_probe && g_pal_logged < 60) {
        ++g_pal_logged;
        char line[900]; int o = 0;
        for (int i = 0; i < count && o < 800; ++i) o += snprintf(line + o, sizeof(line) - o, " %u", idx[i]);
        logf("  палитра: сущность %d, костей %d, матрицы %p, номера:%s", ent, count, (void*)mats, line);
        for (int i = 0; i < count && g_pal_logged < 60; ++i) {
            const float* m = mats + idx[i] * 12;
            logf("    кость %3u: %7.3f %7.3f %7.3f | %7.3f %7.3f %7.3f | %7.3f %7.3f %7.3f | сдвиг %10.2f %10.2f %10.2f",
                 idx[i], m[0], m[1], m[2], m[3], m[4], m[5], m[6], m[7], m[8], m[9], m[10], m[11]);
        }
    }
    std::lock_guard<std::mutex> l(g_mu);
    auto it = g_bends.find(ent);
    if (it == g_bends.end()) return;
    for (const Bend& b : it->second) {
        for (int i = 0; i < count; ++i) {
            if (idx[i] != b.bone) continue;
            float* m = mats + b.bone * 12;
            m[9] += b.dx; m[10] += b.dy; m[11] += b.dz;
            break;
        }
    }
}

__declspec(naked) void palette_detour() {
    __asm {
        pushad
        push dword ptr [esp + 44]      // матрицы (арг. 3)
        push dword ptr [esp + 44]      // номера (арг. 2)
        push dword ptr [esp + 44]      // число (арг. 1)
        call palette_hook_c
        add esp, 12
        popad
        jmp dword ptr [g_palette_orig]
    }
}

// pose.capture(id, кадров) — начать захват; pose.captured() -> { inst, nodes, bind, frames = {…} } (строки байт)
int l_capture(lua_State* L) {
    std::lock_guard<std::mutex> l(g_mu);
    g_cap_frames.clear(); g_cap_nodes.clear(); g_cap_bind.clear(); g_cap_inst.clear(); g_cap_last_seq = 0;
    g_cap_id = (int)luaL_checkinteger(L, 1);
    g_cap_left = (int)luaL_optinteger(L, 2, 8);
    return 0;
}
int l_captured(lua_State* L) {
    std::lock_guard<std::mutex> l(g_mu);
    lua_newtable(L);
    lua_pushlstring(L, g_cap_inst.data(), g_cap_inst.size()); lua_setfield(L, -2, "inst");
    lua_pushlstring(L, g_cap_nodes.data(), g_cap_nodes.size()); lua_setfield(L, -2, "nodes");
    lua_pushlstring(L, g_cap_bind.data(), g_cap_bind.size()); lua_setfield(L, -2, "bind");
    lua_newtable(L);
    for (size_t i = 0; i < g_cap_frames.size(); ++i) { lua_pushlstring(L, g_cap_frames[i].data(), g_cap_frames[i].size()); lua_rawseti(L, -2, (lua_Integer)i + 1); }
    lua_setfield(L, -2, "frames");
    return 1;
}

// pose.bend(id, кость, dx, dy, dz) — сдвинуть кость модели (проверка); pose.bend(id) — убрать
int l_bend(lua_State* L) {
    int id = (int)luaL_checkinteger(L, 1);
    std::lock_guard<std::mutex> l(g_mu);
    if (lua_isnoneornil(L, 2)) { g_bends.erase(id); return 0; }
    Bend b{ (int)luaL_checkinteger(L, 2), (float)luaL_optnumber(L, 3, 0), (float)luaL_optnumber(L, 4, 0), (float)luaL_optnumber(L, 5, 0) };
    auto& v = g_bends[id];
    for (auto& x : v) if (x.bone == b.bone) { x = b; return 0; }
    v.push_back(b);
    return 0;
}

int l_probe(lua_State* L) {
    static bool d3d_hooked = false;
    if (!d3d_hooked) {                       // перехват методов устройства — при первом зонде
        d3d_hooked = true;
        void* st = gfx::d3d_method(44); void* vc = gfx::d3d_method(94);
        if (st && MH_CreateHook(st, (void*)&h_settransform, (void**)&o_settransform) == MH_OK) bp::mh::enable(st);
        if (vc && MH_CreateHook(vc, (void*)&h_setvsconst, (void**)&o_setvsconst) == MH_OK) bp::mh::enable(vc);
        logf("pose: зонд Direct3D: SetTransform %p, SetVertexShaderConstantF %p", st, vc);
    }
    g_d3d_logged = 0;
    g_pal_logged = 0;
    g_probe_id = lua_isnoneornil(L, 2) ? -1 : (int)luaL_checkinteger(L, 2);
    g_probe_left = (int)luaL_optinteger(L, 1, 1);
    lua_pushboolean(L, g_orig_pose != nullptr);
    return 1;
}
int l_drawing(lua_State* L) { lua_pushinteger(L, t_cur_entity); return 1; }

bool hook_at(uintptr_t a, const uint8_t* sig, size_t n, void* detour, void** orig, void** target, const char* what) {
    std::vector<uint8_t> b(n);
    if (!plat::safe_read(a, b.data(), n) || memcmp(b.data(), sig, n) != 0) { logf("pose: %s — неожиданный код, не перехвачено", what); return false; }
    const char* module = a>=0x69000000 ? "verender2.dll" : "dx8render.dll";
    if (!bp::compat::hook_target(module,"@pose",a)) return false;
    if (MH_CreateHook((void*)a, detour, orig) == MH_OK && bp::mh::enable((void*)a) == MH_OK) {
        *target = (void*)a;
        logf("pose: %s перехвачено (%p)", what, (void*)a);
        return true;
    }
    logf("pose: %s — MinHook не смог", what);
    return false;
}
int l_available(lua_State* L) { lua_pushboolean(L, g_orig != nullptr); return 1; }

} // namespace

void install() {
    // зонд рендера: адреса verender2 фиксированы (база 0x69000000), код сверяется
    if ((uintptr_t)GetModuleHandleA("verender2.dll") == 0x69000000) {
        static const uint8_t sig_pose[] = { 0x81, 0xEC, 0x5C, 0x07, 0x00, 0x00, 0x53, 0x55 };
        static const uint8_t sig_draw[] = { 0xB8, 0x90, 0x13, 0x00, 0x00, 0xE8 };
        hook_at(0x69042500, sig_pose, sizeof(sig_pose), (void*)&hook_pose, (void**)&g_orig_pose, &g_pose_target, "расчёт позы");
        hook_at(0x69019CC0, sig_draw, sizeof(sig_draw), (void*)&hook_draw, (void**)&g_orig_draw, &g_draw_target, "отрисовка модели");
    }
    if ((uintptr_t)GetModuleHandleA("DX8RENDER.DLL") == 0x61000000) {
        static const uint8_t sig_pal[] = { 0x83, 0xEC, 0x30, 0x53, 0x56, 0x57, 0x8B, 0xF0, 0x8B, 0xD9 };
        hook_at(0x6103B320, sig_pal, sizeof(sig_pal), (void*)&palette_detour, &g_palette_orig, &g_palette_target, "палитра костей");
    }
    uintptr_t a = plat::proc_address("vital.dll", "?clGetEntityAnimParams@@YAHHQAM0PAUtMorphParams@@HPAE@Z");
    if (!a) { log_line("pose: vital.dll!clGetEntityAnimParams не найдена"); return; }
    if (!bp::compat::hook_target("vital.dll","?clGetEntityAnimParams@@YAHHQAM0PAUtMorphParams@@HPAE@Z",a)) return;
    if (MH_CreateHook((void*)a, (void*)&hook, (void**)&g_orig) == MH_OK && bp::mh::enable((void*)a) == MH_OK) {
        g_target = (void*)a;
        logf("pose: хук clGetEntityAnimParams установлен (%p)", (void*)a);
    } else {
        log_line("pose: не удалось перехватить clGetEntityAnimParams");
    }
}
void shutdown() {
    if (g_target) { MH_DisableHook(g_target); g_target = nullptr; }
    if (g_pose_target) { MH_DisableHook(g_pose_target); g_pose_target = nullptr; }
    if (g_draw_target) { MH_DisableHook(g_draw_target); g_draw_target = nullptr; }
    if (g_palette_target) { MH_DisableHook(g_palette_target); g_palette_target = nullptr; }
}
void open_lua(lua_State* L) {
    static const luaL_Reg fns[] = {
        { "watch", l_watch }, { "last", l_last }, { "set", l_set }, { "add", l_add }, { "unset", l_unset }, { "clear", l_clear },
        { "calls", l_calls }, { "available", l_available }, { "probe", l_probe }, { "drawing", l_drawing }, { "bend", l_bend }, { "capture", l_capture }, { "captured", l_captured },
        { nullptr, nullptr } };
    luaL_newlib(L, fns);
    ragdoll::register_lua(L);
    lua_setglobal(L, "pose");
    ragdoll::reset();
    std::lock_guard<std::mutex> l(g_mu);
    g_over.clear();                      // новое состояние Lua — старые подмены прочь
    g_bends.clear();
    g_watch = -1;
}

} // namespace pose
} // namespace bp
