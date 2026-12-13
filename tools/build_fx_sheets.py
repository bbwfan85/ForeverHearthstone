"""Frame-by-frame effect sprite sheets ("flipbooks") -- docs/54.

Original procedural artwork, like tools/build_spell_fx.py and
tools/build_pack_fx.py: nothing here is copied from any game. Every sheet is
rendered from code below with a fixed seed, so a rebuild is byte-identical.

    python tools/build_fx_sheets.py               # every sheet
    python tools/build_fx_sheets.py explosion     # just these (names or prefixes)
    python tools/build_fx_sheets.py --no-preview  # sheets + registry only

Run it with the Pillow + numpy Python (see memory: tooling quirks).

Writes, per effect <name>:

  ForeverHearthstone/Art/fx-sheet-<name>.tga
      32-bit TGA, power-of-two sides, a uniform grid of frames read
      left-to-right, top-to-bottom. Unused trailing cells are transparent.
  tools/fx-sheets-preview/<name>.png   every frame, on a dark and a light board
  tools/fx-sheets-preview/<name>.gif   animated at its fps, at its preview tints

and rewrites the generated block of ForeverHearthstone/Client/FX/Flipbook.lua
(the registry the client reads) from SPECS below.

HOW A FRAME IS MADE. Every effect is a generator yielding frames at SS x the
target resolution as (straight rgb, alpha) float arrays in "frame units":
x runs -1..1 left to right, y runs -h/w..h/w BOTTOM to TOP (y up), so a
square frame is the unit square [-1,1]^2. Shapes are signed-distance fields
with analytic anti-aliasing, smoke and fire are 3-D gradient noise (the third
axis is time, periodic for loops) with domain warping and self-shadowing.
The frame is then:

  * downsampled premultiplied with LANCZOS (no dark fringes from averaging),
  * faded to zero over a few pixels at the cell border (nothing ever touches
    a neighbouring frame, whatever a particle did),
  * colour-bled: fully transparent pixels take the colour of the nearest
    visible ones, so bilinear filtering in the game never pulls in black,
  * dithered by +-0.5 LSB before rounding to 8 bits (no banding in long glows).

Three kinds of sheet (`mode`):

  add    drawn with SetBlendMode("ADD"). rgb = colour, alpha = intensity:
         the light added is rgb * alpha * vertex colour.
  blend  drawn with SetBlendMode("BLEND"): smoke, ice, dust -- matter that
         can darken what is under it.
  mask   white, alpha = coverage: a MaskTexture animation (card_dissolve).

`tint` is the vertex colour a tintable sheet is meant to be drawn with by
default (None = pre-coloured: draw it white). A tintable sheet is white or
neutral grey; a pre-coloured one carries its own colour ramp.
"""
from pathlib import Path
import argparse
import math
import re
import sys
import zlib
from concurrent.futures import ProcessPoolExecutor

import numpy as np
from PIL import Image, ImageDraw, ImageFont

ROOT = Path(__file__).resolve().parents[1]
ART = ROOT / "ForeverHearthstone" / "Art"
PREVIEW = ROOT / "tools" / "fx-sheets-preview"
FLIPBOOK_LUA = ROOT / "ForeverHearthstone" / "Client" / "FX" / "Flipbook.lua"
SS = 2          # supersampling factor for every frame
F32 = np.float32

# ====================================================================== maths


def clamp01(x):
    return np.clip(x, 0.0, 1.0)


def smoothstep(e0, e1, x):
    t = clamp01((x - e0) / (e1 - e0))
    return t * t * (3 - 2 * t)


def ease_out_cubic(t):
    t = min(max(t, 0.0), 1.0)
    return 1 - (1 - t) ** 3


def ease_out_quart(t):
    t = min(max(t, 0.0), 1.0)
    return 1 - (1 - t) ** 4


def ease_out_expo(t):
    t = min(max(t, 0.0), 1.0)
    return 1.0 if t >= 1 else 1 - 2 ** (-10 * t)


def ease_in_cubic(t):
    t = min(max(t, 0.0), 1.0)
    return t ** 3


def ease_in_out(t):
    t = min(max(t, 0.0), 1.0)
    return t * t * (3 - 2 * t)


def ease_out_back(t, s=1.6):
    t = min(max(t, 0.0), 1.0) - 1
    return 1 + t * t * ((s + 1) * t + s)


def env(t, a, b, c, d):
    """0 before a, rising to 1 at b, holding to c, falling to 0 at d (smooth)."""
    if t <= a or t >= d:
        return 0.0
    if t < b:
        return ease_in_out((t - a) / (b - a))
    if t <= c:
        return 1.0
    return 1 - ease_in_out((t - c) / (d - c))


def soft_clip(x, knee=0.75):
    """Linear to `knee`, then a smooth shoulder up to 1 (no hard clipping)."""
    k = 1 - knee
    return np.where(x < knee, x, 1 - k * np.exp(-(x - knee) / k))


def ramp(stops, x):
    """Colour ramp: stops = [(pos, (r,g,b)), ...]; x array -> (..., 3)."""
    pos = [s[0] for s in stops]
    out = np.empty(x.shape + (3,), F32)
    for c in range(3):
        out[..., c] = np.interp(x, pos, [s[1][c] for s in stops])
    return out


def blur(a, sigma):
    """Gaussian blur by FFT (no scipy here); zero padding, any trailing channels."""
    if sigma <= 0:
        return a
    pad = int(3 * sigma) + 2
    if a.ndim == 3:
        return np.stack([blur(a[..., c], sigma) for c in range(a.shape[2])], axis=-1)
    ap = np.pad(a, pad)
    fy = np.fft.fftfreq(ap.shape[0])[:, None]
    fx = np.fft.rfftfreq(ap.shape[1])[None, :]
    k = np.exp(-2 * (math.pi * sigma) ** 2 * (fy * fy + fx * fx))
    out = np.fft.irfft2(np.fft.rfft2(ap) * k, s=ap.shape)
    return out[pad:-pad, pad:-pad].astype(F32)


# ====================================================================== noise


class Perlin:
    """3-D gradient noise. `period` (px, py, pz) makes it tile along an axis
    with that many lattice cells -- a time-periodic z gives seamless loops."""

    def __init__(self, seed):
        rng = np.random.default_rng(seed)
        p = rng.permutation(256)
        self.p = np.concatenate([p, p]).astype(np.int64)
        g = rng.normal(size=(256, 3))
        self.g = (g / np.linalg.norm(g, axis=1, keepdims=True)).astype(F32)

    def __call__(self, x, y, z, period=(0, 0, 0)):
        x = np.asarray(x, F32)
        y = np.asarray(y, F32)
        z = np.broadcast_to(np.asarray(z, F32), x.shape)
        xi, yi, zi = np.floor(x), np.floor(y), np.floor(z)
        xf, yf, zf = x - xi, y - yi, z - zi
        xi, yi, zi = xi.astype(np.int64), yi.astype(np.int64), zi.astype(np.int64)
        px, py, pz = period

        def fade(t):
            return t * t * t * (t * (t * 6 - 15) + 10)

        u, v, w = fade(xf), fade(yf), fade(zf)
        p, g = self.p, self.g

        def corner(dx, dy, dz):
            ix, iy, iz = xi + dx, yi + dy, zi + dz
            if px:
                ix = ix % px
            if py:
                iy = iy % py
            if pz:
                iz = iz % pz
            h = p[p[p[ix & 255] + (iy & 255)] + (iz & 255)]
            gg = g[h]
            return gg[..., 0] * (xf - dx) + gg[..., 1] * (yf - dy) + gg[..., 2] * (zf - dz)

        x00 = corner(0, 0, 0) + u * (corner(1, 0, 0) - corner(0, 0, 0))
        x10 = corner(0, 1, 0) + u * (corner(1, 1, 0) - corner(0, 1, 0))
        x01 = corner(0, 0, 1) + u * (corner(1, 0, 1) - corner(0, 0, 1))
        x11 = corner(0, 1, 1) + u * (corner(1, 1, 1) - corner(0, 1, 1))
        y0 = x00 + v * (x10 - x00)
        y1 = x01 + v * (x11 - x01)
        return (y0 + w * (y1 - y0)) * 1.6

    def fbm(self, x, y, z, octaves=5, gain=0.5, period=(0, 0, 0), turb=False):
        """Fractal sum, ~[-1, 1] (turb: sum of |noise|, ~[0, 1])."""
        total, amp, norm, f = 0.0, 1.0, 0.0, 1.0
        for o in range(octaves):
            per = tuple(int(q * f) for q in period)
            n = self(x * f + o * 17.3, y * f - o * 9.1, z * f + o * 3.7, per)
            total = total + amp * (np.abs(n) if turb else n)
            norm += amp
            amp *= gain
            f *= 2
        return total / norm


# ====================================================================== canvas


class Grid:
    """Pixel-centre coordinates of one supersampled frame, in frame units."""

    def __init__(self, w, h):
        self.w, self.h = w, h
        self.px = 2.0 / w
        self.ymax = h / w
        xs = (np.arange(w, dtype=F32) + 0.5) * self.px - 1.0
        ys = self.ymax - (np.arange(h, dtype=F32) + 0.5) * self.px
        self.X, self.Y = np.meshgrid(xs, ys)
        self.R = np.hypot(self.X, self.Y)
        self.TH = np.arctan2(self.Y, self.X)

    def region(self, x0, x1, y0, y1):
        c0 = max(0, int((x0 + 1) / self.px) - 1)
        c1 = min(self.w, int((x1 + 1) / self.px) + 2)
        r0 = max(0, int((self.ymax - y1) / self.px) - 1)
        r1 = min(self.h, int((self.ymax - y0) / self.px) + 2)
        if c0 >= c1 or r0 >= r1:
            return None
        return (slice(r0, r1), slice(c0, c1))

    def zeros(self, ch=0):
        return np.zeros((self.h, self.w, ch) if ch else (self.h, self.w), F32)

    def shift(self, a, dx, dy):
        """a sampled at (x + dx, y + dy), whole pixels, zero outside."""
        ox, oy = int(round(dx / self.px)), int(round(-dy / self.px))
        out = np.zeros_like(a)
        h, w = a.shape[:2]
        ys = slice(max(0, -oy), min(h, h - oy))
        xs = slice(max(0, -ox), min(w, w - ox))
        yd = slice(max(0, oy), min(h, h + oy))
        xd = slice(max(0, ox), min(w, w + ox))
        out[ys, xs] = a[yd, xd]
        return out


def coverage(sd, px):
    return clamp01(0.5 - sd / px)


def _acc(target, sl, val, col=None, op="add"):
    if target.ndim == 3:
        v = val[..., None] * np.asarray(col if col is not None else (1, 1, 1), F32)
    else:
        v = val * (1.0 if col is None else col)
    if op == "add":
        target[sl] += v
    else:
        np.maximum(target[sl], v, out=target[sl])


def sd_segment(X, Y, ax, ay, bx, by):
    pax, pay = X - ax, Y - ay
    bax, bay = bx - ax, by - ay
    h = np.clip((pax * bax + pay * bay) / max(bax * bax + bay * bay, 1e-12), 0, 1)
    return np.hypot(pax - bax * h, pay - bay * h)


def sd_convex(X, Y, pts):
    """Signed distance (exact outside along edges, inside exact) for a convex polygon."""
    pts = list(pts)
    area = sum(pts[i][0] * pts[(i + 1) % len(pts)][1] - pts[(i + 1) % len(pts)][0] * pts[i][1]
               for i in range(len(pts)))
    if area < 0:
        pts = pts[::-1]
    d = None
    for i in range(len(pts)):
        ax, ay = pts[i]
        bx, by = pts[(i + 1) % len(pts)]
        ex, ey = bx - ax, by - ay
        ln = math.hypot(ex, ey)
        if ln < 1e-9:
            continue                             # a repeated vertex (clip_poly on a vertex)
        nx, ny = ey / ln, -ex / ln               # outward for a CCW polygon
        di = (X - ax) * nx + (Y - ay) * ny
        d = di if d is None else np.maximum(d, di)
    return d


def clip_poly(pts, nx, ny, c):
    """Keep the part of a convex polygon where nx*x + ny*y <= c."""
    out = []
    n = len(pts)
    for i in range(n):
        a, b = pts[i], pts[(i + 1) % n]
        da, db = a[0] * nx + a[1] * ny - c, b[0] * nx + b[1] * ny - c
        if da <= 0:
            out.append(a)
        if (da <= 0) != (db <= 0):
            t = da / (da - db)
            out.append((a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t))
    return out


def xform(pts, ang, tx, ty, s=1.0, cx=0.0, cy=0.0):
    """Rotate pts about (cx, cy) by ang, scale by s, then translate."""
    ca, sa = math.cos(ang), math.sin(ang)
    return [((x - cx) * ca * s - (y - cy) * sa * s + cx + tx,
             (x - cx) * sa * s + (y - cy) * ca * s + cy + ty) for x, y in pts]


def poly_bbox(pts, m):
    xs = [p[0] for p in pts]
    ys = [p[1] for p in pts]
    return min(xs) - m, max(xs) + m, min(ys) - m, max(ys) + m


def stamp_poly(G, target, pts, inten=1.0, col=None, edge=0.0, edge_w=0.012, glow=0.0, glow_w=0.04,
               op="add"):
    """Filled convex polygon: fill * inten, plus a bright rim and an outer glow."""
    if len(pts) < 3:
        return
    m = glow_w * 4 if glow else G.px * 2
    sl = G.region(*poly_bbox(pts, m))
    if sl is None:
        return
    sd = sd_convex(G.X[sl], G.Y[sl], pts)
    v = coverage(sd, G.px) * inten
    if edge:
        v = v + edge * np.exp(-np.abs(sd) / edge_w) * coverage(sd - edge_w, G.px)
    if glow:
        v = v + glow * np.exp(-np.maximum(sd, 0) / glow_w) * (sd > 0)
    _acc(target, sl, v, col, op)


def stamp_capsule(G, target, ax, ay, bx, by, r, inten=1.0, col=None, glow=0.0, glow_w=0.03, op="add"):
    m = r + (glow_w * 5 if glow else G.px * 2)
    sl = G.region(min(ax, bx) - m, max(ax, bx) + m, min(ay, by) - m, max(ay, by) + m)
    if sl is None:
        return
    sd = sd_segment(G.X[sl], G.Y[sl], ax, ay, bx, by) - r
    v = coverage(sd, G.px) * inten
    if glow:
        v = v + glow * np.exp(-np.maximum(sd, 0) / glow_w)
    _acc(target, sl, v, col, op)


def stamp_glow(G, target, cx, cy, r, inten=1.0, col=None, power=2.0, op="add"):
    """Soft radial glow exp(-(d/r)^power)."""
    m = r * (3.0 if power >= 2 else 6.0)
    sl = G.region(cx - m, cx + m, cy - m, cy + m)
    if sl is None:
        return
    d = np.hypot(G.X[sl] - cx, G.Y[sl] - cy) / r
    _acc(target, sl, inten * np.exp(-d ** power), col, op)


def stamp_star(G, target, cx, cy, size, inten=1.0, col=None, rot=0.0, arms=4, thin=0.09, core=0.22, halo=0.25):
    """A sparkle: `arms` tapered rays plus a hot core glow."""
    m = size * 1.1
    sl = G.region(cx - m, cx + m, cy - m, cy + m)
    if sl is None or size <= G.px * 0.5:
        return
    X, Y = G.X[sl] - cx, G.Y[sl] - cy
    r = np.hypot(X, Y)
    th = np.arctan2(Y, X) - rot
    ang = np.abs(((th * arms / (2 * math.pi)) % 1.0) - 0.5) * 2 * math.pi / arms  # distance to nearest ray, rad
    ang = math.pi / arms - ang
    width = thin * size * np.maximum(0, 1 - r / size)        # taper
    ray = clamp01(1 - (r * np.sin(np.minimum(ang, 1.5))) / np.maximum(width, 1e-6)) * clamp01(1 - r / size)
    v = ray ** 1.5 + np.exp(-(r / (core * size)) ** 2) * 0.9 + halo * np.exp(-(r / (0.5 * size)) ** 2)
    _acc(target, sl, v * inten, col)


# ====================================================================== particles


class Ballistic:
    """A particle: launched at t0 from (x, y) with velocity (vx, vy), drag k
    (1/s) and gravity g (units/s^2, positive falls), living `life` seconds."""
    __slots__ = ("t0", "x", "y", "vx", "vy", "k", "g", "life", "size", "seed")

    def __init__(self, **kw):
        for k, v in kw.items():
            setattr(self, k, v)

    def pos(self, t):
        tau = t - self.t0
        if self.k > 0:
            s = (1 - math.exp(-self.k * tau)) / self.k
        else:
            s = tau
        return self.x + self.vx * s, self.y + self.vy * s - 0.5 * self.g * tau * tau

    def age(self, t):
        return (t - self.t0) / self.life


def burst_particles(rng, n, t0, speed, life, g=0.0, k=3.0, r0=(0.0, 0.05), size=(0.01, 0.02),
                    ang=(0, 2 * math.pi), t_jit=0.0, up=0.0):
    out = []
    for _ in range(n):
        a = rng.uniform(*ang)
        sp = rng.uniform(*speed)
        rr = rng.uniform(*r0)
        out.append(Ballistic(t0=t0 + rng.uniform(0, t_jit), x=math.cos(a) * rr, y=math.sin(a) * rr,
                             vx=math.cos(a) * sp, vy=math.sin(a) * sp + up, k=k, g=g,
                             life=rng.uniform(*life), size=rng.uniform(*size), seed=rng.integers(1 << 30)))
    return out


def draw_streaks(G, target, parts, t, inten=1.0, col_fn=None, blur_dt=0.035, fade_pow=1.0, glow=0.6, segs=4):
    """Motion-blurred sparks: a tapered streak back along each particle's own
    path for blur_dt seconds -- bright, thick head; thin, dim tail."""
    for p in parts:
        a = p.age(t)
        if a < 0 or a > 1:
            continue
        f = (1 - a) ** fade_pow
        col = col_fn(a) if col_fn else None
        pts = [p.pos(max(p.t0, t - blur_dt * s / segs)) for s in range(segs + 1)]
        r = p.size * (0.55 + 0.45 * (1 - a))
        for s in range(segs):
            q = 1 - s / segs
            (x1, y1), (x0, y0) = pts[s], pts[s + 1]
            stamp_capsule(G, target, x0, y0, x1, y1, r * (0.3 + 0.7 * q), inten * f * q ** 1.6, col,
                          glow=glow * f * q * q, glow_w=p.size * 2.5)


# ====================================================================== layers


class Light:
    """Additive light: accumulate rgb (pre-coloured) or intensity (tintable)."""

    def __init__(self, G, colour):
        self.G = G
        self.v = G.zeros(3 if colour else 0)

    def frame(self, knee=0.75):
        if self.v.ndim == 3:
            lit = soft_clip(np.maximum(self.v, 0), knee)
            a = lit.max(axis=2)
            rgb = lit / np.maximum(a, 1e-6)[..., None]
            return rgb, a
        a = soft_clip(np.maximum(self.v, 0), knee)
        return None, a


class Paint:
    """Premultiplied 'over' compositing for blend-mode sheets."""

    def __init__(self, G):
        self.G = G
        self.c = G.zeros(3)
        self.a = G.zeros()

    def over(self, rgb, a):
        a = clamp01(a)
        if np.ndim(rgb) == 1:
            rgb = np.asarray(rgb, F32)[None, None, :]
        self.c = rgb * a[..., None] + self.c * (1 - a[..., None])
        self.a = a + self.a * (1 - a)

    def frame(self):
        a = self.a
        rgb = self.c / np.maximum(a, 1e-6)[..., None]
        return clamp01(rgb), clamp01(a)


# ====================================================================== shared pieces


FIRE = [(0.00, (0.20, 0.03, 0.01)), (0.18, (0.55, 0.07, 0.01)), (0.36, (0.95, 0.28, 0.03)),
        (0.55, (1.00, 0.55, 0.10)), (0.74, (1.00, 0.80, 0.35)), (0.90, (1.00, 0.95, 0.75)),
        (1.00, (1.00, 1.00, 0.95))]


def fire_col(T):
    return ramp(FIRE, clamp01(T))


def fire_rgb(T):
    """One colour for a scalar temperature."""
    return tuple(float(c) for c in ramp(FIRE, np.array([min(max(T, 0), 1)], F32))[0])


def cloud(G, noise, blobs, z, scale=2.2, warp=0.35, erosion=0.0, octaves=5, sub=None):
    """Billowing smoke density from a union of soft spherical blobs.

    blobs: [(cx, cy, r), ...] -- the cloud is lumpy because of them before
    any noise. Noise coordinates are taken relative to the FIRST blob and
    divided by its radius, so detail grows with the cloud as if advected."""
    if sub is None:
        sl = (slice(None), slice(None))
    else:
        sl = sub
    X, Y = G.X[sl], G.Y[sl]
    cx0, cy0, r0 = blobs[0]
    base = None
    for cx, cy, r in blobs:
        b = 1 - np.hypot(X - cx, Y - cy) / r
        base = b if base is None else np.maximum(base, b)
    qx, qy = (X - cx0) / r0, (Y - cy0) / r0
    wx = noise.fbm(qx * 1.1, qy * 1.1, z, 3)
    wy = noise.fbm(qx * 1.1 + 5.2, qy * 1.1 + 1.3, z, 3)
    qx2, qy2 = qx + warp * wx, qy + warp * wy
    n = noise.fbm(qx2 * scale, qy2 * scale, z * 1.3 + 7.0, octaves, turb=True)
    return base * 1.7 + (n - 0.35) * 1.4 - erosion


def shade_density(G, D, lx=-0.03, ly=0.05, k=2.2):
    """Self-shadowing: brighter where density falls toward the light."""
    D2 = G.shift(D, lx, ly)
    return clamp01(0.55 + (D - D2) * k)


# ====================================================================== effects
#
# Each takes (spec, G, n) and yields n frames of (rgb or None, alpha) at
# supersampled resolution. `rgb` None means white.


def fx_fireburst(spec, G, n):
    """explosion / impact_fire: a gathering point, a white flash, a fireball of
    billowing puffs that cools from the outside in to rolling smoke and
    climbs, sparks on ballistic arcs, a shock ring; the smoke thins away."""
    P = spec["params"]
    rng = np.random.default_rng(spec["seed"])
    noise = Perlin(spec["seed"] + 1)
    fps = spec["fps"]
    Rm = P["R"]
    puffs = make_puffs(rng, P["puffs"], Rm, P.get("wisps", 6))
    sparks = burst_particles(rng, P["sparks"], 1.0 / fps, speed=(2.2 * Rm, 5.0 * Rm), life=(0.3, 0.7), g=1.4,
                             k=2.4, r0=(0.1 * Rm, 0.45 * Rm), size=(0.006, 0.014), t_jit=0.08, up=0.2)
    for i in range(n):
        t = i / fps
        paint = Paint(G)
        if i == 0:
            light = Light(G, True)
            stamp_glow(G, light.v, 0, 0, Rm * 0.1, 2.6, (1, 0.95, 0.8))
            stamp_glow(G, light.v, 0, 0, Rm * 0.32, 0.6, (1, 0.6, 0.15))
            stamp_star(G, light.v, 0, 0, Rm * 0.5, 0.7, (1, 0.9, 0.6), rot=0.3)
            yield light.frame()
            continue
        k = i - 1
        kk = k / (n - 2)
        g = 0.28 + 0.72 * ease_out_expo(k / P["grow"])
        late = smoothstep(0.15, 1.0, kk)
        rise = P["rise"] * (0.45 * kk + 0.55 * kk * kk)
        dissolve = smoothstep(P["dis"], 1.0, kk)
        N = noise.fbm(G.X / Rm * 1.7, G.Y / Rm * 1.7 - rise * 2, 0.17 * k, 5)
        plist = []
        for p in puffs:
            dist = p["d"] * Rm * g * (1 + 0.45 * late)
            up = 0.5 + 0.5 * math.sin(p["a"])
            x = math.cos(p["a"]) * dist + p["drift"] * late
            y = math.sin(p["a"]) * dist * 0.85 + rise * (0.5 + 0.8 * up)
            r = p["r"] * Rm * (0.4 + 0.6 * g) * (1 + 0.45 * late)
            heat = p["h0"] * math.exp(-(k / (P["heat"] * p["cool"] * (1.15 - 0.4 * p["d"]))) ** 1.7)
            plist.append((x, y, r, p["depth"], heat, 1.0))
        cov, nz, diff, heat = render_puffs(G, plist, N, rough=0.4 + 0.1 * late, bump=0.5, soft=0.3 + 0.25 * late)
        N2 = noise.fbm(G.X / Rm * 2.6 + 9, (G.Y - rise) / Rm * 2.6, 0.17 * k + 4, 4) * 0.5 + 0.5
        # wisps at the edges from the moment it cools, eaten inward as it dissolves
        er = 0.05 + 0.2 * late + dissolve * 0.6
        cov = cov * smoothstep(er - 0.1, er + 0.25, nz * 0.4 + N2 * 0.6)
        T = clamp01(heat * (0.2 + 0.95 * nz ** 0.8) + 0.35 * (N2 - 0.5) * heat)
        e = smoothstep(0.1, 0.36, T)
        dark = np.array([0.055, 0.05, 0.048], F32)
        lite = np.array([0.36, 0.33, 0.31], F32)
        smoke = dark + (lite - dark) * diff[..., None]
        glow_under = clamp01(heat * 2.4) * (1 - diff) * 0.6
        smoke = smoke + glow_under[..., None] * np.array([1.0, 0.38, 0.08], F32)
        smoke = smoke * (1 - 0.3 * dissolve) + 0.3 * dissolve * np.array([0.42, 0.4, 0.38], F32)
        col = fire_col(T) * e[..., None] + smoke * (1 - e[..., None])
        a = cov * (1 - (1 - e) * (0.18 + 0.4 * dissolve + 0.3 * (1 - nz)))
        endfade = 1 - smoothstep(0.88, 1.0, kk)
        a = a * endfade
        hot = math.exp(-k / (P["heat"] * 0.8))
        haze = blur(cov, 0.03 / G.px) * 0.35 * endfade * (1 - 0.5 * dissolve)
        paint.over(np.array([1.0, 0.5, 0.1], F32) * hot + np.array([0.22, 0.2, 0.19], F32) * (1 - hot),
                   haze * (0.6 + 0.4 * hot))
        halo = hot ** 1.3 * np.exp(-(np.hypot(G.X, G.Y - rise) / (Rm * (0.9 + 0.5 * g))) ** 2) * 0.55
        paint.over(np.array([1.0, 0.55, 0.12], F32), halo)
        paint.over(col, a)
        if k <= 2:
            light = Light(G, True)
            f = [1.0, 0.5, 0.18][k]
            stamp_glow(G, light.v, 0, 0, Rm * 0.6, 3.0 * f, (1, 0.97, 0.85))
            stamp_glow(G, light.v, 0, 0, Rm * 1.2, 0.8 * f, (1, 0.7, 0.3))
            if k == 0:
                for j in range(8):
                    ang = j * math.pi / 4 + 0.2
                    stamp_capsule(G, light.v, 0, 0, math.cos(ang) * Rm * 1.5, math.sin(ang) * Rm * 1.5,
                                  0.003, 1.0, (1, 0.9, 0.6), glow=0.5, glow_w=0.02)
            paint.over(*light.frame())
        if k <= 5:
            rr = Rm * (0.55 + 1.15 * ease_out_cubic(k / 5))
            w = 0.015 + 0.03 * (k / 5)
            d = G.R - rr
            ring = np.where(d > 0, np.exp(-(d / w) ** 2), np.exp(-(d / (w * 3)) ** 2) * 0.6) * (1 - k / 5.5) ** 1.5 * 0.6
            paint.over(np.array([1.0, 0.9, 0.7], F32), ring)
        sp = Light(G, True)
        draw_streaks(G, sp.v, sparks, t, 1.8, col_fn=lambda age: fire_rgb(1 - age * 0.75), blur_dt=0.05)
        paint.over(*sp.frame())
        yield paint.frame()


def fx_impact(spec, G, n):
    """impact_generic / impact_heavy: a pinpoint flare, speed-line shards
    racing out (long while fast, shortening as they slow), a shock ring,
    sparks; heavy adds a second slower ring and tumbling debris chips."""
    P = spec["params"]
    rng = np.random.default_rng(spec["seed"])
    fps = spec["fps"]
    heavy = P.get("heavy", False)
    sc = P["scale"]
    nsh = P["shards"]
    shards = []
    for j in range(nsh):
        a = (j + rng.uniform(-0.35, 0.35)) / nsh * 2 * math.pi
        shards.append(dict(a=a, reach=rng.uniform(0.5, 0.88) * P["reach"], w=rng.uniform(0.014, 0.026) * sc,
                           d=rng.uniform(0, 0.8), b=rng.uniform(0.7, 1.0)))
    sparks = burst_particles(rng, P["sparks"], 0.5 / fps, speed=(1.6, 3.4), life=(0.15, 0.36), g=1.0, k=4.5,
                             r0=(0.03, 0.1), size=(0.006, 0.011), t_jit=0.05)
    debris = []
    if heavy:
        for j in range(P["debris"]):
            a = rng.uniform(0, 2 * math.pi)
            m = int(rng.integers(5, 7))
            verts = []
            for q in range(m):
                aa = q / m * 2 * math.pi + rng.uniform(-0.3, 0.3)
                verts.append((math.cos(aa) * rng.uniform(0.6, 1.0), math.sin(aa) * rng.uniform(0.6, 1.0)))
            sp = rng.uniform(0.9, 2.5)
            debris.append(dict(p=Ballistic(t0=1.0 / fps, x=math.cos(a) * 0.08, y=math.sin(a) * 0.08,
                                           vx=math.cos(a) * sp, vy=math.sin(a) * sp + 0.6, k=1.6, g=3.2,
                                           life=rng.uniform(0.38, 0.55), size=rng.uniform(0.035, 0.06), seed=0),
                               verts=verts, spin=rng.uniform(-16, 16), rot=rng.uniform(0, 6.3)))
    for i in range(n):
        t = i / fps
        L = Light(G, False)
        # the flare: a pinpoint core with a long exponential tail and a star
        fl = [0.8, 1.0, 0.75, 0.45, 0.22, 0.1, 0.04][i] if i < 7 else 0
        if fl:
            stamp_glow(G, L.v, 0, 0, (0.035 + 0.02 * i) * sc, 2.2 * fl, power=1.0)
            stamp_glow(G, L.v, 0, 0, (0.12 + 0.05 * i) * sc, 0.45 * fl, power=1.0)
        if i <= 3:
            s = [0.42, 0.7, 0.8, 0.75][i] * sc
            b = [1.0, 1.3, 0.7, 0.3][i]
            stamp_star(G, L.v, 0, 0, s, b, rot=0.35, thin=0.06, core=0.08, halo=0.08)
            stamp_star(G, L.v, 0, 0, s * 0.6, b * 0.7, rot=0.35 + math.pi / 4, thin=0.07, core=0.08, halo=0.0)
        # shards
        for sh in shards:
            p = (i + 0.8 - sh["d"] * 0.6) / P["shard_frames"]
            if p <= 0 or p > 1.6:
                continue
            pe = min(1.0, p)
            head = sh["reach"] * ease_out_cubic(pe)
            ln = sh["reach"] * (0.6 * (1 - pe) ** 0.8 + 0.06) * (1 - 0.6 * max(0, p - 1) / 0.6)
            tail = max(0.03, head - ln)
            f = sh["b"] * (1 - smoothstep(0.55, 1.6, p))
            if head - tail < 0.005 or f <= 0:
                continue
            ca, sa = math.cos(sh["a"]), math.sin(sh["a"])
            w = sh["w"] * (1 - 0.55 * pe)
            m = head - (head - tail) * 0.22
            pts = [(ca * tail, sa * tail), (ca * m - sa * w, sa * m + ca * w), (ca * head, sa * head),
                   (ca * m + sa * w, sa * m - ca * w)]
            stamp_poly(G, L.v, pts, 1.2 * f, edge=0.35 * f, edge_w=0.006, glow=0.3 * f, glow_w=0.025)
        # rings: a crisp leading edge, a soft wake inside it
        for (start, dur, r0, r1, w0, w1, amp) in P["rings"]:
            k = (i - start) / dur
            if 0 <= k <= 1:
                rr = r0 + (r1 - r0) * ease_out_cubic(k)
                w = w0 + (w1 - w0) * k
                d = G.R - rr
                prof = np.where(d > 0, np.exp(-(d / w) ** 2), np.exp(-(d / (w * 2.5)) ** 2) * 0.3)
                L.v += prof * amp * (1 - k) ** 1.6
        draw_streaks(G, L.v, sparks, t, 1.5, blur_dt=0.04)
        for d in debris:
            p = d["p"]
            ag = p.age(t)
            if ag < 0 or ag > 1:
                continue
            x, y = p.pos(t)
            rot = d["rot"] + d["spin"] * (t - p.t0)
            pts = xform([(vx * p.size, vy * p.size) for vx, vy in d["verts"]], rot, x, y)
            f = (1 - ag) ** 0.9
            glint = 0.6 + 0.4 * max(0.0, math.cos(rot * 1.7)) ** 4
            stamp_poly(G, L.v, pts, 0.5 * f * glint, edge=0.9 * f, edge_w=0.006, glow=0.15 * f, glow_w=0.02)
            x0, y0 = p.pos(max(p.t0, t - 0.06))
            stamp_capsule(G, L.v, x0, y0, x, y, p.size * 0.3, 0.3 * f)
        yield L.frame()


def fx_holy(spec, G, n):
    """holy_burst: a pinpoint of light swells into a sun -- long and short
    tapered rays blooming out and turning slowly, a halo ring, glints
    twinkling along the rays -- then all of it fades from the rim in."""
    rng = np.random.default_rng(spec["seed"])
    rays = []
    k = 30
    for j in range(k):
        a = (j + rng.uniform(-0.25, 0.25)) / k * 2 * math.pi
        long_ = j % 2 == 0
        rays.append((a, rng.uniform(0.7, 0.9) if long_ else rng.uniform(0.38, 0.6),
                     rng.uniform(0.05, 0.075) if long_ else rng.uniform(0.035, 0.05), rng.uniform(0, 6.28),
                     rng.uniform(0.0, 2.0)))
    glints = [(rng.uniform(0, 6.28), rng.uniform(0.25, 0.75), rng.uniform(2, 7), rng.uniform(0.05, 0.09))
              for _ in range(14)]
    for i in range(n):
        u = i / (n - 1)
        L = Light(G, False)
        rot = 0.15 * u
        grow = ease_out_expo(min(1, (i + 0.5) / 5.0))
        life = 1 - smoothstep(0.45, 1.0, u)
        th = (G.TH - rot) % (2 * math.pi)
        acc = G.zeros()
        for a, ln, w, ph, delay in rays:
            g = ease_out_expo(min(1, max(0, i + 0.3 - delay) / 5.0))
            if g <= 0:
                continue
            d = np.abs(((th - a + math.pi) % (2 * math.pi)) - math.pi)
            Lr = ln * g * (0.92 + 0.08 * math.sin(ph + u * 9)) * (1 - 0.25 * smoothstep(0.5, 1.0, u))
            taper = clamp01(1 - G.R / max(Lr, 1e-3))
            width = w * (0.3 + 0.7 * taper)
            prof = clamp01(1 - d / width) ** 1.4 * taper ** 1.1 * smoothstep(0.02, 0.1, G.R)
            acc = np.maximum(acc, prof * (0.85 + 0.15 * math.sin(ph + 2 * math.pi * u * 2)))
        L.v += acc * 1.5 * life
        # bloom: an exponential core (a point, not a disc) and a soft halo
        core = [1.6, 2.4, 1.8, 1.4, 1.2][i] if i < 5 else 1.1
        L.v += np.exp(-G.R / (0.035 + 0.04 * grow)) * core * life
        L.v += np.exp(-(G.R / (0.3 + 0.2 * grow)) ** 2) * 0.4 * life
        if i >= 1:
            rr = 0.15 + 0.6 * ease_out_cubic(min(1, (i - 1) / 8))
            d = G.R - rr
            ring = np.where(d > 0, np.exp(-(d / 0.012) ** 2), np.exp(-(d / 0.05) ** 2) * 0.3)
            L.v += ring * 0.7 * (1 - smoothstep(0.1, 0.7, u))
        for a, rr2, fq, sz in glints:
            tw = max(0.0, math.sin(fq * u * 2 * math.pi + a * 3)) ** 3 * life
            if tw > 0.02 and grow > 0.5:
                rx = rr2 * (0.7 + 0.3 * grow)
                stamp_star(G, L.v, math.cos(a + rot) * rx, math.sin(a + rot) * rx, sz, tw * 1.2, rot=a,
                           core=0.12, halo=0.1)
        yield L.frame()


def fx_heal(spec, G, n):
    """heal_rise: a ring of light at the target's feet, then motes spiralling
    up round a soft column, each trailing a curved comet tail, twinkling as
    they pass in front."""
    rng = np.random.default_rng(spec["seed"])
    fps = spec["fps"]
    motes = []
    for j in range(26):
        motes.append(dict(t0=rng.uniform(0, 0.5), dur=rng.uniform(0.42, 0.55), th0=rng.uniform(0, 6.28),
                          w=rng.uniform(5.0, 7.5) * (1 if j % 2 else -1), rad=rng.uniform(0.3, 0.55),
                          y0=rng.uniform(-0.75, -0.55), h=rng.uniform(1.1, 1.45), sz=rng.uniform(0.014, 0.024)))
    total = (n - 1) / fps

    def where(m, tau):
        e = ease_out_cubic(tau) * 0.6 + tau * 0.4
        th = m["th0"] + m["w"] * tau * m["dur"]
        rad = m["rad"] * (1 - 0.5 * tau)
        return math.sin(th) * rad, m["y0"] + m["h"] * e, math.cos(th)

    for i in range(n):
        t = i / fps
        u = t / total
        L = Light(G, False)
        base = env(u, 0.0, 0.06, 0.2, 0.5)
        ry = (G.Y + 0.7) / 0.13
        rx = G.X / (0.45 + 0.2 * ease_out_cubic(min(1, u / 0.4)))
        rr = np.hypot(rx, ry)
        L.v += (np.exp(-((rr - 1) / 0.1) ** 2) * 0.7 + np.exp(-(rr / 0.9) ** 2) * 0.25) * base
        col = env(u, 0.02, 0.2, 0.45, 0.95)
        L.v += np.exp(-(G.X / 0.28) ** 2) * smoothstep(-0.85, -0.45, G.Y) * (1 - smoothstep(-0.3, 0.85, G.Y)) * 0.3 * col
        for m in motes:
            tau = (t - m["t0"]) / (m["dur"] * total)
            if tau < 0 or tau > 1:
                continue
            fade = smoothstep(0, 0.1, tau) * (1 - smoothstep(0.55, 1.0, tau))
            x, y, depth = where(m, tau)
            front = depth * 0.5 + 0.5
            sz = m["sz"] * (0.7 + 0.45 * front)
            b = fade * (0.5 + 0.5 * front)
            steps = 6
            prev = (x, y)
            for s in range(1, steps + 1):
                tt = tau - s * 0.022
                if tt < 0:
                    break
                px_, py_, _ = where(m, tt)
                q = 1 - s / (steps + 1)
                stamp_capsule(G, L.v, prev[0], prev[1], px_, py_, sz * 0.4 * q, b * 0.55 * q * q)
                prev = (px_, py_)
            stamp_glow(G, L.v, x, y, sz * 3.0, b * 0.35)
            stamp_glow(G, L.v, x, y, sz * 0.8, b * 2.0, power=1.0)
            tw = max(0.0, math.sin(tau * 9 + m["th0"])) ** 4
            if tw > 0.05:
                stamp_star(G, L.v, x, y, sz * 5, b * 0.8 * tw * front, rot=0.3, core=0.1, halo=0.05)
        yield L.frame()


def fx_arcane(spec, G, n):
    """arcane_burst: a rune circle and two counter-turning squares blooming
    out, eight sparkles flung along the compass, glitter, a hot core."""
    rng = np.random.default_rng(spec["seed"])
    fps = spec["fps"]
    stars = [(j * math.pi / 4 + 0.1, rng.uniform(0.5, 0.75), rng.uniform(0.07, 0.11)) for j in range(8)]
    glitter = [(rng.uniform(0, 6.28), rng.uniform(0.2, 0.85), rng.uniform(0, 1), rng.uniform(0.012, 0.022))
               for _ in range(26)]
    for i in range(n):
        u = i / (n - 1)
        L = Light(G, False)
        g = ease_out_expo(min(1, (i + 0.7) / 6))
        life = 1 - smoothstep(0.45, 1.0, u)
        core = [2.6, 2.0, 1.2, 0.7][i] if i < 4 else 0.45 * life
        stamp_glow(G, L.v, 0, 0, 0.1 + 0.06 * g, core)
        stamp_glow(G, L.v, 0, 0, 0.35 * g + 0.05, 0.35 * life)
        # rune circle with ticks
        rr = 0.18 + 0.52 * g
        ring = np.exp(-((G.R - rr) / 0.013) ** 2) * 0.9 + np.exp(-((G.R - rr * 0.86) / 0.008) ** 2) * 0.45
        rot = 0.9 * u
        tick = (np.cos((G.TH - rot) * 24) > 0.86) * np.exp(-((G.R - rr * 0.93) / 0.022) ** 2) * 0.7
        L.v += (ring + tick) * life
        # two squares turning against each other
        for s_, sgn in ((0.0, 1), (math.pi / 4, -1)):
            ang = s_ + sgn * 1.4 * ease_out_cubic(u) + 0.2
            corners = [(math.cos(ang + q * math.pi / 2) * rr * 0.82, math.sin(ang + q * math.pi / 2) * rr * 0.82)
                       for q in range(4)]
            for q in range(4):
                a_, b_ = corners[q], corners[(q + 1) % 4]
                stamp_capsule(G, L.v, a_[0], a_[1], b_[0], b_[1], 0.006, 0.75 * life, glow=0.25 * life, glow_w=0.02)
        # sparkles flung outward
        for a, reach, sz in stars:
            k = ease_out_cubic(min(1, (i - 1) / 7)) if i >= 1 else 0
            if k <= 0:
                continue
            x, y = math.cos(a) * reach * k, math.sin(a) * reach * k
            tw = (0.6 + 0.4 * math.cos(i * 1.9 + a * 5)) * (1 - smoothstep(0.35, 0.95, u))
            stamp_star(G, L.v, x, y, sz * (1.2 - 0.4 * u), 1.3 * tw, rot=0.3 * i)
            px0, py0 = math.cos(a) * reach * k * 0.7, math.sin(a) * reach * k * 0.7
            stamp_capsule(G, L.v, px0, py0, x, y, 0.004, 0.35 * tw)
        for a, rr2, ph, sz in glitter:
            tw = max(0.0, math.sin(2 * math.pi * (u * 2.2 + ph))) ** 4 * (1 - smoothstep(0.5, 1.0, u)) * g
            if tw > 0.03:
                rx = rr2 * (0.5 + 0.5 * g)
                stamp_glow(G, L.v, math.cos(a) * rx, math.sin(a) * rx, sz, 1.6 * tw)
        yield L.frame()


def bolt_path(rng, a, b, rough, depth, branch_p, level=0, out=None):
    """Midpoint-displacement lightning from a to b. Returns [(level, [pts])]."""
    if out is None:
        out = []
    pts = [a, b]
    for d in range(depth):
        new = [pts[0]]
        for j in range(len(pts) - 1):
            (x0, y0), (x1, y1) = pts[j], pts[j + 1]
            ln = math.hypot(x1 - x0, y1 - y0)
            nx, ny = -(y1 - y0) / (ln or 1), (x1 - x0) / (ln or 1)
            off = rng.normal(0, rough * ln)
            mx, my = (x0 + x1) / 2 + nx * off, (y0 + y1) / 2 + ny * off
            new += [(mx, my), (x1, y1)]
        pts = new
    out.append((level, pts))
    if level < 2:
        for j in range(2, len(pts) - 3):
            if rng.uniform() < branch_p:
                x0, y0 = pts[j]
                # branches leave downward and sideways
                dx, dy = pts[j + 1][0] - x0, pts[j + 1][1] - y0
                ang = math.atan2(dy, dx) + rng.choice([-1, 1]) * rng.uniform(0.35, 0.9)
                ln = rng.uniform(0.25, 0.7) * (0.6 if level else 1.0)
                end = (x0 + math.cos(ang) * ln, y0 + math.sin(ang) * ln)
                end = (min(0.85, max(-0.85, end[0])), end[1])
                bolt_path(rng, (x0, y0), end, rough * 1.1, max(3, depth - 2), branch_p * 0.45, level + 1, out)
    return out


def fx_lightning(spec, G, n):
    """lightning_strike: a stepped leader, then four strikes down one channel
    with fresh forks each time, flickering, then the glow at the ground."""
    rng = np.random.default_rng(spec["seed"])
    fps = spec["fps"]
    top, ground = G.ymax - 0.12, -G.ymax + 0.42
    # the channel's coarse shape is shared, so the restrikes follow it
    coarse = [(rng.uniform(-0.25, 0.25), top)]
    for j in range(1, 6):
        y = top + (ground - top) * j / 6
        coarse.append((coarse[-1][0] * 0.5 + rng.uniform(-0.32, 0.32), y))
    coarse.append((0.0, ground))
    bolts = []
    for b in range(4):
        r2 = np.random.default_rng(spec["seed"] + 100 + b)
        segs = []
        for j in range(len(coarse) - 1):
            segs += bolt_path(r2, coarse[j], coarse[j + 1], 0.16, 4, 0.10 + 0.04 * b)
        bolts.append(segs)
    sparks = burst_particles(rng, 18, 2 / fps, speed=(0.8, 2.2), life=(0.25, 0.55), g=3.5, k=1.5,
                             ang=(0.15, math.pi - 0.15), size=(0.008, 0.014), t_jit=0.15)
    for s in sparks:
        s.y += ground
    # frame script: (bolt index, brightness, fraction drawn)
    script = {0: (0, 0.35, 0.45), 1: (0, 0.45, 0.85), 2: (0, 1.0, 1), 3: (0, 0.7, 1), 4: (1, 1.0, 1),
              5: (1, 0.4, 1), 6: (2, 0.95, 1), 7: (2, 0.5, 1), 8: (2, 0.18, 1), 9: (3, 0.85, 1),
              10: (3, 0.42, 1), 11: (3, 0.2, 1), 12: (3, 0.07, 1)}
    for i in range(n):
        t = i / fps
        L = Light(G, False)
        if i in script:
            bi, br, frac = script[i]
            ymin = top + (ground - top) * frac
            for level, pts in bolts[bi]:
                core_r = [0.013, 0.008, 0.005][level]
                lb = br * [1.0, 0.65, 0.4][level]
                if i <= 1:
                    lb *= 0.8
                for j in range(len(pts) - 1):
                    (x0, y0), (x1, y1) = pts[j], pts[j + 1]
                    if min(y0, y1) < ymin - 1e-6:
                        continue
                    stamp_capsule(G, L.v, x0, y0, x1, y1, core_r, 1.5 * lb, glow=0.22 * lb, glow_w=0.022)
            # broad glow along the main channel
            for j in range(len(coarse) - 1):
                (x0, y0), (x1, y1) = coarse[j], coarse[j + 1]
                if min(y0, y1) < ymin:
                    continue
                stamp_capsule(G, L.v, x0, y0, x1, y1, 0.0, 0.0, glow=0.08 * br, glow_w=0.14)
        # ground flash and afterglow
        if i >= 2:
            k = i - 2
            gb = math.exp(-k / 3.5) * (1.0 if i in (2, 4, 6, 9) else 0.75)
            ry = (G.Y - ground) / 0.12
            rx = G.X / 0.5
            L.v += np.exp(-(rx * rx + ry * ry)) * 1.4 * gb
            stamp_glow(G, L.v, 0, ground, 0.12, 2.0 * gb)
            rr = 0.25 + 0.55 * ease_out_cubic(k / 10)
            ring = np.exp(-((np.hypot(G.X / 1.0, (G.Y - ground) / 0.32) - rr) / 0.03) ** 2)
            L.v += ring * 0.6 * max(0, 1 - k / 10) ** 1.5
        draw_streaks(G, L.v, sparks, t, 1.3, blur_dt=0.03)
        yield L.frame()


def tendril_field(G, path, s0, s1, r_tail, r_head, wiggle, ph, steps=48):
    """Union of discs along path(s) for s in [s0, s1] (s1 = head), as a signed distance."""
    if s1 - s0 < 1e-3:
        return None, None
    pts = []
    for j in range(steps + 1):
        s = s0 + (s1 - s0) * j / steps
        x, y, nx, ny = path(s)
        w = math.sin(s * 14 + ph) * wiggle * (1 - s)
        r = r_tail + (r_head - r_tail) * (j / steps)
        pts.append((x + nx * w, y + ny * w, r))
    xs = [p[0] for p in pts]
    ys = [p[1] for p in pts]
    m = max(r_tail, r_head) + 0.08
    sl = G.region(min(xs) - m, max(xs) + m, min(ys) - m, max(ys) + m)
    if sl is None:
        return None, None
    X, Y = G.X[sl], G.Y[sl]
    sd = np.full(X.shape, 9.0, F32)
    for j in range(len(pts) - 1):
        (x0, y0, r0), (x1, y1, r1) = pts[j], pts[j + 1]
        d = sd_segment(X, Y, x0, y0, x1, y1) - (r0 + r1) / 2
        np.minimum(sd, d, out=sd)
    return sl, sd


def fx_shadow(spec, G, n):
    """shadow_burst: long smoky tendrils curl in from the edge -- slow, then
    quickening -- knot at the centre, a violet flash, and a burst of dark
    billows lit violet at their rims, spitting motes, thinning away."""
    rng = np.random.default_rng(spec["seed"])
    noise = Perlin(spec["seed"] + 1)
    fps = spec["fps"]
    tend = []
    for j in range(8):
        th0 = j / 8 * 2 * math.pi + rng.uniform(-0.2, 0.2)
        tend.append(dict(th0=th0, curl=rng.uniform(1.9, 2.6), r0=rng.uniform(0.78, 0.9),
                         w=rng.uniform(0.035, 0.05), ph=rng.uniform(0, 6.28), d=rng.uniform(0, 1.2)))
    motes = burst_particles(rng, 18, 12.5 / fps, speed=(0.7, 1.6), life=(0.25, 0.55), g=-0.5, k=2.5,
                            r0=(0.05, 0.2), size=(0.01, 0.018), t_jit=0.05)
    puffs = make_puffs(rng, 16, 0.42, 5)
    meet = 11
    DARK = np.array([0.06, 0.015, 0.09], F32)
    MID = np.array([0.22, 0.06, 0.32], F32)
    RIM = np.array([0.7, 0.3, 1.0], F32)
    HOT = np.array([0.98, 0.85, 1.0], F32)
    for i in range(n):
        t = i / fps
        paint = Paint(G)
        if i < meet:
            body = G.zeros()
            for td in tend:
                k = max(0.0, (i + 1 - td["d"]) / (meet - td["d"]))
                head = min(1.0, ease_in_cubic(min(1, k)) * 0.7 + min(1, k) * 0.3)
                tail = max(0.0, head - 0.75)
                if head <= 0.01:
                    continue
                steps = 40
                for j in range(steps + 1):
                    s_rel = j / steps                      # 0 at the tail, 1 at the head
                    s = tail + (head - tail) * s_rel
                    rr = td["r0"] * (1 - s) ** 1.05 + 0.015
                    th = td["th0"] + td["curl"] * s ** 1.5
                    wig = math.sin(s * 13 + td["ph"] + i * 0.6) * 0.035 * (1 - s_rel)
                    x = math.cos(th) * rr - math.sin(th) * wig
                    y = math.sin(th) * rr + math.cos(th) * wig
                    r = td["w"] * (0.25 + 0.75 * (1 - s_rel) ** 0.7) * smoothstep(0, 0.3, k)
                    fade = smoothstep(0.0, 0.35, s_rel) if tail > 0 else smoothstep(-0.2, 0.2, s_rel)
                    m = r + 0.01
                    sl = G.region(x - m, x + m, y - m, y + m)
                    if sl is None:
                        continue
                    d = np.hypot(G.X[sl] - x, G.Y[sl] - y) - r
                    np.maximum(body[sl], coverage(d, G.px) * fade, out=body[sl])
            haze = blur(body, 0.035 / G.px)
            edge = clamp01(haze * 2.2) * (1 - body)
            paint.over(RIM, edge * 0.55)
            paint.over(DARK, haze * 0.5)
            col = DARK[None, None, :] * (1 - edge[..., None]) + MID * edge[..., None]
            paint.over(col, body * 0.95)
            gather = smoothstep(meet - 5, meet, i)
            orb = np.exp(-(G.R / (0.05 + 0.06 * gather)) ** 2)
            paint.over(RIM, clamp01(np.exp(-(G.R / (0.1 + 0.1 * gather)) ** 2) * gather * 0.7))
            paint.over(DARK, orb * gather * 0.9)
            yield paint.frame()
            continue
        k = i - meet
        m_ = n - 1 - meet
        kk = k / m_
        g = 0.3 + 0.7 * ease_out_cubic(min(1, k / 5))
        R = 0.55 * g * (1 + 0.3 * kk)
        dissolve = smoothstep(0.3, 1.0, kk)
        N = noise.fbm(G.X / 0.42 * 1.6, G.Y / 0.42 * 1.6, 0.1 * k, 4)
        plist = [(math.cos(p["a"]) * p["d"] * R, math.sin(p["a"]) * p["d"] * R * 0.9 + 0.08 * kk, p["r"] * R,
                  p["depth"], 0.0, 1.0) for p in puffs]
        cov, nz, diff, _ = render_puffs(G, plist, N, rough=0.4, bump=0.6)
        N2 = noise.fbm(G.X * 5 + 9, G.Y * 5, 0.1 * k + 4, 3) * 0.5 + 0.5
        er = dissolve * 0.9
        cov = cov * smoothstep(er - 0.1, er + 0.25, nz * 0.4 + N2 * 0.6)
        rim = clamp01((1 - nz) ** 2 * 1.4) * (0.5 + 0.5 * diff)
        col = DARK[None, None, :] + (MID - DARK)[None, None, :] * diff[..., None] * 0.8
        col = col * (1 - rim[..., None]) + RIM * rim[..., None]
        glow_in = math.exp(-k / 3.0)
        col = col + HOT * (glow_in * nz ** 3 * 0.6)[..., None]
        a = cov * (0.92 - 0.35 * dissolve) * (1 - smoothstep(0.85, 1.0, kk))
        halo = blur(cov, 0.04 / G.px) * 0.45 * (1 - dissolve)
        paint.over(RIM, halo * (0.4 + 0.6 * glow_in))
        paint.over(clamp01(col), a)
        if k <= 2:
            light = Light(G, True)
            fl = [1.0, 0.55, 0.22][k]
            stamp_glow(G, light.v, 0, 0, 0.06 + 0.05 * k, 3.0 * fl, tuple(HOT), power=1.0)
            stamp_glow(G, light.v, 0, 0, 0.3 + 0.15 * k, 0.7 * fl, tuple(RIM))
            paint.over(*light.frame())
        sp = Light(G, True)
        draw_streaks(G, sp.v, motes, t, 1.3, col_fn=lambda age: (0.85, 0.55, 1.0), blur_dt=0.05)
        paint.over(*sp.frame())
        yield paint.frame()


def leaf_poly(length, width, n=10):
    """A pointed leaf outline (convex), along +x, centred on the origin."""
    pts = []
    for j in range(n + 1):
        s = j / n
        x = (s - 0.5) * length
        w = width * math.sin(math.pi * s) ** 0.8 * (1 - 0.25 * s)
        pts.append((x, w))
    for j in range(n - 1, 0, -1):
        s = j / n
        x = (s - 0.5) * length
        w = width * math.sin(math.pi * s) ** 0.8 * (1 - 0.25 * s)
        pts.append((x, -w))
    return pts


def stamp_leaf(G, target, cx, cy, ang, length, width, flip, inten):
    """A shaded leaf: brighter rim, a darker midrib, `flip` -1..1 tumbles it."""
    w = width * max(0.08, abs(flip))
    pts = xform(leaf_poly(length, w), ang, cx, cy)
    m = 0.02
    sl = G.region(*poly_bbox(pts, m))
    if sl is None:
        return
    X, Y = G.X[sl], G.Y[sl]
    sd = sd_convex(X, Y, pts)
    cov = coverage(sd, G.px)
    # midrib: distance to the leaf's axis
    ca, sa = math.cos(ang), math.sin(ang)
    across = np.abs(-(X - cx) * sa + (Y - cy) * ca)
    along = (X - cx) * ca + (Y - cy) * sa
    rib = np.exp(-(across / (0.006 + 0.0 * w)) ** 2) * (np.abs(along) < length * 0.42)
    face = 0.62 + 0.38 * (0.5 + 0.5 * flip)
    rim = np.exp(-np.abs(sd) / 0.007) * 0.5
    v = cov * (face - 0.35 * rib + rim) * inten + 0.25 * inten * np.exp(-np.maximum(sd, 0) / 0.02) * (sd > 0)
    _acc(target, sl, v)


def fx_nature(spec, G, n):
    """nature_bloom: petals unfurl at the centre, then leaves swirl outward
    on a turning spiral, tumbling as they go, over a soft green-white glow."""
    rng = np.random.default_rng(spec["seed"])
    fps = spec["fps"]
    leaves = []
    for j in range(18):
        leaves.append(dict(t0=rng.uniform(0.0, 0.3), dur=rng.uniform(0.55, 0.75), th0=j / 15 * 2 * math.pi + rng.uniform(-0.2, 0.2),
                           reach=rng.uniform(0.55, 0.82), swirl=rng.uniform(1.3, 1.9), len=rng.uniform(0.14, 0.2),
                           tumble=rng.uniform(5, 11), ph=rng.uniform(0, 6.28)))
    pollen = burst_particles(rng, 22, 0.15, speed=(0.6, 1.2), life=(0.4, 0.8), g=-0.5, k=1.5,
                             r0=(0.05, 0.3), size=(0.008, 0.014), t_jit=0.4)
    total = (n - 1) / fps
    for i in range(n):
        t = i / fps
        u = t / total
        L = Light(G, False)
        # glow
        gl = env(u, 0, 0.12, 0.35, 0.9)
        L.v += np.exp(-(G.R / 0.38) ** 2) * 0.55 * gl
        # petals unfurling
        pe = env(u, 0.0, 0.12, 0.18, 0.42)
        if pe > 0:
            open_ = ease_out_back(min(1, u / 0.3))
            for q in range(7):
                a = q / 7 * 2 * math.pi + 0.3 + 0.5 * u
                ln = 0.18 + 0.12 * open_
                cx, cy = math.cos(a) * ln * 0.55, math.sin(a) * ln * 0.55
                stamp_leaf(G, L.v, cx * (1 + 1.5 * u), cy * (1 + 1.5 * u), a, ln, 0.05 + 0.025 * open_,
                           0.6 + 0.4 * open_, 0.55 * pe)
            stamp_glow(G, L.v, 0, 0, 0.05, 1.4 * pe, power=1.0)
        for lf in leaves:
            tau = (t - lf["t0"]) / (lf["dur"] * total)
            if tau < 0 or tau > 1:
                continue
            e = ease_out_cubic(tau)
            rr = 0.08 + lf["reach"] * e
            th = lf["th0"] + lf["swirl"] * e
            x, y = math.cos(th) * rr, math.sin(th) * rr
            # heading: along the spiral's tangent
            dx = -math.sin(th) * rr * lf["swirl"] + math.cos(th) * lf["reach"]
            dy = math.cos(th) * rr * lf["swirl"] + math.sin(th) * lf["reach"]
            ang = math.atan2(dy, dx) + 0.5 * math.sin(lf["ph"] + tau * 6)
            flip = math.cos(lf["ph"] + lf["tumble"] * tau)
            f = smoothstep(0, 0.1, tau) * (1 - smoothstep(0.55, 1.0, tau))
            stamp_leaf(G, L.v, x, y, ang, lf["len"] * (0.6 + 0.4 * smoothstep(0, 0.3, tau)), lf["len"] * 0.32,
                       flip, 1.0 * f)
        draw_streaks(G, L.v, pollen, t, 1.2, blur_dt=0.04, glow=0.8)
        yield L.frame()


def fx_puff(spec, G, n):
    """smoke_puff / poison_puff: particle smoke -- each billow is its own
    particle, spawned in a quick burst, thrown out and slowing, swelling,
    drifting up and thinning on its own clock, so the cloud's outline never
    stops changing. Neutral grey: tinted in the client."""
    P = spec["params"]
    rng = np.random.default_rng(spec["seed"])
    noise = Perlin(spec["seed"] + 1)
    fps = spec["fps"]
    R = P["R"]
    total = (n - 1) / fps
    parts = []
    for j in range(P.get("puffs", 28)):
        a = rng.uniform(0, 2 * math.pi)
        parts.append(dict(t0=rng.uniform(0, 0.1) * total,
                          life=rng.uniform(0.72, 0.98) * total, a=a,
                          d=rng.uniform(0.2, 0.95) * R * (0.45 if j < 6 else 1.0),
                          r0=rng.uniform(0.08, 0.13), r1=rng.uniform(0.2, 0.32) * R / 0.5,
                          rise=rng.uniform(0.05, 0.2) * P["rise"] / 0.2, depth=rng.uniform(0, 0.12),
                          k=rng.uniform(3.5, 6.0)))
    bubbles = [dict(t=rng.uniform(0.08, 0.5), a=rng.uniform(0, 6.28), d=rng.uniform(0.1, 0.6),
                    r=rng.uniform(0.05, 0.085)) for _ in range(P.get("bubbles", 0))]
    motes = burst_particles(rng, P.get("motes", 0), 0.0, speed=(1.0, 2.0), life=(0.2, 0.45), g=1.5, k=3,
                            r0=(0.05, 0.2), size=(0.01, 0.018))
    for i in range(n):
        u = i / (n - 1)
        t = i / fps
        paint = Paint(G)
        N = noise.fbm(G.X * 2.6, G.Y * 2.6 - u * 1.2, 0.15 * i, 5)
        plist = []
        for p in parts:
            tau = (t - p["t0"]) / p["life"]
            if tau < 0 or tau > 1:
                continue
            out = 1 - math.exp(-p["k"] * tau)
            dist = p["d"] * out / (1 - math.exp(-p["k"]))
            x = math.cos(p["a"]) * dist
            y = math.sin(p["a"]) * dist * 0.85 + p["rise"] * tau
            r = p["r0"] + (p["r1"] - p["r0"]) * ease_out_cubic(min(1, tau * 2.5))
            alpha = smoothstep(0, 0.05, tau) * (1 - smoothstep(0.3, 0.95, tau))
            plist.append((x, y, r, p["depth"], 0.0, alpha))
        if plist:
            cov, nz, diff, _ = render_puffs(G, plist, N, rough=0.4, bump=0.8, soft=0.5)
        else:
            cov = nz = diff = G.zeros()
        N2 = noise.fbm(G.X * 4 + 9, G.Y * 4 - u * 2, 0.15 * i + 4, 4) * 0.5 + 0.5
        thr = 0.12 + 0.5 * u
        cov = cov * smoothstep(thr - 0.12, thr + 0.2, nz * 0.4 + N2 * 0.6)
        lum = P["dark"] + (P["light"] - P["dark"]) * diff
        a = cov * P["alpha"] * (1 - smoothstep(0.9, 1.0, u))
        haze = blur(cov, 0.03 / G.px) * 0.3 * (1 - u)
        paint.over(np.full(3, P["dark"] * 0.5 + P["light"] * 0.5, F32), haze)
        paint.over(np.repeat(lum[..., None], 3, axis=2), a)
        for b in bubbles:
            k = (u - b["t"]) / 0.25
            if k < 0 or k > 1:
                continue
            g = ease_out_cubic(min(1, u / 0.3))
            bx = math.cos(b["a"]) * b["d"] * R * g
            by = math.sin(b["a"]) * b["d"] * R * g + 0.1 * u
            br = b["r"] * (0.4 + 0.8 * ease_out_cubic(min(1, k / 0.8)))
            d = np.hypot(G.X - bx, G.Y - by)
            if k < 0.8:
                shell = np.exp(-((d - br) / 0.009) ** 2) * 0.85 + clamp01(1 - d / br) * 0.3
                hl = np.exp(-(np.hypot(G.X - bx + br * 0.38, G.Y - by - br * 0.38) / (br * 0.22)) ** 2)
                paint.over(np.repeat((0.7 + 0.3 * hl)[..., None], 3, axis=2), clamp01(shell + hl * 0.9))
            else:
                pop = (k - 0.8) / 0.2
                ring = np.exp(-((d - br * (1 + 0.8 * pop)) / 0.01) ** 2) * (1 - pop)
                paint.over(np.ones(3, F32), ring)
        if motes:
            sp = Light(G, False)
            draw_streaks(G, sp.v, motes, t, 0.9, blur_dt=0.03, glow=0.0)
            _, sa = sp.frame()
            paint.over(np.full(3, P["dark"], F32), sa * 0.9)
        yield paint.frame()


def fx_dust(spec, G, n):
    """dust_ring: dust thrown out along the ground round a landing -- a ring
    of small billows racing out and slowing, swelling and thinning, with
    grit skittering ahead of it. Top-down: draw it round the minion's base."""
    rng = np.random.default_rng(spec["seed"])
    noise = Perlin(spec["seed"] + 1)
    fps = spec["fps"]
    m = 26
    puffs = []
    for j in range(m):
        a = (j + rng.uniform(-0.35, 0.35)) / m * 2 * math.pi
        puffs.append(dict(a=a, r0=rng.uniform(0.3, 0.38), r1=rng.uniform(0.66, 0.8), s=rng.uniform(0.07, 0.11),
                          depth=rng.uniform(0, 0.05), k=rng.uniform(3.0, 5.0)))
    grit = []
    for j in range(18):
        a = rng.uniform(0, 2 * math.pi)
        grit.append(dict(a=a, r0=rng.uniform(0.34, 0.4), r1=rng.uniform(0.75, 0.9), s=rng.uniform(0.01, 0.017),
                         k=rng.uniform(4, 7), life=rng.uniform(0.5, 0.85)))
    for i in range(n):
        u = i / (n - 1)
        paint = Paint(G)
        N = noise.fbm(G.X * 3.0, G.Y * 3.0, 0.15 * i, 4)
        plist = []
        for p in puffs:
            out = (1 - math.exp(-p["k"] * (u + 0.06))) / (1 - math.exp(-p["k"] * 1.06))
            rr = p["r0"] + (p["r1"] - p["r0"]) * out
            r = p["s"] * (1 + 1.2 * out)
            plist.append((math.cos(p["a"]) * rr, math.sin(p["a"]) * rr, r, p["depth"], 0.0, 1.0))
        cov, nz, diff, _ = render_puffs(G, plist, N, rough=0.45, bump=0.8, soft=0.5)
        N2 = noise.fbm(G.X * 5 + 9, G.Y * 5, 0.15 * i + 4, 3) * 0.5 + 0.5
        thr = 0.2 + 0.6 * u
        cov = cov * smoothstep(thr - 0.15, thr + 0.2, nz * 0.4 + N2 * 0.6)
        lum = 0.42 + 0.6 * diff
        a = cov * 0.68 * (1 - smoothstep(0.5, 1.0, u)) * smoothstep(-1, 0.5, i)
        haze = blur(cov, 0.03 / G.px) * 0.3 * (1 - u)
        paint.over(np.full(3, 0.7, F32), haze)
        paint.over(np.repeat(lum[..., None], 3, axis=2), a)
        gl = G.zeros()
        for p in grit:
            if u > p["life"]:
                continue
            out = (1 - math.exp(-p["k"] * u)) / (1 - math.exp(-p["k"] * p["life"]))
            rr = p["r0"] + (p["r1"] - p["r0"]) * out
            f = 1 - smoothstep(0.5, 1.0, u / p["life"])
            x, y = math.cos(p["a"]) * rr, math.sin(p["a"]) * rr
            stamp_glow(G, gl, x, y, p["s"], 1.0 * f, power=4.0)
        paint.over(np.full(3, 0.45, F32), clamp01(gl) * 0.9)
        yield paint.frame()


# The arc's middle passes through the frame's centre; the cross's second
# stroke is this arc turned 90 degrees about it.
SLASH_C, SLASH_R = (0.955, -0.955), 1.35
SLASH_A0, SLASH_A1 = math.radians(104), math.radians(166)


def slash_layer(G, target, k, mirror=False, power=1.0, width=0.11):
    """One blade arc, k frames after it started (adds light). `mirror`: the
    arc turned 90 degrees anticlockwise (the cross's second stroke)."""
    cx, cy = SLASH_C
    if mirror:
        X, Y = G.Y, -G.X
    else:
        X, Y = G.X, G.Y
    dx, dy = X - cx, Y - cy
    rho = np.hypot(dx, dy)
    phi = np.arctan2(dy, dx) % (2 * math.pi)
    span = SLASH_A1 - SLASH_A0
    head = SLASH_A0 + span * ease_out_quart(min(1, (k + 1) / 5.0))
    tail = SLASH_A0 + span * ease_in_out(min(1, max(0, k - 2.0) / 8.0)) ** 0.8
    if head - tail < 1e-3:
        return
    s = clamp01((phi - tail) / (head - tail))
    inside = (phi >= tail) & (phi <= head + 0.05)
    w = width * s ** 0.55 * smoothstep(1.0, 0.9, s) * power ** 0.5
    outer = SLASH_R
    sd = np.maximum(rho - outer, (outer - w) - rho)
    body = coverage(sd, G.px) * inside
    edge = np.exp(-np.abs(rho - outer) / 0.006) * inside * smoothstep(0.0, 0.6, s)
    fill = np.exp(-np.maximum(outer - rho, 0) / np.maximum(w * 0.5, 1e-3))
    v = body * (0.35 + 0.65 * fill) * s ** 0.7 + edge * 0.9 * s ** 0.5
    glow = np.exp(-np.maximum(rho - outer, 0) / 0.03) * (rho > outer) * inside * s ** 1.5 * 0.4
    fade = 1 - smoothstep(7, 13, k)
    target += (v + glow) * power * fade
    # the hot head
    if k <= 6:
        hx, hy = cx + math.cos(head) * outer, cy + math.sin(head) * outer
        if mirror:
            hx, hy = -hy, hx
        stamp_glow(G, target, hx, hy, 0.05, 1.2 * (1 - k / 7) * power)


def fx_slash(spec, G, n):
    """slash: one fast curved blade arc with a crescent trail; slash_cross:
    two crossing in an X, the second a beat later, with a flash where they cross."""
    P = spec["params"]
    rng = np.random.default_rng(spec["seed"])
    fps = spec["fps"]
    cross = P.get("cross", False)
    sparks = []
    for j in range(10 if not cross else 14):
        k = rng.uniform(0.5, 4.5)
        mirror = cross and j % 2 == 1
        a = SLASH_A0 + (SLASH_A1 - SLASH_A0) * ease_out_quart((k + 1) / 6)
        x = SLASH_C[0] + math.cos(a) * SLASH_R
        y = SLASH_C[1] + math.sin(a) * SLASH_R
        tx, ty = -math.sin(a), math.cos(a)                # direction of travel
        sp = rng.uniform(1.0, 2.2)
        spread = rng.uniform(-0.5, 0.5)
        vx = tx * sp + math.cos(a) * spread
        vy = ty * sp + math.sin(a) * spread
        if mirror:
            x, y, vx, vy = -y, x, -vy, vx
        sparks.append(Ballistic(t0=(k + (P["delay"] if mirror else 0)) / fps, x=x, y=y, vx=vx, vy=vy, k=3.5,
                                g=1.2, life=rng.uniform(0.15, 0.35), size=rng.uniform(0.005, 0.009), seed=0))
    for i in range(n):
        t = i / fps
        L = Light(G, False)
        slash_layer(G, L.v, i)
        if cross:
            k2 = i - P["delay"]
            if k2 >= -0.5:
                slash_layer(G, L.v, k2, mirror=True)
            kc = i - P["delay"] - 2
            if 0 <= kc <= 6:
                f = [1.0, 0.8, 0.5, 0.3, 0.15, 0.07, 0.03][kc]
                stamp_glow(G, L.v, 0, 0, 0.08 + 0.03 * kc, 2.2 * f)
                stamp_star(G, L.v, 0, 0, 0.45 + 0.08 * kc, 1.3 * f, rot=math.pi / 4)
                stamp_star(G, L.v, 0, 0, 0.3 + 0.05 * kc, 0.8 * f, rot=0)
        draw_streaks(G, L.v, sparks, t, 1.3, blur_dt=0.03)
        yield L.frame()


def hex_cells(radius, cell, rmax):
    """Centres of a hex grid inside rmax, with the hexagon of each (flat top)."""
    out = []
    dx = cell * 1.5
    dy = cell * math.sqrt(3)
    cols = int(rmax / dx) + 2
    for q in range(-cols, cols + 1):
        for r in range(-cols * 2, cols * 2 + 1):
            x = q * dx
            y = r * dy + (dy / 2 if q % 2 else 0)
            if math.hypot(x, y) < rmax - cell * 0.35:
                hexa = [(x + math.cos(k * math.pi / 3) * cell, y + math.sin(k * math.pi / 3) * cell) for k in range(6)]
                out.append(((x, y), hexa))
    return out


def bubble(G, R, inten, hex_amt, cells):
    """The intact shield: bright rim, faint fill, hex facets, a specular arc."""
    v = np.exp(-((G.R - R) / 0.014) ** 2) * 1.0 + np.exp(-np.maximum(G.R - R, 0) / 0.025) * (G.R > R) * 0.3
    inside = coverage(G.R - R, G.px)
    v = v + inside * (0.12 + 0.22 * (G.R / R) ** 3)
    spec_ = np.exp(-((G.R - R * 0.8) / 0.03) ** 2) * np.exp(-((G.TH - 2.3) / 0.35) ** 2)
    v = v + spec_ * 0.7
    out = v * inten
    if hex_amt > 0:
        edges = G.zeros()
        for (cx, cy), hexa in cells:
            sl = G.region(*poly_bbox(hexa, 0.02))
            if sl is None:
                continue
            sd = sd_convex(G.X[sl], G.Y[sl], hexa)
            np.maximum(edges[sl], np.exp(-np.abs(sd) / 0.006), out=edges[sl])
        out = out + edges * inside * hex_amt
    return out


def fx_shield(spec, G, n):
    """shield_break: the bubble flashes and cracks, its hex facets fly apart
    spinning and glinting; shield_form: facets gather and the rim closes."""
    P = spec["params"]
    rng = np.random.default_rng(spec["seed"])
    fps = spec["fps"]
    R = 0.62
    cell = 0.13
    cells = hex_cells(R, cell, R)
    form = P.get("form", False)
    pieces = []
    for (cx, cy), hexa in cells:
        # a breaking shield cracks each facet in two: glassy shards, not tiles
        halves = [hexa]
        if not form:
            t_ = rng.uniform(0, math.pi)
            nx, ny = math.cos(t_), math.sin(t_)
            c_ = nx * cx + ny * cy
            halves = [h for h in (clip_poly(hexa, nx, ny, c_), clip_poly(hexa, -nx, -ny, -c_)) if len(h) >= 3]
        for h in halves:
            hx = sum(v[0] for v in h) / len(h)
            hy = sum(v[1] for v in h) / len(h)
            d = math.hypot(hx, hy)
            a = math.atan2(hy, hx) if d > 1e-3 else rng.uniform(0, 6.28)
            pieces.append(dict(c=(hx, hy), hexa=[(x - hx, y - hy) for x, y in h], a=a + rng.uniform(-0.3, 0.3),
                               sp=rng.uniform(0.7, 1.2) * (0.45 + d / R), spin=rng.uniform(-12, 12),
                               ph=rng.uniform(0, 6.28), shrink=rng.uniform(0.82, 0.95), delay=rng.uniform(0, 2.5)))
    rim_pieces = []
    m = 16
    for j in range(m):
        a0 = j / m * 2 * math.pi
        rim_pieces.append(dict(a0=a0, a1=a0 + 2 * math.pi / m * 0.8, sp=rng.uniform(0.6, 1.0), spin=rng.uniform(-4, 4)))
    glints = burst_particles(rng, 14, 1.5 / fps, speed=(0.5, 1.3), life=(0.25, 0.5), g=0.5, k=2,
                             r0=(R * 0.6, R), size=(0.04, 0.07), t_jit=0.1)
    for i in range(n):
        t = i / fps
        L = Light(G, False)
        if form:
            # facets fly IN from outside, the rim closes, a flash, then rest
            done = 10
            for pc in pieces:
                # every facet has landed by done - 2 and stays until the flash
                k = (i - pc["delay"]) / (done - 2 - pc["delay"])
                if k < 0:
                    continue
                e = ease_out_cubic(min(1, k))
                off = (1 - e) * pc["sp"] * 0.45
                cx = pc["c"][0] + math.cos(pc["a"]) * off
                cy = pc["c"][1] + math.sin(pc["a"]) * off
                rot = pc["spin"] * 0.08 * (1 - e)
                pts = xform(pc["hexa"], rot, cx, cy, s=pc["shrink"] * (0.6 + 0.4 * e))
                f = smoothstep(0, 0.3, k)
                stamp_poly(G, L.v, pts, 0.18 * f, edge=0.9 * f, edge_w=0.007)
            if i < done:
                rr = R + (0.95 - R) * (1 - ease_out_cubic(i / done))
                L.v += np.exp(-((G.R - rr) / 0.014) ** 2) * (0.3 + 0.7 * i / done)
            else:
                k = i - done
                flash = [1.0, 0.55, 0.3, 0.15, 0.06, 0.0][min(k, 5)]
                rest = 0.75 + 0.25 * flash
                L.v += bubble(G, R, rest + flash * 0.5, 0.35 + 0.6 * flash, cells)
                if flash:
                    stamp_glow(G, L.v, 0, 0, R * 1.05, 0.6 * flash)
            yield L.frame()
            continue
        # break
        if i == 0:
            L.v += bubble(G, R, 1.0, 0.25, cells)
            yield L.frame()
            continue
        if i == 1:
            L.v += bubble(G, R, 1.5, 1.6, cells)
            stamp_glow(G, L.v, 0, 0, R * 0.9, 0.8)
            yield L.frame()
            continue
        k = i - 2
        kt = k / fps
        for pc in pieces:
            kk = max(0.0, kt - pc["delay"] * 0.01)
            off = pc["sp"] * ((1 - math.exp(-5.0 * kk)) * 0.55 + kk * 0.3)
            cx = pc["c"][0] + math.cos(pc["a"]) * off
            cy = pc["c"][1] + math.sin(pc["a"]) * off - 0.6 * kk * kk
            rot = pc["spin"] * kk
            life = 1 - smoothstep(0.1, 0.75, k / (n - 3))
            s = pc["shrink"] * (1 - 0.45 * k / (n - 3))
            pts = xform(pc["hexa"], rot, cx, cy, s=s)
            glint = 0.6 + 0.6 * max(0, math.cos(pc["ph"] + rot * 1.3)) ** 6
            stamp_poly(G, L.v, pts, 0.25 * life * glint, edge=1.0 * life * glint, edge_w=0.006,
                       glow=0.15 * life, glow_w=0.02)
        for rp in rim_pieces:
            off = rp["sp"] * (1 - math.exp(-3.0 * kt)) / 3.0 * 1.5
            life = 1 - smoothstep(0.1, 0.7, k / (n - 3))
            if life <= 0:
                continue
            am = (rp["a0"] + rp["a1"]) / 2
            ln = (rp["a1"] - rp["a0"]) * R * (1 - 0.5 * k / (n - 3))
            rr = R + off
            cx, cy = math.cos(am) * rr, math.sin(am) * rr - 0.5 * kt * kt
            tx, ty = -math.sin(am + rp["spin"] * kt * 0.2), math.cos(am + rp["spin"] * kt * 0.2)
            stamp_capsule(G, L.v, cx - tx * ln / 2, cy - ty * ln / 2, cx + tx * ln / 2, cy + ty * ln / 2,
                          0.008, 1.0 * life, glow=0.3 * life, glow_w=0.025)
        if k <= 5:
            rr = R + 0.3 * ease_out_cubic(k / 5)
            L.v += np.exp(-((G.R - rr) / (0.015 + 0.02 * k / 5)) ** 2) * 0.8 * (1 - k / 5.5)
        for gp in glints:
            ag = gp.age(t)
            if 0 <= ag <= 1:
                x, y = gp.pos(t)
                stamp_star(G, L.v, x, y, gp.size * (1 - ag * 0.5), 1.2 * math.sin(math.pi * ag), rot=0.3)
        yield L.frame()


ICE_HI = (0.92, 0.98, 1.0)
ICE_MID = (0.42, 0.72, 0.97)
ICE_DEEP = (0.12, 0.32, 0.72)


def crystal_poly(length, width):
    """A crystal spike along +x from the origin: base, shoulders, tip."""
    return [(0.0, -width * 0.6), (length * 0.72, -width), (length, 0.0), (length * 0.72, width), (0.0, width * 0.6)]


def draw_crystal(G, paint, pts_local, ang, tx, ty, alpha, flash=0.0, rotlight=0.0, scale=1.0):
    """Two facets either side of the spike's axis (lit / shaded), a bright
    ridge down the axis, a thin white rim; slightly translucent."""
    upper = clip_poly(pts_local, 0, -1, 0.0)     # y >= 0
    lower = clip_poly(pts_local, 0, 1, 0.0)      # y <= 0
    lit = 0.5 + 0.5 * math.cos(ang - 2.2 + rotlight)
    ca, sa = math.cos(ang), math.sin(ang)
    for half, bright in ((upper, lit), (lower, 1 - lit)):
        if len(half) < 3:
            continue
        pts = xform(half, ang, tx, ty, s=scale)
        sl = G.region(*poly_bbox(pts, 0.02))
        if sl is None:
            continue
        X, Y = G.X[sl], G.Y[sl]
        sd = sd_convex(X, Y, pts)
        cov = coverage(sd, G.px)
        # depth across the facet: 0 at the ridge, 1 at the outer edge
        across = np.abs(-(X - tx) * sa + (Y - ty) * ca)
        col = np.array(ICE_DEEP, F32) * (1 - bright) + np.array(ICE_MID, F32) * bright
        rgb = np.broadcast_to(col, sd.shape + (3,)).copy()
        ridge = np.exp(-(across / 0.007) ** 2)
        rim = np.exp(-np.abs(sd) / 0.0035) * coverage(sd - 0.004, G.px)
        hi = clamp01(ridge * (0.5 + 0.5 * bright) + rim * 0.8)
        rgb = rgb * (1 - hi[..., None]) + np.array(ICE_HI, F32) * hi[..., None]
        rgb = rgb * (1 - flash) + np.array(ICE_HI, F32) * flash
        a = clamp01(cov * (0.72 + 0.2 * bright + 0.25 * hi)) * alpha
        pc, pa = paint.c[sl], paint.a[sl]
        paint.c[sl] = rgb * a[..., None] + pc * (1 - a[..., None])
        paint.a[sl] = a + pa * (1 - a)


def fx_frost(spec, G, n):
    """frost_shatter: a jagged cluster of ice spikes bursts out of the target
    (overshooting, then locking), creaks -- cracks running up the spikes --
    flashes white, and breaks into spinning shards in a burst of frost mist."""
    rng = np.random.default_rng(spec["seed"])
    noise = Perlin(spec["seed"] + 1)
    fps = spec["fps"]
    crystals = []
    m = 13
    for j in range(m):
        a = (j + rng.uniform(-0.45, 0.45)) / m * 2 * math.pi + 0.2
        size = rng.choice([1.0, 1.0, 0.75, 0.55])
        crystals.append(dict(a=a, L=rng.uniform(0.38, 0.66) * size, W=rng.uniform(0.07, 0.1) * (0.6 + 0.4 * size),
                             d=rng.uniform(0, 2.0), off=rng.uniform(0.0, 0.12), lean=rng.uniform(-0.25, 0.25)))
    grow_end, crack = 5, 8
    pieces = []
    for c in crystals:
        poly = crystal_poly(c["L"], c["W"])
        # oblique cuts: shards, not slices
        cuts = []
        for q in range(2):
            x0 = c["L"] * (0.3 + 0.35 * q + rng.uniform(-0.06, 0.06))
            t_ = rng.uniform(-0.9, 0.9)
            nx, ny = math.cos(t_), math.sin(t_)
            cuts.append((nx, ny, nx * x0))
        regions = [[(-1, 0, 0)], [], []]
        parts = [poly]
        for nx, ny, cc in cuts:
            new = []
            for p in parts:
                a_ = clip_poly(p, nx, ny, cc)
                b_ = clip_poly(p, -nx, -ny, -cc)
                new += [x for x in (a_, b_) if len(x) >= 3]
            parts = new
        for p in parts:
            mx = sum(v[0] for v in p) / len(p)
            my = sum(v[1] for v in p) / len(p)
            local = [(v[0] - mx, v[1] - my) for v in p]
            sp = rng.uniform(0.7, 1.4) * (0.55 + mx / c["L"])
            pieces.append(dict(local=local, mx=mx + c["off"], my=my, a=c["a"] + c["lean"], sp=sp,
                               spin=rng.uniform(-11, 11), side=rng.uniform(-0.4, 0.4)))
    dust = burst_particles(rng, 26, crack / fps, speed=(0.4, 1.4), life=(0.3, 0.7), g=1.2, k=2.0,
                           r0=(0.1, 0.45), size=(0.025, 0.05), t_jit=0.08)
    mist_puffs = make_puffs(rng, 10, 0.4, 0)
    for i in range(n):
        t = i / fps
        paint = Paint(G)
        if i <= crack:
            mist = env(i / crack, 0, 0.5, 1, 1.01) * 0.3
            D = np.exp(-(G.R / 0.45) ** 2) * (0.7 + 0.5 * noise.fbm(G.X * 3, G.Y * 3, i * 0.1, 3))
            paint.over(np.array(ICE_MID, F32), clamp01(D) * mist)
        else:
            k = (i - crack) / (n - 1 - crack)
            R = 0.35 + 0.25 * ease_out_cubic(k)
            N = noise.fbm(G.X / R * 1.5, G.Y / R * 1.5, 0.1 * i, 4)
            plist = [(math.cos(p["a"]) * p["d"] * R, math.sin(p["a"]) * p["d"] * R - 0.1 * k, p["r"] * R * (0.8 + 0.5 * k),
                      p["depth"], 0.0, 1.0) for p in mist_puffs]
            cov, nz, diff, _ = render_puffs(G, plist, N, rough=0.4)
            N2 = noise.fbm(G.X * 4 + 3, G.Y * 4, 0.1 * i, 3) * 0.5 + 0.5
            cov = cov * smoothstep(k * 0.9 - 0.1, k * 0.9 + 0.25, nz * 0.4 + N2 * 0.6)
            col = np.array(ICE_MID, F32)[None, None, :] * (0.45 + 0.3 * diff[..., None]) + 0.45 * diff[..., None] + 0.12
            paint.over(clamp01(col), cov * 0.4 * (1 - k) ** 0.7)
        if i <= crack:
            flash = 0.0 if i < crack else 0.85
            creak = smoothstep(grow_end, crack - 1, i)
            for c in crystals:
                p = (i + 1 - c["d"] * 0.6) / (grow_end - c["d"] * 0.6)
                g = ease_out_back(min(1, max(0, p)), 1.6)
                if g <= 0.02:
                    continue
                L = c["L"] * g * (1 + 0.015 * math.sin(i * 2.7 + c["a"]) * creak)
                poly = crystal_poly(L, c["W"] * (0.55 + 0.45 * min(1, g)))
                tx, ty = math.cos(c["a"]) * c["off"], math.sin(c["a"]) * c["off"]
                draw_crystal(G, paint, poly, c["a"] + c["lean"] * 0.3, tx, ty, 1.0, flash)
            core = Light(G, True)
            stamp_glow(G, core.v, 0, 0, 0.1, 0.8 + 0.8 * creak + (1.6 if i == crack else 0), ICE_HI)
            if i == crack:
                stamp_glow(G, core.v, 0, 0, 0.6, 0.9, ICE_MID)
            if creak > 0 and i < crack:
                # cracks running out along the spikes
                for c in crystals:
                    reach = c["L"] * min(1.0, creak * 1.1)
                    a = c["a"] + c["lean"] * 0.3
                    x0, y0 = math.cos(a) * c["off"], math.sin(a) * c["off"]
                    pts = [(x0, y0)]
                    for s in range(1, 4):
                        d = reach * s / 3
                        jit = (0.018 if s < 3 else 0) * (1 if (s + int(c["d"] * 10)) % 2 else -1)
                        pts.append((x0 + math.cos(a) * d - math.sin(a) * jit, y0 + math.sin(a) * d + math.cos(a) * jit))
                    for s in range(3):
                        stamp_capsule(G, core.v, *pts[s], *pts[s + 1], 0.0025, 1.0 * creak, ICE_HI,
                                      glow=0.25 * creak, glow_w=0.015)
            paint.over(*core.frame())
        else:
            k = i - crack
            kt = k / fps
            life = 1 - smoothstep(0.25, 1.0, k / (n - 1 - crack))
            for pc in pieces:
                dist = pc["mx"] + pc["sp"] * (1 - math.exp(-2.6 * kt)) / 2.6 * 1.4
                a = pc["a"] + pc["side"] * (1 - math.exp(-2.6 * kt)) * 0.35
                ca, sa = math.cos(pc["a"]), math.sin(pc["a"])
                tx = math.cos(a) * dist - sa * pc["my"]
                ty = math.sin(a) * dist + ca * pc["my"] - 1.0 * kt * kt
                rot = pc["a"] + pc["spin"] * kt
                fl = max(0.0, 0.7 - k * 0.3)
                draw_crystal(G, paint, pc["local"], rot, tx, ty, life, fl, rotlight=pc["spin"] * kt * 0.6,
                             scale=1 - 0.35 * k / (n - 1 - crack))
            if k <= 4:
                rr = 0.3 + 0.5 * ease_out_cubic(k / 4)
                d = G.R - rr
                ring = np.where(d > 0, np.exp(-(d / 0.02) ** 2), np.exp(-(d / 0.06) ** 2) * 0.4) * (1 - k / 4.5)
                paint.over(np.array(ICE_HI, F32), ring * 0.75)
            gl = Light(G, False)
            for p in dust:
                ag = p.age(t)
                if 0 <= ag <= 1:
                    x, y = p.pos(t)
                    tw = 0.5 + 0.5 * math.cos(p.seed % 7 + ag * 14)
                    stamp_star(G, gl.v, x, y, p.size * (1 - 0.5 * ag), 1.1 * (1 - ag) * tw, rot=0.4)
            _, ga = gl.frame()
            paint.over(np.array(ICE_HI, F32), ga)
        yield paint.frame()


def fx_freeze(spec, G, n):
    """freeze_form: frost creeping in over a minion's oval from its rim -- a
    jagged crystalline front -- with ice shards bristling unevenly at the
    edge. The interior stays translucent (the minion shows through); the
    last frame is the frozen state and holds."""
    rng = np.random.default_rng(spec["seed"])
    noise = Perlin(spec["seed"] + 1)
    rx, ry, cy0 = 0.66, 0.76, 0.05
    E = np.hypot(G.X / rx, (G.Y - cy0) / ry)
    seeds = []
    while len(seeds) < 26:
        x, y = rng.uniform(-1, 1), rng.uniform(-1, 1)
        if math.hypot(x, y) < 1.0:
            seeds.append((x * rx, y * ry + cy0))
    d1 = np.full(G.X.shape, 9, F32)
    d2 = np.full(G.X.shape, 9, F32)
    cid = np.zeros(G.X.shape, np.int32)
    for j, (sx, sy) in enumerate(seeds):
        d = np.hypot(G.X - sx, G.Y - sy)
        closer = d < d1
        d2 = np.where(closer, d1, np.minimum(d2, d))
        cid = np.where(closer, j, cid)
        d1 = np.where(closer, d, d1)
    facet = np.exp(-((d2 - d1) / 0.007) ** 2)
    cell_b = rng.uniform(0.0, 1.0, len(seeds)).astype(F32)[cid]
    jag = noise.fbm(G.X * 6, G.Y * 6, 0.0, 4)
    frost = clamp01(noise.fbm(G.X * 9, G.Y * 9, 3.0, 4, turb=True) * 1.6)
    arrive = (1 - E) + 0.14 * jag + 0.05 * cell_b
    inside = coverage((E - 1) * rx, G.px)
    spikes = []
    a = 0.0
    while a < 2 * math.pi - 0.15:
        cluster = int(rng.integers(1, 4))
        for c in range(cluster):
            spikes.append((a + rng.uniform(-0.06, 0.06), rng.uniform(0.07, 0.2) * (1.0 if c == 0 else 0.65),
                           rng.uniform(0.022, 0.04), rng.uniform(0, 0.3), rng.uniform(-0.45, 0.45)))
        a += rng.uniform(0.22, 0.5)
    gloss_d = (G.X + G.Y * 0.85) - 0.1
    for i in range(n):
        u = i / (n - 1)
        paint = Paint(G)
        front = -0.1 + 1.4 * ease_out_cubic(min(1, (i + 0.5) / (n * 0.65)))
        cov = smoothstep(front + 0.025, front - 0.025, arrive) * inside
        frontline = np.exp(-((arrive - front) / 0.025) ** 2) * inside * (front < 1.3)
        rimfrost = smoothstep(0.62, 1.0, E)
        col = np.array(ICE_MID, F32)[None, None, :] * (0.75 + 0.2 * cell_b[..., None]) + 0.18
        white = clamp01(rimfrost * 0.55 + frost * (0.25 + 0.5 * rimfrost) + facet * 0.6)
        col = col * (1 - white[..., None]) + np.array(ICE_HI, F32) * white[..., None]
        a = cov * (0.22 + 0.45 * rimfrost + 0.35 * facet + 0.25 * frost * (0.3 + rimfrost))
        settle = smoothstep(0.55, 1.0, u)
        sweep = -0.9 + 1.5 * settle
        gloss = np.exp(-((gloss_d - sweep) / 0.07) ** 2) * cov * settle * (1 - smoothstep(0.85, 1.0, u) * 0.4)
        col = col + gloss[..., None] * 0.6
        a = a + gloss * 0.3
        paint.over(clamp01(col), clamp01(a))
        paint.over(np.array(ICE_HI, F32), clamp01(frontline * 0.8 * (1 - settle)))
        for a_, ln, w, d, lean in spikes:
            g = ease_out_back(min(1, max(0, (i - 1 - d * 8) / 4)), 1.5)
            if g <= 0.02:
                continue
            bx, by = math.cos(a_) * rx * 0.94, math.sin(a_) * ry * 0.94 + cy0
            out_ang = math.atan2(math.sin(a_) / ry, math.cos(a_) / rx) + lean
            draw_crystal(G, paint, crystal_poly(ln * g, w), out_ang, bx, by, 0.95)
        yield paint.frame()


def fx_fire_loop(spec, G, n):
    """fire_loop: seamless flames licking up from the bottom of the frame --
    tongues of noise scrolling upward, hottest at the roots. The noise is
    periodic in height and in time, so frame n runs back into frame 1."""
    noise = Perlin(spec["seed"])
    base_y = -0.78
    sc = 2.6
    Py = 5                        # lattice cells the flames scroll per loop
    Pz = 2
    hgt = clamp01((G.Y - base_y) / 1.5)
    width = 0.6 * (1 - hgt) ** 0.45 + 0.05
    shape = np.exp(-(G.X / width) ** 2 * 1.4) * smoothstep(-0.03, 0.08, hgt)
    for i in range(n):
        u = i / n
        L = Light(G, True)
        yy = G.Y * sc - u * Py
        z = u * Pz
        wx = noise.fbm(G.X * 1.8, yy * 0.8 + 30, z, 3, period=(0, Py, Pz))
        n1 = noise.fbm(G.X * sc * 1.2 + wx * 0.5, yy, z, 5, period=(0, Py, Pz))
        n2 = noise.fbm(G.X * sc * 2.4 + 7, yy * 2.0, z * 2 + 3, 3, period=(0, Py * 2, Pz * 2))
        tongues = 0.5 + 0.5 * n1 + 0.18 * n2
        T = shape * (1.05 - 0.2 * hgt) - (1 - tongues) * (0.3 + 0.85 * hgt) - 0.12 * hgt
        T = clamp01(T * 1.45)
        col = fire_col(T * 0.86)
        inten = smoothstep(0.03, 0.45, T) * (0.8 + 0.5 * T)
        L.v += col * inten[..., None]
        bed = np.exp(-((G.Y - base_y) / 0.07) ** 2) * np.exp(-(G.X / 0.55) ** 2) * 0.35
        L.v += bed[..., None] * np.array([1.0, 0.42, 0.06], F32)
        yield L.frame(knee=0.8)


def fx_glow_loop(spec, G, n):
    """glow_loop: a breathing ring of light with wisps flowing outward through
    it -- seamless (periodic in time)."""
    noise = Perlin(spec["seed"])
    ct, st = np.cos(G.TH), np.sin(G.TH)
    for i in range(n):
        u = i / n
        L = Light(G, False)
        pulse = 0.82 + 0.18 * math.cos(2 * math.pi * u)
        ring = np.exp(-((G.R - 0.6) / (0.08 + 0.02 * pulse)) ** 2) * 0.55 * pulse
        inner = np.exp(-(G.R / 0.62) ** 4) * 0.18 * pulse
        w = noise.fbm(ct * 1.4, st * 1.4, G.R * 3.0 - u * 4.0, 4, period=(0, 0, 4)) * 0.5 + 0.5
        wisps = smoothstep(0.45, 0.85, w) * np.exp(-((G.R - 0.68) / 0.2) ** 2) * 1.0
        L.v += ring + inner + wisps * (0.9 + 0.1 * pulse)
        yield L.frame()


def fx_sparkle(spec, G, n):
    """sparkle_trail: one twinkle -- a four-point flare that pops, turns, dims,
    flickers once more and goes; spawn it along a projectile's path."""
    for i in range(n):
        u = i / (n - 1)
        L = Light(G, False)
        main = env(u, 0.0, 0.12, 0.2, 0.65) + 0.45 * env(u, 0.5, 0.6, 0.62, 0.92)
        size = 0.55 + 0.35 * ease_out_back(min(1, u / 0.2)) - 0.25 * u
        stamp_star(G, L.v, 0, 0, size, 1.3 * main, rot=0.25 * u)
        stamp_star(G, L.v, 0, 0, size * 0.55, 0.8 * main, rot=math.pi / 4 + 0.25 * u)
        sat = env(u, 0.2, 0.35, 0.4, 0.75)
        stamp_star(G, L.v, 0.38, 0.3, 0.22, 0.9 * sat, rot=0.4)
        sat2 = env(u, 0.35, 0.5, 0.55, 0.9)
        stamp_star(G, L.v, -0.32, -0.36, 0.18, 0.8 * sat2, rot=0.1)
        yield L.frame()


def fx_embers(spec, G, n):
    """ember_rise: a seamless loop of embers drifting up, swaying, cooling
    and winking out -- for a burning minion, or rising off a fire death."""
    rng = np.random.default_rng(spec["seed"])
    embers = [dict(ph=rng.uniform(0, 1), x=rng.uniform(-0.65, 0.65), y0=rng.uniform(-0.85, -0.55),
                   sway=rng.uniform(0.03, 0.1), sf=int(rng.integers(1, 3)), sp=rng.uniform(0, 1),
                   h=rng.uniform(0.9, 1.45), sz=rng.uniform(0.008, 0.017), fl=int(rng.integers(2, 6)),
                   fp=rng.uniform(0, 1), T0=rng.uniform(0.6, 0.9))
              for _ in range(28)]
    for i in range(n):
        u = i / n
        L = Light(G, True)
        for e in embers:
            a = (u + e["ph"]) % 1.0

            def pos(a_, e=e):
                y = e["y0"] + e["h"] * (a_ + 0.2 * a_ * a_) / 1.2
                x = e["x"] * (1 - 0.25 * a_) + e["sway"] * math.sin(2 * math.pi * (e["sf"] * a_ + e["sp"]))
                return x, y

            x, y = pos(a)
            xb, yb = pos(max(0.0, a - 0.035))
            fade = smoothstep(0, 0.15, a) * (1 - smoothstep(0.5, 1.0, a))
            flick = 0.7 + 0.3 * math.sin(2 * math.pi * (e["fl"] * u + e["fp"]))
            col = fire_rgb(e["T0"] - 0.45 * a)
            b = fade * flick
            stamp_capsule(G, L.v, xb, yb, x, y, e["sz"] * (1 - 0.4 * a), 1.2 * b, col,
                          glow=0.45 * b, glow_w=e["sz"] * 2.5)
        yield L.frame()


CARD_BURN_SEED = 54054


def fx_card_dissolve(spec, G, n):
    """card_dissolve: the card's coverage burning away from the bottom edge up
    (a jagged, noisy front). card_dissolve_edge: the matching burning rim --
    char, a white-hot line, flames licking up, embers -- to draw over the card."""
    P = spec["params"]
    # the mask and the edge sheet must burn along the SAME front: one seed
    noise = Perlin(CARD_BURN_SEED)
    rng = np.random.default_rng(CARD_BURN_SEED)
    aspect = 0.70                                  # the card's w/h
    # card space: u 0..1 across, v 0..1 down; noise in isotropic card units

    def burn_field(Gr):
        U = (Gr.X + 1) / 2
        V = (Gr.ymax - Gr.Y) / (2 * Gr.ymax)
        cu, cv = U * aspect, V
        nb = noise.fbm(cu * 4.0, cv * 4.0, 0.3, 5) * 0.2 + noise.fbm(cu * 13, cv * 13, 1.7, 3) * 0.05
        return (1 - V) + nb, cu, cv                # low B burns first

    B, cu, cv = burn_field(G)
    Bref, _, _ = burn_field(Grid(128, 256))        # the same range at either resolution
    b0, b1 = float(Bref.min()) - 0.02, float(Bref.max()) + 0.03

    def progf(u):
        return b0 + (b1 - b0) * (0.3 * u + 0.7 * ease_in_out(u))

    edge_mode = P.get("edge", False)
    embers = []
    for _ in range(26):
        embers.append(dict(t0=rng.uniform(0.05, 0.85), x=rng.uniform(0.05, 0.95), life=rng.uniform(0.12, 0.25),
                           vy=rng.uniform(0.25, 0.5), drift=rng.uniform(-0.08, 0.08), sz=rng.uniform(0.012, 0.02)))
    for i in range(n):
        u = i / (n - 1)
        prog = progf(u)
        d = B - prog                               # > 0: not yet burned
        if not edge_mode:
            a = smoothstep(0.0, 0.012, d)
            yield None, a
            continue
        paint = Paint(G)
        if 0 < i < n - 1 or True:
            # glow spilling over the burned side
            glow = np.exp(-np.maximum(-d, 0) / 0.03) * (d < 0) * 0.65
            paint.over(np.array([1.0, 0.45, 0.08], F32), glow * smoothstep(-0.2, 0.0, prog) * (1 - smoothstep(0.95, 1.0, u)))
            # char: dark band just above the front, on the card
            char = smoothstep(0.075, 0.0, d) * (d > 0)
            paint.over(np.array([0.12, 0.05, 0.02], F32), char * 0.85)
            # flames licking up from the front
            fl = noise.fbm(cu * 7, cv * 3 + u * 3.0, u * 2.0, 4) * 0.5 + 0.5
            T = clamp01(1 - d / 0.09 - (1 - fl) * 0.9) * (d > -0.004)
            fa = smoothstep(0.05, 0.45, T)
            paint.over(fire_col(T * 0.9 + 0.1), fa)
            # the white-hot line
            line = np.exp(-(d / 0.006) ** 2)
            paint.over(np.array([1.0, 0.92, 0.6], F32), clamp01(line * 1.1))
            # embers floating up from the front
            for e in embers:
                k = (u - e["t0"]) / e["life"]
                if k < 0 or k > 1:
                    continue
                ex = e["x"] + e["drift"] * k
                ey = None
                # start where the front was at t0
                v0 = 1 - progf(e["t0"])
                v = v0 - e["vy"] * k * 0.5
                x = ex * 2 - 1
                y = G.ymax - v * 2 * G.ymax
                if not (-0.9 < x < 0.9 and -G.ymax + 0.1 < y < G.ymax - 0.1):
                    continue
                sp = Light(G, True)
                stamp_glow(G, sp.v, x, y, e["sz"], 2.0 * (1 - k), fire_rgb(0.9 - 0.5 * k))
                srgb, sa = sp.frame()
                paint.over(srgb, sa)
        yield paint.frame()


def glyph_question(G):
    """The Secret's question mark as a thick stroked path (original drawing)."""
    v = G.zeros()
    pts = []
    cx, cy, r = 0.0, 0.26, 0.25
    for j in range(26):
        a = math.radians(165 - j * (215 / 25))       # from upper left, over the top, round to lower right
        pts.append((cx + math.cos(a) * r, cy + math.sin(a) * r * 1.02))
    # down into the stem
    x0, y0 = pts[-1]
    for j in range(1, 9):
        s = j / 8
        pts.append((x0 + (0.0 - x0) * s - 0.03 * math.sin(math.pi * s), y0 + (-0.14 - y0) * s))
    pts.append((0.0, -0.22))
    sd = np.full(G.X.shape, 9.0, F32)
    for j in range(len(pts) - 1):
        r_ = 0.065 + 0.012 * math.sin(math.pi * j / (len(pts) - 1))
        d = sd_segment(G.X, G.Y, *pts[j], *pts[j + 1]) - r_
        np.minimum(sd, d, out=sd)
    dot = np.hypot(G.X, G.Y + 0.47) - 0.078
    np.minimum(sd, dot, out=sd)
    return sd


def fx_secret(spec, G, n):
    """secret_burst: the '?' sigil in its rune ring glows up, flashes, and
    shatters -- pieces spinning outward as the ring bursts."""
    rng = np.random.default_rng(spec["seed"])
    fps = spec["fps"]
    sd = glyph_question(G)
    body = coverage(sd, G.px)
    glyph = body * (0.75 + 0.25 * np.exp(-np.abs(sd) / 0.02)) + np.exp(-np.maximum(sd, 0) / 0.03) * (sd > 0) * 0.35
    # pieces: Voronoi cells over the glyph
    ys, xs = np.nonzero(body > 0.5)
    pick = rng.choice(len(xs), 16, replace=False)
    seeds = np.stack([G.X[ys[pick], xs[pick]], G.Y[ys[pick], xs[pick]]], axis=1)
    d1 = np.full(G.X.shape, 9, F32)
    d2 = np.full(G.X.shape, 9, F32)
    cid = np.zeros(G.X.shape, np.int32)
    for j, (sx, sy) in enumerate(seeds):
        d = np.hypot(G.X - sx, G.Y - sy)
        closer = d < d1
        d2 = np.where(closer, d1, np.minimum(d2, d))
        cid = np.where(closer, j, cid)
        d1 = np.where(closer, d, d1)
    cracks = np.exp(-((d2 - d1) / 0.008) ** 2) * body
    pieces = []
    for j, (sx, sy) in enumerate(seeds):
        a = math.atan2(sy - 0.0, sx) + rng.uniform(-0.4, 0.4)
        pieces.append(dict(c=(float(sx), float(sy)), a=a, sp=rng.uniform(0.6, 1.2), spin=rng.uniform(-8, 8)))
    glints = burst_particles(rng, 12, 5 / fps, speed=(0.6, 1.4), life=(0.25, 0.5), g=0.3, k=2,
                             r0=(0.05, 0.35), size=(0.05, 0.08), t_jit=0.05)
    brk = 5
    for i in range(n):
        t = i / fps
        L = Light(G, False)
        ring_r = 0.68 + (0.2 * ease_out_cubic((i - brk) / 6) if i >= brk else 0)
        ring_l = env(i, -1, 2, brk, brk + 6)
        rot = 0.25 * i
        ring = np.exp(-((G.R - ring_r) / 0.014) ** 2) + np.exp(-((G.R - ring_r * 0.9) / 0.008) ** 2) * 0.5
        runes = (np.cos((G.TH - rot) * 9) > 0.55) * np.exp(-((G.R - ring_r * 0.95) / 0.02) ** 2) * 0.55
        L.v += (ring + runes) * ring_l
        if i < brk:
            pulse = 0.55 + 0.45 * ease_out_cubic((i + 1) / brk)
            L.v += glyph * pulse * 1.1
            L.v += cracks * (0.9 if i == brk - 1 else 0.0)
            stamp_glow(G, L.v, 0, 0, 0.5, 0.35 * pulse)
        else:
            k = i - brk
            kt = k / fps
            life = 1 - smoothstep(0.2, 1.0, k / (n - 1 - brk))
            if k <= 2:
                stamp_glow(G, L.v, 0, 0, 0.3 + 0.1 * k, [2.0, 1.0, 0.4][k])
            for j, pc in enumerate(pieces):
                off = pc["sp"] * (1 - math.exp(-2.8 * kt)) / 2.8 * 2.4
                ang = pc["spin"] * kt
                cx, cy = pc["c"]
                dx, dy = math.cos(pc["a"]) * off, math.sin(pc["a"]) * off - 0.4 * kt * kt
                # inverse map: source = R(-ang) (p - c - d) + c
                ca, sa = math.cos(-ang), math.sin(-ang)
                m = 0.35
                sl = G.region(cx + dx - m, cx + dx + m, cy + dy - m, cy + dy + m)
                if sl is None:
                    continue
                px_, py_ = G.X[sl] - cx - dx, G.Y[sl] - cy - dy
                sx = px_ * ca - py_ * sa + cx
                sy = px_ * sa + py_ * ca + cy
                col = np.clip(((sx + 1) / G.px).astype(np.int32), 0, G.w - 1)
                row = np.clip(((G.ymax - sy) / G.px).astype(np.int32), 0, G.h - 1)
                mask = cid[row, col] == j
                val = (glyph[row, col] * 1.1 + cracks[row, col] * 0.8 * max(0, 1 - k / 3)) * mask
                L.v[sl] += val * life
        for gp in glints:
            ag = gp.age(t)
            if 0 <= ag <= 1:
                x, y = gp.pos(t)
                stamp_star(G, L.v, x, y, gp.size, 1.1 * math.sin(math.pi * ag), rot=0.5)
        yield L.frame()

LIGHT_DIR = (-0.45, 0.62, 0.64)     # upper left, toward the viewer


def render_puffs(G, puffs, N, rough=0.25, soft=0.3, bump=0.0, sharp=10.0, wrap=0.45):
    """A cloud packed from spheres (the round billows of stylised smoke).

    puffs: [(x, y, r, depth, heat, alpha)]. Each is a sphere seen from the
    front. Normals and heat are blended across overlapping puffs with weights
    that favour the nearer surface (exp(sharp * z / r_mean)) -- a soft
    z-buffer: every billow keeps its round shading, but overlaps melt into
    each other instead of cutting hard seams. N (full grid, ~-1..1) roughens
    the outlines; `bump` tilts the normals by its gradient; `wrap` is wrap
    lighting (soft terminator, no black undersides).
    Returns cov (union coverage), nz (facing the viewer, 0 at the rim),
    diff (diffuse light from upper left), heat (blended)."""
    sh = G.X.shape
    W, SX, SY, SZ, SH = (np.zeros(sh, F32) for _ in range(5))
    T = np.ones(sh, F32)                  # transmittance, for the union coverage
    rm = np.mean([p[2] for p in puffs if p[2] > 0] or [1.0])
    for (x, y, r, depth, heat, alpha) in puffs:
        if r <= G.px or alpha <= 0.002:
            continue
        m = r * 1.4
        sl = G.region(x - m, x + m, y - m, y + m)
        if sl is None:
            continue
        dx = (G.X[sl] - x) / r
        dy = (G.Y[sl] - y) / r
        q = 1 - dx * dx - dy * dy + rough * N[sl]
        inside = q > 0
        nz = np.sqrt(np.maximum(q, 0))
        c = smoothstep(0, soft, q) * alpha
        w = c * np.exp(np.minimum(sharp * (nz * r + depth) / rm, 30.0)) * inside
        W[sl] += w
        SX[sl] += w * dx
        SY[sl] += w * dy
        SZ[sl] += w * nz
        SH[sl] += w * heat
        T[sl] *= 1 - c
    Wd = np.maximum(W, 1e-12)
    NX, NY, NZ, HEAT = SX / Wd, SY / Wd, SZ / Wd, SH / Wd
    if bump:
        gy, gx = np.gradient(N)
        NX = NX - bump * gx / G.px * 0.02
        NY = NY + bump * gy / G.px * 0.02
    nrm = np.sqrt(NX * NX + NY * NY + NZ * NZ) + 1e-6
    lx, ly, lz = LIGHT_DIR
    ln = math.sqrt(lx * lx + ly * ly + lz * lz)
    dot = (NX * lx + NY * ly + NZ * lz) / (nrm * ln)
    diff = clamp01((dot + wrap) / (1 + wrap))
    return 1 - T, NZ / nrm, diff, HEAT

def make_puffs(rng, count, Rm, wisps=0):
    """Puffs for a billowing mass: big ones inside, smaller toward the rim,
    and a few small wisps outside it."""
    out = []
    for j in range(count + wisps):
        if j < count:
            d = math.sqrt(rng.uniform(0, 1)) * 0.85 if j else 0.15
            r = rng.uniform(0.26, 0.44) * (1.2 - 0.45 * d)
        else:
            d = rng.uniform(0.85, 1.1)
            r = rng.uniform(0.12, 0.2)
        out.append(dict(a=rng.uniform(0, 2 * math.pi), d=d, r=r, depth=rng.uniform(0, 0.3) * Rm + (0.08 * Rm if d > 0.4 else 0),
                        h0=rng.uniform(0.85, 1.1) * (1.05 - 0.35 * d), cool=rng.uniform(0.75, 1.25),
                        drift=rng.uniform(-0.06, 0.06)))
    return out






# ====================================================================== the sheets
#
# frame: (w, h) final pixels; grid (cols, rows); mode add|blend|mask;
# tint: default vertex colour for a tintable sheet, None = pre-coloured;
# anchor: "center" (centred on the target) or "ground" (bottom-centre of the
# frame sits on the target's base); size: suggested width in minion widths;
# preview: the tints the GIF shows.

SCHOOL = {"fire": (1.0, 0.55, 0.15), "frost": (0.55, 0.85, 1.0), "arcane": (0.8, 0.45, 1.0),
          "holy": (1.0, 0.9, 0.5), "shadow": (0.6, 0.25, 0.9), "nature": (0.45, 0.95, 0.35),
          "lightning": (0.75, 0.85, 1.0), "orb": (1.0, 0.95, 0.8)}

SPECS = {
    "explosion": dict(fn=fx_fireburst, frame=(256, 256), grid=(8, 4), frames=30, fps=24, mode="blend",
                      tint=None, anchor="center", size=2.4,
                      params=dict(R=0.4, rise=0.3, heat=6.5, grow=5.0, sparks=26, puffs=30, wisps=8, dis=0.45)),
    "impact_fire": dict(fn=fx_fireburst, frame=(128, 128), grid=(4, 4), frames=16, fps=24, mode="blend",
                        tint=None, anchor="center", size=1.3,
                        params=dict(R=0.4, rise=0.16, heat=4.2, grow=3.5, sparks=14, puffs=18, wisps=0, dis=0.3)),
    "impact_generic": dict(fn=fx_impact, frame=(128, 128), grid=(4, 4), frames=14, fps=30, mode="add",
                           tint=SCHOOL["orb"], anchor="center", size=1.3,
                           params=dict(shards=12, reach=0.85, scale=1.0, shard_frames=5, sparks=12,
                                       rings=[(0, 6, 0.12, 0.8, 0.012, 0.03, 0.9)]),
                           preview=["orb", "fire", "frost", "shadow"]),
    "impact_heavy": dict(fn=fx_impact, frame=(128, 128), grid=(4, 4), frames=16, fps=24, mode="add",
                         tint=SCHOOL["orb"], anchor="center", size=1.8,
                         params=dict(heavy=True, shards=16, reach=0.9, scale=1.25, shard_frames=6, sparks=20,
                                     debris=12, rings=[(0, 6, 0.15, 0.88, 0.012, 0.03, 1.0),
                                                       (2, 10, 0.1, 0.7, 0.03, 0.07, 0.45)]),
                         preview=["orb", "fire", "holy", "arcane"]),
    "frost_shatter": dict(fn=fx_frost, frame=(128, 128), grid=(8, 4), frames=24, fps=24, mode="blend",
                          tint=None, anchor="center", size=1.6),
    "freeze_form": dict(fn=fx_freeze, frame=(128, 128), grid=(4, 4), frames=16, fps=20, mode="blend",
                        tint=None, anchor="center", size=1.0, hold=True),
    "holy_burst": dict(fn=fx_holy, frame=(256, 256), grid=(4, 4), frames=16, fps=20, mode="add",
                       tint=SCHOOL["holy"], anchor="center", size=2.6, preview=["holy", "nature", "arcane"]),
    "heal_rise": dict(fn=fx_heal, frame=(128, 128), grid=(4, 4), frames=16, fps=18, mode="add",
                      tint=SCHOOL["holy"], anchor="ground", size=1.3, preview=["holy", "nature", "frost"]),
    "shadow_burst": dict(fn=fx_shadow, frame=(128, 128), grid=(8, 4), frames=24, fps=24, mode="blend",
                         tint=None, anchor="center", size=1.7),
    "arcane_burst": dict(fn=fx_arcane, frame=(128, 128), grid=(4, 4), frames=16, fps=24, mode="add",
                         tint=SCHOOL["arcane"], anchor="center", size=1.6, preview=["arcane", "holy", "frost"]),
    "lightning_strike": dict(fn=fx_lightning, frame=(128, 256), grid=(8, 2), frames=16, fps=24, mode="add",
                             tint=SCHOOL["lightning"], anchor="ground", size=1.2,
                             preview=["lightning", "arcane", "holy"]),
    "nature_bloom": dict(fn=fx_nature, frame=(128, 128), grid=(4, 4), frames=16, fps=18, mode="add",
                         tint=SCHOOL["nature"], anchor="center", size=1.6, preview=["nature", "holy"]),
    "poison_puff": dict(fn=fx_puff, frame=(128, 128), grid=(4, 4), frames=16, fps=20, mode="blend",
                        tint=(0.55, 1.0, 0.35), anchor="center", size=1.3,
                        params=dict(R=0.42, rise=0.12, dark=0.35, light=0.95, alpha=0.8, bubbles=7, puffs=22),
                        preview_tints=[(0.55, 1.0, 0.35), (0.7, 0.4, 0.9)]),
    "smoke_puff": dict(fn=fx_puff, frame=(128, 128), grid=(8, 4), frames=24, fps=24, mode="blend",
                       tint=(0.82, 0.8, 0.78), anchor="center", size=1.5,
                       params=dict(R=0.5, rise=0.22, dark=0.38, light=0.92, puffs=30, alpha=0.85, motes=8),
                       preview_tints=[(0.82, 0.8, 0.78), (0.6, 0.4, 0.75), (1.0, 0.8, 0.55)]),
    "dust_ring": dict(fn=fx_dust, frame=(128, 128), grid=(4, 4), frames=16, fps=24, mode="blend",
                      tint=(0.86, 0.76, 0.6), anchor="center", size=1.9,
                      preview_tints=[(0.86, 0.76, 0.6), (0.7, 0.7, 0.72)]),
    "slash": dict(fn=fx_slash, frame=(128, 128), grid=(4, 4), frames=14, fps=30, mode="add",
                  tint=SCHOOL["orb"], anchor="center", size=1.5, params=dict(),
                  preview=["orb", "fire", "shadow", "nature"]),
    "slash_cross": dict(fn=fx_slash, frame=(128, 128), grid=(4, 4), frames=16, fps=30, mode="add",
                        tint=SCHOOL["orb"], anchor="center", size=1.5, params=dict(cross=True, delay=2),
                        preview=["orb", "shadow"]),
    "shield_break": dict(fn=fx_shield, frame=(128, 128), grid=(4, 4), frames=16, fps=24, mode="add",
                         tint=SCHOOL["holy"], anchor="center", size=1.3, params=dict(),
                         preview=["holy", "orb", "frost"]),
    "shield_form": dict(fn=fx_shield, frame=(128, 128), grid=(4, 4), frames=16, fps=24, mode="add",
                        tint=SCHOOL["holy"], anchor="center", size=1.3, hold=True, params=dict(form=True),
                        preview=["holy", "orb"]),
    "fire_loop": dict(fn=fx_fire_loop, frame=(128, 128), grid=(8, 4), frames=24, fps=24, mode="add",
                      tint=None, anchor="ground", size=1.2, loop=True),
    "glow_loop": dict(fn=fx_glow_loop, frame=(128, 128), grid=(4, 4), frames=16, fps=16, mode="add",
                      tint=SCHOOL["arcane"], anchor="center", size=1.4, loop=True,
                      preview=["arcane", "holy", "nature", "fire"]),
    "sparkle_trail": dict(fn=fx_sparkle, frame=(64, 64), grid=(8, 2), frames=16, fps=30, mode="add",
                          tint=SCHOOL["arcane"], anchor="center", size=0.35,
                          preview=["arcane", "holy", "frost"]),
    "ember_rise": dict(fn=fx_embers, frame=(128, 128), grid=(4, 4), frames=16, fps=16, mode="add",
                       tint=None, anchor="ground", size=1.2, loop=True),
    "card_dissolve": dict(fn=fx_card_dissolve, frame=(64, 128), grid=(8, 2), frames=16, fps=16, mode="mask",
                          tint=None, anchor="center", size=1.0, params=dict()),
    "card_dissolve_edge": dict(fn=fx_card_dissolve, frame=(128, 256), grid=(8, 2), frames=16, fps=16,
                               mode="blend", tint=None, anchor="center", size=1.0, params=dict(edge=True)),
    "secret_burst": dict(fn=fx_secret, frame=(128, 128), grid=(4, 4), frames=16, fps=24, mode="add",
                         tint=SCHOOL["arcane"], anchor="center", size=1.2,
                         preview=["arcane", "nature", "holy"]),
}


# ====================================================================== output


def is_pow2(v):
    return v > 0 and (v & (v - 1)) == 0


def finish_frame(spec, rgb, a, fw, fh, rng):
    """Supersampled (rgb, a) -> final straight RGBA uint8 for one cell."""
    h, w = a.shape
    if rgb is None:
        rgb = np.ones((h, w, 3), F32)
    pre = [rgb[..., c] * a for c in range(3)] + [a]
    out = []
    for ch in pre:
        im = Image.fromarray(np.ascontiguousarray(ch, dtype=F32), "F").resize((fw, fh), Image.Resampling.LANCZOS)
        out.append(np.asarray(im, F32))
    alpha = clamp01(out[3])
    prem = np.stack([np.clip(out[c], 0, None) for c in range(3)], axis=-1)
    if spec["mode"] != "mask":
        # keep the cell border clear: 2 px of nothing, then a 6 px fade
        ys = np.minimum(np.arange(fh), np.arange(fh)[::-1])
        xs = np.minimum(np.arange(fw), np.arange(fw)[::-1])
        by = clamp01((ys - 1.5) / 6.0)
        bx = clamp01((xs - 1.5) / 6.0)
        border = np.minimum(by[:, None], bx[None, :]).astype(F32)
        border = border * border * (3 - 2 * border)
        alpha = alpha * border
        prem = prem * border[..., None]
    col = prem / np.maximum(alpha, 1e-6)[..., None]
    col = clamp01(col)
    # colour bleed into transparent pixels (no dark halos under bilinear)
    empty = alpha < 0.5 / 255
    if empty.any() and (~empty).any():
        fill = col.copy()
        todo = empty.copy()
        for sigma in (1.0, 2.0, 4.0, 8.0, 16.0, 32.0):
            wsum = blur(alpha, sigma)
            csum = blur(col * alpha[..., None], sigma)
            ok = todo & (wsum > 1e-4)
            fill[ok] = csum[ok] / wsum[ok][..., None]
            todo &= ~ok
            if not todo.any():
                break
        if todo.any():
            fill[todo] = (col * alpha[..., None]).sum((0, 1)) / max(alpha.sum(), 1e-6)
        col = np.where(empty[..., None], clamp01(fill), col)
    elif empty.all():
        col[:] = 1.0
    dith = (rng.random((fh, fw), dtype=np.float32) + rng.random((fh, fw), dtype=np.float32) - 1.0) * 0.5
    a8 = np.clip(np.round(alpha * 255 + dith * (alpha > 0)), 0, 255).astype(np.uint8)
    c8 = np.clip(np.round(col * 255 + dith[..., None]), 0, 255).astype(np.uint8)
    return np.dstack([c8, a8])


def build(name):
    spec = dict(SPECS[name])
    spec["name"] = name
    spec["seed"] = zlib.crc32(name.encode()) & 0x7FFFFFFF
    spec.setdefault("params", {})
    fw, fh = spec["frame"]
    cols, rows = spec["grid"]
    n = spec["frames"]
    assert n <= cols * rows, name
    W, H = cols * fw, rows * fh
    assert is_pow2(W) and is_pow2(H), (name, W, H)
    G = Grid(fw * SS, fh * SS)
    sheet = np.zeros((H, W, 4), np.uint8)
    sheet[..., :3] = 255
    rng = np.random.default_rng(spec["seed"] + 7)
    one_shot = not spec.get("loop") and not spec.get("hold") and spec["mode"] != "mask"
    for i, (rgb, a) in enumerate(spec["fn"](spec, G, n)):
        if one_shot and i >= n - 2:
            # whatever an effect left lingering, it never pops off at the end
            a = a * (0.25 if i == n - 1 else 0.6)
        cell = finish_frame(spec, rgb, a, fw, fh, rng)
        c, r = i % cols, i // cols
        sheet[r * fh:(r + 1) * fh, c * fw:(c + 1) * fw] = cell
    path = ART / f"fx-sheet-{name}.tga"
    Image.fromarray(sheet, "RGBA").save(path)
    return name, sheet


# ====================================================================== previews


def board_bg(w, h, light, seed=3):
    rng = np.random.default_rng(seed)
    yy, xx = np.mgrid[0:h, 0:w].astype(F32)
    if light:
        base = np.array([196, 176, 138], F32)
    else:
        base = np.array([46, 37, 30], F32)
    grain = (np.sin(yy * 0.21 + np.sin(xx * 0.03) * 3) * 0.5 + 0.5) * 8 - 4
    noise = rng.normal(0, 2.0, (h, w)).astype(F32)
    img = base[None, None, :] + (grain + noise)[..., None]
    return np.clip(img, 0, 255) / 255.0


def composite(bg, cell, mode, tint):
    rgb = cell[..., :3].astype(F32) / 255
    a = cell[..., 3:4].astype(F32) / 255
    t = np.asarray(tint if tint else (1, 1, 1), F32)
    if mode == "add":
        return np.clip(bg + rgb * t * a, 0, 1)
    if mode == "mask":
        # show the mask as the card it would cut: a mid-grey card
        return bg * (1 - a) + np.array([0.55, 0.6, 0.7], F32) * a
    return bg * (1 - a) + rgb * t * a


def preview_tints(spec):
    if spec.get("preview_tints"):
        return spec["preview_tints"]
    if spec.get("preview"):
        return [SCHOOL[s] for s in spec["preview"]]
    return [spec.get("tint")]


def write_preview(name, sheet):
    spec = SPECS[name]
    fw, fh = spec["frame"]
    cols, rows = spec["grid"]
    n = spec["frames"]
    mode = spec["mode"]
    tint = spec.get("tint")
    cells = [sheet[(i // cols) * fh:(i // cols + 1) * fh, (i % cols) * fw:(i % cols + 1) * fw] for i in range(n)]
    font = ImageFont.load_default()
    pc = min(cols, 8)
    prow = (n + pc - 1) // pc
    disp = 1.0 if fw <= 192 else 0.75
    dw, dh = int(fw * disp), int(fh * disp)
    gap = 4
    title_h = 22
    Wp = pc * (dw + gap) + gap
    Hp = title_h + 2 * (prow * (dh + gap) + gap + 14)
    img = Image.new("RGB", (Wp, Hp), (18, 18, 20))
    d = ImageDraw.Draw(img)
    kind = "tintable" if tint else "pre-coloured"
    d.text((6, 5), f"{name}  {fw}x{fh}  {n} frames @ {spec['fps']} fps  {mode}  {kind}"
                   f"{'  loop' if spec.get('loop') else ''}{'  hold' if spec.get('hold') else ''}",
           fill=(230, 230, 230), font=font)
    y = title_h
    for light in (False, True):
        d.text((6, y), "light board" if light else "dark board", fill=(170, 170, 170), font=font)
        y += 14
        bg = board_bg(fw, fh, light)
        for i, cell in enumerate(cells):
            out = composite(bg, cell, mode, tint)
            im = Image.fromarray((out * 255 + 0.5).astype(np.uint8), "RGB")
            if disp != 1.0:
                im = im.resize((dw, dh), Image.Resampling.LANCZOS)
            x0 = gap + (i % pc) * (dw + gap)
            y0 = y + gap + (i // pc) * (dh + gap)
            img.paste(im, (x0, y0))
            d.text((x0 + 3, y0 + 2), str(i + 1), fill=(255, 255, 255) if not light else (20, 20, 20), font=font)
        y += prow * (dh + gap) + gap
    img.save(PREVIEW / f"{name}.png")
    # GIF: dark board at each preview tint, then the first tint on the light board
    tints = preview_tints(spec)
    panels = [(False, tt) for tt in tints] + [(True, tints[0])]
    gw = len(panels) * fw
    frames = []
    seq = list(range(n))
    if not spec.get("loop"):
        seq += [n - 1 if spec.get("hold") else -1] * max(4, spec["fps"] // 3)
    for i in seq:
        canvas = np.zeros((fh, gw, 3), F32)
        for p, (light, tt) in enumerate(panels):
            bg = board_bg(fw, fh, light)
            cell = cells[i] if i >= 0 else np.zeros_like(cells[0])
            canvas[:, p * fw:(p + 1) * fw] = composite(bg, cell, mode, tt)
        frames.append(Image.fromarray((canvas * 255 + 0.5).astype(np.uint8), "RGB"))
    frames[0].save(PREVIEW / f"{name}.gif", save_all=True, append_images=frames[1:],
                   duration=int(1000 / spec["fps"]), loop=0, disposal=1)


def checks(name, sheet):
    """Warn about things that look wrong: content at a cell border, frame-to-
    frame pops, loops that do not close."""
    spec = SPECS[name]
    fw, fh = spec["frame"]
    cols, _ = spec["grid"]
    n = spec["frames"]
    cells = [sheet[(i // cols) * fh:(i // cols + 1) * fh, (i % cols) * fw:(i % cols + 1) * fw].astype(F32) / 255
             for i in range(n)]
    msgs = []
    if spec["mode"] != "mask":
        for i, c in enumerate(cells):
            a = c[..., 3]
            band = max(a[:2].max(), a[-2:].max(), a[:, :2].max(), a[:, -2:].max())
            if band > 0:
                msgs.append(f"frame {i + 1}: alpha {band:.3f} at the cell border")
    def vis(c):
        return c[..., 3] * (c[..., :3].mean(axis=2))
    diffs = [float(np.abs(vis(cells[i + 1]) - vis(cells[i])).mean()) for i in range(n - 1)]
    med = float(np.median(diffs)) if diffs else 0
    for i, dv in enumerate(diffs):
        if med > 0 and dv > med * 4.5 and i > 2:
            msgs.append(f"pop between frames {i + 1} and {i + 2}: {dv / med:.1f}x the median change")
    if spec.get("loop"):
        seam = float(np.abs(vis(cells[0]) - vis(cells[-1])).mean())
        msgs.append(f"loop seam {seam:.4f} vs median step {med:.4f} ({seam / max(med, 1e-9):.2f}x)")
    else:
        last = cells[-1][..., 3].max()
        if not spec.get("hold") and spec["mode"] != "mask" and last > 0.08:
            msgs.append(f"one-shot ends with alpha {last:.2f} still showing (pops off when it stops)")
    return msgs


# ====================================================================== registry


def lua_num(v):
    s = f"{v:.3f}".rstrip("0").rstrip(".")
    return s if s else "0"


def registry_block():
    lines = ["-- BEGIN GENERATED SHEETS (tools/build_fx_sheets.py -- do not edit by hand)",
             "Flipbook.SHEETS = {"]
    for name in sorted(SPECS):
        s = SPECS[name]
        fw, fh = s["frame"]
        cols, rows = s["grid"]
        tint = s.get("tint")
        parts = [f'file = "Interface\\\\AddOns\\\\ForeverHearthstone\\\\Art\\\\fx-sheet-{name}.tga"',
                 f"cols = {cols}", f"rows = {rows}", f"frames = {s['frames']}", f"fps = {s['fps']}",
                 f"loop = {'true' if s.get('loop') else 'false'}",
                 f"frameW = {fw}", f"frameH = {fh}",
                 f"tintable = {'true' if tint else 'false'}",
                 f"additive = {'true' if s['mode'] == 'add' else 'false'}",
                 f'anchor = "{s["anchor"]}"', f"suggestedSize = {lua_num(s['size'])}"]
        if s.get("hold"):
            parts.append("hold = true")
        if s["mode"] == "mask":
            parts.append("mask = true")
        if tint:
            parts.append("tint = { " + ", ".join(lua_num(c) for c in tint) + " }")
        lines.append(f"  {name} = {{ " + ", ".join(parts) + " },")
    lines.append("}")
    lines.append("-- END GENERATED SHEETS")
    return "\n".join(lines)


def write_registry():
    text = FLIPBOOK_LUA.read_text(encoding="utf-8")
    nl = "\r\n" if "\r\n" in text else "\n"
    text = text.replace("\r\n", "\n")
    pat = re.compile(r"-- BEGIN GENERATED SHEETS.*?-- END GENERATED SHEETS", re.S)
    if not pat.search(text):
        raise SystemExit("Flipbook.lua has no generated block markers")
    text = pat.sub(lambda m: registry_block(), text)
    FLIPBOOK_LUA.write_bytes(text.replace("\n", nl).encode("utf-8"))


def job(name, preview):
    name, sheet = build(name)
    msgs = checks(name, sheet)
    if preview:
        for attempt in range(5):
            try:
                write_preview(name, sheet)
                break
            except OSError:
                import time
                time.sleep(0.5)
    return name, msgs


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("names", nargs="*")
    ap.add_argument("--no-preview", action="store_true")
    ap.add_argument("--serial", action="store_true")
    args = ap.parse_args()
    names = [n for n in SPECS if not args.names or any(n == q or n.startswith(q) for q in args.names)]
    if not names:
        raise SystemExit("no such sheet")
    PREVIEW.mkdir(parents=True, exist_ok=True)
    if args.serial or len(names) == 1:
        results = [job(n, not args.no_preview) for n in names]
    else:
        with ProcessPoolExecutor(max_workers=min(len(names), 12)) as ex:
            results = list(ex.map(job, names, [not args.no_preview] * len(names)))
    write_registry()
    total = 0
    for name, msgs in results:
        size = (ART / f"fx-sheet-{name}.tga").stat().st_size
        total += size
        s = SPECS[name]
        print(f"{name:20s} {s['grid'][0]}x{s['grid'][1]} of {s['frame'][0]}x{s['frame'][1]}  "
              f"{s['frames']:2d} frames @ {s['fps']} fps  {size / 1e6:5.2f} MB")
        for m in msgs:
            print("    " + m)
    print(f"{len(results)} sheets, {total / 1e6:.1f} MB")


if __name__ == "__main__":
    main()
