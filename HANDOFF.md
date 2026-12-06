# Handoff

Current entry point for whoever picks this up next, human or agent. Update the
status section at the end of each working session.

## 0. Latest status (2026-12-06)

- `SupvanCore` builds and all tests pass on Linux (Swift 6.2): 30/30 golden E11
  scenarios byte for byte, a negative control, unit vectors from marco308 and
  khromov, LZMA round trips, lineup routing.
- `SupvanMac`, the `e11print` CLI and the SwiftUI app are written. Their first
  macOS compile is the next step; until it has happened, treat them as untested.
- No print on real hardware yet. Next: `docs/HARDWARE-TEST.md` on an E11 with
  both profiles, then settle ADR 0001's default.

## 1. Open questions

- E-series vs G15 profile on E11 hardware (ADR 0001).
- Is `b1 & 0x08` really "head too hot" on the E11? Shown as a warning only.
- Does the E11 need the G15 2 mm end trim on die-cut labels to stay inside the label?

## 2. Next work, in order

1. macOS compile, `swift test` on macOS, `make app`.
2. First hardware test, bring-up report, ADR 0001 update.
3. App polish from real use (40-label batches).
4. Next family: E12 or E10/T10 (BLE, references with golden fixtures exist).
5. USB HID transport, then T50/T80 and G series.
