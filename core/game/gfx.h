#pragma once
// Графика и ввод для Lua: слой совместимости с LÖVE 11 (love.graphics / mouse / keyboard / timer / window /
// system / filesystem) поверх Direct3D 9 игры, плюс захват ввода (ui.capture) для интерактивных интерфейсов.
//
//   gfx_render.cpp  отрисовка партиями (D3D9, XYZRHW), шрифты (stb_truetype), картинки (stb_image), love.graphics
//   gfx_input.cpp   окно игры: сообщения мыши/клавиатуры -> события Lua, захват ввода (DirectInput + IAT)
//   gfx_love.cpp    остальное API love.*, таблица ui, сборка глобала love
//   gfx_hooks.cpp   хук IDirect3DDevice9::Present / Reset в игре
#include <cstdint>
#include <string>
#include <vector>

struct lua_State;
struct IDirect3DDevice9;
struct IDirect3DTexture9;
struct HWND__;

namespace bp {
namespace gfx {

// Создаёт глобалы love и ui в новом состоянии Lua (Providers::open_libs)
void open_lua(lua_State* L);

// Кадр интерфейса: вызывается в потоке рендера перед Present (BeginScene/EndScene делает сама).
// Шлёт Lua событие "draw" и рисует курсор захвата.
void render_overlay(IDirect3DDevice9* dev);
// Слой модов «под HUD игры» (событие Lua "draw_under", love.draw_under): из цикла рисования HUD (verender2) до
// первого объекта кадра; если HUD в кадре не рисовался — в render_overlay перед "draw"
void render_under_hud();
void install_safe_fullscreen(bool enabled);
void set_device_available(bool ready, IDirect3DDevice9* dev);
void before_reset(IDirect3DDevice9* dev);     // перед IDirect3DDevice9::Reset

// Ввод: окно, из которого берём сообщения (подклассинг), и разбор очереди в события Lua.
void input_attach(HWND__* hwnd);
void input_set_borderless(bool enabled);
void input_refresh_borderless();
void set_background_run(bool on);   // окно без фокуса: игра не останавливается (мультиплеер)
bool background_run();
void input_detach();
HWND__* input_window();                        // подключённое окно или nullptr
void dispatch_input();                         // из потока игры, перед событием "frame"
void input_poll_game();                        // ставит хуки DirectInput/IAT, когда игра их создала

// Хуки игры (Present/Reset). false — не удалось, интерфейсы будут недоступны.
bool install_game_hooks();
void set_present_tick(void (*fn)());
// Снимок экрана игры (вместе с интерфейсами модов) в BMP: файл пишется в ближайшем Present
void request_screenshot(const char* path);
// Адрес метода IDirect3DDevice9 по номеру в таблице (после установки хуков; nullptr — нет)
void* d3d_method(int index);          // вызывается в каждом Present до отрисовки интерфейса
void shutdown();

// --- внутреннее, общее для файлов gfx_*.cpp
int   screen_width();
int   screen_height();
bool  in_draw();
bool  captured();
void  set_capture(bool on);
void  set_capture_mode(bool on, bool mouse_only);   // mouse_only: игра теряет только мышь
bool  cursor_visible();
void  set_cursor_visible(bool on);
void  mouse_position(float& x, float& y);
bool  mouse_down(int button);                  // 1 левая, 2 правая, 3 средняя
bool  key_down_name(const char* key);          // имя клавиши LÖVE: "a", "space", "lshift"...
double time_now();
double frame_delta();
double fps();
void  count_frame();                           // в начале каждого кадра интерфейса
std::string root_dir();                        // папка bp-lua (для love.filesystem и относительных путей)
void  set_root_dir(const std::string& dir);
void  set_game_dir(const std::string& dir);    // папка игры: пути "game:..." и поиск картинок/шрифтов
std::string game_dir();
void  set_search_dirs(const std::vector<std::string>& dirs);   // папки модов для относительных путей
void  draw_cursor();                           // треугольный курсор поверх всего (в render_overlay)

// Захват отрисовки игры в текстуру (слот 0 — миникарта): между begin и end всё, что рисует игра, попадает
// не на экран, а в текстуру размером с экран. Моды берут её как Image (love.graphics._captureImage(слот)).
// Вызывать из потока рендера игры. false — захват не начат (нет устройства или текстуры), рисовать как обычно.
bool  capture_begin(int slot);
void  capture_end(int slot);

// Текстура игры по слоту DX8RENDER (game_tex): love.graphics._gameImage(слот) показывает её без копирования
void  set_game_texture_resolver(IDirect3DTexture9* (*fn)(int slot));
void open_graphics(lua_State* L);             // love.graphics -> на вершине стека таблица
void open_image(lua_State* L);                // love.image -> на вершине стека таблица
// ImageData (love.image) для других частей ядра: пиксели 0xAARRGGBB построчно
bool imagedata_get(lua_State* L, int idx, int& w, int& h, const uint32_t*& px);   // false — не ImageData
void imagedata_push(lua_State* L, int w, int h, std::vector<uint32_t>&& px);
void open_mouse_keyboard(lua_State* L);       // кладёт love.mouse и love.keyboard в таблицу на вершине

} // namespace gfx
} // namespace bp
