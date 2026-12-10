"""Generates the Zirbam app icon: an impressionist Kashmiri Pandit dastaar (turban).

The turban is a rounded dome of diagonal wrapped folds that sweep up from both sides and meet in an
offset V at the front, sitting on a curved forehead band. Each fold is shaded as a rounded tube, the dome
is lit from the top left, and the icon gets a bevelled rim (light top-left, dark bottom-right) so it
reads slightly 3D on the home screen.

Variants:
  white   - warm white background, saffron graded turban
  saffron - saffron graded background, white turban

Needs Pillow and numpy.
Usage:
  python scripts/make-icon.py white   [out.png]
  python scripts/make-icon.py saffron [out.png]
  python scripts/make-icon.py preview <out-dir>     # both icons + a home-screen preview sheet
"""
import os
import sys

import numpy as np
from PIL import Image, ImageChops, ImageDraw, ImageFilter

S = 1024
K = 2                      # supersampling
N = S * K
CX = N / 2

# ---------------------------------------------------------------- palettes
SAFFRON_DEEP = np.array([196, 78, 8], float)
SAFFRON = np.array([242, 135, 24], float)
SAFFRON_LIGHT = np.array([255, 196, 102], float)
WHITE = np.array([255, 253, 247], float)
CREAM = np.array([240, 228, 210], float)
WHITE_SHADOW = np.array([192, 146, 100], float)   # warm, saffron-tinted shade on the white turban


def lerp(a, b, t):
    t = np.clip(t, 0, 1)[..., None]
    return a * (1 - t) + b * t


def ramp(t, stops):
    """Colour ramp through several (position, colour) stops."""
    t = np.clip(t, 0, 1)
    out = np.zeros(t.shape + (3,))
    for (p0, c0), (p1, c1) in zip(stops, stops[1:]):
        mask = (t >= p0) & (t <= p1)
        local = (t - p0) / max(p1 - p0, 1e-6)
        out[mask] = lerp(c0, c1, local)[mask]
    return out


# ---------------------------------------------------------------- geometry
YY, XX = np.mgrid[0:N, 0:N].astype(float)


def px(v):
    """1024-based units → supersampled pixels."""
    return v * K


def silhouette():
    """Dastaar outline: a wide, squarish cushion (about 1.35 : 1) with upright sides and rounded
    corners. The crown is broad and fairly flat, highest at the upper left and sloping down to the right.
    The base arches up over the forehead and comes down lower at the sides, by the ears.
    Returns a boolean mask."""
    x = (XX - px(512)) / px(1)              # 1024 units, centred
    y = YY / px(1)
    rx, cy = 338.0, 492.0
    # Squarish superellipse body.
    # Sides narrow a little toward the head.
    below = np.clip((y - cy) / 250.0, 0, 1)
    half_w = rx * (1 - 0.09 * below ** 2)
    u = np.clip(np.abs(x) / half_w, 0, 1)
    shape = np.power(np.clip(1 - u ** 3.4, 0, 1), 1 / 3.4)
    # Crown height above the centre line: higher at the upper left, lower at the upper right.
    crown = 245.0 + 38.0 * np.exp(-((x + 120.0) / 170.0) ** 2) - 30.0 * np.clip(x / rx, 0, 1)
    top = cy - crown * shape
    # Bottom of the body (before the forehead arch), slightly tucked in at the corners.
    bottom = cy + 252.0 * np.power(np.clip(1 - u ** 4.0, 0, 1), 1 / 4.0)
    # Forehead arch: the base rises in the middle and drops at the sides.
    arch = 744.0 - 46.0 * np.cos(np.clip(x / (rx * 0.85), -1, 1) * np.pi / 2) ** 1.5
    base = np.minimum(bottom, arch)
    mask = (np.abs(x) <= half_w) & (y >= top) & (y <= base)
    m = Image.fromarray((mask * 255).astype(np.uint8), "L")
    m = m.filter(ImageFilter.GaussianBlur(px(14))).point(lambda a: 255 if a >= 128 else 0)
    return np.array(m) > 0


def tube(frac, sharp=0.6):
    """Brightness across one fold: rounded, with a thin dark groove at the edges."""
    return np.sin(np.pi * np.clip(frac, 0, 1)) ** sharp


def folds(cx, cy, width, wobble, seed):
    """Curved folds around a point outside the turban. Spacing is slightly uneven (broader near the
    crown, finer toward the base) and the folds bow around the dome. Returns position within the fold
    (0 = the fold's lit edge, 1 = where it runs under the next fold) and the fold index."""
    dx, dy = XX - px(cx), YY - px(cy)
    r = np.sqrt(dx * dx + dy * dy)
    angle = np.arctan2(dy, dx)
    rng = np.random.default_rng(seed)
    p = rng.uniform(0, 2 * np.pi, 4)
    # Bow around the dome: folds bulge outward over the middle of the turban.
    bow = px(16) * np.exp(-(((XX - px(500)) / px(260)) ** 2 + ((YY - px(450)) / px(220)) ** 2))
    r = r - bow + px(wobble) * (np.sin(angle * 7 + p[0]) + 0.5 * np.sin(angle * 13 + p[1]))
    v = r / px(width)
    v = v + 0.16 * np.sin(v * 2.3 + p[2]) + 0.08 * np.sin(v * 5.1 + p[3])   # uneven spacing
    return v % 1.0, np.floor(v)


def layer_profile(frac, index):
    """Brightness across one overlapping fold of cloth: a soft lit edge, a gentle fade as the fold
    turns away, and a soft shadow where the next fold overlaps it."""
    lit = 0.60 + 0.40 * np.power(1 - frac, 0.9)
    lip = 0.10 * np.exp(-(frac / 0.06) ** 2)
    under = 0.30 * np.exp(-((1 - frac) / 0.13) ** 2)
    shade = lit + lip - under
    # Folds differ a little in tone, as layers of cloth catch the light differently.
    rng = np.random.default_rng(7)
    tones = rng.uniform(0.94, 1.03, 64)
    return np.clip(shade * tones[index.astype(int) % 64], 0, 1)


def turban_layers(mask, light, mid, dark):
    """Colour of the turban for every pixel: back folds, front crossing folds, forehead band."""
    # Main layer: folds rising from the lower right to the upper left (centre far to the lower left).
    front_frac, front_i = folds(-520, 1250, 96, 1.6, 2)
    # Crossing layer, seen in the top-right corner (centre far to the lower right).
    back_frac, back_i = folds(1450, 1300, 90, 1.6, 1)

    # The main layer covers everything except a top-right wedge; its edge curves from the top of the
    # crown down to the right side.
    boundary_x = px(600) + (YY - px(260)) * 0.95 + px(30) * np.sin((YY / N - 0.25) * np.pi * 2.0)
    front = XX < boundary_x
    dist_from_edge = (XX - boundary_x) / px(1)          # >0 on the crossing layer

    back_shade = layer_profile(back_frac, back_i)
    front_shade = layer_profile(front_frac, front_i)
    # Shadow the front layer casts on the back layer, and a lit lip along the front edge.
    cast = np.clip(1 - dist_from_edge / 48.0, 0, 1) * (dist_from_edge > 0)
    back_shade = back_shade * (1 - 0.45 * cast)
    lip = np.clip(1 - np.abs(dist_from_edge + 6) / 7.0, 0, 1) * front
    front_shade = np.clip(front_shade + 0.25 * lip, 0, 1)
    shade = np.where(front, front_shade, back_shade)

    # Whole-turban lighting from the top left, like a soft sphere.
    nx = np.clip((XX - px(512)) / px(320), -1.2, 1.2)
    ny = np.clip((YY - px(470)) / px(280), -1.2, 1.2)
    nz = np.sqrt(np.clip(1 - 0.5 * nx ** 2 - 0.5 * ny ** 2, 0, 1))
    lamb = np.clip(0.60 * nz - 0.28 * nx - 0.32 * ny + 0.22, 0, 1.15)
    shade = np.clip(shade * (0.42 + 0.68 * lamb), 0, 1)

    # Faint, soft variation in tone so the surface reads as fabric rather than plastic.
    rng = np.random.default_rng(11)
    grain = Image.fromarray((rng.random((N // 8, N // 8)) * 255).astype(np.uint8), "L")
    grain = grain.resize((N, N), Image.BICUBIC).filter(ImageFilter.GaussianBlur(px(6)))
    shade = np.clip(shade + (np.array(grain, float) / 255 - 0.5) * 0.06, 0, 1)

    # The bottom edge is simply the lowest fold: darken softly toward the base (where it meets the head).
    cols = np.where(mask.any(axis=0))[0]
    bottom = np.zeros(N)
    for c in cols:
        bottom[c] = np.where(mask[:, c])[0].max()
    base = bottom[XX.astype(int)]
    near_base = np.clip(1 - (base - YY) / px(70), 0, 1) * mask
    shade = shade * (1 - 0.28 * near_base ** 1.5)

    return ramp(shade, [(0.0, dark), (0.55, mid), (1.0, light)])


def background(kind):
    r = np.sqrt(((XX - N * 0.42) / N) ** 2 + ((YY - N * 0.38) / N) ** 2)
    if kind == "white":
        return ramp(r / 0.85, [(0.0, WHITE), (0.6, np.array([250, 244, 234], float)), (1.0, CREAM)])
    return ramp(r / 0.85, [(0.0, SAFFRON_LIGHT), (0.45, SAFFRON), (1.0, SAFFRON_DEEP)])


def to_image(arr):
    return Image.fromarray(np.clip(arr, 0, 255).astype(np.uint8), "RGB")


def rounded_mask(inset, radius):
    m = Image.new("L", (N, N), 0)
    ImageDraw.Draw(m).rounded_rectangle([inset, inset, N - 1 - inset, N - 1 - inset], radius=radius, fill=255)
    return m


def bevel(img, kind):
    """Crisp rim: light along the top left, darker along the bottom right, plus a faint top gloss."""
    radius = int(0.2237 * N)            # close to iOS's icon corner
    width = int(px(14))
    outer = rounded_mask(0, radius)
    inner = rounded_mask(width, radius - width).filter(ImageFilter.GaussianBlur(px(5)))
    ring = np.array(ImageChops.subtract(outer, inner), float) / 255

    diag = np.clip((XX + YY) / (2 * N), 0, 1)
    highlight = np.clip(1 - diag * 1.6, 0, 1)            # top-left part of the rim
    shade = np.clip((diag - 0.45) * 1.8, 0, 1)           # bottom-right part
    white = to_image(np.full((N, N, 3), 255.0))
    dark_colour = (90, 40, 0) if kind == "saffron" else (120, 90, 60)
    dark = Image.new("RGB", (N, N), dark_colour)
    img = Image.composite(white, img, Image.fromarray((ring * highlight * 0.85 * 255).astype(np.uint8), "L"))
    img = Image.composite(dark, img, Image.fromarray((ring * shade * 0.45 * 255).astype(np.uint8), "L"))

    gloss = np.clip(1 - YY / (0.5 * N), 0, 1) ** 2 * 0.08
    return Image.composite(white, img, Image.fromarray((gloss * 255).astype(np.uint8), "L"))


def render(kind):
    img = to_image(background(kind))
    mask = silhouette()

    # Soft drop shadow under the turban for depth.
    shadow = Image.fromarray((mask * 255).astype(np.uint8), "L")
    shadow = ImageChops.offset(shadow, int(px(10)), int(px(26))).filter(ImageFilter.GaussianBlur(px(30)))
    strength = 0.32 if kind == "white" else 0.40
    shadow_colour = (130, 64, 10) if kind == "white" else (110, 38, 0)
    img = Image.composite(Image.new("RGB", (N, N), shadow_colour), img, shadow.point(lambda a: int(a * strength)))

    if kind == "white":
        colour = turban_layers(mask, SAFFRON_LIGHT, SAFFRON, SAFFRON_DEEP)
    else:
        colour = turban_layers(mask, WHITE, np.array([243, 233, 218], float), WHITE_SHADOW)

    edge = Image.fromarray((mask * 255).astype(np.uint8), "L").filter(ImageFilter.GaussianBlur(K * 1.0))
    img = Image.composite(to_image(colour), img, edge)

    img = bevel(img, kind)
    return img.resize((S, S), Image.LANCZOS)


# ---------------------------------------------------------------- preview sheet
def squircle_mask(size):
    m = Image.new("L", (size * 4, size * 4), 0)
    ImageDraw.Draw(m).rounded_rectangle([0, 0, size * 4 - 1, size * 4 - 1], radius=int(size * 4 * 0.2237), fill=255)
    return m.resize((size, size), Image.LANCZOS)


def preview(icons, out_path):
    sizes = [360, 180, 120, 60]
    pad = 40
    row_h = max(sizes) + 2 * pad + 40
    width = pad + sum(s + pad for s in sizes)
    sheet = Image.new("RGB", (width, row_h * len(icons) * 2), (0, 0, 0))
    draw = ImageDraw.Draw(sheet)
    y = 0
    for bg_name, bg in [("light wallpaper", (238, 238, 242)), ("dark wallpaper", (28, 28, 32))]:
        for name, icon in icons:
            draw.rectangle([0, y, width, y + row_h], fill=bg)
            draw.text((pad, y + 12), f"{name} - {bg_name}", fill=(120, 120, 120) if bg[0] > 128 else (170, 170, 170))
            x = pad
            for s in sizes:
                small = icon.resize((s, s), Image.LANCZOS)
                sheet.paste(small, (x, y + pad + 20 + (max(sizes) - s) // 2), squircle_mask(s))
                x += s + pad
            y += row_h
    sheet.save(out_path)


def main():
    if len(sys.argv) < 2:
        print(__doc__)
        sys.exit(1)
    mode = sys.argv[1]
    if mode == "preview":
        out_dir = sys.argv[2]
        os.makedirs(out_dir, exist_ok=True)
        icons = []
        for kind in ["white", "saffron"]:
            icon = render(kind)
            icon.save(os.path.join(out_dir, f"AppIcon-{kind}.png"))
            icons.append((f"{kind} background", icon))
        preview(icons, os.path.join(out_dir, "icon-preview.png"))
        print("Wrote", out_dir)
    else:
        out = sys.argv[2] if len(sys.argv) > 2 else "App/Assets.xcassets/AppIcon.appiconset/AppIcon.png"
        render(mode).save(out)
        print("Wrote", out)


if __name__ == "__main__":
    main()
