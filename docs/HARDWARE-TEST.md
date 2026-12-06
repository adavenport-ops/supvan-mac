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

First E11 (2026-12-06, [ADR 0004](adr/0004-e11-bring-up-results.md)): e-series prints upright with the top 2 rows and about 2 leading columns blank; g15 clips to the middle 88 rows and trims 2 mm at each end. If your strip differs, report it.

## Report

Open a **Printer bring-up report** issue with a photo of both strips, the
`e11print status` output, and the frame log from `~/Library/Logs/SupvanMac/`.
If one profile works and the other does not, say which: ADR 0001 decides the
default from these reports.
