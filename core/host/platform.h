#pragma once
// Всё, что зависит от ОС, собрано здесь. Windows-реализация: platform_win.cpp,
// реализация для тестов на 32-битном Linux: tests/platform_posix.cpp.
#include <cstdint>
#include <cstddef>
#include <string>
#include <vector>

namespace bp {
namespace plat {

double   now_seconds();                                   // монотонное время
uint32_t thread_id();
void     debug_out(const char* s);

// Чтение/запись чужой памяти без падения процесса: false, если адрес недоступен.
bool     safe_read(uintptr_t addr, void* dst, size_t n);
bool     safe_write(uintptr_t addr, const void* src, size_t n);   // снимает защиту страницы на время записи

void*     module_handle(const char* name);                // nullptr, если модуль не загружен
uintptr_t proc_address(const char* module, const char* symbol); // 0, если не найдено

std::string module_dir();                                 // папка, где лежит .asi
bool        list_dir(const std::string& dir, std::vector<std::string>& names, bool& any_error); // имена без пути
bool        is_dir(const std::string& path);
bool        file_exists(const std::string& path);

// Текст для игры: UTF-8 (так написаны .lua-файлы) -> cp1251. Строка не в UTF-8 возвращается как есть.
std::string to_game_text(const std::string& s);
std::string from_game_text(const std::string& s);   // кодировка игры (cp1251) -> UTF-8

bool key_down(int vk);                                    // физическое состояние клавиши
bool game_focused();                                      // окно процесса в фокусе

} // namespace plat
} // namespace bp
