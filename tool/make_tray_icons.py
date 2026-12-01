"""Makes the placeholder tray icons (a chat bubble). Run: python3 tool/make_tray_icons.py

The real logo comes later. These files only need to be clear at 16 to 32 px.
"""
from PIL import Image, ImageDraw

OUT = "assets/tray/"
GREEN = (46, 125, 107, 255)


def bubble(size, fill, dots):
    s = size * 4  # draw large, then scale down for smooth edges
    im = Image.new("RGBA", (s, s), (0, 0, 0, 0))
    d = ImageDraw.Draw(im)
    m = s * 0.06
    d.rounded_rectangle([m, m, s - m, s * 0.76], radius=s * 0.22, fill=fill)
    d.polygon([(s * 0.24, s * 0.70), (s * 0.24, s * 0.95), (s * 0.48, s * 0.70)], fill=fill)
    r = s * 0.075
    for cx in (0.30, 0.50, 0.70):
        d.ellipse([s * cx - r, s * 0.41 - r, s * cx + r, s * 0.41 + r], fill=dots)
    return im.resize((size, size), Image.LANCZOS)


# Windows tray icon (tray.ico) comes from the logo: see make_app_icons.py
# macOS: template image (black + alpha); macOS tints it for light/dark menu bars
mac = bubble(36, (0, 0, 0, 255), (0, 0, 0, 0))
mac.save(OUT + "tray_mac.png")
# Linux: colour png
bubble(64, GREEN, (255, 255, 255, 255)).save(OUT + "tray.png")
