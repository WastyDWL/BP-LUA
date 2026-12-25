#include "log.h"
#include "platform.h"
#include <cstdio>
#include <cstdarg>
#include <cstring>
#include <mutex>
#include <string>

namespace bp {
static std::mutex g_mu;
static std::string g_path;
static void (*g_listener)(const char*) = nullptr;
void log_set_listener(void (*fn)(const char*)) { std::lock_guard<std::mutex> l(g_mu); g_listener = fn; }

void log_init(const char* file_path) {
    std::lock_guard<std::mutex> l(g_mu);
    g_path = file_path ? file_path : "";
}

void log_line(const char* s) {
    char head[48];
    snprintf(head, sizeof(head), "[%9.3f t%u] ", plat::now_seconds(), (unsigned)plat::thread_id());
    std::string line = std::string(head) + s;
    void (*listener)(const char*)=nullptr;
    {
        std::lock_guard<std::mutex> l(g_mu);
        if (!g_path.empty()) {
            FILE* f = fopen(g_path.c_str(), "ab");
            if (f) { fwrite(line.data(), 1, line.size(), f); fputc(10, f); fclose(f); }
        }
        plat::debug_out(line.c_str());
        listener=g_listener;
    }
    // A listener can log a diagnostic itself. Keep that message but do not
    // re-enter the listener (or hold the file mutex while invoking it).
    static thread_local bool notifying=false;
    if (listener && !notifying) {
        struct Guard { bool& busy; Guard(bool& b):busy(b){busy=true;} ~Guard(){busy=false;} } guard{notifying};
        listener(s);
    }
}

void logf(const char* fmt, ...) {
    char buf[1024];
    va_list ap; va_start(ap, fmt);
    vsnprintf(buf, sizeof(buf), fmt, ap);
    va_end(ap);
    log_line(buf);
}
} // namespace bp
