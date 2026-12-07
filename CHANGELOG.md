# Changelog

All notable changes are listed here. Format: [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).
Versioning: [SemVer](https://semver.org/).

## [Unreleased]

### Added

- Label requests. Choose an optional folder, run the new **Preview Label** and **Request a Label** Shortcuts actions, or open a `.supvanrequest` file, and each request waits in **Label Requests…** (File menu, Queue More Actions, menu bar, Queue banner) with its exact proof. **Add to Queue** stages that proof and **Decline** keeps a record; neither prints, and a file that is opened, copied, edited or sent again cannot start a print. Requests are checked and de-duplicated by one durable ledger across restarts. Files are read with bounds, never through links, only once they have stopped changing, and only inside the folder; the app writes proofs back only to a `Proofs` folder inside it, and no network listener is involved. `make app` packages the Shortcuts actions when Xcode is installed. [Label requests](docs/LABEL-REQUESTS.md)
- **Fill and Print Form** (File → Fill and Print Form…, the menu bar extra, the Designer's Templates menu and the template library): fill the named fields of a saved template with its layout locked, review the exact dots and copies, then add one label to the queue. It blocks empty fields, QR codes and barcodes that would not scan, and copies outside 1 to 99, never changes the template, and routes to the Designer to edit the original. New `fill_template_form` MCP tool shares the same review. [docs/FORM-STATION.md](docs/FORM-STATION.md)
- **Patch panel strips**: a graduated strip from your port count, spacing and printable width, with exact divider columns, a geometry check and one named field per port. New `build_patch_panel_strip` MCP tool. Feed accuracy over a long strip is unverified on hardware.
- Starters for the household and a small studio: `pantry-jar`, `radio-unit-tag` and a 12-port `patch-panel-strip`.

- A **Household** workspace page: a searchable catalogue of household objects (room, location, name, notes) with stable local item codes. A label's QR holds only `supvanprint://item/<code>`, which opens the record in the app, so moving an item keeps the existing QR. Stage a label or, after confirmation, a replacement; plan an optional next maintenance date and confirm before recording maintenance or a renewal; export and import the catalogue as a local file that never overwrites. Unknown, removed, malformed and out-of-date scans are reported. Two read-only MCP tools, `search_household_catalogue` and `lookup_household_item`, return no notes. No notifications are sent. [Household catalogue](docs/HOUSEHOLD.md)
- Back up and restore your library. **Templates → Export Library Backup…** saves My Templates, their tags and pins, your pixel stamps and the artwork embedded in them to one versioned JSON file with no paths or other personal data. **Restore from Backup…** checks the file, previews what would be new, already there or different, and adds only the items you choose; a clash keeps both as “Name (imported)”, and restoring the same file twice adds nothing. See docs/LIBRARY-BACKUP.md.
- A local, preview-only label service (`supvan-preview`) that listens on 127.0.0.1 or ::1 only. Assistants can render exact proofs and stage jobs over Streamable HTTP MCP; the Mac claims and prints a job only after a person approves its proof. It also offers one-time, expiring proof and handoff links. See docs/PREVIEW-SERVICE.md.
- Save named stock presets with a density for a roll's chip ID or a stock size. The app applies a preset only when the printer reports exactly that roll, and otherwise leaves your settings manual. Choose one from Print Settings or the menu bar.
- Keep a local tape drawer on the Printer page: individually named rolls, including two untagged rolls of identical stock, each with its own balance, an optional purchase price, the facts behind its balance (who set it, how and when) and optional material notes with their conditions. Changing roll moves the balance in the print ledger without a second deduction. Job cost and roll shortage appear only from numbers you entered. [Tape drawer](docs/STOCK-DRAWER.md)
- Turn on sound cues for hands-free printing: a chime when a printed label is ready to cut, and optionally spoken cut prompts, faults and batch results. Ending or cancelling a batch silences them.
- Opt in a date layer to an expiry reminder. One local notification is set when the label prints, opens the label in History, and is not repeated by reprints. Change or cancel it in Printer or History.
- Draw pixel stamps in the Designer (Add Layer → Stamp…). Pencil, eraser, line and rectangle tools, mirroring, a 1-dot speckle cleaner and undo; save stamps to a personal library and insert them as embedded 1:1 image layers.
- Add decorative frames (Add Layer → Frame): rounded, double line, apothecary notch, dashed cut guide, corner brackets and corner flourish. A frame can follow the label length and is sized inside the printable area. New `frame` template element.
- Check a label at actual size and on simulated tape with **Proof** in the Designer toolbar (Command-0). Actual size uses the size macOS reports for the display, labelled unverified, or your own calibration against a bank card or ruler, saved per display and resolution. Paper looks (white, clear over light or dark, yellow, pastel) are approximate visual aids and never change the printed dots. [Proof](docs/DESIGNER.md#proof-actual-size-and-tape-look)
- Choose the **Hyperlegible (Atkinson)** typeface for a text layer, with distinct 0/O and 1/l/I and Latin Extended-A letters (SIL OFL 1.1). Saved labels without a typeface keep using Inter.
- Text with characters a bundled font lacks now warns instead of silently printing `?`, and decomposed accents (e + combining acute) use the precomposed glyph.
- **Add Layer → Text as Artwork…** draws accented, Japanese, Chinese, Korean, Arabic, Hebrew and other text the Mac can shape as an image layer of embedded dots. It reports the fonts used and any characters no installed font covers. It does not claim coverage of every language. [Typefaces and other scripts](docs/DESIGNER.md#typefaces-and-other-scripts)

- Print one sample from a batch and check its fit. Each confirmed sample counts towards the requested copies.
- Choose from six original household pictograms in the Designer and described labels. MCP can browse icon collections and return text-only matches.

- Create a numbered series in the Designer or through MCP. The new Numbered storage starter makes 45 mm bin and box labels.

- Reprint a confirmed MCP label from History or Reprint Last, and search History by source.

- Describe household labels in the Designer or from an MCP client using the server bundled with the Mac app.

- Map a spreadsheet quantity column and review the label count and estimated tape before queueing.

- Map spreadsheet columns to label fields, preview individual rows, omit rows and remember named column matches for later imports.
- Save a named, re-usable spreadsheet job with a stable key column. Import a newer copy of the sheet to compare added, changed, unchanged and removed rows and quantity differences, and queue only what is missing: a quantity that goes from 6 to 8 proposes 2, but only once six are confirmed or marked printed. Queued, interrupted and unconfirmed labels are never reprinted silently, and renamed columns, missing or repeated keys and bad quantities explain what to fix. See docs/SPREADSHEET-JOBS.md.
- Add a date layer with a local date, optional time and calendar-day offset. Reprinting uses the artwork approved for the original label.
- Reprint the last label or an individual saved print directly from Queue or History.
- Inspect printer and Bluetooth values, set a starting roll balance and track confirmed prints from the Mac app, CLI and MCP server in the Printer workspace.
- Queue, Designer and History share one Mac window. Switch between them while keeping the current design, and open Describe a Label from any page.
- Editable storage, cable and inventory QR examples help start a label description.
- Batch results show how many labels finished and which label to inspect after an interruption.
- The Designer offers to save layout and field edits before switching labels.
- Search Print History for an individual label and choose how many copies to add to the queue. New history entries keep the printed page, length and tape type.
- Fit the entire label to the Designer window or select a fixed zoom. Inspector coordinate fields identify each axis.
- Browse waiting and printed rows separately. The print workspace centres the selected proof and keeps print settings, image adjustments and printer maintenance in their own controls.
- Turn any editable label element or a selection of layers left or right by 90° in the designer. Templates save the orientation, with the same dots in previews and queued labels. [Label designer](docs/DESIGNER.md)
- Prepare high-resolution photos and illustrations at a chosen physical height, proof a batch in the Mac app, or export native PNGs with `e11print prepare`. [Artwork guide](docs/ARTWORK.md).
- Template tape preflight in the app. Queue rows and reprints retain their tape requirement. The app blocks a mismatched batch and lets you recheck the tape after changing the roll.
- Preview look: **Ink** (default) draws labels with smoothed edges, as the tape looks; **Dots** shows every dot as a square. Applies to the main preview, designer, Quick Label and Printer Setup, and fixes the uneven, grainy dots at non-whole zoom factors. Screen only: what prints is unchanged.
- First E11 hardware bring-up ([ADR 0004](docs/adr/0004-e11-bring-up-results.md)): e-series confirmed as the default. `ProtocolProfile.edgeLoss` and printable-area warnings for the top 2 rows and the label ends that did not print. Five starter templates moved 2 dots in from the edge.
- `SupvanCore`: pure-Swift protocol, LZMA encoder (port of the vendor-patched LZMA-JS) and decoder, both print profiles, simulated printer.
- Golden tests: all 30 E11 scenarios from khromov/supvan-katasymbol-printer-web-ui match byte for byte.
- `SupvanMac`: CoreBluetooth transport, PNG loader (hard threshold, no resampling), frame log.
- `e11print` CLI: `scan`, `status`, `test-pattern`, print a file or folder, `--simulate`.
- E12 (experimental): `E12Driver` and `E12` encoder in `SupvanCore`, ported from khromov `families/e12.ts`. Print buffers match the supvan-e12 digests 4/4; status and tape replies captured from a real E12 parse; whole jobs run on the simulated printer. Not wired into the CLI or app yet; no E12 hardware run.
- `supvan-mcp` (experimental): zero-dependency MCP server over stdio with `printer_status`, `preview_label`, `print_labels`, `test_pattern` and `confirm_print`. Printing always takes two calls (stage, then confirm). ADR 0002, docs/MCP.md.
- `SupvanLabels`: label templates (versioned JSON: text, box, line, Code 128 barcode, `{{field}}` placeholders), a deterministic 1-bit renderer with fit-to-box text and wrap, Inter-derived bitmap fonts in 11 sizes (no anti-aliasing, identical on macOS and Linux), and an RFC 4180 CSV reader for one-label-per-row printing. docs/TEMPLATES.md.
- QR codes: `QRCode` (port of Nayuki's QR Code generator, all versions and error-correction levels; matches the reference on 6 golden vectors) and a `qr` template element with whole-dot modules.
- Template printing: `e11print --template t.json --data rows.csv` (and `--field k=v`), `e11print render` writes PNG previews without touching the printer; `preview_label` and `print_labels` in the MCP server take `template`/`template_json` with `data`, `records` or `fields`. `PNG` moved to `SupvanLabels`.
- Starter templates: 13 bundled layouts (asset tags with QR or barcode, cable flag, bin label, gear, return address, Wi-Fi QR, link QR, die-cut 40 x 12, food date, caution, folder tab, name tag), each with sample values and a gallery preview. `e11print templates`, MCP `list_templates`, and template ids accepted wherever a template path is. Templates gain optional `summary`, `tape` and `sample`.
- Excel: `--data` and MCP `data` read `.xlsx` (and `.tsv`), with `--sheet`/`sheet`. Zero-dependency reader (raw DEFLATE, ZIP, a small XML tokenizer): shared and inline strings, cached formula values, dates as ISO 8601 including the 1904 system. Checked against zlib at levels 0, 1 and 9 and against openpyxl and hand-built workbooks.
- Icons: 2,506 Lucide icons (ISC) as 1-bit bitmaps at 16 to 88 dots, a template `icon` element (name can be a `{{field}}`), search by name and tag (`e11print icons <words>`, MCP `search_icons` with a preview sheet), and an `icon-label` starter. docs/ICONS.md.
- Brand marks: 3,263 Simple Icons logos (CC0 entries only) as `brands:<slug>`, searchable with the icons by brand name and alias, with a trademark note wherever they are offered. TRADEMARKS.md.
- Label designer in the app: true-dot canvas with the unprintable dots tinted, drag with 1-dot or 1 mm snap, arrow-key nudge, undo/redo, layers, inspector, searchable icon picker, open/save template JSON, starters, and add one label or a CSV/Excel batch to the print queue. Editing logic is `TemplateEditor` in SupvanLabels, tested on Linux. docs/DESIGNER.md.
- Designer image layers embed editable monochrome artwork in template JSON. Each source pixel occupies one printer dot, and the renderer warns when ink extends past the label. [Label designer](docs/DESIGNER.md)
- Quick Label: Option-Command-L opens a floating panel from any app; type a line, the label sizes itself (largest face that fits, length in whole mm), Return prints, Up/Down recall the last ten. Menu bar extra with printer, battery, tape, Quick Label, Reprint Last and Feed. `e11print quick "text" [--icon name]` uses the same layout (`QuickLabel` in SupvanLabels). docs/QUICK-LABEL.md.
- Preview polish (#30, part): the label drawn as tape on the window's under-page background (dark mode follows the system), rounded corners on die-cut tape, a hover readout of the dot and millimetre under the pointer, and VoiceOver labels for the preview and queue rows (name, length, copies, state).
- macOS integration (#25, part): Services > Print as Label for selected text, `supvanprint://` links (quick, designer, setup) for Shortcuts and scripts, and Open With / Dock drop for images and template JSON. Every path opens a preview; no link prints. `AppLink` in SupvanLabels. docs/INTEGRATIONS.md.
- Queue v2 (#27, part): drag to reorder, copies per item (row stepper or context menu; the toolbar value is the default), skip or include, retry failed, print again, pause after the current label, and a running total of labels, tape in mm and time left from measured print speed (`QueuePlan` in SupvanLabels). The queue survives a restart (files are re-read, so the current threshold and their edits apply; app-made labels keep their dots), and the History menu reprints any of the last 30 batches (`QueueStore`, Application Support/SupvanMac).
- Image import tools (#26, ADR 0003): per-item, opt-in crop to ink, thicken by 1 dot, invert, and whole-number scale 1x to 4x with a Fit height shortcut, all on the 1-bit bitmap after the threshold. Imports with no edits print 1:1 as before. Paste (Command-V or the toolbar) takes an image or text; text becomes a Quick Label.
- Printer Setup in the app (first launch, or the app menu): Bluetooth permission, scan and connect, status and battery check, profile choice, the 50 mm test pattern, a checklist for reading the strip with illustrations of mirrored, clipped and offset prints, and a prefilled GitHub bring-up report (frame log copied to the clipboard; nothing is sent until you submit). `BringUp` in SupvanLabels; its checks are tested against the issue form.
- `contact-qr` starter: a MECARD QR with name, phone and email (15 starters).
- ROADMAP.md: milestones M0 to M6, with hardware validation as the gate.
- `Family.Support.experimental` for drivers checked only against reference vectors.
- `SupvanPrintApp`: SwiftUI app with queue, true-dot preview, remembered settings, debug panel.

### Fixed
- A packaged app or a copied CLI would crash loading fonts, templates or icons: SwiftPM's `Bundle.module` only looks at the bundle root (where codesign forbids extra files) and the build directory. Resources now ship in `Contents/Resources` and `SupvanLabels` looks there first. CI checks the bundle, `codesign --verify --strict`, and runs `SupvanPrint --self-test` with the build directory hidden.
- The "first and last dot are not printed" warning fired for every full-width image, including every template, even with nothing there. It now fires only when ink falls in the dropped columns (or, on g15, the dropped rows). Five starters had a 1-dot border in the dropped column; they are inset by one dot.
- `e11print` frame log was always empty: `FrameLogFile.logger` held its file weakly, so the CLI's log file was freed as soon as the channel was built. The logger now keeps the file alive.
- Frame log file names use the local date, not the UTC date.
- `BLETransport.write` reads the peripheral and characteristic on the Bluetooth queue; CoreBluetooth Sendable warnings suppressed with `@preconcurrency`.
- App target failed to compile on Xcode 16.4 / Swift 6.1 (CI `macos-15`): nested ternary in the preview renderer mis-inferred as `Bool?`.
- App bundle version is `0.1.0` (or the latest `v*` tag) with the commit count as the build number and the short hash in `SupvanGitCommit`, instead of a bare commit hash.
