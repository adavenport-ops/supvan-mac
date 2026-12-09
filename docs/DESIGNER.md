# Label designer

Choose **Designer** in the main window or press Shift-Command-D. You can visit Queue or History and return to your current label and undo history.

## What you see is the dots

The canvas shows the 1-bit bitmap the printer receives. **Fit to Window** shows the whole label as you resize the window or inspector. Choose a fixed magnification up to 12× to inspect a detail. Red marks dots the head cannot print: one column at each end on the default e-series profile, or 16 columns and four rows on g15. The grid appears at six points per dot, with a darker line every millimetre.

Use **Edit**, **Proof** and **Compare** above the canvas to switch views in the same window. Proof uses the width of the workspace for the actual-size preview. Return to Edit to continue with the same layers and field values.

## Proof: actual size and tape look

Choose **Proof** in the toolbar (Command-0). It opens a separate sheet over the editor, so it never changes the design, the dots or the Inspector.

**Actual size** draws the label at its printed length on the display the window is on, with a millimetre ruler above it and a 20 mm bar below to hold a real ruler against. **2×** and **4×** magnify the physical size, and **Fit** fills the window. Drag across the label to measure it in printed millimetres. The printed size is exact (8 dots to the millimetre); what is uncertain is the screen.

The proof says where its screen size came from, and never calls it verified:

- **Reported by macOS.** Many displays, especially external monitors, report a wrong physical size. If macOS reports none, or one that cannot be a computer display, Actual Size is withheld and the proof shows Fit until you calibrate.
- **Calibrated.** Choose **Calibrate…**, hold a bank card (85.60 mm wide) or a ruler flat against the screen and adjust the drawn shape until it matches edge to edge. Your measurement is saved for that display at its current resolution, so a different "looks like" resolution or another monitor asks again. **Use macOS Size** forgets it. The status line then reads "Calibrated against … This is your measurement; it is not independently verified." Check the 20 mm bar against a ruler afterwards.

**Paper** simulates tape for a visual check of colour and contrast: white, clear tape over a light or a dark surface, yellow, pastel pink and pastel blue. **Raw dots** shows only the black and white dots the printer receives. Both draw from the label's 1-bit bitmap without altering it, and the queued and printed dots are the same either way.

The Paper colours are approximate screen colours for visual inspection. They were not measured from any roll, and the look does not model burn density, heat spread or the printer's contrast, so it cannot tell you a density setting is right. A combination with low simulated contrast, such as dark ink on clear tape over a dark surface, is flagged. Confirm anything that matters on a real label.

## Typefaces and other scripts

The text inspector's **Typeface** picks the bundled bitmap font: **Sans (Inter)**, the default, or **Hyperlegible (Atkinson)**, drawn so that 0 and O, and 1, l and I, look different. Use it for Wi-Fi keys, serial numbers and low-vision labels. Hyperlegible also covers more of Latin Extended-A than Sans does (for example the Polish Ł). A saved label without a typeface keeps drawing in Sans.

Both fonts cover Latin letters and a few common symbols, not other scripts. When text has a character the chosen font does not have, the problem bar lists it, because it prints as `?`. For anything else, use **Add Layer → Text as Artwork…**:

1. Type the text. Choose a font or leave **Automatic**, set the size in dots, and for Japanese, Chinese or Korean set the language so shared characters take the right regional shapes.
2. The preview shows the dots. It names the fonts the Mac used, notes right-to-left runs, and warns if no installed font has some character.
3. **Add Layer** places an image layer of exactly those dots.

The Mac shapes the text (Arabic letters join and run right to left, ligatures form, Japanese, Chinese and Korean text picks installed fonts) and draws it once at the final size. The layer is ordinary embedded artwork: it prints the same from the CLI and MCP server, and reopening needs no font, but it is no longer editable text. Edit the text by adding a new layer.

This is not coverage of every language. It handles what the Mac's installed fonts and text engine can shape; thin strokes in complex scripts can break up below about 20 dots; and none of it has been compared against a printed label. Read the proof at actual size first.

## Fit a label to a vial

Open **Designer → Inspector → Label → Fit to Container…**. Enter the outside diameter or wrap a paper strip around the straight body, mark where the ends meet and enter the measured circumference. Enter the height between the shoulder and the rounded base, the physical tape width and the minimum gap you want between the cut ends. The default gap is 3 mm. On the E11, a 15 mm roll still needs a 15 mm straight wall even if your artwork occupies only 11 mm.

The **3 mL vial** example uses a 17 mm outside diameter. Its 40 mm package dimension includes the neck, so measure the usable straight wall on your own vial. With a 17 mm body, a 55 mm cut overlaps by about 1.59 mm. A 44 mm cut leaves a 9.41 mm gap. The maximum whole-millimetre length with the default gap is 50 mm.

You can leave the straight-wall height blank to size the wrap. The sheet then marks the tape height unchecked. A measured wall shorter than the tape blocks applying the change. **Apply Length** resizes the canvas in one undoable step. The sheet counts layers that would run off the proposed canvas. Reposition or shorten those layers in the designer. For die-cut stock, also match the physical die length.

The **Wrap preview** projects the current cut onto the straight cylindrical body using your field values, physical tape width and selected print profile. **Front** faces the centre of the flat artwork. Use the slider to turn the vial, or choose **Back** to inspect the seam. Blue-grey shows exposed glass and amber edges mark the trailing tape over the start of an overlapping strip. With no wall measurement, the preview shows only the tape band. With a measured wall it clips at the straight-wall edges. Use the paper cutout to check the physical fit.

**Save Fit Proof…** exports the current canvas at its current cut length. Apply any length change first, then reopen the sheet for the revised proof. Print the PDF at 100%, check the scale mark, cut out the physical tape outline and wrap it around the vial to confirm the fit.

## Switching labels

If you have changed the layout or a template field, opening another file, choosing a starter or creating a new label offers **Save**, **Discard Changes** and **Cancel**. Cancel keeps the current draft open. Saving writes both the layout and the field values.

## Editing

| Action | How |
|---|---|
| Add | Choose **Add Layer** in the toolbar for text, dates, images, icons, stamps, QR codes, barcodes, boxes, lines and frames. |
| Select | Click the topmost layer on the canvas or a row in Layers. Command-click or Shift-click toggles individual layers. Click empty canvas or press Escape to clear. |
| Select all | **Edit → Select All** (Command-A) selects all layers. In a text field it selects the text. |
| Move | Drag a selected layer to move the whole selection. Snap applies to the group's top-left corner in 1-dot or 1 mm (8-dot) increments. A whole drag is one undo step. |
| Nudge | Arrow keys move the selection 1 dot. Shift-arrow moves it 1 mm. |
| Resize | With one layer selected, Option-arrow resizes it along the visible axis. Hold Shift for an 8-dot step. Icons snap to their stored sizes. Barcodes support height changes. Embedded images keep their native dimensions. |
| Duplicate, delete | Command-D duplicates the selection. Delete removes it. |
| Align | With two or more layers selected, choose **Align Layers** in the inspector. Align edges or centres to the selection in one undoable step. |
| Rotate | Press Command-Option-R on the canvas to turn clockwise, or click **Left** or **Right** in the inspector to turn the selection by 90°. A multi-selection turns as one group and keeps its top-left bound fixed. |
| Order | Bring Forward and Send Backward in the inspector move selected layers one step while preserving their drawing order. |
| Undo, redo | Command-Z, Shift-Command-Z. 200 steps. |
| Stamps | **Add Layer → Stamp…** opens the pixel stamp editor (see below). |
| Frames | **Add Layer → Frame** adds a decorative border sized to the printable part of the label. |
| Icons | **Add Layer → Icon…** opens a searchable picker over household pictograms, 2,506 Lucide icons and 3,263 brand marks. |
| Rating marks | **Add Layer → Rating Marks…** inserts repeated 1-bit marks (such as three chili peppers or stars) or translates supported emoji in one undoable edit. |

The inspector shows property controls for a single layer or the layer count and group actions for a multi-selection. Each selected layer is outlined on the canvas.

Text, shapes, barcodes, QR codes, icons and images stay editable after turning. Rotation moves whole dots and is saved with the template. A turned layer can extend past the label edge.

Anything that runs off the label gets a dashed orange outline, and the bar under the canvas lists every warning: clipped text, unsupported glyphs that would print as `?`, barcodes that won't scan, ink in the unprintable columns.

## Rating marks and emoji

Choose **Add Layer → Rating Marks…** to insert 1 to 5 repeated monochrome marks (such as three chili peppers, flames, stars, hearts, water drops, snowflakes or suns) at an exact stored dot size with configurable spacing. You can also enter supported household emoji (for example `Chili oil 🌶️🌶️🌶️`) in the same sheet, in **Describe a Label…**, or in a selected text layer's inspector via **Convert Emoji to Monochrome Marks**. Each conversion creates editable native-dot icon layers in one undoable step. Characters missing from both the bitmap font and the emoji map raise an explicit warning instead of silently printing `?`.

## Image layers

Choose **Add Layer → Image…** and select a PNG, BMP, GIF or TIFF up to 2,400 × 96 pixels. The designer converts the first frame to monochrome using the current print threshold. Each pixel occupies one printer dot. White and transparent pixels leave the layer below visible. If ink extends past the label, the renderer warns and keeps the visible portion at its original size.

Move the image by dragging, nudging or entering its X and Y position in the inspector. The template embeds the monochrome dots, so the original file can be moved or deleted after import.

## Pixel stamps

**Add Layer → Stamp…** opens a pixel editor where each cell is one printer dot. Draw with the pencil, eraser, line, rectangle and filled rectangle. A stamp is 16 to 88 dots on each side (width and height are set separately; **New** starts a blank square at 16, 24, 32, 48, 64 or 88). **Mirror left/right** and **Mirror top/bottom** repeat every mark across the centre lines, erasing included. **Remove 1-Dot Speckles** deletes inked dots with no inked neighbour (diagonals count), the single dots a thermal head prints unevenly. Undo and redo cover each stroke and each whole-grid action.

Name the drawing and choose **Save Stamp**. Stamps are kept in `~/Library/Application Support/SupvanMac/stamps.json` on this Mac, newest first under **My Stamps**. Click one to edit it (**Save Changes** updates it in place, **Save as New** keeps the original), or Control-click to insert or delete it. A damaged file is renamed `stamps.damaged-<n>.json` and never overwritten.

**Insert in Label** embeds the dots as an ordinary image layer at their native size, so the drawing prints exactly as it looks in the grid. Stamps are included in [library backups](LIBRARY-BACKUP.md). Because the dots live in the label, editing or deleting a stamp later does not change labels that already use it, and a saved label opens on any Mac. The stamp stays at its inserted size; move it like any image.

## Frames

**Add Layer → Frame** offers six styles: Rounded Border, Double Line, Apothecary Notch (ticket corners), Dashed Cut Guide, Corner Brackets and Corner Flourish. A new frame is sized to the printable area of the selected profile with a 1-dot margin, so on the E11 nothing lands in the unprintable top rows or end columns. The inspector shows **Clear inside**: the rectangle no frame ink enters, for text and artwork.

A frame marked **Resize with label length** keeps its margins when you change the label length (or height) in the inspector: lengthen a 35 mm label to 55 mm and the border stretches with it, with the same dots at the corners. Turn it off to keep the frame where it is. Other layers never move. Click a frame's border to select it; clicking inside selects the layers it surrounds.

## Copy layers between labels

Select one or more layers and press Command-C. Open or create the destination label, click its canvas and press Command-V. The **Layer clipboard** menu below the canvas also offers **Copy Layers** and **Paste Layers**. When a text field has focus, the shortcuts edit its text.

Layers appear above the destination artwork at their original dot coordinates and stay selected together. Paste retains layer order, editable text and codes, embedded artwork and orientation. Existing destination fields keep their values. New fields bring across their examples and any entered or saved values. Command-Z removes the paste in one step.

## Fields

Type `{{name}}` into any text, barcode data, QR data or icon name and it becomes a field. The inspector's Fields section takes values for the preview. Empty fields show a saved value, a sample or `[name]`. Saving stores the entered values with the template so custom text and QR values reappear when the file is reopened.

### Private label mode (opt-in)

Turn on **Privacy → Private label mode** in the Label inspector when filling passwords, PINs or sensitive QR codes (for example in the `wifi-qr` starter template). Private mode is opt-in and resets when you switch templates.

- **Template saves stay clean:** Typed field values stay in memory only and are never written into `savedValues` when saving the template or saving to My Templates.
- **Direct print or session-only queue:** Choose **Print Privately Now** in the inspector to print directly, or **Add to Queue → This label (Private, Session Only)** to stage in memory without writing to `queue.json`.
- **No persistence or payload logs:** Private labels are excluded from `queue.json`, `history.json`, `expiry-reminders.json`, **Reprint Last**, and per-frame protocol payload logs (data frames are redacted at source). Aggregate tape usage counts still update.

### Date fields

Choose **Add Layer → Date** to insert the current date. The date layer's inspector offers ISO, day-first and month-first dates, plus ISO date and 24-hour time. Set the offset to **7 days**, for example, to print a use-by date one calendar week later. Dates use the Mac's local time zone.

The canvas updates the date when you open or edit a design. If you leave it open overnight, select the date layer and click **Refresh Date** to update the proof. **Add to Queue → This label** stages the exact date shown on the canvas. A spreadsheet batch captures one date and time for all its rows, and values from spreadsheet cells appear as imported. Use a normal text layer for a fixed calendar date.

### Expiry reminders

Select a date layer and turn on **Remind before expiry** to get one notification on this Mac, at 09:00 local time, the chosen number of days before the date the label prints (0 to 365). Nothing is scheduled while you design or queue. The reminder is set when the printer confirms the label, so a simulator print or a failed print sets none. The first time, macOS asks to allow notifications for Supvan Print.

The notification reads, for example, "Tomato soup expires in 2 days" (the first line of non-date text on the label) and opens that label in **History**. If the reminder moment has already passed, the app says so and sets nothing. With several date layers, only the earliest reminder is set.

A reminder belongs to the label text and its expiry date, so **reprinting** the label from Queue, History or the menu bar never adds a second one. Printing it again with a different lead time updates the existing reminder. **Printer → Expiry reminders** lists what is scheduled, lets you change the lead or cancel one, and **History** shows the state of the selected label with **Cancel Reminder**, **Remind Again** or **Set Reminder**. A cancelled reminder stays cancelled when you reprint. Records are kept in `expiry-reminders.json` beside the print ledger and are dropped 30 days after the expiry date.

Queued and printed labels retain the dated bitmap. Reprint from Queue, History or the menu bar to use the original date, including after you quit and reopen the app.

## Files and printing

Templates open and save as the JSON in docs/TEMPLATES.md, so the CLI and the MCP server print what you design. The **Templates** menu starts from any bundled starter, opens **Browse Template Library…** to search Starters and **My Templates** by name, tag (Kitchen, Cables, Kids, Workshop or custom tags) or pin state, and offers **Save to My Templates…** for atomic library saves. Pinning a personal template adds it to the menu bar extra and the Templates menu for quick reopen; renaming updates both the display name and `my:<slug>` ID atomically while preserving tags and pins. **Export Library Backup…** and **Restore from Backup…** (also under **Backup** in the library) save and restore your templates, pins, tags and stamps as one file, with a preview of what a restore would add before anything changes: [Back up and restore your library](LIBRARY-BACKUP.md). Standalone **Open** and **Save** continue working with loose `.json` files anywhere on your Mac. Choose **Add to queue → This label** to stage the current label in Queue. Start printing when you are ready.

### Tape preflight

Set **Tape** in the inspector to Continuous or Die-cut when the layout needs that stock, or Any tape when either works. Single labels and spreadsheet batches keep the requirement in the queue, including after restart or reprint.

The printer bar identifies detected tape. If the printer cannot identify the roll, the bar shows **Selected** and **unverified**, and the app uses **Selected tape** in the print settings for the template check. Set it to match the roll you loaded.

If an included queue row needs different tape, the app blocks the run before sending any label. Skip the incompatible rows or swap the roll and click **Recheck tape** in the printer bar. Recheck reads the tape and status. It does not print or feed.

### Spreadsheet batches

Under **Copies per row**, choose a quantity column or keep the displayed default. A value of 6 queues one editable row with six copies. Included rows need a whole quantity from 1 to 99. Untick a row to omit it. The footer totals the included labels and estimated tape, including the known gap for die-cut stock. For example, six 45 mm continuous labels use an estimated 270 mm. Queue shows the total for all pending work.

1. Choose **Add to Queue → One per row of a CSV or Excel file…**. Open a CSV, TSV or XLSX file. For a workbook, choose a worksheet.
2. Under **Match columns**, choose a spreadsheet column or the label’s current field value for each template field. The app suggests unambiguous matches. Column letters distinguish repeated or blank headers. A field with only a gallery example still needs a source.
3. Review the printed-dot previews. Row 1 is the first data record after the header. Set a first and last row or untick individual rows to omit them. A missing mapped cell or unrenderable barcode identifies the affected row.
4. Choose **Add _n_ labels to queue**. The queue receives the included rows in their original order after the whole selection renders successfully.
5. Leave **Remember these matches** on to reuse named columns with the same template and headers, including when the columns are rearranged. Give selected columns unique names to remember them. The Mac stores column matches without storing the cell contents.

To print from the same sheet again and again without repeating labels, choose **Add to Queue → Re-usable spreadsheet job…** or **Track as Reusable Job…** in this review. A job remembers a key column and what was printed for each key, and a newer sheet then proposes only what is new, changed or short. See [Re-usable spreadsheet jobs](SPREADSHEET-JOBS.md).

## Where the logic lives

Selection, hit testing, snapping, undo and the rest are in `SupvanLabels/TemplateEditor.swift` and tested on Linux (`EditorTests`). `SupvanLabels/LabelBatch.swift` prepares and renders spreadsheet ranges (`LabelBatchTests`). The designer and batch review use these types from SwiftUI.

## Draft a label from a description

Open **Describe a Label…** at the top of the workspace. Try `A framed label reading “Spare keys” with “Drawer 2” below and a QR code for “bin:07”.` A single unquoted title also works, for example `Make a label that says Cable kit`, or choose **Bilingual pantry** under **More examples**. With Apple Intelligence available, ordinary phrasing such as `Make a label for Spare keys with a subtitle Drawer 2 and a QR code for bin:07` also works. Quotes are the most precise option and work on every supported Mac. When an existing label is open, **Use Open Label’s Facts** loads its literal title, subtitle, date field, QR payload, catalogue icon and embedded artwork directly for comparison.

Choose **Create Draft** to see visually comparable on-device layout alternatives rendered through the local 1-bit renderer at the current label dimensions. Every alternative preserves your locked literal title, subtitle, date field (format, offset and reminder), exact QR payload bytes and selected artwork with no fabricated substitutions. When the locked data fits cleanly without clipping or scan warnings, the comparison also offers a **Bilingual Pair** (equal height and shared Atkinson Hyperlegible font size with a 1-dot divider) and distance-based large-text presets (**Arm’s Length** and **Shelf Glance**). Each alternative reports measured dot and millimetre heights from the actual rendered bitmap font, actual QR/barcode scan preflight warnings (including Apple Vision raw and simulated thermal bloom checks on macOS), and a clear reminder that reading distance is approximate and depends on eyesight, lighting, tape finish and burn density. Presets that cannot fit the locked data on the current tape length are omitted and explained rather than silently altering your content.

To revise the draft, enter a change such as `Change the subtitle to “Shelf B”`, `Add today’s date` or `Remove the border`, then choose **Revise**, or edit the Title, Subtitle, QR data, Date, Artwork, Border and alignment controls directly.

Choose **Keep Current** (or **Cancel**) to leave an existing design unchanged. **Use Alternative** applies the chosen layout to a blank label, and **Replace Layers** replaces an existing design in one undo step (Command-Z restores the previous layers, and reopening **Describe a Label…** reflects the current design). All layers remain editable in the designer. Use **Add to Queue** when ready.

### Ideas from loose words or a photo

Type what you are labelling in your own words, without quotes: `smoked paprika, opened today`, `batteries in the hall cupboard`, `chicken soup, use within 3 days` or `laptop, serial C02XK1ABJG5H`. **Create Draft** shows up to five ideas, each with the exact dots, what it contains and how tall the title prints (`Text 2.4 mm`). Ideas include an everyday label, a dated or use-by label, where it lives, an allergen flag, an asset tag, icon and name, large print and a shorter title. Ideas whose title prints under 2 mm, or that clip, sort last. Pick one to open the usual layout comparison; **Back to Ideas** returns to the list. Nothing is applied or queued from a card.

**Photo…**, dropping an image on the sheet, or **Edit → Import from iPhone** (Continuity Camera) reads a photo on this Mac with Apple Vision: printed text, object classes and any QR or barcode. The largest printed line usually becomes the title. Type a few words as well to steer it. With Apple Intelligence available, the on-device model adds up to three proposals; each is checked against the icon catalogue and the printer font before it is shown. No photo or text leaves the Mac.

The same reading is shared with MCP clients as `suggest_label_ideas` ([MCP](MCP.md#suggest-label-ideas)).

All drafting happens on the Mac. On a compatible Mac, Apple’s on-device Foundation Models framework can identify verbatim text and QR data, and suggest a border and text alignment. The built-in layout interpreter and alternative generator also work on macOS 14 and when Apple Intelligence is unavailable.

### Scoped draft editing (non-destructive)

To adjust selected layers on an existing design without replacing unrelated layers (such as QR codes, icons, dates or embedded images), click **Edit Selection** in the Designer toolbar or selected-layer inspector:

- **Step Edit**: resize text, move or nudge layers in dots or millimetres, snap to printable edges, or enter a scoped instruction such as `resize text to 32 and move right 8 dots`. Review the live 1-bit preview and pending change list, then choose **Apply Changes** to commit in a single undoable step.
- **Layout Alternatives**: compare on-device layout alternatives for the current label inside the same compact sheet while keeping locked literal text, dates, QR payloads, barcodes and selected artwork verbatim. Leave **Lock unselected layer positions** checked to vary only the selected layers in place (leaving every unselected layer at its exact coordinates), or uncheck it to reflow the whole printable area into Framed Centred, High-Contrast, Bilingual Pair or distance-based large-text presets when the data fits. Every option shows measured dot heights, approximate read-distance wording and actual scan preflight warnings. Choose **Keep Current** to leave the design untouched, or **Apply Alternative** to commit in a single undoable step (Command-Z restores the prior layout and selection, and reopening **Edit Selection** reflects the updated label).

To illustrate a draft, ask for `a cat icon` or `an icon of a turtle`. For example, `Make a label for Spare keys with a cat icon` works offline. **Choose Icon** searches the bundled Lucide catalogue. Select a different icon or choose **Remove** to update the preview. The designer creates a separate, editable icon layer at its native dot size and reserves clear space for any QR code.

## Numbered labels

Choose **Numbered storage** in the template gallery for a 45 mm bin or box label. In the Designer, open **Add to Queue → Numbered series…**, choose the field to number, enter the first value and select a count from 1 to 200. Starting at `BIN-001` with a count of six produces `BIN-001` through `BIN-006` and estimates 270 mm of continuous tape. Use **Last** to check the longest identifier before queueing.

To number your own design, use the same field (for example `{{number}}`) in any text, QR or barcode layers that should change together. The trailing digits increment and keep their original minimum width. Every other field keeps its Designer value. The queue receives one copy of each identifier, in order, ready for the usual cut and print controls.

## Scan proof

Choose **Scan Proof** in the Designer toolbar to inspect QR codes and Code 128 barcodes on the exact post-layout printed dots for the active printer profile. The popover checks 4-module QR and 10-module Code 128 quiet zones (including rotated 90°, 180° and 270° codes), edge clipping, overlapping ink and 1-dot thermal risk, and runs Apple Vision on both the raw printed dots and a simulated thermal bloom copy. It reports expected versus decoded payloads alongside explicit limitations (bloom is an approximation; physical tape contrast, burn density and camera optics still affect real-world reads).

## Scan back (local printed-strip check)

Choose **Scan Back** in the Designer toolbar (or **Printer → Scan Back**) to compare a local photo of a printed label or calibration strip against its reference dots. File import works strictly from local PNG, JPEG, HEIC or TIFF images with no camera or background permissions required.

1. Select the **55 mm Guided Reference Strip**, the **Current Design**, or **Load Target…** to open a previously exported Scan Back target (`.json`), Designer template (`.json`) or 1-bit reference `.png`.
2. To print the 55 mm Guided Reference Strip (which includes 8-dot edge staircases on all four sides, interior registration fiducials, solid ink and clean paper contrast patches, 1-dot and 2-dot line-pair bars, a 20 mm physical scale bar and two synthetic QR codes), choose **Stage Strip in Queue**. The strip enters the normal print queue for explicit approval and never prints automatically.
3. Choose **Import Photo…** (or drop an image file onto the photo pane). Apple Vision detects the strip and applies perspective correction automatically; switch to **Manual Corners** to drag the TL, TR, BR and BL handles whenever lighting, glare or background contrast prevents automatic detection.
For a hand-cut label, Scan Back can also align distinct words across two or more lines. Recognition runs on the Mac. If the text lines up but the printed dots are unclear, the app asks for a flatter photo. Recognised words are excluded from the exported report.

4. Review **Measured (From Photo)** results separately from **Suggested (Not Applied to Hardware)** guidance. Scan Back reports edge clipping, optical contrast, sharpness/blur, and decoded QR/Code 128 matches or payload mismatches with confidence levels and explicit limits. It never writes an uncalibrated density or alignment setting to printer hardware or stock presets.
5. Export a **Portable Unit Report** (`.md` or `.json`) to share per-unit bring-up or comparison data. Portable reports exclude Bluetooth peripheral UUIDs, roll chip IDs, local file paths and non-synthetic label payloads.

### Compare several strips on a flatbed

1. Mount white strips flat on matte black paper with space between them. For clear tape use the intended surface colour. Add a separate metric scale if you want to check physical dimensions.
2. Put the page face down on the glass. Scan at 600 dpi, 100% scale, in greyscale or colour. Choose TIFF and switch off sharpening, background removal and automatic contrast where available. Keep these settings the same across trials.
3. Choose **Open Scan Sheet…** in Scan Back and open the TIFF or PNG. Select the page for a multipage TIFF. Move and resize the box around one strip, select the corresponding reference, then choose **Analyse selected strip**. The overview is reduced for display. The analysis uses the original pixels in the box.
4. Choose **Keep result for comparison**, or export a portable report for a lasting record. Move the box to the next sample and repeat. Change one print setting between samples and mark the setting beside each strip. The comparison stays in this window for the open sheet.

## Batch contact sheet

In Queue, choose **Contact Sheet…** below the pending list to preview a numbered contact sheet of all waiting labels with identifiers, copy counts, cut/die-cut boundaries, estimated tape and tracked roll usage. Large queues paginate automatically at up to 24 labels per page while keeping every pending label in the full manifest so none are silently omitted. You can export the active page as a 1-bit PNG.

## Fill and print without editing

To let someone change the words on a saved template while its layout stays locked, use **File → Fill and Print Form…** (or **Templates → Fill and Print Form…** here). Operators fill the named fields, review the exact dots and copies, and add one label to the queue; the template is never changed. **Edit Original in Designer…** is the route back here. [docs/FORM-STATION.md](FORM-STATION.md) also covers patch panel strips (**Templates → Patch Panel Strip…**).

## Household kits

Open **File → Household Kits…**, the menu bar extra, or **Add to Queue → Household kits…** in the Designer to stage matched multi-label kits using the standard queue and tape estimate:

- **Cable Pairs**: generates two 70 mm two-sided wrap flags per cable (`End A → End B` and `End B → End A`), with inverted emphasis on the local end and mirrored destination text, staged in paired order.
- **Spice Rack**: locks every jar label to one shared font size so short and long names align across the rack, with optional frame, inverted pill and uppercase styles.
- **Breaker Panel**: generates left/right alternating two-column switch labels with a locked title font size and inverted circuit number badges.

## Nested strip layouts (opt-in)

In Queue, choose **Nested Strip…** beside **Contact Sheet…** (or open it from the Batch Contact Sheet footer or **Pack as Strip…** inside **Household Kits…**) to combine compatible continuous-tape labels onto one or more bounded physical strips with printable cut marks and feed-direction markers. Default separate-label queueing is unchanged.

- **Two-up rows** stacks two native-dot lanes across the 96-dot head separated by a horizontal centre slit channel (`42` dots per lane max on `eSeries` and `39` dots per lane max on `g15` at the default 4-dot cut clearance) and vertical cross-cuts between columns. **Single-row strip** keeps the full printable band (`94` rows on `eSeries`, `88` on `g15`) with vertical cross-cuts.
- **1:1 native dots, never scaled**: imported photos and oversized labels are never resampled or cropped to force a fit; any label exceeding the lane or strip limit is refused with an explicit reason. Enable **90° rotation** to rotate narrow upright labels 90° clockwise dot-for-dot when they fit rotated.
- **QR quiet zones and decode**: QR and Code 128 quiet zones (`4` modules for QR, `10` modules for Code 128) are checked on the emitted post-edge-loss raster and verified with Apple Vision on each cut-out slot. Any code whose quiet zone is compromised or fails to decode is refused.
- **Die-cut restriction**: nested strips require continuous tape because die-cut rolls have pre-cut gaps and fixed boundaries. Selecting die-cut stock or including a die-cut label blocks staging with a clear notice.
- **Accessible feed-direction markers and cut order**: an optional leading tab prints a solid `TOP` corner triangle, a left-pointing `FEED` arrow (`x = 0` exits the printer first), and a distinct cut pattern (`· · ·` lengthwise centre slit before `— —` vertical cross-cuts) strictly inside printable bounds.
- **Exact tape comparison and explicit staging**: compare exact `QueuePlan` separate-print millimetres against strip millimetres alongside profile `edgeLoss` dot counts and cut/marker overhead. Choosing **Stage Strip in Queue** places continuous strip row(s) into the normal print/cut queue without printing automatically; packed source rows can be marked skipped non-destructively so originals stay recoverable.

## Editing and comparing a design

Use the **Label** inspector for stock, dimensions and field values. **Layers** lists the stack from front to back and shows controls for the selection. With the canvas focused, press **]** for the next layer or **[** for the previous one. Arrow keys move the selection by one dot, or one millimetre with Shift. Layer rows expose their type, contents, position and size to VoiceOver. Hatched bands mark the printer’s unprintable area.

Switch the canvas to **Compare** to inspect the original and current artwork at the same scale. Separate added-ink and removed-ink proofs include changes beyond the end of a shortened label. Saving establishes the new comparison baseline. When the most recent physical print in History includes a complete stored page, choose **Compare with → Last print** to compare the current layout with the dots sent for that label. Short artwork is centred on its full tape page for this comparison.

## Recover a stopped batch

If a copy starts and the printer stops responding, the Queue row asks you to count the usable copies from that run. Enter the count and choose **Keep … in queue** or **Mark complete**. A restart preserves the review and the remaining quantity. Resuming is a separate print action. The roll ledger and History retain the printer-confirmed counts.
