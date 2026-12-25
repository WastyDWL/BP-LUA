// Общая навигационная сетка (docs/reverse-notes.md «Части уровня и пути», «Сетка узлов»).
//
// Уровень (город) нарезан на части — статические меши (vital.dll!SmPtr[smid]), у каждой своя сетка узлов:
//   [меш + 0x228] -> { узлы, число }; узел — 0x28 байт: +0 3×f32 точка (в координатах части; путь берёт y − 100),
//   +0x0C указатель на номера соседей (u16), +0x20 i8 их число, +0x21 флаги (0x10 — укрытие, 0x20 — нельзя).
// Движок ищет путь только внутри одной части (aiAStarSearch(smid …)), поэтому NPC встают на границах частей.
// Здесь: сетки всех загруженных частей — в одну (точки в мире: t_staticmesh::LocalToWindowOrigin), узлы соседних
// частей ближе LINK_DIST (по горизонтали, разница высот < LINK_DY, без стены между ними) — связаны. Поиск пути (A*)
// — по всей склейке; результат — точки мира (путь движку — aiPathAddVertex + MakeGoProgram, это делает bp.npc).
// Части подгружаются по мере движения Сола — склейка пересобирается, когда набор загруженных частей сменился.
//   nav.path(x1, y1, z1, x2, y2, z2) -> { x, y, z, x, y, z, … } (точки мира) | nil, причина
//   nav.nearest(x, y, z) -> x, y, z, smid | nil — ближайший узел (с видимостью)
//   nav.stats() -> { meshes, nodes, links, cross, build_ms, builds, paths, failed }
//   nav.rebuild() — пересобрать сейчас
#include "nav.h"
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
#include <chrono>
#include <cmath>
#include <cstdint>
#include <queue>
#include <unordered_map>
#include <vector>

namespace bp {
namespace nav {
namespace {

const int MAX_SMID = 8192;
const float NODE_DY = 100.0f;        // путь движка берёт y узла − 100 (aiPathAddNode, 0x550932A8)
const float CELL = 250.0f;           // см: клетка пространственного индекса
const float LINK_DIST = 260.0f;      // см: узлы разных частей ближе — связать (по горизонтали)
const float LINK_DY = 80.0f;         // и по высоте ближе этого
const float NEAR_DIST = 700.0f;      // см: ближайший узел к точке — не дальше
const int MAX_EXPAND = 40000;        // узлов A* за поиск

struct Node { float x, y, z; int sm; uint16_t idx; uint8_t flags; int first, count; };
std::vector<Node> g_nodes;
std::vector<int> g_links;
std::unordered_map<int64_t, std::vector<int>> g_grid;
std::vector<int> g_meshes;           // загруженные части (smid), по которым собрана склейка
struct Stats { int links = 0, cross = 0, builds = 0, paths = 0, failed = 0; double build_ms = 0; } g_stats;

uintptr_t g_smptr = 0;
typedef void(__fastcall* L2W_t)(void* sm, void* edx, float* in, float* out);
L2W_t g_l2w = nullptr;

template <class T> bool rd(uintptr_t a, T& v) { return plat::safe_read(a, &v, sizeof(T)); }

int64_t cell_key(float x, float z) {
    int64_t cx = (int64_t)std::floor(x / CELL), cz = (int64_t)std::floor(z / CELL);
    return (cx << 32) ^ (cz & 0xFFFFFFFF);
}

bool resolve() {
    if (!g_smptr) g_smptr = plat::proc_address("vital.dll", "?SmPtr@@3PAPAVt_staticmesh@@A");
    if (!g_l2w) g_l2w = (L2W_t)plat::proc_address("vital.dll", "?LocalToWindowOrigin@t_staticmesh@@QAEXQAM0@Z");
    return g_smptr && g_l2w;
}

// загруженные части с сеткой
std::vector<int> loaded_meshes() {
    std::vector<int> out;
    for (int i = 1; i < MAX_SMID; ++i) {
        uint32_t sm = 0, net = 0;
        if (!rd(g_smptr + (uintptr_t)i * 4, sm) || !sm) continue;
        if (!rd(sm + 0x228, net) || !net) continue;
        out.push_back(i);
    }
    return out;
}

void build() {
    auto t0 = std::chrono::steady_clock::now();
    g_nodes.clear(); g_links.clear(); g_grid.clear();
    g_stats.links = g_stats.cross = 0;
    std::unordered_map<int64_t, int> gid;                      // (smid << 16 | узел) -> номер в склейке
    std::vector<std::vector<int>> local_links;
    for (int smid : g_meshes) {
        uint32_t sm = 0, net = 0, arr = 0; int cnt = 0;
        if (!rd(g_smptr + (uintptr_t)smid * 4, sm) || !sm || !rd(sm + 0x228, net) || !net) continue;
        if (!rd(net, arr) || !arr || !rd(net + 4, cnt) || cnt <= 0 || cnt > 0xFFFF) continue;
        for (int i = 0; i < cnt; ++i) {
            uint8_t rec[0x28];
            if (!plat::safe_read(arr + (uintptr_t)i * 0x28, rec, 0x28)) continue;
            float loc[3]; memcpy(loc, rec, 12);
            loc[1] -= NODE_DY;
            float w[3] = {};
            g_l2w((void*)(uintptr_t)sm, nullptr, loc, w);
            Node n{ w[0], w[1], w[2], smid, (uint16_t)i, rec[0x21], 0, 0 };
            int id = (int)g_nodes.size();
            gid[((int64_t)smid << 16) | i] = id;
            g_nodes.push_back(n);
            // соседи — запомним номера внутри части
            uint32_t nb = *(uint32_t*)(rec + 0x0C);
            int8_t nc = (int8_t)rec[0x20];
            std::vector<int> ll;
            for (int k = 0; k < nc && nb; ++k) {
                uint16_t j = 0;
                if (rd(nb + (uintptr_t)k * 2, j)) ll.push_back(((smid & 0x7FFF) << 16) | j);
            }
            local_links.push_back(std::move(ll));
            g_grid[cell_key(n.x, n.z)].push_back(id);
        }
    }
    // связи: свои (по спискам соседей) + с узлами соседних частей рядом
    std::vector<std::vector<int>> adj(g_nodes.size());
    for (size_t i = 0; i < g_nodes.size(); ++i) {
        for (int key : local_links[i]) {
            auto it = gid.find(((int64_t)(key >> 16) << 16) | (key & 0xFFFF));
            if (it != gid.end()) { adj[i].push_back(it->second); ++g_stats.links; }
        }
    }
    for (size_t i = 0; i < g_nodes.size(); ++i) {
        const Node& a = g_nodes[i];
        if (a.flags & 0x20) continue;
        int64_t cx = (int64_t)std::floor(a.x / CELL), cz = (int64_t)std::floor(a.z / CELL);
        for (int64_t dx = -1; dx <= 1; ++dx) for (int64_t dz = -1; dz <= 1; ++dz) {
            auto it = g_grid.find(((cx + dx) << 32) ^ ((cz + dz) & 0xFFFFFFFF));
            if (it == g_grid.end()) continue;
            for (int j : it->second) {
                if (j <= (int)i) continue;
                const Node& b = g_nodes[j];
                if (b.sm == a.sm || (b.flags & 0x20)) continue;
                float hx = b.x - a.x, hz = b.z - a.z;
                if (hx * hx + hz * hz > LINK_DIST * LINK_DIST || std::fabs(b.y - a.y) > LINK_DY) continue;
                float p0[3] = { a.x, a.y + 60, a.z }, p1[3] = { b.x, b.y + 60, b.z };
                if (!ragdoll::line_clear(p0, p1, -1)) continue;
                adj[i].push_back(j); adj[j].push_back((int)i);
                ++g_stats.cross;
            }
        }
    }
    for (size_t i = 0; i < g_nodes.size(); ++i) {
        g_nodes[i].first = (int)g_links.size();
        g_nodes[i].count = (int)adj[i].size();
        g_links.insert(g_links.end(), adj[i].begin(), adj[i].end());
    }
    g_stats.build_ms = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
    ++g_stats.builds;
    logf("nav: склейка — частей %d, узлов %d, связей %d (через границы частей %d), %.0f мс",
        (int)g_meshes.size(), (int)g_nodes.size(), (int)g_links.size(), g_stats.cross, g_stats.build_ms);
}

// собрать заново, если набор загруженных частей сменился
bool ensure() {
    if (!resolve()) return false;
    std::vector<int> now = loaded_meshes();
    if (now != g_meshes || g_nodes.empty()) { g_meshes = now; build(); }
    return !g_nodes.empty();
}

// ближайший проходимый узел к точке (видно от точки — без стены)
int nearest(float x, float y, float z) {
    int64_t cx = (int64_t)std::floor(x / CELL), cz = (int64_t)std::floor(z / CELL);
    std::vector<std::pair<float, int>> cand;
    int R = (int)std::ceil(NEAR_DIST / CELL);
    for (int64_t dx = -R; dx <= R; ++dx) for (int64_t dz = -R; dz <= R; ++dz) {
        auto it = g_grid.find(((cx + dx) << 32) ^ ((cz + dz) & 0xFFFFFFFF));
        if (it == g_grid.end()) continue;
        for (int j : it->second) {
            const Node& n = g_nodes[j];
            if (n.flags & 0x20) continue;
            float d2 = (n.x - x) * (n.x - x) + (n.z - z) * (n.z - z);
            float dy = std::fabs(n.y - y);
            if (d2 > NEAR_DIST * NEAR_DIST || dy > 250) continue;
            cand.push_back({ d2 + dy * dy * 4, j });
        }
    }
    std::sort(cand.begin(), cand.end());
    for (size_t k = 0; k < cand.size() && k < 10; ++k) {
        const Node& n = g_nodes[cand[k].second];
        float a[3] = { x, y + 60, z }, b[3] = { n.x, n.y + 60, n.z };
        if (ragdoll::line_clear(a, b, -1)) return cand[k].second;
    }
    return cand.empty() ? -1 : cand[0].second;
}

// A* от узла к узлу; путь — номера узлов
bool astar(int s, int t, std::vector<int>& out) {
    if (s < 0 || t < 0) return false;
    size_t N = g_nodes.size();
    std::vector<float> g(N, 1e30f);
    std::vector<int> from(N, -1);
    std::vector<char> closed(N, 0);
    typedef std::pair<float, int> Q;
    std::priority_queue<Q, std::vector<Q>, std::greater<Q>> open;
    auto h = [&](int i) { const Node& a = g_nodes[i]; const Node& b = g_nodes[t];
        return std::sqrt((a.x - b.x) * (a.x - b.x) + (a.y - b.y) * (a.y - b.y) + (a.z - b.z) * (a.z - b.z)); };
    g[s] = 0; open.push({ h(s), s });
    int expand = 0;
    while (!open.empty()) {
        int c = open.top().second; open.pop();
        if (closed[c]) continue;
        closed[c] = 1;
        if (c == t) break;
        if (++expand > MAX_EXPAND) return false;
        const Node& a = g_nodes[c];
        for (int k = 0; k < a.count; ++k) {
            int n = g_links[a.first + k];
            if (closed[n] || (g_nodes[n].flags & 0x20)) continue;
            const Node& b = g_nodes[n];
            float ng = g[c] + std::sqrt((a.x - b.x) * (a.x - b.x) + (a.y - b.y) * (a.y - b.y) + (a.z - b.z) * (a.z - b.z));
            if (ng < g[n]) { g[n] = ng; from[n] = c; open.push({ ng + h(n), n }); }
        }
    }
    if (!closed[t]) return false;
    for (int c = t; c >= 0; c = from[c]) out.push_back(c);
    std::reverse(out.begin(), out.end());
    return true;
}

// упростить: выкинуть точки, которые можно срезать (прямая видимость между соседями через одну)
void smooth(std::vector<float>& pts) {
    size_t n = pts.size() / 3;
    if (n < 3) return;
    std::vector<float> out;
    size_t i = 0;
    out.insert(out.end(), pts.begin(), pts.begin() + 3);
    while (i < n - 1) {
        size_t j = std::min(n - 1, i + 6);                   // как далеко можно срезать (не больше 6 точек)
        for (; j > i + 1; --j) {
            float a[3] = { pts[i * 3], pts[i * 3 + 1] + 60, pts[i * 3 + 2] };
            float b[3] = { pts[j * 3], pts[j * 3 + 1] + 60, pts[j * 3 + 2] };
            if (std::fabs(a[1] - b[1]) < 120 && ragdoll::line_clear(a, b, -1)) break;
        }
        out.insert(out.end(), pts.begin() + j * 3, pts.begin() + j * 3 + 3);
        i = j;
    }
    pts.swap(out);
}

int l_path(lua_State* L) {
    float a[3] = { (float)luaL_checknumber(L, 1), (float)luaL_checknumber(L, 2), (float)luaL_checknumber(L, 3) };
    float b[3] = { (float)luaL_checknumber(L, 4), (float)luaL_checknumber(L, 5), (float)luaL_checknumber(L, 6) };
    ++g_stats.paths;
    if (!ensure()) { ++g_stats.failed; lua_pushnil(L); lua_pushstring(L, "сетки нет"); return 2; }
    int s = nearest(a[0], a[1], a[2]), t = nearest(b[0], b[1], b[2]);
    if (s < 0 || t < 0) { ++g_stats.failed; lua_pushnil(L); lua_pushstring(L, s < 0 ? "рядом с NPC нет узлов" : "рядом с целью нет узлов"); return 2; }
    std::vector<int> route;
    if (!astar(s, t, route)) { ++g_stats.failed; lua_pushnil(L); lua_pushstring(L, "пути по сетке нет"); return 2; }
    std::vector<float> pts;
    for (int i : route) { pts.push_back(g_nodes[i].x); pts.push_back(g_nodes[i].y); pts.push_back(g_nodes[i].z); }
    pts.push_back(b[0]); pts.push_back(b[1]); pts.push_back(b[2]);   // последняя — сама цель
    smooth(pts);
    lua_createtable(L, (int)pts.size(), 0);
    for (size_t i = 0; i < pts.size(); ++i) { lua_pushnumber(L, pts[i]); lua_rawseti(L, -2, (int)i + 1); }
    return 1;
}
int l_nearest(lua_State* L) {
    float x = (float)luaL_checknumber(L, 1), y = (float)luaL_checknumber(L, 2), z = (float)luaL_checknumber(L, 3);
    if (!ensure()) return 0;
    int n = nearest(x, y, z);
    if (n < 0) return 0;
    lua_pushnumber(L, g_nodes[n].x); lua_pushnumber(L, g_nodes[n].y); lua_pushnumber(L, g_nodes[n].z);
    lua_pushinteger(L, g_nodes[n].sm);
    return 4;
}
int l_stats(lua_State* L) {
    lua_newtable(L);
    lua_pushinteger(L, (lua_Integer)g_meshes.size()); lua_setfield(L, -2, "meshes");
    lua_pushinteger(L, (lua_Integer)g_nodes.size()); lua_setfield(L, -2, "nodes");
    lua_pushinteger(L, (lua_Integer)g_links.size()); lua_setfield(L, -2, "links");
    lua_pushinteger(L, g_stats.cross); lua_setfield(L, -2, "cross");
    lua_pushnumber(L, g_stats.build_ms); lua_setfield(L, -2, "build_ms");
    lua_pushinteger(L, g_stats.builds); lua_setfield(L, -2, "builds");
    lua_pushinteger(L, g_stats.paths); lua_setfield(L, -2, "paths");
    lua_pushinteger(L, g_stats.failed); lua_setfield(L, -2, "failed");
    return 1;
}
int l_rebuild(lua_State* L) {
    if (!resolve()) return 0;
    g_meshes = loaded_meshes();
    build();
    lua_pushinteger(L, (lua_Integer)g_nodes.size());
    return 1;
}

} // namespace

void open_lua(lua_State* L) {
    static const luaL_Reg fns[] = { { "path", l_path }, { "nearest", l_nearest }, { "stats", l_stats }, { "rebuild", l_rebuild },
                                    { nullptr, nullptr } };
    luaL_newlib(L, fns);
    lua_setglobal(L, "nav");
}

} // namespace nav
} // namespace bp
