// Включение хуков MinHook пакетом: MH_EnableHook на каждый хук останавливает все потоки процесса (снимок потоков
// системы) — ~18 мс на хук, 44 хука при старте игры — ~2 с. Пока идёт hooks_install (g_batch), хуки ставятся в
// очередь (MH_QueueEnableHook) и включаются одним MH_ApplyQueued в конце; вне установки — сразу, как раньше.
#pragma once
#include "MinHook.h"

namespace bp::mh {
inline bool g_batch = false;
inline MH_STATUS enable(LPVOID target) { return g_batch ? MH_QueueEnableHook(target) : MH_EnableHook(target); }
}
