#pragma once
namespace bp {
void log_init(const char* file_path);      // файл открывается/закрывается на каждую строку: последняя строка видна даже после зависания
void logf(const char* fmt, ...);
void log_line(const char* s);
void log_set_listener(void (*fn)(const char* line));   // каждая строка журнала (песочница показывает ошибки на экране)
} // namespace bp
