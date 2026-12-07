# Fill and Print Form

For a helper, a family member or anyone at the bench who should change the words on a label and nothing else. The form opens a saved template with its layout locked: operators fill the named fields, check the exact dots and the copy count, then add one reviewed label to the queue. Nothing prints from the form.

## Open it

- **File → Fill and Print Form…** (Option-Command-F) from any page of the workspace.
- The menu bar extra: **Fill and Print Form…**.
- Designer: **Templates → Fill and Print Form…** opens on the template you are editing if it is saved in My Templates.
- Designer: **Templates → Browse Template Library…**, then **Fill…** beside any saved template or example.
- Through MCP: `fill_template_form` (see below).

## Fill

1. Choose a template in the list. **My Templates** come first (pinned ones lead and open by default), then the bundled **Examples**.
2. Type a value for each field. A field used by several layers, such as an ID that is both text and a QR code, is one input. Examples appear as grey prompts and are never printed. The only values filled in for you are ones the template's author saved.
3. A field that feeds text alone can be left empty with **Leave blank**. A field encoded in a QR code, barcode or icon name cannot.
4. Check the proof. It is the exact dots sent to the printer, with the E11's unprinted edges shown. While a field is incomplete the proof is marked **Draft** and shows `[field]` where a value is missing.
5. Set **Copies** (a whole number, 1 to 99) and read the tape estimate.
6. **Add to Queue** (Command-Return). The queue holds exactly the dots you reviewed. Printing, and every printer check, happens from the queue as usual.

The form refuses to add a label when:

- a field is empty, or longer than 512 bytes;
- a QR code would print with modules smaller than 2 dots, or a Code 128 symbol is wider than its layer or the label. The Designer only warns about these; here an unscannable code is blocked, with the layer number and how many dots it needs;
- copies are not a whole number from 1 to 99;
- the template has an empty `{{ }}` or two field names that differ only by case or punctuation (`{{Item}}` and `{{item}}`), which an operator cannot tell apart. Edit the original to fix it.

If the template is edited, or a date layer rolls over to a new day, between your review and **Add to Queue**, nothing is added. The form reloads, keeps what you typed and asks you to look at the proof again.

## What is locked

Every layer: position, size, font, box, line, QR size and date offsets. **Locked layers** lists each one and which field, if any, it follows. Date layers resolve to today as the template says and are shown under the proof. The form reads the template and never writes it: the saved file, its tags and its pin stay byte-identical, and typed values are not saved back.

## Change the layout

**Edit Original in Designer…** closes the form and opens the saved template in the Designer. Examples open as an unsaved copy, so a bundled example cannot be overwritten. Edit and save there, then come back to the form; it picks up the saved version.

## Examples for the household and a small studio

All use the Hyperlegible typeface at 20 px or larger for text, and are checked to print without losing ink at the E11's unprinted edges.

| Id | Use | Fields |
|---|---|---|
| `pantry-jar` | Jar or tin: large item name, opened and best-before dates | `item`, `opened`, `best_before` |
| `radio-unit-tag` | Two-way radio or studio kit: large unit number with a QR of it, channel and holder | `unit`, `channel`, `holder` |
| `patch-panel-strip` | 12-port strip at 14.5 mm, see below | `port_01` … `port_12` |

## Patch panel strips

**New Patch Panel Strip…** in the form's list (or **Designer → Templates → Patch Panel Strip…**) makes one continuous strip from your own measurements:

- **Ports** (1 to 48) and **port spacing**, centre to centre, in mm with up to two decimals.
- **Printable width** across the tape, 3 to 12 mm (the E11 prints 96 dots, 12 mm).
- **Lead-in**, blank tape before the first divider (default 1 mm, which keeps the first divider clear of the unprinted first two columns).

Each port gets a divider, a tick at its centre and one named text field, `port_01`, `port_02` and so on. Names that do not fit shrink to one line. Optionally type the labels in the box (one per line); they are saved as the template's values and you can change them every time in the form. **Save to My Templates** or **Save and Fill…**. A saved strip never overwrites another template with the same name.

Geometry is integer dots, 8 per mm. Divider *i* is at `lead-in + round(i × pitch × 8)` dots from the strip origin, so first divider to last divider is exactly `ports × pitch` to the nearest dot. A pitch that is a whole number of dots (14.5 mm is 116) lands every divider exactly; one that is not (12.7 mm is 101.6) is rounded from the origin, never one step at a time, so no divider is more than half a dot (0.0625 mm) from where it belongs and the error does not build up along the strip. The sheet shows the pitch in dots, the worst error, and a **geometry check** that reads the dividers back out of the generated template and compares each column with the specification. A strip longer than 300 mm is refused with the most ports that fit.

The printer's real feed accuracy over a long strip has not been verified on hardware, so measure the first print against your panel before labelling the rest. Use Designer **Proof** for an actual-size check on screen.

## Through MCP

- `fill_template_form` takes `template` (a starter id or `my:<slug>`), `values`, optional `blank_allowed` and `copies` (1 to 99). It applies the same review as the app, never edits the template, and previews the exact dots. Pass `stage: true` for a job that still needs `confirm_print`.
- `build_patch_panel_strip` takes `ports`, `pitch_mm`, optional `printable_width_mm`, `lead_in_mm` and `labels`. It reports the divider columns and the placement error, previews the strip, and stages only with `stage: true`.

## Where the logic lives

`FormStation` and `PatchPanelStrip` in `SupvanLabels` (Foundation only, tested on Linux); `FormStationTools` in `SupvanMCP`; `FormStationModel`, `FormStationView` and `PatchPanelStripView` in the app. The model holds no reference that can write the template library.
