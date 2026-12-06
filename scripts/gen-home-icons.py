"""Pack the project's original 16-dot pictograms into the existing SIF1 icon format."""
import struct
import zlib
from pathlib import Path

root = Path(__file__).resolve().parents[1]
sizes = (16, 24, 32, 48, 64, 88)
blocks = (root / "Resources/Icons/home.txt").read_text().strip().split("\n\n")
table = bytearray(b"SIF1" + bytes([len(sizes), *sizes]) + struct.pack("<I", len(blocks)))
for block in sorted(blocks):
    header, *rows = block.splitlines()
    name, tags = (part.strip().encode() for part in header.split("|"))
    if len(rows) != 16 or any(len(row) != 16 or set(row) - {".", "#"} for row in rows):
        raise ValueError(f"{name!r} needs a 16 by 16 dot grid")
    table.extend(bytes([len(name)]) + name + struct.pack("<H", len(tags)) + tags)
    for size in sizes:
        dots = bytearray((size * size + 7) // 8)
        for y in range(size):
            for x in range(size):
                if rows[y * 16 // size][x * 16 // size] == "#":
                    i = y * size + x
                    dots[i // 8] |= 0x80 >> (i % 8)
        table.extend(dots)
encoder = zlib.compressobj(9, wbits=-15)
(root / "Sources/SupvanLabels/Resources/Icons/home.sif.z").write_bytes(encoder.compress(table) + encoder.flush())
