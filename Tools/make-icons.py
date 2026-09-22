#!/usr/bin/env python3
"""
Regenerate the app icon and menu bar icons from Resources/icon-art.jpeg.

    python3 Tools/make-icons.py

Outputs into Resources/:
    icon-source.png     1024x1024 rounded tile, consumed by build.sh -> AppIcon.icns
    MenuBarIcon.png     18x18  black+alpha template
    MenuBarIcon@2x.png  36x36  black+alpha template

Only needed if you change the artwork. Requires Pillow (pip3 install Pillow).
The generated PNGs are committed, so a normal build does not run this.
"""

import os
import sys

try:
    from PIL import Image, ImageDraw, ImageFilter
except ImportError:
    sys.exit("Pillow is required: pip3 install Pillow")

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
RES = os.path.join(ROOT, "Resources")
SRC = os.path.join(RES, "icon-art.jpeg")

# The source art is dark line work on a near-white background that vignettes
# down to about 234. Anything above BG_CUT is treated as fully transparent;
# below that, luminance is stretched into an alpha channel.
BG_CUT = 232.0
GLYPH_DARK = 38
GLYPH_COLOR = (0x2E, 0x2A, 0x28)

# Menu bar icons are tiny, and thin outlines turn to grey mush at 18px.
# Thickening the strokes before downscaling keeps the shape readable.
MENUBAR_DILATE = 15
MENUBAR_ALPHA_BOOST = 1.35


def load_glyph_alpha():
    im = Image.open(SRC).convert("L")
    alpha = im.point(
        lambda v: max(0, min(255, int(round((BG_CUT - v) / (BG_CUT - GLYPH_DARK) * 255))))
    )
    bbox = alpha.point(lambda v: 255 if v > 24 else 0).getbbox()
    if bbox is None:
        sys.exit("No glyph found in %s" % SRC)
    return alpha.crop(bbox)


def scaled(alpha, box_w, box_h, color, dilate=0, boost=1.0):
    a = alpha
    if dilate:
        a = a.filter(ImageFilter.MaxFilter(dilate))
    gw, gh = a.size
    scale = min(box_w / gw, box_h / gh)
    nw, nh = max(1, int(round(gw * scale))), max(1, int(round(gh * scale)))
    a = a.resize((nw, nh), Image.LANCZOS)
    if boost != 1.0:
        a = a.point(lambda v: min(255, int(v * boost)))
    img = Image.new("RGBA", (nw, nh), color + (0,))
    img.putalpha(a)
    return img


def make_app_icon(alpha):
    """Full-bleed opaque square, deliberately with no rounded corners.

    macOS 26 masks app icons into its own squircle. If the artwork carries its
    own rounded corners at a different radius, Tahoe shrinks it and puts a grey
    plate behind it, and that plate shows around the corners as a grey border.
    Supplying a plain square with no transparent pixels lets the system do the
    shaping, so there is nothing to peek out.

    Side effect: on macOS 15 and earlier, which do not mask, this shows as a
    square tile. Restore ROUNDED below if you ever need to support those.
    """
    S = 1024
    tile = Image.new("RGB", (S, S), (255, 255, 255))

    # Faint vertical gradient so the tile does not read as flat grey.
    grad = Image.new("RGB", (1, S))
    gp = grad.load()
    for y in range(S):
        v = int(round(248 - 12 * (y / (S - 1))))
        gp[0, y] = (v, v, v - 2)
    tile.paste(grad.resize((S, S)), (0, 0))

    # Zoomed in so the hand actually reads at Dock size. The squircle mask eats
    # the corners, not the middle, so a tall centred glyph can run close to the
    # full height without being clipped.
    g = scaled(alpha, int(S * 0.62), int(S * 0.84), GLYPH_COLOR)
    gx, gy = (S - g.width) // 2, (S - g.height) // 2

    shadow_layer = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    shadow = Image.new("RGBA", g.size, (0, 0, 0, 0))
    shadow.putalpha(g.getchannel("A").point(lambda v: int(v * 0.22)))
    shadow_layer.paste(shadow, (gx, gy + 10), shadow)
    shadow_layer = shadow_layer.filter(ImageFilter.GaussianBlur(14))

    tile = Image.alpha_composite(tile.convert("RGBA"), shadow_layer)
    tile.paste(g, (gx, gy), g)

    # Flatten to RGB: no alpha at all, so nothing reads as "protruding pixels".
    out = os.path.join(RES, "icon-source.png")
    tile.convert("RGB").save(out)
    print("wrote", os.path.relpath(out, ROOT), tile.size, "(opaque, unmasked)")


def make_menubar_icons(alpha):
    for name, box in [("MenuBarIcon.png", 18), ("MenuBarIcon@2x.png", 36)]:
        t = Image.new("RGBA", (box, box), (0, 0, 0, 0))
        g = scaled(alpha, int(box * 0.72), box, (0, 0, 0),
                   dilate=MENUBAR_DILATE, boost=MENUBAR_ALPHA_BOOST)
        t.paste(g, ((box - g.width) // 2, (box - g.height) // 2), g)
        out = os.path.join(RES, name)
        t.save(out)
        print("wrote", os.path.relpath(out, ROOT), t.size)


def main():
    if not os.path.exists(SRC):
        sys.exit("Missing artwork: %s" % SRC)
    alpha = load_glyph_alpha()
    print("glyph extracted at %dx%d" % alpha.size)
    make_app_icon(alpha)
    make_menubar_icons(alpha)


if __name__ == "__main__":
    main()
