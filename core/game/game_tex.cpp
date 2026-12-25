// Текстуры движка игры (DX8RENDER) для Lua: найти по имени файла, прочитать пиксели, записать свои, вернуть.
//
// Текстуры HUD, окон и мира — материалы DX8RENDER (materials\HUD\MENUDETAIL.MAT: Texture1_Name hud\menudetail.tga).
//   число материалов — [Render_GetMaterialId+1], указатели — [T + 4·i] (Render_GetTextureInfo+8), отсортированы
//   по имени (+8 char* имя материала, +0xC путь .MAT); имя файла первой текстуры — указатель внутри заголовка
//   (у типа 2 — по +0x1D); индекс D3D-текстуры — u16 [I + 0xC·i] (Render_GetTextureInfo+0x17);
//   объект текстуры движка — [D + 4·индекс] (Render_GetTextureInfo, инструкция «8B 0C 95 D»): свой класс
//   DX8RENDER (vtable в DX8RENDER, [vt+0x24] — подгрузить), +4 — полная IDirect3DTexture9* (подгружается при
//   первом показе и выгружается, когда долго не нужна; может быть 0), +8 — уменьшенная копия на время подгрузки,
//   +0xC — имя. Поэтому запись идёт в обе текстуры, а после выгрузки/подгрузки её надо повторить
//   (gametex.stamp меняется; bp.texture.keep делает это сам).
// Замена: ядро создаёт свою текстуру (A8R8G8B8, полный набор mip, размер картинки мода) на устройстве игры и
// подставляет её в IDirect3DDevice9::SetTexture вместо текстур слота (полной и уменьшенной). Память и объекты
// движка не меняются; после выгрузки/подгрузки текстуры движком подстановка переходит на новые указатели сама
// (проверка в Present). Прямая запись в текстуру игры (LockRect) под DXVK на экран не попадала.
// При перезагрузке скриптов ядро снимает все замены.
#include "game_tex.h"
#include "gfx.h"
#include "log.h"
#include "material_layout.h"
#include "safe_string.h"

#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#include <d3d9.h>

#include <algorithm>
#include <cstring>
#include <atomic>
#include <map>
#include <unordered_map>
#include <string>
#include <vector>

#include "lua.h"
#include "lauxlib.h"

namespace bp {
namespace gametex {
namespace {

uint32_t g_cnt_addr = 0, g_mat_tab = 0, g_idx_tab = 0, g_d3d_tab = 0;
bool g_tables = false;

// ---------------------------------------------------------------- безопасный доступ
bool rd(uint32_t a, void* out, size_t n) { return plat::safe_read((uintptr_t)a,out,n); }
bool rd_cstr(uint32_t a,char* out,size_t cap){return plat::read_cstr((uintptr_t)a,out,cap);}
bool seh_type(IDirect3DBaseTexture9* t, D3DRESOURCETYPE& out) {
    __try { out = t->GetType(); return true; } __except (EXCEPTION_EXECUTE_HANDLER) { return false; }
}
bool seh_levels(IDirect3DTexture9* t, DWORD& out) {
    __try { out = t->GetLevelCount(); return true; } __except (EXCEPTION_EXECUTE_HANDLER) { return false; }
}
bool seh_desc(IDirect3DTexture9* t, UINT lvl, D3DSURFACE_DESC* d) {
    __try { return SUCCEEDED(t->GetLevelDesc(lvl, d)); } __except (EXCEPTION_EXECUTE_HANDLER) { return false; }
}
bool seh_lock(IDirect3DTexture9* t, UINT lvl, D3DLOCKED_RECT* lr, DWORD flags) {
    __try { return SUCCEEDED(t->LockRect(lvl, lr, nullptr, flags)); } __except (EXCEPTION_EXECUTE_HANDLER) { return false; }
}
void seh_unlock(IDirect3DTexture9* t, UINT lvl) {
    __try { t->UnlockRect(lvl); } __except (EXCEPTION_EXECUTE_HANDLER) {}
}
bool seh_copy(void* dst, const void* src, size_t n) {
    __try { memcpy(dst, src, n); return true; } __except (EXCEPTION_EXECUTE_HANDLER) { return false; }
}
bool seh_device(IDirect3DTexture9* t, IDirect3DDevice9** dev) {
    __try { return SUCCEEDED(t->GetDevice(dev)); } __except (EXCEPTION_EXECUTE_HANDLER) { return false; }
}
bool seh_update(IDirect3DDevice9* dev, IDirect3DTexture9* src, IDirect3DTexture9* dst) {
    __try { return SUCCEEDED(dev->UpdateTexture(src, dst)); } __except (EXCEPTION_EXECUTE_HANDLER) { return false; }
}

bool find_tables() {
    if (g_tables) return true;
    HMODULE dx = GetModuleHandleA("DX8RENDER.DLL");
    if (!dx) return false;
    uint8_t* gti = (uint8_t*)GetProcAddress(dx, "Render_GetTextureInfo");
    uint8_t* gmi = (uint8_t*)GetProcAddress(dx, "Render_GetMaterialId");
    uint8_t code[0x80], c2[5];
    if (!gti || !gmi || !rd((uint32_t)(uintptr_t)gti, code, sizeof(code)) || !rd((uint32_t)(uintptr_t)gmi, c2, 5)) return false;
    if (!(code[5] == 0x8B && code[6] == 0x34 && code[7] == 0x8D) ||
        !(code[0x13] == 0x0F && code[0x14] == 0xB7 && code[0x15] == 0x94 && code[0x16] == 0x00) || c2[0] != 0xA1) {
        log_line("bp.texture: DX8RENDER другой сборки — таблицы текстур не найдены");
        return false;
    }
    memcpy(&g_mat_tab, code + 8, 4);
    memcpy(&g_idx_tab, code + 0x17, 4);
    for (int i = 0x40; i < 0x78; ++i)
        if (code[i] == 0x8B && code[i + 1] == 0x0C && code[i + 2] == 0x95) { memcpy(&g_d3d_tab, code + i + 3, 4); break; }
    memcpy(&g_cnt_addr, c2 + 1, 4);
    g_tables = g_d3d_tab != 0;
    if (g_tables) logf("bp.texture: материалы %08X, индексы %08X, текстуры %08X", g_mat_tab, g_idx_tab, g_d3d_tab);
    return g_tables;
}

uint32_t mat_count() { uint32_t n = 0; rd(g_cnt_addr, &n, 4); return n > 100000 ? 0 : n; }

std::string lower_path(std::string s) {
    for (auto& c : s) { if (c == '/') c = '\\'; c = (char)tolower((unsigned char)c); }
    return s;
}
bool is_image_name(const std::string& s) {
    if (s.size() < 5) return false;
    std::string e = lower_path(s.substr(s.size() - 4));
    return e == ".tga" || e == ".dds" || e == ".bmp" || e == ".png" || e == ".jpg";
}

struct Mat { uint32_t index; std::string name, file; int slot; unsigned layer=1; uint8_t type=0; };
bool read_mat_layer(uint32_t i, unsigned layer, Mat& m) {
    uint32_t p=0;
    if (!rd(g_mat_tab + i*4, &p, 4) || !p || p>0xffffffffu-0xc4u) return false;
    uint8_t type=0; uint32_t np=0;
    if (!rd(p,&type,1) || !rd(p+8,&np,4)) return false;
    uint32_t dynamic_count=0; uint8_t second=0;
    if (type==7 && !rd(p+0x1c,&dynamic_count,4)) return false;
    if (type==0 && !rd(p+0x1c,&second,1)) return false;
    if (layer>=texture_layer_count(type,dynamic_count,second!=0)) return false;
    char buf[264];
    m.index=i; m.layer=layer+1; m.type=type;
    m.name=rd_cstr(np,buf,sizeof(buf))?buf:"";m.file.clear();m.slot=-1;
    const int off=texture_layer_offset(type,layer);
    uint32_t fp=0;
    if (off>=0 && rd(p+uint32_t(off),&fp,4) && rd_cstr(fp,buf,sizeof(buf)) && is_image_name(buf) && !strchr(buf,':')) m.file=buf;
    // The dynamic terrain layer array has 32 u16 slots allocated by
    // sub_6101B1C0. Never reinterpret its auxiliary mask index as a layer.
    const uint32_t row=g_idx_tab+i*0xc;
    uint16_t slot=0xffff;
    if(type==7){
        uint32_t layers=0;
        if(rd(row+8,&layers,4) && layers && layers<=0xffffffffu-64u)
            rd(layers+layer*2,&slot,2);
    }else{
        rd(row+layer*2,&slot,2);
    }
    if(slot!=0xffff)m.slot=slot;
    return true;
}
bool read_mat(uint32_t i, Mat& m) { return read_mat_layer(i,0,m); }

bool in_module(HMODULE m, uint32_t a) {
    if (!m) return false;
    auto* dos = (IMAGE_DOS_HEADER*)m;
    auto* nt = (IMAGE_NT_HEADERS*)((uint8_t*)m + dos->e_lfanew);
    uint32_t b = (uint32_t)(uintptr_t)m;
    return a >= b && a < b + nt->OptionalHeader.SizeOfImage;
}
// Текстуры D3D объекта движка в слоте: [0] — полная (+4), [1] — уменьшенная (+8); нет — nullptr
struct Pair { IDirect3DTexture9* t[2] = { nullptr, nullptr }; };
Pair tex_pair(int slot) {
    Pair r;
    if (slot < 0) return r;
    HMODULE dx = GetModuleHandleA("DX8RENDER.DLL");
    uint32_t obj = 0, vt = 0;
    if (!rd(g_d3d_tab + slot * 4, &obj, 4) || !obj || !rd(obj, &vt, 4) || !in_module(dx, vt)) return r;
    for (int k = 0; k < 2; ++k) {
        uint32_t p = 0, pvt = 0;
        if (!rd(obj + 4 + 4 * k, &p, 4) || !p || !rd(p, &pvt, 4) || in_module(dx, pvt)) continue;
        D3DRESOURCETYPE t;
        if (seh_type((IDirect3DBaseTexture9*)(uintptr_t)p, t) && t == D3DRTYPE_TEXTURE) r.t[k] = (IDirect3DTexture9*)(uintptr_t)p;
    }
    return r;
}
IDirect3DTexture9* tex_of(int slot) { Pair p = tex_pair(slot); return p.t[0] ? p.t[0] : p.t[1]; }

const char* fmt_name(D3DFORMAT f) {
    switch ((DWORD)f) {
        case D3DFMT_A8R8G8B8: return "A8R8G8B8"; case D3DFMT_X8R8G8B8: return "X8R8G8B8";
        case D3DFMT_R5G6B5: return "R5G6B5"; case D3DFMT_X1R5G5B5: return "X1R5G5B5";
        case D3DFMT_A1R5G5B5: return "A1R5G5B5"; case D3DFMT_A4R4G4B4: return "A4R4G4B4";
        case D3DFMT_DXT1: return "DXT1"; case D3DFMT_DXT2: return "DXT2"; case D3DFMT_DXT3: return "DXT3";
        case D3DFMT_DXT4: return "DXT4"; case D3DFMT_DXT5: return "DXT5";
    }
    return "?";
}
bool is_dxt(D3DFORMAT f) { return f == D3DFMT_DXT1 || f == D3DFMT_DXT2 || f == D3DFMT_DXT3 || f == D3DFMT_DXT4 || f == D3DFMT_DXT5; }
int px_bytes(D3DFORMAT f) {
    switch ((DWORD)f) {
        case D3DFMT_A8R8G8B8: case D3DFMT_X8R8G8B8: return 4;
        case D3DFMT_R5G6B5: case D3DFMT_X1R5G5B5: case D3DFMT_A1R5G5B5: case D3DFMT_A4R4G4B4: return 2;
    }
    return 0;
}
bool supported(D3DFORMAT f) { return px_bytes(f) || is_dxt(f); }
size_t level_rows(D3DFORMAT f, UINT h) { return is_dxt(f) ? (h + 3) / 4 : h; }
size_t row_bytes(D3DFORMAT f, UINT w) {
    if (is_dxt(f)) return ((w + 3) / 4) * (f == D3DFMT_DXT1 ? 8 : 16);
    return (size_t)w * px_bytes(f);
}

// ---------------------------------------------------------------- пиксели <-> формат
uint32_t argb(int a, int r, int g, int b) { return ((uint32_t)a << 24) | ((uint32_t)r << 16) | ((uint32_t)g << 8) | (uint32_t)b; }
uint32_t c565(uint16_t c) { int r = (c >> 11) & 31, g = (c >> 5) & 63, b = c & 31; return argb(255, (r << 3) | (r >> 2), (g << 2) | (g >> 4), (b << 3) | (b >> 2)); }
uint16_t to565(int r, int g, int b) { return (uint16_t)(((r * 31 + 127) / 255) << 11 | ((g * 63 + 127) / 255) << 5 | ((b * 31 + 127) / 255)); }

void decode_dxt(D3DFORMAT f, const uint8_t* blk, uint32_t out[16]) {
    const uint8_t* cb = (f == D3DFMT_DXT1) ? blk : blk + 8;
    uint16_t c0 = (uint16_t)(cb[0] | cb[1] << 8), c1 = (uint16_t)(cb[2] | cb[3] << 8);
    uint32_t p[4]; p[0] = c565(c0); p[1] = c565(c1);
    auto ch = [](uint32_t c, int s) { return (int)((c >> s) & 255); };
    if (c0 > c1 || f != D3DFMT_DXT1) {
        p[2] = argb(255, (2 * ch(p[0], 16) + ch(p[1], 16)) / 3, (2 * ch(p[0], 8) + ch(p[1], 8)) / 3, (2 * ch(p[0], 0) + ch(p[1], 0)) / 3);
        p[3] = argb(255, (ch(p[0], 16) + 2 * ch(p[1], 16)) / 3, (ch(p[0], 8) + 2 * ch(p[1], 8)) / 3, (ch(p[0], 0) + 2 * ch(p[1], 0)) / 3);
    } else {
        p[2] = argb(255, (ch(p[0], 16) + ch(p[1], 16)) / 2, (ch(p[0], 8) + ch(p[1], 8)) / 2, (ch(p[0], 0) + ch(p[1], 0)) / 2);
        p[3] = 0;
    }
    uint32_t bits = cb[4] | cb[5] << 8 | cb[6] << 16 | (uint32_t)cb[7] << 24;
    for (int i = 0; i < 16; ++i) out[i] = p[(bits >> (2 * i)) & 3];
    if (f == D3DFMT_DXT2 || f == D3DFMT_DXT3) {
        for (int i = 0; i < 16; ++i) { int a = (blk[i / 2] >> ((i & 1) * 4)) & 15; out[i] = (out[i] & 0xFFFFFF) | ((uint32_t)(a * 17) << 24); }
    } else if (f == D3DFMT_DXT4 || f == D3DFMT_DXT5) {
        int a0 = blk[0], a1 = blk[1], al[8];
        al[0] = a0; al[1] = a1;
        if (a0 > a1) for (int k = 1; k < 7; ++k) al[k + 1] = ((7 - k) * a0 + k * a1) / 7;
        else { for (int k = 1; k < 5; ++k) al[k + 1] = ((5 - k) * a0 + k * a1) / 5; al[6] = 0; al[7] = 255; }
        uint64_t ab = 0;
        for (int k = 0; k < 6; ++k) ab |= (uint64_t)blk[2 + k] << (8 * k);
        for (int i = 0; i < 16; ++i) out[i] = (out[i] & 0xFFFFFF) | ((uint32_t)al[(ab >> (3 * i)) & 7] << 24);
    }
}

void encode_dxt(D3DFORMAT f, const uint32_t in[16], uint8_t* blk) {
    auto A = [&](int i) { return (int)(in[i] >> 24); };
    auto R = [&](int i) { return (int)((in[i] >> 16) & 255); };
    auto G = [&](int i) { return (int)((in[i] >> 8) & 255); };
    auto B = [&](int i) { return (int)(in[i] & 255); };
    bool punch = false;
    if (f == D3DFMT_DXT1) for (int i = 0; i < 16; ++i) if (A(i) < 128) punch = true;
    int mn[3] = { 255, 255, 255 }, mx[3] = { 0, 0, 0 };
    for (int i = 0; i < 16; ++i) {
        if (punch && A(i) < 128) continue;
        int c[3] = { R(i), G(i), B(i) };
        for (int k = 0; k < 3; ++k) { mn[k] = std::min(mn[k], c[k]); mx[k] = std::max(mx[k], c[k]); }
    }
    if (mn[0] > mx[0]) { mn[0] = mn[1] = mn[2] = mx[0] = mx[1] = mx[2] = 0; }
    for (int k = 0; k < 3; ++k) { int in_ = (mx[k] - mn[k]) / 16; mn[k] = std::min(255, mn[k] + in_); mx[k] = std::max(0, mx[k] - in_); }
    uint16_t c0 = to565(mx[0], mx[1], mx[2]), c1 = to565(mn[0], mn[1], mn[2]);
    if (punch) { if (c0 > c1) std::swap(c0, c1); }          // c0 <= c1: 3 цвета + прозрачный
    else if (c0 < c1) std::swap(c0, c1);
    uint32_t p0 = c565(c0), p1 = c565(c1), pal[4];
    auto ch = [](uint32_t c, int s) { return (int)((c >> s) & 255); };
    pal[0] = p0; pal[1] = p1;
    if (!punch && c0 != c1) {
        pal[2] = argb(255, (2 * ch(p0, 16) + ch(p1, 16)) / 3, (2 * ch(p0, 8) + ch(p1, 8)) / 3, (2 * ch(p0, 0) + ch(p1, 0)) / 3);
        pal[3] = argb(255, (ch(p0, 16) + 2 * ch(p1, 16)) / 3, (ch(p0, 8) + 2 * ch(p1, 8)) / 3, (ch(p0, 0) + 2 * ch(p1, 0)) / 3);
    } else {
        pal[2] = argb(255, (ch(p0, 16) + ch(p1, 16)) / 2, (ch(p0, 8) + ch(p1, 8)) / 2, (ch(p0, 0) + ch(p1, 0)) / 2);
        pal[3] = 0;
    }
    uint32_t bits = 0;
    int ncol = (!punch && c0 != c1) ? 4 : 3;
    for (int i = 0; i < 16; ++i) {
        int best = 0;
        if (punch && A(i) < 128) best = 3;
        else {
            int bd = 1 << 30;
            for (int k = 0; k < ncol; ++k) {
                int dr = R(i) - ch(pal[k], 16), dg = G(i) - ch(pal[k], 8), db = B(i) - ch(pal[k], 0);
                int d = dr * dr + dg * dg + db * db;
                if (d < bd) { bd = d; best = k; }
            }
        }
        bits |= (uint32_t)best << (2 * i);
    }
    uint8_t* cb = (f == D3DFMT_DXT1) ? blk : blk + 8;
    cb[0] = (uint8_t)c0; cb[1] = (uint8_t)(c0 >> 8); cb[2] = (uint8_t)c1; cb[3] = (uint8_t)(c1 >> 8);
    cb[4] = (uint8_t)bits; cb[5] = (uint8_t)(bits >> 8); cb[6] = (uint8_t)(bits >> 16); cb[7] = (uint8_t)(bits >> 24);
    if (f == D3DFMT_DXT2 || f == D3DFMT_DXT3) {
        for (int i = 0; i < 8; ++i) blk[i] = (uint8_t)(((A(2 * i) + 8) / 17) | (((A(2 * i + 1) + 8) / 17) << 4));
    } else if (f == D3DFMT_DXT4 || f == D3DFMT_DXT5) {
        int a0 = 0, a1 = 255;
        for (int i = 0; i < 16; ++i) { a0 = std::max(a0, A(i)); a1 = std::min(a1, A(i)); }
        int al[8]; al[0] = a0; al[1] = a1;
        if (a0 > a1) for (int k = 1; k < 7; ++k) al[k + 1] = ((7 - k) * a0 + k * a1) / 7;
        else for (int k = 2; k < 8; ++k) al[k] = a0;
        uint64_t ab = 0;
        for (int i = 0; i < 16; ++i) {
            int best = 0, bd = 1 << 30;
            for (int k = 0; k < 8; ++k) { int d = abs(A(i) - al[k]); if (d < bd) { bd = d; best = k; } }
            ab |= (uint64_t)best << (3 * i);
        }
        blk[0] = (uint8_t)a0; blk[1] = (uint8_t)a1;
        for (int k = 0; k < 6; ++k) blk[2 + k] = (uint8_t)(ab >> (8 * k));
    }
}

uint32_t px_decode(D3DFORMAT f, const uint8_t* p) {
    uint16_t v = (uint16_t)(p[0] | p[1] << 8);
    switch ((DWORD)f) {
        case D3DFMT_A8R8G8B8: { uint32_t c; memcpy(&c, p, 4); return c; }
        case D3DFMT_X8R8G8B8: { uint32_t c; memcpy(&c, p, 4); return c | 0xFF000000u; }
        case D3DFMT_R5G6B5: return c565(v);
        case D3DFMT_X1R5G5B5: case D3DFMT_A1R5G5B5: {
            int r = (v >> 10) & 31, g = (v >> 5) & 31, b = v & 31;
            int a = (f == D3DFMT_A1R5G5B5) ? ((v & 0x8000) ? 255 : 0) : 255;
            return argb(a, (r << 3) | (r >> 2), (g << 3) | (g >> 2), (b << 3) | (b >> 2));
        }
        case D3DFMT_A4R4G4B4: return argb(((v >> 12) & 15) * 17, ((v >> 8) & 15) * 17, ((v >> 4) & 15) * 17, (v & 15) * 17);
    }
    return 0;
}
void px_encode(D3DFORMAT f, uint32_t c, uint8_t* p) {
    int a = c >> 24, r = (c >> 16) & 255, g = (c >> 8) & 255, b = c & 255;
    uint16_t v = 0;
    switch ((DWORD)f) {
        case D3DFMT_A8R8G8B8: case D3DFMT_X8R8G8B8: memcpy(p, &c, 4); return;
        case D3DFMT_R5G6B5: v = to565(r, g, b); break;
        case D3DFMT_X1R5G5B5: case D3DFMT_A1R5G5B5:
            v = (uint16_t)(((a >= 128 ? 1 : 0) << 15) | ((r * 31 + 127) / 255) << 10 | ((g * 31 + 127) / 255) << 5 | ((b * 31 + 127) / 255)); break;
        case D3DFMT_A4R4G4B4: v = (uint16_t)(((a + 8) / 17) << 12 | ((r + 8) / 17) << 8 | ((g + 8) / 17) << 4 | ((b + 8) / 17)); break;
    }
    p[0] = (uint8_t)v; p[1] = (uint8_t)(v >> 8);
}

// уровень в пиксели (из заблокированной памяти) и обратно
void decode_level(D3DFORMAT f, const uint8_t* bits, int pitch, UINT w, UINT h, std::vector<uint32_t>& out) {
    out.assign((size_t)w * h, 0);
    if (is_dxt(f)) {
        int bs = f == D3DFMT_DXT1 ? 8 : 16;
        for (UINT by = 0; by < (h + 3) / 4; ++by)
            for (UINT bx = 0; bx < (w + 3) / 4; ++bx) {
                uint32_t blk[16];
                decode_dxt(f, bits + (size_t)by * pitch + (size_t)bx * bs, blk);
                for (int i = 0; i < 16; ++i) {
                    UINT x = bx * 4 + (i & 3), y = by * 4 + (i >> 2);
                    if (x < w && y < h) out[(size_t)y * w + x] = blk[i];
                }
            }
        return;
    }
    int pb = px_bytes(f);
    for (UINT y = 0; y < h; ++y)
        for (UINT x = 0; x < w; ++x) out[(size_t)y * w + x] = px_decode(f, bits + (size_t)y * pitch + (size_t)x * pb);
}
void encode_level(D3DFORMAT f, const std::vector<uint32_t>& px, UINT w, UINT h, std::vector<uint8_t>& rows, size_t& rb) {
    rb = row_bytes(f, w);
    rows.assign(rb * level_rows(f, h), 0);
    if (is_dxt(f)) {
        int bs = f == D3DFMT_DXT1 ? 8 : 16;
        for (UINT by = 0; by < (h + 3) / 4; ++by)
            for (UINT bx = 0; bx < (w + 3) / 4; ++bx) {
                uint32_t blk[16];
                for (int i = 0; i < 16; ++i) {
                    UINT x = std::min(w - 1, bx * 4 + (i & 3)), y = std::min(h - 1, by * 4 + (i >> 2));
                    blk[i] = px[(size_t)y * w + x];
                }
                encode_dxt(f, blk, rows.data() + (size_t)by * rb + (size_t)bx * bs);
            }
        return;
    }
    int pb = px_bytes(f);
    for (UINT y = 0; y < h; ++y)
        for (UINT x = 0; x < w; ++x) px_encode(f, px[(size_t)y * w + x], rows.data() + (size_t)y * rb + (size_t)x * pb);
}
// вдвое меньше (среднее 2×2)
void half(const std::vector<uint32_t>& src, UINT w, UINT h, std::vector<uint32_t>& dst, UINT& nw, UINT& nh) {
    nw = std::max(1u, w / 2); nh = std::max(1u, h / 2);
    dst.assign((size_t)nw * nh, 0);
    for (UINT y = 0; y < nh; ++y)
        for (UINT x = 0; x < nw; ++x) {
            int s[4] = { 0, 0, 0, 0 }, n = 0;
            for (UINT dy = 0; dy < 2; ++dy) for (UINT dx = 0; dx < 2; ++dx) {
                UINT sx = std::min(w - 1, x * 2 + dx), sy = std::min(h - 1, y * 2 + dy);
                uint32_t c = src[(size_t)sy * w + sx];
                for (int k = 0; k < 4; ++k) s[k] += (c >> (8 * k)) & 255;
                ++n;
            }
            uint32_t c = 0;
            for (int k = 0; k < 4; ++k) c |= (uint32_t)(s[k] / n) << (8 * k);
            dst[(size_t)y * nw + x] = c;
        }
}
// масштаб под размер текстуры (билинейно), если ImageData другого размера
void resize(const uint32_t* src, int sw, int sh, UINT w, UINT h, std::vector<uint32_t>& out) {
    out.assign((size_t)w * h, 0);
    for (UINT y = 0; y < h; ++y)
        for (UINT x = 0; x < w; ++x) {
            float fx = (x + 0.5f) * sw / w - 0.5f, fy = (y + 0.5f) * sh / h - 0.5f;
            int x0 = std::max(0, std::min(sw - 1, (int)fx)), y0 = std::max(0, std::min(sh - 1, (int)fy));
            int x1 = std::min(sw - 1, x0 + 1), y1 = std::min(sh - 1, y0 + 1);
            float tx = std::max(0.0f, std::min(1.0f, fx - x0)), ty = std::max(0.0f, std::min(1.0f, fy - y0));
            uint32_t c = 0;
            for (int k = 0; k < 4; ++k) {
                auto C = [&](int xx, int yy) { return (float)((src[(size_t)yy * sw + xx] >> (8 * k)) & 255); };
                float v = (C(x0, y0) * (1 - tx) + C(x1, y0) * tx) * (1 - ty) + (C(x0, y1) * (1 - tx) + C(x1, y1) * tx) * ty;
                c |= (uint32_t)std::max(0, std::min(255, (int)(v + 0.5f))) << (8 * k);
            }
            out[(size_t)y * w + x] = c;
        }
}

// ---------------------------------------------------------------- замены (подстановка в SetTexture)
struct Repl {
    IDirect3DTexture9* tex = nullptr;    // наша текстура
    uintptr_t orig[2] = { 0, 0 };        // текстуры движка, вместо которых она идёт (полная, уменьшенная)
    uint32_t raw[2] = { 0, 0 };          // сырые [obj+4], [obj+8] на момент привязки — для быстрой проверки
    std::atomic<uint32_t> hits{ 0 };
};
SRWLOCK g_lock = SRWLOCK_INIT;
std::map<int, Repl*> g_repl;                               // слот -> замена
std::unordered_map<uintptr_t, Repl*> g_by_orig;           // текстура движка -> замена
std::atomic<int> g_repl_n{ 0 };
std::map<uintptr_t, Repl*> g_ptr_repl;                    // замены по указателю текстуры (из трассировки)

// Трассировка: какие текстуры игра выбирает (SetTexture) за N кадров
std::atomic<int> g_trace_frames{ 0 };
SRWLOCK g_trace_lock = SRWLOCK_INIT;
std::unordered_map<uintptr_t, uint32_t> g_trace;          // текстура -> сколько раз выбрана
std::vector<uintptr_t> g_trace_order;                     // порядок первого появления (порядок рисования)
std::unordered_map<uintptr_t, bool> g_seen;               // текстуры из последней трассировки — им можно верить

void raw_ptrs(int slot, uint32_t out[2]) {
    out[0] = out[1] = 0;
    uint32_t obj = 0;
    if (rd(g_d3d_tab + slot * 4, &obj, 4) && obj) rd(obj + 4, out, 8);
}
// Привязать замену к текущим текстурам слота (под эксклюзивной блокировкой)
void bind_locked(int slot, Repl* r) {
    for (auto o : r->orig) if (o) g_by_orig.erase(o);
    Pair pr = tex_pair(slot);
    raw_ptrs(slot, r->raw);
    for (int k = 0; k < 2; ++k) {
        r->orig[k] = (uintptr_t)pr.t[k];
        if (r->orig[k]) g_by_orig[r->orig[k]] = r;
    }
}
void free_repl(Repl* r) {
    if (r->tex) { __try { r->tex->Release(); } __except (EXCEPTION_EXECUTE_HANDLER) {} }
    delete r;
}
// Своя текстура A8R8G8B8 с полным набором mip из картинки мода
IDirect3DTexture9* make_texture(IDirect3DDevice9* dev, const uint32_t* src, int sw, int sh, std::string& err) {
    IDirect3DTexture9* t = nullptr;
    if (FAILED(dev->CreateTexture((UINT)sw, (UINT)sh, 0, 0, D3DFMT_A8R8G8B8, D3DPOOL_MANAGED, &t, nullptr)) || !t) {
        err = "CreateTexture не удался";
        return nullptr;
    }
    std::vector<uint32_t> px(src, src + (size_t)sw * sh);
    UINT w = (UINT)sw, h = (UINT)sh;
    DWORD n = t->GetLevelCount();
    for (DWORD l = 0; l < n; ++l) {
        std::vector<uint8_t> rows; size_t rb = 0;
        encode_level(D3DFMT_A8R8G8B8, px, w, h, rows, rb);
        D3DLOCKED_RECT lr;
        if (FAILED(t->LockRect(l, &lr, nullptr, 0))) { t->Release(); err = "LockRect своей текстуры не удался"; return nullptr; }
        for (UINT y = 0; y < h; ++y) memcpy((uint8_t*)lr.pBits + y * lr.Pitch, rows.data() + y * rb, rb);
        t->UnlockRect(l);
        std::vector<uint32_t> next; UINT nw, nh;
        half(px, w, h, next, nw, nh);
        px.swap(next); w = nw; h = nh;
    }
    return t;
}

// Текстура в видеопамяти (DEFAULT): копия через render target -> системная память
bool read_gpu(IDirect3DTexture9* t, UINT w, UINT h, std::vector<uint32_t>& px, std::string& err) {
    IDirect3DDevice9* dev = nullptr;
    if (!seh_device(t, &dev) || !dev) { err = "нет устройства"; return false; }
    IDirect3DSurface9 *src = nullptr, *rt = nullptr, *sys = nullptr;
    bool ok = SUCCEEDED(t->GetSurfaceLevel(0, &src)) &&
              SUCCEEDED(dev->CreateRenderTarget(w, h, D3DFMT_A8R8G8B8, D3DMULTISAMPLE_NONE, 0, FALSE, &rt, nullptr)) &&
              SUCCEEDED(dev->CreateOffscreenPlainSurface(w, h, D3DFMT_A8R8G8B8, D3DPOOL_SYSTEMMEM, &sys, nullptr)) &&
              SUCCEEDED(dev->StretchRect(src, nullptr, rt, nullptr, D3DTEXF_NONE)) &&
              SUCCEEDED(dev->GetRenderTargetData(rt, sys));
    D3DLOCKED_RECT lr;
    if (ok && SUCCEEDED(sys->LockRect(&lr, nullptr, D3DLOCK_READONLY))) {
        decode_level(D3DFMT_A8R8G8B8, (const uint8_t*)lr.pBits, lr.Pitch, w, h, px);
        sys->UnlockRect();
    } else ok = false;
    if (sys) sys->Release();
    if (rt) rt->Release();
    if (src) src->Release();
    dev->Release();
    if (!ok) err = "текстура в видеопамяти, прочитать не удалось";
    return ok;
}
bool read_level0(IDirect3DTexture9* t, D3DFORMAT f, UINT w, UINT h, std::vector<uint32_t>& px, std::string& err) {
    D3DLOCKED_RECT lr;
    if (!seh_lock(t, 0, &lr, D3DLOCK_READONLY)) return read_gpu(t, w, h, px, err);
    std::vector<uint8_t> copy(level_rows(f, h) * (size_t)lr.Pitch);
    bool ok = seh_copy(copy.data(), lr.pBits, copy.size());
    seh_unlock(t, 0);
    if (!ok) { err = "ошибка чтения текстуры"; return false; }
    decode_level(f, copy.data(), lr.Pitch, w, h, px);
    return true;
}
// ---------------------------------------------------------------- Lua
IDirect3DTexture9* check_slot(lua_State* L, int i, D3DSURFACE_DESC& d) {
    if (!find_tables()) { luaL_error(L, "bp.texture: таблицы текстур движка не найдены (нет игры или другая сборка)"); return nullptr; }
    int slot = (int)luaL_checkinteger(L, i);
    IDirect3DTexture9* t = tex_of(slot);
    if (!t || !seh_desc(t, 0, &d)) { luaL_error(L, "bp.texture: слот %d — текстура не загружена или не 2D", slot); return nullptr; }
    return t;
}

void push_mat(lua_State* L, const Mat& m) {
    lua_createtable(L, 0, 8);
    lua_pushinteger(L, m.index); lua_setfield(L, -2, "material");
    lua_pushinteger(L, m.layer); lua_setfield(L, -2, "layer");
    lua_pushinteger(L, m.type); lua_setfield(L, -2, "material_type");
    lua_pushstring(L, m.name.c_str()); lua_setfield(L, -2, "name");
    lua_pushstring(L, m.file.c_str()); lua_setfield(L, -2, "file");
    lua_pushinteger(L, m.slot); lua_setfield(L, -2, "slot");
    Pair pr = tex_pair(m.slot);
    IDirect3DTexture9* t = pr.t[0] ? pr.t[0] : pr.t[1];
    lua_pushboolean(L, pr.t[0] != nullptr); lua_setfield(L, -2, "loaded");
    D3DSURFACE_DESC d;
    if (t && seh_desc(t, 0, &d)) {
        DWORD n = 0; seh_levels(t, n);
        lua_pushinteger(L, d.Width); lua_setfield(L, -2, "w");
        lua_pushinteger(L, d.Height); lua_setfield(L, -2, "h");
        lua_pushstring(L, fmt_name(d.Format)); lua_setfield(L, -2, "format");
        lua_pushinteger(L, n); lua_setfield(L, -2, "levels");
        lua_pushboolean(L, d.Pool != D3DPOOL_DEFAULT); lua_setfield(L, -2, "readable");
        AcquireSRWLockShared(&g_lock);
        bool changed = g_repl.count(m.slot) != 0;
        ReleaseSRWLockShared(&g_lock);
        lua_pushboolean(L, changed); lua_setfield(L, -2, "changed");
    }
}

// gametex.list([часть имени файла или материала]) -> { {material, name, file, slot, w, h, format, levels}, … }
int l_list(lua_State* L) {
    std::string want = lower_path(luaL_optstring(L, 1, ""));
    lua_newtable(L);
    if (!find_tables()) return 1;
    int k = 1;
    uint32_t n = mat_count();
    for (uint32_t i = 0; i < n; ++i) {
        Mat m;
        if (!read_mat(i, m)) continue;
        if (!want.empty() && lower_path(m.file).find(want) == std::string::npos && lower_path(m.name).find(want) == std::string::npos) continue;
        push_mat(L, m);
        lua_rawseti(L, -2, k++);
    }
    return 1;
}
// Enumerate all actual renderer colour-layer slots, including layered and
// terrain materials. Keep list/find as primary-layer-compatible helpers.
int l_list_layers(lua_State* L) {
    std::string want=lower_path(luaL_optstring(L,1,""));
    lua_newtable(L);
    if(!find_tables())return 1;
    int k=1;const uint32_t n=mat_count();
    for(uint32_t i=0;i<n;++i){
        for(unsigned layer=0;layer<32;++layer){
            Mat m;
            if(!read_mat_layer(i,layer,m))break;
            if(m.file.empty()||m.slot<0)continue;
            if(!want.empty()&&lower_path(m.file).find(want)==std::string::npos&&lower_path(m.name).find(want)==std::string::npos)continue;
            push_mat(L,m);lua_rawseti(L,-2,k++);
        }
    }
    return 1;
}
// gametex.find(файл) -> запись первого материала с этой текстурой (сравнение без регистра, '/' = '\') или nil
int l_find(lua_State* L) {
    std::string want = lower_path(luaL_checkstring(L, 1));
    if (want.compare(0, 9, "textures\\") == 0) want = want.substr(9);
    if (!find_tables()) return 0;
    uint32_t n = mat_count();
    for (uint32_t i = 0; i < n; ++i) {
        Mat m;
        // по имени файла текстуры; у материалов без файла (FULLMAP — текстура, которую рисует игра) — по имени материала
        if (read_mat(i, m) && (lower_path(m.file) == want || (m.file.empty() && lower_path(m.name) == want))) { push_mat(L, m); return 1; }
    }
    return 0;
}
// gametex.read(слот) -> ImageData (уровень 0)
int l_read(lua_State* L) {
    D3DSURFACE_DESC d;
    IDirect3DTexture9* t = check_slot(L, 1, d);
    if (!supported(d.Format)) return luaL_error(L, "bp.texture.read: формат %s не поддерживается", fmt_name(d.Format));
    std::vector<uint32_t> px;
    std::string err;
    if (!read_level0(t, d.Format, d.Width, d.Height, px, err)) return luaL_error(L, "bp.texture.read: %s", err.c_str());
    gfx::imagedata_push(L, (int)d.Width, (int)d.Height, std::move(px));
    return 1;
}
// gametex.find_color(слот, r, g, b, допуск, x, y, w, h) -> cx, cy, число: середина пикселей цвета (r, g, b ± допуск,
// 0..255) в прямоугольнике уровня 0 (так мод находит отметку, которую игра рисует в своей текстуре, — bp.minimap)
int l_find_color(lua_State* L) {
    D3DSURFACE_DESC d;
    IDirect3DTexture9* t = check_slot(L, 1, d);
    int r = (int)luaL_checkinteger(L, 2), g = (int)luaL_checkinteger(L, 3), b = (int)luaL_checkinteger(L, 4);
    int tol = (int)luaL_checkinteger(L, 5);
    int x0 = (int)luaL_optinteger(L, 6, 0), y0 = (int)luaL_optinteger(L, 7, 0);
    int w = (int)luaL_optinteger(L, 8, (int)d.Width), h = (int)luaL_optinteger(L, 9, (int)d.Height);
    if (!supported(d.Format) && !(d.Usage & D3DUSAGE_RENDERTARGET)) return luaL_error(L, "bp.texture: формат %s не поддерживается", fmt_name(d.Format));
    std::vector<uint32_t> px;
    std::string err;
    bool ok = (d.Usage & D3DUSAGE_RENDERTARGET) ? read_gpu(t, d.Width, d.Height, px, err) : read_level0(t, d.Format, d.Width, d.Height, px, err);
    if (!ok) return luaL_error(L, "bp.texture.find_color: %s", err.c_str());
    x0 = std::max(0, x0); y0 = std::max(0, y0);
    int x1 = std::min((int)d.Width, x0 + w), y1 = std::min((int)d.Height, y0 + h);
    double sx = 0, sy = 0; int n = 0;
    for (int y = y0; y < y1; ++y)
        for (int x = x0; x < x1; ++x) {
            uint32_t v = px[(size_t)y * d.Width + x];
            int pr = (v >> 16) & 255, pg = (v >> 8) & 255, pb = v & 255;
            if (abs(pr - r) <= tol && abs(pg - g) <= tol && abs(pb - b) <= tol) { sx += x; sy += y; ++n; }
        }
    if (!n) { lua_pushnil(L); lua_pushnil(L); lua_pushinteger(L, 0); return 3; }
    lua_pushnumber(L, sx / n + 0.5); lua_pushnumber(L, sy / n + 0.5); lua_pushinteger(L, n);
    return 3;
}
// gametex.original(слот) -> ImageData исходной текстуры (сама текстура игры не меняется — то же, что read)
int l_original(lua_State* L) { return l_read(L); }
// gametex.write(слот, ImageData) -> число подменённых текстур движка (полная и/или уменьшенная копия)
int l_write(lua_State* L) {
    D3DSURFACE_DESC d;
    IDirect3DTexture9* gt = check_slot(L, 1, d);
    int slot = (int)lua_tointeger(L, 1);
    int sw = 0, sh = 0;
    const uint32_t* src = nullptr;
    if (!gfx::imagedata_get(L, 2, sw, sh, src) || sw <= 0 || sh <= 0)
        return luaL_error(L, "bp.texture.write: нужен ImageData (love.image.newImageData)");
    IDirect3DDevice9* dev = nullptr;
    if (!seh_device(gt, &dev) || !dev) return luaL_error(L, "bp.texture.write: нет устройства текстуры");
    std::string err;
    IDirect3DTexture9* t = make_texture(dev, src, sw, sh, err);
    dev->Release();
    if (!t) return luaL_error(L, "bp.texture.write: %s", err.c_str());
    Repl* r = new Repl;
    r->tex = t;
    Repl* old = nullptr;
    AcquireSRWLockExclusive(&g_lock);
    auto it = g_repl.find(slot);
    if (it != g_repl.end()) {
        old = it->second;
        for (auto o : old->orig) if (o) g_by_orig.erase(o);
    }
    g_repl[slot] = r;
    bind_locked(slot, r);
    g_repl_n = (int)(g_repl.size() + g_ptr_repl.size());
    int n = (r->orig[0] ? 1 : 0) + (r->orig[1] ? 1 : 0);
    ReleaseSRWLockExclusive(&g_lock);
    if (old) free_repl(old);              // SetTexture держит свою ссылку, если она ещё выбрана в устройстве
    lua_pushinteger(L, n);
    return 1;
}
// gametex.stamp(слот) -> число, которое меняется, когда движок выгружает/подгружает текстуру (0 — нет текстур)
int l_stamp(lua_State* L) {
    if (!find_tables()) { lua_pushinteger(L, 0); return 1; }
    Pair pr = tex_pair((int)luaL_checkinteger(L, 1));
    lua_pushinteger(L, (lua_Integer)(((uint64_t)(uintptr_t)pr.t[0] << 32) | (uint64_t)(uintptr_t)pr.t[1]));
    return 1;
}
// gametex.hits(слот) -> сколько раз игра выбирала эту текстуру для рисования с момента замены (0 — не рисует)
int l_hits(lua_State* L) {
    int slot = (int)luaL_checkinteger(L, 1);
    AcquireSRWLockShared(&g_lock);
    auto it = g_repl.find(slot);
    lua_Integer n = it == g_repl.end() ? -1 : (lua_Integer)it->second->hits.load();
    ReleaseSRWLockShared(&g_lock);
    lua_pushinteger(L, n);
    return 1;
}
// gametex.prepare(слот[, a1 = 1]) — то, что движок делает с текстурой перед рисованием: объект текстуры
// [vt+0x24](a1, 0, 0) (thiscall). Обычная текстура подгружается, процедурная (FULLMAP — карта, vtable DX8RENDER
// 0x61090AF8, метод +0x17BF0) перерисовывается поставщиком (XenusTextures.dlv), если a1 ≠ 0.
typedef void (__fastcall *Prep_t)(void* self, void* edx, int a1, int a2, int a3);
bool seh_prepare(uint32_t obj, uint32_t fn, int a1) {
    __try { ((Prep_t)(uintptr_t)fn)((void*)(uintptr_t)obj, nullptr, a1, 0, 0); return true; }
    __except (EXCEPTION_EXECUTE_HANDLER) { return false; }
}
int l_prepare(lua_State* L) {
    if (!find_tables()) return 0;
    int slot = (int)luaL_checkinteger(L, 1);
    int a1 = (int)luaL_optinteger(L, 2, 1);
    HMODULE dx = GetModuleHandleA("DX8RENDER.DLL");
    uint32_t obj = 0, vt = 0, fn = 0;
    if (!rd(g_d3d_tab + slot * 4, &obj, 4) || !obj || !rd(obj, &vt, 4) || !in_module(dx, vt) || !rd(vt + 0x24, &fn, 4) || !in_module(dx, fn))
        return luaL_error(L, "bp.texture.prepare: в слоте %d нет объекта текстуры движка", slot);
    lua_pushboolean(L, seh_prepare(obj, fn, a1));
    return 1;
}

// gametex.trace(кадров) — начать запись текстур, которые игра выбирает для рисования
int l_trace(lua_State* L) {
    int n = (int)luaL_optinteger(L, 1, 30);
    AcquireSRWLockExclusive(&g_trace_lock);
    g_trace.clear();
    g_trace_order.clear();
    ReleaseSRWLockExclusive(&g_trace_lock);
    g_trace_frames = n < 1 ? 1 : n;
    return 0;
}
// Текстура движка -> (слот, файл): один проход по материалам
std::unordered_map<uintptr_t, std::pair<int, std::string>> ptr_slots() {
    std::unordered_map<uintptr_t, std::pair<int, std::string>> r;
    if (!find_tables()) return r;
    uint32_t n = mat_count();
    for (uint32_t i = 0; i < n; ++i) {
        for(unsigned layer=0;layer<32;++layer){
            Mat m;if(!read_mat_layer(i,layer,m))break;
            if(m.slot<0)continue;
            uint32_t raw[2];raw_ptrs(m.slot,raw);
            for(auto p:raw)if(p&&!r.count(p))r[p]={m.slot,m.file};
        }
    }
    return r;
}
// gametex.traced() -> nil (ещё идёт) или { {ptr, count, order, w, h, format, slot, file}, … } в порядке рисования
int l_traced(lua_State* L) {
    if (g_trace_frames.load() > 0) return 0;
    std::vector<std::pair<uintptr_t, uint32_t>> list;
    AcquireSRWLockShared(&g_trace_lock);
    for (auto p : g_trace_order) list.push_back({ p, g_trace[p] });
    ReleaseSRWLockShared(&g_trace_lock);
    g_seen.clear();
    auto slots = ptr_slots();
    lua_createtable(L, (int)list.size(), 0);
    int k = 1;
    for (auto& e : list) {
        IDirect3DBaseTexture9* b = (IDirect3DBaseTexture9*)e.first;
        D3DRESOURCETYPE type;
        if (!seh_type(b, type) || type != D3DRTYPE_TEXTURE) continue;
        D3DSURFACE_DESC d;
        if (!seh_desc((IDirect3DTexture9*)b, 0, &d)) continue;
        g_seen[e.first] = true;
        auto sl = slots.find(e.first);
        int slot = sl == slots.end() ? -1 : sl->second.first;
        std::string file = sl == slots.end() ? "" : sl->second.second;
        lua_createtable(L, 0, 8);
        lua_pushinteger(L, (lua_Integer)e.first); lua_setfield(L, -2, "ptr");
        lua_pushinteger(L, e.second); lua_setfield(L, -2, "count");
        lua_pushinteger(L, k); lua_setfield(L, -2, "order");
        lua_pushinteger(L, d.Width); lua_setfield(L, -2, "w");
        lua_pushinteger(L, d.Height); lua_setfield(L, -2, "h");
        lua_pushstring(L, fmt_name(d.Format)); lua_setfield(L, -2, "format");
        lua_pushboolean(L, d.Usage & D3DUSAGE_RENDERTARGET); lua_setfield(L, -2, "rendertarget");
        lua_pushinteger(L, slot); lua_setfield(L, -2, "slot");
        lua_pushstring(L, file.c_str()); lua_setfield(L, -2, "file");
        lua_rawseti(L, -2, k++);
    }
    return 1;
}
IDirect3DTexture9* check_ptr(lua_State* L, int i, D3DSURFACE_DESC& d) {
    uintptr_t p = (uintptr_t)luaL_checkinteger(L, i);
    if (!g_seen.count(p)) { luaL_error(L, "bp.texture: текстура %p не из последней трассировки", (void*)p); return nullptr; }
    IDirect3DTexture9* t = (IDirect3DTexture9*)p;
    D3DRESOURCETYPE type;
    if (!seh_type(t, type) || type != D3DRTYPE_TEXTURE || !seh_desc(t, 0, &d)) {
        g_seen.erase(p);
        luaL_error(L, "bp.texture: текстура %p уже освобождена", (void*)p);
        return nullptr;
    }
    return t;
}
// gametex.read_ptr(ptr) -> ImageData текстуры из трассировки
int l_read_ptr(lua_State* L) {
    D3DSURFACE_DESC d;
    IDirect3DTexture9* t = check_ptr(L, 1, d);
    if (!supported(d.Format) && !(d.Usage & D3DUSAGE_RENDERTARGET)) return luaL_error(L, "bp.texture: формат %s не поддерживается", fmt_name(d.Format));
    std::vector<uint32_t> px;
    std::string err;
    bool ok = (d.Usage & D3DUSAGE_RENDERTARGET) ? read_gpu(t, d.Width, d.Height, px, err) : read_level0(t, d.Format, d.Width, d.Height, px, err);
    if (!ok) return luaL_error(L, "bp.texture: %s", err.c_str());
    gfx::imagedata_push(L, (int)d.Width, (int)d.Height, std::move(px));
    return 1;
}
// gametex.write_ptr(ptr, ImageData) — заменить текстуру из трассировки (держится, пока игра не освободит её)
int l_write_ptr(lua_State* L) {
    D3DSURFACE_DESC d;
    IDirect3DTexture9* gt = check_ptr(L, 1, d);
    uintptr_t p = (uintptr_t)gt;
    int sw = 0, sh = 0;
    const uint32_t* src = nullptr;
    if (!gfx::imagedata_get(L, 2, sw, sh, src) || sw <= 0 || sh <= 0) return luaL_error(L, "bp.texture: нужен ImageData");
    IDirect3DDevice9* dev = nullptr;
    if (!seh_device(gt, &dev) || !dev) return luaL_error(L, "bp.texture: нет устройства текстуры");
    std::string err;
    IDirect3DTexture9* t = make_texture(dev, src, sw, sh, err);
    dev->Release();
    if (!t) return luaL_error(L, "bp.texture: %s", err.c_str());
    Repl* r = new Repl;
    r->tex = t;
    r->orig[0] = p;
    Repl* old = nullptr;
    AcquireSRWLockExclusive(&g_lock);
    auto it = g_ptr_repl.find(p);
    if (it != g_ptr_repl.end()) old = it->second;
    g_ptr_repl[p] = r;
    g_by_orig[p] = r;
    g_repl_n = (int)(g_repl.size() + g_ptr_repl.size());
    ReleaseSRWLockExclusive(&g_lock);
    if (old) free_repl(old);
    lua_pushboolean(L, 1);
    return 1;
}
int restore_ptr(uintptr_t p) {
    Repl* r = nullptr;
    AcquireSRWLockExclusive(&g_lock);
    auto it = g_ptr_repl.find(p);
    if (it != g_ptr_repl.end()) {
        r = it->second;
        auto b = g_by_orig.find(p);
        if (b != g_by_orig.end() && b->second == r) g_by_orig.erase(b);
        g_ptr_repl.erase(it);
        g_repl_n = (int)(g_repl.size() + g_ptr_repl.size());
    }
    ReleaseSRWLockExclusive(&g_lock);
    if (r) free_repl(r);
    return r ? 1 : 0;
}
// gametex.restore_ptr(ptr)
int l_restore_ptr(lua_State* L) { lua_pushboolean(L, restore_ptr((uintptr_t)luaL_checkinteger(L, 1))); return 1; }
int restore_slot(int slot) {
    Repl* r = nullptr;
    AcquireSRWLockExclusive(&g_lock);
    auto it = g_repl.find(slot);
    if (it != g_repl.end()) {
        r = it->second;
        for (auto o : r->orig) if (o) g_by_orig.erase(o);
        g_repl.erase(it);
        g_repl_n = (int)(g_repl.size() + g_ptr_repl.size());
    }
    ReleaseSRWLockExclusive(&g_lock);
    if (r) free_repl(r);
    return r ? 1 : 0;
}
// gametex.restore(слот) — снять замену
int l_restore(lua_State* L) { lua_pushboolean(L, restore_slot((int)luaL_checkinteger(L, 1))); return 1; }
int l_available(lua_State* L) { lua_pushboolean(L, find_tables()); return 1; }

} // namespace

void restore_all() {
    std::vector<int> slots;
    AcquireSRWLockShared(&g_lock);
    for (auto& b : g_repl) slots.push_back(b.first);
    ReleaseSRWLockShared(&g_lock);
    for (int s : slots) restore_slot(s);
    std::vector<uintptr_t> ptrs;
    AcquireSRWLockShared(&g_lock);
    for (auto& b : g_ptr_repl) ptrs.push_back(b.first);
    ReleaseSRWLockShared(&g_lock);
    for (auto p : ptrs) restore_ptr(p);
    g_trace_frames = 0;
}

IDirect3DBaseTexture9* substitute(IDirect3DBaseTexture9* t) {
    if (t && g_trace_frames.load(std::memory_order_relaxed) > 0) {
        AcquireSRWLockExclusive(&g_trace_lock);
        auto& c = g_trace[(uintptr_t)t];
        if (c++ == 0) g_trace_order.push_back((uintptr_t)t);
        ReleaseSRWLockExclusive(&g_trace_lock);
    }
    if (!t || g_repl_n.load(std::memory_order_relaxed) == 0) return t;
    IDirect3DBaseTexture9* r = t;
    AcquireSRWLockShared(&g_lock);
    auto it = g_by_orig.find((uintptr_t)t);
    if (it != g_by_orig.end()) { r = it->second->tex; it->second->hits.fetch_add(1, std::memory_order_relaxed); }
    ReleaseSRWLockShared(&g_lock);
    return r;
}

void on_present() {
    if (g_trace_frames.load(std::memory_order_relaxed) > 0) --g_trace_frames;
    if (g_repl_n.load(std::memory_order_relaxed) == 0) return;
    // движок выгрузил/подгрузил текстуру слота — перепривязать замену к новым указателям
    std::vector<int> stale;
    AcquireSRWLockShared(&g_lock);
    for (auto& e : g_repl) {
        uint32_t now[2];
        raw_ptrs(e.first, now);
        if (now[0] != e.second->raw[0] || now[1] != e.second->raw[1]) stale.push_back(e.first);
    }
    ReleaseSRWLockShared(&g_lock);
    if (stale.empty()) return;
    AcquireSRWLockExclusive(&g_lock);
    for (int slot : stale) { auto it = g_repl.find(slot); if (it != g_repl.end()) bind_locked(slot, it->second); }
    ReleaseSRWLockExclusive(&g_lock);
}

IDirect3DTexture9* resolve_for_gfx(int slot) { return find_tables() ? tex_of(slot) : nullptr; }

void open_lua(lua_State* L) {
    gfx::set_game_texture_resolver(&resolve_for_gfx);
    restore_all();                                    // новое состояние Lua: всё, что меняли моды, — назад
    static const luaL_Reg fns[] = {
        { "available", l_available }, { "list", l_list }, { "list_layers", l_list_layers }, { "find", l_find }, { "read", l_read },
        { "original", l_original }, { "write", l_write }, { "restore", l_restore }, { "stamp", l_stamp },
        { "hits", l_hits }, { "prepare", l_prepare }, { "trace", l_trace }, { "traced", l_traced }, { "read_ptr", l_read_ptr },
        { "write_ptr", l_write_ptr }, { "restore_ptr", l_restore_ptr }, { "find_color", l_find_color },
        { nullptr, nullptr } };
    lua_newtable(L);
    luaL_setfuncs(L, fns, 0);
    lua_setglobal(L, "gametex");
}

} // namespace gametex
} // namespace bp
