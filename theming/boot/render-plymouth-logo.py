#!/usr/bin/env python3
"""Render a Plymouth background logo (Braille ASCII, plain ASCII, or image) to PNG."""

import math
import os
import struct
import subprocess
import sys
import zlib

IMAGE_EXTS = {".png", ".jpg", ".jpeg", ".webp", ".svg", ".bmp", ".gif"}

# ISO/Unicode Braille Patterns (U+2800..U+28FF): bit -> (dx, dy) in 2x4 cell.
BRAILLE_BITS = (
    (0x01, 0, 0),
    (0x02, 0, 1),
    (0x04, 0, 2),
    (0x08, 1, 0),
    (0x10, 1, 1),
    (0x20, 1, 2),
    (0x40, 0, 3),
    (0x80, 1, 3),
)


def parse_hex(color: str) -> tuple[int, int, int]:
    h = color.lstrip("#")
    if len(h) != 6:
        raise ValueError(f"expected #RRGGBB color, got {color!r}")
    return int(h[0:2], 16), int(h[2:4], 16), int(h[4:6], 16)


def png_chunk(kind: bytes, data: bytes) -> bytes:
    crc = zlib.crc32(data, zlib.crc32(kind)) & 0xFFFFFFFF
    return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", crc)


def write_rgba_png(path: str, w: int, h: int, rgb: tuple[int, int, int], alpha: bytearray) -> None:
    r, g, b = rgb
    zero = b"\x00\x00\x00\x00"
    table = [zero] + [bytes((r, g, b, a)) for a in range(1, 256)]
    raw = bytearray()
    for y in range(h):
        raw.append(0)
        row = alpha[y * w : (y + 1) * w]
        for a in row:
            raw.extend(table[a])
    ihdr = struct.pack(">IIBBBBB", w, h, 8, 6, 0, 0, 0)
    idat = zlib.compress(bytes(raw), 6)
    out = b"\x89PNG\r\n\x1a\n" + png_chunk(b"IHDR", ihdr) + png_chunk(b"IDAT", idat) + png_chunk(b"IEND", b"")
    tmp = f"{path}.tmp"
    with open(tmp, "wb") as f:
        f.write(out)
    os.replace(tmp, path)


def render_braille(text: str, color: str, out_path: str, pitch: int = 16) -> None:
    dots: list[tuple[int, int]] = []
    for ry, line in enumerate(text.splitlines()):
        for cx, ch in enumerate(line):
            cp = ord(ch)
            if 0x2800 <= cp <= 0x28FF:
                bits = cp - 0x2800
                if not bits:
                    continue
                bx = cx * 2
                by = ry * 4
                for mask, dx, dy in BRAILLE_BITS:
                    if bits & mask:
                        dots.append((bx + dx, by + dy))

    if not dots:
        raise ValueError("Braille logo file contains no active dots")

    min_x = min(x for x, _ in dots)
    max_x = max(x for x, _ in dots)
    min_y = min(y for _, y in dots)
    max_y = max(y for _, y in dots)

    pad = pitch
    w = (max_x - min_x + 1) * pitch + 2 * pad
    h = (max_y - min_y + 1) * pitch + 2 * pad

    # Precompute one anti-aliased circular dot stamp (fits strictly inside pitch x pitch).
    center = (pitch - 1) / 2.0
    radius = pitch * 0.3625
    stamp = [
        bytes(
            int(round(max(0.0, min(1.0, radius + 0.5 - math.hypot(sx - center, sy - center))) * 255))
            for sx in range(pitch)
        )
        for sy in range(pitch)
    ]

    alpha = bytearray(w * h)
    for gx, gy in dots:
        px = pad + (gx - min_x) * pitch
        py = pad + (gy - min_y) * pitch
        for sy, srow in enumerate(stamp):
            start = (py + sy) * w + px
            alpha[start : start + pitch] = srow

    write_rgba_png(out_path, w, h, parse_hex(color), alpha)


def main() -> None:
    if len(sys.argv) != 6:
        sys.exit("usage: render-plymouth-logo.py INPUT COLOR FONT MAGICK OUTPUT")
    in_path, color, font_path, magick_bin, out_path = sys.argv[1:]

    ext = os.path.splitext(in_path)[1].lower()
    if ext in IMAGE_EXTS:
        subprocess.run(
            [magick_bin, in_path, "-resize", "2048x2048>", f"PNG32:{out_path}"],
            check=True,
        )
        return

    with open(in_path, "r", encoding="utf-8") as f:
        text = f.read()

    if any(0x2800 <= ord(ch) <= 0x28FF for ch in text):
        render_braille(text, color, out_path)
    else:
        subprocess.run(
            [
                magick_bin,
                "-background",
                "none",
                "-fill",
                color,
                "-font",
                font_path,
                "-pointsize",
                "56",
                f"label:@{in_path}",
                "-trim",
                "+repage",
                f"PNG32:{out_path}",
            ],
            check=True,
        )


if __name__ == "__main__":
    main()
