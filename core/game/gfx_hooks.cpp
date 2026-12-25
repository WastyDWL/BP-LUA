// Хук IDirect3DDevice9::Present / Reset в игре. Адреса берём из таблицы методов временного устройства
// (все устройства одной реализации d3d9 делят таблицу; у игры это DXVK, способ проверен в CraftPoint).
#include "gfx.h"
#include "game_tex.h"
#include "log.h"
#include "platform.h"
#include "MinHook.h"
#include "mh_batch.h"

#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#include <d3d9.h>

#include <atomic>
#include <cstdio>
#include <mutex>
#include <string>
#include <vector>

namespace bp {
namespace gfx {
namespace {

typedef HRESULT (WINAPI *Present_t)(IDirect3DDevice9*, const RECT*, const RECT*, HWND, const RGNDATA*);
typedef HRESULT (WINAPI *Reset_t)(IDirect3DDevice9*, D3DPRESENT_PARAMETERS*);
typedef IDirect3D9* (WINAPI *Create9_t)(UINT);
typedef HRESULT (WINAPI *SetTexture_t)(IDirect3DDevice9*, DWORD, IDirect3DBaseTexture9*);

Present_t o_present = nullptr;
Reset_t   o_reset = nullptr;
SetTexture_t o_settex = nullptr;
void*     g_present_addr = nullptr;
void*     g_reset_addr = nullptr;
std::atomic<int> g_presents{ 0 };
HWND      g_window = nullptr;
void    (*g_present_tick)() = nullptr;

HWND find_game_window(IDirect3DDevice9* dev) {
    D3DDEVICE_CREATION_PARAMETERS cp = {};
    if (SUCCEEDED(dev->GetCreationParameters(&cp)) && cp.hFocusWindow) return cp.hFocusWindow;
    IDirect3DSwapChain9* sc = nullptr;
    if (SUCCEEDED(dev->GetSwapChain(0, &sc)) && sc) {
        D3DPRESENT_PARAMETERS pp = {};
        sc->GetPresentParameters(&pp);
        sc->Release();
        if (pp.hDeviceWindow) return pp.hDeviceWindow;
    }
    return nullptr;
}

// ---- снимок экрана: задний буфер -> системная память -> BMP (24 бита)
std::mutex g_shot_mu;
std::string g_shot_path;
void take_screenshot(IDirect3DDevice9* dev, const std::string& path) {
    IDirect3DSurface9* bb = nullptr;
    if (FAILED(dev->GetBackBuffer(0, 0, D3DBACKBUFFER_TYPE_MONO, &bb)) || !bb) { log_line("снимок: нет заднего буфера"); return; }
    D3DSURFACE_DESC d = {};
    bb->GetDesc(&d);
    IDirect3DSurface9* sys = nullptr;
    if (FAILED(dev->CreateOffscreenPlainSurface(d.Width, d.Height, d.Format, D3DPOOL_SYSTEMMEM, &sys, nullptr)) || !sys) {
        bb->Release(); log_line("снимок: не создать поверхность"); return;
    }
    if (FAILED(dev->GetRenderTargetData(bb, sys))) { sys->Release(); bb->Release(); log_line("снимок: GetRenderTargetData"); return; }
    D3DLOCKED_RECT lr = {};
    if (FAILED(sys->LockRect(&lr, nullptr, D3DLOCK_READONLY))) { sys->Release(); bb->Release(); return; }
    int w = (int)d.Width, h = (int)d.Height, row = (w * 3 + 3) & ~3;
    std::vector<unsigned char> px((size_t)row * h);
    bool x8 = d.Format == D3DFMT_X8R8G8B8 || d.Format == D3DFMT_A8R8G8B8;
    for (int y = 0; y < h && x8; ++y) {
        const uint32_t* src = (const uint32_t*)((const unsigned char*)lr.pBits + (size_t)y * lr.Pitch);
        unsigned char* dst = px.data() + (size_t)(h - 1 - y) * row;           // BMP снизу вверх
        for (int x = 0; x < w; ++x) { uint32_t c = src[x]; dst[x * 3] = (unsigned char)c; dst[x * 3 + 1] = (unsigned char)(c >> 8); dst[x * 3 + 2] = (unsigned char)(c >> 16); }
    }
    sys->UnlockRect(); sys->Release(); bb->Release();
    if (!x8) { logf("снимок: формат %d не поддержан", (int)d.Format); return; }
    FILE* f = fopen(path.c_str(), "wb");
    if (!f) { logf("снимок: не открыть %s", path.c_str()); return; }
    unsigned char hd[54] = { 'B', 'M' };
    uint32_t size = 54 + (uint32_t)px.size();
    auto put32 = [&](int o, uint32_t v) { hd[o] = (unsigned char)v; hd[o + 1] = (unsigned char)(v >> 8); hd[o + 2] = (unsigned char)(v >> 16); hd[o + 3] = (unsigned char)(v >> 24); };
    put32(2, size); put32(10, 54); put32(14, 40); put32(18, (uint32_t)w); put32(22, (uint32_t)h);
    hd[26] = 1; hd[28] = 24; put32(34, (uint32_t)px.size());
    fwrite(hd, 1, 54, f); fwrite(px.data(), 1, px.size(), f); fclose(f);
    logf("снимок: %s (%dx%d)", path.c_str(), w, h);
}

HRESULT WINAPI h_present(IDirect3DDevice9* dev, const RECT* src, const RECT* dst, HWND wnd, const RGNDATA* dirty) {
    int n = ++g_presents;
    if (n <= 2) logf("ui: Present #%d из потока %u", n, (unsigned)plat::thread_id());
    if (!g_window) {
        g_window = wnd ? wnd : find_game_window(dev);
        if (g_window) input_attach(g_window);
    }
    input_poll_game();
    gametex::on_present();
    if (g_present_tick) g_present_tick();
    render_overlay(dev);
    std::string shot;
    { std::lock_guard<std::mutex> l(g_shot_mu); shot.swap(g_shot_path); }
    if (!shot.empty()) take_screenshot(dev, shot);
    return o_present(dev, src, dst, wnd, dirty);
}

// Замены текстур модов (bp.texture.write): вместо текстуры движка выбрать свою
HRESULT WINAPI h_settex(IDirect3DDevice9* dev, DWORD stage, IDirect3DBaseTexture9* t) {
    return o_settex(dev, stage, gametex::substitute(t));
}

HRESULT WINAPI h_reset(IDirect3DDevice9* dev, D3DPRESENT_PARAMETERS* pp) {
    before_reset(dev);
    return o_reset(dev, pp);
}

LRESULT CALLBACK dummy_proc(HWND h, UINT m, WPARAM w, LPARAM l) { return DefWindowProcA(h, m, w, l); }

bool device_vtable(void**& vtbl_out) {
    HMODULE d3d = GetModuleHandleA("d3d9.dll");
    if (!d3d) d3d = LoadLibraryA("d3d9.dll");
    Create9_t create = d3d ? (Create9_t)GetProcAddress(d3d, "Direct3DCreate9") : nullptr;
    if (!create) { log_line("ui: d3d9.dll!Direct3DCreate9 не найдена"); return false; }

    WNDCLASSA wc = {};
    wc.lpfnWndProc = dummy_proc;
    wc.hInstance = GetModuleHandleA(nullptr);
    wc.lpszClassName = "bp_lua_d3d_probe";
    RegisterClassA(&wc);
    HWND hwnd = CreateWindowA(wc.lpszClassName, "", WS_OVERLAPPEDWINDOW, 0, 0, 64, 64, nullptr, nullptr, wc.hInstance, nullptr);
    if (!hwnd) { log_line("ui: не удалось создать окно для пробного устройства"); return false; }

    bool ok = false;
    IDirect3D9* d = create(D3D_SDK_VERSION);
    if (d) {
        D3DPRESENT_PARAMETERS pp = {};
        pp.Windowed = TRUE;
        pp.SwapEffect = D3DSWAPEFFECT_DISCARD;
        pp.BackBufferFormat = D3DFMT_UNKNOWN;
        pp.hDeviceWindow = hwnd;
        IDirect3DDevice9* dev = nullptr;
        HRESULT hr = d->CreateDevice(D3DADAPTER_DEFAULT, D3DDEVTYPE_HAL, hwnd,
                                     D3DCREATE_SOFTWARE_VERTEXPROCESSING | D3DCREATE_DISABLE_DRIVER_MANAGEMENT, &pp, &dev);
        if (FAILED(hr) || !dev)
            hr = d->CreateDevice(D3DADAPTER_DEFAULT, D3DDEVTYPE_NULLREF, hwnd, D3DCREATE_SOFTWARE_VERTEXPROCESSING, &pp, &dev);
        if (SUCCEEDED(hr) && dev) {
            void** vt = *(void***)dev;
            static void* copy[119];
            memcpy(copy, vt, sizeof(copy));
            vtbl_out = copy;
            ok = true;
            dev->Release();
        } else logf("ui: пробное устройство D3D9 не создано (hr=0x%08lx)", (unsigned long)hr);
        d->Release();
    }
    DestroyWindow(hwnd);
    UnregisterClassA(wc.lpszClassName, wc.hInstance);
    return ok;
}

} // namespace

void set_present_tick(void (*fn)()) { g_present_tick = fn; }
void request_screenshot(const char* path) { std::lock_guard<std::mutex> l(g_shot_mu); g_shot_path = path ? path : ""; }

void** g_vt = nullptr;
void* d3d_method(int index) { return (g_vt && index >= 0 && index < 119) ? g_vt[index] : nullptr; }

bool install_game_hooks() {
    void** vt = nullptr;
    if (!device_vtable(vt)) return false;
    g_vt = vt;
    g_reset_addr = vt[16];
    g_present_addr = vt[17];
    if (MH_CreateHook(g_present_addr, (void*)&h_present, (void**)&o_present) != MH_OK ||
        bp::mh::enable(g_present_addr) != MH_OK) { log_line("ui: хук Present не установлен"); return false; }
    if (MH_CreateHook(g_reset_addr, (void*)&h_reset, (void**)&o_reset) == MH_OK) bp::mh::enable(g_reset_addr);
    if (MH_CreateHook(vt[65], (void*)&h_settex, (void**)&o_settex) != MH_OK || bp::mh::enable(vt[65]) != MH_OK)
        log_line("ui: хук SetTexture не установлен — замены текстур (bp.texture.write) не будут видны");
    logf("ui: хук Present установлен (%p), Reset (%p)", g_present_addr, g_reset_addr);
    return true;
}

} // namespace gfx
} // namespace bp
