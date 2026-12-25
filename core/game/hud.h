#pragma once
// Родной HUD игры (Xenus.exe): маска элементов, выключатель всего HUD, перехват сообщений журнала.
struct lua_State;

namespace bp {
namespace hud {

bool install();               // хуки HUD_SetElements и logAddMessage; вызывать после MH_Initialize
void open_lua(lua_State* L);  // глобал hud; в новом состоянии Lua снимает всё, что прятали моды
void dispatch();              // из потока игры: перехваченные сообщения -> событие Lua "hudmessage"
void shutdown();

// Счётчик кадров без gameNewFrame: игра в своём меню (инвентарь, карта, задания, подсказки) не вызывает его
void note_frame(bool game_frame);

} // namespace hud
} // namespace bp
