"""Makes the app icons from assets/logo/logo_source.png.
Run: python3 tool/make_app_icons.py

macOS: the art sits in the 824 x 824 area of a 1024 canvas (Apple icon grid),
so PopaYap is the same size as other icons in the Dock.
Windows: the art fills the icon (Windows convention).
"""
from PIL import Image

SRC = Image.open("assets/logo/logo_source.png").convert("RGBA")
MAC_DIR = "macos/Runner/Assets.xcassets/AppIcon.appiconset/"


def fit(size):
    return SRC.resize((size, size), Image.LANCZOS)


mac = Image.new("RGBA", (1024, 1024), (0, 0, 0, 0))
mac.alpha_composite(fit(824), (100, 100))
for s in (16, 32, 64, 128, 256, 512, 1024):
    mac.resize((s, s), Image.LANCZOS).save(MAC_DIR + f"app_icon_{s}.png")

win = fit(256)
win.save("windows/runner/resources/app_icon.ico",
         sizes=[(16, 16), (20, 20), (24, 24), (32, 32), (40, 40), (48, 48), (64, 64), (128, 128), (256, 256)])
# Tray icon on Windows: the same art, small sizes only.
win.save("assets/tray/tray.ico", sizes=[(16, 16), (20, 20), (24, 24), (32, 32), (48, 48)])
# In-app picture (welcome screen).
fit(256).save("assets/logo/logo_256.png")
