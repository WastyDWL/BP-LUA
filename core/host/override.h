#pragma once
// Подмена файлов игры (vital.dll gf*) файлами из plugins\bp-lua\override\ и mods\<мод>\override\.
#include <string>
#include <vector>


namespace bp {
namespace fileov {

// Сканирует папки подмен и ставит перехваты файловой системы игры (до загрузки ресурсов). Возвращает число файлов.
int install(const std::string& bp_root);
void stop_new_overrides();
std::vector<std::string> list();   // относительные пути подменённых файлов

} // namespace fileov
} // namespace bp
