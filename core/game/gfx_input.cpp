// Ввод для интерфейсов: сообщения окна игры -> события Lua в стиле LÖVE, и захват ввода (ui.capture).
//
// Как игра читает ввод (разбор vital.dll): мышь — DirectInput, SetCooperativeLevel(hwnd, EXCLUSIVE|FOREGROUND),
// формат c_dfDIMouse, глобал устройства проверяется по сигнатуре SDK/Steam; клавиатура — GetAsyncKeyState/GetKeyState/
// GetKeyboardState. Пока захват включён:
//   * мышь DirectInput отпускается (Unacquire), Acquire игры — пустышка, GetDeviceState/GetDeviceData отдают нули;
//   * GetAsyncKeyState/GetKeyState/GetKeyboardState в таблицах импорта game.dll и vital.dll отдают «ничего не нажато»;
//   * сообщения мыши и клавиатуры до оконной процедуры игры не доходят, системный курсор скрыт, рисуется свой.
// Кнопки мыши не должны «зависнуть» у игры (нажатие она видела, отпускание — нет: оружие стреляет само):
//   * снять захват, пока кнопка мыши зажата, — отложено до её отпускания (игра не получит полклика);
//   * включить захват, пока кнопка зажата, — мышь ещё у игры, но ей доходят только отпускания кнопок
//     (DirectInput и WM_*BUTTONUP); отпущены все — мышь у игры забирается как обычно.
#include "gfx.h"
#include "log.h"
#include "lua_host.h"
#include "platform.h"
#include "mouse_layout.h"

#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>

#include <algorithm>
#include <atomic>
#include <cstring>
#include <mutex>
#include <string>
#include <unordered_map>
#include <vector>

#include "lua.h"
#include "lauxlib.h"

namespace bp {
namespace gfx {
namespace {

// ===================================================================== имена клавиш LÖVE
std::string key_name(WPARAM vk, LPARAM lp) {
    bool ext = (lp & (1 << 24)) != 0;
    UINT sc = (UINT)((lp >> 16) & 0xFF);
    if (vk >= 'A' && vk <= 'Z') return std::string(1, (char)(vk - 'A' + 'a'));
    if (vk >= '0' && vk <= '9') return std::string(1, (char)vk);
    if (vk >= VK_F1 && vk <= VK_F24) return "f" + std::to_string((int)(vk - VK_F1 + 1));
    if (vk >= VK_NUMPAD0 && vk <= VK_NUMPAD9) return "kp" + std::to_string((int)(vk - VK_NUMPAD0));
    switch (vk) {
        case VK_SPACE: return "space";
        case VK_RETURN: return ext ? "kpenter" : "return";
        case VK_ESCAPE: return "escape";
        case VK_BACK: return "backspace";
        case VK_TAB: return "tab";
        case VK_SHIFT: return MapVirtualKeyA(sc, MAPVK_VSC_TO_VK_EX) == VK_RSHIFT ? "rshift" : "lshift";
        case VK_CONTROL: return ext ? "rctrl" : "lctrl";
        case VK_MENU: return ext ? "ralt" : "lalt";
        case VK_LSHIFT: return "lshift";  case VK_RSHIFT: return "rshift";
        case VK_LCONTROL: return "lctrl"; case VK_RCONTROL: return "rctrl";
        case VK_LMENU: return "lalt";     case VK_RMENU: return "ralt";
        case VK_LWIN: return "lgui"; case VK_RWIN: return "rgui"; case VK_APPS: return "menu";
        case VK_UP: return "up"; case VK_DOWN: return "down"; case VK_LEFT: return "left"; case VK_RIGHT: return "right";
        case VK_HOME: return "home"; case VK_END: return "end"; case VK_PRIOR: return "pageup"; case VK_NEXT: return "pagedown";
        case VK_INSERT: return "insert"; case VK_DELETE: return "delete";
        case VK_DECIMAL: return "kp."; case VK_ADD: return "kp+"; case VK_SUBTRACT: return "kp-";
        case VK_MULTIPLY: return "kp*"; case VK_DIVIDE: return "kp/";
        case VK_CAPITAL: return "capslock"; case VK_NUMLOCK: return "numlock"; case VK_SCROLL: return "scrolllock";
        case VK_PAUSE: return "pause"; case VK_SNAPSHOT: return "printscreen";
        case VK_OEM_1: return ";"; case VK_OEM_PLUS: return "="; case VK_OEM_COMMA: return ",";
        case VK_OEM_MINUS: return "-"; case VK_OEM_PERIOD: return "."; case VK_OEM_2: return "/";
        case VK_OEM_3: return "`"; case VK_OEM_4: return "["; case VK_OEM_5: return "\\";
        case VK_OEM_6: return "]"; case VK_OEM_7: return "'";
    }
    return "unknown";
}

int vk_of(const std::string& n) {
    if (n.size() == 1) {
        char c = n[0];
        if (c >= 'a' && c <= 'z') return c - 'a' + 'A';
        if (c >= '0' && c <= '9') return c;
    }
    if (n.size() >= 2 && n[0] == 'f' && isdigit((unsigned char)n[1])) return VK_F1 + atoi(n.c_str() + 1) - 1;
    if (n.size() == 3 && n[0] == 'k' && n[1] == 'p' && isdigit((unsigned char)n[2])) return VK_NUMPAD0 + (n[2] - '0');
    static const std::unordered_map<std::string, int> m = {
        { "space", VK_SPACE }, { "return", VK_RETURN }, { "kpenter", VK_RETURN }, { "escape", VK_ESCAPE },
        { "backspace", VK_BACK }, { "tab", VK_TAB }, { "lshift", VK_LSHIFT }, { "rshift", VK_RSHIFT },
        { "lctrl", VK_LCONTROL }, { "rctrl", VK_RCONTROL }, { "lalt", VK_LMENU }, { "ralt", VK_RMENU },
        { "lgui", VK_LWIN }, { "rgui", VK_RWIN }, { "menu", VK_APPS },
        { "up", VK_UP }, { "down", VK_DOWN }, { "left", VK_LEFT }, { "right", VK_RIGHT },
        { "home", VK_HOME }, { "end", VK_END }, { "pageup", VK_PRIOR }, { "pagedown", VK_NEXT },
        { "insert", VK_INSERT }, { "delete", VK_DELETE }, { "kp.", VK_DECIMAL }, { "kp+", VK_ADD },
        { "kp-", VK_SUBTRACT }, { "kp*", VK_MULTIPLY }, { "kp/", VK_DIVIDE }, { "capslock", VK_CAPITAL },
        { "numlock", VK_NUMLOCK }, { "scrolllock", VK_SCROLL }, { "pause", VK_PAUSE }, { "printscreen", VK_SNAPSHOT },
        { ";", VK_OEM_1 }, { "=", VK_OEM_PLUS }, { ",", VK_OEM_COMMA }, { "-", VK_OEM_MINUS }, { ".", VK_OEM_PERIOD },
        { "/", VK_OEM_2 }, { "`", VK_OEM_3 }, { "[", VK_OEM_4 }, { "\\", VK_OEM_5 }, { "]", VK_OEM_6 }, { "'", VK_OEM_7 },
    };
    auto it = m.find(n);
    return it == m.end() ? 0 : it->second;
}

// ===================================================================== очередь событий
enum EvType { EV_MOVE, EV_PRESS, EV_RELEASE, EV_WHEEL, EV_KEYDOWN, EV_KEYUP, EV_TEXT, EV_FOCUS };
struct Ev { EvType t; float x = 0, y = 0, dx = 0, dy = 0; int button = 0; bool rep = false; std::string s; };

std::mutex g_mu;
std::vector<Ev> g_queue;
HWND    g_hwnd = nullptr;
bool g_safe_borderless = false;
void borderless_zorder(HWND h,bool foreground){
    if(!g_safe_borderless||h!=g_hwnd)return;
    const bool top=foreground&&!IsIconic(h)&&IsWindowVisible(h);
    const bool actual=(GetWindowLongPtrW(h,GWL_EXSTYLE)&WS_EX_TOPMOST)!=0;
    if(top==actual)return;
    if(SetWindowPos(h,top?HWND_TOPMOST:HWND_NOTOPMOST,0,0,0,0,
        SWP_NOMOVE|SWP_NOSIZE|SWP_NOACTIVATE|SWP_NOOWNERZORDER))
        logf("focus recovery: borderless topmost=%d",top?1:0);
}
WNDPROC g_oldproc = nullptr;
std::atomic<bool> g_captured{ false };
std::atomic<bool> g_mouse_only{ false };   // ui.capture("mouse"): игре не достаётся только мышь, клавиатура — её
inline bool kb_captured() { return g_captured && !g_mouse_only; }
std::atomic<bool> g_cursor{ true };
std::atomic<bool> g_release_pending{ false };   // захват снят, но кнопка мыши зажата — снять после отпускания
std::atomic<bool> g_drain_ups{ false };         // захват включён при зажатой кнопке — игре ещё идут отпускания
std::atomic<DWORD> g_drain_started{ 0 };
std::atomic<unsigned> g_drain_buttons{ 0 };     // кнопки, которые могла видеть игра до захвата
std::atomic<void*> g_capture_mouse{ nullptr };
std::atomic<unsigned> g_pending_ups{ 0 };       // недоставленные отпускания при передаче мыши интерфейсу
constexpr DWORD kDrainTimeoutMs = 180;         // DirectInput не должен навсегда задержать курсор меню
// Работа в фоне (мультиплеер): игра останавливает кадры, когда окно теряет фокус. Сообщения о потере фокуса до неё не
// доходят — кадры, сеть и синхронизация идут; клавиатуру неактивного окна игра всё равно не читает (DirectInput
// в режиме foreground, kmGetKeyStateNZ сверяет GetActiveWindow).
std::atomic<bool> g_bg_run{ false };

// физически зажатые кнопки мыши (своя таблица импорта: перехват GetAsyncKeyState на неё не действует)
unsigned phys_mouse_buttons() {
    return ((GetAsyncKeyState(VK_LBUTTON) & 0x8000) ? 1u : 0u)
        | ((GetAsyncKeyState(VK_RBUTTON) & 0x8000) ? 2u : 0u)
        | ((GetAsyncKeyState(VK_MBUTTON) & 0x8000) ? 4u : 0u);
}
bool phys_mouse_down() { return phys_mouse_buttons() != 0; }
float   g_mx = 0, g_my = 0;
bool    g_buttons[6] = {};
wchar_t g_hi_surrogate = 0;
bool    g_grabbed = false, g_key_repeat = false, g_text_input = true;

void push(Ev e) {
    std::lock_guard<std::mutex> l(g_mu);
    if (g_queue.size() < 4096) g_queue.push_back(std::move(e));
}

void to_screen(LPARAM lp, float& x, float& y) {
    RECT rc;
    GetClientRect(g_hwnd, &rc);
    float sx = rc.right > 0 ? (float)screen_width() / rc.right : 1.0f;
    float sy = rc.bottom > 0 ? (float)screen_height() / rc.bottom : 1.0f;
    x = (float)(short)LOWORD(lp) * sx;
    y = (float)(short)HIWORD(lp) * sy;
}

void sync_cursor(bool emit_move = false) {
    POINT p;
    if (!g_hwnd || !GetCursorPos(&p) || !ScreenToClient(g_hwnd, &p)) return;
    float x, y;
    to_screen(MAKELPARAM(p.x, p.y), x, y);
    std::lock_guard<std::mutex> l(g_mu);
    const float dx = x - g_mx, dy = y - g_my;
    g_mx = x; g_my = y;
    if (emit_move && (dx != 0 || dy != 0) && g_queue.size() < 4096) {
        Ev e{ EV_MOVE }; e.x = x; e.y = y; e.dx = dx; e.dy = dy;
        g_queue.push_back(std::move(e));
    }
}

LRESULT CALLBACK wnd_proc(HWND h, UINT m, WPARAM w, LPARAM lp) {
    bool cap = g_captured.load();
    if((m==WM_ACTIVATEAPP&&!w)||(m==WM_KILLFOCUS)||(m==WM_ACTIVATE&&LOWORD(w)==WA_INACTIVE)){
        {std::lock_guard<std::mutex> l(g_mu);for(bool& b:g_buttons)b=false;g_queue.clear();}
        g_hi_surrogate=0;
        if(GetCapture()==h) ReleaseCapture();
        borderless_zorder(h,false);
        log_line("focus recovery: window lost focus");
    }
    if(m==WM_SETFOCUS||(m==WM_ACTIVATEAPP&&w)){borderless_zorder(h,GetForegroundWindow()==h);log_line("focus recovery: window gained focus");}
    if(m==WM_SIZE&&w==SIZE_MINIMIZED)borderless_zorder(h,false);
    if (g_bg_run.load()) {
        if (m == WM_ACTIVATEAPP && !w) return 0;
        if (m == WM_ACTIVATE && LOWORD(w) == WA_INACTIVE) return 0;
        if (m == WM_KILLFOCUS) { Ev e{ EV_FOCUS }; e.button = 0; push(e); return 0; }
    }
    switch (m) {
    case WM_MOUSEMOVE: {
        float x, y; to_screen(lp, x, y);
        Ev e{ EV_MOVE };
        { std::lock_guard<std::mutex> l(g_mu); e.dx = x - g_mx; e.dy = y - g_my; g_mx = x; g_my = y; }
        e.x = x; e.y = y;
        push(e);
        if (cap) return 0;
        break;
    }
    case WM_LBUTTONDOWN: case WM_RBUTTONDOWN: case WM_MBUTTONDOWN:
    case WM_LBUTTONUP: case WM_RBUTTONUP: case WM_MBUTTONUP:
    case WM_LBUTTONDBLCLK: case WM_RBUTTONDBLCLK: case WM_MBUTTONDBLCLK: {
        int b = (m == WM_LBUTTONDOWN || m == WM_LBUTTONUP || m == WM_LBUTTONDBLCLK) ? 1
              : (m == WM_RBUTTONDOWN || m == WM_RBUTTONUP || m == WM_RBUTTONDBLCLK) ? 2 : 3;
        bool down = m != WM_LBUTTONUP && m != WM_RBUTTONUP && m != WM_MBUTTONUP;
        Ev e{ down ? EV_PRESS : EV_RELEASE };
        to_screen(lp, e.x, e.y);
        e.button = b;
        { std::lock_guard<std::mutex> l(g_mu); g_buttons[b] = down; g_mx = e.x; g_my = e.y; }
        push(e);
        if (cap) {
            if (down) SetCapture(h); else ReleaseCapture();
            if (down || !g_drain_ups) return 0;            // отпускание кнопки, которую игра видела нажатой — ей
        }
        break;
    }
    case WM_MOUSEWHEEL: case WM_MOUSEHWHEEL: {
        Ev e{ EV_WHEEL };
        float d = (float)(short)HIWORD(w) / WHEEL_DELTA;
        if (m == WM_MOUSEWHEEL) e.dy = d; else e.dx = d;
        push(e);
        if (cap) return 0;
        break;
    }
    case WM_KEYDOWN: case WM_SYSKEYDOWN: case WM_KEYUP: case WM_SYSKEYUP: {
        bool down = m == WM_KEYDOWN || m == WM_SYSKEYDOWN;
        if (cap && down && w == VK_PAUSE) {          // аварийный выход: снять захват без участия Lua
            set_capture(false);
            log_line("ui: захват снят клавишей Pause/Break");
            return 0;
        }
        Ev e{ down ? EV_KEYDOWN : EV_KEYUP };
        e.s = key_name(w, lp);
        e.rep = down && (lp & (1 << 30)) != 0;
        push(e);
        if (cap && !g_mouse_only && !(w == VK_F4 && (GetKeyState(VK_MENU) & 0x8000))) return 0;   // Alt+F4 оставляем игре
        break;
    }
    case WM_CHAR: {
        wchar_t c = (wchar_t)w;
        if (c >= 0xD800 && c <= 0xDBFF) { g_hi_surrogate = c; if (cap && !g_mouse_only) return 0; break; }
        uint32_t cp = c;
        if (c >= 0xDC00 && c <= 0xDFFF && g_hi_surrogate) cp = 0x10000 + (((uint32_t)g_hi_surrogate - 0xD800) << 10) + (c - 0xDC00);
        g_hi_surrogate = 0;
        if (cp >= 32 && cp != 127) {
            std::string s;
            if (cp < 0x80) s += (char)cp;
            else if (cp < 0x800) { s += (char)(0xC0 | (cp >> 6)); s += (char)(0x80 | (cp & 0x3F)); }
            else if (cp < 0x10000) { s += (char)(0xE0 | (cp >> 12)); s += (char)(0x80 | ((cp >> 6) & 0x3F)); s += (char)(0x80 | (cp & 0x3F)); }
            else { s += (char)(0xF0 | (cp >> 18)); s += (char)(0x80 | ((cp >> 12) & 0x3F)); s += (char)(0x80 | ((cp >> 6) & 0x3F)); s += (char)(0x80 | (cp & 0x3F)); }
            Ev e{ EV_TEXT }; e.s = s;
            push(e);
        }
        if (cap && !g_mouse_only) return 0;
        break;
    }
    case WM_SYSCHAR: case WM_DEADCHAR:
        if (cap && !g_mouse_only) return 0;
        break;
    case WM_SETCURSOR:
        if (cap && LOWORD(lp) == HTCLIENT) { SetCursor(nullptr); return TRUE; }
        break;
    case WM_SETFOCUS: case WM_KILLFOCUS: {
        Ev e{ EV_FOCUS }; e.button = m == WM_SETFOCUS;
        push(e);
        break;
    }
    }
    return CallWindowProcW(g_oldproc, h, m, w, lp);
}

// ===================================================================== DirectInput и таблицы импорта
typedef HRESULT (__stdcall *DevFn0)(void*);
typedef HRESULT (__stdcall *DevGetState)(void*, DWORD, void*);
typedef HRESULT (__stdcall *DevGetData)(void*, DWORD, void*, DWORD*, DWORD);
DevFn0      o_acquire = nullptr, o_unacquire = nullptr;
DevGetState o_getstate = nullptr;
DevGetData  o_getdata = nullptr;
void**      g_di_vtbl = nullptr;
// SDK and Steam have different offsets; derive only from verified layouts.
uintptr_t resolve_mouse_slot(HMODULE module) {
    const uintptr_t base = reinterpret_cast<uintptr_t>(module);
    IMAGE_DOS_HEADER dos{};
    if (!plat::safe_read(base, &dos, sizeof dos) || dos.e_magic != IMAGE_DOS_SIGNATURE ||
        dos.e_lfanew < static_cast<LONG>(sizeof dos) || dos.e_lfanew > 0x100000) return 0;
    IMAGE_NT_HEADERS32 nt{};
    if (!plat::safe_read(base + static_cast<uintptr_t>(dos.e_lfanew), &nt, sizeof nt) ||
        nt.Signature != IMAGE_NT_SIGNATURE || nt.FileHeader.Machine != IMAGE_FILE_MACHINE_I386 ||
        nt.OptionalHeader.Magic != IMAGE_NT_OPTIONAL_HDR32_MAGIC) return 0;
    const uint32_t size = nt.OptionalHeader.SizeOfImage;
    uintptr_t result=0;
    for (const auto& layout : mouse_layout::known) {
        uint8_t bytes[mouse_layout::signature_size]{};
        if (layout.instruction_rva > size || sizeof bytes > size - layout.instruction_rva) continue;
        if (!plat::safe_read(base + layout.instruction_rva, bytes, sizeof bytes)) continue;
        if (!mouse_layout::matches(bytes, sizeof bytes, base, size, layout)) continue;
        if (result) return 0; // ambiguous
        result = base + layout.slot_rva;
    }
    return result;
}
bool executable_method(void* method) {
    if (!method) return false;
    MEMORY_BASIC_INFORMATION mbi{};
    if (!VirtualQuery(method, &mbi, sizeof mbi) || mbi.State != MEM_COMMIT ||
        (mbi.Protect & (PAGE_GUARD | PAGE_NOACCESS))) return false;
    const DWORD p = mbi.Protect & 0xFF;
    if (p != PAGE_EXECUTE && p != PAGE_EXECUTE_READ && p != PAGE_EXECUTE_READWRITE && p != PAGE_EXECUTE_WRITECOPY) return false;
    HMODULE owner=nullptr;
    return GetModuleHandleExA(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT,
                              reinterpret_cast<LPCSTR>(method), &owner) != FALSE;
}
bool checked_mouse_vtable(void* dev, void*** table) {
    if (!dev || !table) return false;
    void** vt=nullptr;
    void* slots[11]{};
    if (!plat::safe_read(reinterpret_cast<uintptr_t>(dev), &vt, sizeof vt) || !vt ||
        !plat::safe_read(reinterpret_cast<uintptr_t>(vt), slots, sizeof slots)) return false;
    if (g_di_vtbl && vt != g_di_vtbl) return false;
    for (unsigned i=7;i<=10;++i) if (!executable_method(slots[i])) return false;
    *table=vt;
    return true;
}

HRESULT __stdcall h_acquire(void* self) { return g_captured ? S_OK : o_acquire(self); }
HRESULT __stdcall h_getstate(void* self, DWORD cb, void* data) {
    if (g_captured) { if (data) memset(data, 0, cb); return S_OK; }
    return o_getstate(self, cb, data);
}
HRESULT __stdcall h_getdata(void* self, DWORD cb, void* rg, DWORD* inout, DWORD fl) {
    if (g_captured && g_drain_ups && rg && inout && cb >= 8) {
        // DIDEVICEOBJECTDATA {dwOfs, dwData, …} шагом cb: оставить отпускания кнопок (DIMOFS_BUTTON0..7 = 12..19)
        HRESULT r = o_getdata(self, cb, rg, inout, fl);
        if (FAILED(r)) { *inout = 0; return S_OK; }
        DWORD n = *inout, k = 0;
        uint8_t* base = (uint8_t*)rg;
        for (DWORD i = 0; i < n; ++i) {
            DWORD ofs = *(DWORD*)(base + i * cb), data = *(DWORD*)(base + i * cb + 4);
            if (ofs >= 12 && ofs <= 19 && (data & 0x80) == 0) {
                if (k != i) memmove(base + k * cb, base + i * cb, cb);
                if (!(fl & 1u)) g_drain_buttons.fetch_and(~(1u << (ofs - 12))); // DIGDD_PEEK не потребляет событие
                ++k;
            }
        }
        *inout = k;
        return S_OK;
    }
    if (g_captured) {
        if (!inout) return S_OK;
        unsigned pending = self == g_capture_mouse.load() ? g_pending_ups.load() : 0u;
        if (!rg) { DWORD n = 0; for (unsigned i = 0; i < 3; ++i) if (pending & (1u << i)) ++n; *inout = n; return S_OK; }
        const DWORD capacity = *inout;
        DWORD n = 0;
        unsigned sent = 0;
        if (cb == 16 || cb == 20) {
            auto* bytes = static_cast<uint8_t*>(rg);
            for (unsigned i = 0; i < 3 && n < capacity; ++i) {
                const unsigned bit = 1u << i;
                if (!(pending & bit)) continue;
                auto* item = bytes + static_cast<size_t>(n) * cb;
                memset(item, 0, cb);
                const DWORD offset = 12 + i, timestamp = GetTickCount();
                memcpy(item, &offset, sizeof(offset));
                memcpy(item + 8, &timestamp, sizeof(timestamp));
                sent |= bit; ++n;
            }
        }
        if (!(fl & 1u)) g_pending_ups.fetch_and(~sent);
        *inout = n;
        return S_OK;
    }
    return o_getdata(self, cb, rg, inout, fl);
}

void* mouse_device() {
    HMODULE v = GetModuleHandleA("vital.dll");
    if (!v) return nullptr;
    static HMODULE verified_module = nullptr;
    static uintptr_t slot = 0;
    if (verified_module != v) {
        verified_module = v; slot = resolve_mouse_slot(v);
        if (!slot) log_line("ui: unsupported vital.dll mouse layout; DirectInput mouse hook disabled");
        else logf("ui: verified DirectInput mouse RVA 0x%08lX", (unsigned long)(slot - reinterpret_cast<uintptr_t>(v)));
    }
    if (!slot) return nullptr;
    uint32_t raw_dev = 0;
    if (!plat::safe_read(slot, &raw_dev, sizeof raw_dev) || !raw_dev) return nullptr;
    void* dev=reinterpret_cast<void*>(static_cast<uintptr_t>(raw_dev));
    void** table=nullptr;
    return checked_mouse_vtable(dev, &table) ? dev : nullptr;
}

bool patch_ptr(void** slot, void* value, void** old) {
    DWORD prot;
    if (!VirtualProtect(slot, sizeof(void*), PAGE_EXECUTE_READWRITE, &prot)) return false;
    if (old) *old = *slot;
    *slot = value;
    VirtualProtect(slot, sizeof(void*), prot, &prot);
    return true;
}

typedef SHORT (WINAPI *GetAsyncKeyState_t)(int);
typedef SHORT (WINAPI *GetKeyState_t)(int);
typedef BOOL  (WINAPI *GetKeyboardState_t)(PBYTE);
GetAsyncKeyState_t o_gaks = nullptr;
GetKeyState_t      o_gks = nullptr;
GetKeyboardState_t o_gkbs = nullptr;

SHORT WINAPI h_gaks(int vk) { return kb_captured() ? 0 : o_gaks(vk); }
SHORT WINAPI h_gks(int vk) {
    if (kb_captured() && vk != VK_CAPITAL && vk != VK_NUMLOCK && vk != VK_SCROLL) return 0;
    return o_gks(vk);
}
BOOL WINAPI h_gkbs(PBYTE b) {
    if (kb_captured() && b) { memset(b, 0, 256); return TRUE; }
    return o_gkbs(b);
}

// Подмена функции в таблице импорта модуля (только записи USER32.dll)
void patch_iat(HMODULE mod, const char* fn, void* hook, void** orig) {
    if (!mod) return;
    BYTE* base = (BYTE*)mod;
    auto* dos = (IMAGE_DOS_HEADER*)base;
    auto* nt = (IMAGE_NT_HEADERS*)(base + dos->e_lfanew);
    auto& dir = nt->OptionalHeader.DataDirectory[IMAGE_DIRECTORY_ENTRY_IMPORT];
    if (!dir.VirtualAddress) return;
    for (auto* d = (IMAGE_IMPORT_DESCRIPTOR*)(base + dir.VirtualAddress); d->Name; ++d) {
        if (_stricmp((const char*)(base + d->Name), "USER32.dll") != 0) continue;
        auto* names = (IMAGE_THUNK_DATA*)(base + (d->OriginalFirstThunk ? d->OriginalFirstThunk : d->FirstThunk));
        auto* iat = (IMAGE_THUNK_DATA*)(base + d->FirstThunk);
        for (; names->u1.AddressOfData; ++names, ++iat) {
            if (IMAGE_SNAP_BY_ORDINAL(names->u1.Ordinal)) continue;
            auto* ibn = (IMAGE_IMPORT_BY_NAME*)(base + names->u1.AddressOfData);
            if (strcmp((const char*)ibn->Name, fn) != 0) continue;
            void* old = nullptr;
            if (patch_ptr((void**)&iat->u1.Function, hook, &old) && orig && !*orig) *orig = old;
        }
    }
}

bool g_iat_done = false;

} // namespace

// ===================================================================== публичное
void input_attach(HWND__* hwnd) {
    if (!hwnd || g_hwnd == hwnd) return;
    input_detach();
    g_hwnd = hwnd;
    g_oldproc = (WNDPROC)SetWindowLongPtrW(hwnd, GWLP_WNDPROC, (LONG_PTR)&wnd_proc);
    logf("ui: окно %p подключено (ввод для интерфейсов)", (void*)hwnd);
}

HWND__* input_window() { return g_hwnd; }
void input_set_borderless(bool enabled){
    if(!enabled&&g_safe_borderless&&g_hwnd)borderless_zorder(g_hwnd,false);
    g_safe_borderless=enabled;
    input_refresh_borderless();
}
void input_refresh_borderless(){if(g_hwnd)borderless_zorder(g_hwnd,GetForegroundWindow()==g_hwnd);}

void set_background_run(bool on) {
    if (g_bg_run.exchange(on) != on) logf("ui: работа в фоне %s", on ? "включена" : "выключена");
    if (!on) ClipCursor(nullptr);
}
bool background_run() { return g_bg_run.load(); }

void input_detach() {
    input_set_borderless(false);
    ClipCursor(nullptr);
    if (g_hwnd && g_oldproc) SetWindowLongPtrW(g_hwnd, GWLP_WNDPROC, (LONG_PTR)g_oldproc);
    g_hwnd = nullptr; g_oldproc = nullptr;
}

void input_poll_game() {
    if (!g_iat_done && GetModuleHandleA("vital.dll")) {
        g_iat_done = true;
        for (const char* m : { "vital.dll", "game.dll" }) {
            HMODULE h = GetModuleHandleA(m);
            patch_iat(h, "GetAsyncKeyState", (void*)&h_gaks, (void**)&o_gaks);
            patch_iat(h, "GetKeyState", (void*)&h_gks, (void**)&o_gks);
            patch_iat(h, "GetKeyboardState", (void*)&h_gkbs, (void**)&o_gkbs);
        }
        if (!o_gaks) o_gaks = &GetAsyncKeyState;
        if (!o_gks) o_gks = &GetKeyState;
        if (!o_gkbs) o_gkbs = &GetKeyboardState;
        log_line("ui: клавиатура игры перехвачена (GetAsyncKeyState/GetKeyState/GetKeyboardState)");
    }
    if (!g_di_vtbl) {
        void* dev = mouse_device();
        if (!dev) return;
        void** vtbl = nullptr;
        if (!checked_mouse_vtable(dev, &vtbl)) return;
        void* slots[11]{};
        if (!plat::safe_read(reinterpret_cast<uintptr_t>(vtbl), slots, sizeof slots)) return;
        o_acquire = reinterpret_cast<DevFn0>(slots[7]);
        o_unacquire = reinterpret_cast<DevFn0>(slots[8]);
        o_getstate = reinterpret_cast<DevGetState>(slots[9]);
        o_getdata = reinterpret_cast<DevGetData>(slots[10]);
        if (!patch_ptr(&vtbl[7], (void*)&h_acquire, nullptr)) return;
        if (!patch_ptr(&vtbl[9], (void*)&h_getstate, nullptr)) {
            patch_ptr(&vtbl[7], slots[7], nullptr); return;
        }
        if (!patch_ptr(&vtbl[10], (void*)&h_getdata, nullptr)) {
            patch_ptr(&vtbl[9], slots[9], nullptr); patch_ptr(&vtbl[7], slots[7], nullptr); return;
        }
        g_di_vtbl = vtbl;
        logf("ui: мышь DirectInput перехвачена (устройство %p)", dev);
    }
}

bool captured() { return g_captured; }
void set_capture_mode(bool on, bool mouse_only) {
    g_mouse_only = on && mouse_only;
    set_capture(on);
}
// снять захват сейчас (кнопки мыши уже отпущены)
void release_now() {
    g_release_pending = false;
    g_drain_ups = false;
    g_drain_buttons = 0;
    g_pending_ups = 0;
    g_capture_mouse = nullptr;
    g_captured = false;
    void* dev = mouse_device();
    if (dev && o_acquire) o_acquire(dev);
    ReleaseCapture();
    { std::lock_guard<std::mutex> l(g_mu); for (bool& b : g_buttons) b = false; }
    logf("ui: захват ввода выключен");
}
void set_capture(bool on) {
    if (on && g_release_pending) { g_release_pending = false; return; }   // ещё не успели снять — остаётся
    if (g_captured == on) return;
    if (!on) {
        if (phys_mouse_down() && !g_drain_ups) {      // кнопка зажата: снять, когда отпустят (dispatch_input)
            g_release_pending = true;
            logf("ui: захват снимется после отпускания кнопки мыши");
            return;
        }
        release_now();
        return;
    }
    g_captured = true;
    g_pending_ups = 0;
    g_drain_ups = false;
    void* dev = mouse_device();
    g_capture_mouse = dev;
    const unsigned held = phys_mouse_buttons();
    g_drain_buttons = held;
    if (held && dev && o_unacquire) {
        g_drain_started = GetTickCount();
        g_drain_ups = true;                           // игра видела нажатие — пусть получит и отпускание
    } else if (dev && o_unacquire) {
        const HRESULT hr = o_unacquire(dev);
        logf("ui: DirectInput Unacquire при открытии меню: 0x%08lX", (unsigned long)hr);
    }
    if (g_hwnd && GetForegroundWindow() == g_hwnd) ClipCursor(nullptr);
    sync_cursor();
    if (g_hwnd) { SetCursor(nullptr); }
    { std::lock_guard<std::mutex> l(g_mu); for (bool& b : g_buttons) b = false; }
    logf("ui: захват ввода включён%s", g_drain_ups ? " (мышь — после отпускания кнопки)" : "");
}
// раз в кадр: отложенное снятие захвата и конец «долива» отпусканий
void input_tick() {
    const bool down = phys_mouse_down();
    if (g_release_pending && !down) { release_now(); return; }
    if (g_drain_ups && (!down || GetTickCount() - g_drain_started.load() >= kDrainTimeoutMs)) {
        g_pending_ups.fetch_or(g_drain_buttons.exchange(0)); // освобождаем даже кнопку, чей UP потерялся
        g_drain_ups = false;
        void* dev = mouse_device();
        if (g_captured && dev && o_unacquire) {
            const HRESULT hr = o_unacquire(dev);
            logf("ui: DirectInput Unacquire после передачи мыши: 0x%08lX%s", (unsigned long)hr, down ? " (тайм-аут)" : "");
        }
        if (g_hwnd && GetForegroundWindow() == g_hwnd) ClipCursor(nullptr);
    }
    // В игре эксклюзивный DirectInput иногда не шлёт WM_MOUSEMOVE сразу после снятия захвата.
    // Прямое чтение позиции дополняет оконные события; песочницу с программно введёнными событиями не трогаем.
    if (g_captured && !g_drain_ups && g_hwnd && GetForegroundWindow() == g_hwnd
        && !IsIconic(g_hwnd) && g_di_vtbl) sync_cursor(true);
}
bool cursor_visible() { return g_cursor; }
void set_cursor_visible(bool on) { g_cursor = on; }
void mouse_position(float& x, float& y) { std::lock_guard<std::mutex> l(g_mu); x = g_mx; y = g_my; }
bool mouse_down(int b) { std::lock_guard<std::mutex> l(g_mu); return b >= 1 && b <= 5 && g_buttons[b]; }

bool key_down_name(const char* key) {
    std::string n = key;
    if (n == "shift") return key_down_name("lshift") || key_down_name("rshift");
    int vk = vk_of(n);
    if (!vk || !g_hwnd || GetForegroundWindow() != g_hwnd) return false;
    return (GetAsyncKeyState(vk) & 0x8000) != 0;     // своя таблица импорта: захват на неё не влияет
}

// Работа в фоне (set_background_run) прячет от игры потерю фокуса — иначе вторая копия на этом ПК встаёт на паузу.
// Но тогда игра не знает, когда отдать и снова забрать мышь (DirectInput EXCLUSIVE|FOREGROUND, vital.dll
// SetCooperativeLevel(hwnd, 5) в 0x55050152; Acquire каждый кадр — 0x550511A0), и курсор уходил из окна. Пока окно
// действительно в фокусе и ввод у игры (не открыт свой интерфейс) — курсор удерживается в клиентской области
// (ClipCursor) и мышь игры забирается снова; фокус ушёл (Alt+Tab) или открыт интерфейс — отпускается.
void hold_cursor() {
    static bool clipped = false, logged = false;
    bool want = g_bg_run.load() && g_hwnd && !g_captured && GetForegroundWindow() == g_hwnd && !IsIconic(g_hwnd);
    if (!want) {
        if (clipped) { ClipCursor(nullptr); clipped = false; }
        return;
    }
    RECT rc;
    if (!GetClientRect(g_hwnd, &rc) || rc.right <= 0 || rc.bottom <= 0) return;
    MapWindowPoints(g_hwnd, nullptr, (POINT*)&rc, 2);
    ClipCursor(&rc);
    clipped = true;
    void* dev = mouse_device();
    HRESULT hr = (dev && o_acquire) ? o_acquire(dev) : S_OK;
    if (!logged) {
        logged = true;
        logf("ui: окно в фокусе — курсор удерживается в окне (работа в фоне), Acquire мыши игры: 0x%08lX", (unsigned long)hr);
    }
}

void dispatch_input() {
    hold_cursor();
    input_tick();
    std::vector<Ev> q;
    { std::lock_guard<std::mutex> l(g_mu); q.swap(g_queue); }
    LuaHost& h = LuaHost::get();
    for (const Ev& e : q) {
        switch (e.t) {
        case EV_MOVE:
            h.fire_event_args("mousemoved", [&e](lua_State* L) {
                lua_pushnumber(L, e.x); lua_pushnumber(L, e.y); lua_pushnumber(L, e.dx); lua_pushnumber(L, e.dy);
                lua_pushboolean(L, 0); return 5; });
            break;
        case EV_PRESS: case EV_RELEASE:
            h.fire_event_args(e.t == EV_PRESS ? "mousepressed" : "mousereleased", [&e](lua_State* L) {
                lua_pushnumber(L, e.x); lua_pushnumber(L, e.y); lua_pushinteger(L, e.button);
                lua_pushboolean(L, 0); lua_pushinteger(L, 1); return 5; });
            break;
        case EV_WHEEL:
            h.fire_event_args("wheelmoved", [&e](lua_State* L) { lua_pushnumber(L, e.dx); lua_pushnumber(L, e.dy); return 2; });
            break;
        case EV_KEYDOWN:
            if (e.rep && !g_key_repeat) break;
            h.fire_event_args("keypressed", [&e](lua_State* L) {
                lua_pushstring(L, e.s.c_str()); lua_pushstring(L, e.s.c_str()); lua_pushboolean(L, e.rep); return 3; });
            break;
        case EV_KEYUP:
            h.fire_event_args("keyreleased", [&e](lua_State* L) { lua_pushstring(L, e.s.c_str()); lua_pushstring(L, e.s.c_str()); return 2; });
            break;
        case EV_TEXT:
            h.fire_event_args("textinput", [&e](lua_State* L) { lua_pushstring(L, e.s.c_str()); return 1; });
            break;
        case EV_FOCUS:
            h.fire_event_args("focus", [&e](lua_State* L) { lua_pushboolean(L, e.button); return 1; });
            break;
        }
    }
}

// ===================================================================== love.mouse / love.keyboard
namespace {
int m_getPosition(lua_State* L) { float x, y; mouse_position(x, y); lua_pushnumber(L, x); lua_pushnumber(L, y); return 2; }
int m_getX(lua_State* L) { float x, y; mouse_position(x, y); lua_pushnumber(L, x); return 1; }
int m_getY(lua_State* L) { float x, y; mouse_position(x, y); lua_pushnumber(L, y); return 1; }
int m_isDown(lua_State* L) {
    int n = lua_gettop(L);
    for (int i = 1; i <= n; ++i) if (mouse_down((int)luaL_checkinteger(L, i))) { lua_pushboolean(L, 1); return 1; }
    lua_pushboolean(L, 0);
    return 1;
}
int m_setPosition(lua_State* L) {
    float x = (float)luaL_checknumber(L, 1), y = (float)luaL_checknumber(L, 2);
    if (!g_hwnd) return 0;
    RECT rc; GetClientRect(g_hwnd, &rc);
    POINT p = { (LONG)(x * rc.right / std::max(1, screen_width())), (LONG)(y * rc.bottom / std::max(1, screen_height())) };
    ClientToScreen(g_hwnd, &p);
    SetCursorPos(p.x, p.y);
    std::lock_guard<std::mutex> l(g_mu);
    g_mx = x; g_my = y;
    return 0;
}
int m_setVisible(lua_State* L) { set_cursor_visible(lua_toboolean(L, 1) != 0); return 0; }
int m_isVisible(lua_State* L) { lua_pushboolean(L, cursor_visible()); return 1; }
int m_setGrabbed(lua_State* L) { g_grabbed = lua_toboolean(L, 1) != 0; return 0; }
int m_isGrabbed(lua_State* L) { lua_pushboolean(L, g_grabbed); return 1; }
int m_false(lua_State* L) { lua_pushboolean(L, 0); return 1; }
int m_true(lua_State* L) { lua_pushboolean(L, 1); return 1; }
int m_noop(lua_State*) { return 0; }
int m_cursor(lua_State* L) {                       // newCursor / getSystemCursor: заглушка-объект
    lua_newtable(L);
    lua_pushvalue(L, 1); lua_setfield(L, -2, "name");
    return 1;
}

int k_isDown(lua_State* L) {
    int n = lua_gettop(L);
    for (int i = 1; i <= n; ++i) if (key_down_name(luaL_checkstring(L, i))) { lua_pushboolean(L, 1); return 1; }
    lua_pushboolean(L, 0);
    return 1;
}
int k_setKeyRepeat(lua_State* L) { g_key_repeat = lua_toboolean(L, 1) != 0; return 0; }
int k_hasKeyRepeat(lua_State* L) { lua_pushboolean(L, g_key_repeat); return 1; }
int k_setTextInput(lua_State* L) { g_text_input = lua_toboolean(L, 1) != 0; return 0; }
int k_hasTextInput(lua_State* L) { lua_pushboolean(L, g_text_input); return 1; }
int k_same(lua_State* L) { lua_pushvalue(L, 1); return 1; }
int k_isModifierActive(lua_State* L) {
    std::string m = luaL_checkstring(L, 1);
    int vk = m == "capslock" ? VK_CAPITAL : m == "numlock" ? VK_NUMLOCK : m == "scrolllock" ? VK_SCROLL : 0;
    lua_pushboolean(L, vk && (GetKeyState(vk) & 1));
    return 1;
}
} // namespace

void open_mouse_keyboard(lua_State* L) {
    static const luaL_Reg mouse[] = {
        { "getPosition", m_getPosition }, { "getX", m_getX }, { "getY", m_getY }, { "isDown", m_isDown },
        { "setPosition", m_setPosition }, { "setX", m_noop }, { "setY", m_noop },
        { "setVisible", m_setVisible }, { "isVisible", m_isVisible },
        { "setGrabbed", m_setGrabbed }, { "isGrabbed", m_isGrabbed },
        { "setRelativeMode", m_noop }, { "getRelativeMode", m_false },
        { "newCursor", m_cursor }, { "getSystemCursor", m_cursor }, { "setCursor", m_noop }, { "getCursor", m_noop },
        { "isCursorSupported", m_true }, { nullptr, nullptr } };
    static const luaL_Reg keyboard[] = {
        { "isDown", k_isDown }, { "isScancodeDown", k_isDown },
        { "setKeyRepeat", k_setKeyRepeat }, { "hasKeyRepeat", k_hasKeyRepeat },
        { "setTextInput", k_setTextInput }, { "hasTextInput", k_hasTextInput },
        { "getKeyFromScancode", k_same }, { "getScancodeFromKey", k_same },
        { "isModifierActive", k_isModifierActive }, { "hasScreenKeyboard", m_false }, { nullptr, nullptr } };
    lua_newtable(L); luaL_setfuncs(L, mouse, 0);    lua_setfield(L, -2, "mouse");
    lua_newtable(L); luaL_setfuncs(L, keyboard, 0); lua_setfield(L, -2, "keyboard");
}

} // namespace gfx
} // namespace bp
