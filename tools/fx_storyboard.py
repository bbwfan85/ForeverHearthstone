"""Composite a storyboard of one /fh fx scene (docs/55).

tools/fx_storyboard.lua records, at a handful of instants, where the stub
stage drew everything; this draws those records -- the REAL sheet frames
(Art/fx-sheet-*.tga, the right cell, mirrored, tinted, blended ADD or BLEND),
the real flat sprites (Art/fx-*.tga), the minions and heroes as labelled
boxes (faded, greyed, glowing as drawn), the splats, the darkened table and
the flash -- over the real board art, and lays the instants out as a
contact sheet: tools/fx-storyboards/<scene>.png.

    python tools/fx_storyboard.py tools/fx-storyboards/<scene>.json [...]
    python tools/fx_storyboard.py --all

Schematic by design: the cards are boxes, not cards. What it is for is
composition, ordering and scale -- is the explosion the right size against a
minion, on target, in front of what it hits, one after another rather than
all at once. Run with the Pillow + numpy Python (memory: tooling quirks).
"""
from pathlib import Path
import json
import math
import re
import sys

import numpy as np
from PIL import Image, ImageDraw, ImageFont

ROOT = Path(__file__).resolve().parents[1]
ART = ROOT / "ForeverHearthstone" / "Art"
OUT = ROOT / "tools" / "fx-storyboards"
SCALE = 0.5            # each panel at half the 1280x720 table


def registry():
    text = (ROOT / "ForeverHearthstone" / "Client" / "FX" / "Flipbook.lua").read_text(encoding="utf-8")
    sheets = {}
    for m in re.finditer(r"^\s*(\w+) = \{ file = \"[^\"]*?Art\\\\([^\"]+?)\", (.*?)\},?\s*$", text, re.M):
        name, file, rest = m.group(1), m.group(2), m.group(3)
        def num(k):
            mm = re.search(k + r" = ([\d.]+)", rest)
            return float(mm.group(1)) if mm else 0
        sheets[name] = {"file": file, "cols": int(num("cols")), "rows": int(num("rows")),
                        "frameW": int(num("frameW")), "frameH": int(num("frameH"))}
    return sheets


SHEETS = registry()
_cache = {}


def sheet_image(name):
    if name not in _cache:
        _cache[name] = Image.open(ART / SHEETS[name]["file"]).convert("RGBA")
    return _cache[name]


def flat_image(tex):
    key = "flat:" + tex
    if key not in _cache:
        p = ART / (tex + ".tga")
        _cache[key] = Image.open(p).convert("RGBA") if p.exists() else Image.new("RGBA", (64, 64), (255, 255, 255, 255))
    return _cache[key]


def font(size):
    for f in ["C:/Windows/Fonts/segoeui.ttf", "C:/Windows/Fonts/arial.ttf"]:
        try:
            return ImageFont.truetype(f, size)
        except OSError:
            pass
    return ImageFont.load_default()


def to_float(im):
    return np.asarray(im, dtype=np.float32) / 255.0


def blit(canvas, src, cx, cy, blend, tint=(1, 1, 1), alpha=1.0):
    """src: RGBA float array; (cx, cy) its centre in canvas pixels."""
    h, w = src.shape[:2]
    x0, y0 = int(round(cx - w / 2)), int(round(cy - h / 2))
    H, W = canvas.shape[:2]
    sx0, sy0 = max(0, -x0), max(0, -y0)
    dx0, dy0 = max(0, x0), max(0, y0)
    dx1, dy1 = min(W, x0 + w), min(H, y0 + h)
    if dx1 <= dx0 or dy1 <= dy0:
        return
    s = src[sy0:sy0 + (dy1 - dy0), sx0:sx0 + (dx1 - dx0)]
    rgb = s[..., :3] * np.array(tint, dtype=np.float32)
    a = s[..., 3:4] * alpha
    dst = canvas[dy0:dy1, dx0:dx1]
    if blend == "ADD":
        dst[..., :3] = np.minimum(1.0, dst[..., :3] + rgb * a)
    else:
        dst[..., :3] = dst[..., :3] * (1 - a) + rgb * a


def cell(sheet, frame, mirror):
    s = SHEETS[sheet]
    im = sheet_image(sheet)
    col, row = (frame - 1) % s["cols"], (frame - 1) // s["cols"]
    c = im.crop((col * s["frameW"], row * s["frameH"], (col + 1) * s["frameW"], (row + 1) * s["frameH"]))
    if mirror:
        c = c.transpose(Image.FLIP_LEFT_RIGHT)
    return c


def draw_flip(canvas, f, H, k):
    if f["sheet"] not in SHEETS or not f.get("w"):
        return
    c = cell(f["sheet"], int(f["frame"]), f["mirror"])
    w, h = max(1, int(f["w"] * k)), max(1, int(f["h"] * k))
    c = c.resize((w, h), Image.BILINEAR)
    blit(canvas, to_float(c), f["x"] * k, (H - f["y"]) * k, f["blend"], f["tint"], f["alpha"])


def draw_sprite(canvas, s, H, k):
    if not s.get("w") or not s.get("h"):
        return
    im = flat_image(s["tex"])
    w, h = max(1, int(s["w"] * k)), max(1, int(s["h"] * k))
    im = im.resize((w, h), Image.BILINEAR)
    if abs(s.get("rot", 0)) > 1e-3:
        im = im.rotate(math.degrees(s["rot"]), resample=Image.BILINEAR, expand=True)
    blit(canvas, to_float(im), s["x"] * k, (H - s["y"]) * k, "ADD", s["tint"], s["alpha"])


def boxes(img, items, H, k, colour, label_font, kind):
    d = ImageDraw.Draw(img, "RGBA")
    for b in items:
        x0, y1 = b["x"] * k, (H - b["y"]) * k
        x1, y0 = (b["x"] + b["w"]) * k, (H - b["y"] - b["h"]) * k
        a = max(0.0, min(1.0, b.get("alpha", 1)))
        if x1 - x0 < 10 or y1 - y0 < 10:
            continue           # shrunk to nothing (a vortex's victim)
        fill = (120, 120, 120) if b.get("grey") else colour
        if kind == "minion":
            d.ellipse([x0 + 3, y0 + 2, x1 - 3, y1 - 2], fill=fill + (int(235 * a),), outline=(40, 25, 10, int(255 * a)), width=2)
        else:
            d.rounded_rectangle([x0, y0, x1, y1], radius=6, fill=fill + (int(235 * a),), outline=(40, 25, 10, int(255 * a)), width=2)
        g = b.get("glow")
        if g and len(g) >= 3 and (g[3] if len(g) > 3 else 1) > 0.05:
            gc = tuple(int(255 * min(1, v)) for v in g[:3])
            d.ellipse([x0 - 4, y0 - 4, x1 + 4, y1 + 4], outline=gc + (int(255 * a * (g[3] if len(g) > 3 else 1)),), width=4)
        name = (b.get("name") or "")[:16]
        if name and a > 0.1:
            if kind == "card":
                # a card's name banner starts at its left edge, where a fan shows it
                d.text((x0 + 4, y0 + 4), name, font=label_font, fill=(255, 245, 225, int(255 * a)))
            else:
                tw = d.textlength(name, font=label_font)
                d.text(((x0 + x1) / 2 - tw / 2, (y0 + y1) / 2 - 7), name, font=label_font, fill=(255, 245, 225, int(255 * a)))


def panel(sb, fr, bg):
    W, H = sb["width"], sb["height"]
    k = SCALE
    img = bg.copy()
    small = font(11)
    boxes(img, fr["minions"], H, k, (150, 105, 60), small, "minion")
    boxes(img, fr["heroes"], H, k, (95, 80, 120), small, "hero")
    canvas = to_float(img.convert("RGBA"))
    dark = fr.get("dark")
    if dark and dark["alpha"] > 0:
        canvas[..., :3] *= (1 - dark["alpha"])
    for f in fr["flips"]:
        if f["under"]:
            draw_flip(canvas, f, H, k)
    for s in fr["sprites"]:
        if s.get("ghost"):
            draw_sprite(canvas, s, H, k)
    for s in fr["sprites"]:
        if not s.get("ghost"):
            draw_sprite(canvas, s, H, k)
    for t in fr["tethers"]:
        draw_sprite(canvas, {"tex": "fx-streak", "x": t["x"], "y": t["y"], "w": t["w"], "h": t["h"],
                             "rot": t["rot"], "alpha": t["alpha"], "tint": (t.get("tint") or [0.6, 0.3, 0.9])[:3]}, H, k)
    for f in fr["flips"]:
        if not f["under"] and not f["top"]:
            draw_flip(canvas, f, H, k)
    for f in fr["flips"]:
        if f["top"]:
            draw_flip(canvas, f, H, k)
    flash = fr.get("flash")
    if flash and flash["alpha"] > 0:
        canvas[..., :3] = np.minimum(1, canvas[..., :3] + np.array(flash["tint"], dtype=np.float32) * flash["alpha"] * 0.8)
    img = Image.fromarray((np.clip(canvas, 0, 1) * 255).astype(np.uint8), "RGBA")
    # cards up over the table, drawn in their frame-level order (a fanned row)
    cards = sorted(fr["cards"], key=lambda c: c.get("level") if isinstance(c.get("level"), (int, float)) else 0)
    boxes(img, cards, H, k, (70, 90, 130), small, "card")
    d = ImageDraw.Draw(img, "RGBA")
    for s in fr["splats"]:
        x, y, r = s["x"] * k, (H - s["y"]) * k, s["size"] * k / 2
        d.ellipse([x - r, y - r, x + r, y + r], fill=(60, 170, 60, 230) if s["heal"] else (200, 40, 30, 230))
        tw = d.textlength(s["text"], font=font(13))
        d.text((x - tw / 2, y - 8), s["text"], font=font(13), fill=(255, 255, 255, 255))
    secondary = sum(1 for f in fr["flips"] if f["secondary"])
    note = "t=%.2fs  sheets %d (%d decoration)  sprites %d  particles %d" % (
        fr["t"], len(fr["flips"]), secondary, len(fr["sprites"]), fr.get("particles", 0))
    d.rectangle([0, 0, img.width, 18], fill=(0, 0, 0, 170))
    d.text((6, 2), note, font=font(12), fill=(255, 255, 255, 255))
    if dark and dark["alpha"] > 0:
        d.text((img.width - 90, 2), "dark %.2f" % dark["alpha"], font=font(12), fill=(200, 200, 255, 255))
    return img


def board_bg(sb):
    W, H = sb["width"], sb["height"]
    path = sb.get("board") or ""
    m = re.search(r"Art\\+([\w\-]+\.tga)", path)
    p = ART / (m.group(1) if m else "board_stormwind.tga")
    im = Image.open(p).convert("RGBA") if p.exists() else Image.new("RGBA", (W, H), (200, 160, 100, 255))
    return im.resize((int(W * SCALE), int(H * SCALE)), Image.BILINEAR)


def render(path):
    sb = json.loads(Path(path).read_text(encoding="utf-8"))
    bg = board_bg(sb)
    panels = [panel(sb, fr, bg) for fr in sb["frames"]]
    cols = 2
    rows = (len(panels) + cols - 1) // cols
    pw, ph = panels[0].width, panels[0].height
    head = 46
    sheet = Image.new("RGBA", (cols * pw + (cols + 1) * 6, rows * ph + (rows + 1) * 6 + head), (18, 18, 22, 255))
    d = ImageDraw.Draw(sheet)
    d.text((8, 4), "%s  [%s]  %.2fs at 1x  seat %d" % (sb["card"], sb["tier"], sb["length"], sb["seat"]),
           font=font(18), fill=(255, 230, 170))
    d.text((8, 26), sb.get("label") or "", font=font(13), fill=(200, 200, 200))
    for i, p in enumerate(panels):
        x, y = 6 + (i % cols) * (pw + 6), head + 6 + (i // cols) * (ph + 6)
        sheet.paste(p, (x, y))
    out = OUT / (sb["scene"] + ("" if sb["seat"] == 1 else "_seat%d" % sb["seat"]) + ".png")
    sheet.convert("RGB").save(out, optimize=True)
    print(out)


def overview(out, paths, picks="spread"):
    """Several scenes in one sheet: a row each, a few instants across."""
    rows = []
    for path in paths:
        sb = json.loads(Path(path).read_text(encoding="utf-8"))
        bg = board_bg(sb)
        n = len(sb["frames"]); idx = [round(k * (n - 1) / 4) for k in range(5)] if picks == "spread" else picks
        frames = [sb["frames"][i] for i in idx if i < n]
        ps = [panel(sb, fr, bg).resize((448, 252), Image.BILINEAR) for fr in frames]
        rows.append((sb, ps))
    pw, ph = 448, 252
    sheet = Image.new("RGBA", (len(picks) * (pw + 4) + 4, len(rows) * (ph + 24) + 4), (18, 18, 22, 255))
    d = ImageDraw.Draw(sheet)
    for r, (sb, ps) in enumerate(rows):
        y = 4 + r * (ph + 24)
        d.text((6, y), "%s  [%s]  %.2fs" % (sb["card"], sb["scene"], sb["length"]), font=font(15), fill=(255, 230, 170))
        for i, p in enumerate(ps):
            sheet.paste(p, (4 + i * (pw + 4), y + 20))
    sheet.convert("RGB").save(out, optimize=True)
    print(out)


if __name__ == "__main__":
    args = sys.argv[1:]
    if args and args[0] == "--overview":
        overview(args[1], args[2:])
        sys.exit(0)
    if args == ["--all"]:
        args = sorted(str(p) for p in OUT.glob("*.json"))
    for a in args:
        render(a)
