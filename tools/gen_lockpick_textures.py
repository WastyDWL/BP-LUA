"""Текстуры окна взлома (мод lockpick): латунь корпуса и цилиндра, штифты, пружина, отмычка, натяжитель.

Процедурные (Pillow): шлифованный металл — шум, растянутый вдоль направления шлифовки; объём — градиент
поперёк цилиндрической детали с бликом. Запуск: python tools/gen_lockpick_textures.py
Картинки пишутся в mods/singleplayer/lockpick/ (lp_*.png).
"""
import math
import os
import random

from PIL import Image, ImageDraw, ImageFilter

OUT = os.path.join(os.path.dirname(__file__), "..", "mods", "singleplayer", "lockpick")
random.seed(7)


def brushed(w, h, base, spread=18, streak=60, horizontal=True):
    """шлифованный металл: шум, вытянутый вдоль шлифовки, и мягкие волны тона"""
    noise = Image.new("L", (w, h))
    px = noise.load()
    for y in range(h):
        for x in range(w):
            px[x, y] = random.randint(0, 255)
    if horizontal:
        noise = noise.resize((max(1, w // streak), h), Image.BILINEAR).resize((w, h), Image.BILINEAR)
    else:
        noise = noise.resize((w, max(1, h // streak)), Image.BILINEAR).resize((w, h), Image.BILINEAR)
    noise = noise.filter(ImageFilter.GaussianBlur(0.6))
    img = Image.new("RGB", (w, h))
    ip, npx = img.load(), noise.load()
    for y in range(h):
        wave = math.sin(y / h * math.pi * 3.1) * 6 if horizontal else 0
        for x in range(w):
            k = (npx[x, y] - 128) / 128 * spread + wave
            ip[x, y] = tuple(max(0, min(255, int(c + k))) for c in base)
    return img


def vignette(img, strength=0.35):
    w, h = img.size
    mask = Image.new("L", (w, h), 0)
    d = ImageDraw.Draw(mask)
    for i in range(40):
        a = int(255 * strength * (1 - i / 40))
        d.rectangle((i * w // 160, i * h // 160, w - 1 - i * w // 160, h - 1 - i * h // 160), outline=a)
    mask = mask.filter(ImageFilter.GaussianBlur(min(w, h) / 12))
    dark = Image.new("RGB", (w, h), (0, 0, 0))
    return Image.composite(dark, img, mask)


def cylinder_shade(w, h, base, hi=1.55, lo=0.45):
    """цилиндр сбоку: тёмные края, блик на трети ширины"""
    img = Image.new("RGBA", (w, h))
    p = img.load()
    for x in range(w):
        t = x / (w - 1)
        k = lo + (hi - lo) * math.exp(-((t - 0.32) ** 2) / 0.045) + 0.35 * math.sin(t * math.pi)
        c = tuple(max(0, min(255, int(v * k))) for v in base)
        for y in range(h):
            p[x, y] = c + (255,)
    return img


def key_pin(w=64, h=176):
    """кодовый (нижний) штифт: латунь, снизу скошенный конец"""
    body = cylinder_shade(w, h, (196, 150, 72))
    tex = brushed(w, h, (128, 128, 128), spread=10, streak=8, horizontal=False).convert("L")
    body = Image.composite(body, Image.new("RGBA", (w, h), (0, 0, 0, 255)),
                           tex.point(lambda v: 200 + (v - 128) // 3))
    mask = Image.new("L", (w, h), 0)
    d = ImageDraw.Draw(mask)
    tip = int(w * 0.62)
    d.rounded_rectangle((0, 0, w - 1, h - tip), radius=6, fill=255)
    d.polygon([(0, h - tip - 2), (w - 1, h - tip - 2), (w // 2 + 3, h - 1), (w // 2 - 3, h - 1)], fill=255)
    out = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    out.paste(body, (0, 0), mask)
    d2 = ImageDraw.Draw(out)
    d2.line((3, 2, w - 4, 2), fill=(255, 236, 190, 200), width=2)             # фаска сверху
    return out


def driver_pin(w=64, h=112):
    """верхний (водящий) штифт: сталь"""
    body = cylinder_shade(w, h, (170, 176, 186), hi=1.5, lo=0.4)
    mask = Image.new("L", (w, h), 0)
    ImageDraw.Draw(mask).rounded_rectangle((0, 0, w - 1, h - 1), radius=6, fill=255)
    out = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    out.paste(body, (0, 0), mask)
    d = ImageDraw.Draw(out)
    d.line((3, 2, w - 4, 2), fill=(240, 244, 250, 210), width=2)
    d.line((3, h - 3, w - 4, h - 3), fill=(40, 42, 46, 200), width=2)
    return out


def spring(w=64, h=192, turns=9):
    """пружина: витки — тёмная задняя половина и светлая передняя"""
    out = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    d = ImageDraw.Draw(out)
    step = h / turns
    for i in range(turns):
        y = i * step
        d.arc((4, y, w - 5, y + step), 180, 360, fill=(70, 72, 78, 255), width=4)       # задняя
    for i in range(turns):
        y = i * step
        d.arc((4, y, w - 5, y + step), 0, 180, fill=(200, 204, 212, 255), width=5)      # передняя
        d.arc((8, y + 2, w - 9, y + step - 2), 20, 90, fill=(250, 252, 255, 200), width=2)
    return out


def pick(w=560, h=72):
    """отмычка «крючок»: рукоять в термоусадке, стальной стержень, загнутый вверх кончик справа"""
    out = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    d = ImageDraw.Draw(out)
    mid = h // 2 + 12
    d.rounded_rectangle((0, mid - 13, 210, mid + 13), radius=10, fill=(52, 56, 64, 255),
                        outline=(120, 126, 138, 255), width=2)                                  # рукоять
    for x in range(12, 200, 14):
        d.line((x, mid - 11, x + 5, mid + 11), fill=(48, 50, 56, 255), width=3)               # рифление
    for yy in range(-5, 6):                                                                  # стержень
        k = 1 - abs(yy) / 6
        c = int(120 + 120 * k)
        d.line((205, mid + yy, w - 40, mid + yy), fill=(c, c + 3, c + 8, 255))
    for t in range(0, 40):                                                                   # крючок
        a = t / 40 * math.pi / 2
        cx, cy = w - 40 + math.sin(a) * 26, mid - (1 - math.cos(a)) * 26
        d.ellipse((cx - 5, cy - 5, cx + 5, cy + 5), fill=(205, 208, 216, 255))
    d.line((210, mid - 3, w - 44, mid - 3), fill=(250, 252, 255, 230), width=1)
    return out


def wrench(w=300, h=56):
    """натяжитель: плоская стальная полоса, загнутая вниз на конце"""
    out = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    d = ImageDraw.Draw(out)
    for yy in range(0, 12):
        c = int(110 + 110 * (1 - abs(yy - 6) / 6))
        d.line((0, 10 + yy, w - 22, 10 + yy), fill=(c, c + 3, c + 8, 255))
    for xx in range(w - 22, w - 10):
        c = int(110 + 110 * (1 - abs(xx - (w - 16)) / 6))
        d.line((xx, 10, xx, h - 2), fill=(c, c + 3, c + 8, 255))
    return out


def main():
    os.makedirs(OUT, exist_ok=True)
    vignette(brushed(512, 384, (150, 112, 52))).save(os.path.join(OUT, "lp_housing.png"))
    vignette(brushed(512, 256, (178, 136, 66), spread=14), 0.25).save(os.path.join(OUT, "lp_plug.png"))
    key_pin().save(os.path.join(OUT, "lp_key_pin.png"))
    driver_pin().save(os.path.join(OUT, "lp_driver_pin.png"))
    spring().save(os.path.join(OUT, "lp_spring.png"))
    pick().save(os.path.join(OUT, "lp_pick.png"))
    wrench().save(os.path.join(OUT, "lp_wrench.png"))
    print("готово:", os.path.abspath(OUT))


if __name__ == "__main__":
    main()
