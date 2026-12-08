# First hardware test

In the app, Printer Setup (app menu) walks through this page step by step and prefills the report.

Run this before printing real labels on a new printer, a new firmware, or after
any protocol change. It costs about 10 cm of tape.

## Before you start

1. Close the Katasymbol phone app (or turn off the phone's Bluetooth). The printer takes one connection.
2. Load 15 mm continuous tape.
3. `e11print status` must show no errors and a battery of 2/4 or more.

## Print

```sh
e11print test-pattern --length 50 --tape continuous --profile e-series
e11print test-pattern --length 50 --tape continuous --profile g15
```

Write the profile on each strip with a pen as it comes out.

## Read the pattern

![test pattern layout](assets/test-pattern-50mm.png)

| Check | Pass | Fail means |
|---|---|---|
| Solid wedge | At the end that comes out first, top edge, same side as on screen | Image is mirrored or flipped: rows or columns reversed |
| Border | Unbroken on all four sides | Missing top/bottom edge: head clips rows. Missing leading/trailing edge: margins or end trim wrong |
| Dashed rows | Two dashed lines just inside the top and bottom border | If only these survive, the printer clips to the vendor 88-dot band |
| Grid | 5 mm squares measure 5.0 mm | Scale wrong: dots per mm is not 8 |
| Centre diamond | Centred across the 15 mm tape, within 0.5 mm | Print position offset (G15 profile has offsets) |
| Overall length | Printed area 50 mm | Feed or margin problem |
| Darkness | Solid black, no grey speckle | Adjust density; compare profiles |

## Known result

First E11 ([ADR 0004](adr/0004-e11-bring-up-results.md)): e-series prints upright with the top 2 rows (3 on one later strip) and up to 2 leading columns blank, and about 2.5% long along the tape; g15 clips to the middle 88 rows and trims 2 mm at each end. If your strip differs, report it.

## Fine-tune the printable area

The test pattern shows whether an edge prints; the reference strip shows how many dots each edge loses. It costs 55 mm of tape.

```sh
e11print reference-strip --simulate              # check the flow offline first
e11print reference-strip --tape continuous
```

The same strip is **Stage Strip in Queue** in the app's Scan Back sheet. Two edge-loss warnings are expected: the staircases deliberately put ink in the edges that do not print.

Hold the strip upright: square patches top left, 20 mm scale bar bottom left, QR codes on the right. Each edge carries a staircase of 8 one-dot marks, the first on the outermost row or column and each next one a dot further in. Count the marks you can see on each edge; the edge loses `8 - visible` dots. A loupe or a 600 dpi scan helps, because each mark is 0.125 mm wide.

| Edge | Marks | Current e-series value | Where the value lives |
|---|---|---|---|
| Top | 8 dashes along the top, outermost on the left | 2 lost (6 visible); 3 seen once | `EdgeLoss.top` |
| Bottom | 8 dashes along the bottom, outermost on the left | 0 lost (8 visible) | `EdgeLoss.bottom` |
| Leading (left) end | 8 short ticks down the left end, outermost at the top | 2 lost (6 visible) | `EdgeLoss.left` |
| Trailing (right) end | 8 short ticks down the right end, outermost at the top | 1 lost (7 visible) | `EdgeLoss.right` |

Also check:

- The scale bar measures 20.0 mm between its tall end ticks, with ticks every 5 mm.
- The four corner squares are all present: the larger one is top left.
- Both QR codes scan: `SUPVAN-REF-V1:55MM` (3-dot modules) and `SV-2DOT` (2-dot modules).

In the app, **Printer → Scan Back** measures the same staircases from a photo and compares them with the profile. If your counts differ from the table, report them with a scan or photo and the frame log: the values in `Sources/SupvanCore/Raster/EdgeLoss.swift` change only with that evidence and an addendum to ADR 0004.

## Report

Open a **Printer bring-up report** issue with a photo of both strips, the
`e11print status` output, and the frame log from `~/Library/Logs/SupvanMac/`.
If one profile works and the other does not, say which: ADR 0001 decides the
default from these reports.
