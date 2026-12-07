# Phone capture (offline walk-around lists)

List what needs a label on your phone while you walk around, then bring the list to the Mac. The Mac shows every item, you review it, and only then does it add labels to the queue. The file the phone makes is called a **capture manifest**. Nothing is sent over a network, there is no account, and nothing prints until you print from the queue.

This is the shared first step of the [mobile plan](MOBILE-PLAN.md). It adds no Bluetooth to a phone and no listener to the Mac. Each of those needs its own qualification.

## What you do

1. On the Mac choose **File → Phone Capture…** (or **Import a List from Your Phone…** in an empty queue) and **Save Capture Page…**. This writes one small `.html` file.
2. Move it to the phone: AirDrop, Files, a cable, a shared folder, or a message to yourself.
3. Open it on the phone. Add each item with how many labels it needs, an optional date and an optional note. Tap Edit to correct an item; remove one and undo it. The page keeps your list on the phone and shows the manifest it will send.
4. Tap **Share or save file**. The phone's share sheet opens where the browser allows it; otherwise the file is saved to Downloads. **Copy as text** is the last resort.
5. Move the `.supvanmanifest.json` file to the Mac and open it: choose **File → Phone Capture… → Choose List File…**, or drop it on the app or its Dock icon, or use Open With → Supvan Print. (A double-click still opens your usual JSON app. Text lists open only from the chooser.) Review the items and the label preview, then **Add to Queue**.
6. Optional: select items in the review list (or none, for all) and choose **Save as Label Requests…**, then pick the folder your [label request inbox](LABEL-REQUESTS.md) reads. Each item is written as its own single-label `.supvanrequest` file for review there. This queues and prints nothing.

Opening the same list again is held back with the date it was staged, until you tick **Stage again**. Exporting an unchanged list again later counts as the same list (only the export time differs). An edited list warns that an earlier version was staged and adds its labels again if you confirm.

## Launching the page on each platform

The page is a single self-contained file that needs no internet. How a phone opens a local file differs, and this is the honest state of it:

| | What to do | Status |
|---|---|---|
| Android (Chrome) | Open the file from Files or Downloads and choose Chrome. Chrome shows it from a `content://` address. | Not tried on a device. The page copes with a browser that will not keep data: it says so, and the exported file is the record. |
| iPhone / iPad | iOS has no built-in way to run a local web page. The Files Quick Look preview does not run JavaScript. Open the file in an app that does (a file manager with a web viewer), or use the typed list below. | Not tried on a device. Do not rely on the page on iOS without trying it first. |
| Any phone, no page | Type one item per line in any notes app, such as `Smoked Paprika, 2`, `Oregano x3` or `Name, 2, 2027-03-01, note`, and save or share it as a text file. The Mac opens it like any capture manifest and says what it merged. | Tested on the Mac side with the same parser and review. |

If you can host the page yourself later, the same file works unchanged from any web address and can then be added to a phone's home screen. This change does not add hosting, sign-in or an installed app.

## What the file is

An open, documented JSON file (`supvan.capture-manifest/1`, extension `.supvanmanifest.json`). It is data, not a command, and the Mac re-checks everything in it.

```json
{
  "schema": "supvan.capture-manifest/1",
  "id": "f6e20ab9-088a-4129-a6c2-6f6ec5ce8289",
  "title": "Pantry walk",
  "createdAt": "2026-12-07T02:30:23Z",
  "items": [
    {"id": "…uuid…", "name": "Smoked Paprika", "quantity": 5, "date": "2027-03-01", "note": "Shelf 3"},
    {"id": "…uuid…", "name": "007 Bond Spice Mix", "quantity": 5}
  ],
  "digest": "…64 hex characters…"
}
```

- `name` is kept exactly as typed. Leading zeros, case, accents and other scripts are not changed. Only spaces at either end are removed on the phone; the Mac refuses text that has them.
- `date` is a calendar date, `YYYY-MM-DD`, validated as a real date (no 30 February). It is never a time, so no time zone can move it. It prints on a second line as written. `createdAt` is UTC; the Mac shows it in local time with the zone, such as `2026-12-06 18:30 PST`.
- `note` is for the reviewer and does not print.
- `digest` is a SHA-256 over every field. The Mac refuses a file whose digest does not match, so a damaged or hand-edited file is never opened quietly. The page and the Mac compute it the same way, and a test holds them together.

### Limits (the same on the phone and the Mac)

| Limit | Value |
|---|---|
| File size | 64 KiB |
| Items | 100 |
| Labels per item | 1 to 50 (whole numbers), the same cap as a request in the local inbox |
| Labels per list | 500 |
| Name, list name | 60 characters (Unicode code points) |
| Note | 80 characters |
| Dates | real dates, 1970 to 2199 |
| Hidden or control characters, line breaks | refused |
| Same name and date twice | refused; the page adds to the first entry instead. The same name with another date is a separate item. Names are compared ignoring case. |

An error names the item or line. The Mac stages all of a list or none of it.

## Relationship to the label request inbox

The local request inbox (`docs/LABEL-REQUESTS.md`) owns the single-label request: one `.supvanrequest` file with text, copies, an optional icon or QR, an `id` and a requester, a 16 KB cap and strict keys. A capture manifest is a different thing, an ordered walk-around of items in one file with a checksum, so it has its own type (`CaptureManifest`), schema, extension and record file (`capture-manifests.json` here, `label-requests.json` there) and does not reuse the inbox's names.

It reuses the inbox's vocabulary and limits, and each item translates to exactly one inbox request (`CaptureManifest.inboxRequests(selecting:)`, shown in the app as **Save as Label Requests…**):

| Inbox field | From the item |
|---|---|
| `version` | `1` |
| `id` | the item's identifier |
| `requester` | the manifest's list name |
| `text` | the name, then the date on its own line |
| `copies` | the quantity (1 to 50, the inbox's own cap) |

Identity is stable so a duplicate transfer is the same request. Items made on the phone keep their identifier through every re-export and reopen. A typed text list has no identifiers, so its list and item identifiers are derived from its content (line endings and import time do not matter). The bytes written are identical every time (sorted keys), a file already in the folder with the same bytes is left alone, and a file for the same item with different content is not replaced, because the inbox keeps the first request for an id. A different manifest never reuses another's ids.

Until both types are on one branch, compatibility is held by a JSON fixture (`capture-manifest-v1.inbox-requests.json`, derived from the manifest fixture by a separate script in the inbox's documented shape) and a test of the documented field limits. When they meet, the inbox's own decoder can replace those checks with a direct decode. Both are separate from the bridge job contract in [Local bridge and Bluetooth handover](BRIDGE-AND-HANDOVER.md), which carries finished dots.

## Privacy

The page has no network access: a content-security policy forbids every request, and a test checks that it contains no outside address or script. The list lives in the phone browser's storage for that page and in the files you export. Clear it with **Clear list**. The Mac keeps only a small record of which lists it staged (`capture-manifests.json`: list identifier, checksum, title, count and time). Phone backup and browser data rules are the phone's own and are not changed here.

## What is tested

- The page's logic runs in the Swift tests through the system JavaScript engine, using the same script the phone gets. It must agree with the Swift code on the digest, the file text and the accept-or-reject decision for names, quantities, dates, notes, duplicates and sizes, including emoji, composed and decomposed accents and right-to-left text.
- A file the browser wrote is a fixture (`Tests/SupvanLabelsTests/Fixtures/capture-manifest-v1.json`) and must open on the Mac with byte-identical re-encoding. Its items must translate to the inbox request fixture exactly, with the same bytes however many times they are transferred, re-exported or read under another name.
- Transfer and durability: write, read back from a temporary directory and compare; a tampered, truncated, oversized or foreign file is refused with a reason; the staged-lists record survives relaunch, is never replaced when unreadable, and is bounded.
- Mac flow: review, stage, repeat and changed-list handling, fixed or automatic length, and routing a dropped `.json` by content. The model tests do not print or touch a printer.
- The page was driven in Chromium with phone viewports and touch (a Pixel-sized and an iPhone-sized screen, light and dark): add, merge a duplicate, edit, remove and undo, reload, add with the network disabled, export, reopen, and reject a tampered file, with no network requests and no console errors. This was an emulation in a desktop browser, not a phone.
- The sheet was drawn light and dark with `SupvanPrint --snapshots`.

## Not done and not claimed

No physical iPhone or Android trial, no iOS or Android simulator run (neither can run here), no WebKit run, no mobile Bluetooth, no listener on the local network. Those need independent qualification, as does any later app. Opening the page from the iOS Files app is expected not to work and is not claimed.
