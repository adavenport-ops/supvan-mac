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
