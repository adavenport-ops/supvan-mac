# SUPVAN printer research brief

Evidence reviewed 2026-12-06. This brief describes the printer families, what is supported today, where the evidence comes from and how to reproduce it. Start with [printer help and manufacturer resources](PRINTER-SUPPORT.md) for manuals and setup.

## Evidence and compatibility

| Qualification | Meaning |
| --- | --- |
| Verified in Supvan Print | We ran the project’s driver on physical hardware. The model, stock and transport define the scope of the result. |
| Reference vectors | Automated tests reproduce a pinned reference’s expected bytes or frames. Physical results still need a trial in this project. |
| Upstream reference | A named upstream project describes a driver or test for the specific family. Device recognition and printing are distinct. |
| Identified only | The catalogue recognises a name or hardware identifier. The print protocol remains unqualified. |

| Family | Transports in the catalogue | Project status and evidence |
| --- | --- | --- |
| E11 | Bluetooth LE | Tested on one E11, 15 mm continuous tape, firmware 1. The app’s default is E-series. G15 compatibility mode also printed with the documented different margins. |
| E12 | Bluetooth LE | Separate rotated-raster driver with pinned reference digests in the test suite. App detection is read-only pending a device trial. |
| E10 / T10, including T11 and T12 in the upstream reference | Bluetooth LE, Classic SPP | Reference for family identification, head-rate and paper pull-back. Native app printing remains unqualified. |
| T50 / T80 | USB HID, Bluetooth LE, Classic SPP | Upstream reports model- and link-specific results. The wider raster, USB reports and BLE acknowledgements need independent Mac bring-up. |
| G series | USB HID | Upstream USB model and report definitions. Treat a USB G-series printer separately from the E11’s G15-reported name. |
| SP series | USB HID | Upstream sign-printer implementation. Qualify the exact model and interface, especially on multi-interface hardware. |
| TP series | USB HID | Reference for wire-marker layout and media. Validate with the matching tube or tape, not the E11 stock assumptions. |
| TP80A / TP86A | USB HID | Reference data and manufacturer manual exist. Validate the exact label and tube modes independently. |
| E16 / T16 / A16 | Bluetooth LE | Name recognition only. A reviewed reference or a synthetic capture is needed before sending commands. |

[Source model and transport tables](https://github.com/adavenport-ops/supvan-mac/blob/main/Sources/SupvanCore/Lineup.swift) · [Upstream family and verification matrix](https://github.com/khromov/supvan-katasymbol-printer-web-ui/blob/fd7b53e/README.md) · [SUPVAN manuals and downloads](https://www.supvan.com/en/services4)

## E11 physical observations

| Observation | What it means for the app |
| --- | --- |
| The case reads E11. The device-name command returned G15. | Use model evidence and the known advertisement prefix to choose a profile. |
| On 15 mm continuous tape, the 50 mm test pattern printed with E-series and G15 commands. Orientation strips were upright. | Keep E-series as the default, with separate G15 handling. |
| The E-series edge staircase showed two blank top rows, zero blank bottom rows, about two missing leading columns and one trailing column. | Warn about ink in those margins. The observations are from one unit. End-column counts are approximate. |
| G15 uses the middle 88 rows and trims 16 dots at each end in this profile. | Keep this mode’s proof and geometry separate. Its clipping is different from the small E-series edge loss. |
| The raw material field changed from 5,246 to 5,191 after a 55 mm label. Later it read zero for the same roll while printing still worked. | Expose the raw field separately. Base remaining tape on the user’s starting amount and confirmed output. Reconcile jams, feed and other devices by hand. |
| The tested BLE printer accepted one client at a time. | Close competing phone clients. App and local MCP share the connection with explicit handover. |
| A curved photo aligned at word level but did not support dot measurements. | Use a flat reference strip with scale before suggesting calibration. Preserve the confidence and the original evidence. |

[E11 bring-up and test log references](adr/0004-e11-bring-up-results.md) · [Wire profiles](adr/0001-two-protocol-profiles.md) · [Telemetry and stock decisions](adr/0006-printer-diagnostics-and-stock.md)

## Printing and artwork

The renderer builds one-bit dots using the selected printer profile. Keep the layout within the available head and edge margins. Artwork preparation rasterises high-resolution sources at the target dimensions before applying the selected threshold or dithering. Ink and dots previews use the same approved artwork dimensions. Fine lettering, QR quiet zones and code decoding matter more than an apparently smooth zoomed picture.

Queue and History preserve the approved bitmap, including original dates. A batch estimates how much tape it will use from lengths, copies and any known stock gap. Unknown stock and manual feed introduce uncertainty. Continuous, timed cut and manual cut are app-controlled modes. The E11 does not have a verified cut acknowledgement available to this project. Timed cut advances after its configured interval. Manual cut waits for **Print Next Label**.

[Artwork preparation](ARTWORK.md) · [Stock tracking](STOCK-DRAWER.md) · [Cut timing](HELP.md#choose-what-happens-between-labels)

## Bluetooth and diagnostics

For the connected printer, the app shows model information, battery/status flags and available stock fields. The Bluetooth panel distinguishes advertised information from readable GATT fields and unknown bytes. It reports read failures and skips reserved print channels when reading additional values. A successful Bluetooth write and a printer-confirmed physical copy are separate facts.

The app can set per-job density and offers G15 alignment where qualified. The project has no verified persistent setters for E11 sleep, name or battery behaviour. A reconnect after an uncertain output preserves the unresolved copies so the operator can reconcile them. Export the previewable sanitised support bundle for a report. Keep local raw traces and personal labels outside public reports.

[Printer capabilities and diagnostic fields](PRINTER-CAPABILITIES.md) · [Handing the connection between app and MCP](BRIDGE-AND-HANDOVER.md)

## Reproduce and contribute

1. Identify the exact model, firmware, stock, operating system, transport and source revision. Redact serial numbers, host paths and private artwork.
2. Pin the upstream evidence. Reproduce the relevant golden vectors and write a simulator check for an interrupted or ambiguous print.
3. Run the isolated simulator before a device test. For an authorised physical trial, check printer status, then print a synthetic orientation and edge reference or scan-back strip on the intended stock.
4. Measure the strip and share a sanitised report, including failures, confirmation counts and what remained in the queue. Qualify the tested combination only.

The fixture set distinguishes G15 reference parity, E-series raster/flow tests and the E12 buffer digests. A passing frame test alone establishes neither stock compatibility nor observed print quality. [Adding a family](ADDING-A-PRINTER.md) · [Hardware trial protocol](HARDWARE-TEST.md) · [Pinned source and licence notices](https://github.com/adavenport-ops/supvan-mac/blob/main/NOTICE.md)

## Open hardware questions

The E11 needs second-unit and roll trials to distinguish model margins from individual unit differences, and measured die-cut, manual feed and code scanning trials. The [flatbed calibration trial](https://github.com/adavenport-ops/supvan-mac/issues/110) covers flat samples and a scale reference. E12 needs an orientation, margin and completion trial. For a wider format, T50/T80 has enough upstream evidence to choose one exact model and transport for a first qualification. Other families remain gated by the evidence table.
