# Notices

supvan-mac is MIT licensed (see [LICENSE](LICENSE)). It contains code ported from the
projects below, all MIT licensed. Their copyright notices are reproduced here as
their licences require. Nobody listed here endorses this project.

| Project | Commit | What came from it | Copyright |
|---|---|---|---|
| [marco308/supvan-e11-mcp](https://github.com/marco308/supvan-e11-mcp) | `cb2c112` | E-series print flow, buffer layout, framing, status bits (`ESeriesEncoder`, `printESeries`) | (c) 2026 marco308; (c) 2026 Florian Hänel |
| [khromov/supvan-katasymbol-printer-web-ui](https://github.com/khromov/supvan-katasymbol-printer-web-ui) | `fd7b53e` | G15 print flow, margins, status and tape parsing, emulator, golden fixtures (`G15Encoder`, `printG15`, `SimulatedPrinter`, `Tests/SupvanCoreTests/Fixtures/e11-golden.json`); E12 driver and supvan-e12 buffer digests (`E12`, `E12Driver`, `Fixtures/e12-python.json`) | (c) 2026 Katasymbol Web contributors |
| [efcroasdell/supvan-cups](https://github.com/efcroasdell/supvan-cups) | `1d9d534` | E11 hardware verification notes, E-series profile constants (cross-check) | (c) 2026 Florian Hänel |
| [heeen/supvan-cups](https://github.com/heeen/supvan-cups) | `908430b` | Upstream of the above | (c) 2026 Florian Hänel |
| [LZMA-JS](https://github.com/LZMA-JS/LZMA-JS), as vendored and patched in the Katasymbol editor | via khromov `src/lib/printer/lzma.js` | `LZMAEncoder.swift` is a line-for-line port | (c) 2015 Nathan Rugg |
| [nayuki/QR-Code-generator](https://github.com/nayuki/QR-Code-generator) | `9a217d4` | `QRCode.swift`, a port of `typescript-javascript/qrcodegen.ts`; golden vectors from `python/qrcodegen.py` | (c) Project Nayuki (MIT) |
| [Inter](https://github.com/rsms/inter) | Debian fonts-inter (Inter 4.x) | `Sources/SupvanLabels/Resources/label-sans-*.svf`: 1-bit glyph tables rasterised from Inter Bold and Regular by `scripts/gen-bitmap-font.py`. A derivative font, so it stays under the **SIL OFL 1.1**, not MIT | (c) 2016-2023 The Inter Project Authors |
| [Atkinson Hyperlegible](https://github.com/googlefonts/atkinson-hyperlegible) | v1.006 (Debian fonts-atkinson-hyperlegible-ttf 0.0~git20210430.1cb3116-3) | `Sources/SupvanLabels/Resources/label-hyperlegible-*.svf`: 1-bit glyph tables rasterised from Atkinson Hyperlegible Regular and Bold (Basic Latin, Latin-1, Latin Extended-A where the font draws them) by `scripts/gen-bitmap-font.py --latin-extended`. A derivative font, so it stays under the **SIL OFL 1.1**. The font has no Reserved Font Name | (c) 2020 Braille Institute of America, Inc. |
| [Lucide](https://github.com/lucide-icons/lucide) | lucide-static 1.88.0 (npm) | `Sources/SupvanLabels/Resources/Icons/lucide.sif.z`: 2,506 icons and their tags, rasterised to 1 bit by `scripts/gen-icons.mjs`. **ISC licence** | (c) 2026 Lucide Icons and Contributors; parts (c) 2013-2023 Cole Bemis (Feather, MIT) |
| [Simple Icons](https://github.com/simple-icons/simple-icons) | simple-icons 16.40.0 (npm) | `Sources/SupvanLabels/Resources/Icons/brands.sif.z`: 3,263 brand marks (CC0 entries only) rasterised to 1 bit by `scripts/gen-icons.mjs`. **CC0 1.0**; the marks remain trademarks of their owners, see [TRADEMARKS.md](TRADEMARKS.md) | Simple Icons contributors |
| [LZMA SDK](https://www.7-zip.org/sdk.html) | | Algorithm behind LZMA-JS | Igor Pavlov, public domain |

Their licence texts are in [licenses/](licenses/). LZMA-JS is MIT; the LZMA SDK is public domain; Inter and Atkinson Hyperlegible, and the glyph tables derived from them, are SIL OFL 1.1 ([licenses/Inter-OFL.txt](licenses/Inter-OFL.txt), [licenses/Atkinson-Hyperlegible-OFL.txt](licenses/Atkinson-Hyperlegible-OFL.txt)). Text as Artwork draws with fonts installed on the user's Mac and embeds only the resulting dots; no font file ships for it. Lucide is ISC ([licenses/Lucide-ISC.txt](licenses/Lucide-ISC.txt)).

Katasymbol and Supvan are trademarks of their owners. This project is not affiliated
with either.
