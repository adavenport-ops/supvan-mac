# Review screenshots, 2026-12-06

Rendered with `"dist/Supvan Print.app/Contents/MacOS/SupvanPrint" --snapshots`
from `feat/snapshots` at 65c797f on macOS 27.0.1, at 2x. Simulated printer
only; no hardware was connected.

- `*.png`: the raw renders, light and dark. Backgrounds are transparent
  (offscreen `NSHostingView` capture), so the dark set is hard to read on a
  light page and the light set on a dark one.
- `flattened/*.png`: the same renders painted onto the system window
  background (white for light, #1E1E1E for dark). Nothing else changed.

Known gaps in this set:

- Offscreen rendering drops window toolbars and titles, so `main` and
  `designer` show no toolbar (Add images, Paste, Test pattern, Designer, Debug;
  Templates, Open, Save, Text, Box, Line, Barcode, QR, Icon, Undo, Redo, Add to
  queue). No live window capture was taken.
- `designer-light` and `designer-dark` show different labels: the first render
  consumes `pendingTemplate`, so the dark one shows the designer's default
  document (Asset tag) instead of the Wi-Fi QR template.
