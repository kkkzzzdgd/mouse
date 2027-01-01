"""Writes the temporary 1024x1024 app icon until a designed icon replaces it.

The mark is a plain two-tone "mouse body" glyph on a dark gradient, rendered with 2x2
supersampling so the edges stay smooth. Only the standard library is used.

The script takes no arguments: it always writes the app icon inside the asset catalog, so a
mistyped path can never overwrite an unrelated file.

Usage:
    python scripts/dev/generate_placeholder_icon.py
"""

from __future__ import annotations

import struct
import sys
import zlib
from pathlib import Path

SIZE = 1024
BACKGROUND_TOP = (0x12, 0x14, 0x18)
BACKGROUND_BOTTOM = (0x1E, 0x22, 0x30)
BODY = (0xF5, 0xF5, 0xF7)
WHEEL = (0x7C, 0x5C, 0xFF)

# The script has one job, writing the app icon, so that is the only file it ever writes.
REPOSITORY = Path(__file__).resolve().parents[2]
ICON_PATH = REPOSITORY / "Mouse" / "Resources" / "Assets.xcassets" / "AppIcon.appiconset" / "AppIcon.png"


def rounded_rect_distance(x: float, y: float, half_w: float, half_h: float, radius: float) -> float:
    """Signed distance to a rounded rectangle centred on the origin (negative inside)."""
    qx = abs(x) - (half_w - radius)
    qy = abs(y) - (half_h - radius)
    outside = (max(qx, 0.0) ** 2 + max(qy, 0.0) ** 2) ** 0.5
    inside = min(max(qx, qy), 0.0)
    return outside + inside - radius


def pixel(x: int, y: int) -> tuple[int, int, int, int]:
    r_total = g_total = b_total = 0
    for dy in (0.25, 0.75):
        for dx in (0.25, 0.75):
            px = x + dx - SIZE / 2
            py = y + dy - SIZE / 2
            t = (y + dy) / SIZE
            color = tuple(int(a + (b - a) * t) for a, b in zip(BACKGROUND_TOP, BACKGROUND_BOTTOM))
            if rounded_rect_distance(px, py, 170, 240, 150) < 0:
                color = BODY
                if abs(px) < 18 and -200 < py < -40:
                    color = WHEEL
            r_total += color[0]
            g_total += color[1]
            b_total += color[2]
    return r_total // 4, g_total // 4, b_total // 4, 255


def png_bytes() -> bytes:
    raw = bytearray()
    for y in range(SIZE):
        raw.append(0)  # filter type: none
        for x in range(SIZE):
            raw.extend(pixel(x, y))

    def chunk(tag: bytes, data: bytes) -> bytes:
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)

    header = struct.pack(">IIBBBBB", SIZE, SIZE, 8, 6, 0, 0, 0)
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header) + chunk(b"IDAT", zlib.compress(bytes(raw), 9)) + chunk(b"IEND", b"")


def main() -> None:
    if len(sys.argv) != 1:
        sys.exit(__doc__)
    ICON_PATH.write_bytes(png_bytes())
    print(f"wrote {ICON_PATH}")


if __name__ == "__main__":
    main()
