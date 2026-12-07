# Job sheet

A job sheet is a local record of what was staged and printed, saved as a file you choose. Use it to hand a studio colleague the counts for a day's work, check what a spreadsheet job really produced, or keep a copy of what is uncertain before you count a strip. It is read-only: it lists records the app already keeps, and it never prints, feeds or changes anything.

It is separate from [Printer Doctor](PRINTER-CAPABILITIES.md), which diagnoses the connected printer. A job sheet describes work, not the printer's health.

## Open it

- **History → Job Sheet…** in the toolbar of the History page, or
- **History menu → Export Job Sheet…** from anywhere.

It opens as a sheet over History. It reads the records when it opens. **Refresh** reads them again.

## What goes in

The left column chooses the records and the information. Your choices are remembered after a restart.

| Records | Where they come from |
|---|---|
| **Print history** | Batches the printer completed (the newest 30). Each row is one label in one batch. |
| **Spreadsheet job runs** | Every run a [spreadsheet job](SPREADSHEET-JOBS.md) staged or declared, in order for each key. |
| **Open copy counts** | Queue rows that are waiting for you to [count usable copies](DESIGNER.md) after an interruption. These are live; they change when you count. |

| Information | What it adds |
|---|---|
| **Label names and keys** | The label name, job name and spreadsheet key. These can hold private text. Leave them out to share the counts alone. |
| **Batch, run and ticket IDs** | The batch ID and position, the run ID, and a preview-service ticket ID for labels that came through the bridge. |
| **Source and dot digest** | The source name (for example Bridge), the sheet row, and a SHA-256 digest of the exact dots. The digest ties a row to its output. |
| **Requested and confirmed copies** | Copies the printer confirmed and, where stored, how many were requested. |
| **Uncertain copies** | Copies nobody has accounted for. |
| **Quantities corrected by hand** | The quantity you recorded after checking the strip. See below. |
| **Earlier runs and matching output** | The earlier run of the same key, and earlier output with the same dots. |
| **Stock and label length** | Continuous or die-cut, label length and dot size. |
| **Dates** | When the batch or run was recorded. |
| **Target recommendation** | Which printer and profile suit this stock, with the evidence. |

File paths, printer IDs, roll chip IDs and spreadsheet contents are never included. A label's saved path is never written, and CSV cells that a spreadsheet would read as a formula are prefixed with an apostrophe.

## Preview, then save

The right side shows the summary, the suggested target, each entry and the limits of the records. **File text** shows the exact text that **Export…** saves, in **JSON** or **CSV**. JSON carries everything chosen, the recommendation and the limits. CSV is one row per entry for a spreadsheet. **Copy** puts the same text on the clipboard.

The same records and choices give the same file after a restart. The sheet's `manifestDigest` covers the exported content, not the time it was made, so two exports of unchanged records have the same digest. Building a sheet writes nothing: History, the queue and the job files are not changed, and older records are never migrated.

## What the numbers mean

Nothing is inferred. If a record does not say it, the sheet says so under **What these records cannot say**.

- **Confirmed**: the printer reported the copies complete. Print history stores the confirmed copies, not the quantity you asked for, so those rows have no requested count.
- **Counted by hand**: you marked copies printed in a spreadsheet job, or declared a first sheet already printed.
- **Needs a count**: copies exist that nobody accounted for. This is the uncertainty.
- **Remainder released**: you said the unaccounted copies were not printed.
- **Corrected quantity** appears only on rows where you made one of those decisions. A row nobody decided on has none. The sheet reads the spreadsheet job's decisions; Counting usable copies in the queue changes the queue row, which then stops being an open count. That count is not stored as a separate record, so a later sheet does not show it as a correction.
- **Lineage** lists the earlier run of the same key in a spreadsheet job. The sheet does not know about reprints from History. Output with the same dots digest as an earlier row is reported as a *match*, not as a reprint.
- **Counted once**: a history label or open count with the same name as a spreadsheet run is the output that run already counted. The row stays visible and says *already counted in row N*, and the totals count it once. The match is by queue name, the same way spreadsheet jobs read History.
- A spreadsheet run records its proof digest and sheet row, not the revision of the spreadsheet file.

## Suggested target

The sheet works out the stock each row needs (continuous or die-cut, and the width of the loaded roll when a printer is connected) and lists the targets it can name, with the evidence this project holds:

| Evidence | Meaning |
|---|---|
| **Verified on hardware** | Printed on a real unit and recorded in an ADR with a frame log. Today: one E11, macOS command-line tool, 15 mm continuous stock, both profiles ([ADR 0004](adr/0004-e11-bring-up-results.md)). The Mac app's own print path has not run on hardware. |
| **Matches the reference offline** | The driver matches a pinned reference byte for byte. No hardware run covers this stock. The E11 on die-cut or another width is here. |
| **No evidence** | No driver, or an undocumented protocol. |

E-series is the profile for 1:1 labels. G15 prints, but trims the middle 88 rows and 16 dots at each end. A matching [stock preset](PRINTER-CAPABILITIES.md) is named only when the printer reports exactly that roll.

A model that is not a qualified E11, for example an E12 or a T50, appears as **plan only**. The sheet shows what the catalogue knows about it (links, head width) and its evidence, and says that nothing is sent to it. Nothing in the job sheet sends a command to any printer.

## File format

JSON, version 1, sorted keys, `format` `supvan-job-sheet`. Entries are ordered by date, oldest first, with a 1-based `row`. Dates are ISO 8601 in UTC in the file and local time with a zone in the app. A newer version of the app adds fields; read the `version` before relying on a field.

## Limits

- Print history keeps 30 batches and records only real printer output, so simulated prints are not listed.
- Old history records without stored dots have no digest.
- Open copy counts are the live queue, not an immutable batch.
- No job sheet has been checked against a physical printer.
