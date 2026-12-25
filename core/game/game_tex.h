#pragma once
// Текстуры движка игры для Lua (глобал gametex, обёртка — bp.texture): найти, прочитать, записать, вернуть.
struct lua_State;
struct IDirect3DBaseTexture9;

namespace bp {
namespace gametex {

void open_lua(lua_State* L);   // глобал gametex; в новом состоянии Lua возвращает изменённые модами текстуры
void restore_all();
// Из хука SetTexture: текстура, которую рисовать вместо t (замена мода) — или сама t
IDirect3DBaseTexture9* substitute(IDirect3DBaseTexture9* t);
// Из Present: перепривязать замены, если движок выгрузил/подгрузил текстуры
void on_present();

} // namespace gametex
} // namespace bp
