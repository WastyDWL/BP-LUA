#pragma once
struct lua_State;
namespace bp::plrhook {
void install();                 // game.dll загружена: перехваты t_player (AutomatFrame, UpdateNetTable, GetModelName)
void open_lua(lua_State* L);    // глобальная таблица playerhook: watch(id, on), watched(id), clear()
}
