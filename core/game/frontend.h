#pragma once
// Меню мультиплеера вместо главного меню Xenus — см. frontend.cpp.
struct lua_State;
namespace bp::frontend {
void install();               // перехват кадра главного меню Xenus.exe
void open_lua(lua_State* L);  // глобальная таблица frontend
void reset();                 // перезагрузка скриптов: родное меню снова видно
}
