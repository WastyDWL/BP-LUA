#pragma once
// Глобальная таблица Lua «net»: тонкая привязка ENet (надёжный UDP) для мультиплеера bp —
// одна и та же у отдельного сервера (bp-server.exe) и у ядра в игре (bp-lua.asi). Логика протокола — на Lua.
struct lua_State;
namespace bp::mpnet {
void open(lua_State* L);      // регистрирует net.*
void shutdown();              // закрыть все хосты (выход из процесса)
}
