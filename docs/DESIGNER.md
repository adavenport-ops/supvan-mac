# Label designer

Open it from the app's toolbar (Designer) or with Shift-Command-D.

## What you see is the dots

The canvas is the renderer's own 1-bit output, zoomed with no smoothing: the same bitmap the printer gets. Dots the head can't print are tinted red: one column at each end on the default e-series profile, 16 columns and 4 rows on g15. At zoom 6 and up a dot grid appears, with a darker line every millimetre.

## Editing

| Action | How |
|---|---|
| Add | Toolbar: Text, Box, Line, Barcode, QR, Icon, Add image. |
| Select | Click. The topmost element under the pointer wins; thin lines have a few dots of slop. The Layers list in the inspector selects too. |
| Move | Drag. Snap is 1 dot or 1 mm (8 dots). A whole drag is one undo step. |
| Nudge | Arrow keys: 1 dot. Shift-arrow: 1 mm. |
| Duplicate, delete | Command-D, Delete. |
| Order | Bring forward and send backward in the inspector. |
| Undo, redo | Command-Z, Shift-Command-Z. 200 steps. |
| Icons | The Icon button opens a searchable picker over 2,506 icons and 3,263 brand marks. |

Anything that runs off the label gets a dashed orange outline, and the bar under the canvas lists every warning: clipped text, barcodes that won't scan, ink in the unprintable columns.

## Image layers

Choose **Add image** and select a PNG, BMP, GIF or TIFF up to 2,400 × 96 pixels. The designer converts the first frame to monochrome using the current print threshold. Each pixel occupies one printer dot. White and transparent pixels leave the layer below visible. If ink extends past the label, the renderer warns and keeps the visible portion at its original size.

Move the image by dragging, nudging or entering its X and Y position in the inspector. The template embeds the monochrome dots, so the original file can be moved or deleted after import.

## Fields

Type `{{name}}` into any text, barcode data, QR data or icon name and it becomes a field. The inspector's Fields section takes values for the preview; empty fields show the template's sample, or `[name]`.

## Files and printing

Templates open and save as the JSON in docs/TEMPLATES.md, so the CLI and the MCP server print what you design. The Templates menu starts from any of the 15 starters. "Add to queue" sends this label, or one label per row of a CSV or Excel file, to the main window's print queue. Printing still happens from the queue, with its usual preview.

## Where the logic lives

Selection, hit testing, snapping, undo and the rest are in `SupvanLabels/TemplateEditor.swift` and tested on Linux (`EditorTests`). The SwiftUI views in `SupvanPrintApp/Designer.swift` and `Inspector.swift` are a thin layer over it.
