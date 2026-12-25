#pragma once
// Привязки Lua <-> плагин: log, time, input, mem, module, native, console, events, player, host.
#include <functional>
#include <string>
#include <vector>

struct lua_State;

namespace bp {

class LuaHost;

void bindings_open(lua_State* L, LuaHost* host);        // регистрирует глобальные таблицы и реестр
void bindings_close();                                  // освобождает mem.alloc-буферы

// Окружение мода: пишет в стек новую таблицу (глобалы мода, прозрачно наследует _G)
void bindings_make_mod_env(lua_State* L, const std::string& name, const std::string& dir);
int bindings_checkpoint_commands(lua_State* L);
void bindings_finish_mod_load(lua_State* L, const std::string& name, int commands, bool ok);
void bindings_set_current_mod(const std::string& name); // имя мода, пока он загружается (для events/console)

// pcall с трассировкой стека и записью ошибки в лог. Результаты остаются в стеке.
bool bindings_call(lua_State* L, int nargs, int nres, const char* what, int instruction_budget=0);

// Кладёт аргументы события в стек (вызывается для каждого обработчика), возвращает их число
using PushArgs = std::function<int(lua_State*)>;
void bindings_fire(lua_State* L, const char* name, const PushArgs& push);
// 1 = команда обработана Lua, 0 = нет такой команды (или обработчик вернул false)
int  bindings_console_dispatch(lua_State* L, const char* cmdline);
void bindings_list(lua_State* L, std::vector<std::string>& lines);

// файл текущего сохранения игры (ставят хуки lsmSaveFile / lsmLoadFile, "" — новая игра); в Lua — host.save_path()
void set_save_path(const std::string& path);
std::string save_path();

// копия всего, что печатается в консоль, для консоли ядра (console.output в Lua)
void console_tap(const char* s);

} // namespace bp
