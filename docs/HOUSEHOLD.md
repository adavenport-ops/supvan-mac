# Household catalogue

Keep track of the bins, shelves and appliances in your home, and label them with a QR code that opens the item's record in Supvan Print. Everything stays on this Mac. Nothing is uploaded, no notification is sent and nothing prints until you choose Print in the queue.

Open **Household** in the main window, or choose **File → Household Catalogue** (Shift-Command-H).

## Create a project label set

Open **Household → Find labels for a project**. Describe what you are organising and choose **Make a Label Set…**. Paste or type one item per line, then choose **Review Labels**. This works for workshop drawers, storage bins and stock lists as well as pantry shelves.

Check each proof and adjust the name, second line, copies or inclusion. A duplicate in the list is skipped by default. Names found in Queue or History also appear in the review so you can decide whether to include them. Check total copies and estimated tape, then choose **Add to Queue**. Print from the Queue when ready.

![Mac project editor showing sample pantry labels, a skipped duplicate and estimated tape](help-images/project-pantry-review-light.png)

[Start the set on your phone and approve it on your Mac](PHONE-PROJECT.md)

## Add and find items

Choose **Add Item** and fill in a name, a room, an optional location and optional notes. The room and name are required. Two items with the same name in the same room and location are refused; edit the first one, or give the second a different place.

Search looks for every word you type in the name, room, location and notes, ignoring case and accents. Use the room menu to narrow the list. **Needs attention** shows items whose planned maintenance is due within 14 days or overdue.

## Labels and QR codes

Select an item and choose **Stage Label**. The label carries the name, room and location beside a QR code. It joins the print queue as exact dots, like a Quick Label, so you can review it there.

The QR code holds only the item's eight-character code, as `supvanprint://item/<code>`. It never holds the room or location. Scanning it with a phone or Continuity Camera and opening the link in Supvan Print takes you to the record. The installed Mac app handles the `supvanprint` link scheme, so a scan read on the Mac opens the record directly. A phone camera shows the link text but cannot open the Mac app: copy the text and choose **More → Look Up Label Code…**, or type the eight-character code.

Apple Vision decodes the staged label's QR back to its link in the automated tests. Scanning a physical printed label has not been verified on hardware; see [Printer capabilities](PRINTER-CAPABILITIES.md) for the open scan trials.

### Moving an item

Change the room or location in the form and choose **Save Changes**. The code does not change, so the label already on the bin still works and now shows the new place. The printed words on that label are out of date, and the catalogue says so: the item shows a crossed-label icon, and scanning it reports what the last staged label says against where the item is now.

To fix the printed words, choose **Stage Replacement…**. A replacement shows what it will do and waits for your confirmation. It carries the same QR code as the label already on the item. If a label for that item is already waiting in the queue, a second one is refused until you print or remove the first.

### Scans that do not match

- A code this catalogue has never held reports that no item has that code. Nothing is created. The label may belong to another Mac.
- A removed item's label says the item was removed on a given day. Removed codes are kept, so they are never given to a new item.
- Anything that is not a household item link or code is reported as such.

## Maintenance and renewals

Turn on **Plan next maintenance or renewal** to give an item a date. Optionally repeat it every 1 to 3650 days. Choose **Record Maintenance…** or **Record Renewal…** when you have done it. You are asked to confirm first, and the dialog shows the day and the next planned date. With a repeat interval the next date is set for you; without one the planned date is cleared. If the item changed after you opened the dialog, the confirmation is refused and you start again.

Due dates appear in the Household page only. The app does not schedule system notifications for them.

## Export and import

**More → Export Catalogue…** saves every item, including notes and the activity record, to a JSON file you choose. Use it to move a catalogue to another Mac or keep a copy.

**More → Import Catalogue…** reads such a file and shows what it would add before anything changes. Import never overwrites. It skips, and lists, items that are invalid, repeated in the file, already here with different details, removed here earlier, or in the same place as an existing item. Items keep their codes, so labels printed from one Mac resolve on the other. A file from a newer version of the app is refused.

## Where the data lives

`~/Library/Application Support/SupvanMac/household-catalogue.json`, written atomically. If the file cannot be read, the app says so and leaves it untouched; fix or replace it by hand, or import an export. The activity record keeps the latest 50 events per item.

## MCP

The bundled `supvan-mcp` server offers two read-only tools. They cannot add, change, move, stage or print anything.

| Tool | What it does |
|---|---|
| `search_household_catalogue` | Find items by `query`, `room` or `attention_only`, up to 50 at a time, with room list, maintenance status and label link |
| `lookup_household_item` | Resolve a `supvanprint://item/<code>` link or code to the current record, or explain that it is removed, unknown or malformed |

Notes and activity records are never returned, since notes can hold sensitive details. A result says only whether an item has notes. The loopback preview service does not expose the catalogue.

## Limits

- Name 60 characters, room 40, location 60, notes 1000. Up to 5000 items.
- The queue row for a staged label is remembered only while the app runs, so after a restart the duplicate-label check starts afresh.
- The catalogue is not part of any backup or sync the app may offer. Export it to keep a copy.
