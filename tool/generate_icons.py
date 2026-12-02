"""Renders the Lumina PDF app icon for every platform from one description.

The mark: a page with a folded corner and one highlighted line, under a
liquid-glass lens that magnifies the text beneath it, on a blue-to-indigo
tile. Every size is drawn directly from signed distance fields (no
downscaling), so small sizes stay crisp; sizes under 32 px drop the text
lines, which would only blur at that scale.

    python tool/generate_icons.py           # writes into windows/, android/, branding/
    python tool/generate_icons.py --preview # also writes branding/icon-preview.png

Requires Pillow and NumPy.
"""

from __future__ import annotations

import math
import os
import sys

import numpy as np
from PIL import Image

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def rgb(hex_color: str) -> np.ndarray:
    h = hex_color.lstrip('#')
    return np.array([int(h[i:i + 2], 16) for i in (0, 2, 4)], dtype=np.float64) / 255


TILE_TOP_LEFT = rgb('#38A4FF')
TILE_BOTTOM_RIGHT = rgb('#4F46E5')
PAGE_TOP = rgb('#FFFFFF')
PAGE_BOTTOM = rgb('#EDF2FF')
FLAP_DARK = rgb('#BFCDF3')
FLAP_LIGHT = rgb('#E9EFFF')
INK = rgb('#9DB0DF')
TITLE = rgb('#3F7BF0')
HIGHLIGHT = rgb('#FFD43B')
SHADOW = rgb('#141A5C')

# Geometry in tile units (0..1, y down).
# The page and lens sit a touch left of and below centre, so the pair
# (the lens overhangs the page on the right) balances on the tile.
OX, OY = -0.012, 0.016
PAGE = (0.270 + OX, 0.170 + OY, 0.700 + OX, 0.785 + OY)  # left, top, right, bottom
PAGE_RADIUS = 0.048
FOLD = 0.120
LENS_CENTER = (0.640 + OX, 0.565 + OY)
LENS_RADIUS = 0.165


# --- distance fields --------------------------------------------------------

def sd_round_rect(u, v, left, top, right, bottom, r):
    cx, cy = (left + right) / 2, (top + bottom) / 2
    hw, hh = (right - left) / 2 - r, (bottom - top) / 2 - r
    qx, qy = np.abs(u - cx) - hw, np.abs(v - cy) - hh
    outside = np.hypot(np.maximum(qx, 0), np.maximum(qy, 0))
    inside = np.minimum(np.maximum(qx, qy), 0)
    return outside + inside - r


def sd_superellipse(u, v, cx, cy, half, n=5.0):
    x, y = np.abs(u - cx) / half, np.abs(v - cy) / half
    return ((x ** n + y ** n) ** (1 / n) - 1) * half


def sd_circle(u, v, cx, cy, r):
    return np.hypot(u - cx, v - cy) - r


def sd_capsule(u, v, ax, bx, y, r):
    x = np.clip(u, ax, bx)
    return np.hypot(u - x, v - y) - r


def sd_page(u, v):
    left, top, right, bottom = PAGE
    body = sd_round_rect(u, v, left, top, right, bottom, PAGE_RADIUS)
    cut = ((u - right + FOLD) - (v - top)) / math.sqrt(2)
    return np.maximum(body, cut)


def sd_flap(u, v):
    left, top, right, bottom = PAGE
    d1 = (right - FOLD) - u
    d2 = v - (top + FOLD)
    d3 = ((u - right + FOLD) - (v - top)) / math.sqrt(2)
    return np.maximum(np.maximum(d1, d2), d3)


def coverage(d, px):
    return np.clip(0.5 - d / px, 0.0, 1.0)


def soft(d, blur):
    """A shadow's falloff: 1 well inside, 0 beyond [blur] outside."""
    t = np.clip((d + blur) / (2 * blur), 0.0, 1.0)
    return 1 - t * t * (3 - 2 * t)


def over(dst_rgb, dst_a, src_rgb, src_a):
    src_a = np.clip(src_a, 0, 1)
    out_a = src_a + dst_a * (1 - src_a)
    safe = np.where(out_a > 1e-6, out_a, 1)
    out_rgb = (src_rgb * src_a[..., None] + dst_rgb * (dst_a * (1 - src_a))[..., None]) / safe[..., None]
    return out_rgb, out_a


def lerp(a, b, t):
    return a + (b - a) * t[..., None]


# --- the scene ----------------------------------------------------------------

def tile_colour(u, v):
    t = np.clip(u * 0.5 + v * 0.5, 0, 1)
    c = lerp(TILE_TOP_LEFT, TILE_BOTTOM_RIGHT, t)
    glow = np.exp(-(((u - 0.20) ** 2) + ((v - 0.10) ** 2)) / 0.09)
    c = c + (1 - c) * (0.30 * glow)[..., None]
    return c * (1 - 0.10 * np.clip(v - 0.55, 0, 1))[..., None]


def lines(detail):
    """(x0, x1, y, half-thickness, colour, highlighted) for the page's text."""
    return [(x0 + OX, x1 + OX, y + OY, r, c, m) for x0, x1, y, r, c, m in _lines(detail)]


def _lines(detail):
    if detail == 'small':
        # Only colour cues survive at 16-24 px: the title and the highlight.
        return [
            (0.340, 0.560, 0.330, 0.042, TITLE, False),
            (0.340, 0.600, 0.565, 0.040, HIGHLIGHT, False),
        ]
    if detail == 'medium':
        return [
            (0.335, 0.520, 0.300, 0.030, TITLE, False),
            (0.335, 0.630, 0.430, 0.024, INK, False),
            (0.335, 0.640, 0.565, 0.034, HIGHLIGHT, False),
            (0.335, 0.560, 0.690, 0.024, INK, False),
        ]
    return [
        (0.335, 0.525, 0.300, 0.024, TITLE, False),
        (0.335, 0.640, 0.390, 0.015, INK, False),
        (0.335, 0.615, 0.455, 0.015, INK, False),
        (0.335, 0.650, 0.565, 0.013, INK, True),
        (0.335, 0.600, 0.660, 0.015, INK, False),
        (0.335, 0.500, 0.725, 0.015, INK, False),
    ]


def scene(u, v, px, detail, tile=True, tile_margin=0.0, full_bleed=False):
    """Everything under the lens: tile, page, fold and text."""
    out_rgb = np.zeros(u.shape + (3,))
    out_a = np.zeros(u.shape)
    if tile:
        a = np.ones(u.shape) if full_bleed else coverage(sd_superellipse(u, v, 0.5, 0.5, 0.5 - tile_margin), px)
        out_rgb, out_a = over(out_rgb, out_a, tile_colour(u, v), a)

    # The page and its shadow.
    shade = soft(sd_page(u - 0.004, v - 0.020), 0.045) * 0.30
    out_rgb, out_a = over(out_rgb, out_a, np.broadcast_to(SHADOW, u.shape + (3,)), shade)
    left, top, right, bottom = PAGE
    page_t = np.clip((v - top) / (bottom - top), 0, 1)
    out_rgb, out_a = over(out_rgb, out_a, lerp(PAGE_TOP, PAGE_BOTTOM, page_t), coverage(sd_page(u, v), px))

    # Text, one line highlighted.
    for x0, x1, y, r, colour, marked in lines(detail):
        if marked:
            # A highlighter stroke over the line: taller than the ink.
            band = sd_round_rect(u, v, x0 - 0.016, y - 0.036, x1 + 0.016, y + 0.036, 0.016)
            out_rgb, out_a = over(out_rgb, out_a, np.broadcast_to(HIGHLIGHT, u.shape + (3,)), coverage(band, px) * 0.95)
        ink = rgb('#6F7FA8') if marked else colour
        out_rgb, out_a = over(out_rgb, out_a, np.broadcast_to(ink, u.shape + (3,)), coverage(sd_capsule(u, v, x0, x1, y, r), px))

    # The folded corner and the shadow it casts on the page.
    flap_shade = soft(sd_flap(u + 0.006, v - 0.010), 0.018) * 0.22 * coverage(sd_page(u, v), px)
    out_rgb, out_a = over(out_rgb, out_a, np.broadcast_to(SHADOW, u.shape + (3,)), flap_shade)
    fold_t = np.clip(((u - (right - FOLD)) + ((top + FOLD) - v)) / (2 * FOLD), 0, 1)
    out_rgb, out_a = over(out_rgb, out_a, lerp(FLAP_DARK, FLAP_LIGHT, fold_t), coverage(sd_flap(u, v), px))
    return out_rgb, out_a


def lens(u, v, px, detail, out_rgb, out_a, scene_fn):
    cx, cy = LENS_CENTER
    R = LENS_RADIUS
    d = sd_circle(u, v, cx, cy, R)

    # Drop shadow under the lens.
    shade = soft(sd_circle(u - 0.010, v - 0.024, cx, cy, R), 0.040) * 0.34
    out_rgb, out_a = over(out_rgb, out_a, np.broadcast_to(SHADOW, u.shape + (3,)), shade)

    # Inside: the scene magnified at the centre and pulled in from beyond the
    # rim near the edge, like a drop of liquid glass.
    r = np.clip(np.hypot(u - cx, v - cy) / R, 0, 1)
    zoom = 1.30
    factor = 1 / zoom + (1.10 - 1 / zoom) * r ** 6
    su, sv = cx + (u - cx) * factor, cy + (v - cy) * factor
    inner_rgb, inner_a = scene_fn(su, sv, px * factor)
    inner_rgb = inner_rgb + (1 - inner_rgb) * 0.07
    inner = coverage(d, px)
    out_rgb, out_a = over(out_rgb, out_a, inner_rgb, inner * inner_a + inner * (1 - inner_a) * 0.0)

    # Rim: bright towards the light (top left), a darker line opposite.
    angle = np.arctan2(v - cy, u - cx)
    facing = 0.5 + 0.5 * np.cos(angle - math.radians(-135))
    rim_w = max(0.013, 1.6 * px)
    ring = coverage(np.abs(d + rim_w / 2) - rim_w / 2, px)
    white = np.broadcast_to(np.ones(3), u.shape + (3,))
    out_rgb, out_a = over(out_rgb, out_a, white, ring * (0.30 + 0.62 * facing ** 2))
    edge = coverage(np.abs(d) - max(0.0035, 0.6 * px), px) * (1 - facing) * 0.35
    out_rgb, out_a = over(out_rgb, out_a, np.broadcast_to(SHADOW, u.shape + (3,)), edge)

    if detail != 'small':
        # A soft crescent of light just inside the rim, facing the light.
        crescent = np.clip(1 + d / 0.040, 0, 1) ** 2 * inner * facing ** 3
        out_rgb, out_a = over(out_rgb, out_a, white, crescent * 0.45)
    return out_rgb, out_a


def detail_for(size_px: float) -> str:
    if size_px < 32:
        return 'small'
    if size_px < 64:
        return 'medium'
    return 'full'


def grid(n, transform):
    px = (np.arange(n) + 0.5) / n
    cu, cv = np.meshgrid(px, px)
    return transform(cu, cv)


def render_tile(n: int, margin: float) -> Image.Image:
    """The full icon: tile, page and lens, with [margin] of transparent edge."""
    detail = detail_for(n)
    px = 1 / n
    u, v = grid(n, lambda a, b: (a, b))
    s_rgb, s_a = scene(u, v, px, detail, tile_margin=margin)
    clip = coverage(sd_superellipse(u, v, 0.5, 0.5, 0.5 - margin), px)

    def under_lens(su, sv, spx):
        return scene(su, sv, spx, detail, tile_margin=margin)

    rgb_, a = lens(u, v, px, detail, s_rgb, s_a, under_lens)
    return to_image(rgb_, a * clip)


# Adaptive icons: 108 dp canvas, content kept inside the 66 dp safe circle.
ADAPTIVE_SCALE = 0.70
CONTENT_CENTRE = (0.540 + OX, 0.492 + OY)


def adaptive_coords(cu, cv):
    return CONTENT_CENTRE[0] + (cu - 0.5) / ADAPTIVE_SCALE, CONTENT_CENTRE[1] + (cv - 0.5) / ADAPTIVE_SCALE


def render_adaptive_background(n: int) -> Image.Image:
    u, v = grid(n, adaptive_coords)
    return to_image(tile_colour(u, v), np.ones(u.shape))


def render_adaptive_foreground(n: int) -> Image.Image:
    detail = detail_for(n * 72 / 108)
    px = 1 / n / ADAPTIVE_SCALE
    u, v = grid(n, adaptive_coords)
    s_rgb, s_a = scene(u, v, px, detail, tile=False)

    def under_lens(su, sv, spx):
        return scene(su, sv, spx, detail, full_bleed=True)

    rgb_, a = lens(u, v, px, detail, s_rgb, s_a, under_lens)
    return to_image(rgb_, a)


def render_monochrome(n: int) -> Image.Image:
    """Android 13 themed icon: one colour, the shape carried by alpha alone.

    The page with its notched corner, the lens ring set into it with a small
    gap, and the magnified highlight line inside the lens.
    """
    px = 1 / n / ADAPTIVE_SCALE
    u, v = grid(n, adaptive_coords)
    cx, cy = LENS_CENTER
    R = LENS_RADIUS
    page = coverage(sd_page(u, v), px)
    gap = coverage(sd_circle(u, v, cx, cy, R + 0.030), px)
    ring = coverage(np.abs(sd_circle(u, v, cx, cy, R - 0.010)) - 0.024, px)
    zoom = 1.25
    su, sv = cx + (u - cx) / zoom, cy + (v - cy) / zoom
    x0, x1, y, _, _, _ = lines('medium')[2]
    inside = coverage(sd_circle(u, v, cx, cy, R - 0.040), px)
    line = coverage(sd_capsule(su, sv, x0, x1, y, 0.030), px / zoom) * coverage(sd_page(su, sv), px / zoom) * inside
    alpha = np.maximum(np.maximum(page * (1 - gap), ring), line)
    return to_image(np.ones(u.shape + (3,)), alpha)


def to_image(rgb_, a) -> Image.Image:
    arr = np.dstack([np.clip(rgb_, 0, 1), np.clip(a, 0, 1)])
    return Image.fromarray((arr * 255 + 0.5).astype(np.uint8), 'RGBA')


# --- outputs -----------------------------------------------------------------

ANDROID_DENSITIES = {'mdpi': 1, 'hdpi': 1.5, 'xhdpi': 2, 'xxhdpi': 3, 'xxxhdpi': 4}
WINDOWS_SIZES = [16, 20, 24, 32, 40, 48, 64, 96, 128, 256]

ADAPTIVE_XML = """<?xml version="1.0" encoding="utf-8"?>
<!-- Generated by tool/generate_icons.py. -->
<adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">
    <background android:drawable="@mipmap/ic_launcher_background"/>
    <foreground android:drawable="@mipmap/ic_launcher_foreground"/>
    <monochrome android:drawable="@mipmap/ic_launcher_monochrome"/>
</adaptive-icon>
"""


def write_android():
    res = os.path.join(ROOT, 'android', 'app', 'src', 'main', 'res')
    for name, scale in ANDROID_DENSITIES.items():
        folder = os.path.join(res, f'mipmap-{name}')
        os.makedirs(folder, exist_ok=True)
        legacy = round(48 * scale)
        render_tile(legacy, margin=0.035).save(os.path.join(folder, 'ic_launcher.png'), optimize=True)
        layer = round(108 * scale)
        render_adaptive_background(layer).save(os.path.join(folder, 'ic_launcher_background.png'), optimize=True)
        render_adaptive_foreground(layer).save(os.path.join(folder, 'ic_launcher_foreground.png'), optimize=True)
        render_monochrome(layer).save(os.path.join(folder, 'ic_launcher_monochrome.png'), optimize=True)
    anydpi = os.path.join(res, 'mipmap-anydpi-v26')
    os.makedirs(anydpi, exist_ok=True)
    with open(os.path.join(anydpi, 'ic_launcher.xml'), 'w', encoding='utf-8', newline='\n') as f:
        f.write(ADAPTIVE_XML)


def write_windows():
    images = [render_tile(s, margin=0.02 if s >= 48 else 0.0) for s in WINDOWS_SIZES]
    largest = images[-1]
    path = os.path.join(ROOT, 'windows', 'runner', 'resources', 'app_icon.ico')
    largest.save(path, format='ICO', sizes=[(s, s) for s in WINDOWS_SIZES], append_images=images[:-1])


def write_branding(preview: bool):
    folder = os.path.join(ROOT, 'branding')
    os.makedirs(folder, exist_ok=True)
    master = render_tile(1024, margin=0.0)
    master.save(os.path.join(folder, 'lumina-icon-1024.png'), optimize=True)
    render_tile(512, margin=0.0).save(os.path.join(folder, 'lumina-icon-512.png'), optimize=True)
    if not preview:
        return
    sheet = Image.new('RGBA', (1180, 560), (246, 247, 251, 255))
    sheet.alpha_composite(render_tile(384, margin=0.0), (24, 24))
    x = 430
    for s in [256, 128, 64, 48, 32, 24, 16]:
        img = render_tile(s, margin=0.02 if s >= 48 else 0.0)
        sheet.alpha_composite(img, (x, 24 + (256 - s) // 2 if s < 256 else 24))
        x += s + 16 if s < 256 else 272
    dark = Image.new('RGBA', (1180, 140), (28, 28, 32, 255))
    x = 24
    for s in [96, 64, 48, 32, 24, 16]:
        img = render_tile(s, margin=0.02 if s >= 48 else 0.0)
        dark.alpha_composite(img, (x, 20 + (96 - s) // 2))
        x += s + 24
    # Adaptive: background + foreground, masked to a circle and a squircle.
    n = 216
    bg = render_adaptive_background(n)
    fg = render_adaptive_foreground(n)
    full = Image.alpha_composite(bg, fg)
    yy, xx = np.mgrid[0:n, 0:n]
    c = (n - 1) / 2
    vis = 72 / 108 * n / 2
    circle = (np.hypot(xx - c, yy - c) <= vis).astype(np.uint8) * 255
    squircle = ((np.abs(xx - c) / vis) ** 4 + (np.abs(yy - c) / vis) ** 4 <= 1).astype(np.uint8) * 255
    for i, mask in enumerate([circle, squircle]):
        m = full.copy()
        m.putalpha(Image.fromarray(mask))
        dark.alpha_composite(m.crop((int(c - vis) - 2, int(c - vis) - 2, int(c + vis) + 2, int(c + vis) + 2)).resize((100, 100), Image.LANCZOS), (x + i * 120, 20))
    mono = render_monochrome(n)
    tint = Image.new('RGBA', (n, n), (210, 227, 255, 255))
    tint.putalpha(Image.fromarray((np.array(mono)[..., 3] * (circle / 255)).astype(np.uint8)))
    base = Image.new('RGBA', (n, n), (40, 58, 96, 255))
    base.putalpha(Image.fromarray(circle))
    themed = Image.alpha_composite(base, tint)
    dark.alpha_composite(themed.crop((int(c - vis) - 2, int(c - vis) - 2, int(c + vis) + 2, int(c + vis) + 2)).resize((100, 100), Image.LANCZOS), (x + 240, 20))
    sheet.alpha_composite(dark, (0, 420))
    sheet.save(os.path.join(folder, 'icon-preview.png'))


def main():
    preview = '--preview' in sys.argv
    write_windows()
    write_android()
    write_branding(preview)
    print('icons written')


if __name__ == '__main__':
    main()
