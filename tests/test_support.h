#pragma once
#include <cstdint>
#include <string>
void test_register_module(const char* name, void* base);
void test_register_proc(const char* module, const char* symbol, uintptr_t addr);
void test_set_key(int vk, bool down);
void test_set_focus(bool f);
const std::string& test_debug_output();
