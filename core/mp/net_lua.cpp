// net.* — ENet для Lua (см. net_lua.h).
//
//   local h = net.server(порт, игроков)      -- хост сервера (слушает порт)
//   local h = net.client()                   -- хост клиента
//   local peer = h:connect("1.2.3.4", порт)  -- номер пира (подключение — событие "connect")
//   for _, ev in ipairs(h:service(0)) do     -- события: { type = "connect"|"receive"|"disconnect", peer, channel, data }
//   h:send(peer, канал, строка, надёжно)     -- канал 0 — надёжный порядок, 1 — частая синхронизация
//   h:broadcast(канал, строка, надёжно)
//   h:disconnect(peer[, сразу])  h:address(peer) -> "ip:порт"  h:ping(peer) -> мс  h:stats(peer) -> {rtt, rtt_var, loss, sent, lost}  h:flush()  h:close()
//   net.client("ключ") — именованный хост: переживает пересоздание Lua (загрузка, новая игра, перезагрузка скриптов),
//   повторный вызов с тем же ключом возвращает тот же хост с теми же пирами; h:stash(строка) / h:unstash() —
//   строка состояния, которая тоже переживает пересоздание Lua.
//   h:threaded(true) — обслуживать ENet в своём потоке раз в 1 мс (M5): подтверждения и отправка сразу, а не раз в
//   кадр игры (пинг не зависит от FPS, нет ложных потерь); h:service() тогда отдаёт накопленное потоком. У каждого
//   события ev.t — время приёма, мс (часы net.now()). Все вызовы хоста — под одной блокировкой.
//   net.now() -> мс (QueryPerformanceCounter) — те же часы, что ev.t.
// Пиры нумеруются с 1 (номер хранится в ENetPeer::data), номер освобождается после "disconnect".
#include "net_lua.h"

#include <enet/enet.h>
#include "lua.h"
#include "lauxlib.h"

#include <atomic>
#include <cstdio>
#include <cstring>
#include <deque>
#include <map>
#include <mutex>
#include <string>
#include <thread>
#include <vector>
#include <windows.h>

namespace bp::mpnet {
namespace {

constexpr int kChannels = 3;      // 0 — надёжный, 1 — синхронизация, 2 — файлы ресурсов (M4)
const char* kMeta = "bp.net.host";

struct QEv {                     // событие ENet, принятое потоком (h:threaded) или прямо в h:service
    int type = 0;                // ENetEventType
    int peer = 0, channel = 0;
    uint32_t data = 0;
    std::string bytes;
    double t = 0;                // мс, net.now()
};

struct Host {
    ENetHost* h = nullptr;
    std::map<int, ENetPeer*> peers;
    int next_id = 1;
    bool keyed = false;          // именованный: сборщик мусора Lua его не закрывает
    std::string stash;
    std::mutex mu;               // ENet хоста — из Lua и из потока
    std::thread pump;
    std::atomic<bool> pumping{ false };
    std::deque<QEv> q;           // принятое потоком, ждёт h:service
};

double now_ms() {
    static LARGE_INTEGER f = {};
    if (!f.QuadPart) QueryPerformanceFrequency(&f);
    LARGE_INTEGER c;
    QueryPerformanceCounter(&c);
    return (double)c.QuadPart * 1000.0 / (double)f.QuadPart;
}

std::vector<Host*> g_hosts;
std::map<std::string, Host*> g_keyed;
bool g_inited = false;

bool ensure_init() {
    if (!g_inited) g_inited = enet_initialize() == 0;
    return g_inited;
}

Host* check(lua_State* L) {
    Host* h = *(Host**)luaL_checkudata(L, 1, kMeta);
    if (!h || !h->h) luaL_error(L, "net: хост закрыт");
    return h;
}

int id_of(Host* h, ENetPeer* p) {
    int id = (int)(intptr_t)p->data;
    if (id == 0) {
        id = h->next_id++;
        p->data = (void*)(intptr_t)id;
        h->peers[id] = p;
    }
    return id;
}

// событие ENet -> QEv (под блокировкой хоста)
bool convert(Host* h, ENetEvent& ev, QEv& out) {
    out = QEv();
    out.t = now_ms();
    out.type = ev.type;
    out.peer = ev.peer ? id_of(h, ev.peer) : 0;
    switch (ev.type) {
    case ENET_EVENT_TYPE_CONNECT: out.data = ev.data; return true;
    case ENET_EVENT_TYPE_RECEIVE:
        out.channel = ev.channelID;
        out.bytes.assign((const char*)ev.packet->data, ev.packet->dataLength);
        enet_packet_destroy(ev.packet);
        return true;
    case ENET_EVENT_TYPE_DISCONNECT:
        out.data = ev.data;
        h->peers.erase(out.peer);
        ev.peer->data = nullptr;
        return true;
    default: return false;
    }
}

void pump_loop(Host* h) {
    while (h->pumping) {
        {
            std::lock_guard<std::mutex> lk(h->mu);
            ENetEvent ev;
            QEv e;
            while (h->h && enet_host_service(h->h, &ev, 0) > 0)
                if (convert(h, ev, e)) {
                    h->q.push_back(std::move(e));
                    if (h->q.size() > 65536) h->q.pop_front();   // Lua долго не забирает (загрузка) — не расти
                }
        }
        Sleep(1);
    }
}

void stop_pump(Host* h) {
    if (!h->pumping.exchange(false)) return;
    if (h->pump.joinable()) h->pump.join();
    timeEndPeriod(1);
}

ENetPeer* peer_arg(lua_State* L, Host* h, int idx) {
    int id = (int)luaL_checkinteger(L, idx);
    auto it = h->peers.find(id);
    return it == h->peers.end() ? nullptr : it->second;
}

void push_existing(lua_State* L, Host* h) {
    *(Host**)lua_newuserdatauv(L, sizeof(Host*), 0) = h;
    luaL_setmetatable(L, kMeta);
}
int push_host(lua_State* L, ENetHost* eh, const char* key = nullptr) {
    if (!eh) { lua_pushnil(L); lua_pushstring(L, "enet_host_create не удался (порт занят?)"); return 2; }
    Host* h = new Host();
    h->h = eh;
    g_hosts.push_back(h);
    if (key) { h->keyed = true; g_keyed[key] = h; }
    push_existing(L, h);
    return 1;
}

int l_server(lua_State* L) {
    if (!ensure_init()) return luaL_error(L, "net: enet_initialize не удался");
    ENetAddress a;
    a.host = ENET_HOST_ANY;
    a.port = (enet_uint16)luaL_checkinteger(L, 1);
    size_t max = (size_t)luaL_optinteger(L, 2, 32);
    return push_host(L, enet_host_create(&a, max, kChannels, 0, 0));
}

int l_client(lua_State* L) {
    if (!ensure_init()) return luaL_error(L, "net: enet_initialize не удался");
    const char* key = luaL_optstring(L, 1, nullptr);
    if (key) {
        auto it = g_keyed.find(key);
        if (it != g_keyed.end() && it->second->h) { push_existing(L, it->second); return 1; }
    }
    return push_host(L, enet_host_create(nullptr, 1, kChannels, 0, 0), key);
}
int h_stash(lua_State* L) {
    Host* h = check(L);
    std::lock_guard<std::mutex> lk(h->mu);
    size_t n = 0;
    const char* s = luaL_optlstring(L, 2, "", &n);
    h->stash.assign(s, n);
    return 0;
}
int h_unstash(lua_State* L) {
    Host* h = check(L);
    std::lock_guard<std::mutex> lk(h->mu);
    lua_pushlstring(L, h->stash.data(), h->stash.size());
    return 1;
}

int h_connect(lua_State* L) {
    Host* h = check(L);
    std::lock_guard<std::mutex> lk(h->mu);
    ENetAddress a;
    if (enet_address_set_host(&a, luaL_checkstring(L, 2)) != 0) { lua_pushnil(L); lua_pushstring(L, "адрес не найден"); return 2; }
    a.port = (enet_uint16)luaL_checkinteger(L, 3);
    ENetPeer* p = enet_host_connect(h->h, &a, kChannels, (enet_uint32)luaL_optinteger(L, 4, 0));
    if (!p) { lua_pushnil(L); lua_pushstring(L, "нет свободного пира"); return 2; }
    p->data = nullptr;
    lua_pushinteger(L, id_of(h, p));
    return 1;
}

int h_service(lua_State* L) {
    Host* h = check(L);
    enet_uint32 timeout = (enet_uint32)luaL_optinteger(L, 2, 0);
    std::vector<QEv> got;
    {
        std::lock_guard<std::mutex> lk(h->mu);
        if (h->pumping) {
            got.assign(std::make_move_iterator(h->q.begin()), std::make_move_iterator(h->q.end()));
            h->q.clear();
        } else {
            ENetEvent ev;
            QEv e;
            // забрать всё, что пришло (первый вызов может ждать timeout мс, следующие — нет)
            while (enet_host_service(h->h, &ev, timeout) > 0) {
                timeout = 0;
                if (convert(h, ev, e)) got.push_back(std::move(e));
                if (got.size() >= 4096) break;
            }
        }
    }
    lua_createtable(L, (int)got.size(), 0);
    int n = 0;
    for (QEv& e : got) {
        lua_createtable(L, 0, 5);
        lua_pushinteger(L, e.peer); lua_setfield(L, -2, "peer");
        lua_pushnumber(L, e.t); lua_setfield(L, -2, "t");
        if (e.type == ENET_EVENT_TYPE_CONNECT) {
            lua_pushstring(L, "connect"); lua_setfield(L, -2, "type");
            lua_pushinteger(L, e.data); lua_setfield(L, -2, "data");
        } else if (e.type == ENET_EVENT_TYPE_RECEIVE) {
            lua_pushstring(L, "receive"); lua_setfield(L, -2, "type");
            lua_pushinteger(L, e.channel); lua_setfield(L, -2, "channel");
            lua_pushlstring(L, e.bytes.data(), e.bytes.size()); lua_setfield(L, -2, "data");
        } else {
            lua_pushstring(L, "disconnect"); lua_setfield(L, -2, "type");
            lua_pushinteger(L, e.data); lua_setfield(L, -2, "data");
        }
        lua_rawseti(L, -2, ++n);
    }
    return 1;
}

// h:threaded(вкл) — свой поток обслуживания ENet (см. начало файла)
int h_threaded(lua_State* L) {
    Host* h = check(L);
    bool on = lua_isnoneornil(L, 2) || lua_toboolean(L, 2);
    if (on && !h->pumping) {
        timeBeginPeriod(1);
        h->pumping = true;
        h->pump = std::thread(pump_loop, h);
    } else if (!on) {
        stop_pump(h);
    }
    lua_pushboolean(L, h->pumping ? 1 : 0);
    return 1;
}

int l_now(lua_State* L) { lua_pushnumber(L, now_ms()); return 1; }

ENetPacket* make_packet(lua_State* L, int data_idx, int rel_idx) {
    size_t len = 0;
    const char* d = luaL_checklstring(L, data_idx, &len);
    bool reliable = lua_isnoneornil(L, rel_idx) ? true : lua_toboolean(L, rel_idx) != 0;
    return enet_packet_create(d, len, reliable ? ENET_PACKET_FLAG_RELIABLE : 0);
}

int h_send(lua_State* L) {
    Host* h = check(L);
    std::lock_guard<std::mutex> lk(h->mu);
    ENetPeer* p = peer_arg(L, h, 2);
    if (!p) { lua_pushboolean(L, 0); return 1; }
    int ch = (int)luaL_checkinteger(L, 3);
    ENetPacket* pk = make_packet(L, 4, 5);
    if (enet_peer_send(p, (enet_uint8)ch, pk) != 0) { enet_packet_destroy(pk); lua_pushboolean(L, 0); return 1; }
    if (h->pumping) enet_host_flush(h->h);
    lua_pushboolean(L, 1);
    return 1;
}

int h_broadcast(lua_State* L) {
    Host* h = check(L);
    std::lock_guard<std::mutex> lk(h->mu);
    int ch = (int)luaL_checkinteger(L, 2);
    enet_host_broadcast(h->h, (enet_uint8)ch, make_packet(L, 3, 4));
    if (h->pumping) enet_host_flush(h->h);
    return 0;
}

int h_disconnect(lua_State* L) {
    Host* h = check(L);
    std::lock_guard<std::mutex> lk(h->mu);
    ENetPeer* p = peer_arg(L, h, 2);
    if (!p) return 0;
    if (lua_toboolean(L, 3)) {
        int id = (int)(intptr_t)p->data;
        enet_peer_disconnect_now(p, (enet_uint32)luaL_optinteger(L, 4, 0));
        h->peers.erase(id);
        p->data = nullptr;
    } else {
        enet_peer_disconnect_later(p, (enet_uint32)luaL_optinteger(L, 4, 0));
    }
    return 0;
}

int h_address(lua_State* L) {
    Host* h = check(L);
    std::lock_guard<std::mutex> lk(h->mu);
    ENetPeer* p = peer_arg(L, h, 2);
    if (!p) return 0;
    char ip[64] = {};
    enet_address_get_host_ip(&p->address, ip, sizeof(ip));
    lua_pushfstring(L, "%s:%d", ip, (int)p->address.port);
    return 1;
}

int h_ping(lua_State* L) {
    Host* h = check(L);
    std::lock_guard<std::mutex> lk(h->mu);
    ENetPeer* p = peer_arg(L, h, 2);
    if (!p) return 0;
    lua_pushinteger(L, p->roundTripTime);
    return 1;
}

// h:stats(peer) -> { rtt, rtt_var, loss (% надёжных пакетов без подтверждения, оценка ENet), sent, lost } — net-stats
int h_stats(lua_State* L) {
    Host* h = check(L);
    std::lock_guard<std::mutex> lk(h->mu);
    ENetPeer* p = peer_arg(L, h, 2);
    if (!p) return 0;
    lua_createtable(L, 0, 5);
    lua_pushinteger(L, p->roundTripTime); lua_setfield(L, -2, "rtt");
    lua_pushinteger(L, p->roundTripTimeVariance); lua_setfield(L, -2, "rtt_var");
    lua_pushnumber(L, p->packetLoss * 100.0 / ENET_PEER_PACKET_LOSS_SCALE); lua_setfield(L, -2, "loss");
    lua_pushinteger(L, p->packetsSent); lua_setfield(L, -2, "sent");
    lua_pushinteger(L, p->packetsLost); lua_setfield(L, -2, "lost");
    return 1;
}

int h_flush(lua_State* L) {
    Host* h = check(L);
    std::lock_guard<std::mutex> lk(h->mu);
    enet_host_flush(h->h);
    return 0;
}
// h:timeout(peer, мин_мс, макс_мс): когда считать пира пропавшим (по умолчанию у ENet 5..30 с — свёрнутая игра,
// которая не обслуживает сеть, вылетала бы). 0 — оставить значение ENet.
int h_timeout(lua_State* L) {
    Host* h = check(L);
    std::lock_guard<std::mutex> lk(h->mu);
    ENetPeer* p = peer_arg(L, h, 2);
    if (!p) return 0;
    enet_peer_timeout(p, 0, (enet_uint32)luaL_optinteger(L, 3, 0), (enet_uint32)luaL_optinteger(L, 4, 0));
    return 0;
}

void close_host(Host* h) {
    if (!h || !h->h) return;
    stop_pump(h);
    std::lock_guard<std::mutex> lk(h->mu);
    for (auto& kv : h->peers) enet_peer_disconnect_now(kv.second, 0);
    enet_host_flush(h->h);
    enet_host_destroy(h->h);
    h->h = nullptr;
    h->peers.clear();
}

int h_close(lua_State* L) {
    Host* h = *(Host**)luaL_checkudata(L, 1, kMeta);
    close_host(h);
    if (h) for (auto it = g_keyed.begin(); it != g_keyed.end(); ++it) if (it->second == h) { g_keyed.erase(it); break; }
    return 0;
}

int h_gc(lua_State* L) {
    Host** ph = (Host**)luaL_checkudata(L, 1, kMeta);
    if (*ph && (*ph)->keyed && (*ph)->h) { *ph = nullptr; return 0; }   // именованный — живёт дальше
    if (*ph) {
        close_host(*ph);
        for (auto it = g_hosts.begin(); it != g_hosts.end(); ++it) if (*it == *ph) { g_hosts.erase(it); break; }
        delete *ph;
        *ph = nullptr;
    }
    return 0;
}

} // namespace

void open(lua_State* L) {
    if (luaL_newmetatable(L, kMeta)) {
        static const luaL_Reg m[] = {
            { "connect", h_connect }, { "service", h_service }, { "send", h_send }, { "broadcast", h_broadcast },
            { "disconnect", h_disconnect }, { "address", h_address }, { "ping", h_ping }, { "stats", h_stats }, { "flush", h_flush }, { "timeout", h_timeout },
            { "close", h_close }, { "threaded", h_threaded }, { "stash", h_stash }, { "unstash", h_unstash }, { "__gc", h_gc }, { nullptr, nullptr } };
        luaL_setfuncs(L, m, 0);
        lua_pushvalue(L, -1);
        lua_setfield(L, -2, "__index");
    }
    lua_pop(L, 1);
    static const luaL_Reg f[] = { { "server", l_server }, { "client", l_client }, { "now", l_now }, { nullptr, nullptr } };
    lua_newtable(L);
    luaL_setfuncs(L, f, 0);
    lua_setglobal(L, "net");
}

void shutdown() {
    for (Host* h : g_hosts) close_host(h);
    if (g_inited) { enet_deinitialize(); g_inited = false; }
}

} // namespace bp::mpnet
