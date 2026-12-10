"""Generates App/Assets.xcassets/AppIcon.appiconset/AppIcon.png (placeholder icon).

Style: deep indigo background with a golden open book; a small flame (a diya) above it for "knowledge".
Needs Pillow: `pip install pillow`.
Usage: python scripts/make-icon.py [output.png]
"""
import sys

from PIL import Image, ImageDraw

OUT = sys.argv[1] if len(sys.argv) > 1 else "App/Assets.xcassets/AppIcon.appiconset/AppIcon.png"
K = 2
S = 1024 * K

INDIGO = (30, 34, 78)
GOLD = (236, 200, 120)
PAGE = (246, 236, 214)
LINE = (190, 160, 110)
FLAME = (245, 150, 60)


def p(v):
    return int(round(v * K))


img = Image.new("RGB", (S, S), INDIGO)
d = ImageDraw.Draw(img)

# Open book: two pages meeting at a spine, slightly raised at the outer edges.
cx, top, bottom = 512, 430, 790
left_page = [(p(cx), p(top + 40)), (p(170), p(top)), (p(170), p(bottom - 40)), (p(cx), p(bottom))]
right_page = [(p(cx), p(top + 40)), (p(854), p(top)), (p(854), p(bottom - 40)), (p(cx), p(bottom))]
cover_l = [(p(cx), p(top + 64)), (p(150), p(top + 24)), (p(150), p(bottom - 10)), (p(cx), p(bottom + 30))]
cover_r = [(p(cx), p(top + 64)), (p(874), p(top + 24)), (p(874), p(bottom - 10)), (p(cx), p(bottom + 30))]
d.polygon(cover_l, fill=GOLD)
d.polygon(cover_r, fill=GOLD)
d.polygon(left_page, fill=PAGE)
d.polygon(right_page, fill=PAGE)

# Text lines on each page, following the page slant.
for i in range(6):
    y = top + 80 + i * 44
    d.line([(p(220), p(y)), (p(cx - 40), p(y + 34))], fill=LINE, width=p(10))
    d.line([(p(cx + 40), p(y + 34)), (p(804), p(y))], fill=LINE, width=p(10))
d.line([(p(cx), p(top + 40)), (p(cx), p(bottom))], fill=LINE, width=p(6))

# Diya flame above the book.
d.ellipse([p(462), p(180), p(562), p(360)], fill=FLAME)
d.polygon([(p(512), p(110)), (p(466), p(250)), (p(558), p(250))], fill=FLAME)
d.ellipse([p(487), p(250), p(537), p(340)], fill=GOLD)

img = img.resize((1024, 1024), Image.LANCZOS)
img.save(OUT)
print(f"Wrote {OUT}")
