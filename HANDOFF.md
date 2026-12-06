# Handoff

Current entry point for whoever picks this up next, human or agent. Update the
status section at the end of each working session.

## 0. Latest status (2026-12-06, through PR #43)

- **CI:** green on macOS 15 (Xcode 16.4) and Linux on every merge.
  - The macOS job builds, tests, bundles and codesign-verifies the app, then runs `SupvanPrint --self-test`.
  - Linux runs 88 tests, including 30/30 golden E11 scenarios byte for byte.
- **Built and merged:**
  - CLI and MCP server.
  - Templates: 15 starters, CSV/TSV/XLSX, QR, Code 128.
  - Icons: Lucide and CC0 Simple Icons.
  - Designer.
  - Quick Label (Option-Command-L) and the menu bar extra.
  - First-run Printer Setup.
  - Opt-in image edits (ADR 0003).
  - Queue v2, with a saved queue and History.
  - Services, `supvanprint://` links, Open With.
  - Preview polish.
- **Not yet clicked through by a person on a Mac:** the UI from #37 onwards (designer, Quick Label, setup, edits, queue v2, Services). A screenshot pass against the HIG is part of #30.
- **No print on real hardware yet.** Next: Printer Setup (or `docs/HARDWARE-TEST.md`) on an E11 with both profiles, then settle ADR 0001's default.

## 1. Open questions

- E-series vs G15 profile on E11 hardware (ADR 0001).
- Is `b1 & 0x08` really "head too hot" on the E11? Shown as a warning only.
- Does the E11 need the G15 2 mm end trim on die-cut labels to stay inside the label?

## 2. Next work, in order

1. First hardware test through Printer Setup, then a bring-up report and an ADR 0001 update (#5).
2. A Mac click-through of the new UI, with fixes from real use (40-label batches).
3. The rest of #25: a Share extension and App Intents, which need an Xcode target.
4. The rest of #26: a split view of the original against the printed dots, and a threshold per item.
5. The rest of #30: a HIG screenshot pass, 1:1 Retina zoom, and a keyboard audit.
6. Icons: Tabler and Material sets, plus an original 1-bit set (#16).
7. Next family: E12 into the CLI and app (#18), then t15 (#19) and t5080 (#20).

## Artwork preparation (2026-12-06)

The app and CLI can prepare a folder of high-resolution masters as native E11 bitmaps. A 41-image batch passed simulation. One 55 mm calibration job completed on a physical E11 using 15 mm continuous stock at density 5. See [the artwork guide](docs/ARTWORK.md) and [ADR 0005](docs/adr/0005-artwork-preparation.md). The owner’s photograph confirms orientation and legible small type. The ruler spacing still needs a physical measurement.
