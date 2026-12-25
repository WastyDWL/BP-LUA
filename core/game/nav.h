#pragma once
// Общая навигационная сетка: сетки всех загруженных частей уровня, склеенные в одну, и поиск пути через любые части
// (у движка поиск — только внутри одной части: NPC упираются в границу). Lua-глобал nav. См. nav.cpp.
struct lua_State;

namespace bp {
namespace nav {

void open_lua(lua_State* L);

} // namespace nav
} // namespace bp
