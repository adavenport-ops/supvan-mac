# Roadmap

Tracked as [milestones](https://github.com/adavenport-ops/supvan-mac/milestones) and issues. The first E11 continuous-stock CLI runs are recorded in [ADR 0004](docs/adr/0004-e11-bring-up-results.md). Printer capabilities graduate after the corresponding offline and hardware checks.

| Milestone | Goal | Issues |
|---|---|---|
| **M0 Hardware validation (gate)** | E11 CLI and artwork calibration prints confirmed on continuous stock. Verify the Mac app, die-cut registration, batch recovery and physical barcode scans | #5, #6, #7, [#53][stock] |
| M1 MCP server | Print and automate from Claude, no app needed ([docs/MCP.md](docs/MCP.md)) | #8, #9, #10 |
| M2 Data-driven printing | One label per CSV or Excel row | #11, #12 |
| M3 Label templates | Text, icons, barcodes, QR, fields; starter set | #13, #14 |
| M4 Label designer | True-dot SwiftUI canvas that saves templates | #15 |
| M5 Icon and logo library | Fast search; Lucide, Tabler and Material plus original 1-bit glyphs; Simple Icons logos with a trademark notice | #16, #17 |
| M6 Lineup | E12 in the CLI and app, then E10/T10, T50/T80, the USB families | #18, #19, #20 |
| Feature parity | Use the three E11 releases below to replace the daily Katasymbol workflows on macOS. The [feature parity matrix](docs/FEATURE-PARITY.md) records vendor evidence and acceptance tests | |
| iOS and Android | Bring up the E11 on each platform, then add quick labels, queues, templates and spreadsheet batches. See the [mobile plan](docs/MOBILE-PLAN.md) for graduation gates | |

## E11 replacement releases

The baseline includes [app identity](https://github.com/adavenport-ops/supvan-mac/pull/48), [rollout plans](https://github.com/adavenport-ops/supvan-mac/pull/49), [artwork preparation](https://github.com/adavenport-ops/supvan-mac/pull/50), [spreadsheet review and saved fields](https://github.com/adavenport-ops/supvan-mac/pull/51), [embedded image layers](https://github.com/adavenport-ops/supvan-mac/pull/52) and [stock preflight][stock]. Stock preflight has simulator evidence and is ready for physical stock trials. The designer supports multi-selection, group quarter-turns and editable copy/paste across labels. [Designer guide](docs/DESIGNER.md)

| Increment | Ship | Release check |
|---|---|---|
| 1. Edit and print a label | Verify tape-kind preflight on physical E11 hardware and flag designs too long for detected die-cut stock. | Rotate and copy a text/image/QR layout into a second template, reopen it and print from the Mac app. A wrong-stock row blocks the batch before the first send. Scan the physical QR and Code 128 labels and match their payloads. |
| 2. Make reusable label designs | Add licensed typefaces and script coverage, reusable shape and frame presets, a freehand sketch tool and a searchable custom template library. Inspect the vendor's curve action before scoping it. | Build a framed label in supported scripts, save it locally and print it at the intended size. Compare the preview and queue bitmaps. Recreate a representative vendor design and document the migration steps. |
| 3. Run repeat jobs and manage expiry | Add reusable spreadsheet column mappings, row-level preview and exclusions, and formatted date/time fields with local label-linked reminders. | Import a second worksheet with different headers, exclude bad rows, and print the expected rows in order. Create an expiry label, relaunch, open it from one notification and reprint its original values without rescheduling. |

For daily use on the maintainer’s E11, try each workflow as it lands and record any step that still requires Katasymbol.

### Evidence for a public E11 replacement claim

- On two physical E11 units, run from a clean Mac app install through setup, quick text, a prepared image, a reopened editable label and a workbook batch. Cover 15 mm continuous and supported 40 × 12 mm die-cut stock. Record unit and firmware, stock, app build, density, observed edge loss, 20 mm ruler measurement, die-cut registration and phone/scanner results. [Hardware guide](docs/HARDWARE-TEST.md) · [Calibration evidence](docs/adr/0005-artwork-preparation.md)
- Prove the batch workflow with the tracked 40-label run. Check row order, copies, pause, recovery after a disconnect or stock change, and history reprint without duplicates or silent loss. Verify that preview and print use the same approved dots. [Batch trial #7](https://github.com/adavenport-ops/supvan-mac/issues/7)
- Complete the P0 and P1 [parity workflows](docs/FEATURE-PARITY.md) offline without opening Katasymbol, including template recreation, barcode scans, data mapping and a reminder. Record any vendor workflow still needed by the trial users and close it before claiming replacement for those users. Qualify each additional printer, mobile platform and stock separately under its own bring-up gates. [Printer bring-up](docs/ADDING-A-PRINTER.md) · [Mobile plan](docs/MOBILE-PLAN.md)

## Licensing rules for assets

- Icons ship only under permissive licences (ISC, MIT, Apache-2.0, CC0), each recorded in NOTICE.md.
- SF Symbols can't be redistributed in an open repository, so they are not included.
- Brand logos keep their owners' trademarks, so they are for nominative use only. See TRADEMARKS.md once #17 lands.
- Original icons ship under this repository's MIT licence.

Want to help? Pick an issue labelled `good first issue` or `help wanted`, or file a printer bring-up report.

[stock]: https://github.com/adavenport-ops/supvan-mac/pull/53
