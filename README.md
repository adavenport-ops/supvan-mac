# supvan-mac

[![CI](https://github.com/adavenport-ops/supvan-mac/actions/workflows/ci.yml/badge.svg)](https://github.com/adavenport-ops/supvan-mac/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-black.svg)](LICENSE)
![macOS 14+](https://img.shields.io/badge/macOS-14%2B-black)
![Swift 5.9+](https://img.shields.io/badge/Swift-5.9%2B-black)

Native macOS driver, CLI and app for **Supvan** thermal label printers, sold as
**Katasymbol** and other brands. Crisp 1:1 output over Bluetooth LE, no phone needed.
First target: the **Katasymbol E11**.

Start in **Queue → Create labels** to describe a label or paste one name per line. Review the dots, duplicates and tape before adding to Queue. **Printer Help** opens the relevant offline guide and manufacturer links.

Open **Help → Supvan Print Help** to search the bundled guides, or browse the [GitHub Pages guide](https://adavenport-ops.github.io/supvan-mac/). The [printer research brief](docs/PRINTER-RESEARCH.md) records test evidence for each family. The [product spec](docs/PRODUCT-SPEC.md) and [cross-platform architecture](docs/PLATFORM-ARCHITECTURE.md) cover what we are building and how it can reach Windows, iOS and Android.

## Goals

- **1:1 output.** Every pixel of your image is one dot on the head. No scaling, smoothing or dithering.
- **Exact protocol parity.** Send what the vendor app sends, verified byte for byte offline before any hardware run.
- **Batches.** A folder of 40 PNGs is one click, not 40 trips through a phone.
- **The whole lineup.** E11 first, then the rest of the Supvan range behind one driver interface.

## What it does today

| | |
|---|---|
| E11 print flows | Two wire profiles (ADR 0001), both encoded byte for byte against their references |
| Vendor parity | 30/30 golden E11 scenarios match the vendor app's own print code, LZMA streams included |
| App | Queue, drag and drop, true-dot preview (unprintable ink in red), tape, length, density, copies, threshold, battery and errors, remembered settings, per-roll stock presets, opt-in sound cues and expiry reminders, a tape drawer of named rolls with balances, cost and notes, debug panel with live frame log |
| CLI | `e11print scan`, `status`, `test-pattern`, print a file or folder, `--simulate` |
| Hardware | macOS CLI verified over BLE on one E11 with 15 mm continuous tape. Mac app and die-cut hardware validation are pending. [ADR 0004](docs/adr/0004-e11-bring-up-results.md) |

The vendor phone app resizes and dithers every image, so clean black-and-white
artwork prints grainy, and it prints one label at a time. The vendor Mac app
does not connect to the E11 at all. That is why this exists.

The **Printer** workspace shows Bluetooth values, print totals and an estimate for the loaded roll. Use **Reprint Last** in Queue for another copy of the last label. [Printer and stock guide](docs/PRINTER-CAPABILITIES.md)

## Printer support matrix

| Models | Link | Status | Reference | Offline tests |
|---|---|---|---|---|
| **E11** | BLE | **Supported** (CLI verified on continuous stock) | marco308, khromov `e11.ts` | Golden 30/30 |
| E12 | BLE | **Experimental**: `SupvanCore` driver, not yet in the CLI or app | khromov `e12.ts` (supvan-e12) | supvan-e12 buffers 4/4, jobs on simulator |
| E10 / T10 / T11 / T12 / A10 | BLE | Reference available | khromov `t15.ts`, supvan-cups | Fixtures upstream |
| T50 / T80 / A50 | USB HID, BLE | Reference available | khromov `t5080.ts`, supvan-cups | Fixtures upstream |
| G11 / G15 / G18 / G21 / G25 / G28 / Q15 / Q25 | USB HID | Reference available | khromov `g.ts` | None |
| SP350 / SP650 / SP750 | USB HID | Reference available | khromov `sp.ts` | None |
| TP76i / TP80A / TP86A / TP96 and rebadges | USB HID | Reference available | khromov `tp.ts` | None |
| E16 / T16 / A16 | BLE | Unknown | None | None |

`Sources/SupvanCore/Lineup.swift` identifies 81 USB models and 173 Bluetooth name
prefixes. Want your printer supported? See [docs/ADDING-A-PRINTER.md](docs/ADDING-A-PRINTER.md)
and file a **Printer bring-up report**.

## Quick start

### Prerequisites

- macOS 14 or later on Apple silicon (Intel should work, untested).
- Xcode 16 or later, or a Swift 5.9+ toolchain.
- **Close the Katasymbol phone app first.** The printer accepts one Bluetooth connection.

### Build and validate

```sh
git clone https://github.com/adavenport-ops/supvan-mac && cd supvan-mac
swift build -c release
swift test                                    # golden vendor-parity tests included
swift run e11print test-pattern --simulate    # whole print flow, no printer needed
```

### First print

```sh
.build/release/e11print scan
.build/release/e11print status
.build/release/e11print test-pattern --length 50 --tape continuous
```

Then read the strip with [docs/HARDWARE-TEST.md](docs/HARDWARE-TEST.md) before printing real labels.

### Print labels

```sh
.build/release/e11print ~/Labels/vials --copies 2
```

### The app

<img src="Resources/AppIcon.png" alt="Supvan Print app icon" width="80" height="80">

```sh
make app && open "dist/Supvan Print.app"
```

macOS asks for Bluetooth permission the first time (for the CLI, it asks on behalf of your terminal).

From other apps: Services > Print as Label, `supvanprint://quick?text=...` links for Shortcuts, and dropping images on the Dock icon. [docs/INTEGRATIONS.md](docs/INTEGRATIONS.md).

Let other people, or your own Shortcuts, ask for a label: requests from an optional folder you choose, from Shortcuts or from an opened `.supvanrequest` file wait for your review, and nothing prints until you add one to the queue and choose Print. [Label requests](docs/LABEL-REQUESTS.md).

Keep a searchable catalogue of what is in each room and bin on the **Household** page. A label's QR opens its record, so moving an item never invalidates the label. [Household catalogue](docs/HOUSEHOLD.md).

Walk around with your phone, list what needs a label, and bring the list to the Mac with **File → Phone Capture…**. The Mac shows every item and adds labels to the queue only when you say so. [Phone capture](docs/MOBILE-CAPTURE.md).

For high-resolution photos or illustrations, choose **File → Prepare Artwork…** to fit the source to the tape and compare the printer dots before queueing. [Artwork guide](docs/ARTWORK.md).

For photos, scans, multi-page PDFs or copied tables (TSV), choose **File → Capture & Import…** (`Shift-Command-I`) to crop, run on-device Vision OCR and barcode decoding into editable native fields, or map tab-separated rows through the shared row review before staging. [Capture and import guide](docs/CAPTURE-IMPORT.md).

Switch between **Queue**, **Designer** and **History** at the top of the main window. Your in-progress design stays open as you move between them. Choose **Describe a Label…** on any page, try one of the examples or enter your own description, then review the printed-dot preview before applying the layers.

In **Queue**, the **Pending** list includes waiting, skipped and failed labels. **Printed** shows completed rows. To repeat one label, choose **History**, search for its name, select it, set the copies and choose **Add to Queue**. You can repeat a second label before starting the batch. New history entries keep the printed page and tape size even if the source image moves. Older entries saved only as file paths still need their source images.

Paste an image or text with Command-V. Imported images print 1:1; the preview offers opt-in crop, thicken, invert and whole-number scale (ADR 0003).

On first launch, Printer Setup walks through Bluetooth, finding the printer, a status check, the 50 mm test pattern, reading the strip (with illustrations of common faults) and an optional prefilled bring-up report. Reopen it from the app menu.

Press Option-Command-L anywhere for Quick Label: type, see the true dots, press Return to print. The menu bar extra shows the printer, battery and tape, with Quick Label, Reprint Last and Feed. [docs/QUICK-LABEL.md](docs/QUICK-LABEL.md).

## CLI reference

```
e11print scan
e11print status
e11print test-pattern [--length 50] [--tape continuous|die-cut]
e11print [print] <file.png | folder/> [options]
e11print quick "line one" ["line two"] [--icon name] [--length mm] [options]

  --tape continuous|die-cut   default continuous
  --length <mm>               default: image width rounded up to whole mm
  --density <n>               1-7 (g15) or 1-19 (e-series), default 5
  --copies <n>                default 1
  --threshold <0-255>         default 144
  --profile e-series|g15      wire profile (docs/adr/0001), default e-series
  --printer <uuid>            connect to this printer without scanning
  --simulate                  use the built-in simulated printer
  --log <path>                frame log path
  --yes                       do not ask before printing
```

Every frame sent and received is logged in full to `~/Library/Logs/SupvanMac/frames-<date>.log`.

## Image guidelines (E11)

| | |
|---|---|
| Height | 96 px uses the whole 12 mm head. 88 px matches the vendor printable band. |
| Length | 8 px per mm. A 50 mm label is 400 px. |
| Colour | Black on white or transparent. Darker than the threshold prints. |

## Field reports

[ADR 0004](docs/adr/0004-e11-bring-up-results.md) records the first E11 bring-up on 2026-12-06. [Open a bring-up report](https://github.com/adavenport-ops/supvan-mac/issues/new?template=printer_bringup_report.yml) for results from another unit, firmware or stock.

## Documentation

| Doc | What |
|---|---|
| [AGENTS.md](AGENTS.md) | Rules for contributors and coding agents: protocol parity, hardware safety, merge gate |
| [HANDOFF.md](HANDOFF.md) | Current state and next steps |
| [docs/adr/0001](docs/adr/0001-two-protocol-profiles.md) | Why there are two E11 wire profiles |
| [docs/INTEGRATIONS.md](docs/INTEGRATIONS.md) | Services menu, `supvanprint://` links, Finder and Dock |
| [docs/QUICK-LABEL.md](docs/QUICK-LABEL.md) | Quick Label hotkey, menu bar, `e11print quick` |
| [docs/LABEL-REQUESTS.md](docs/LABEL-REQUESTS.md) | Request folder, request files, Shortcuts actions, review and de-duplication |
| [docs/HOUSEHOLD.md](docs/HOUSEHOLD.md) | Household catalogue, item QR links, maintenance dates, export and import |
| [docs/MOBILE-CAPTURE.md](docs/MOBILE-CAPTURE.md) | Phone capture: an offline page for listing items on a phone, and the capture manifest the Mac reviews and stages |
| [docs/LIBRARY-BACKUP.md](docs/LIBRARY-BACKUP.md) | Export and restore My Templates, pins, tags and stamps as one file |
| [docs/FORM-STATION.md](docs/FORM-STATION.md) | Fill and Print Form: locked fill-and-print from a saved template, patch panel strips |
| [docs/HARDWARE-TEST.md](docs/HARDWARE-TEST.md) | First-print procedure and how to read the test pattern |
| [docs/ADDING-A-PRINTER.md](docs/ADDING-A-PRINTER.md) | Bringing up another family |
| [CONTRIBUTING.md](CONTRIBUTING.md) | Workflow, style, how to report hardware results |
| [NOTICE.md](NOTICE.md) | Where every ported line came from |

## Repository layout

```
Sources/
  SupvanCore/        pure Swift, builds on Linux
    Protocol/        7E 5A framing, print buffers, status and tape replies
    LZMA/            port of the vendor-patched LZMA-JS encoder, plus a decoder
    Driver/          FrameChannel, E11 print flows, SimulatedPrinter, driver protocol
    Raster/          1-bit bitmaps, label layout, test pattern
    Lineup.swift     model and Bluetooth-name tables for the whole range
  SupvanMac/         CoreBluetooth transport, image loader, frame log
  e11print/          CLI
  SupvanPrintApp/    SwiftUI app
Tests/SupvanCoreTests/
  Fixtures/          golden digests (read-only)
docs/                ADRs, hardware test, bring-up guide
licenses/            upstream licence texts
```

```
PNG ─ImageIO─▶ 1-bit Bitmap ─LabelLayout─▶ 96 x N page ─profile─▶ 4000-byte buffers
    ─LZMA─▶ streams ─7E 5A frames─▶ FrameChannel ─CoreBluetooth FEE7/FEC1─▶ printer
```

## Templates, spreadsheets and icons

Design once, print a batch: a template is a JSON layout in printer dots with `{{field}}` placeholders. Fill it from the command line, a CSV, or an Excel sheet.

```sh
e11print templates                                   # Starters include small vials, asset tags, cable flags and QR labels
e11print render --template wifi-qr --out previews    # preview with sample values; never prints
e11print --template asset-tag-qr --data assets.xlsx --sheet Laptops
e11print icons guitar                                # 2,506 icons and 3,263 brand marks, searchable
```

See [docs/TEMPLATES.md](docs/TEMPLATES.md) (with a gallery) and [docs/ICONS.md](docs/ICONS.md). The app has a drag-and-drop designer for the same templates: [docs/DESIGNER.md](docs/DESIGNER.md). Back up or move your personal templates and stamps with **Templates → Export Library Backup…** and **Restore from Backup…**: [docs/LIBRARY-BACKUP.md](docs/LIBRARY-BACKUP.md).

## MCP server

Supvan Print includes a local MCP server for Codex, Claude and other stdio clients. Open **Printer → Connect an MCP client** for the configuration. A client can describe a pantry jar, a parts drawer or a QR inventory tag, show the actual print dots and tape estimate, then print after confirmation. [Setup and examples](docs/MCP.md). A separate [loopback-only preview service](docs/PREVIEW-SERVICE.md) lets HTTP assistants render proofs and stage jobs without any printer access.

## Known limitations and roadmap

See [ROADMAP.md](ROADMAP.md) for the plan.

- Both E11 profiles printed from the macOS CLI on one unit using continuous stock. E-series remains the default. The top two rows were blank on that unit, and the app warns about ink in that area. [ADR 0004](docs/adr/0004-e11-bring-up-results.md)
- macOS only for printing. `SupvanCore` and the simulated CLI run on Linux.
- No USB HID transport yet, which every USB family needs.
- Not signed or notarised; the app is ad-hoc signed for local use.

Roadmap: finish E11 Mac app and die-cut validation, then E12 and E10/T10 (BLE, golden fixtures
exist upstream), then a USB HID transport for T50/T80 and the G series.

## Credits and acknowledgements

This project stands on the reverse engineering of
[marco308](https://github.com/marco308/supvan-e11-mcp),
[khromov and the Katasymbol Web contributors](https://github.com/khromov/supvan-katasymbol-printer-web-ui),
[efcroasdell](https://github.com/efcroasdell/supvan-cups) and
[Florian Hänel](https://github.com/heeen/supvan-cups). Details and licences in
[NOTICE.md](NOTICE.md). Not affiliated with Supvan or Katasymbol.

## Licence

[MIT](LICENSE)
