# Quick Label

For the label you need now: a shelf, a cable, a box. No queue, no designer.

## In the app

Press **Option-Command-L** from any app (or choose Quick Label in the menu bar extra or the File menu).

| Key | Action |
|---|---|
| Return | Print |
| Up / Down | Walk the last ten labels |
| Escape | Close |

The preview is the true dots that will print. The panel takes one line; for two or three lines use `e11print quick` or the designer. The label picks the largest bold face whose lines fit 88 of the 96 head dots, then the shortest length in whole millimetres that holds the text, between 20 and 120 mm. Settings (tape, density, profile) come from the main window.

The hotkey uses Carbon `RegisterEventHotKey`, so it needs no Accessibility permission.

## Menu bar

The printer icon shows the connected printer, battery, any errors and the loaded tape, with:

- **Quick Label…** (Option-Command-L)
- **Reprint Last**: the last label printed from any window, at its length
- **Feed**
- **Label Designer…** and **Open Supvan Print**

## From the terminal

```sh
e11print quick "Spare cables"
e11print quick "Router" "Do not unplug" --icon router
e11print quick "Bin 4" --length 30 --simulate
```

Each argument is a line (three at most). `--icon` takes any name from `e11print icons <words>`. The CLI shows the label and asks before printing, as always.

## Layout rules

`QuickLabel.template(_:lengthMM:minMM:maxMM:icon:)` in SupvanLabels builds an ordinary template, so the result can be opened in the designer or saved. Margins are 4 dots on the head axis and 8 at each end; an icon sits at the left at 88 dots and the text is left-aligned beside it.
