#pragma once
// Стрельба NPC: своя логика вместо t_mhitman::FireFrame (у t_npc та же), исполнение — родное (оружие, пуля,
// анимации). Lua-глобал combat. См. combat.cpp и docs/reverse-notes.md «Бой бойцов».
struct lua_State;

namespace bp {
namespace combat {

void install();
void open_lua(lua_State* L);
// Пуля вылетела (ядро: перехват t_weapon::DoCreateBullet — игрок; свой перехват t_virtualweapon — NPC):
// подавление тем, рядом с кем она прошла. shooter — номер стрелка (−1 — неизвестен)
void on_bullet(const float* origin, const float* dir, int shooter);

} // namespace combat
} // namespace bp
