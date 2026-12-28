#!/usr/bin/env python3
"""Render the launcher icons, the web icons and the Play Store images from store/src/*.svg.

    pip install resvg-py pillow && python3 scripts/render_icons.py

Local only: nothing is sent anywhere. The feature graphic needs the Noto Sans
fonts (Debian/Ubuntu: fonts-noto-core); set NOTO_SANS_DIR if they live elsewhere.
"""

import io
import os
import re
from pathlib import Path

import resvg_py
from PIL import Image

ROOT = Path(__file__).resolve().parents[1]
SRC = ROOT / "store" / "src"
RES = ROOT / "app" / "android" / "app" / "src" / "main" / "res"
PLATE = ROOT / "app" / "assets" / "illustrations" / "onboarding" / "light" / "welcome_plate.svg"
FONTS = Path(os.environ.get("NOTO_SANS_DIR", "/usr/share/fonts/truetype/noto"))

# Brand green (AppPalette). Keep in sync with res/values/ic_launcher_background.xml.
BACKGROUND = "#2A7F4F"
DENSITIES = {"mdpi": 1, "hdpi": 1.5, "xhdpi": 2, "xxhdpi": 3, "xxxhdpi": 4}


def inner(path: Path) -> str:
    """An SVG file's content without its root element."""
    return re.search(r"<svg[^>]*>(.*)</svg>", path.read_text(encoding="utf-8"), re.S).group(1)


def render(svg: str, out: Path, width: int, height: int | None = None,
           *, alpha: bool = True) -> None:
    fonts = [str(FONTS / f"NotoSans-{w}.ttf") for w in ("Regular", "Bold")] if "<text" in svg else []
    for font in fonts:
        if not Path(font).is_file():
            raise SystemExit(f"missing font {font}; set NOTO_SANS_DIR")
    out.parent.mkdir(parents=True, exist_ok=True)
    png = resvg_py.svg_to_bytes(
        svg_string=svg, width=width, height=height or width,
        skip_system_fonts=True, font_files=fonts or None,
    )
    image = Image.open(io.BytesIO(png))
    (image if alpha else image.convert("RGB")).save(out, optimize=True)
    print(f"{out.relative_to(ROOT)}  {width}x{height or width}")


def icon(background: str, view: int = 72) -> str:
    """The middle `view` units of the 108-unit adaptive canvas (72 is what Android
    shows)."""
    offset = (108 - view) // 2
    return (f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="{offset} {offset} {view} {view}">'
            f'{background}{inner(SRC / "icon-foreground.svg")}</svg>')


def main() -> None:
    foreground = (SRC / "icon-foreground.svg").read_text(encoding="utf-8")
    monochrome = (SRC / "icon-monochrome.svg").read_text(encoding="utf-8")
    # Pre-Android 8 launchers draw the bitmap as it is, so it brings its shape.
    legacy = icon(f'<rect x="20" y="20" width="68" height="68" rx="15" fill="{BACKGROUND}"/>')
    for density, factor in DENSITIES.items():
        render(legacy, RES / f"mipmap-{density}" / "ic_launcher.png", int(48 * factor))
        for name, svg in (("foreground", foreground), ("monochrome", monochrome)):
            render(svg, RES / f"mipmap-{density}" / f"ic_launcher_{name}.png", int(108 * factor))

    web = ROOT / "app" / "web"
    # Tight crop: every pixel counts in a browser tab.
    render(icon("", 66), web / "favicon.png", 32)
    # Maskable icons must survive a crop to the middle 80 %, so the plate is smaller.
    maskable = icon(f'<rect width="108" height="108" fill="{BACKGROUND}"/>', 84)
    for size in (192, 512):
        render(legacy, web / "icons" / f"Icon-{size}.png", size)
        render(maskable, web / "icons" / f"Icon-maskable-{size}.png", size)

    # Google Play rounds the corners itself and wants a full square.
    render(icon(f'<rect width="108" height="108" fill="{BACKGROUND}"/>'),
           ROOT / "store" / "icon-512.png", 512)
    graphic = (SRC / "feature-graphic.svg").read_text(encoding="utf-8")
    # Play rejects a feature graphic with an alpha channel.
    render(graphic.replace(">{plate}<", f">{inner(PLATE)}<"),
           ROOT / "store" / "feature-graphic-1024x500.png", 1024, 500, alpha=False)


if __name__ == "__main__":
    main()
