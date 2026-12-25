#pragma once
// Рагдолл: физика тела убитого персонажа (Verlet: точки-суставы, связи, земля) и подмена матриц костей
// при отрисовке (перехват палитры DX8RENDER в pose.cpp). Lua: pose.ragdoll(id, …), см. ragdoll.cpp.
#include <cstdint>
struct lua_State;

namespace bp {
namespace ragdoll {

// Из перехвата палитры (pose.cpp), на потоке отрисовки: inst — объект анимации рисуемой сущности,
// mats — массив её матриц скиннинга (по 12 float на узел), seq — номер отрисовки (первая палитра — шаг физики).
void on_palette(int entity, uintptr_t inst, float* mats, unsigned seq);
bool active(int entity);
// Попадание по персонажу (перехват game.dll!t_player::shot, поток игры): последнее на каждую жертву.
// part — часть тела по здоровью (+0x10104): 0..3 конечности, 4..5 голова / торс; a/b — векторы 3-го и 4-го
// аргументов (точка и направление выстрела — проверяется), power — 5-й аргумент; raw — остальные.
struct Shot { int victim; int part; float a[3], b[3]; float power; int arg1, arg2, arg6, arg8; double time; };
void on_shot(const Shot& s);
// Смертельное попадание (после оригинального shot состояние +0x938 == 10): рагдолл заводится сразу, до первого
// кадра анимации смерти; weapon — тип оружия (+0xB01) для силы удара.
void on_death(int victim, int weapon);
// Пуля вылетела (перехват t_weapon::DoCreateBullet, поток игры): origin, dir — мир. Игра проверяет попадание
// по позе анимации смерти, а не по рагдоллу, — проверяем сами: луч против капсул лежащих тел, стены — трассой.
void on_bullet(const float* origin, const float* dir);
// Луч «на что смотрит Сол» (перехват game.dll!bmTraceRayInObjSpace, его зовёт t_player::SetInfocusPID — рамка цели,
// «Обыскать»): игра проверяет тела по позе анимации смерти. orig — её ответ; возвращает исправленный: лежащее тело —
// только если луч попал в его капсулы (всю модель), иначе ответ игры.
int focus_pick(int ignore, const float* origin, const float* dir, float length, int orig);
void register_lua(lua_State* L);                  // функции в таблицу на вершине стека (pose)
// Кости живых персонажей — из каждой отрисовки (поток отрисовки): мир, по узлам модели.
void on_skel(int entity, uintptr_t inst, const float* mats, unsigned seq);
// «Магнетизм» пули: луч проходит рядом с костями живого персонажа (допуск растёт с дистанцией, assist_deg,
// не больше max_cm) — новое направление к ближайшей кости и номер цели; иначе -1. Стены — трассой.
int bullet_assist(const float* origin, float* dir, int ignore, float assist_deg, float max_cm);
extern float g_gun_assist, g_gun_assist_max;       // pose.gun_assist(градусы, см); 0 — выкл
void reset();                                     // новое состояние Lua / загрузка — все тела прочь
// Для боя (combat.cpp): чиста ли линия между точками (мир, трасса как у pose.los; ignore — номер сущности);
// near_ray — живые персонажи (по костям последних отрисовок), чья грудь ближе r к лучу o + t*d (t > 0):
// out[i] = { номер, расстояние до луча }, возврат — сколько (не больше max)
bool line_clear(const float* a, const float* b, short ignore);
struct NearHit { int id; float dist; };
int near_ray(const float* o, const float* d, float r, NearHit* out, int max);
// Точки тела живого персонажа по костям последней отрисовки (не старше 0.5 с): голова, грудь, живот, руки (плечо),
// ноги (середина бедра и голени). false — не рисовался (тогда — по точке юнита и смещениям)
struct BodyPoints { float head[3], chest[3], belly[3], larm[3], rarm[3], lleg[3], rleg[3]; };
bool body_points(int id, BodyPoints& bp);

} // namespace ragdoll
} // namespace bp
