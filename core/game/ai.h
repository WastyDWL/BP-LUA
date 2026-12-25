#pragma once
// ИИ юнитов: перехват t_mhitman::AutomatSetState (одна на t_mhitman и t_npc) — «замок» состояния, чтобы движок не
// перебивал решение мода (бег в укрытие, удержание позиции). Lua-глобал ai.
struct lua_State;

namespace bp {
namespace ai {

void install();
void open_lua(lua_State* L);

} // namespace ai
} // namespace bp
