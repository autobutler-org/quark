#!/usr/bin/env python3
"""Works out testdata/detail_vectors.json for the detail and effects
adjustments (#4538) from the formulas in docs/architecture/photo-edits.md.

It shares no code with the Go renderer: it reads the written definitions,
uses only the standard library, works in float64 throughout and takes the
bilateral filter's range weight from exp() itself rather than a table.

Each image is a test pattern both sides draw from the same integer formula.
For every probe pixel the detail step runs over a window of its halo around
it, which is all the pixel reads.

Run: python3 -I internal/photos/testdata/detail_vectors.py > internal/photos/testdata/detail_vectors.json
"""

# cspell:ignore bilateral fmix

import json
import math

LUMA = (0.2126, 0.7152, 0.0722)
SCALE = 4000.0


def mix(x, y, seed):
    """The pattern's and the grain's 32-bit hash of a point."""
    k = ((x * 0x8DA6B343) ^ (y * 0xD8163841) ^ seed) & 0xFFFFFFFF
    k ^= k >> 16
    k = (k * 0x85EBCA6B) & 0xFFFFFFFF
    k ^= k >> 13
    k = (k * 0xC2B2AE35) & 0xFFFFFFFF
    k ^= k >> 16
    return k


def pattern(w, h, x, y):
    """The test pattern: checks, ramps and hashed noise, 8 bits a channel."""
    n = mix(x, y, 0x1234567)
    r = 30 + 140 * ((x // 37 + y // 23) % 2) + (n & 31)
    g = 50 + (x * 120) // w + ((n >> 5) & 31)
    b = 70 + (y * 100) // h + ((n >> 10) & 15) + 40 * ((x // 53) % 2)
    return r, g, b


def luma(r, g, b):
    return LUMA[0] * r + LUMA[1] * g + LUMA[2] * b


def clamp01(v):
    return min(max(v, 0.0), 1.0)


def round_half_up(v):
    return int(math.floor(v + 0.5))


def to8(v):
    return round_half_up(clamp01(v) * 255)


def gauss(s):
    """Sampled Gaussian out to ceil(3s) from s = 0.5; three taps of the same
    variance below."""
    if s < 0.5:
        w = s * s / 2
        return [w, 1 - 2 * w, w]
    r = int(math.ceil(3 * s))
    k = [math.exp(-(i * i) / (2 * s * s)) for i in range(-r, r + 1)]
    t = sum(k)
    return [v / t for v in k]


def smoothstep(e0, e1, v):
    t = clamp01((v - e0) / (e1 - e0))
    return t * t * (3 - 2 * t)


class Image:
    def __init__(self, w, h):
        self.w, self.h = w, h

    def px(self, x, y):
        x = min(max(x, 0), self.w - 1)
        y = min(max(y, 0), self.h - 1)
        r, g, b = pattern(self.w, self.h, x, y)
        return r / 255, g / 255, b / 255


def detail(img, adj, x0, y0):
    """The color of pixel (x0, y0) after noise reduction and sharpening."""
    long = max(img.w, img.h)
    px = long / SCALE
    nl = adj.get("noiseLuminance", 0)
    nc = adj.get("noiseColor", 0)
    sa = adj.get("sharpenAmount", 0)
    if nl == 0 and nc == 0 and sa == 0:
        return img.px(x0, y0)
    kl = gauss(1.0 * px) if nl > 0 else []
    kc = gauss(3.0 * px) if nc > 0 else []
    ks = gauss((1.5 + 1.0 * adj.get("sharpenRadius", 0)) * px) if sa > 0 else []
    halo = max(len(kl), len(kc)) // 2 + len(ks) // 2
    xa, xb = max(x0 - halo, 0), min(x0 + halo, img.w - 1)
    ya, yb = max(y0 - halo, 0), min(y0 + halo, img.h - 1)
    w, h = xb - xa + 1, yb - ya + 1

    def at(plane, i, j):
        return plane[min(max(j, 0), h - 1)][min(max(i, 0), w - 1)]

    Y, Cr, Cb = [], [], []
    for j in range(h):
        ry, rr_, rb = [], [], []
        for i in range(w):
            r, g, b = img.px(xa + i, ya + j)
            l = luma(r, g, b)
            ry.append(l)
            rr_.append(r - l)
            rb.append(b - l)
        Y.append(ry)
        Cr.append(rr_)
        Cb.append(rb)

    if kl:
        sr = 0.1 * nl
        rad = len(kl) // 2

        def bil(src, across):
            out = []
            for j in range(h):
                row = []
                for i in range(w):
                    c = src[j][i]
                    sw = sv = 0.0
                    for t in range(-rad, rad + 1):
                        v = at(src, i + t, j) if across else at(src, i, j + t)
                        d = min(abs(v - c), 1.0)
                        wt = kl[t + rad] * math.exp(-d * d / (2 * sr * sr))
                        sw += wt
                        sv += wt * v
                    row.append(sv / sw)
                out.append(row)
            return out

        Y = bil(bil(Y, True), False)

    def blur(src, k):
        rad = len(k) // 2
        across = [[sum(k[t + rad] * at(src, i + t, j) for t in range(-rad, rad + 1)) for i in range(w)] for j in range(h)]
        return [[sum(k[t + rad] * at(across, i, j + t) for t in range(-rad, rad + 1)) for i in range(w)] for j in range(h)]

    if kc:
        Cr = [[c + nc * (bv - c) for c, bv in zip(rc, rb)] for rc, rb in zip(Cr, blur(Cr, kc))]
        Cb = [[c + nc * (bv - c) for c, bv in zip(rc, rb)] for rc, rb in zip(Cb, blur(Cb, kc))]

    R, G, B = [], [], []
    for j in range(h):
        rr, gg, bb = [], [], []
        for i in range(w):
            l = Y[j][i]
            r, b = l + Cr[j][i], l + Cb[j][i]
            g = (l - LUMA[0] * r - LUMA[2] * b) / LUMA[1]
            rr.append(clamp01(r))
            gg.append(clamp01(g))
            bb.append(clamp01(b))
        R.append(rr)
        G.append(gg)
        B.append(bb)

    i0, j0 = x0 - xa, y0 - ya
    r, g, b = R[j0][i0], G[j0][i0], B[j0][i0]
    if ks:
        L = [[luma(R[j][i], G[j][i], B[j][i]) for i in range(w)] for j in range(h)]
        d = L[j0][i0] - blur(L, ks)[j0][i0]
        tau = 0.1 * adj.get("sharpenThreshold", 0)
        if tau > 0 and abs(d) < tau:
            d *= abs(d) / tau
        add = 2.0 * sa * d
        r, g, b = clamp01(r + add), clamp01(g + add), clamp01(b + add)
    return r, g, b


class ClarityMask:
    """The photo's luminance averaged onto a grid 512 cells on its long side,
    blurred by three box blurs of radius 4 each way, read bilinearly."""

    def __init__(self, img):
        w, h = img.w, img.h
        long = max(w, h)
        cells = min(512, long)
        mw = max(1, round_half_up(w * cells / long))
        mh = max(1, round_half_up(h * cells / long))
        s = [[0.0] * mw for _ in range(mh)]
        n = [[0] * mw for _ in range(mh)]
        for y in range(h):
            cy = y * mh // h
            for x in range(w):
                s[cy][x * mw // w] += luma(*img.px(x, y))
                n[cy][x * mw // w] += 1
        v = [[s[j][i] / n[j][i] if n[j][i] else 0.0 for i in range(mw)] for j in range(mh)]
        for _ in range(3):
            v = [[sum(v[j][min(max(i + t, 0), mw - 1)] for t in range(-4, 5)) / 9 for i in range(mw)] for j in range(mh)]
            v = [[sum(v[min(max(j + t, 0), mh - 1)][i] for t in range(-4, 5)) / 9 for i in range(mw)] for j in range(mh)]
        self.v, self.mw, self.mh = v, mw, mh

    def at(self, x, y, w, h):
        u = (x + 0.5) * self.mw / w - 0.5
        q = (y + 0.5) * self.mh / h - 0.5
        u = min(max(u, 0), self.mw - 1)
        q = min(max(q, 0), self.mh - 1)
        x0, y0 = int(u), int(q)
        x1, y1 = min(x0 + 1, self.mw - 1), min(y0 + 1, self.mh - 1)
        fx, fy = u - x0, q - y0
        top = self.v[y0][x0] * (1 - fx) + self.v[y0][x1] * fx
        bot = self.v[y1][x0] * (1 - fx) + self.v[y1][x1] * fx
        return top * (1 - fy) + bot * fy


def tone_curve(adj):
    """The tone curve at 1025 luminances, never falling."""
    out, prev = [], 0.0
    for i in range(1025):
        l = i / 1024
        d = 1 - l
        v = (l + adj.get("blacks", 0) * 0.15 * d ** 3 + adj.get("shadows", 0) * 0.945 * l * d * d
             + adj.get("highlights", 0) * 0.945 * l * l * d + adj.get("whites", 0) * 0.15 * l ** 3)
        v = max(clamp01(v), prev)
        out.append(v)
        prev = v
    return out


def lookup(curve, l):
    pos = l * 1024
    i = min(int(pos), 1023)
    return curve[i] + (curve[i + 1] - curve[i]) * (pos - i)


def light(adj, curve, r, g, b, c):
    """Steps 2 to 4 with clarity, for the vectors that set only shadows and
    clarity among the light and color sliders."""
    l = clamp01(luma(r, g, b))
    t = lookup(curve, l)
    cl = adj.get("clarity", 0)
    if cl:
        t = clamp01(t + cl * (luma(r, g, b) - c) * 4 * t * (1 - t))
    if l < 1e-6:
        return t, t, t
    k = t / l
    return clamp01(r * k), clamp01(g * k), clamp01(b * k)


def vignette(adj, x, y, w, h, r, g, b):
    a = adj.get("vignetteAmount", 0)
    if a == 0:
        return r, g, b
    mid = 0.85 + 0.45 * adj.get("vignetteMidpoint", 0)
    half = 0.3 * (1 + 0.9 * adj.get("vignetteFeather", 0))
    rd = adj.get("vignetteRoundness", 0)
    long = max(w, h)
    sx = sy = 1.0
    p = 2.0
    if rd > 0:
        sx, sy = 1 + rd * (w / long - 1), 1 + rd * (h / long - 1)
    else:
        p = 2 - 6 * rd
    u = abs(((x + 0.5) / w * 2 - 1) * sx)
    q = abs(((y + 0.5) / h * 2 - 1) * sy)
    dist = (u ** p + q ** p) ** (1 / p)
    k = a * smoothstep(mid - half, mid + half, dist)
    if k < 0:
        return r * (1 + k), g * (1 + k), b * (1 + k)
    return r + k * (1 - r), g + k * (1 - g), b + k * (1 - b)


def lattice(i, j):
    return mix(i, j, 0x5BD1E995) / 2 ** 32 * 2 - 1


def value_noise(u, v):
    i, j = math.floor(u), math.floor(v)
    su, sv = smoothstep(0, 1, u - i), smoothstep(0, 1, v - j)
    top = lattice(i, j) + (lattice(i + 1, j) - lattice(i, j)) * su
    bot = lattice(i, j + 1) + (lattice(i + 1, j + 1) - lattice(i, j + 1)) * su
    return top + (bot - top) * sv


def grain(adj, x, y, w, h, r, g, b):
    a = adj.get("grainAmount", 0)
    if a == 0:
        return r, g, b
    cell = 2.0 * 2 ** adj.get("grainSize", 0) * max(w, h) / SCALE
    n = min(max(math.ceil(2 / cell), 1), 4)
    s = 0.0
    for j in range(n):
        for i in range(n):
            s += value_noise((x + (i + 0.5) / n) / cell, (y + (j + 0.5) / n) / cell)
    add = 0.15 * a * s / (n * n)
    return clamp01(r + add), clamp01(g + add), clamp01(b + add)


IMAGES = {
    # 4000 pixels long: one unit is one pixel, every kernel is sampled.
    "wide": (4000, 160),
    # 600 pixels long: every kernel is below half a pixel, the three taps.
    "small": (600, 400),
}

PROBES = {
    "wide": [(0, 0), (3999, 159), (36, 22), (37, 23), (1000, 80), (2001, 47), (2960, 3), (3998, 158)],
    "small": [(0, 0), (599, 399), (36, 22), (300, 200), (111, 46), (598, 1)],
}

VECTORS = [
    ("sharpen", "wide", {"sharpenAmount": 1}),
    ("sharpen wide radius with threshold", "wide", {"sharpenAmount": 0.6, "sharpenRadius": 1, "sharpenThreshold": 0.5}),
    ("sharpen narrow radius", "wide", {"sharpenAmount": 1, "sharpenRadius": -1}),
    ("sharpen below a pixel", "small", {"sharpenAmount": 1, "sharpenRadius": 1}),
    ("luminance noise reduction", "wide", {"noiseLuminance": 1}),
    ("light luminance noise reduction", "wide", {"noiseLuminance": 0.4}),
    ("luminance noise reduction below a pixel", "small", {"noiseLuminance": 1}),
    ("color noise reduction", "wide", {"noiseColor": 1}),
    ("color noise reduction below a pixel", "small", {"noiseColor": 0.7}),
    ("noise reduction then sharpening", "wide", {"noiseLuminance": 0.6, "noiseColor": 0.5, "sharpenAmount": 0.8, "sharpenThreshold": 0.2}),
    ("clarity up", "wide", {"clarity": 1}),
    ("clarity down", "wide", {"clarity": -1}),
    ("vignette dark", "wide", {"vignetteAmount": -1}),
    ("vignette light round hard", "small", {"vignetteAmount": 0.7, "vignetteMidpoint": 0.5, "vignetteRoundness": 1, "vignetteFeather": -0.5}),
    ("vignette dark square soft", "small", {"vignetteAmount": -0.8, "vignetteMidpoint": -0.6, "vignetteRoundness": -1, "vignetteFeather": 1}),
    ("grain", "wide", {"grainAmount": 1}),
    ("fine grain", "wide", {"grainAmount": 0.5, "grainSize": -1}),
    ("coarse grain", "wide", {"grainAmount": 1, "grainSize": 1}),
    ("grain averaged below a pixel", "small", {"grainAmount": 1}),
    ("everything", "wide", {
        "shadows": 0.3, "clarity": 0.4, "noiseLuminance": 0.5, "noiseColor": 0.5,
        "sharpenAmount": 0.8, "vignetteAmount": -0.5, "grainAmount": 0.3,
    }),
]


def main():
    images = {name: Image(w, h) for name, (w, h) in IMAGES.items()}
    masks = {}
    out = []
    for name, image, adj in VECTORS:
        img = images[image]
        if adj.get("clarity") and image not in masks:
            masks[image] = ClarityMask(img)
        curve = tone_curve(adj)
        probes = []
        for x, y in PROBES[image]:
            r, g, b = detail(img, adj, x, y)
            c = masks[image].at(x, y, img.w, img.h) if adj.get("clarity") else 0.0
            r, g, b = light(adj, curve, r, g, b, c)
            r, g, b = vignette(adj, x, y, img.w, img.h, r, g, b)
            r, g, b = grain(adj, x, y, img.w, img.h, r, g, b)
            probes.append({"x": x, "y": y, "expect": [to8(r), to8(g), to8(b)]})
        out.append({"name": name, "image": image, "adjustments": adj, "probes": probes})
    print(json.dumps({
        "description": "Detail and effects (#4538) test vectors: sharpening, noise reduction, clarity, vignette and grain. "
                       "Each image is the test pattern in detail_vectors.py at its size; expect is the adjusted color at each "
                       "probe pixel, within tolerance per channel, on both the preview and the save. Worked out from the "
                       "formulas in docs/architecture/photo-edits.md by detail_vectors.py, independently of the Go renderer.",
        "tolerance": 1,
        "images": {name: {"width": w, "height": h} for name, (w, h) in IMAGES.items()},
        "vectors": out,
    }, indent=2))


if __name__ == "__main__":
    main()
