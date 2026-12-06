# Label templates

A template is a JSON layout in printer dots, with `{{field}}` placeholders. `SupvanLabels` renders it to a 1-bit bitmap, the same bitmap the preview shows and the printer prints. Rendering sits above the encoder, so templates don't depend on any printer's wire bytes.

## Coordinates

- `x` runs along the tape, starting at 0 at the leading end.
- `y` runs across it: 0 is the top row of the 96-dot head.
- Every value is in whole dots. On the E11, 8 dots = 1 mm, so a 50 mm label is 400 dots long.

## Example: asset tag, 50 x 12 mm

```json
{
  "version": 1,
  "name": "Asset tag",
  "lengthMM": 50,
  "heightDots": 96,
  "elements": [
    { "type": "box", "x": 0, "y": 0, "w": 400, "h": 96, "thickness": 2 },
    { "type": "text", "x": 8, "y": 6, "w": 384, "h": 30, "text": "{{name}}", "size": 24, "align": "center", "fit": true },
    { "type": "line", "x1": 8, "y1": 38, "x2": 391, "y2": 38, "thickness": 2 },
    { "type": "barcode", "x": 8, "y": 44, "w": 384, "h": 32, "data": "{{asset}}", "moduleDots": 2 },
    { "type": "text", "x": 8, "y": 78, "w": 384, "h": 16, "text": "{{asset}}", "size": 12, "weight": "regular", "align": "center" }
  ]
}
```

## Elements

| Type | Fields |
|---|---|
| `text` | `x y w h text size` plus optional `weight` (`bold` or `regular`, default bold), `align` (`left`, `center` or `right`), `valign` (`top`, `middle` or `bottom`), `fit` (shrink and wrap until the text fits) and `invert` (white text on black) |
| `box` | `x y w h` plus optional `thickness` (default 2) and `fill` |
| `line` | `x1 y1 x2 y2` plus optional `thickness` (default 2) |
| `qr` | `x y size data` plus optional `ecc` (`L`, `M`, `Q` or `H`, default `M`). Modules are whole dots, as large as fit in `size` |
| `barcode` | `x y h data` plus optional `symbology` (`code128`), `moduleDots` (default 2) and `w` (centre the barcode in this width) |

## Fonts

Label Sans comes in bold and regular at 12, 16, 20, 24, 32, 40, 48, 56, 64, 80 and 96 px. A `size` between those uses the next size down. The glyphs are pre-rendered from [Inter](https://github.com/rsms/inter) with hinting and no anti-aliasing, so every pixel is a whole dot. Text renders identically on macOS and Linux. The glyph tables are licensed under the SIL OFL 1.1 (see NOTICE.md).

## Data

Use `CSVTable.parse` and `Renderer.render(template, record:)` to print one label per row. A row that lacks a field the template uses is an error, so it never prints a blank label. Rendering warns when text is clipped or a barcode doesn't fit.

From the command line:

```sh
# preview every row as PNG, nothing sent to the printer
e11print render --template asset-tag.json --data assets.csv --out previews --scale 4
# one label from fields on the command line
e11print --template asset-tag.json --field tag=A-0042 --field name="MacBook Pro" --simulate
# print the batch
e11print --template asset-tag.json --data assets.csv
```

`--field` values override the same column in every CSV row. Over MCP, pass `template` (a path) or `template_json` (the object), plus `data` (a CSV path), `records` (an array of objects) or `fields` (one object) to `preview_label` or `print_labels`.
