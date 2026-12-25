#pragma once
// Запись падений (место, регистры, цепочка вызовов) в bp-lua.log — см. crashlog.cpp
namespace bp::crashlog {
void install(const char* log_path);
void uninstall();
}
