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
  "summary": "Name over a Code 128 barcode",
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

## Starter templates

Twenty-two layouts ship inside `SupvanLabels`. Use the id anywhere a template path goes: `e11print --template wifi-qr --field ssid=Studio-5G --field password=...`, or `template: "wifi-qr"` over MCP. `e11print templates` and the MCP tool `list_templates` list them with their fields.

Personal templates saved from the Mac app's **My Templates** library live locally in `~/Library/Application Support/SupvanMac/Templates/` as standard version-1 template JSON files alongside a local metadata index (`library-index.json`) for tags and menu-bar pins. Reference them locally as `my:<slug>` in Designer, `supvanprint://designer?template=my:<slug>`, the CLI (`--template my:<slug>`) and local `supvan-mcp` (`list_templates`, `preview_label`, `print_labels`, `inspect_template`, `patch_template`). Slugs are strictly validated to stay inside the managed library directory. To back up the whole library, or move it to another Mac, see [LIBRARY-BACKUP.md](LIBRARY-BACKUP.md).

Each carries `sample` values. `e11print render --template <id>` and `preview_label` with no values show the sample; printing never falls back to it, so a missing field is an error. A starter marked `"tape": "die-cut"` selects die-cut tape unless you pass `--tape`.

The previews below are the exact dots, rendered by `scripts/render-gallery.sh` at 2x.

### `asset-tag-barcode`, 50 mm

Name over a Code 128 barcode of the asset id. Fields: `name`, `asset`.

![Asset tag, barcode](templates/asset-tag-barcode.png)

### `asset-tag-qr`, 50 mm

Laptop and equipment tag: QR of the asset id, name, id and owner. Fields: `asset`, `name`, `owner`.

![Asset tag, QR](templates/asset-tag-qr.png)

### `bin-label`, 60 mm

Big bin code in a black block, part name and a scannable SKU. Fields: `bin`, `part`, `sku`.

![Bin label](templates/bin-label.png)

### `cable-flag`, 70 mm

Wraps round a cable; the two ends meet as a flag that reads from both sides. Fields: `label`, `detail`.

![Cable flag](templates/cable-flag.png)

### `caution`, 50 mm

Black heading bar over a warning message. Fields: `heading`, `message`.

![Caution](templates/caution.png)

### `die-cut-40x12`, 40 mm die-cut

One line of large text, centred on a 40 x 12 mm die-cut label. Fields: `text`.

![Die-cut 40 x 12](templates/die-cut-40x12.png)

### `folder-tab`, 80 mm

One big title for files, shelves and drawers. Fields: `title`.

![Folder tab](templates/folder-tab.png)

### `food-date`, 40 mm

Freezer and fridge: what it is, when it was made, when to use it by. Fields: `item`, `made`, `use_by`.

![Food date](templates/food-date.png)

### `gear-label`, 40 mm

Instruments, helmets, flight cases: item, serial and owner. Fields: `item`, `serial`, `owner`.

![Gear label](templates/gear-label.png)

### `icon-label`, 50 mm

A large icon beside a title and a note; pick any icon by name. Fields: `icon`, `title`, `note`.

![Icon label](templates/icon-label.png)

### `large-print`, 70 mm

Accessible 64 px bold print in a clear frame for low-vision household labels. Fields: `label`.

![Large print](templates/large-print.png)

### `large-print-qr`, 80 mm

High-contrast large print paired with a scannable inventory link or spoken-note QR and a printed orientation bar. Fields: `qr`, `item`, `detail`.

![Large print, QR inventory](templates/large-print-qr.png)

### `name-tag`, 60 mm

Large name with a role or pronouns line under it. Fields: `name`, `role`.

![Name tag](templates/name-tag.png)

### `return-address`, 60 mm

Three lines: name, street, city. Fields: `name`, `street`, `city`.

![Return address](templates/return-address.png)

### `pantry-jar`, 45 mm

Household jar or tin: a large Hyperlegible item name, the date it was opened and its best-before date. Fields: `item`, `opened`, `best_before`.

![Pantry jar](templates/pantry-jar.png)

### `radio-unit-tag`, 60 mm

Two-way radio or studio kit tag: the unit number large in Hyperlegible with a QR of it, then channel and holder. The unit is one field used by both the text and the QR. Fields: `unit`, `channel`, `holder`.

![Radio unit tag](templates/radio-unit-tag.png)

### `patch-panel-strip`, 177 mm

A 12-port strip at 14.5 mm centre to centre, 12 mm printable width, with a divider at every port pitch, a tick at every port centre and one field per port. It is the output of the patch panel strip generator for that spacing; make your own in the app or over MCP. Fields: `port_01` to `port_12`. See [docs/FORM-STATION.md](FORM-STATION.md#patch-panel-strips).

![Patch panel strip](templates/patch-panel-strip.png)

### `small-vial`, 44 mm

An icon sits to the left of the front-facing name and detail. The right side has a caption and an 8 mm line for handwriting. Edit `icon`, `name`, `detail` and `write_in` to reuse the layout. For a 17 mm body, the nominal gap is 9.4 mm on 44 mm stock. Measure the straight wall for the full tape width.

![Small vial with icon](templates/small-vial.png)

### `url-qr`, 50 mm

QR for a web address, with a title and the address in text. Fields: `url`, `title`.

![Link QR](templates/url-qr.png)

### `wifi-qr`, 60 mm

Scan to join: phones read the QR as a Wi-Fi network (WPA). Fields: `ssid`, `password`.

![Wi-Fi QR](templates/wifi-qr.png)

### `contact-qr`, 70 mm

Scan to save a contact: phones read the QR as a MECARD (iOS Camera and Android both add it to Contacts). Fields: `name`, `phone`, `email`.

![Contact QR](templates/contact-qr.png)

## Elements

| Type | Fields |
|---|---|
| `text` | `x y w h text size` plus optional `weight` (`bold` or `regular`, default bold), `font` (`sans` for Inter, the default, or `hyperlegible` for Atkinson Hyperlegible; Latin text only, anything missing prints as `?` with a warning), `align` (`left`, `center` or `right`), `valign` (`top`, `middle` or `bottom`), `fit` (shrink and wrap until the text fits) and `invert` (white text on black) |
| `box` | `x y w h` plus optional `thickness` (default 2) and `fill` |
| `line` | `x1 y1 x2 y2` plus optional `thickness` (default 2) |
| `qr` | `x y size data` plus optional `ecc` (`L`, `M`, `Q` or `H`, default `M`). Modules are whole dots, as large as fit in `size` |
| `icon` | `x y size name` plus optional `invert`. `name` is a bundled icon (`wifi` or `lucide:wifi`) and may be a `{{field}}`. Drawn at the largest stored size that fits `size` (16, 24, 32, 48, 64 or 88 dots), centred. See docs/ICONS.md |
| `image` | `x y bitmap`. `bitmap` embeds `width`, `height` and `bits` (base64 of row-major bits, most significant bit first, with zero padding in the final byte). Maximum size is 2,400 × 96 dots. Ink is drawn at its original size and paper leaves underlying elements visible. The designer's pixel stamp editor inserts its drawings as `image` elements. |
| `frame` | `x y w h style` plus optional `thickness` (1 to 20, default 2) and `followsLabel`. `style` is `rounded`, `double`, `notched`, `dashed`, `corners` or `flourish`. Drawn from the style and rectangle, at any size up to 2,400 × 2,400 (only dots on the label are drawn). With `followsLabel: true`, changing `lengthMM` or `heightDots` through the designer, `Template` or `TemplateEditor` grows or shrinks the frame by the same amount, keeping its margins; a frame turned a quarter turn follows the label axis it lies along. A JSON file that sets `lengthMM` directly is rendered as written. |
| `barcode` | `x y h data` plus optional `symbology` (`code128`), `moduleDots` (default 2) and `w` (centre the barcode in this width) |

All element types accept an optional integer `rotation` in clockwise degrees: `0` (the default), `90`, `180` or `270`. Rotation keeps the top-left of the element's bounds fixed and swaps their width and height on quarter turns. Other fields, including image data, line endpoints and the text box size, describe the element before rotation. Barcode bounds use the resolved data and include the quiet zones.

### Date fields

A text element can use the local date by adding `"dateField": { "format": "yyyy-MM-dd", "daysOffset": 0 }` and setting `"text": ""`. The supported formats are `yyyy-MM-dd`, `dd/MM/yyyy`, `MM/dd/yyyy` and `yyyy-MM-dd HH:mm z`. The renderer adds `daysOffset` as local calendar days, in the range −3,660 through +3,660. Use ordinary text or a `{{field}}` for fixed dates and spreadsheet values.

Each designer proof or batch resolves its date layers from one instant and time zone. The queue and History store the resulting dots for reprint. The template keeps the format and offset for future jobs.

## Optional metadata

`summary` (one line), `tape` (`continuous` or `die-cut`, a hint) and `sample` (an object of example values) are optional. The app checks queued templates against the detected or selected tape. Templates without these optional fields still load.

The optional `savedValues` object stores field values explicitly saved in the designer. The designer and its spreadsheet importer can reuse these values. CLI and MCP print jobs still take field values from their explicit inputs.

## Fonts

Label Sans comes in bold and regular at 12, 16, 20, 24, 32, 40, 48, 56, 64, 80 and 96 px. A `size` between those uses the next size down. The glyphs are pre-rendered from [Inter](https://github.com/rsms/inter) with hinting and no anti-aliasing, so every pixel is a whole dot. Text renders identically on macOS and Linux. The glyph tables are licensed under the SIL OFL 1.1 (see NOTICE.md).

## Data

`--data` (CLI) and `data` (MCP) take `.csv`, `.tsv` or `.xlsx`. For a workbook, `--sheet` / `sheet` picks a sheet by name or number; the default is the first. The first non-empty row is the header, blank rows are skipped, and columns with a blank header are ignored. Formulas give their cached value as Excel last saved it. Date cells come out as ISO 8601 (`2026-12-06`, `2026-12-06 14:30`), whole numbers without `.0`, booleans as `TRUE`/`FALSE`. Old `.xls` files are refused; save as `.xlsx`.

In code, use `CSVTable.load(path:sheet:)`, or `CSVTable.parse` and `Renderer.render(template, record:)` to print one label per row. A row that lacks a field the template uses is an error, so it never prints a blank label. Rendering warns when text is clipped or a barcode doesn't fit.

From the command line:

```sh
# preview every row as PNG, nothing sent to the printer
e11print render --template asset-tag-barcode --data assets.csv --out previews --scale 4
# one label from fields on the command line
e11print --template asset-tag-barcode --field asset=A-0042 --field name="MacBook Pro" --simulate
# print the batch
e11print --template asset-tag-barcode --data assets.csv
# or straight from Excel
e11print --template food-date --data freezer.xlsx --sheet Food
```

`--field` values override the same column in every CSV row. Over MCP, pass `template` (a starter id or a path) or `template_json` (the object), plus `data` (a CSV path), `records` (an array of objects) or `fields` (one object) to `preview_label` or `print_labels`.

For a QR layer, set `includesQuietZone: true` to reserve a four-module clear border within the specified size. Scan Proof also checks for nearby ink from other layers.
