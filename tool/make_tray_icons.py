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


# "Unread" variants: the same icons with a dot at the top right.
RED = (229, 57, 53, 255)


def with_dot(im, color, ring=True):
    s = im.size[0]
    big = im.resize((s * 4, s * 4), Image.LANCZOS)
    d = ImageDraw.Draw(big)
    S = s * 4
    r, cx, cy = S * 0.2, S * 0.78, S * 0.22
    if ring:  # clear a ring so the dot stands apart from the art
        g = S * 0.06
        mask = Image.new("L", big.size, 0)
        ImageDraw.Draw(mask).ellipse([cx - r - g, cy - r - g, cx + r + g, cy + r + g], fill=255)
        big.paste((0, 0, 0, 0), (0, 0), mask)
    d.ellipse([cx - r, cy - r, cx + r, cy + r], fill=color)
    return big.resize((s, s), Image.LANCZOS)


with_dot(mac, (0, 0, 0, 255)).save(OUT + "tray_mac_unread.png")
with_dot(bubble(64, GREEN, (255, 255, 255, 255)), RED).save(OUT + "tray_unread.png")
logo = Image.open("assets/logo/logo_source.png").convert("RGBA").resize((256, 256), Image.LANCZOS)
with_dot(logo, RED).save(OUT + "tray_unread.ico", sizes=[(16, 16), (20, 20), (24, 24), (32, 32), (48, 48)])
