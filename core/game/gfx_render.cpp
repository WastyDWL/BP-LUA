// love.graphics поверх Direct3D 9: всё рисуется партиями треугольников в экранных координатах (XYZRHW),
// трансформации считаются на CPU. Шрифты: stb_truetype (атлас из диапазонов латиницы, Latin-1, кириллицы,
// типографских знаков), картинки: stb_image. GPU-текстуры создаются лениво при первой отрисовке
// (D3DPOOL_MANAGED переживает Reset), освобождаются только в потоке рендера.
#include "gfx.h"
#include "log.h"
#include "lua_host.h"

#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#include <d3d9.h>

#include <algorithm>
#include <cmath>
#include <cstring>
#include <fstream>
#include <map>
#include <memory>
#include <mutex>
#include <unordered_map>
#include <vector>

#include "lua.h"
#include "lauxlib.h"

#define STB_IMAGE_IMPLEMENTATION
#define STBI_ONLY_PNG
#define STBI_ONLY_JPEG
#define STBI_ONLY_BMP
#define STBI_ONLY_TGA
#define STBI_NO_STDIO
#include "stb/stb_image.h"
#define STB_RECT_PACK_IMPLEMENTATION
#include "stb/stb_rect_pack.h"
#define STB_TRUETYPE_IMPLEMENTATION
#include "stb/stb_truetype.h"

namespace bp {
namespace gfx {

// ===================================================================== ресурсы
struct Tex {
    int w = 0, h = 0;
    std::vector<uint32_t> px;            // A8R8G8B8
    IDirect3DTexture9* t = nullptr;
    IDirect3DDevice9*  dev = nullptr;
    bool linear = true;
    bool wrap = false;                   // setWrap("repeat"): текстурные координаты за пределами 0..1 повторяются
    bool dirty = true;
    bool external = false;               // текстура-цель захвата (D3DPOOL_DEFAULT): пикселей в памяти нет
    Tex* ext = nullptr;                  // у Image захвата: настоящая текстура живёт в слоте захвата
    int game_slot = -1;                  // у Image текстуры игры: слот DX8RENDER (текстуру не освобождаем)
};

struct Image {
    Tex tex;
    bool released = false;
};

struct Glyph { stbtt_packedchar pc; };

struct Font {
    Tex atlas;
    std::unordered_map<uint32_t, stbtt_packedchar> glyphs;
    float size = 12, ascent = 0, descent = 0, linegap = 0, lineh = 1.0f;
    bool released = false;
};

struct Quad { float x, y, w, h, sw, sh; };

namespace {

std::mutex g_trash_mu;
std::vector<IDirect3DTexture9*> g_trash;   // освобождать в потоке рендера

void tex_release(Tex& t) {
    if (t.t) { std::lock_guard<std::mutex> l(g_trash_mu); g_trash.push_back(t.t); t.t = nullptr; }
    t.dev = nullptr;
}

std::string g_root;
std::string read_file(const std::string& path, bool& ok) {
    std::ifstream f(path, std::ios::binary);
    if (!f) { ok = false; return std::string(); }
    ok = true;
    return std::string((std::istreambuf_iterator<char>(f)), std::istreambuf_iterator<char>());
}
bool is_abs(const std::string& p) { return p.size() > 2 && (p[1] == ':' || p[0] == '\\' || p[0] == '/'); }
std::string g_game_dir;                      // папка игры (Xenus.exe) — для путей "game:..."
std::vector<std::string> g_search;           // папки модов: относительные пути картинок и шрифтов ищутся и в них
bool file_ok(const std::string& p) { DWORD a = GetFileAttributesA(p.c_str()); return a != INVALID_FILE_ATTRIBUTES && !(a & FILE_ATTRIBUTE_DIRECTORY); }
std::string slashes(std::string p) { for (auto& c : p) if (c == '/') c = '\\'; return p; }
// Порядок: абсолютный путь; "game:путь" — от папки игры; иначе корень bp-lua, папки модов, папка игры.
std::string resolve(const std::string& p_in) {
    std::string p = slashes(p_in);
    if (p.compare(0, 5, "game:") == 0) {
        std::string rest = p.substr(5);
        while (!rest.empty() && rest[0] == '\\') rest.erase(0, 1);
        return g_game_dir + "\\" + rest;
    }
    if (is_abs(p)) return p;
    std::string first = g_root + "\\" + p;
    if (file_ok(first)) return first;
    for (const std::string& d : g_search) { std::string c = d + "\\" + p; if (file_ok(c)) return c; }
    if (!g_game_dir.empty()) { std::string c = g_game_dir + "\\" + p; if (file_ok(c)) return c; }
    return first;
}
// ---- DDS: DXT1/DXT3/DXT5 и несжатые 32/24 бита (текстуры игры). Пиксели — A8R8G8B8.
uint32_t rgb565(uint16_t c, int a = 255) {
    int r = (c >> 11) & 31, g = (c >> 5) & 63, b = c & 31;
    return ((uint32_t)a << 24) | ((uint32_t)((r << 3) | (r >> 2)) << 16) | ((uint32_t)((g << 2) | (g >> 4)) << 8) | (uint32_t)((b << 3) | (b >> 2));
}
void dxt_color_block(const unsigned char* b, uint32_t out[16], bool dxt1) {
    uint16_t c0 = (uint16_t)(b[0] | (b[1] << 8)), c1 = (uint16_t)(b[2] | (b[3] << 8));
    uint32_t p[4];
    p[0] = rgb565(c0); p[1] = rgb565(c1);
    auto mix = [](uint32_t a, uint32_t c, int wa, int wc, int d) {
        uint32_t r = 0xFF000000u;
        for (int s = 0; s < 24; s += 8) r |= (uint32_t)((((a >> s) & 255) * wa + ((c >> s) & 255) * wc) / d) << s;
        return r;
    };
    if (c0 > c1 || !dxt1) { p[2] = mix(p[0], p[1], 2, 1, 3); p[3] = mix(p[0], p[1], 1, 2, 3); }
    else { p[2] = mix(p[0], p[1], 1, 1, 2); p[3] = 0; }
    uint32_t idx = (uint32_t)b[4] | ((uint32_t)b[5] << 8) | ((uint32_t)b[6] << 16) | ((uint32_t)b[7] << 24);
    for (int i = 0; i < 16; ++i) out[i] = p[(idx >> (i * 2)) & 3];
}
bool decode_dds(const std::string& d, int& w, int& h, std::vector<uint32_t>& px, std::string& err) {
    if (d.size() < 128 || d.compare(0, 4, "DDS ") != 0) { err = "не DDS"; return false; }
    auto u32 = [&](size_t o) { return (uint32_t)(unsigned char)d[o] | ((uint32_t)(unsigned char)d[o + 1] << 8) |
                                      ((uint32_t)(unsigned char)d[o + 2] << 16) | ((uint32_t)(unsigned char)d[o + 3] << 24); };
    h = (int)u32(12); w = (int)u32(16);
    uint32_t pf_flags = u32(80), fourcc = u32(84), bits = u32(88);
    uint32_t rm = u32(92), gm = u32(96), bm = u32(100), am = u32(104);
    if (w <= 0 || h <= 0 || w > 8192 || h > 8192) { err = "неверный размер"; return false; }
    px.assign((size_t)w * h, 0);
    const unsigned char* p = (const unsigned char*)d.data() + 128;
    size_t avail = d.size() - 128;
    if (pf_flags & 4) {                                   // сжатые: DXT1 / DXT3 / DXT5
        int kind = fourcc == 0x31545844 ? 1 : fourcc == 0x33545844 ? 3 : fourcc == 0x35545844 ? 5 : 0;
        if (!kind) { err = "формат DDS не поддерживается"; return false; }
        size_t bsz = kind == 1 ? 8 : 16, bw = (size_t)(w + 3) / 4, bh = (size_t)(h + 3) / 4;
        if (avail < bw * bh * bsz) { err = "DDS обрезан"; return false; }
        for (size_t by = 0; by < bh; ++by)
            for (size_t bx = 0; bx < bw; ++bx) {
                const unsigned char* b = p + (by * bw + bx) * bsz;
                uint32_t c[16];
                dxt_color_block(kind == 1 ? b : b + 8, c, kind == 1);
                if (kind == 3) {
                    for (int i = 0; i < 16; ++i) { int a = (b[i / 2] >> ((i & 1) * 4)) & 15; c[i] = (c[i] & 0xFFFFFF) | ((uint32_t)(a * 17) << 24); }
                } else if (kind == 5) {
                    int a0 = b[0], a1 = b[1], av[8] = { a0, a1 };
                    if (a0 > a1) for (int i = 1; i < 7; ++i) av[i + 1] = ((7 - i) * a0 + i * a1) / 7;
                    else { for (int i = 1; i < 5; ++i) av[i + 1] = ((5 - i) * a0 + i * a1) / 5; av[6] = 0; av[7] = 255; }
                    uint64_t bitsA = 0;
                    for (int i = 0; i < 6; ++i) bitsA |= (uint64_t)b[2 + i] << (8 * i);
                    for (int i = 0; i < 16; ++i) c[i] = (c[i] & 0xFFFFFF) | ((uint32_t)av[(bitsA >> (3 * i)) & 7] << 24);
                }
                for (int y = 0; y < 4; ++y)
                    for (int x = 0; x < 4; ++x) {
                        size_t X = bx * 4 + x, Y = by * 4 + y;
                        if (X < (size_t)w && Y < (size_t)h) px[Y * w + X] = c[y * 4 + x];
                    }
            }
        return true;
    }
    if ((pf_flags & 0x40) && (bits == 32 || bits == 24)) {   // несжатый RGB(A)
        size_t bpp = bits / 8;
        if (avail < (size_t)w * h * bpp) { err = "DDS обрезан"; return false; }
        auto ext = [](uint32_t v, uint32_t m) -> uint32_t {
            if (!m) return 255;
            int s = 0; while (!((m >> s) & 1)) ++s;
            uint32_t mx = m >> s;
            return (uint32_t)(((v & m) >> s) * 255 / mx);
        };
        for (size_t i = 0; i < (size_t)w * h; ++i) {
            uint32_t v = 0;
            for (size_t k = 0; k < bpp; ++k) v |= (uint32_t)p[i * bpp + k] << (8 * k);
            uint32_t a = (pf_flags & 1) ? ext(v, am) : 255;
            px[i] = (a << 24) | (ext(v, rm) << 16) | (ext(v, gm) << 8) | ext(v, bm);
        }
        return true;
    }
    err = "формат DDS не поддерживается";
    return false;
}
// Картинка из файла в пиксели A8R8G8B8: PNG/JPG/BMP/TGA/PSD/GIF (stb_image) и DDS
bool load_pixels(const std::string& path, int& w, int& h, std::vector<uint32_t>& px, std::string& err) {
    bool ok = false;
    std::string data = read_file(resolve(path), ok);
    if (!ok) { err = "файл не найден: " + path; return false; }
    if (data.size() >= 4 && data.compare(0, 4, "DDS ") == 0) return decode_dds(data, w, h, px, err);
    int n;
    unsigned char* p = stbi_load_from_memory((const unsigned char*)data.data(), (int)data.size(), &w, &h, &n, 4);
    if (!p) { err = path + ": " + stbi_failure_reason(); return false; }
    px.resize((size_t)w * h);
    for (size_t i = 0; i < px.size(); ++i) {
        const unsigned char* c = p + i * 4;
        px[i] = ((uint32_t)c[3] << 24) | ((uint32_t)c[0] << 16) | ((uint32_t)c[1] << 8) | c[2];
    }
    stbi_image_free(p);
    return true;
}

std::string windows_font(const char* name) {
    char dir[MAX_PATH] = {};
    GetWindowsDirectoryA(dir, MAX_PATH);
    return std::string(dir) + "\\Fonts\\" + name;
}

// ===================================================================== шрифты
struct Range { int first, count; };
const Range kRanges[] = {
    { 0x20, 0x5F }, { 0xA0, 0x60 }, { 0x400, 0x60 }, { 0x490, 0x02 },   // ASCII, Latin-1, кириллица, Ґґ
    { 0x2010, 0x18 }, { 0x2030, 0x0B }, { 0x20A0, 0x20 }, { 0x2116, 1 }, { 0x2122, 1 },   // – — ‘ ’ “ ” … ‰, валюты (€ ₱ …), № ™
    { 0x2190, 0x04 }, { 0x25A0, 0x02 }, { 0x25B2, 1 }, { 0x25B6, 1 }, { 0x25BC, 1 }, { 0x25C0, 1 },
    { 0x25CF, 1 }, { 0x2713, 1 }, { 0x2715, 1 }, { 0x00D7, 1 },
};

bool bake_font(Font& f, const std::string& ttf, float size) {
    const unsigned char* data = (const unsigned char*)ttf.data();
    stbtt_fontinfo info;
    if (!stbtt_InitFont(&info, data, stbtt_GetFontOffsetForIndex(data, 0))) return false;
    float scale = stbtt_ScaleForPixelHeight(&info, size);
    int a, d, g;
    stbtt_GetFontVMetrics(&info, &a, &d, &g);
    f.size = size; f.ascent = a * scale; f.descent = d * scale; f.linegap = g * scale;

    const int nr = (int)(sizeof(kRanges) / sizeof(kRanges[0]));
    for (int dim = 512; dim <= 4096; dim *= 2) {
        std::vector<unsigned char> bmp((size_t)dim * dim);
        std::vector<std::vector<stbtt_packedchar>> chars(nr);
        std::vector<stbtt_pack_range> rr(nr);
        for (int i = 0; i < nr; ++i) {
            chars[i].resize(kRanges[i].count);
            rr[i] = stbtt_pack_range();
            rr[i].font_size = size;
            rr[i].first_unicode_codepoint_in_range = kRanges[i].first;
            rr[i].num_chars = kRanges[i].count;
            rr[i].chardata_for_range = chars[i].data();
        }
        stbtt_pack_context pc;
        if (!stbtt_PackBegin(&pc, bmp.data(), dim, dim, 0, 1, nullptr)) return false;
        stbtt_PackSetOversampling(&pc, size < 28 ? 2 : 1, 1);
        stbtt_PackSetSkipMissingCodepoints(&pc, 1);
        // stbtt_PackFontRanges считает неудачей и символы, которых нет в шрифте (▲, ✓…), поэтому раньше атлас
        // всегда рос до 4096×4096 (~150 МБ на шрифт с текстурой). Успех — все существующие глифы упакованы.
        int total = 0;
        for (int i = 0; i < nr; ++i) total += kRanges[i].count;
        std::vector<stbrp_rect> rects((size_t)total);
        int nrects = stbtt_PackFontRangesGatherRects(&pc, &info, rr.data(), nr, rects.data());
        stbtt_PackFontRangesPackRects(&pc, rects.data(), nrects);
        bool ok = true;
        for (int i = 0; i < nrects; ++i)
            if (rects[i].w && rects[i].h && !rects[i].was_packed) { ok = false; break; }
        if (ok || dim >= 4096) stbtt_PackFontRangesRenderIntoRects(&pc, &info, rr.data(), nr, rects.data());
        stbtt_PackEnd(&pc);
        if (!ok && dim < 4096) continue;
        f.glyphs.clear();
        for (int i = 0; i < nr; ++i)
            for (int j = 0; j < kRanges[i].count; ++j) {
                uint32_t cp = (uint32_t)(kRanges[i].first + j);
                if (stbtt_FindGlyphIndex(&info, (int)cp) == 0) continue;
                f.glyphs[cp] = chars[i][j];
            }
        f.atlas.w = f.atlas.h = dim;
        f.atlas.px.resize((size_t)dim * dim);
        for (size_t i = 0; i < bmp.size(); ++i) f.atlas.px[i] = ((uint32_t)bmp[i] << 24) | 0x00FFFFFFu;
        f.atlas.dirty = true;
        return true;
    }
    return false;
}

std::unique_ptr<Font> load_font(const std::string& path_in, float size, std::string& err) {
    std::string path = path_in;
    // файлы шрифтов — в памяти: меню просит один шрифт в нескольких размерах (segoeui ~1 МБ читался на каждый)
    static std::map<std::string, std::string> cache;
    auto it = cache.find(path);
    bool ok = it != cache.end();
    std::string loaded;
    if (!ok && path.empty()) {                   // шрифт по умолчанию: системный с кириллицей
        for (const char* n : { "segoeui.ttf", "arial.ttf", "tahoma.ttf" }) {
            loaded = read_file(windows_font(n), ok);
            if (ok) break;
        }
    } else if (!ok) {
        loaded = read_file(resolve(path), ok);
        if (!ok && path.find_first_of("\\/") == std::string::npos) loaded = read_file(windows_font(path.c_str()), ok);
    }
    if (!ok) { err = "шрифт не найден: " + (path.empty() ? std::string("системный") : path); return nullptr; }
    if (it == cache.end()) it = cache.emplace(path, std::move(loaded)).first;
    const std::string& ttf = it->second;
    std::unique_ptr<Font> f(new Font());
    if (!bake_font(*f, ttf, size)) { err = "не удалось разобрать шрифт: " + path; return nullptr; }
    return f;
}

Font* g_default_font = nullptr;
Font* default_font() {
    if (!g_default_font) {
        std::string err;
        std::unique_ptr<Font> f = load_font("", 14.0f, err);
        if (!f) { logf("love.graphics: %s", err.c_str()); return nullptr; }
        g_default_font = f.release();
    }
    return g_default_font;
}

// ===================================================================== состояние кадра
struct Vtx { float x, y, z, rhw; DWORD c; float u, v; };
const DWORD kFVF = D3DFVF_XYZRHW | D3DFVF_DIFFUSE | D3DFVF_TEX1;

struct Mat {
    float a = 1, b = 0, c = 0, d = 1, x = 0, y = 0;
    void apply(float px, float py, float& ox, float& oy) const { ox = a * px + c * py + x; oy = b * px + d * py + y; }
    void translate(float tx, float ty) { x += a * tx + c * ty; y += b * tx + d * ty; }
    void scale(float sx, float sy) { a *= sx; b *= sx; c *= sy; d *= sy; }
    void rotate(float r) {
        float cs = std::cos(r), sn = std::sin(r);
        float na = a * cs + c * sn, nb = b * cs + d * sn, nc = -a * sn + c * cs, nd = -b * sn + d * cs;
        a = na; b = nb; c = nc; d = nd;
    }
    void shear(float kx, float ky) {
        float na = a + c * ky, nb = b + d * ky, nc = a * kx + c, nd = b * kx + d;
        a = na; b = nb; c = nc; d = nd;
    }
    bool axis_aligned() const { return b == 0 && c == 0; }
};

struct State {
    float r = 1, g = 1, b = 1, a = 1;
    float bg[4] = { 0, 0, 0, 1 };
    Mat m;
    std::vector<Mat> stack;
    bool scissor = false;
    RECT sr = { 0, 0, 0, 0 };
    Font* font = nullptr;
    float line_width = 1;
    float point_size = 1;
    std::string blend = "alpha";
    std::string line_style = "smooth", line_join = "miter";
};

IDirect3DDevice9* g_dev = nullptr;
bool  g_in_draw = false;
bool  g_under_wanted = false;              // есть ли у модов love.draw_under
int   g_stat_calls = 0, g_stat_verts = 0;   // за кадр: вызовы отрисовки и вершины (love.graphics.getStats)
int   g_w = 0, g_h = 0;
State g_st;
Tex   g_white;
std::vector<Vtx> g_vb;
Tex*  g_btex = nullptr;
bool  g_warned_stencil = false, g_warned_shader = false;

DWORD color_of(float r, float g, float b, float a) {
    auto cl = [](float v) { return (DWORD)(std::min(std::max(v, 0.0f), 1.0f) * 255.0f + 0.5f); };
    return (cl(a) << 24) | (cl(r) << 16) | (cl(g) << 8) | cl(b);
}
DWORD cur_color() { return color_of(g_st.r, g_st.g, g_st.b, g_st.a); }

bool upload(Tex& t) {
    if (t.external) return t.t != nullptr && t.dev == g_dev;
    if (t.t && t.dev == g_dev && !t.dirty) return true;
    if (t.t && t.dev != g_dev) { t.t->Release(); t.t = nullptr; }   // другое устройство (после пересоздания)
    if (!t.t) {
        if (FAILED(g_dev->CreateTexture(t.w, t.h, 1, 0, D3DFMT_A8R8G8B8, D3DPOOL_MANAGED, &t.t, nullptr))) { t.t = nullptr; return false; }
        t.dev = g_dev;
    }
    D3DLOCKED_RECT lr;
    if (FAILED(t.t->LockRect(0, &lr, nullptr, 0))) return false;
    for (int y = 0; y < t.h; ++y) memcpy((char*)lr.pBits + (size_t)y * lr.Pitch, &t.px[(size_t)y * t.w], (size_t)t.w * 4);
    t.t->UnlockRect(0);
    t.dirty = false;
    return true;
}

void flush() {
    if (g_vb.empty() || !g_dev) { g_vb.clear(); return; }
    Tex* t = g_btex ? g_btex : &g_white;
    if (upload(*t)) {
        g_dev->SetTexture(0, t->t);
        DWORD flt = t->linear ? D3DTEXF_LINEAR : D3DTEXF_POINT;
        g_dev->SetSamplerState(0, D3DSAMP_MINFILTER, flt);
        g_dev->SetSamplerState(0, D3DSAMP_MAGFILTER, flt);
        DWORD adr = t->wrap ? D3DTADDRESS_WRAP : D3DTADDRESS_CLAMP;
        g_dev->SetSamplerState(0, D3DSAMP_ADDRESSU, adr);
        g_dev->SetSamplerState(0, D3DSAMP_ADDRESSV, adr);
        g_dev->DrawPrimitiveUP(D3DPT_TRIANGLELIST, (UINT)(g_vb.size() / 3), g_vb.data(), sizeof(Vtx));
        ++g_stat_calls;
    }
    g_vb.clear();
}

// ---- захват отрисовки игры (gfx::capture_begin/end)
struct Capture {
    Tex tex;
    IDirect3DSurface9* prev = nullptr;
    D3DVIEWPORT9 vp = {};
    bool on = false;
    double at = -1;                      // время последнего захвата (time_now)
};
const int kCaptureSlots = 2;
Capture g_cap[kCaptureSlots];

void capture_release_all() {
    for (auto& c : g_cap) {
        if (c.tex.t) { c.tex.t->Release(); c.tex.t = nullptr; }
        c.tex.dev = nullptr;
        c.at = -1;
    }
}

IDirect3DTexture9* (*g_game_resolver)(int) = nullptr;
Tex* tex_of(Image* img) {
    if (img->tex.game_slot >= 0) {                       // текстура игры: каждый раз текущая (движок её пересоздаёт)
        Tex& t = img->tex;
        IDirect3DTexture9* p = g_game_resolver ? g_game_resolver(t.game_slot) : nullptr;
        t.t = p; t.external = true; t.dirty = false; t.dev = g_dev;
        D3DSURFACE_DESC d;
        if (p && SUCCEEDED(p->GetLevelDesc(0, &d))) { t.w = (int)d.Width; t.h = (int)d.Height; }
        return &t;
    }
    return img->tex.ext ? img->tex.ext : &img->tex;
}

void use_tex(Tex* t) { if (t != g_btex) { flush(); g_btex = t; } }

inline void vtx(float x, float y, DWORD c, float u = 0.5f, float v = 0.5f) {
    ++g_stat_verts;
    float X, Y;
    g_st.m.apply(x, y, X, Y);
    g_vb.push_back(Vtx{ X - 0.5f, Y - 0.5f, 0.0f, 1.0f, c, u, v });
}

void apply_blend() {
    if (!g_dev) return;
    const std::string& m = g_st.blend;
    DWORD src = D3DBLEND_SRCALPHA, dst = D3DBLEND_INVSRCALPHA, op = D3DBLENDOP_ADD;
    if (m == "add") dst = D3DBLEND_ONE;
    else if (m == "multiply") { src = D3DBLEND_DESTCOLOR; dst = D3DBLEND_ZERO; }
    else if (m == "replace" || m == "none") { src = D3DBLEND_ONE; dst = D3DBLEND_ZERO; }
    else if (m == "subtract") { dst = D3DBLEND_ONE; op = D3DBLENDOP_REVSUBTRACT; }
    else if (m == "screen") { src = D3DBLEND_ONE; dst = D3DBLEND_INVSRCCOLOR; }
    g_dev->SetRenderState(D3DRS_SRCBLEND, src);
    g_dev->SetRenderState(D3DRS_DESTBLEND, dst);
    g_dev->SetRenderState(D3DRS_BLENDOP, op);
}

void apply_scissor() {
    if (!g_dev) return;
    g_dev->SetRenderState(D3DRS_SCISSORTESTENABLE, g_st.scissor ? TRUE : FALSE);
    if (g_st.scissor) g_dev->SetScissorRect(&g_st.sr);
}

void reset_state() {
    flush();
    Font* keep_default = default_font();
    g_st = State();
    g_st.font = keep_default;
    apply_blend();
    apply_scissor();
}

// ===================================================================== примитивы
void tri_fill(float x1, float y1, float x2, float y2, float x3, float y3) {
    use_tex(nullptr);
    DWORD c = cur_color();
    vtx(x1, y1, c); vtx(x2, y2, c); vtx(x3, y3, c);
}

void fill_convex(const std::vector<float>& p) {     // p = x1,y1,x2,y2,... (выпуклый многоугольник)
    size_t n = p.size() / 2;
    for (size_t i = 1; i + 1 < n; ++i) tri_fill(p[0], p[1], p[i * 2], p[i * 2 + 1], p[i * 2 + 2], p[i * 2 + 3]);
}

void segment(float x1, float y1, float x2, float y2, float w) {
    float dx = x2 - x1, dy = y2 - y1, len = std::sqrt(dx * dx + dy * dy);
    if (len < 1e-6f) return;
    float nx = -dy / len * w * 0.5f, ny = dx / len * w * 0.5f;
    tri_fill(x1 + nx, y1 + ny, x2 + nx, y2 + ny, x2 - nx, y2 - ny);
    tri_fill(x1 + nx, y1 + ny, x2 - nx, y2 - ny, x1 - nx, y1 - ny);
}

void polyline(const std::vector<float>& p, bool closed) {
    size_t n = p.size() / 2;
    if (n < 2) return;
    float w = g_st.line_width;
    for (size_t i = 0; i + 1 < n; ++i) segment(p[i * 2], p[i * 2 + 1], p[i * 2 + 2], p[i * 2 + 3], w);
    if (closed && n > 2) segment(p[(n - 1) * 2], p[(n - 1) * 2 + 1], p[0], p[1], w);
    if (w > 1.5f)                                       // скруглить стыки: квадратики на вершинах
        for (size_t i = 0; i < n; ++i) {
            float h = w * 0.5f, x = p[i * 2], y = p[i * 2 + 1];
            tri_fill(x - h, y - h, x + h, y - h, x + h, y + h);
            tri_fill(x - h, y - h, x + h, y + h, x - h, y + h);
        }
}

int auto_segments(float r) { return std::max(8, std::min(96, (int)(r * 0.75f) + 8)); }

void ellipse_points(std::vector<float>& p, float cx, float cy, float rx, float ry, float a1, float a2, int seg) {
    for (int i = 0; i <= seg; ++i) {
        float t = a1 + (a2 - a1) * i / seg;
        p.push_back(cx + std::cos(t) * rx);
        p.push_back(cy + std::sin(t) * ry);
    }
}

void rect_points(std::vector<float>& p, float x, float y, float w, float h, float rx, float ry, int seg) {
    rx = std::min(std::max(rx, 0.0f), w * 0.5f);
    ry = std::min(std::max(ry, 0.0f), h * 0.5f);
    if (rx <= 0 || ry <= 0) { p = { x, y, x + w, y, x + w, y + h, x, y + h }; return; }
    if (seg <= 0) seg = std::max(3, (int)(std::max(rx, ry) * 0.5f) + 2);
    const float PI = 3.14159265f;
    ellipse_points(p, x + w - rx, y + ry, rx, ry, -PI / 2, 0, seg);
    ellipse_points(p, x + w - rx, y + h - ry, rx, ry, 0, PI / 2, seg);
    ellipse_points(p, x + rx, y + h - ry, rx, ry, PI / 2, PI, seg);
    ellipse_points(p, x + rx, y + ry, rx, ry, PI, PI * 1.5f, seg);
}

void quad_tex(Tex* t, float x0, float y0, float x1, float y1, float u0, float v0, float u1, float v1, DWORD c) {
    use_tex(t);
    vtx(x0, y0, c, u0, v0); vtx(x1, y0, c, u1, v0); vtx(x1, y1, c, u1, v1);
    vtx(x0, y0, c, u0, v0); vtx(x1, y1, c, u1, v1); vtx(x0, y1, c, u0, v1);
}

// ===================================================================== текст
struct Cp { uint32_t cp; DWORD color; };

void utf8_decode(const char* s, size_t n, DWORD color, std::vector<Cp>& out) {
    for (size_t i = 0; i < n;) {
        unsigned char c = (unsigned char)s[i];
        uint32_t cp; int len;
        if (c < 0x80) { cp = c; len = 1; }
        else if ((c >> 5) == 6 && i + 1 < n) { cp = ((c & 0x1F) << 6) | (s[i + 1] & 0x3F); len = 2; }
        else if ((c >> 4) == 14 && i + 2 < n) { cp = ((c & 0x0F) << 12) | ((s[i + 1] & 0x3F) << 6) | (s[i + 2] & 0x3F); len = 3; }
        else if ((c >> 3) == 30 && i + 3 < n) { cp = ((c & 0x07) << 18) | ((s[i + 1] & 0x3F) << 12) | ((s[i + 2] & 0x3F) << 6) | (s[i + 3] & 0x3F); len = 4; }
        else { cp = 0xFFFD; len = 1; }
        out.push_back(Cp{ cp, color });
        i += len;
    }
}

void utf8_encode(uint32_t cp, std::string& out) {
    if (cp < 0x80) out += (char)cp;
    else if (cp < 0x800) { out += (char)(0xC0 | (cp >> 6)); out += (char)(0x80 | (cp & 0x3F)); }
    else if (cp < 0x10000) { out += (char)(0xE0 | (cp >> 12)); out += (char)(0x80 | ((cp >> 6) & 0x3F)); out += (char)(0x80 | (cp & 0x3F)); }
    else { out += (char)(0xF0 | (cp >> 18)); out += (char)(0x80 | ((cp >> 12) & 0x3F)); out += (char)(0x80 | ((cp >> 6) & 0x3F)); out += (char)(0x80 | (cp & 0x3F)); }
}

const stbtt_packedchar* glyph(const Font& f, uint32_t cp) {
    auto it = f.glyphs.find(cp);
    if (it != f.glyphs.end()) return &it->second;
    if (cp == '\t') return glyph(f, ' ');
    it = f.glyphs.find('?');
    return it != f.glyphs.end() ? &it->second : nullptr;
}

float advance(const Font& f, uint32_t cp) {
    if (cp == '\t') { const stbtt_packedchar* g = glyph(f, ' '); return g ? g->xadvance * 4 : 0; }
    const stbtt_packedchar* g = glyph(f, cp);
    return g ? g->xadvance : 0;
}

float line_width(const Font& f, const std::vector<Cp>& s, size_t a, size_t b) {
    float w = 0;
    for (size_t i = a; i < b; ++i) w += advance(f, s[i].cp);
    return w;
}

float line_step(const Font& f) { return std::floor((f.ascent - f.descent) * f.lineh + 0.5f); }

// Разбивка на строки: по '\n' и, если limit > 0, по словам
void wrap(const Font& f, const std::vector<Cp>& s, float limit, std::vector<std::pair<size_t, size_t>>& lines) {
    size_t start = 0;
    for (size_t i = 0; i <= s.size(); ++i) {
        if (i < s.size() && s[i].cp != '\n') continue;
        size_t a = start, b = i;
        if (limit <= 0) lines.push_back({ a, b });
        else {
            size_t ls = a;               // начало текущей строки
            float w = 0;
            size_t last_space = SIZE_MAX;
            for (size_t k = a; k < b; ++k) {
                if (s[k].cp == ' ') last_space = k;
                float adv = advance(f, s[k].cp);
                if (w + adv > limit && k > ls && s[k].cp != ' ') {
                    if (last_space != SIZE_MAX && last_space > ls) {
                        lines.push_back({ ls, last_space });
                        ls = last_space + 1;
                    } else {
                        lines.push_back({ ls, k });
                        ls = k;
                    }
                    last_space = SIZE_MAX;
                    w = line_width(f, s, ls, k + 1);
                    continue;
                }
                w += adv;
            }
            lines.push_back({ ls, b });
        }
        start = i + 1;
    }
    for (auto& l : lines) while (l.second > l.first && s[l.second - 1].cp == ' ') --l.second;   // хвостовые пробелы
}

void draw_cps(Font& f, const std::vector<Cp>& s, size_t a, size_t b, float x, float y) {
    float px = x, base = y + std::floor(f.ascent + 0.5f);
    bool snap = g_st.m.axis_aligned() && g_st.m.a == 1 && g_st.m.d == 1;
    if (snap) { float X, Y; g_st.m.apply(px, base, X, Y); px += std::floor(X + 0.5f) - X; base += std::floor(Y + 0.5f) - Y; }
    use_tex(&f.atlas);
    for (size_t i = a; i < b; ++i) {
        uint32_t cp = s[i].cp;
        if (cp == '\t') { px += advance(f, cp); continue; }
        const stbtt_packedchar* g = glyph(f, cp);
        if (!g) continue;
        stbtt_aligned_quad q;
        float gx = 0, gy = 0;
        stbtt_GetPackedQuad(g, f.atlas.w, f.atlas.h, 0, &gx, &gy, &q, 0);
        if (q.x1 > q.x0) quad_tex(&f.atlas, px + q.x0, base + q.y0, px + q.x1, base + q.y1, q.s0, q.t0, q.s1, q.t1, s[i].color);
        px += g->xadvance;
    }
}

// ===================================================================== Lua: объекты
const char* kFontMT = "love.Font";
const char* kImageMT = "love.Image";
const char* kQuadMT = "love.Quad";

Font*  check_font(lua_State* L, int i)  { return *(Font**)luaL_checkudata(L, i, kFontMT); }
Image* check_image(lua_State* L, int i) { return *(Image**)luaL_checkudata(L, i, kImageMT); }
Quad*  check_quad(lua_State* L, int i)  { return (Quad*)luaL_checkudata(L, i, kQuadMT); }

void push_font(lua_State* L, Font* f) {
    *(Font**)lua_newuserdatauv(L, sizeof(Font*), 0) = f;
    luaL_setmetatable(L, kFontMT);
}

int obj_type(lua_State* L) {
    lua_getmetatable(L, 1);
    lua_getfield(L, -1, "__typename");
    return 1;
}
int obj_typeof(lua_State* L) {
    const char* want = luaL_checkstring(L, 2);
    lua_getmetatable(L, 1);
    lua_getfield(L, -1, "__typename");
    const char* t = lua_tostring(L, -1);
    bool ok = t && (!strcmp(t, want) || !strcmp(want, "Object") ||
                    (!strcmp(want, "Drawable") && (!strcmp(t, "Image") || !strcmp(t, "Font"))) ||
                    (!strcmp(want, "Texture") && !strcmp(t, "Image")));
    lua_pushboolean(L, ok);
    return 1;
}

// Текст из аргумента: строка, число или «цветной текст» {{r,g,b,a}, "str", {..}, "str"}
void text_arg(lua_State* L, int i, std::vector<Cp>& out) {
    DWORD base = cur_color();
    if (lua_istable(L, i)) {
        DWORD c = base;
        int n = (int)lua_rawlen(L, i);
        for (int k = 1; k <= n; ++k) {
            lua_rawgeti(L, i, k);
            if (lua_istable(L, -1)) {
                float col[4] = { 1, 1, 1, 1 };
                for (int j = 0; j < 4; ++j) { lua_rawgeti(L, -1, j + 1); if (lua_isnumber(L, -1)) col[j] = (float)lua_tonumber(L, -1); lua_pop(L, 1); }
                c = color_of(col[0] * g_st.r, col[1] * g_st.g, col[2] * g_st.b, col[3] * g_st.a);
            } else if (lua_type(L, -1) == LUA_TSTRING || lua_type(L, -1) == LUA_TNUMBER) {
                size_t len; const char* s = lua_tolstring(L, -1, &len);
                utf8_decode(s, len, c, out);
            }
            lua_pop(L, 1);
        }
        return;
    }
    size_t len = 0;
    const char* s = luaL_tolstring(L, i, &len);
    utf8_decode(s, len, base, out);
    lua_pop(L, 1);
}

int font_gc(lua_State* L) {
    Font** pf = (Font**)luaL_checkudata(L, 1, kFontMT);
    if (*pf && *pf != g_default_font) {
        if (g_st.font == *pf) g_st.font = nullptr;
        tex_release((*pf)->atlas);
        delete *pf;
    }
    *pf = nullptr;
    return 0;
}
int font_getWidth(lua_State* L) {
    Font* f = check_font(L, 1);
    std::vector<Cp> s; text_arg(L, 2, s);
    std::vector<std::pair<size_t, size_t>> lines; wrap(*f, s, 0, lines);
    float w = 0;
    for (auto& l : lines) w = std::max(w, line_width(*f, s, l.first, l.second));
    lua_pushinteger(L, (lua_Integer)std::ceil(w));
    return 1;
}
int font_getHeight(lua_State* L) { Font* f = check_font(L, 1); lua_pushnumber(L, std::floor(f->ascent - f->descent + 0.5f)); return 1; }
int font_getLineHeight(lua_State* L) { lua_pushnumber(L, check_font(L, 1)->lineh); return 1; }
int font_setLineHeight(lua_State* L) { check_font(L, 1)->lineh = (float)luaL_checknumber(L, 2); return 0; }
int font_getAscent(lua_State* L) { lua_pushnumber(L, std::floor(check_font(L, 1)->ascent + 0.5f)); return 1; }
int font_getDescent(lua_State* L) { lua_pushnumber(L, std::floor(check_font(L, 1)->descent + 0.5f)); return 1; }
int font_getBaseline(lua_State* L) { lua_pushnumber(L, std::floor(check_font(L, 1)->ascent + 0.5f)); return 1; }
int font_getWrap(lua_State* L) {
    Font* f = check_font(L, 1);
    std::vector<Cp> s; text_arg(L, 2, s);
    float limit = (float)luaL_checknumber(L, 3);
    std::vector<std::pair<size_t, size_t>> lines; wrap(*f, s, limit, lines);
    float w = 0;
    lua_createtable(L, (int)lines.size(), 0);
    int k = 1;
    for (auto& l : lines) {
        w = std::max(w, line_width(*f, s, l.first, l.second));
        std::string str;
        for (size_t i = l.first; i < l.second; ++i) utf8_encode(s[i].cp, str);
        lua_pushlstring(L, str.data(), str.size());
        lua_rawseti(L, -2, k++);
    }
    lua_pushinteger(L, (lua_Integer)std::ceil(w));
    lua_insert(L, -2);
    return 2;
}
int font_hasGlyphs(lua_State* L) {
    Font* f = check_font(L, 1);
    int n = lua_gettop(L);
    for (int i = 2; i <= n; ++i) {
        if (lua_type(L, i) == LUA_TNUMBER) { if (!f->glyphs.count((uint32_t)lua_tointeger(L, i))) { lua_pushboolean(L, 0); return 1; } continue; }
        std::vector<Cp> s; text_arg(L, i, s);
        for (auto& c : s) if (!f->glyphs.count(c.cp)) { lua_pushboolean(L, 0); return 1; }
    }
    lua_pushboolean(L, 1);
    return 1;
}
int font_setFilter(lua_State* L) { const char* m = luaL_optstring(L, 2, "linear"); check_font(L, 1)->atlas.linear = strcmp(m, "nearest") != 0; return 0; }
int font_getFilter(lua_State* L) { const char* m = check_font(L, 1)->atlas.linear ? "linear" : "nearest"; lua_pushstring(L, m); lua_pushstring(L, m); return 2; }
int noop(lua_State*) { return 0; }
int ret_one(lua_State* L) { lua_pushnumber(L, 1); return 1; }

int image_gc(lua_State* L) {
    Image** pi = (Image**)luaL_checkudata(L, 1, kImageMT);
    if (*pi) {
        if ((*pi)->tex.game_slot >= 0) (*pi)->tex.t = nullptr;     // текстура игры — не наша
        tex_release((*pi)->tex);
        delete *pi;
    }
    *pi = nullptr;
    return 0;
}
int image_getWidth(lua_State* L) { lua_pushinteger(L, tex_of(check_image(L, 1))->w); return 1; }
int image_getHeight(lua_State* L) { lua_pushinteger(L, tex_of(check_image(L, 1))->h); return 1; }
int image_getDimensions(lua_State* L) { Tex* t = tex_of(check_image(L, 1)); lua_pushinteger(L, t->w); lua_pushinteger(L, t->h); return 2; }
int image_setFilter(lua_State* L) { const char* m = luaL_optstring(L, 2, "linear"); tex_of(check_image(L, 1))->linear = strcmp(m, "nearest") != 0; return 0; }
int image_getFilter(lua_State* L) { const char* m = check_image(L, 1)->tex.linear ? "linear" : "nearest"; lua_pushstring(L, m); lua_pushstring(L, m); return 2; }
int image_getWrap(lua_State* L) { const char* m = check_image(L, 1)->tex.wrap ? "repeat" : "clamp"; lua_pushstring(L, m); lua_pushstring(L, m); return 2; }

int quad_getViewport(lua_State* L) { Quad* q = check_quad(L, 1); lua_pushnumber(L, q->x); lua_pushnumber(L, q->y); lua_pushnumber(L, q->w); lua_pushnumber(L, q->h); return 4; }
int quad_setViewport(lua_State* L) {
    Quad* q = check_quad(L, 1);
    q->x = (float)luaL_checknumber(L, 2); q->y = (float)luaL_checknumber(L, 3);
    q->w = (float)luaL_checknumber(L, 4); q->h = (float)luaL_checknumber(L, 5);
    if (lua_isnumber(L, 6)) q->sw = (float)lua_tonumber(L, 6);
    if (lua_isnumber(L, 7)) q->sh = (float)lua_tonumber(L, 7);
    return 0;
}
int quad_getTextureDimensions(lua_State* L) { Quad* q = check_quad(L, 1); lua_pushnumber(L, q->sw); lua_pushnumber(L, q->sh); return 2; }

void make_mt(lua_State* L, const char* name, const char* tname, const luaL_Reg* methods, lua_CFunction gc) {
    luaL_newmetatable(L, name);
    lua_pushstring(L, tname); lua_setfield(L, -2, "__typename");
    lua_newtable(L);
    luaL_setfuncs(L, methods, 0);
    lua_pushcfunction(L, obj_type);   lua_setfield(L, -2, "type");
    lua_pushcfunction(L, obj_typeof); lua_setfield(L, -2, "typeOf");
    if (gc) { lua_pushcfunction(L, gc); lua_setfield(L, -2, "release"); }
    lua_setfield(L, -2, "__index");
    if (gc) { lua_pushcfunction(L, gc); lua_setfield(L, -2, "__gc"); }
    lua_pop(L, 1);
}

// ===================================================================== Lua: love.graphics
float num(lua_State* L, int i, float def) { return lua_isnumber(L, i) ? (float)lua_tonumber(L, i) : def; }

// Числа подряд со стека или из таблицы в первом аргументе с индексом from
void numbers(lua_State* L, int from, std::vector<float>& out) {
    if (lua_istable(L, from)) {
        int n = (int)lua_rawlen(L, from);
        for (int k = 1; k <= n; ++k) { lua_rawgeti(L, from, k); out.push_back((float)lua_tonumber(L, -1)); lua_pop(L, 1); }
        return;
    }
    int n = lua_gettop(L);
    for (int k = from; k <= n; ++k) out.push_back((float)luaL_checknumber(L, k));
}

bool is_fill(lua_State* L, int i) {
    const char* m = luaL_checkstring(L, i);
    if (!strcmp(m, "fill")) return true;
    if (!strcmp(m, "line")) return false;
    luaL_error(L, "режим рисования должен быть 'fill' или 'line', а не '%s'", m);
    return false;
}

int g_setColor(lua_State* L) {
    float c[4] = { 1, 1, 1, 1 };
    if (lua_istable(L, 1)) for (int j = 0; j < 4; ++j) { lua_rawgeti(L, 1, j + 1); if (lua_isnumber(L, -1)) c[j] = (float)lua_tonumber(L, -1); lua_pop(L, 1); }
    else { c[0] = (float)luaL_checknumber(L, 1); c[1] = (float)luaL_checknumber(L, 2); c[2] = (float)luaL_checknumber(L, 3); c[3] = num(L, 4, 1); }
    g_st.r = c[0]; g_st.g = c[1]; g_st.b = c[2]; g_st.a = c[3];
    return 0;
}
int g_getColor(lua_State* L) { lua_pushnumber(L, g_st.r); lua_pushnumber(L, g_st.g); lua_pushnumber(L, g_st.b); lua_pushnumber(L, g_st.a); return 4; }
int g_setBackgroundColor(lua_State* L) {
    if (lua_istable(L, 1)) for (int j = 0; j < 4; ++j) { lua_rawgeti(L, 1, j + 1); if (lua_isnumber(L, -1)) g_st.bg[j] = (float)lua_tonumber(L, -1); lua_pop(L, 1); }
    else for (int j = 0; j < 4; ++j) g_st.bg[j] = num(L, j + 1, j == 3 ? 1.0f : 0.0f);
    return 0;
}
int g_getBackgroundColor(lua_State* L) { for (float v : g_st.bg) lua_pushnumber(L, v); return 4; }

// love.graphics._setDrawUnder(bool) — есть ли у модов love.draw_under (ставит bp/love.lua)
int g_setDrawUnder(lua_State* L) { g_under_wanted = lua_toboolean(L, 1) != 0; return 0; }
int g_rectangle(lua_State* L) {
    bool fill = is_fill(L, 1);
    float x = (float)luaL_checknumber(L, 2), y = (float)luaL_checknumber(L, 3), w = (float)luaL_checknumber(L, 4), h = (float)luaL_checknumber(L, 5);
    float rx = num(L, 6, 0), ry = num(L, 7, rx);
    int seg = (int)num(L, 8, 0);
    if (!g_in_draw) return 0;
    std::vector<float> p;
    rect_points(p, x, y, w, h, rx, ry, seg);
    if (fill) fill_convex(p); else polyline(p, true);
    return 0;
}
int g_line(lua_State* L) {
    std::vector<float> p; numbers(L, 1, p);
    if (g_in_draw) polyline(p, false);
    return 0;
}
int g_polygon(lua_State* L) {
    bool fill = is_fill(L, 1);
    std::vector<float> p; numbers(L, 2, p);
    if (!g_in_draw) return 0;
    if (fill) fill_convex(p); else polyline(p, true);
    return 0;
}
int g_circle(lua_State* L) {
    bool fill = is_fill(L, 1);
    float x = (float)luaL_checknumber(L, 2), y = (float)luaL_checknumber(L, 3), r = (float)luaL_checknumber(L, 4);
    int seg = (int)num(L, 5, (float)auto_segments(r));
    if (!g_in_draw) return 0;
    std::vector<float> p; ellipse_points(p, x, y, r, r, 0, 6.2831853f, std::max(seg, 3));
    p.resize(p.size() - 2);
    if (fill) fill_convex(p); else polyline(p, true);
    return 0;
}
int g_ellipse(lua_State* L) {
    bool fill = is_fill(L, 1);
    float x = (float)luaL_checknumber(L, 2), y = (float)luaL_checknumber(L, 3), rx = (float)luaL_checknumber(L, 4), ry = (float)luaL_checknumber(L, 5);
    int seg = (int)num(L, 6, (float)auto_segments(std::max(rx, ry)));
    if (!g_in_draw) return 0;
    std::vector<float> p; ellipse_points(p, x, y, rx, ry, 0, 6.2831853f, std::max(seg, 3));
    p.resize(p.size() - 2);
    if (fill) fill_convex(p); else polyline(p, true);
    return 0;
}
int g_arc(lua_State* L) {          // arc(mode, [arctype], x, y, r, a1, a2, [segments])
    bool fill = is_fill(L, 1);
    int i = 2;
    std::string type = "pie";
    if (lua_type(L, 2) == LUA_TSTRING) { type = lua_tostring(L, 2); i = 3; }
    float x = (float)luaL_checknumber(L, i), y = (float)luaL_checknumber(L, i + 1), r = (float)luaL_checknumber(L, i + 2);
    float a1 = (float)luaL_checknumber(L, i + 3), a2 = (float)luaL_checknumber(L, i + 4);
    int seg = (int)num(L, i + 5, (float)auto_segments(r));
    if (!g_in_draw) return 0;
    std::vector<float> p;
    if (type == "pie") { p.push_back(x); p.push_back(y); }
    ellipse_points(p, x, y, r, r, a1, a2, std::max(seg, 2));
    if (fill) {
        if (type == "pie") fill_convex(p);
        else { std::vector<float> q = p; fill_convex(q); }
    } else polyline(p, type != "open");
    return 0;
}
int g_points(lua_State* L) {
    std::vector<float> p;
    if (lua_istable(L, 1) && lua_rawlen(L, 1) > 0) {
        lua_rawgeti(L, 1, 1);
        bool nested = lua_istable(L, -1);
        lua_pop(L, 1);
        if (nested) {
            int n = (int)lua_rawlen(L, 1);
            for (int k = 1; k <= n; ++k) {
                lua_rawgeti(L, 1, k);
                lua_rawgeti(L, -1, 1); p.push_back((float)lua_tonumber(L, -1)); lua_pop(L, 1);
                lua_rawgeti(L, -1, 2); p.push_back((float)lua_tonumber(L, -1)); lua_pop(L, 2);
            }
        } else numbers(L, 1, p);
    } else numbers(L, 1, p);
    if (!g_in_draw) return 0;
    float h = std::max(g_st.point_size, 1.0f) * 0.5f;
    for (size_t i = 0; i + 1 < p.size(); i += 2) {
        tri_fill(p[i] - h, p[i + 1] - h, p[i] + h, p[i + 1] - h, p[i] + h, p[i + 1] + h);
        tri_fill(p[i] - h, p[i + 1] - h, p[i] + h, p[i + 1] + h, p[i] - h, p[i + 1] + h);
    }
    return 0;
}

void push_local(float x, float y, float r, float sx, float sy, float ox, float oy, float kx, float ky) {
    g_st.stack.push_back(g_st.m);
    g_st.m.translate(x, y);
    if (r != 0) g_st.m.rotate(r);
    g_st.m.scale(sx, sy);
    if (kx != 0 || ky != 0) g_st.m.shear(kx, ky);
    g_st.m.translate(-ox, -oy);
}
void pop_local() { g_st.m = g_st.stack.back(); g_st.stack.pop_back(); }

int g_print(lua_State* L) {        // print(text, x, y, r, sx, sy, ox, oy, kx, ky)
    if (!g_in_draw) return 0;
    Font* f = g_st.font ? g_st.font : default_font();
    if (!f) return 0;
    std::vector<Cp> s; text_arg(L, 1, s);
    float x = num(L, 2, 0), y = num(L, 3, 0), r = num(L, 4, 0), sx = num(L, 5, 1), sy = num(L, 6, sx);
    push_local(x, y, r, sx, sy, num(L, 7, 0), num(L, 8, 0), num(L, 9, 0), num(L, 10, 0));
    std::vector<std::pair<size_t, size_t>> lines; wrap(*f, s, 0, lines);
    float ly = 0;
    for (auto& l : lines) { draw_cps(*f, s, l.first, l.second, 0, ly); ly += line_step(*f); }
    pop_local();
    return 0;
}
int g_printf(lua_State* L) {       // printf(text, x, y, limit, align, r, sx, sy, ox, oy, kx, ky)
    if (!g_in_draw) return 0;
    Font* f = g_st.font ? g_st.font : default_font();
    if (!f) return 0;
    std::vector<Cp> s; text_arg(L, 1, s);
    float x = num(L, 2, 0), y = num(L, 3, 0), limit = (float)luaL_checknumber(L, 4);
    std::string align = luaL_optstring(L, 5, "left");
    float r = num(L, 6, 0), sx = num(L, 7, 1), sy = num(L, 8, sx);
    push_local(x, y, r, sx, sy, num(L, 9, 0), num(L, 10, 0), num(L, 11, 0), num(L, 12, 0));
    std::vector<std::pair<size_t, size_t>> lines; wrap(*f, s, limit, lines);
    float ly = 0;
    for (auto& l : lines) {
        float w = line_width(*f, s, l.first, l.second), lx = 0;
        if (align == "center") lx = std::floor((limit - w) * 0.5f);
        else if (align == "right") lx = limit - w;
        draw_cps(*f, s, l.first, l.second, lx, ly);
        ly += line_step(*f);
    }
    pop_local();
    return 0;
}

int g_draw(lua_State* L) {         // draw(image, [quad], x, y, r, sx, sy, ox, oy, kx, ky)
    if (!g_in_draw) return 0;
    Image* img = check_image(L, 1);
    int i = 2;
    Quad* q = nullptr;
    if (luaL_testudata(L, 2, kQuadMT)) { q = check_quad(L, 2); i = 3; }
    float x = num(L, i, 0), y = num(L, i + 1, 0), r = num(L, i + 2, 0), sx = num(L, i + 3, 1), sy = num(L, i + 4, sx);
    push_local(x, y, r, sx, sy, num(L, i + 5, 0), num(L, i + 6, 0), num(L, i + 7, 0), num(L, i + 8, 0));
    Tex* tex = tex_of(img);
    if (tex->external && !tex->t) { pop_local(); return 0; }     // захвата ещё не было
    float w = (float)tex->w, h = (float)tex->h, u0 = 0, v0 = 0, u1 = 1, v1 = 1;
    if (q) {
        w = q->w; h = q->h;
        u0 = q->x / q->sw; v0 = q->y / q->sh; u1 = (q->x + q->w) / q->sw; v1 = (q->y + q->h) / q->sh;
    }
    quad_tex(tex, 0, 0, w, h, u0, v0, u1, v1, cur_color());
    pop_local();
    return 0;
}

int g_newFont(lua_State* L) {      // newFont(size) | newFont(path, size)
    std::string path;
    float size = 12;
    if (lua_type(L, 1) == LUA_TNUMBER) size = (float)lua_tonumber(L, 1);
    else if (lua_type(L, 1) == LUA_TSTRING) { path = lua_tostring(L, 1); size = num(L, 2, 12); }
    std::string err;
    std::unique_ptr<Font> f;
    try { f = load_font(path, std::max(size, 4.0f), err); }
    catch (const std::exception& e) { err = std::string("исключение C++: ") + e.what(); }
    catch (...) { err = "исключение C++"; }
    if (!f) return luaL_error(L, "love.graphics.newFont: %s", err.c_str());
    push_font(L, f.release());
    return 1;
}
int g_setFont(lua_State* L) { g_st.font = check_font(L, 1); lua_pushvalue(L, 1); lua_setfield(L, LUA_REGISTRYINDEX, "bp.love.curfont"); return 0; }
int g_setNewFont(lua_State* L) { g_newFont(L); lua_replace(L, 1); lua_settop(L, 1); g_setFont(L); return 1; }
int g_getFont(lua_State* L) {
    if (!g_st.font || g_st.font == g_default_font) {
        lua_getfield(L, LUA_REGISTRYINDEX, "bp.love.deffont");
        if (lua_isnil(L, -1)) {
            lua_pop(L, 1);
            Font* f = default_font();
            if (!f) return luaL_error(L, "love.graphics.getFont: нет шрифта по умолчанию");
            push_font(L, f);
            lua_pushvalue(L, -1);
            lua_setfield(L, LUA_REGISTRYINDEX, "bp.love.deffont");
        }
        return 1;
    }
    lua_getfield(L, LUA_REGISTRYINDEX, "bp.love.curfont");
    return 1;
}

// ---- love.image.ImageData: пиксели в памяти (A8R8G8B8), из них — Image и обновление текстуры
const char* kImageDataMT = "love.ImageData";
struct ImageData { int w = 0, h = 0; std::vector<uint32_t> px; };
ImageData* check_idata(lua_State* L, int i) { return *(ImageData**)luaL_checkudata(L, i, kImageDataMT); }
void push_idata(lua_State* L, ImageData* d) {
    *(ImageData**)lua_newuserdatauv(L, sizeof(ImageData*), 0) = d;
    luaL_setmetatable(L, kImageDataMT);
}
int idata_gc(lua_State* L) {
    ImageData** p = (ImageData**)luaL_checkudata(L, 1, kImageDataMT);
    delete *p; *p = nullptr;
    return 0;
}
uint32_t argb_from(lua_State* L, int i) {      // r, g, b[, a] (0..1) или таблица {r, g, b, a}
    float c[4] = { 0, 0, 0, 1 };
    if (lua_istable(L, i)) for (int k = 0; k < 4; ++k) { lua_rawgeti(L, i, k + 1); if (lua_isnumber(L, -1)) c[k] = (float)lua_tonumber(L, -1); lua_pop(L, 1); }
    else for (int k = 0; k < 4; ++k) if (lua_isnumber(L, i + k)) c[k] = (float)lua_tonumber(L, i + k);
    return color_of(c[0], c[1], c[2], c[3]);
}
void push_argb(lua_State* L, uint32_t v) {
    lua_pushnumber(L, ((v >> 16) & 255) / 255.0); lua_pushnumber(L, ((v >> 8) & 255) / 255.0);
    lua_pushnumber(L, (v & 255) / 255.0);         lua_pushnumber(L, (v >> 24) / 255.0);
}
int idata_getWidth(lua_State* L) { lua_pushinteger(L, check_idata(L, 1)->w); return 1; }
int idata_getHeight(lua_State* L) { lua_pushinteger(L, check_idata(L, 1)->h); return 1; }
int idata_getDimensions(lua_State* L) { ImageData* d = check_idata(L, 1); lua_pushinteger(L, d->w); lua_pushinteger(L, d->h); return 2; }
int idata_getPixel(lua_State* L) {
    ImageData* d = check_idata(L, 1);
    int x = (int)luaL_checkinteger(L, 2), y = (int)luaL_checkinteger(L, 3);
    if (x < 0 || y < 0 || x >= d->w || y >= d->h) return luaL_error(L, "ImageData:getPixel: (%d, %d) вне %dx%d", x, y, d->w, d->h);
    push_argb(L, d->px[(size_t)y * d->w + x]);
    return 4;
}
int idata_setPixel(lua_State* L) {
    ImageData* d = check_idata(L, 1);
    int x = (int)luaL_checkinteger(L, 2), y = (int)luaL_checkinteger(L, 3);
    if (x < 0 || y < 0 || x >= d->w || y >= d->h) return luaL_error(L, "ImageData:setPixel: (%d, %d) вне %dx%d", x, y, d->w, d->h);
    d->px[(size_t)y * d->w + x] = argb_from(L, 4);
    return 0;
}
int idata_mapPixel(lua_State* L) {     // mapPixel(fn(x, y, r, g, b, a) -> r, g, b, a [, x, y, w, h])
    ImageData* d = check_idata(L, 1);
    luaL_checktype(L, 2, LUA_TFUNCTION);
    int x0 = (int)luaL_optinteger(L, 3, 0), y0 = (int)luaL_optinteger(L, 4, 0);
    int w = (int)luaL_optinteger(L, 5, d->w - x0), h = (int)luaL_optinteger(L, 6, d->h - y0);
    for (int y = std::max(0, y0); y < std::min(d->h, y0 + h); ++y)
        for (int x = std::max(0, x0); x < std::min(d->w, x0 + w); ++x) {
            uint32_t& v = d->px[(size_t)y * d->w + x];
            lua_pushvalue(L, 2); lua_pushinteger(L, x); lua_pushinteger(L, y); push_argb(L, v);
            lua_call(L, 6, 4);
            v = argb_from(L, -4);
            lua_pop(L, 4);
        }
    return 0;
}
int idata_paste(lua_State* L) {        // paste(src, dx, dy[, sx, sy, sw, sh])
    ImageData* d = check_idata(L, 1); ImageData* s = check_idata(L, 2);
    int dx = (int)luaL_checkinteger(L, 3), dy = (int)luaL_checkinteger(L, 4);
    int sx = (int)luaL_optinteger(L, 5, 0), sy = (int)luaL_optinteger(L, 6, 0);
    int sw = (int)luaL_optinteger(L, 7, s->w), sh = (int)luaL_optinteger(L, 8, s->h);
    for (int y = 0; y < sh; ++y)
        for (int x = 0; x < sw; ++x) {
            int X = dx + x, Y = dy + y, SX = sx + x, SY = sy + y;
            if (X < 0 || Y < 0 || X >= d->w || Y >= d->h || SX < 0 || SY < 0 || SX >= s->w || SY >= s->h) continue;
            d->px[(size_t)Y * d->w + X] = s->px[(size_t)SY * s->w + SX];
        }
    return 0;
}
// Сохранение: TGA (32 бита) или PNG без сжатия (deflate «stored») — без внешних библиотек
uint32_t crc32_of(const unsigned char* p, size_t n, uint32_t c = 0xFFFFFFFFu) {
    for (size_t i = 0; i < n; ++i) { c ^= p[i]; for (int k = 0; k < 8; ++k) c = (c >> 1) ^ (0xEDB88320u & (0u - (c & 1))); }
    return c;
}
void be32(std::string& s, uint32_t v) { s.push_back((char)(v >> 24)); s.push_back((char)(v >> 16)); s.push_back((char)(v >> 8)); s.push_back((char)v); }
void png_chunk(std::string& out, const char* type, const std::string& data) {
    be32(out, (uint32_t)data.size());
    std::string td = std::string(type, 4) + data;
    out += td;
    be32(out, crc32_of((const unsigned char*)td.data(), td.size()) ^ 0xFFFFFFFFu);
}
std::string encode_png(const ImageData& d) {
    std::string raw;
    raw.reserve((size_t)d.h * (d.w * 4 + 1));
    for (int y = 0; y < d.h; ++y) {
        raw.push_back(0);
        for (int x = 0; x < d.w; ++x) {
            uint32_t v = d.px[(size_t)y * d.w + x];
            raw.push_back((char)(v >> 16)); raw.push_back((char)(v >> 8)); raw.push_back((char)v); raw.push_back((char)(v >> 24));
        }
    }
    std::string z = "\x78\x01";
    uint32_t a = 1, b = 0;
    for (unsigned char c : raw) { a = (a + c) % 65521; b = (b + a) % 65521; }
    for (size_t off = 0; off < raw.size() || off == 0; ) {
        size_t n = std::min<size_t>(65535, raw.size() - off);
        bool last = off + n >= raw.size();
        z.push_back(last ? 1 : 0);
        z.push_back((char)(n & 255)); z.push_back((char)(n >> 8));
        z.push_back((char)(~n & 255)); z.push_back((char)((~n >> 8) & 255));
        z.append(raw, off, n);
        off += n;
        if (last) break;
    }
    be32(z, (b << 16) | a);
    std::string ihdr;
    be32(ihdr, (uint32_t)d.w); be32(ihdr, (uint32_t)d.h);
    ihdr += std::string("\x08\x06\x00\x00\x00", 5);
    std::string out = "\x89PNG\r\n\x1a\n";
    png_chunk(out, "IHDR", ihdr);
    png_chunk(out, "IDAT", z);
    png_chunk(out, "IEND", "");
    return out;
}
std::string encode_tga(const ImageData& d) {
    std::string out(18, '\0');
    out[2] = 2; out[12] = (char)(d.w & 255); out[13] = (char)(d.w >> 8); out[14] = (char)(d.h & 255); out[15] = (char)(d.h >> 8);
    out[16] = 32; out[17] = 0x28;                       // 32 бита, 8 бит альфы, строки сверху вниз
    for (uint32_t v : d.px) { out.push_back((char)v); out.push_back((char)(v >> 8)); out.push_back((char)(v >> 16)); out.push_back((char)(v >> 24)); }
    return out;
}
int idata_encode(lua_State* L) {       // encode("png"|"tga"[, файл]) -> строка; файл — в папку save/ (как love.filesystem)
    ImageData* d = check_idata(L, 1);
    std::string fmt = luaL_optstring(L, 2, "png");
    std::string bytes = fmt == "tga" ? encode_tga(*d) : encode_png(*d);
    if (lua_isstring(L, 3)) {
        std::string name = slashes(lua_tostring(L, 3));
        std::string path = is_abs(name) ? name : g_root + "\\save\\" + name;
        CreateDirectoryA((g_root + "\\save").c_str(), nullptr);
        std::ofstream f(path, std::ios::binary);
        if (!f) return luaL_error(L, "ImageData:encode: не удалось записать %s", path.c_str());
        f.write(bytes.data(), (std::streamsize)bytes.size());
    }
    lua_pushlstring(L, bytes.data(), bytes.size());
    return 1;
}
int idata_clone(lua_State* L) { push_idata(L, new ImageData(*check_idata(L, 1))); return 1; }

int i_newImageData(lua_State* L) {     // newImageData(w, h) | newImageData(путь)
    ImageData* d = new ImageData();
    if (lua_type(L, 1) == LUA_TNUMBER) {
        d->w = (int)luaL_checkinteger(L, 1); d->h = (int)luaL_checkinteger(L, 2);
        if (d->w <= 0 || d->h <= 0 || d->w > 8192 || d->h > 8192) { delete d; return luaL_error(L, "love.image.newImageData: размер 1..8192"); }
        d->px.assign((size_t)d->w * d->h, 0);
    } else {
        std::string err;
        if (!load_pixels(luaL_checkstring(L, 1), d->w, d->h, d->px, err)) { delete d; return luaL_error(L, "love.image.newImageData: %s", err.c_str()); }
    }
    push_idata(L, d);
    return 1;
}

int g_newImage(lua_State* L) {         // newImage(путь | ImageData)
    Image* img = new Image();
    if (luaL_testudata(L, 1, kImageDataMT)) {
        ImageData* d = check_idata(L, 1);
        img->tex.w = d->w; img->tex.h = d->h; img->tex.px = d->px;
    } else {
        std::string err;
        if (!load_pixels(luaL_checkstring(L, 1), img->tex.w, img->tex.h, img->tex.px, err)) {
            delete img;
            return luaL_error(L, "love.graphics.newImage: %s", err.c_str());
        }
    }
    *(Image**)lua_newuserdatauv(L, sizeof(Image*), 0) = img;
    luaL_setmetatable(L, kImageMT);
    return 1;
}
int image_replacePixels(lua_State* L) {  // Image:replacePixels(ImageData) — тот же размер
    Image* img = check_image(L, 1);
    ImageData* d = check_idata(L, 2);
    if (d->w != img->tex.w || d->h != img->tex.h) return luaL_error(L, "Image:replacePixels: размер %dx%d, а у картинки %dx%d", d->w, d->h, img->tex.w, img->tex.h);
    img->tex.px = d->px;
    img->tex.dirty = true;
    return 0;
}
int image_setWrap(lua_State* L) { const char* m = luaL_optstring(L, 2, "clamp"); check_image(L, 1)->tex.wrap = strcmp(m, "repeat") == 0 || strcmp(m, "mirroredrepeat") == 0; return 0; }
int g_newQuad(lua_State* L) {      // newQuad(x, y, w, h, sw, sh) | newQuad(x, y, w, h, texture)
    Quad* q = (Quad*)lua_newuserdatauv(L, sizeof(Quad), 0);
    q->x = (float)luaL_checknumber(L, 1); q->y = (float)luaL_checknumber(L, 2);
    q->w = (float)luaL_checknumber(L, 3); q->h = (float)luaL_checknumber(L, 4);
    if (luaL_testudata(L, 5, kImageMT)) { Tex* t = tex_of(check_image(L, 5)); q->sw = (float)t->w; q->sh = (float)t->h; }
    else { q->sw = (float)luaL_checknumber(L, 5); q->sh = (float)luaL_checknumber(L, 6); }
    luaL_setmetatable(L, kQuadMT);
    return 1;
}

int g_push(lua_State* L) {
    g_st.stack.push_back(g_st.m);
    (void)L;
    return 0;
}
int g_pop(lua_State* L) {
    if (g_st.stack.empty()) return luaL_error(L, "love.graphics.pop: стек трансформаций пуст");
    g_st.m = g_st.stack.back(); g_st.stack.pop_back();
    return 0;
}
int g_origin(lua_State*) { g_st.m = Mat(); return 0; }
int g_translate(lua_State* L) { g_st.m.translate((float)luaL_checknumber(L, 1), (float)luaL_checknumber(L, 2)); return 0; }
int g_scale(lua_State* L) { float sx = (float)luaL_checknumber(L, 1); g_st.m.scale(sx, num(L, 2, sx)); return 0; }
int g_rotate(lua_State* L) { g_st.m.rotate((float)luaL_checknumber(L, 1)); return 0; }
int g_shear(lua_State* L) { g_st.m.shear((float)luaL_checknumber(L, 1), (float)luaL_checknumber(L, 2)); return 0; }
int g_transformPoint(lua_State* L) {
    float X, Y; g_st.m.apply((float)luaL_checknumber(L, 1), (float)luaL_checknumber(L, 2), X, Y);
    lua_pushnumber(L, X); lua_pushnumber(L, Y); return 2;
}
int g_inverseTransformPoint(lua_State* L) {
    const Mat& m = g_st.m;
    float det = m.a * m.d - m.b * m.c;
    float x = (float)luaL_checknumber(L, 1) - m.x, y = (float)luaL_checknumber(L, 2) - m.y;
    if (std::fabs(det) < 1e-9f) { lua_pushnumber(L, x); lua_pushnumber(L, y); return 2; }
    lua_pushnumber(L, (m.d * x - m.c * y) / det);
    lua_pushnumber(L, (-m.b * x + m.a * y) / det);
    return 2;
}

int g_setScissor(lua_State* L) {
    flush();
    if (lua_gettop(L) == 0 || lua_isnil(L, 1)) g_st.scissor = false;
    else {
        float x = (float)luaL_checknumber(L, 1), y = (float)luaL_checknumber(L, 2), w = (float)luaL_checknumber(L, 3), h = (float)luaL_checknumber(L, 4);
        g_st.scissor = true;
        g_st.sr = RECT{ (LONG)std::floor(x), (LONG)std::floor(y), (LONG)std::floor(x + std::max(w, 0.0f)), (LONG)std::floor(y + std::max(h, 0.0f)) };
    }
    apply_scissor();
    return 0;
}
int g_intersectScissor(lua_State* L) {
    float x = (float)luaL_checknumber(L, 1), y = (float)luaL_checknumber(L, 2), w = (float)luaL_checknumber(L, 3), h = (float)luaL_checknumber(L, 4);
    flush();
    RECT r = { (LONG)std::floor(x), (LONG)std::floor(y), (LONG)std::floor(x + std::max(w, 0.0f)), (LONG)std::floor(y + std::max(h, 0.0f)) };
    if (g_st.scissor) {
        r.left = std::max(r.left, g_st.sr.left); r.top = std::max(r.top, g_st.sr.top);
        r.right = std::max(r.left, std::min(r.right, g_st.sr.right)); r.bottom = std::max(r.top, std::min(r.bottom, g_st.sr.bottom));
    }
    g_st.scissor = true; g_st.sr = r;
    apply_scissor();
    return 0;
}
int g_getScissor(lua_State* L) {
    if (!g_st.scissor) return 0;
    lua_pushinteger(L, g_st.sr.left); lua_pushinteger(L, g_st.sr.top);
    lua_pushinteger(L, g_st.sr.right - g_st.sr.left); lua_pushinteger(L, g_st.sr.bottom - g_st.sr.top);
    return 4;
}

int g_setLineWidth(lua_State* L) { g_st.line_width = (float)luaL_checknumber(L, 1); return 0; }
int g_getLineWidth(lua_State* L) { lua_pushnumber(L, g_st.line_width); return 1; }
int g_setLineStyle(lua_State* L) { g_st.line_style = luaL_checkstring(L, 1); return 0; }
int g_getLineStyle(lua_State* L) { lua_pushstring(L, g_st.line_style.c_str()); return 1; }
int g_setLineJoin(lua_State* L) { g_st.line_join = luaL_checkstring(L, 1); return 0; }
int g_getLineJoin(lua_State* L) { lua_pushstring(L, g_st.line_join.c_str()); return 1; }
int g_setPointSize(lua_State* L) { g_st.point_size = (float)luaL_checknumber(L, 1); return 0; }
int g_getPointSize(lua_State* L) { lua_pushnumber(L, g_st.point_size); return 1; }
int g_setBlendMode(lua_State* L) { flush(); g_st.blend = luaL_checkstring(L, 1); apply_blend(); return 0; }
int g_getBlendMode(lua_State* L) { lua_pushstring(L, g_st.blend.c_str()); lua_pushstring(L, "alphamultiply"); return 2; }

int g_getWidth(lua_State* L) { lua_pushinteger(L, screen_width()); return 1; }
int g_getHeight(lua_State* L) { lua_pushinteger(L, screen_height()); return 1; }
int g_getDimensions(lua_State* L) { lua_pushinteger(L, screen_width()); lua_pushinteger(L, screen_height()); return 2; }
int g_reset(lua_State*) { reset_state(); return 0; }

int g_stencil(lua_State*) {
    if (!g_warned_stencil) { g_warned_stencil = true; log_line("love.graphics.stencil/setStencilTest не поддерживаются в bp-lua (вызовы пропускаются)"); }
    return 0;
}
int g_setShader(lua_State* L) {
    if (!lua_isnoneornil(L, 1) && !g_warned_shader) { g_warned_shader = true; log_line("love.graphics.setShader: шейдеры не поддерживаются в bp-lua"); }
    return 0;
}
int g_unsupported(lua_State* L) {
    return luaL_error(L, "%s не поддерживается в bp-lua", lua_tostring(L, lua_upvalueindex(1)));
}
int g_setCanvas(lua_State* L) {
    if (!lua_isnoneornil(L, 1)) return luaL_error(L, "love.graphics.setCanvas: холсты (Canvas) не поддерживаются в bp-lua");
    return 0;
}
int g_getStats(lua_State* L) {
    lua_createtable(L, 0, 4);
    lua_pushinteger(L, g_stat_calls + (g_vb.empty() ? 0 : 1)); lua_setfield(L, -2, "drawcalls");
    lua_pushinteger(L, g_stat_verts); lua_setfield(L, -2, "vertices");   // своё поле: вершин с начала кадра
    lua_pushinteger(L, 0); lua_setfield(L, -2, "texturememory");
    return 1;
}
int g_isActive(lua_State* L) { lua_pushboolean(L, g_in_draw); return 1; }
int g_getDefaultFilter(lua_State* L) { lua_pushstring(L, "linear"); lua_pushstring(L, "linear"); return 2; }

} // namespace

// ===================================================================== публичное
bool imagedata_get(lua_State* L, int idx, int& w, int& h, const uint32_t*& px) {
    if (!luaL_testudata(L, idx, kImageDataMT)) return false;
    ImageData* d = check_idata(L, idx);
    w = d->w; h = d->h; px = d->px.data();
    return true;
}
void imagedata_push(lua_State* L, int w, int h, std::vector<uint32_t>&& px) {
    ImageData* d = new ImageData();
    d->w = w; d->h = h; d->px = std::move(px);
    push_idata(L, d);
}

// До первого кадра размер берём у окна игры
int  screen_width()  { if (g_w) return g_w; RECT r; HWND h = input_window(); return (h && GetClientRect(h, &r) && r.right) ? r.right : 1280; }
int  screen_height() { if (g_h) return g_h; RECT r; HWND h = input_window(); return (h && GetClientRect(h, &r) && r.bottom) ? r.bottom : 720; }
bool in_draw() { return g_in_draw; }
std::string root_dir() { return g_root; }
void set_root_dir(const std::string& d) { g_root = d; }
void set_game_dir(const std::string& d) { g_game_dir = d; }
std::string game_dir() { return g_game_dir; }
void set_search_dirs(const std::vector<std::string>& dirs) { g_search = dirs; }

// love.image — на вершине стека таблица
void open_image(lua_State* L) {
    static const luaL_Reg fns[] = { { "newImageData", i_newImageData }, { nullptr, nullptr } };
    lua_newtable(L);
    luaL_setfuncs(L, fns, 0);
}
// love.graphics._setSearchPaths({папки}) — ядро (bp/love.lua) передаёт папки модов
int g_setSearchPaths(lua_State* L) {
    luaL_checktype(L, 1, LUA_TTABLE);
    std::vector<std::string> dirs;
    for (lua_Integer i = 1; ; ++i) {
        lua_rawgeti(L, 1, i);
        if (!lua_isstring(L, -1)) { lua_pop(L, 1); break; }
        dirs.push_back(slashes(lua_tostring(L, -1)));
        lua_pop(L, 1);
    }
    g_search = dirs;
    return 0;
}
int g_getGameDir(lua_State* L) { lua_pushstring(L, g_game_dir.c_str()); return 1; }

// love.graphics._gameImage(слот) -> Image текстуры игры (bp.texture.image); пока текстуры нет, ничего не рисует
int g_gameImage(lua_State* L) {
    lua_Integer s = luaL_checkinteger(L, 1);
    Image* img = new Image();
    img->tex.game_slot = (int)s;
    img->tex.external = true;
    *(Image**)lua_newuserdatauv(L, sizeof(Image*), 0) = img;
    luaL_setmetatable(L, kImageMT);
    return 1;
}
// love.graphics._captureImage(слот) -> Image, который всегда показывает последний захват слота
int g_captureImage(lua_State* L) {
    lua_Integer s = luaL_checkinteger(L, 1);
    if (s < 0 || s >= kCaptureSlots) return luaL_error(L, "слот захвата 0..%d", kCaptureSlots - 1);
    Image* img = new Image();
    img->tex.ext = &g_cap[s].tex;
    *(Image**)lua_newuserdatauv(L, sizeof(Image*), 0) = img;
    luaL_setmetatable(L, kImageMT);
    return 1;
}
// love.graphics._captureAge(слот) -> секунд с последнего захвата (nil — захвата не было)
int g_captureAge(lua_State* L) {
    lua_Integer s = luaL_checkinteger(L, 1);
    if (s < 0 || s >= kCaptureSlots || g_cap[s].at < 0 || !g_cap[s].tex.t) return 0;
    lua_pushnumber(L, time_now() - g_cap[s].at);
    return 1;
}

bool capture_begin(int slot) {
    if (slot < 0 || slot >= kCaptureSlots || !g_dev) return false;
    Capture& c = g_cap[slot];
    if (c.on) return false;
    IDirect3DDevice9* dev = g_dev;
    IDirect3DSurface9* cur = nullptr;
    if (FAILED(dev->GetRenderTarget(0, &cur)) || !cur) return false;
    D3DSURFACE_DESC d;
    cur->GetDesc(&d);
    if (c.tex.t && (c.tex.w != (int)d.Width || c.tex.h != (int)d.Height || c.tex.dev != dev)) { c.tex.t->Release(); c.tex.t = nullptr; }
    if (!c.tex.t) {
        if (FAILED(dev->CreateTexture(d.Width, d.Height, 1, D3DUSAGE_RENDERTARGET, D3DFMT_A8R8G8B8, D3DPOOL_DEFAULT, &c.tex.t, nullptr))) {
            c.tex.t = nullptr;
            cur->Release();
            return false;
        }
        c.tex.w = (int)d.Width; c.tex.h = (int)d.Height; c.tex.dev = dev;
        c.tex.external = true; c.tex.dirty = false;
    }
    IDirect3DSurface9* s = nullptr;
    if (FAILED(c.tex.t->GetSurfaceLevel(0, &s)) || !s) { cur->Release(); return false; }
    dev->GetViewport(&c.vp);
    dev->SetRenderTarget(0, s);
    s->Release();
    dev->SetViewport(&c.vp);                        // SetRenderTarget сбрасывает область вывода
    D3DVIEWPORT9 full = { 0, 0, d.Width, d.Height, 0.0f, 1.0f };
    dev->SetViewport(&full);
    dev->Clear(0, nullptr, D3DCLEAR_TARGET, 0, 1.0f, 0);
    dev->SetViewport(&c.vp);
    c.prev = cur;
    c.on = true;
    return true;
}

void capture_end(int slot) {
    if (slot < 0 || slot >= kCaptureSlots) return;
    Capture& c = g_cap[slot];
    if (!c.on) return;
    if (g_dev && c.prev) { g_dev->SetRenderTarget(0, c.prev); g_dev->SetViewport(&c.vp); }
    if (c.prev) c.prev->Release();
    c.prev = nullptr;
    c.on = false;
    c.at = time_now();
}

void draw_cursor() {
    if (!captured() || !cursor_visible()) return;
    float x, y;
    mouse_position(x, y);
    Mat keep = g_st.m;
    g_st.m = Mat();
    float r = g_st.r, g = g_st.g, b = g_st.b, a = g_st.a;
    // стрелка: чёрная обводка и белая заливка
    g_st.r = g_st.g = g_st.b = 0; g_st.a = 1;
    tri_fill(x - 1, y - 2, x - 1, y + 19, x + 14, y + 14);
    g_st.r = g_st.g = g_st.b = 1;
    tri_fill(x, y, x, y + 15, x + 10, y + 12);
    g_st.m = keep; g_st.r = r; g_st.g = g; g_st.b = b; g_st.a = a;
}

// Состояние устройства для рисования 2D модов поверх текущей цели (w x h)
void setup_states(IDirect3DDevice9* dev, UINT w, UINT h) {
    D3DVIEWPORT9 vp = { 0, 0, w, h, 0.0f, 1.0f };
    dev->SetViewport(&vp);
    dev->SetPixelShader(nullptr);
    dev->SetVertexShader(nullptr);
    dev->SetFVF(kFVF);
    dev->SetRenderState(D3DRS_ZENABLE, FALSE);
    dev->SetRenderState(D3DRS_ZWRITEENABLE, FALSE);
    dev->SetRenderState(D3DRS_ALPHABLENDENABLE, TRUE);
    dev->SetRenderState(D3DRS_ALPHATESTENABLE, FALSE);
    dev->SetRenderState(D3DRS_CULLMODE, D3DCULL_NONE);
    dev->SetRenderState(D3DRS_LIGHTING, FALSE);
    dev->SetRenderState(D3DRS_FOGENABLE, FALSE);
    dev->SetRenderState(D3DRS_STENCILENABLE, FALSE);
    dev->SetRenderState(D3DRS_COLORWRITEENABLE, 0xF);
    dev->SetRenderState(D3DRS_SRGBWRITEENABLE, FALSE);
    dev->SetRenderState(D3DRS_SEPARATEALPHABLENDENABLE, FALSE);
    dev->SetRenderState(D3DRS_FILLMODE, D3DFILL_SOLID);
    dev->SetRenderState(D3DRS_SHADEMODE, D3DSHADE_GOURAUD);
    dev->SetRenderState(D3DRS_CLIPPING, TRUE);
    dev->SetTextureStageState(0, D3DTSS_COLOROP, D3DTOP_MODULATE);
    dev->SetTextureStageState(0, D3DTSS_COLORARG1, D3DTA_TEXTURE);
    dev->SetTextureStageState(0, D3DTSS_COLORARG2, D3DTA_DIFFUSE);
    dev->SetTextureStageState(0, D3DTSS_ALPHAOP, D3DTOP_MODULATE);
    dev->SetTextureStageState(0, D3DTSS_ALPHAARG1, D3DTA_TEXTURE);
    dev->SetTextureStageState(0, D3DTSS_ALPHAARG2, D3DTA_DIFFUSE);
    dev->SetTextureStageState(0, D3DTSS_TEXCOORDINDEX, 0);
    dev->SetTextureStageState(0, D3DTSS_TEXTURETRANSFORMFLAGS, D3DTTFF_DISABLE);
    dev->SetTextureStageState(1, D3DTSS_COLOROP, D3DTOP_DISABLE);
    dev->SetTextureStageState(1, D3DTSS_ALPHAOP, D3DTOP_DISABLE);
    dev->SetSamplerState(0, D3DSAMP_ADDRESSU, D3DTADDRESS_CLAMP);
    dev->SetSamplerState(0, D3DSAMP_ADDRESSV, D3DTADDRESS_CLAMP);
    dev->SetSamplerState(0, D3DSAMP_MIPFILTER, D3DTEXF_NONE);
    dev->SetSamplerState(0, D3DSAMP_SRGBTEXTURE, FALSE);
}

// Слой «под HUD»: номер кадра, в котором он уже нарисован; нужен ли он модам (ставит love.lua)
static bool device_available=true;
int g_frame_no = 0, g_under_done = -1;
DWORD g_render_thread = 0;

// Нарисовать событие Lua в текущей сцене (BeginScene уже был): состояние устройства сохраняется и возвращается
void draw_event_in_scene(IDirect3DDevice9* dev, const char* ev, UINT w, UINT h) {
    IDirect3DStateBlock9* sb = nullptr;
    if (FAILED(dev->CreateStateBlock(D3DSBT_ALL, &sb))||!sb) return;
    setup_states(dev, w, h);
    g_btex = nullptr;
    reset_state();
    g_in_draw = true;
    try { LuaHost::get().fire_event(ev); } catch (...) { logf("исключение C++ в событии %s", ev); }
    g_st.scissor = false; apply_scissor();
    g_st.blend = "alpha"; apply_blend();
    flush();
    g_in_draw = false;
    dev->SetTexture(0, nullptr);
    if (sb) { sb->Apply(); sb->Release(); }
}

void render_under_hud() {
    if (!device_available || !g_under_wanted || !g_dev || g_under_done == g_frame_no || g_in_draw) return;
    if (GetCurrentThreadId() != g_render_thread || !LuaHost::get().running()) return;
    g_under_done = g_frame_no;
    IDirect3DSurface9* rt = nullptr;
    if (FAILED(g_dev->GetRenderTarget(0, &rt)) || !rt) return;
    D3DSURFACE_DESC desc;
    rt->GetDesc(&desc);
    rt->Release();
    draw_event_in_scene(g_dev, "draw_under", desc.Width, desc.Height);
}

void render_overlay(IDirect3DDevice9* dev) {
    {
        std::vector<IDirect3DTexture9*> trash;
        { std::lock_guard<std::mutex> l(g_trash_mu); trash.swap(g_trash); }
        for (auto* t : trash) t->Release();
    }
    g_render_thread = GetCurrentThreadId();
    int frame = g_frame_no++;
    if (!device_available || !dev || !LuaHost::get().running()) return;
    count_frame();
    IDirect3DSurface9* bb = nullptr;
    if (FAILED(dev->GetBackBuffer(0, 0, D3DBACKBUFFER_TYPE_MONO, &bb)) || !bb) return;
    D3DSURFACE_DESC desc;
    bb->GetDesc(&desc);
    IDirect3DSurface9* old_rt = nullptr;
    dev->GetRenderTarget(0, &old_rt);
    IDirect3DStateBlock9* sb = nullptr;
    if (FAILED(dev->CreateStateBlock(D3DSBT_ALL, &sb))||!sb) {if(old_rt)old_rt->Release();bb->Release();return;}

    g_dev = dev; g_w = (int)desc.Width; g_h = (int)desc.Height;
    if (g_white.px.empty()) { g_white.w = g_white.h = 1; g_white.px.assign(1, 0xFFFFFFFFu); }

    dev->SetRenderTarget(0, bb);
    setup_states(dev, desc.Width, desc.Height);

    if (SUCCEEDED(dev->BeginScene())) {
        if (g_under_wanted && g_under_done != frame) {          // HUD в этом кадре не рисовался
            g_under_done = frame;
            draw_event_in_scene(dev, "draw_under", desc.Width, desc.Height);
            setup_states(dev, desc.Width, desc.Height);
        }
        g_btex = nullptr;
        reset_state();
        g_in_draw = true;
        g_stat_calls = 0; g_stat_verts = 0;
        try { LuaHost::get().fire_event("draw"); } catch (...) { log_line("исключение C++ в событии draw"); }
        g_st.scissor = false; apply_scissor();
        g_st.blend = "alpha"; apply_blend();
        draw_cursor();
        flush();
        g_in_draw = false;
        dev->EndScene();
    }
    dev->SetTexture(0, nullptr);
    if (sb) { sb->Apply(); sb->Release(); }
    if (old_rt) { dev->SetRenderTarget(0, old_rt); old_rt->Release(); }
    bb->Release();
}

void set_game_texture_resolver(IDirect3DTexture9* (*fn)(int)) { g_game_resolver = fn; }

void set_device_available(bool ready,IDirect3DDevice9* dev){
    if(!ready&&device_available)before_reset(dev);
    device_available=ready;
}
void before_reset(IDirect3DDevice9*) {
    device_available=false;
    g_dev=nullptr;g_btex=nullptr;g_vb.clear();g_in_draw=false;
    // D3DPOOL_MANAGED-текстуры переживают Reset; цели захвата (D3DPOOL_DEFAULT) — нет, их пересоздаём
    capture_release_all();
    std::vector<IDirect3DTexture9*> trash;
    { std::lock_guard<std::mutex> l(g_trash_mu); trash.swap(g_trash); }
    for (auto* t : trash) t->Release();
}

void open_graphics(lua_State* L) {
    static const luaL_Reg font_m[] = {
        { "getWidth", font_getWidth }, { "getHeight", font_getHeight }, { "getLineHeight", font_getLineHeight },
        { "setLineHeight", font_setLineHeight }, { "getAscent", font_getAscent }, { "getDescent", font_getDescent },
        { "getBaseline", font_getBaseline }, { "getWrap", font_getWrap }, { "hasGlyphs", font_hasGlyphs },
        { "setFilter", font_setFilter }, { "getFilter", font_getFilter }, { "getDPIScale", ret_one },
        { "setFallbacks", noop }, { nullptr, nullptr } };
    static const luaL_Reg image_m[] = {
        { "getWidth", image_getWidth }, { "getHeight", image_getHeight }, { "getDimensions", image_getDimensions },
        { "getPixelWidth", image_getWidth }, { "getPixelHeight", image_getHeight }, { "getPixelDimensions", image_getDimensions },
        { "setFilter", image_setFilter }, { "getFilter", image_getFilter }, { "setWrap", image_setWrap }, { "getWrap", image_getWrap },
        { "replacePixels", image_replacePixels },
        { "setMipmapFilter", noop }, { "getDPIScale", ret_one }, { nullptr, nullptr } };
    static const luaL_Reg quad_m[] = {
        { "getViewport", quad_getViewport }, { "setViewport", quad_setViewport },
        { "getTextureDimensions", quad_getTextureDimensions }, { nullptr, nullptr } };
    make_mt(L, kFontMT, "Font", font_m, font_gc);
    make_mt(L, kImageMT, "Image", image_m, image_gc);
    make_mt(L, kQuadMT, "Quad", quad_m, nullptr);
    static const luaL_Reg idata_m[] = {
        { "getWidth", idata_getWidth }, { "getHeight", idata_getHeight }, { "getDimensions", idata_getDimensions },
        { "getPixel", idata_getPixel }, { "setPixel", idata_setPixel }, { "mapPixel", idata_mapPixel },
        { "paste", idata_paste }, { "encode", idata_encode }, { "clone", idata_clone }, { nullptr, nullptr } };
    make_mt(L, kImageDataMT, "ImageData", idata_m, idata_gc);

    static const luaL_Reg fns[] = {
        { "setColor", g_setColor }, { "getColor", g_getColor },
        { "setBackgroundColor", g_setBackgroundColor }, { "getBackgroundColor", g_getBackgroundColor },
        { "_setDrawUnder", g_setDrawUnder },
        { "rectangle", g_rectangle }, { "line", g_line }, { "polygon", g_polygon }, { "circle", g_circle },
        { "ellipse", g_ellipse }, { "arc", g_arc }, { "points", g_points },
        { "print", g_print }, { "printf", g_printf }, { "draw", g_draw },
        { "newFont", g_newFont }, { "setNewFont", g_setNewFont }, { "setFont", g_setFont }, { "getFont", g_getFont },
        { "newImage", g_newImage }, { "newQuad", g_newQuad },
        { "_setSearchPaths", g_setSearchPaths }, { "getGameDirectory", g_getGameDir },
        { "_captureImage", g_captureImage }, { "_captureAge", g_captureAge }, { "_gameImage", g_gameImage },
        { "push", g_push }, { "pop", g_pop }, { "origin", g_origin }, { "translate", g_translate },
        { "scale", g_scale }, { "rotate", g_rotate }, { "shear", g_shear },
        { "transformPoint", g_transformPoint }, { "inverseTransformPoint", g_inverseTransformPoint },
        { "setScissor", g_setScissor }, { "intersectScissor", g_intersectScissor }, { "getScissor", g_getScissor },
        { "setLineWidth", g_setLineWidth }, { "getLineWidth", g_getLineWidth },
        { "setLineStyle", g_setLineStyle }, { "getLineStyle", g_getLineStyle },
        { "setLineJoin", g_setLineJoin }, { "getLineJoin", g_getLineJoin },
        { "setPointSize", g_setPointSize }, { "getPointSize", g_getPointSize },
        { "setBlendMode", g_setBlendMode }, { "getBlendMode", g_getBlendMode },
        { "getWidth", g_getWidth }, { "getHeight", g_getHeight }, { "getDimensions", g_getDimensions },
        { "getPixelWidth", g_getWidth }, { "getPixelHeight", g_getHeight }, { "getPixelDimensions", g_getDimensions },
        { "getDPIScale", ret_one }, { "reset", g_reset }, { "isActive", g_isActive },
        { "stencil", g_stencil }, { "setStencilTest", g_stencil }, { "setShader", g_setShader },
        { "setCanvas", g_setCanvas }, { "getCanvas", noop }, { "clear", noop }, { "present", noop },
        { "setDefaultFilter", noop }, { "getDefaultFilter", g_getDefaultFilter }, { "setColorMask", noop },
        { "setWireframe", noop }, { "getStats", g_getStats },
        { nullptr, nullptr } };
    lua_newtable(L);
    luaL_setfuncs(L, fns, 0);
    for (const char* n : { "newCanvas", "newShader", "newMesh", "newSpriteBatch", "newParticleSystem", "newText", "newVideo", "captureScreenshot" }) {
        lua_pushfstring(L, "love.graphics.%s", n);
        lua_pushcclosure(L, g_unsupported, 1);
        lua_setfield(L, -2, n);
    }
}

} // namespace gfx
} // namespace bp
