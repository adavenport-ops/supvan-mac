#!/usr/bin/env python3
"""Rasterise Inter to the 1-bit glyph tables in Sources/SupvanLabels/Resources.

Glyphs are rendered with hinting and no anti-aliasing (PIL fontmode "1"), so
every pixel is a whole printer dot: no thresholding, no dithering. The output is
a derivative of Inter and stays under the SIL Open Font License 1.1
(licenses/Inter-OFL.txt).

    python3 scripts/gen-bitmap-font.py /path/to/Inter-Bold.otf Sources/SupvanLabels/Resources/label-sans-bold.svf

Pass `--latin-extended` as a third argument to add Latin Extended-A (U+0100 to
U+017F) for the alternate faces (label-hyperlegible-*.svf, from Atkinson
Hyperlegible, SIL OFL 1.1, licenses/Atkinson-Hyperlegible-OFL.txt). Code points
the font lacks are skipped, so each face's coverage is exactly what its table
holds; the renderer reports anything else instead of printing a silent "?".

Format (little endian): "SVF1", u16 sizes; per size: u16 px, i16 ascent,
i16 descent, u16 line height, u16 glyphs; per glyph: u32 codepoint,
i16 advance, i16 x offset, i16 y offset (top of the bitmap relative to the
baseline, negative is up), u16 width, u16 height, then ceil(w*h/8) bytes of
row-major bits, MSB first.
"""
import struct, sys
from PIL import Image, ImageDraw, ImageFont

SIZES = [12, 16, 20, 24, 32, 40, 48, 56, 64, 80, 96]
CHARS = [c for c in range(0x20, 0x7F)] + [c for c in range(0xA1, 0x100) if c != 0xAD] + [0x2013, 0x2014, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2026, 0x20AC, 0x2122, 0x2190, 0x2191, 0x2192, 0x2193, 0x2713]

LATIN_EXTENDED_A = list(range(0x100, 0x180))

def glyph(font, ch, ascent):
    adv = round(font.getlength(ch))
    l, t, r, b = font.getbbox(ch, anchor="ls")
    w, h = max(0, r - l), max(0, b - t)
    if w == 0 or h == 0:
        return adv, 0, 0, 0, 0, b""
    img = Image.new("1", (w, h), 0)
    d = ImageDraw.Draw(img)
    d.fontmode = "1"
    d.text((-l, -t), ch, font=font, fill=1, anchor="ls")
    px = img.load()
    bits = bytearray((w * h + 7) // 8)
    for y in range(h):
        for x in range(w):
            if px[x, y]:
                i = y * w + x
                bits[i >> 3] |= 0x80 >> (i & 7)
    return adv, l, t, w, h, bytes(bits)

def main(src, dst, chars=CHARS):
    out = bytearray(b"SVF1") + struct.pack("<H", len(SIZES))
    for px in SIZES:
        font = ImageFont.truetype(src, px)
        ascent, descent = font.getmetrics()
        glyphs = []
        for c in chars:
            ch = chr(c)
            if font.getmask(ch).getbbox() is None and c != 0x20:
                continue  # not in the font
            glyphs.append((c,) + glyph(font, ch, ascent))
        out += struct.pack("<HhhHH", px, ascent, descent, ascent + descent, len(glyphs))
        for c, adv, xo, yo, w, h, bits in glyphs:
            out += struct.pack("<IhhhHH", c, adv, xo, yo, w, h) + bits
    open(dst, "wb").write(out)
    print(f"{dst}: {len(out)} bytes, {len(SIZES)} sizes, {len(chars)} code points requested")

if __name__ == "__main__":
    extended = "--latin-extended" in sys.argv[3:]
    main(sys.argv[1], sys.argv[2], CHARS + LATIN_EXTENDED_A if extended else CHARS)
