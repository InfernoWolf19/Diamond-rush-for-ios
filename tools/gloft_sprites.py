#!/usr/bin/env python3
"""Reader for the Gameloft J2ME ".f" sprite packs used by Diamond Rush (GloftDIRU).

Layout (reverse engineered from the game's own loader):

  container:  byte N, then N * (u32 offset, u32 size) little endian; payload i starts
              at (1 + 8*N + offset_i).
  sprite pack (little endian):
      6 bytes   header (ignored)
      u16       module count M
      M * (w, h)               module sizes
      u16 K; K * 4 bytes       frame-module records  (module, x, y, flags)
      u16 F; F * 4 bytes       frame table (nModules, _, u16 firstFrameModule)
      F * 4 bytes              per-frame bounding box
      u16 A; A * 5 bytes       animation-frame records (frame, ticks, dx, dy, flags)
      u16 T; T * 4 bytes       animation table (nFrames, _, u16 firstAnimFrame)
      u16 colour format, u8 palette count, u8 colours per palette, palettes
      u16 pixel encoding, then M * (u16 length, bytes) module pixel data
"""
import struct
import sys
from pathlib import Path

from PIL import Image

PALETTE_FORMATS = {0x8888 - 0x10000: "argb8888", 0x4444: "argb4444",
                   0x5515: "argb1555", 0x6505: "rgb565"}


def u16(d, p):
    return d[p] | (d[p + 1] << 8)


def s8(v):
    return v - 256 if v > 127 else v


def read_container(path):
    data = Path(path).read_bytes()
    n = data[0]
    header = 1 + 8 * n
    out = []
    for i in range(n):
        off, size = struct.unpack_from("<II", data, 1 + 8 * i)
        out.append(data[header + off: header + off + size])
    return out


class Sprite:
    pass


def parse_sprite(d):
    s = Sprite()
    p = 6
    m = u16(d, p)
    p += 2
    s.mod_size = [(d[p + 2 * i], d[p + 2 * i + 1]) for i in range(m)]
    p += 2 * m
    k = u16(d, p)
    p += 2
    s.fmods = [(d[p + 4 * i], s8(d[p + 4 * i + 1]), s8(d[p + 4 * i + 2]), d[p + 4 * i + 3])
               for i in range(k)]
    p += 4 * k
    f = u16(d, p)
    p += 2
    s.frames = [(d[p + 4 * i], u16(d, p + 4 * i + 2)) for i in range(f)]
    p += 4 * f
    p += 4 * f  # bounding boxes
    a = u16(d, p)
    p += 2
    s.aframes = [(d[p + 5 * i], d[p + 5 * i + 1], s8(d[p + 5 * i + 2]), s8(d[p + 5 * i + 3]),
                  d[p + 5 * i + 4]) for i in range(a)]
    p += 5 * a
    t = u16(d, p)
    p += 2
    s.anims = [(d[p + 4 * i], u16(d, p + 4 * i + 2)) for i in range(t)]
    p += 4 * t
    if m == 0:
        s.palettes = []
        s.modules = []
        return s
    fmt = u16(d, p)
    p += 2
    npal = d[p]
    ncol = d[p + 1]
    p += 2
    s.palettes = []
    for _ in range(npal):
        pal = []
        for _ in range(ncol):
            if fmt == 0x8888:  # stored as signed -30584
                b, g, r, al = d[p], d[p + 1], d[p + 2], d[p + 3]
                p += 4
                pal.append((r, g, b, al))
            elif fmt == 0x4444:
                v = u16(d, p)
                p += 2
                pal.append((((v >> 8) & 0xF) * 17, ((v >> 4) & 0xF) * 17, (v & 0xF) * 17,
                            ((v >> 12) & 0xF) * 17))
            elif fmt == 0x5515:
                v = u16(d, p)
                p += 2
                al = 255 if v & 0x8000 else 0
                pal.append((((v >> 10) & 31) << 3, ((v >> 5) & 31) << 3, (v & 31) << 3, al))
            elif fmt == 0x6505:
                v = u16(d, p)
                p += 2
                al = 0 if v == 63519 else 255
                pal.append((((v >> 11) & 31) << 3, ((v >> 5) & 63) << 2, (v & 31) << 3, al))
            else:
                raise ValueError("unknown colour format %#x" % fmt)
        s.palettes.append(pal)
    enc = u16(d, p)
    p += 2
    s.encoding = enc
    s.modules = []
    for i in range(m):
        ln = u16(d, p)
        p += 2
        s.modules.append(d[p: p + ln])
        p += ln
    return s


def decode_module(s, idx, pal_index=0):
    w, h = s.mod_size[idx]
    pal = s.palettes[pal_index]
    raw = s.modules[idx]
    total = w * h
    px = []
    q = 0
    enc = s.encoding
    if enc == 10225:
        while len(px) < total:
            b = raw[q]
            q += 1
            if b > 127:
                c = pal[raw[q]]
                q += 1
                px.extend([c] * (b - 128))
            else:
                px.append(pal[b])
    elif enc == 5632:
        while len(px) < total:
            px.append(pal[raw[q] >> 4 & 15])
            px.append(pal[raw[q] & 15])
            q += 1
    elif enc == 1024:
        while len(px) < total:
            for sh in (6, 4, 2, 0):
                px.append(pal[raw[q] >> sh & 3])
            q += 1
    elif enc == 512:
        while len(px) < total:
            for sh in range(7, -1, -1):
                px.append(pal[raw[q] >> sh & 1])
            q += 1
    elif enc == 22018:
        while len(px) < total:
            px.append(pal[raw[q]])
            q += 1
    elif enc == 22258:
        while len(px) < total:
            b = raw[q]
            q += 1
            if b > 127:
                for _ in range(b - 128):
                    px.append(pal[raw[q]])
                    q += 1
            else:
                c = pal[raw[q]]
                q += 1
                px.extend([c] * b)
    else:
        raise ValueError("unknown pixel encoding %d" % enc)
    img = Image.new("RGBA", (max(w, 1), max(h, 1)))
    img.putdata(px[:total] + [(0, 0, 0, 0)] * (total - len(px)))
    return img


def render_frame(s, f, pal_index=0, canvas=(160, 160), origin=(80, 80)):
    n, first = s.frames[f]
    img = Image.new("RGBA", canvas, (0, 0, 0, 0))
    for i in range(n):
        mod, x, y, flags = s.fmods[first + i]
        if mod >= len(s.mod_size):
            continue
        m = decode_module(s, mod, pal_index)
        if flags & 1:
            m = m.transpose(Image.FLIP_LEFT_RIGHT)
        if flags & 2:
            m = m.transpose(Image.FLIP_TOP_BOTTOM)
        img.alpha_composite(m, (origin[0] + x, origin[1] + y)) if (
            0 <= origin[0] + x and 0 <= origin[1] + y) else None
    return img


def contact_sheet(s, pal_index=0, cols=12, cell=64):
    n = len(s.mod_size)
    rows = (n + cols - 1) // cols
    sheet = Image.new("RGBA", (cols * cell, max(rows, 1) * cell), (60, 60, 90, 255))
    for i in range(n):
        m = decode_module(s, i, pal_index)
        if m.width > cell or m.height > cell:
            m.thumbnail((cell, cell))
        sheet.alpha_composite(m, ((i % cols) * cell, (i // cols) * cell))
    return sheet


def main(argv):
    if len(argv) < 3:
        print("usage: gloft_sprites.py <file.f> <outdir>")
        return 1
    src, out = Path(argv[1]), Path(argv[2])
    out.mkdir(parents=True, exist_ok=True)
    for i, payload in enumerate(read_container(src)):
        try:
            s = parse_sprite(payload)
            if not s.modules:
                print(f"{src.name}[{i}]: no image data")
                continue
            contact_sheet(s).save(out / f"{src.stem}_{i}_modules.png")
            print(f"{src.name}[{i}]: {len(s.mod_size)} modules, {len(s.frames)} frames, "
                  f"{len(s.anims)} anims, {len(s.palettes)} palettes, enc={s.encoding}")
        except Exception as exc:  # not every entry is a sprite pack
            print(f"{src.name}[{i}]: not a sprite pack ({exc})")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
