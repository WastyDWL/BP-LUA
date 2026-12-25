#pragma once
// Хост Lua: одно состояние lua_State, моды из <root>/mods, события, консольные команды, горячая перезагрузка.
// Все публичные методы потокобезопасны (рекурсивный мьютекс): хуки могут прийти из разных потоков игры.
#include "config.h"
#ifdef BP_USE_RUST_RUNTIME
#include "rust_runtime.h"
#endif
#include <array>
#include <atomic>
#include <functional>
#include <cstdint>
#include <mutex>
#include <string>
#include <vector>

struct lua_State;

namespace bp {

// Что хост берёт у слоя хуков (всё необязательно, nullptr = недоступно)
struct Providers {
    uintptr_t (*player_ptr)()              = nullptr;   // t_player* локального игрока (sv_ent[clGetFocus(10)]) или 0
    void      (*console_print)(const char*) = nullptr;   // вывод в консоль игры (vital!ConPrintf)
    int       (*console_exec)(const char*)  = nullptr;   // выполнить команду оригинальным gameConParseCmd
    void      (*open_libs)(lua_State*)      = nullptr;   // дополнительные глобалы (love, ui) в новом состоянии
};

struct ModInfo {
    std::string name;
    std::string dir;       // папка мода (для одиночного .lua: папка mods)
    bool        loaded = false;
};

class LuaHost {
public:
    static LuaHost& get();

    bool start(const std::string& root, const Config& cfg, const Providers& prov);
    void stop();

    // Вызывать из потока игры
    void frame();                          // из хука gameNewFrame
    bool console(const char* cmd);         // из хука gameConParseCmd; true = команда обработана Lua
    void fire_event(const char* name);     // события без аргументов: "launch", "load", "save"

    void request_reload();
    void request_reload(const Config& cfg);  // новая конфигурация песочницы, копируется под блокировкой                 // перезагрузка произойдёт в начале следующего кадра
    // Сброс состояния модов при новой игре / загрузке: перезагрузка в начале следующего кадра, затем событие
    // "game_start" с причиной ("new" / "load")
    void request_reset(const char* reason);
#ifdef BP_USE_RUST_RUNTIME
    bool running() const { return bp_rs_running()!=0; }
    unsigned frame_count() const { return bp_rs_frames(); }
    double last_dt() const { return bp_rs_dt(); }
#else
    bool running() const { return running_.load(std::memory_order_acquire); }
    unsigned frame_count() const { std::lock_guard<std::recursive_mutex> l(mu_); return frames_; }
    double   last_dt() const { std::lock_guard<std::recursive_mutex> l(mu_); return dt_; }
#endif

    // Для привязок и тестов
    lua_State* state() { return L_; }
    int callback_instruction_budget() const { return cfg_.callback_instruction_budget; }
    const Providers& providers() const { return prov_; }
    const std::string& root() const { return root_; }
    const std::vector<ModInfo>& mods() const { return mods_; }
    bool key_pressed(int vk) const;
    bool key_released(int vk) const;
    bool key_down_cached(int vk) const;
    int  run_string(const char* code, const char* chunk_name);   // 0 = ок; ошибка уходит в лог
    void fire_event_num(const char* name, double arg);
    void fire_event_args(const char* name, const std::function<int(lua_State*)>& push);  // аргументы кладёт push
    // Событие с таблицей-аргументом ev (поля заполняет fill). Обработчик может написать ev.cancel = true;
    // результат — значение ev.cancel после всех обработчиков. Без Lua — false.
    bool fire_event_cancelable(const char* name, const std::function<void(lua_State*)>& fill);
    // То же, но после обработчиков read(L) видит таблицу ev на вершине стека (изменённые поля). Без Lua — false.
    bool fire_event_table(const char* name, const std::function<void(lua_State*)>& fill,
                          const std::function<void(lua_State*)>& read);

private:
    LuaHost() = default;
#ifdef BP_USE_RUST_RUNTIME
    BpRustCallbacks rust_callbacks();
#endif
    bool create_state_locked();
    void configure_state_locked();
    void destroy_state_locked();
    void load_mods_locked();
    bool load_one_mod_locked(const ModInfo& mod, const std::string& main_file);
    void update_input_locked();
    void do_reload_locked();
    bool builtin_console_locked(const std::string& name, const std::string& rest);
    void fire_locked(const char* name, bool has_num, double num);
    void fire_args_locked(const char* name, const std::function<int(lua_State*)>& push);

    mutable std::recursive_mutex mu_;
    lua_State*   L_ = nullptr;
    std::atomic<bool> running_{false};
    std::string  root_;
    Config cfg_;
    Providers    prov_;
    std::vector<ModInfo> mods_;
    bool         reload_pending_ = false;
    std::string  reset_reason_;
    bool         reload_key_prev_ = false;
    double       last_time_ = 0;
    double       dt_ = 0;
    unsigned     frames_ = 0;
    int          depth_ = 0;       // защита от рекурсивного frame()
    std::array<uint8_t, 256> key_cur_{};
    std::array<uint8_t, 256> key_prev_{};
};

} // namespace bp
