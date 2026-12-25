#pragma once
#include "lua_host.h"

namespace bp {
struct Config;
Providers hooks_providers();                 // что хуки дают хосту Lua (консоль, указатель игрока)
bool hooks_install(const Config& cfg);       // вызывать после появления game.dll
void hooks_shutdown();
}
