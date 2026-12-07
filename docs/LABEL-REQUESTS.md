# Label requests

Let other people, or your own Shortcuts, ask for a label without being at the printer. A request waits in a list on your Mac with the exact proof drawn, and you decide: **Add to Queue** or **Decline**. Nothing prints because a request arrived, was opened, was copied, was edited or was sent twice. Printing is a separate step: you choose Print in the queue, as for any other label.

Everything stays on this Mac. There is no server, no network listener and no account. Requests arrive through a folder you pick, through Shortcuts running on this Mac, or by opening a request file.

Open **Label Requests…** from **File** (Option-Command-R), from the **More Actions** menu in the Queue, or from the menu bar extra. When something is waiting, the Queue shows a banner with **Review Requests**.

## Choose a request folder

Choose **Choose Folder…** in the Label Requests window. The folder is optional; until you choose one, the app reads no folder.

- Pick any folder you can read: one on this Mac, a shared folder, or one a sync service keeps. The app reads only that folder, not the folders inside it.
- It reads only files ending in `.supvanrequest`. Anything else, hidden files, temporary names such as `.tmp`, and cloud placeholders that have not downloaded are left alone.
- It never follows links, never reads a file larger than 16 KB, and never opens a path a request names (a request cannot name one).
- **Check Now** looks straight away. The app also looks every few seconds while it is open, and when you switch back to it. Turn that off with **Check for new requests automatically**.
- **Stop Using Folder** and **Change…** set aside requests still waiting from the old folder. They are not lost: if the same file turns up in a folder you use later, it is reviewable again. The files in the folder are never moved, edited or deleted by stopping.

### A file that is still being saved

A file saved by a slow sync or a script can be half written. The app waits until a file has stopped changing for a couple of seconds before it reads it, and says how many are still being saved. A file that stays unfinished is listed under **Files that could not be used** with the reason. When it is saved again, the corrected file is checked as a new request.

### Proofs in the folder

By default the app writes a `Proofs` folder inside the one you chose: a PNG of each request's proof and a small `.status.json` saying whether it is waiting for review, added to the queue or declined. The requester can look there without asking you. The names come from a digest of the request, never from its text. Turn this off with **Write proofs to a “Proofs” folder inside it**. The app never reads `Proofs`.

### If the folder goes away

If the folder is deleted, moved to the Bin, on a disk that is not connected, or the app loses permission to read it, the Label Requests window and the Queue banner say so. Requests already received stay in the list and you can still decline them, but **Add to Queue** is unavailable for requests from that folder until it can be read again. A folder that was moved or renamed is found again automatically. If you recreate a folder at the same place, the same requests are recognised and nothing is added twice.

## Writing a request

A request is a small JSON file:

```json
{
  "version": 1,
  "id": "pantry-0042",
  "requester": "Sam",
  "text": "Red lentils\nBest before 2027-03",
  "icon": "wheat",
  "qr": "https://example.com/pantry/42",
  "lengthMM": 60,
  "copies": 2
}
```

| Field | Required | Meaning |
|---|---|---|
| `version` | Yes | Always `1`. |
| `text` | Unless `qr` is given | Up to three lines and 200 characters. |
| `icon` | No | A name from the bundled icons (`e11print icons <words>` lists them). An unknown name is refused, not ignored. |
| `qr` | No | Text or a web address to draw as a QR code, up to 300 characters. |
| `lengthMM` | No | 20 to 120. Leave it out to size the label to its content. |
| `copies` | No | 1 to 50. Default 1. |
| `id` | No | The sender's own key, up to 64 letters, digits, dots, dashes or underscores. Asking again with the same `id` is the same request. |
| `requester` | No | Who asked, shown to you while you review. It does not change the label. |

Any other field is refused, so a request cannot carry a path, a command or a template file. The label is drawn the same way as Quick Label, so a request produces the dots Quick Label would.

### Sending the same request twice

- The same `id` with the same label is one request, however many times and under whatever file name it arrives, including after you restart the app.
- The same `id` with a different label is refused and the first request stands. Use a new `id` for a new label.
- Without an `id`, identical file contents are one request. The same label arriving again while it is still waiting for review is also one request. After you have decided, a deliberate repeat from Shortcuts is a new request.
- A request you declined or added stays that way if its file is copied, renamed, saved again or opened again. Edit the label and give it a new `id` to ask again.
- Renaming a file or moving it to another folder you use changes nothing. If a waiting request's file is moved out of the folder, the request stays in the list marked “The file is no longer in the folder”, and you can still review it.

## Review

Each waiting request shows the label proof, its length, copies and tape, who asked and where it came from, and any warning such as clipped text.

- **Add to Queue** puts exactly that proof in the print queue, with the copies requested, and does nothing else. It cannot be done twice. If the label no longer draws the way it did when it was shown, it is not added.
- **Decline** removes it from the list and keeps a record so the same file does not come back.

Earlier requests are kept under **Earlier requests**, newest first. The app remembers the last 500 decisions; a request you have not decided is never forgotten.

## Shortcuts

The Mac app provides two request actions. Neither queues or prints. Two more, Suggest Label Ideas and Describe a Label, are in [Using Supvan Print from other apps](INTEGRATIONS.md#siri-and-shortcuts-actions).

- **Preview Label** draws the proof and returns it as a PNG image you can show, save or send. It records nothing.
- **Request a Label** adds a request to the review list and returns the proof. It takes the same fields as a request file, including **Request ID**, so running a shortcut twice with the same ID is one request. It uses the same checks and refuses the same things.

Both appear in Shortcuts under the Supvan Print app when the installed app includes the actions (see below).

A shortcut can also write a `.supvanrequest` file into the request folder, for example from an iPhone through a shared or synced folder.

### If the actions do not appear

Shortcuts reads the actions from `Metadata.appintents` inside the app bundle. SwiftPM does not produce it, so `make app` adds it with Xcode's `appintentsmetadataprocessor` when Xcode is installed (the Command Line Tools alone are not enough), and says whether it did. If your build was made without Xcode, or by `swift build` alone, rebuild with `make app`, move the app to `/Applications` and open it once; the Shortcuts app then lists the actions.

## Opening a request file

Double-click a `.supvanrequest` file, or choose **Open With → Supvan Print**. The app adds it to the review list and opens the Label Requests window. Opening a file never adds it to the queue and never prints it. A file that is invalid, too large or not an ordinary file is explained and records nothing.

## What this does not do

- It does not print, feed or contact the printer for any request, at any stage before you choose Print in the queue.
- It makes no network connection and listens on no port.
- It does not read images, spreadsheets or templates from the folder. Use **Add Images**, the Designer or a spreadsheet import for those.
- It does not sign anyone in, check who wrote a file, or tell a requester anything except through the optional `Proofs` folder. Anyone who can write to the folder can ask for a label, so choose a folder only the right people can write to.

## Where things are stored

The list of requests and what you decided is `label-requests.json` in `~/Library/Application Support/SupvanMac/`. The chosen folder is remembered in the app's preferences as a bookmark so a moved folder is found again. A damaged `label-requests.json` is left untouched and the window says so.
