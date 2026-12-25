#pragma once
// Глобальная таблица Lua «aseq»: опрос серверов bp (протокол ASE, как MTA) — см. aseq.cpp.
struct lua_State;
namespace bp::aseq {
void open(lua_State* L);
}
