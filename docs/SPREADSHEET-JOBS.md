# Re-usable spreadsheet jobs

A spreadsheet job is a named setup for a sheet you print from again and again: a stock list, a freezer log, a parts register. It remembers which column identifies each row, how the columns match the label, and how many labels were made for each row. Choose a newer copy of the sheet and the app shows what is new, changed or gone, and proposes only the labels that are missing.

Nothing prints from a job. A job adds labels to the queue, where you press **Print** as usual.

## Start a job

Either way, you choose the file yourself. The app stores the file's name, never its location or contents.

- **Designer → Add to Queue → Re-usable spreadsheet job…**, then **New Job from a Sheet…**.
- In the one-off spreadsheet review, click **Track as Reusable Job…** to start a job from the same file.

Then:

1. **Name the job.** Each job needs its own name.
2. **Choose the key column.** Each row needs a value there that never repeats and does not change, such as an SKU, asset tag or meal code. The job finds each label again by this value, so rows can move, be sorted or have columns rearranged between sheets.
3. **Match columns** and the **copies per row** column, as in a normal import. Every column the job uses needs a unique name in the header row.
4. Click **Create Job and Compare**. The first comparison treats every row as new.

## Compare a newer sheet

On the job list, click **Import a Sheet…** and choose the newer file. The left list groups rows by what differs from the record:

| Group | Meaning | What the app proposes |
|---|---|---|
| **Added** | A key with no labels made yet. | The row's quantity, ticked. |
| **Changed** | The text differs from the label already made. The change is listed field by field. | The new text's full quantity, **not ticked**. Tick it to reprint. |
| **Quantity** | Same text, different quantity. | The difference, ticked. A sheet that goes from 6 to 8 proposes 2. A sheet that goes down proposes nothing and says how many exist. |
| **Unchanged** | Same text, and the labels made match the quantity. | Nothing. |
| **Removed** | A known key that is no longer in the sheet. | Nothing. Its record stays. |
| **Left out** | Rows that could not be read. | Nothing. Each shows why. |

Each row card shows the exact dot proof as it would queue, the quantity (sheet value, labels counted as made), and the tape: the label length and whether the design needs continuous or die-cut stock. You can change any row to **Print** a different number, **Already printed** (record it without queueing) or **Skip**. The footer totals the labels and estimated tape. Rows that were not ticked leave no mark in the record, so they appear as new next time.

**Add _n_ Labels to Queue** writes the record first, then adds the labels. If the app stops between the two, the record shows labels queued but not printed, and asks. It never prints them twice.

### When a quantity goes up

Extra labels are proposed only for labels the record counts as made, which means either:

- **Confirmed**: the print history shows the printer completed them, or
- **Marked printed**: you looked at the strip and said so.

Labels that were only queued do not count. A row with queued labels that are neither confirmed nor marked shows **Queued earlier**, and nothing more is proposed for it until you say what happened:

- **They were printed**: you checked the strip and they exist.
- **They were not**: they do not exist. Labels the printer did confirm still count, and the difference is then proposed.

This is what protects an interrupted batch. If the printer stopped after 3 of 6 labels, the row shows 3 confirmed and 3 to decide. Nothing is reprinted until you decide.

The simulator is not a printer. Simulated prints never reach the print history, so they are never confirmed. After a simulated run, use **They were printed** on the rows you checked.

## First sheet, labels already printed

If the labels in a sheet were printed before the job existed, click **Mark All as Already Printed** on the first comparison, or choose **Already printed** per row. The job records them with today's date, queues nothing and proposes only later differences.

## Problems the app explains

| What it found | What happens | What to do |
|---|---|---|
| A column was renamed or removed (for example `SKU` is now `Item Code`) | The app lists each missing column, pre-selects an obvious match and waits. Nothing is compared or stored. | Choose the replacement for each, then **Use These Columns**. The repair is saved when you add to the queue or save the job. |
| Two columns have the same name | The job cannot tell which to use. | Choose the right one, or rename the duplicate in the sheet. |
| The template gained a field | The field has no source. | Choose a column or the label's own value. |
| A row has no key | That row is left out. | Fill in the key or delete the row, then choose the file again. |
| Two or more rows share a key | All of them are left out, so nothing prints twice. The key's record is untouched. | Give each row its own key, then choose the file again. |
| A quantity is blank, `0`, over 99 or not a whole number | That row is left out. | Correct the cell and choose the file again. |
| Most known keys are missing | You must tick a confirmation before anything is added. This catches a wrong key column or a different sheet. | Check the key column, or confirm if the sheet really did change. |
| The worksheet is not in this file | The app shows the first worksheet and asks you to confirm. | Pick the right worksheet. |
| A key was retyped (for example `A1` → `a-1`) | The new key is not ticked, and the card says which key it may be. | **Same label, new key** moves the record to the new key. Otherwise tick it to print new labels. |

## The record

**Record** on the job list shows every run: when it was queued or declared, how many labels, the exact text used, a proof digest, and how many labels were confirmed or marked. Dates and proofs are never rewritten. A later run adds a line, and removing a row from the sheet only marks it as removed.

To hand the record to someone else, or to keep the counts outside the app, use [History → Job Sheet…](JOB-SHEET.md). It lists each run with its digest, confirmed and uncertain copies, and any quantity you marked by hand.

Jobs are stored one file each in `~/Library/Application Support/SupvanMac/SpreadsheetJobs`. Each file holds the column names, the key column, and for every row you queued the field values it printed. It does not hold the sheet. A file the app cannot read, or one saved by a newer version, is reported and left alone. Deleting a job deletes its record, not labels or print history.

## Limits

- Confirmation comes from print history, which keeps the 30 most recent batches and records only real printer prints. Reopen a job after a print to count its labels; if more than 30 batches pass first, use **They were printed**.
- History matches by the queue name `<job> · <key>`. Renaming a queue row, or printing an old queue row after you answered **They were not**, can miscount. Keep the names.
- Rows are identified by trimmed text. `A1` and `a1` are different keys; the app flags the likely retype instead of merging them.
- The record, compare and store use only Foundation and live in `SupvanLabels`, so Linux CI builds and tests them; the window is macOS only. Nothing here has been run against a printer. Confirmation of real prints depends on the existing history path.
