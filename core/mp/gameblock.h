#pragma once
struct lua_State;
namespace bp::gameblock {
void open_lua(lua_State* L);    // глобальная таблица gameblock: set(адрес, выключить), blocked(адрес)
}
