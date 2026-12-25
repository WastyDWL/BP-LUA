"""Современный вид окон игры (инвентарь, модификация, миссии, карта, параметры, блокнот) и панели оружия.

Окна рисуются из атласа hud/hud3_g.tga (вкладки, рамки, ячейки, панель 1…0, флажки карты, галочки; вариант
hud3_b — та же раскладка) — найдено трассировкой текстур (F8 в modern_ui). Берёт атласы и перекрашивает их попиксельно, сохраняя раскладку и прозрачность — все координаты
текстур, которыми пользуется игра, остаются на месте, поэтому иконки (модели), карта, тексты и логика окон не
меняются. Стиль — как у HUD gta_hud: тёмный графит, тонкие светлые канты, янтарный акцент.

    python tools/make_modern_ui.py [папка игры]

Результат: mods/singleplayer/modern_ui/ui/*.tga — мод modern_ui (Lua, bp.texture.keep) подставляет их вместо
текстур игры. Превью — build/modern_ui_preview/*.png.
"""
import os
import sys

from PIL import Image, ImageFilter

if len(sys.argv) != 2:
    raise SystemExit('Usage: python tools/make_modern_ui.py "path/to/Xenus"')
GAME = os.path.abspath(sys.argv[1])
if not any(n.lower() == "xenus.exe" for n in os.listdir(GAME)):
    raise SystemExit("XENUS.EXE not found in the selected folder")
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, "mods", "singleplayer", "modern_ui", "ui")
PREVIEW = os.path.join(ROOT, "build", "modern_ui_preview")

DARK = (14, 16, 19)       # глубина панелей
MID = (34, 38, 44)        # плоскости
LIGHT = (128, 134, 142)   # канты, рёбра
EDGE = (176, 182, 190)    # самые светлые блики
AMBER = (237, 168, 61)    # акцент (как у HUD и диалогов)

# Не перекрашивать: иконки, цифры, курсор и цветные элементы (x0, y0, x1, y1 в пикселях атласа)
KEEP = {
    "menudetail.tga": [(0, 460, 512, 512)],                                    # курсоры
    "menudetail1.tga": [(0, 330, 512, 512)],                                   # служебные надписи
    # hud3_g/hud3_b: силуэты, цветные метки, полосы состояния, флажки, галочки, иконки справа, руль, канистра
    "hud3_g.tga": [(36, 140, 76, 250), (96, 250, 172, 292), (180, 118, 386, 210), (455, 220, 512, 382),
                   (446, 394, 482, 432)],
    "hud2.tga": [(244, 0, 296, 50), (286, 126, 322, 164), (360, 124, 396, 166), (362, 180, 398, 218),
                 (420, 190, 512, 256), (0, 256, 512, 512)],
}
KEEP["hud3_b.tga"] = KEEP["hud3_g.tga"]
# Иконки на фоне кнопок: в этих областях остаются только цветные пиксели (сама иконка), фон перекрашивается
ICONS = {"hud3_g.tga": [(196, 212, 230, 246), (246, 212, 280, 246), (196, 252, 230, 288), (246, 252, 280, 288),
                        (300, 250, 350, 302), (384, 250, 432, 302), (8, 390, 46, 434), (84, 388, 118, 434)]}
ICONS["hud3_b.tga"] = ICONS["hud3_g.tga"]
# Янтарный акцент: активная вкладка — черта снизу; рамка выделенной ячейки
ACCENTS = {"menudetail.tga": [(172, 40, 336, 43)],
           "hud3_g.tga": [(180, 343, 306, 348), (390, 378, 444, 434)]}
ACCENTS["hud3_b.tga"] = ACCENTS["hud3_g.tga"]
# Области, которые рисуются заново (x0, y0, x1, y1, цвет сверху, цвет снизу, прозрачность): форма и прозрачные
# края — от оригинала, заливка — ровный градиент без «металла» и сканлайнов; верхняя строка — светлый кант
PAINT = {
    "hud3_g.tga": [
        (180, 311, 306, 343, (46, 51, 58), (26, 29, 34), 238),   # активная вкладка
        (180, 350, 306, 385, (24, 27, 31), (14, 16, 19), 205),   # вкладка
        (308, 311, 456, 332, (40, 44, 50), (24, 27, 31), 225),   # кнопка
        (308, 333, 456, 352, (24, 27, 31), (14, 16, 19), 205),   # кнопка нажатая/неактивная
    ],
}
PAINT["hud3_b.tga"] = PAINT["hud3_g.tga"]


def smoothstep(a, b, x):
    t = min(1.0, max(0.0, (x - a) / float(b - a)))
    return t * t * (3 - 2 * t)


def lerp(c1, c2, t):
    return tuple(int(round(c1[i] + (c2[i] - c1[i]) * t)) for i in range(3))


def tone(l):
    """Яркость оригинала (0..255) -> цвет новой палитры."""
    c = lerp(DARK, MID, smoothstep(10, 80, l))
    c = lerp(c, LIGHT, smoothstep(85, 170, l))
    return lerp(c, EDGE, smoothstep(185, 245, l))


def in_rects(rects, x, y):
    return any(x0 <= x < x1 and y0 <= y < y1 for (x0, y0, x1, y1) in rects)


def keep(name, x, y):
    for (x0, y0, x1, y1) in KEEP.get(name, ()):
        if x0 <= x < x1 and y0 <= y < y1:
            return True
    return False


def restyle(name):
    src = Image.open(os.path.join(GAME, "TEXTURES", "HUD", name)).convert("RGBA")
    w, h = src.size
    # яркость, сглаженная по вертикали: уходят мелкие горизонтальные «сканлайны» панелей
    lum = src.convert("L")
    soft = lum.filter(ImageFilter.BoxBlur(1)).filter(ImageFilter.BoxBlur(1))
    # прозрачность тоже полосатая (строки через одну): сглаживаем её внутри панелей, края оставляем
    alpha = src.getchannel("A")
    asoft = alpha.filter(ImageFilter.BoxBlur(1)).filter(ImageFilter.BoxBlur(1))
    px, sl, ol, sa = src.load(), soft.load(), lum.load(), asoft.load()
    out = Image.new("RGBA", (w, h))
    po = out.load()
    for y in range(h):
        for x in range(w):
            r, g, b, a = px[x, y]
            if a == 0 or keep(name, x, y):
                po[x, y] = (r, g, b, a)
                continue
            mx, mn = max(r, g, b), min(r, g, b)
            sat = (mx - mn) / float(mx) if mx else 0.0
            if sat > 0.28 and in_rects(ICONS.get(name, ()), x, y):
                po[x, y] = (r, g, b, a)
                continue
            # насыщенные не-сине-зелёные пиксели (красное, золото) — это иконки и метки: не трогать
            if sat > 0.45 and not (g >= r and (g >= b or b >= r)):
                po[x, y] = (r, g, b, a)
                continue
            # резкие рёбра (сильный перепад с соседями) оставляем чёткими — канты, стрелки
            l_orig = ol[x, y]
            l = sl[x, y] if abs(l_orig - sl[x, y]) < 28 else l_orig
            c = tone(l)
            av = sa[x, y] if abs(a - sa[x, y]) < 70 else a
            # панели — «тёмное стекло»: плотнее оригинала, чтобы текст читался на любом фоне
            na = int(min(232, max(av * 1.3, 150))) if av > 40 else int(av)
            po[x, y] = (c[0], c[1], c[2], na)
    for (x0, y0, x1, y1, top, bottom, alpha) in PAINT.get(name, ()):
        for y in range(y0, min(y1, h)):
            t = (y - y0) / float(max(1, y1 - y0 - 1))
            c = lerp(top, bottom, t)
            for x in range(x0, min(x1, w)):
                if px[x, y][3] == 0:
                    continue
                edge = y == y0 or px[x, y - 1][3] == 0
                side = px[x - 1, y][3] == 0 or (x + 1 < w and px[x + 1, y][3] == 0)
                if edge:
                    po[x, y] = LIGHT + (200,)
                elif side:
                    po[x, y] = lerp(c, LIGHT, 0.45) + (alpha,)
                else:
                    po[x, y] = c + (alpha,)
    for (x0, y0, x1, y1) in ACCENTS.get(name, ()):
        for y in range(y0, min(y1, h)):
            for x in range(x0, min(x1, w)):
                if px[x, y][3] > 0:
                    po[x, y] = AMBER + (255,)
    return src, out


def preview(img, path):
    bg = Image.new("RGBA", img.size, (92, 108, 84, 255))
    bg.alpha_composite(img)
    bg.convert("RGB").resize((img.size[0] * 2, img.size[1] * 2), Image.NEAREST).save(path)


def main():
    os.makedirs(OUT, exist_ok=True)
    os.makedirs(PREVIEW, exist_ok=True)
    for name in ("hud3_g.tga", "hud3_b.tga"):
        src, out = restyle(name)
        out.save(os.path.join(OUT, name))            # TGA 32 бит без сжатия — D3DX читает
        preview(src, os.path.join(PREVIEW, name[:-4] + "_old.png"))
        preview(out, os.path.join(PREVIEW, name[:-4] + "_new.png"))
        print("готово:", name, out.size)


if __name__ == "__main__":
    main()
