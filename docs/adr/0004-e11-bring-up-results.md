# ADR 0004: E11 bring-up confirms e-series; top 2 rows do not print

- Status: accepted
- Date: 2026-12-06
- Deciders: Alex Davenport
- Supersedes: the "pending hardware confirmation" status of ADR 0001

## Evidence

One Katasymbol E11 (label on the back says E11; reports `RD_DEV_NAME` "G15",
firmware 1), 15 mm continuous tape, density 5, `e11print` over BLE from macOS.
Frame log `~/Library/Logs/SupvanMac/frames-2026-12-06.log` on the test Mac:

| Print | Profile | Log lines | Result |
|---|---|---|---|
| 50 mm test pattern | e-series | 31-107 | Printed, exit 0 |
| 50 mm test pattern | g15 | 122-181 | Printed, exit 0 |
| Orientation strip (box, "TOP", "bottom", "END") | e-series | 182-252 | Upright, not mirrored. Border on left, bottom and right; top border missing |
| Orientation strip | g15 | 267-324 | Upright. No border; first letters and "END" clipped at both ends |
| Edge staircase (8 one-row dashes per edge) | e-series | 339-411 | Top: rows 0-1 blank, rows 2-7 printed. Bottom: rows 88-95 all printed. Leading end: about 2 columns blank. Trailing end: 1 column blank |

No status error, no retry, on any print. The end counts are read from a phone
photo and are accurate to about one column; the row counts are clear.

## Decision

1. e-series stays the default for the E11. g15 prints, but clips by design
   (middle 88 rows, 16-dot end trim), which defeats 1:1 labels.
2. The wire bytes do not change. The encoder still sends all 96 rows.
3. `ProtocolProfile.edgeLoss` records what did not reach the tape: e-series
   top 2, bottom 0, leading 2, trailing 1. `LabelLayout.warnings` warns when
   ink lands there. g15's values come from the profile itself.
4. Starter templates keep 2 dots clear of the top and leading edge.

## Consequences

- A template with a full-bleed border now warns on e-series. That is the
  point: the border's top line does not print.
- The blank top rows may be head alignment on this unit rather than the
  model. A second E11 report that prints rows 0-1 would make this a
  per-printer setting instead of a profile constant.

## Addendum (2026-12-07): 600 dpi scan of the reference strip

Same E11 (reports "G15", firmware 1), 15 mm continuous tape, density 5. One
55 mm Scan Back reference strip (`e11print reference-strip`, PR #122) printed
at 13:44 PST, frame log `refstrip-20261207.log` (89 lines, START_PRINT
acknowledged, no status error). Scanned on a Ricoh MP C4503 at 600 dpi
greyscale; the strip was located by its fiducials and its QR code, and each
staircase mark scored from pixel profiles (lost = 8 - visible).

| Edge | Visible | Lost | 2026-12-06 | Note |
|---|---|---|---|---|
| Top | 5 | 3 | 2 | About 10 dots of blank tape above row 0, so this is the head, not the cut. High confidence |
| Bottom | 8 | 0 | 0 | High confidence |
| Leading | 7 | 1 | about 2 | Column 0 sits on the cut edge: trimmed or unprinted. Medium confidence |
| Trailing | 7 | 1 | 1 | Column 439 sits on the cut edge. Medium confidence |

All four QR codes on the card decoded, including the 2-dot `SV-2DOT`. The
20 mm scale bar measured 20.59 mm (+3.0%) and the fiducials 50.34 and 50.49 mm
against 49.13 and 49.25 mm along the tape (+2.5%), against +0.3% across it.

Decision (owner, 2026-12-07):

1. e-series `edgeLoss.top` stays 2. The same unit lost 2 rows on 2026-12-06
   and 3 on 2026-12-07, so the top tracks tape position as well as the head.
   Moving every starter, kit, frame and the patch panel down a row for one
   sample was judged not worth it; on a bad day, ink on row 2 (0.125 mm) may
   not print.
2. Leading stays 2. The scan says 1, but that column is on the cut edge.
3. Trailing stays 1, now confirmed. Bottom stays 0.
4. The +2.5% feed-direction length is recorded, not corrected. It comes from
   one strip and may be tape stretch or roller slip; the bytes do not change.
   A second scan, ideally on another roll, decides both the top row and
   whether a length correction belongs in the layout.
