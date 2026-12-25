// Опрос серверов bp из игры (меню мультиплеера, bp.fe.browser): протокол ASE как у MTA:SA и bp-server
// (server/src/core/ase.cpp): запрос 's' на порт игры + 123, ответ "EYE1" + строки (байт длина+1, байты).
//   aseq.query(ip, порт_игры)            — спросить один сервер
//   aseq.broadcast(порт_игры, сколько)   — спросить локальную сеть (255.255.255.255) и этот ПК, порты подряд
//   aseq.poll() -> { {ip, port, name, mode, map, version, password, players, max, ping, list = {{name, team,
//                     ping}, …}}, … } — пришедшие с прошлого вызова; пинг — от своего запроса (точный таймер)
#include "aseq.h"
#include <winsock2.h>
#include <ws2tcpip.h>
#include <map>
#include <string>

#include "lua.h"
#include "lauxlib.h"

namespace bp::aseq {
namespace {

constexpr int QUERY_OFFSET = 123;
SOCKET g_sock = INVALID_SOCKET;
std::map<std::string, double> g_sent;          // "ip:порт" / "*:порт" -> время запроса, мс

double now_ms() {
    static LARGE_INTEGER f = {};
    if (!f.QuadPart) QueryPerformanceFrequency(&f);
    LARGE_INTEGER c;
    QueryPerformanceCounter(&c);
    return (double)c.QuadPart * 1000.0 / (double)f.QuadPart;
}
bool ensure() {
    if (g_sock != INVALID_SOCKET) return true;
    WSADATA w;
    WSAStartup(MAKEWORD(2, 2), &w);
    g_sock = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);
    if (g_sock == INVALID_SOCKET) return false;
    u_long nb = 1;
    ioctlsocket(g_sock, FIONBIO, &nb);
    BOOL yes = TRUE;
    setsockopt(g_sock, SOL_SOCKET, SO_BROADCAST, (const char*)&yes, sizeof yes);
    return true;
}
void send_to(const char* ip, int game_port, const std::string& key) {
    sockaddr_in a = {};
    a.sin_family = AF_INET;
    a.sin_port = htons((u_short)(game_port + QUERY_OFFSET));
    if (inet_pton(AF_INET, ip, &a.sin_addr) != 1) return;
    g_sent[key] = now_ms();
    sendto(g_sock, "s", 1, 0, (sockaddr*)&a, sizeof a);
}

int l_query(lua_State* L) {
    const char* ip = luaL_checkstring(L, 1);
    int port = (int)luaL_checkinteger(L, 2);
    if (port <= 0 || port > 65535 - QUERY_OFFSET) return luaL_error(L, "aseq.query: порт");
    if (!ensure()) return luaL_error(L, "aseq: сокет не создан");
    send_to(ip, port, std::string(ip) + ":" + std::to_string(port));
    return 0;
}
int l_broadcast(lua_State* L) {
    int port = (int)luaL_optinteger(L, 1, 22010), n = (int)luaL_optinteger(L, 2, 10);
    if (!ensure()) return luaL_error(L, "aseq: сокет не создан");
    for (int k = 0; k < n && k < 64; ++k) send_to("127.0.0.1", port + k, "127.0.0.1:" + std::to_string(port + k));
    for (int k = 0; k < n && k < 64; ++k) send_to("255.255.255.255", port + k, "*:" + std::to_string(port + k));
    return 0;
}

bool parse(const char* b, int n, lua_State* L) {
    if (n < 4 || memcmp(b, "EYE1", 4) != 0) return false;
    int i = 4;
    auto str = [&](std::string& out) -> bool {
        if (i >= n) return false;
        int l = (unsigned char)b[i++] - 1;
        if (l < 0 || i + l > n) return false;
        out.assign(b + i, l);
        i += l;
        return true;
    };
    std::string f[9];                              // игра, порт, имя, режим, карта, версия, пароль, игроков, максимум
    for (auto& x : f) if (!str(x)) return false;
    if (f[0] != "bp") return false;
    lua_createtable(L, 0, 12);
    lua_pushinteger(L, atoi(f[1].c_str())); lua_setfield(L, -2, "port");
    lua_pushstring(L, f[2].c_str()); lua_setfield(L, -2, "name");
    lua_pushstring(L, f[3].c_str()); lua_setfield(L, -2, "mode");
    lua_pushstring(L, f[4].c_str()); lua_setfield(L, -2, "map");
    lua_pushstring(L, f[5].c_str()); lua_setfield(L, -2, "version");
    lua_pushboolean(L, f[6] == "1"); lua_setfield(L, -2, "password");
    lua_pushinteger(L, atoi(f[7].c_str())); lua_setfield(L, -2, "players");
    lua_pushinteger(L, atoi(f[8].c_str())); lua_setfield(L, -2, "max");
    // правила: пары до байта 1
    while (i < n && (unsigned char)b[i] != 1) { std::string k, v; if (!str(k) || !str(v)) break; }
    ++i;
    lua_newtable(L);
    int k = 0;
    while (i < n) {
        int flags = (unsigned char)b[i++];
        std::string pf[6];
        for (int bit = 0; bit < 6; ++bit) if (flags & (1 << bit)) if (!str(pf[bit])) { i = n; break; }
        lua_createtable(L, 0, 3);
        lua_pushstring(L, pf[0].c_str()); lua_setfield(L, -2, "name");
        lua_pushstring(L, pf[1].c_str()); lua_setfield(L, -2, "team");
        lua_pushinteger(L, atoi(pf[4].c_str())); lua_setfield(L, -2, "ping");
        lua_rawseti(L, -2, ++k);
    }
    lua_setfield(L, -2, "list");
    return true;
}

int l_poll(lua_State* L) {
    lua_newtable(L);
    if (g_sock == INVALID_SOCKET) return 1;
    char buf[8192];
    int k = 0;
    for (int guard = 0; guard < 256; ++guard) {
        sockaddr_in from = {};
        int fl = sizeof from;
        int n = recvfrom(g_sock, buf, sizeof buf, 0, (sockaddr*)&from, &fl);
        if (n <= 0) break;
        double t = now_ms();
        if (!parse(buf, n, L)) continue;
        char ip[INET_ADDRSTRLEN];
        inet_ntop(AF_INET, &from.sin_addr, ip, sizeof ip);
        lua_pushstring(L, ip); lua_setfield(L, -2, "ip");
        lua_getfield(L, -1, "port");
        int port = (int)lua_tointeger(L, -1);
        lua_pop(L, 1);
        auto it = g_sent.find(std::string(ip) + ":" + std::to_string(port));
        if (it == g_sent.end()) it = g_sent.find("*:" + std::to_string(port));
        lua_pushinteger(L, it == g_sent.end() ? -1 : (lua_Integer)(t - it->second + 0.5));
        lua_setfield(L, -2, "ping");
        lua_rawseti(L, -2, ++k);
    }
    return 1;
}

} // namespace

void open(lua_State* L) {
    static const luaL_Reg f[] = { { "query", l_query }, { "broadcast", l_broadcast }, { "poll", l_poll }, { nullptr, nullptr } };
    lua_newtable(L);
    luaL_setfuncs(L, f, 0);
    lua_setglobal(L, "aseq");
}

} // namespace bp::aseq
