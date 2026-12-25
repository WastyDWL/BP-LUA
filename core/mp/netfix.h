#pragma once
// Сетевая игра на одном ПК: второй экземпляр Xenus (мьютекс) и свободный порт клиенту (см. netfix.cpp)
namespace bp::netfix {
void install_early();   // из DllMain: мьютекс (до WinMain) и, если vital.dll уже загружена, bind
void install_late();    // когда vital.dll загружена
void install_netlog(); // консоль игры и надёжные сообщения -> bp-lua.log (vital.dll и game.dll загружены)
void report();          // строка в журнал (после log_init)
}
