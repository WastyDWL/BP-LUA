#pragma once
// Поза персонажей: перехват vital.dll!clGetEntityAnimParams — параметры анимации, которые рендер берёт у сущности
// каждый кадр (tMorphParams: слои анимации и углы костей). Lua-глобал pose: посмотреть и подменить.
struct lua_State;

namespace bp {
namespace pose {

void install();
void shutdown();
void open_lua(lua_State* L);

} // namespace pose
} // namespace bp
