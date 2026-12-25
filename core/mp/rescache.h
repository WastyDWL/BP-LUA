#pragma once
// Глобальная таблица Lua «rescache»: кэш файлов ресурсов мультиплеера (M4 res-delivery) по SHA-256 — у ядра в игре
// (bp-lua.asi) и у тестового клиента сервера (bp-server -lua). Имена файлов — только 64 hex (никаких путей из сети).
//   rescache.dir(папка)              — где кэш (создаётся)
//   rescache.has(sha) -> bool        — готовый файл есть
//   rescache.partial(sha) -> байт    — недокачано (<sha>.part)
//   rescache.write(sha, смещение, байты) -> true | nil, ошибка   — смещение 0 — начать заново, иначе = длине .part
//   rescache.finish(sha) -> true | nil, ошибка — проверить хэш .part и сделать готовым; не сошёлся — .part удаляется
//   rescache.drop(sha)               — удалить готовый и .part
//   rescache.path(sha) -> путь       — готовый файл на диске
struct lua_State;
namespace bp::rescache {
void open(lua_State* L);
void shutdown();              // закрыть открытые .part
}
