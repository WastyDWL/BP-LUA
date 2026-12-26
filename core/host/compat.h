#pragma once
#include <cstdint>
namespace bp::compat {
bool preflight();
bool known_loaded(const char* module);
bool verify_loaded_core();
bool hook_target(const char* module,const char* symbol,uintptr_t target);
}
