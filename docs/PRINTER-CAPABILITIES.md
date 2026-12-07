# Printer, Bluetooth and roll tracking

Open **Printer** in the main window. Connect the E11, then choose **Refresh** in Printer details to read the printer and discover its Bluetooth services. Queue, Designer and History keep their work when you switch pages.

| Question | Where to look |
|---|---|
| Can I print another copy? | **Reprint Last** in Queue or the menu bar sends one copy. Select a completed label in History to preview it and choose a quantity. The repeat uses its saved print page and leaves other pending labels alone. Older file-backed records may still need the original image. |
| How much tape do I have? | In **Print usage**, enter the millimetres left on a continuous roll or the number of die-cut labels left. The app deducts confirmed output and estimates how many labels of the displayed length will fit. A queue warning appears when the pending batch exceeds the estimate. Adjust the amount after a jam, manual feed or printing from another device. |
| How many labels have I printed? | Print usage counts confirmed physical labels sent by the app, the updated `e11print` CLI and confirmed `supvan-mcp` jobs on this Mac. Open Printer or return to the app to refresh the count. History can show older app batches. Simulations, previews, other devices and older tool versions fall outside the counter. |
| Is the printer ready? | **Printer Doctor** at the top of the Printer workspace translates local Bluetooth permission, radio power, missing device, single-link contention, cover, stock and telemetry freshness into one concise explanation and one next action (reusing reconnect, refresh, scan and tape controls without retrying in a loop or sending print commands). Unsupported hardware is explicitly marked read-only and never printed to. Below it, **Printer details** reports device name, firmware, status flags, battery voltage when available and tape-chip fields. The status page counter describes the printer's reported state; the print ledger supplies the durable total. |
| How do I share diagnostics safely? | Expand **Inspect sanitised support bundle** inside **Printer Doctor** to review the exact JSON before copying or exporting it. The bundle includes only app/build version, OS/platform, catalogue model and qualification, protocol profile, telemetry freshness and closed-enum recent error categories. It excludes artwork, label text and field values, device and roll IDs, usernames, file paths, raw frame logs and credentials. |
| What does Bluetooth expose? | Expand **Bluetooth** for the last advertisement, link information, services, characteristics and properties. Refresh reads recognised standard fields. **Read All Available Values** also reads other readable characteristic values and available descriptors of non-reserved characteristics. Unknown values are displayed as bytes. Active print channels remain dedicated to the driver. Missing, denied and unreadable values are identified. |
| Can I save settings per roll? | Use **Stock presets** in the Printer workspace to name a density for the loaded roll or stock size. **Only this roll** ties the preset to the roll's chip ID; otherwise it matches any roll of the same kind, width and (for die-cut) label length. When the printer reports a roll that matches exactly one preset, the app applies its density. If nothing matches, or more than one preset does, or the roll cannot be read, the settings stay manual and you can choose a preset from **Print Settings** or the menu bar. A hand edit of density leaves the preset. Presets never change the tape requirement checks or the per-roll remaining-length tracking, and a preset for the other stock kind is refused while the printer reports the loaded tape. They are saved in `stock-presets.json` beside the print ledger. |
| What can I configure? | Use **Print defaults on this Mac** for density, stock selection, length, threshold and copies, and the Queue controls for the cut delay. Density is sent with each print. The G15 profile also supports per-printer horizontal and vertical alignment. Each step moves two dots, up to 18 dots on either axis. Reset restores the zero offset. The E11 references establish no persistent Bluetooth setter for its sleep timer, device name or battery behaviour. |
| Can I check printed output from a photo? | Open **Printer → Scan Back** (or **Scan Back** in Designer) to stage the 55 mm Guided Reference Strip in Queue for normal approval, import a local photo (no camera permission needed), adjust corners manually if needed, inspect measured edge clipping, contrast and decoded QR matches separately from advisory suggestions, and export a portable per-unit report without private IDs. Scan Back never writes an uncalibrated density or alignment setting to hardware. |

### Evidence for roll estimates

On the tested 15 mm continuous roll the raw material field fell from 5,246 to 5,191 across the 55 mm calibration print. Later reads of the same chip returned zero while the printer could still print. A positive reading can be informative on that stock. The counter's unit, reset behaviour and reliability across other rolls remain unverified. The app exposes the raw reading separately and keeps each calibrated estimate by printer and roll tag. Re-enter the amount when changing untagged rolls. [Material parser](https://github.com/marco308/supvan-e11-mcp/blob/cb2c112/src/supvan_e11_mcp/protocol.py) · [G15Print material fields](https://github.com/khromov/supvan-katasymbol-printer-web-ui/blob/fd7b53e/src/lib/printer/families/e11.ts)

### Family implementation priorities

| Priority | Family and transport | Next hardware evidence |
|---|---|---|
| 1 | E11, Bluetooth LE | Validate a second tagged continuous roll and a die-cut roll through a measured print, manual feed, roll swap and reconnect. Test the cut workflow on die-cut stock and scan a printed QR and Code 128. |
| 2 | E12, Bluetooth LE | The core driver already passes reference-vector tests. Confirm its identity, rotated raster, margins, per-label acknowledgements and completion before enabling it in the app. |
| 3 | E10/T10 family, including T11/T12, Bluetooth LE and Classic SPP in the upstream reference | Start with LE on macOS. Port the head-rate and paper pull-back sequence and verify the reference's framing workaround against its emulator. |
| 4 | T50/T80, USB HID, Bluetooth LE and Classic SPP in the upstream reference | Validate one exact model and link. The BLE data acknowledgement and bulk-transfer rules differ from E11. Test a wide label and interrupted transfer before exposing print. |
| Later | G, SP, TP and TP86A families, USB HID | Establish per-model head width, orientation, media and USB report identity. SP650 can enumerate two interfaces and TP wire markers have their own media settings. These need a native USB transport. |
| Unclassified | E16/T16/A16 | Recognition by advertised name is possible. A reference or hardware capture is needed to identify a compatible print protocol. |

The searchable catalogue in **Printer → Supported printers** uses the project's model and prefix tables. The E11 returns the device name G15, so its advertised model prefix matters. Family identification alone does not qualify a printer for a different family's driver. [Model tables](../Sources/SupvanCore/Lineup.swift) · [Reference family and transport verification](https://github.com/khromov/supvan-katasymbol-printer-web-ui/blob/fd7b53e/README.md) · [SUPVAN product range](https://global.supvan.com/en-uk/collections/label-maker) · [Bring-up procedure](ADDING-A-PRINTER.md)

### What to build next

The independent Antigravity review of revision `3fdb95e` identified two useful hardware tracks. E12 is the shortest route to a second supported printer because the core driver already exists. T50M Pro is the wider-label target with upstream BLE and USB printing evidence. Prioritise it when a unit is available for native Mac validation. [Upstream T50/T80 hardware results](https://github.com/khromov/supvan-katasymbol-printer-web-ui/blob/fd7b53e/README.md#bluetooth-t50t80-series)

| User workflow | Acceptance check |
|---|---|
| Import an ordinary spreadsheet | Map different column names, preview several rows, omit a bad row and reuse the mapping the next time. Check that row order, copies and QR contents match the approved preview. |
| Make a dated label and repeat it later | Set a date or expiry format, preview the resolved date and confirm that History reproduces the original date after relaunch. |
| Design a label in another script | Choose a licensed typeface that covers the text. Check shaping, direction and readability on native-size proofs for accented Latin, Japanese and Arabic. |
| Find and reuse a personal design | Search saved templates by name and tape size, add a rounded frame, save and reopen it with the same printable bounds. |

These extend the [vendor feature comparison](FEATURE-PARITY.md) and the existing [mobile plan](MOBILE-PLAN.md).
