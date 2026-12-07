# Supvan Print product roadmap

Product review on 2026-12-06. The owner’s everyday jobs include labelling pantry jars, cables, small containers and sets from a spreadsheet. The small-studio workflow adds repeatable designs, fulfilment counts and more than one operator. All proposals below are candidates. Merged changes are recorded in the [changelog](../CHANGELOG.md).

## Where the three independent assessments agreed

| Assessment | First investments | Distinctive proposal |
|---|---|---|
| Codex, 20 proposals | Recover the correct copy count after a jam, restore the library on another Mac, refresh a spreadsheet and print the difference | Preserve names, dates, codes and locked layers when asking for new design variants |
| Anti Gravity, 22 proposals | Guided hardware recovery and camera calibration, faster capture through camera and clipboard, then household sharing and low-waste layouts | Nest two small labels across one strip while protecting cut clearance and code readability |
| Claude, 12 proposals | Printer diagnosis, photo verification of a real strip and a searchable ledger of labelled objects | Test durability with labelled coupons on actual stock in a freezer or dishwasher |

The independent lists repeat some needs. They are suggestions from product and engineering reviews. User trials and measurements still have to establish which changes help most.

## Implementation catalogue

| Area | What the user should be able to do | Acceptance example |
|---|---|---|
| First use and connection | Choose an object, practise offline, identify the printer, see loaded stock and reach one sample. Get one relevant action for a lid, permission, link or stock fault. | Pair after creating a draft offline. Print it without re-entering text. Unknown models identify themselves without exposing unqualified controls. |
| Recovery | Inspect a stopped job, enter the number of usable copies, preserve that decision across restart and resume the remainder. | Six usable copies from a request for ten leaves four. An uncertain copy never retries automatically. |
| Project portability | Export reusable designs, embedded art, mappings, pins and kit styles. Preview additions and conflicts when importing a pack. | Restore a project on a fresh Mac. A second import adds zero duplicates and a conflicting revision can be kept alongside the original. |
| Repeat imports and migration | Paste a table or import a spreadsheet, mixed image folder, existing label export or PDF sheet. Save a mapping and compare a refreshed source. | A quantity increasing from six fulfilled copies to eight offers two. Conflicting keys and ambiguous page cuts need a choice. |
| Capture | Photograph a label in place, recover its text and decode its barcode on-device. Correct uncertain characters beside the source crop. | A hard-to-read serial number stays unresolved until reviewed. A decoded barcode reproduces the same payload. |
| Finding things | Keep a local inventory with rooms, bins, contents, locations and label revisions. Stable QR identifiers survive moves. Export records and connect to an explicitly configured local inventory service. Optional NFC tags can point to the same object. | Move a bin. Scanning the existing label finds its new shelf. An offline lookup works without an account. |
| Labels that do something | Scan to open a maintenance checklist, record a filter change or request a replacement. A physical action stays a separate user decision. | Scanning a boiler-filter label opens its record. Repeated scans alone create no duplicate reminders or print jobs. |
| Layout and job-specific design | Reuse measured container profiles, patch-panel pitch, cable flags, room-wide styles and locked exceptions. Offer constrained alternatives from a description. | Produce a matching breaker panel and retain a custom warning on one circuit when changing the shared style. |
| Tape-efficient printing | Offer shorter layouts, two-up nesting and cut-guide strips. Keep minimum type size, quiet zones, orientation and cut clearance visible in the proof. | Compare both material estimates. Reject a shorter option that loses a character or makes a barcode unreadable. |
| Stock and maintenance | Manage partial rolls, costs, uncertainty in remaining stock, material appearance and optional durability coupons. Qualify printer and roll combinations using repeatable test cards. | Swap two rolls of the same colour without merging their balances. Mark a freezer-tested material with its recorded conditions. |
| Physical quality | Compare an actual photographed strip with its expected dots. Use reference marks for alignment, show confidence and offer an optional per-roll calibration. Experiment with thermal-aware type and dithering. | Detect a clipped edge on known samples. Decline to suggest settings for a blurred or unscaled image. |
| Accessibility | Support reading distance, high contrast, bilingual labels and a keyboard-only workflow. Try spoken print-and-apply cues and distinct cut-guide patterns. | A VoiceOver user creates a label, reviews quantity and tape, and repeats it. A person can identify cut positions without relying on colour. |
| Studio bench | Run a locked fill-and-print form with the approved template visible. Keep per-item quantities, fulfilment and job manifests. Suggest compatible printers when several are available. | A new operator changes only the part number. The approved artwork stays intact and the manifest identifies its revision. |
| macOS integrations | Expose typed Shortcuts actions, preview-first watch folders and an optional local print destination for other Mac apps. Detect duplicate submissions and preserve source attribution. | Submitting the same file twice creates one proposed job. The user can inspect the proof and decide when to print. |
| Mobile and sharing | Capture a shelf on iOS or Android, review the list offline and transfer a project or request to the Mac. A user-selected shared folder is the first transport. Paired LAN discovery is a separate opt-in experiment. | Hand off three captured items and recover the exact three proofs on the Mac. Direct mobile Bluetooth needs its own device qualification. |
| MCP and privacy | Provide reusable named actions, specific client permissions, job limits and a local audit trail. Add session-only sensitive prints and an inspectable, redacted support export. | A retried request has one approval opportunity. Private artwork and credentials never appear in the support export. |

## Delivery order and validation

1. **Recover and protect work.** Start with usable-copy reconciliation, printer diagnosis, portable backup and spreadsheet change review. Exercise restart, duplicate import and interrupted-print paths with isolated state.
2. **Capture and reuse.** Build local item records, project kits, fill-and-print forms, camera/table import and native Mac actions. Use pantry, garage and studio fixtures and verify saved dates, exact payloads and label counts.
3. **Measure the physical result.** Start scan-back, material and packing experiments on fixtures. Check conclusions against measured physical samples on both E11 stock types before treating them as printer capabilities.
4. **Extend access.** Shared-folder and mobile capture precede direct mobile printing and multi-device routing. Public hosting remains outside the local programme. An operator approves physical output at the paired Mac.

Release gates include a first-time user completing the task, a keyboard path, a recoverable failure path and preservation of existing designs or queue state. Printer-specific claims also need a physical trial; simulation can establish command sequencing and pixel equality.

## Product references

SUPVAN describes Bluetooth editing and both continuous and die-cut E11 stock. Its Katasymbol listing includes local templates, spreadsheet import, smart stock recognition and reminders. Individual reviews describe trouble pairing and retaining saved work. [SUPVAN E11](https://global.supvan.com/products/supvan-e11-keyboard-bluetooth-label-maker-with-4-tapes-case-black) · [Katasymbol listing](https://apps.apple.com/us/app/katasymbol/id1663408877?platform=mac)

Brother documents connecting spreadsheet fields to an editable layout. DYMO documents importing and mapping rows for batch printing. Both are useful baselines for repeatable jobs. [Brother database printing](https://support.brother.com/g/s/es/dev/en/print/database_editor/index.html?c=eu_ot&comple=on&lang=en&navi=offall&redirect=on) · [DYMO Connect guide](https://download.dymo.com/dymo/user-guides/Software/DYMO_Connect/DYMOConnect_UserGuide.en.pdf)
