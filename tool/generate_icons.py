"""Renders the Lumina PDF minimalist app icon for every platform from one SDF.

Design ("One Cut-Corner Page, One Beam of Light"):
  - Luminous azure-to-indigo superellipse tile with a subtle glass rim.
  - Pure white document silhouette with a single clean diagonal top-right cut
    (no cluttered text lines, no double-line flap, no overlapping lens).
  - One bold horizontal luminous-gold highlight beam entering from the left
    edge of the page with a pill-rounded tip — carrying "Lumina" (light) and
    "annotation" in a single unmistakable stroke.
  - Android 13 monochrome uses the exact same SDF: the cut-corner page minus
    the rounded light-beam cutout.

Every size is rasterized analytically from signed distance fields (zero
downscaling blur), keeping 16 px taskbar icons razor-sharp.

    python tool/generate_icons.py           # writes into windows/, macos/, android/, branding/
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


# Refined luminous palette
TILE_TOP_LEFT = rgb('#38A8FF')
TILE_MID = rgb('#3B74F6')
TILE_BOTTOM_RIGHT = rgb('#4B3FE2')

PAGE_TOP = rgb('#FFFFFF')
PAGE_BOTTOM = rgb('#EEF3FF')

BEAM_LEFT = rgb('#FF9F1C')
BEAM_RIGHT = rgb('#FFD43B')
BEAM_GLOW = rgb('#FFB72B')

SHADOW = rgb('#121852')

# Geometry in normalized tile coordinates (0..1, y down).
# Centered optically on the tile with generous breathing room.
PAGE_LEFT = 0.255
PAGE_TOP_Y = 0.175
PAGE_RIGHT = 0.745
PAGE_BOTTOM_Y = 0.825
PAGE_RADIUS = 0.068
CUT_SIZE = 0.170  # Clean diagonal top-right chamfer (no inner flap line)

# Single luminous highlight beam entering from the left edge of the page.
# Bold enough to stay >= 2 physical px thick at 16 px.
BEAM_Y = 0.585
BEAM_HALF_H = 0.056
BEAM_END_X = 0.625  # Center of right semicircular cap (tip reaches ~0.681)


# --- signed distance fields -------------------------------------------------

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


def sd_capsule(u, v, ax, bx, y, r):
    x = np.clip(u, ax, bx)
    return np.hypot(u - x, v - y) - r


def s_max(a, b, k):
    """Smooth maximum for gently rounding the chamfer corners."""
    if k <= 0:
        return np.maximum(a, b)
    h = np.maximum(k - np.abs(a - b), 0.0) / k
    return np.maximum(a, b) + h * h * k * 0.25


def sd_page(u, v):
    body = sd_round_rect(u, v, PAGE_LEFT, PAGE_TOP_Y, PAGE_RIGHT, PAGE_BOTTOM_Y, PAGE_RADIUS)
    cut = ((u - (PAGE_RIGHT - CUT_SIZE)) - (v - PAGE_TOP_Y)) / math.sqrt(2)
    return s_max(body, cut, 0.022)


def sd_beam(u, v, half_h=BEAM_HALF_H):
    """Horizontal rounded beam entering flush from the page's left edge."""
    # Extend slightly left of PAGE_LEFT so clipping to page produces a crisp left edge.
    return sd_capsule(u, v, PAGE_LEFT - 0.12, BEAM_END_X, BEAM_Y, half_h)


def coverage(d, px):
    return np.clip(0.5 - d / px, 0.0, 1.0)


def soft(d, blur):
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


# --- rendering --------------------------------------------------------------

def tile_colour(u, v):
    t = np.clip(u * 0.45 + v * 0.55, 0, 1)
    c = np.where(
        (t < 0.5)[..., None],
        lerp(TILE_TOP_LEFT, TILE_MID, np.clip(t * 2, 0, 1)),
        lerp(TILE_MID, TILE_BOTTOM_RIGHT, np.clip((t - 0.5) * 2, 0, 1)),
    )
    # Soft top-left luminous bloom
    glow = np.exp(-(((u - 0.22) ** 2) + ((v - 0.14) ** 2)) / 0.11)
    c = c + (1 - c) * (0.24 * glow)[..., None]
    # Gentle depth at the lower edge
    return c * (1 - 0.09 * np.clip(v - 0.58, 0, 1))[..., None]


def render_mark(u, v, px, small: bool, tile: bool = True, tile_margin: float = 0.0):
    out_rgb = np.zeros(u.shape + (3,))
    out_a = np.zeros(u.shape)

    if tile:
        d_tile = sd_superellipse(u, v, 0.5, 0.5, 0.5 - tile_margin)
        tile_a = coverage(d_tile, px)
        out_rgb, out_a = over(out_rgb, out_a, tile_colour(u, v), tile_a)

        # Delicate liquid-glass top inner highlight rim on larger icons
        if not small:
            rim_w = max(0.010, 1.3 * px)
            rim = coverage(np.abs(d_tile + rim_w * 0.6) - rim_w * 0.5, px) * tile_a
            light_facing = np.clip(1.0 - (u * 0.55 + v * 0.65), 0, 1) ** 1.8
            white = np.broadcast_to(np.ones(3), u.shape + (3,))
            out_rgb, out_a = over(out_rgb, out_a, white, rim * (0.05 + 0.18 * light_facing))

    # Page drop shadow
    d_page = sd_page(u, v)
    page_a = coverage(d_page, px)
    shade = soft(sd_page(u - 0.004, v - 0.024), 0.052) * (0.24 if small else 0.30)
    out_rgb, out_a = over(out_rgb, out_a, np.broadcast_to(SHADOW, u.shape + (3,)), shade)

    # Pure cut-corner white page
    page_t = np.clip((v - PAGE_TOP_Y) / (PAGE_BOTTOM_Y - PAGE_TOP_Y), 0, 1)
    page_rgb = lerp(PAGE_TOP, PAGE_BOTTOM, page_t)
    out_rgb, out_a = over(out_rgb, out_a, page_rgb, page_a)

    # Subtle warm ambient glow beneath the light beam on the paper (large icons)
    half_h = 0.066 if small else BEAM_HALF_H
    d_beam = sd_beam(u, v, half_h=half_h)
    if not small:
        beam_halo = soft(sd_beam(u, v - 0.010, half_h=half_h), 0.045) * 0.20 * page_a
        out_rgb, out_a = over(out_rgb, out_a, np.broadcast_to(BEAM_GLOW, u.shape + (3,)), beam_halo)

    # Single luminous highlight beam (clipped crisply to the page silhouette)
    beam_a = coverage(d_beam, px) * page_a
    beam_t = np.clip((u - PAGE_LEFT) / (BEAM_END_X + half_h - PAGE_LEFT), 0, 1)
    beam_rgb = lerp(BEAM_LEFT, BEAM_RIGHT, beam_t)

    # Subtle top specular sheen along the beam for liquid-glass tactility
    if not small:
        sheen_v = np.clip(1.0 - (v - (BEAM_Y - half_h)) / (half_h * 0.90), 0, 1) ** 2.4
        beam_rgb = beam_rgb + (1 - beam_rgb) * (0.20 * sheen_v)[..., None]

    out_rgb, out_a = over(out_rgb, out_a, beam_rgb, beam_a)

    # Crisp glass inner edge along the page's top-left (subtle polish on large icons)
    if not small:
        white = np.broadcast_to(np.ones(3), u.shape + (3,))
        top_edge = np.clip(1.0 + d_page / 0.018, 0, 1) * page_a * np.clip(1.0 - page_t * 1.6, 0, 1)
        out_rgb, out_a = over(out_rgb, out_a, white, top_edge * 0.25)

    return out_rgb, out_a


def grid(n, transform):
    px = (np.arange(n) + 0.5) / n
    cu, cv = np.meshgrid(px, px)
    return transform(cu, cv)


def render_tile(n: int, margin: float) -> Image.Image:
    """Full icon: tile + cut-corner page + single luminous beam."""
    small = n < 32
    px = 1 / n
    u, v = grid(n, lambda a, b: (a, b))
    rgb_, a = render_mark(u, v, px, small=small, tile=True, tile_margin=margin)
    clip = coverage(sd_superellipse(u, v, 0.5, 0.5, 0.5 - margin), px)
    return to_image(rgb_, a * clip)


# Adaptive icons: 108 dp canvas, content centered inside the 66 dp safe circle.
ADAPTIVE_SCALE = 0.68
CONTENT_CENTRE = (0.500, 0.500)


def adaptive_coords(cu, cv):
    return (
        CONTENT_CENTRE[0] + (cu - 0.5) / ADAPTIVE_SCALE,
        CONTENT_CENTRE[1] + (cv - 0.5) / ADAPTIVE_SCALE,
    )


def render_adaptive_background(n: int) -> Image.Image:
    u, v = grid(n, adaptive_coords)
    return to_image(tile_colour(u, v), np.ones(u.shape))


def render_adaptive_foreground(n: int) -> Image.Image:
    small = (n * 72 / 108) < 32
    px = 1 / n / ADAPTIVE_SCALE
    u, v = grid(n, adaptive_coords)
    rgb_, a = render_mark(u, v, px, small=small, tile=False)
    return to_image(rgb_, a)


def render_monochrome(n: int) -> Image.Image:
    """Android 13 themed icon: single SDF — cut-corner page minus light beam."""
    px = 1 / n / ADAPTIVE_SCALE
    u, v = grid(n, adaptive_coords)
    page = coverage(sd_page(u, v), px)
    # Slightly wider cutout so the negative-space beam breathes cleanly in monochrome
    beam_cut = coverage(sd_beam(u, v, half_h=BEAM_HALF_H + 0.008), px)
    alpha = page * (1.0 - beam_cut)
    return to_image(np.ones(u.shape + (3,)), alpha)


def to_image(rgb_, a) -> Image.Image:
    arr = np.dstack([np.clip(rgb_, 0, 1), np.clip(a, 0, 1)])
    return Image.fromarray((arr * 255 + 0.5).astype(np.uint8), 'RGBA')


# --- outputs -----------------------------------------------------------------

ANDROID_DENSITIES = {'mdpi': 1, 'hdpi': 1.5, 'xhdpi': 2, 'xxhdpi': 3, 'xxxhdpi': 4}
WINDOWS_SIZES = [16, 20, 24, 32, 40, 48, 64, 96, 128, 256]
MACOS_SIZES = [16, 32, 64, 128, 256, 512, 1024]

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


def write_macos():
    iconset = os.path.join(ROOT, 'macos', 'Runner', 'Assets.xcassets', 'AppIcon.appiconset')
    if not os.path.isdir(os.path.dirname(iconset)):
        return
    os.makedirs(iconset, exist_ok=True)
    # Apple macOS 11+ squircle specification: 824x824 body inside 1024x1024 canvas (~100/1024 margin).
    for s in MACOS_SIZES:
        margin = 100.0 / 1024.0 if s >= 64 else 0.06
        render_tile(s, margin=margin).save(os.path.join(iconset, f'app_icon_{s}.png'), optimize=True)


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
        dark.alpha_composite(
            m.crop((int(c - vis) - 2, int(c - vis) - 2, int(c + vis) + 2, int(c + vis) + 2)).resize((100, 100), Image.LANCZOS),
            (x + i * 120, 20),
        )
    mono = render_monochrome(n)
    tint = Image.new('RGBA', (n, n), (210, 227, 255, 255))
    tint.putalpha(Image.fromarray((np.array(mono)[..., 3] * (circle / 255)).astype(np.uint8)))
    base = Image.new('RGBA', (n, n), (40, 58, 96, 255))
    base.putalpha(Image.fromarray(circle))
    themed = Image.alpha_composite(base, tint)
    dark.alpha_composite(
        themed.crop((int(c - vis) - 2, int(c - vis) - 2, int(c + vis) + 2, int(c + vis) + 2)).resize((100, 100), Image.LANCZOS),
        (x + 240, 20),
    )
    sheet.alpha_composite(dark, (0, 420))
    sheet.save(os.path.join(folder, 'icon-preview.png'))


def main():
    preview = '--preview' in sys.argv
    write_windows()
    write_macos()
    write_android()
    write_branding(preview)
    print('icons written')


if __name__ == '__main__':
    main()
