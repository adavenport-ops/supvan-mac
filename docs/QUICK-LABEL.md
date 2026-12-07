# Quick Label

For the label you need now: a shelf, a cable, a box. No queue, no designer.

## In the app

Press **Option-Command-L** from any app (or choose Quick Label in the menu bar extra or the File menu).

| Key | Action |
|---|---|
| Return | Print |
| Shift-Return | Insert a new line (up to 3 lines) |
| Command-Return | Stage in the print queue |
| Tab | Pick the first matching `:icon` suggestion |
| Option-Command-Q | Toggle a companion QR code |
| Up / Down | Walk the last ten labels (Option-Up/Down when multiline) |
| Escape | Close |

The preview is the true dots that will print. The panel takes one to three lines, inline `:word` icon lookups (such as `:router` or `:cable`), an optional companion QR code and an explicit **Paste URL as QR** action. Pasting ordinary text keeps regular text; pasting an `http`/`https` URL or `WIFI:` string offers an opt-in QR pill without auto-printing. The label picks the largest bold face whose lines fit 88 of the 96 head dots, then the shortest length in whole millimetres that holds the text, between 20 and 120 mm. Settings (tape, density, profile) come from the main window.

In the print queue, **Paste** (`Command-V`) keeps pasting images and regular text, while **Edit → Paste URL as QR** (`Option-Shift-Command-V`) and **More Actions → Paste URL as QR** explicitly stage a clipboard URL as a QR label with live preview.

## Private label mode (opt-in)

Tick **Private** in Quick Label when printing sensitive labels such as Wi-Fi passwords, passcodes, PINs or private QR codes (an opt-in suggestion pill also appears when a `WIFI:` password or credential pattern is detected; private mode stays off by default).

- **Scope:** Private text, QR content and rendered dots are excluded from recent Quick Labels, persisted `queue.json`, `history.json`, **Reprint Last**, and per-frame protocol payload logs (data frames are redacted at source before reaching disk or the Debug panel). Aggregate tape usage in `print-usage.json` still updates.
- **Queueing privately:** Choosing **Queue (Session Only)** keeps the item in memory for the current session under the redacted name `Private label`, removes it upon completion, and never writes it to `queue.json`. If the app closes or crashes before printing, nothing sensitive remains on disk.
- **Source redaction:** Private printing is withheld if a shared logging path cannot redact payloads at source.

The hotkey uses Carbon `RegisterEventHotKey`, so it needs no Accessibility permission.

## Menu bar

The printer icon shows the connected printer, battery, any errors and the loaded tape, with:

- **Quick Label…** (Option-Command-L)
- **Reprint Last**: the last label printed from any window, at its length
- **Feed**
- **Household Kits…**, **Describe a Label…**, **Label Designer** and **Open Supvan Print**

## From the terminal

```sh
e11print quick "Spare cables"
e11print quick "Router" "Do not unplug" --icon router
e11print quick "Bin 4" --length 30 --simulate
```

Each argument is a line (three at most). `--icon` takes any name from `e11print icons <words>`. The CLI shows the label and asks before printing, as always.

## Layout rules

`QuickLabel.template(_:lengthMM:minMM:maxMM:icon:qr:)` in SupvanLabels builds an ordinary template, so the result can be opened in the designer or saved. Margins are 4 dots on the head axis and 8 at each end; an icon or companion QR sits at 88 dots with text beside it.
