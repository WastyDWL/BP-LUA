#pragma once
// Защита разбора пакетов клиента (vital.dll): номер сущности >= 4096 не доходит до cl_ent[номер] (краш P-06)
struct lua_State;
namespace bp::clguard {
void install();                 // когда vital.dll загружена; проверяет байты на месте перехвата
void open_lua(lua_State* L);    // глобальная таблица clguard: stats()
}
