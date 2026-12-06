# ADR 0001: Ship two wire profiles, default to E-series

- Status: accepted; confirmed on an E11 in ADR 0004
- Date: 2026-12-06
- Deciders: Alex Davenport

## Context

The two most complete E11 references disagree on the print buffer and on the
command sequence. Both claim to print on an E11. Neither is the vendor's
documentation; there is none.

| | E-series (marco308@cb2c112, supvan-cups@1d9d534) | G15 (khromov@fd7b53e) |
|---|---|---|
| Source of truth | HCI snoop of the vendor Android app printing to an E10pro; constants then tested one by one on a physical E11 (efcroasdell) | Decompiled `G15Print` from Katasymbol 1.4.29 / SUPRINT 1.5.0, run in an oracle harness against an emulated printer |
| Hardware verified on E11 | Yes, twice: marco308 (2026-10-01, 96 x 320 border, "density 4 is crisp"), efcroasdell (CUPS end to end) | Not stated; byte-exact against the app's own code |
| Buffer byte 3 (page register) | `NODU 4 << 2`, material 0, first-cut 0 = `0x10`, constant | `first-cut 3 \| density << 2 \| material 1 << 6` |
| Density | Byte 12 (red-trim) of the first buffer only, 1-19 | Byte 3 bits 2-5 of every buffer, 1-7, app default 4 |
| Rows inked | All 96 | Middle 88 (rows 4-91), as the editors draw |
| Label ends | 1 column trimmed each end, margin fields 1 | 16 columns (2 mm) trimmed each end; margins 16 (continuous) or `(length x 8 - cols) / 2`, min 4 (die-cut) |
| Extra commands | `0xC9(110)` before and `0xBA(29)` after START_PRINT, meaning unknown | `0x30`, `0x18`, `0x37`, `0x38`/`0x39` (print offset), `0x22` (dots/mm) before the job |
| Data frame acks | Not waited for | Waited for, 40 s |
| Copies | One START per label | One START per job, collated |
| Status `b0 & 0x08` | Fatal ("tape type does not match") | Warning ("label not recognised") |
| Status `b1 & 0x08` | Fatal ("head too hot") | Ignored by the app on E11 |

### Paper type

Neither reference sends a paper-type byte in the buffer. Tape kind only changes
the G15 margin fields (continuous: 16 dots; die-cut: centred, minimum 4). The
RFID-reported type is `RETURN_MAT` byte 39: 1 or 129 is die-cut, anything else
continuous (khromov `readMedia`). marco308 reads but does not use it. The app
shows the raw value in the debug panel so a mismatch can be reported.

### LZMA

Both use LZMA "alone" streams with lc=3, lp=0, pb=2, an 8 KiB dictionary and
128 fast bytes, the size in the header and no end marker. marco308 uses
liblzma; khromov uses the Supvan-patched LZMA-JS. The streams differ byte for
byte and both print, so the firmware only needs a valid stream. `LZMAEncoder`
ports the LZMA-JS encoder so the golden fixtures can pin every byte.

## Decision

1. Implement both, selectable as `ProtocolProfile.eSeries` and `.g15`, exposed
   in the app's debug panel and as `--profile` in the CLI.
2. Default to `.eSeries`: it is the only one with E11 print evidence, it inks
   all 96 rows, and it trims 1 column instead of 2 mm, which suits 1:1 labels.
3. Pin `.g15` with the 30 golden scenarios. Pin `.eSeries` with marco308's unit
   vectors. Neither may change without a hardware report.

## Consequences

- The first hardware test (docs/HARDWARE-TEST.md) runs the test pattern on both
  profiles. If `.g15` prints and `.eSeries` does not, flip the default here.
- Density means different things per profile. The app clamps to the profile's
  range; 5 on `.eSeries` is not the same darkness as 5 on `.g15`.
- `.eSeries` density 1-19 is wider than the 1-7 the brief asked for. The app
  offers the full range on that profile because the 1-7 scale comes from the
  G15 page register, not from the byte `.eSeries` writes.
- Any new finding goes in a new ADR that supersedes this one, with the frame log.
