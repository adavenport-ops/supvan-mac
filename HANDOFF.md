# Handoff

Current entry point for whoever picks this up next, human or agent. Update the
status section at the end of each working session.

## Parked (2026-12-07)

The project is parked. The last session made Describe a Label suggest ideas instead of demanding quotes (PR #117 and its follow-up).

- **Label ideas.** `SupvanLabels/LabelIdeas.swift` reads loose words, or a photo's printed text, object classes and codes, into one `LabelIntent` across 20 everyday families. Recipes return up to five rendered ideas with the printed title height; small or clipped ideas sort last. Describe a Label shows them as cards, with **Photo…**, drag and drop and Continuity Camera read on the Mac by Vision (`SupvanMac/PhotoLabelReader.swift`). Apple's on-device model adds checked proposals when available. MCP clients get the same ideas from `suggest_label_ideas`. Quoted text keeps the verbatim interpreter. [Designer guide](docs/DESIGNER.md#ideas-from-loose-words-or-a-photo) · [MCP](docs/MCP.md#suggest-label-ideas)
- **Siri and Shortcuts.** Suggest Label Ideas and Describe a Label actions with Siri phrases, Services > Label Ideas, and `supvanprint://describe`. None queues or prints. [Integrations](docs/INTEGRATIONS.md#siri-and-shortcuts-actions)
- **Issues.** Closed as shipped: #5, #8, #11, #13. #9 closed as superseded by the reviewed request folder. #10 and #16 retitled to their remaining scope.
- **Printable area (E11).** `e11print reference-strip` prints the 55 mm edge reference strip; [Fine-tune the printable area](docs/HARDWARE-TEST.md#fine-tune-the-printable-area) explains the count. The 2026-12-07 600 dpi scan confirmed e-series `EdgeLoss` top 2, bottom 0, leading 2, trailing 1, with the top seen at 3 once ([ADR 0004 addendum](docs/adr/0004-e11-bring-up-results.md#addendum-2026-12-07-600-dpi-scan-of-the-reference-strip)). Open: the top varies 2-3 rows and prints measure about 2.5% long along the tape; a second scan, ideally on another roll, decides both. Scans reach the Mac through the Scans SMB share; the Ricoh MP C4503 has no network scan to Mac.
- **Not verified.** The FoundationModels code (`LabelIdeaAdvisor` in `DescribeLabelView.swift`) builds only with the macOS 26 SDK or later. It compiled on the maintainer's Mac (Xcode 27.1), but CI (Xcode 16.4) skips it and nobody has run it with Apple Intelligence on. Photo ideas have not been tried on real packaging.

When it unparks, in order:

1. In the installed app, try ideas with Apple Intelligence on and off, and with a few pantry, workshop and cable photos. Tune the category terms from what misses.
2. Recipes for the remaining label types: moving box with numbered series, cable wrap, breaker map, paint tin, first-aid kit, road case and set list strip.
3. A Household "track this item" idea that creates the record and puts its `supvanprint://item/<code>` QR on the label.
4. The hardware work in section 2.

## Main workspace, printer research and platform boundary

**Queue → Create labels** starts from a description or a pasted list. Preview the exact dots and estimated tape, add the reviewed selection, then print from the Queue. The draft renderer now lives in `SupvanLabels` so it can run without SwiftUI or Bluetooth. [Help](docs/HELP.md) · [Figma workspace](https://www.figma.com/design/XnmDwqqsUZ0mCOpKmYp4aM?node-id=4-108)

**Printer Help** beside connection controls and in the family catalogue opens the corresponding offline documentation and vendor links. The public research brief grades observations by hardware verification, reference vectors, upstream evidence and identification only. [Printer help](docs/PRINTER-SUPPORT.md) · [Research brief](docs/PRINTER-RESEARCH.md) · [Cross-platform architecture](docs/PLATFORM-ARCHITECTURE.md)

## Everyday projects and current workflows

**Household → Start on Phone** opens a temporary local browser editor for one set. The Mac displays the same PNGs at approval, then stages the original dots in Queue. The local HTTP phone session is separate from the loopback MCP. [Phone projects](docs/PHONE-PROJECT.md)

Start in Household with a project such as “desk cables”. The single-name wire flag takes one field and renders it on both faces. Quick Label suggests a named pictogram for matching text. **Make a Label Set** takes one item per line, provides editable proofs and quantities, flags matching names, and estimates total tape. Use `build_project_label_set` from either MCP transport. The same catalogue powers `suggest_label_project` over stdio and the local HTTP MCP. [Household research plan](https://github.com/adavenport-ops/supvan-mac/issues/109)

Queue offers optional nested strips, scanned photo and table capture, a reviewed request inbox and phone capture manifests. Fill and Print keeps template geometry locked. The stock drawer tracks individual rolls. Job Sheet in History exports known counts, their sources and any uncertainty. Private session jobs stay out of the export. Designer alternatives can reuse the current artwork and locked content. [Label requests](docs/LABEL-REQUESTS.md) · [Phone capture](docs/MOBILE-CAPTURE.md) · [Job sheets](docs/JOB-SHEET.md)

Physical flatbed comparison is deferred until the owner wants a trial. Public hosting, direct mobile BLE and additional printer families remain separate qualification work. [Ricoh trial](https://github.com/adavenport-ops/supvan-mac/issues/110)

## Designer, stock and proof approvals

Designer includes pixel stamps, responsive frames, a tagged template library, actual-size display calibration and simulated tape finishes. Stock presets remember the preview finish. Atkinson Hyperlegible uses bundled bitmap sizes. Text Artwork captures shaped text as editable-position artwork with portable embedded dots. The scan check reports decoding and quiet-zone results. Queue can preview a whole batch as a paginated contact sheet. [Designer guide](docs/DESIGNER.md)

The installed app includes both MCP executables. The optional preview service runs on loopback. Its proof links open a pending item in Printer for approval. Simulator receipts are recorded separately from physical output. [Local preview](docs/PREVIEW-SERVICE.md) · [Mac approval and Bluetooth handover](docs/BRIDGE-AND-HANDOVER.md)

## Designer workspace

Label settings and the layer stack have separate inspector tabs. The canvas supports keyboard layer traversal, hatched printer margins, and an original-versus-current comparison that counts added and removed ink. Compare uses the latest successful save or the initially opened artwork as its baseline.

## Household labels and MCP

Describe a Label includes pantry, linen and workshop examples. The signed Mac app includes the stdio MCP helper and shows its configuration on the Printer page. Physical MCP jobs share the Mac app’s History and Reprint Last, including confirmed copies from a partially completed job. Both preview and staging accept a description. [Client setup](docs/MCP.md)

Queue offers **Print One Sample** when at least two copies are pending. Both wire profiles use the regular queue runner and keep the balance ready for a separate print. The shared icon catalogue includes sixteen household pictograms. Describe a Label and MCP use the same assets.

## Numbered labels

Designer and MCP use the same numbered series renderer. Each identifier has its own artwork and queue entry. The 45 mm Numbered storage starter uses one field. Asset tags can use the same identifier in text and a QR or barcode layer. [Designer guide](docs/DESIGNER.md#numbered-labels)

MCP PNG proofs use one-bit greyscale. On the 45 mm Red lentils test label, the 720 × 192 proof went from 138,510 to 17,540 bytes with identical decoded pixels.

## Spreadsheet batch review

The Designer's spreadsheet importer supports column matching, reuse after column reordering, per-row print proofs and individual exclusions. An optional quantity column supplies per-row copies, with a live label count and tape estimate. The queue receives a complete rendered selection in source order. See [spreadsheet batches](docs/DESIGNER.md#spreadsheet-batches).

## Printer workspace and repeat printing

The Printer page exposes read-only Bluetooth diagnostics, local print defaults, a searchable family catalogue and roll tracking. Updated CLI and MCP binaries contribute to the same per-user usage ledger. Queue and History can reprint one saved label independently of other pending rows. For stock calibration, transport differences, current limits and the next hardware trials, see [Printer capabilities](docs/PRINTER-CAPABILITIES.md) and [ADR 0006](docs/adr/0006-printer-diagnostics-and-stock.md).

## Household and repeat jobs

The full review is in [the product roadmap](docs/PRODUCT-ROADMAP.md). [Household](docs/HOUSEHOLD.md) records keep the same QR link after a move. [Library backup](docs/LIBRARY-BACKUP.md) previews conflicts and supports keeping both versions. [Spreadsheet Jobs](docs/SPREADSHEET-JOBS.md) compares repeat imports against confirmed or manually accounted-for quantities.

Designer includes Edit, Proof and Compare in the same workspace. For a photographed print, use Scan Back to compare its artwork with a reference. On the original curved E11 sample, the app could align words but could not establish reliable dot-level measurements. A flat guided reference strip on each stock is still needed to qualify optical calibration.

## 0. Project status (2026-12-06)

- **CI:** green on macOS 15 (Xcode 16.4) and Linux on every merge.
  - The macOS job builds, tests, bundles and codesign-verifies the app, then runs `SupvanPrint --self-test`.
  - Linux runs 88 tests, including 30/30 golden E11 scenarios byte for byte.
- **Built and merged:**
  - CLI and MCP server.
  - Templates: 17 starters, CSV/TSV/XLSX, QR, Code 128.
  - Icons: Lucide and CC0 Simple Icons.
  - Designer.
  - Quick Label (Option-Command-L) and the menu bar extra.
  - First-run Printer Setup.
  - Opt-in image edits (ADR 0003).
  - Queue v2, with a saved queue and History.
  - Services, `supvanprint://` links, Open With.
  - Preview polish.
- **Mac workspace review:** Queue, Designer and History share the main window. Within Queue, Printed shows completed rows. History searches all retained batches and can stage selected labels with individual quantities. The designer offers to save edits when switching labels and fits an entire label to its canvas, and the queue preview puts print settings and image adjustments behind labelled controls. Native snapshots cover the main window and designer at their minimum widths, History, Quick Label, the menu-bar panel and the setup wizard in light and dark appearances. End-to-end Services and physical die-cut checks remain open.
- **E11 CLI bring-up complete on one unit with 15 mm continuous tape.** Both profiles printed over BLE. E-series remains the default. PR #46 records the observed top-row and end-column loss and adds warnings. [ADR 0004](docs/adr/0004-e11-bring-up-results.md)

### Describe a label

Choose **Describe a Label…** at the top of any workspace page to draft a title, subtitle, QR code and border, then revise the wording or layout. The Mac uses Apple’s on-device model when available and also has a built-in drafter. Use an editable example or enter a description. Review the dot preview and apply the layers in one undoable edit. [Description examples](docs/DESIGNER.md#draft-a-label-from-a-description)

### Cylindrical container labels

The designer checks the seam and the usable straight wall independently. The 3 mL reference has a 17 mm body and a 40 mm overall height. A 44 mm cut leaves a nominal 9.4 mm gap. **Save Fit Proof…** exports the current label and its physical stock outline at 100% scale. Verify the 20 mm reference and wrap a paper cutout to confirm placement on the actual container. [Designer guide](docs/DESIGNER.md)

### Cut batches

The print queue offers continuous output, a timed cut between completed copies, and a manual **Print Next Label** step. **File → Print Image Batch…** prints just the selected printer-ready images and defaults to Timed cut, with a 5-second wait by default. The app reads stock and status before each job and saves remaining copies and incremental history for cut batches. `CutBatchTests` covers advancement, pause, resume, stop, disconnect and fresh status checks with the E11 simulator.

### Designer image layers

Templates embed editable monochrome artwork. The file picker imports at the current print threshold, and the renderer preserves one pixel per dot and warns about clipped ink. Coverage is in `ImageLayerTests` and `QueueStoreTests`.

### Designer date fields

**Add Layer → Date** inserts a formatted local date or date and time with an optional calendar-day offset. The single-label queue stages the displayed dots, and a spreadsheet review uses the same date and time for every row. Queue and History reprints retain the approved date after restart. `LabelDateFieldTests` covers local midnight, daylight saving and spreadsheet literals. `DesignerDateTests` checks queue reload and a History reprint in the simulator. [Designer guide](docs/DESIGNER.md#date-fields)

### Designer rotation

The inspector turns editable elements in 90° steps, individually or as a group. The renderer handles whole-dot rotation before clipping and compositing, and templates retain the rotation on save and reopen. Exact-dot, bounds and editor coverage is in `RotationTests`. Cross-label clipboard coverage in `LayerClipboardTests` checks that a turned group retains the same dots through save, reopen and queueing. Apple Vision decoded the URL from a rotated QR proof, and fresh PNGs of all 15 unmodified starters matched their previous renders byte for byte.

## 1. Open questions

- Do other E11 units print rows 0–1? The tested unit left them blank in e-series. A second unit will help determine whether the edge loss is specific to that unit.
- Is `b1 & 0x08` really "head too hot" on the E11? Shown as a warning only.
- Does the E11 need the G15 2 mm end trim on die-cut labels to stay inside the label?

## 2. Next work, in order

1. Run Printer Setup against physical E11 hardware with continuous and die-cut stock. Record GUI results, check die-cut feed and repeat the edge measurements on a second unit when available.
2. A Mac click-through of the new UI, with fixes from real use (40-label batches).
3. The rest of #25: a Share extension and App Intents, which need an Xcode target.
4. The rest of #26: a split view of the original against the printed dots, and a threshold per item.
5. The rest of #30: a HIG screenshot pass, 1:1 Retina zoom, and a keyboard audit.
6. Icons: Tabler and Material sets, plus an original 1-bit set (#16).
7. Next family: E12 into the CLI and app (#18), then t15 (#19) and t5080 (#20).

## Artwork preparation (2026-12-06)

The app and CLI can prepare a folder of high-resolution masters as native E11 bitmaps. A 41-image batch passed simulation. One 55 mm calibration job completed on a physical E11 using 15 mm continuous stock at density 5. See [the artwork guide](docs/ARTWORK.md) and [ADR 0005](docs/adr/0005-artwork-preparation.md). The owner’s photograph confirms orientation and legible small type. The ruler spacing still needs a physical measurement.

## Designer multi-selection (2026-12-06)

The canvas and Layers list support Command-click and Shift-click to toggle layers. Group edits preserve relative placement and drawing order, with selection restored on undo and redo. See [the designer guide](docs/DESIGNER.md#editing) and `EditorTests`.

Flatbed Scan Back accepts single-page PNGs and multipage TIFFs. Open the sheet from Printer → Scan Back, select one strip, then keep its result to compare settings on the same sheet. The 600 dpi letter-size TIFF regression checks one-pixel detail after cropping, a second strip and page selection. The first physical sheet is still needed for printer-specific findings.
