# Using Supvan Print from other apps

Every way in opens a preview. None prints by itself: you press Return in Quick Label, or Print in the main window.

## Services menu

Select text in any app, then choose **Services > Print as Label** from the app menu or the right-click menu. Quick Label opens with that text. To give it a shortcut, go to System Settings > Keyboard > Keyboard Shortcuts > Services.

If the item does not appear, open Supvan Print once from /Applications, then log out and back in. macOS picks up new services at login.

## Links: Shortcuts, scripts and other apps

| Link | Opens |
|---|---|
| `supvanprint://quick?text=Spare%20cables` | Quick Label, filled in |
| `supvanprint://quick?text=Router&icon=router` | The same, with an icon (`e11print icons <words>` lists the names) |
| `supvanprint://designer?template=wifi-qr` | The designer with a starter, or `template=/path/to/file.json` |
| `supvanprint://setup` | Printer Setup |
| `supvanprint://item/<code>` | A household catalogue record, as printed in a label's QR ([Household catalogue](HOUSEHOLD.md)) |

In Shortcuts, use **URL** and then **Open URLs**. Put the text into the link with **URL Encode**. From a terminal:

```sh
open "supvanprint://quick?text=Bin%204"
```

Text is cut to three lines and 200 characters. There is deliberately no link that prints. Any web page can open a link, and tape is not free.

## Finder and the Dock

Drop PNG, BMP, GIF or TIFF files on the Dock icon, or use **Open With > Supvan Print**, and they join the print queue. A template `.json` opens in the designer.

## Shortcuts actions

The app provides two Shortcuts actions that run without opening a link: **Preview Label** (returns a PNG proof) and **Request a Label** (adds a request to a review list in the app). Neither queues or prints. [Label requests](LABEL-REQUESTS.md)

## Request files and a request folder

A `.supvanrequest` file opened from Finder joins the review list, and an optional folder you choose is checked for new ones. Both end in a review where you choose Add to Queue or Decline. [Label requests](LABEL-REQUESTS.md)

## Not yet

A Share extension, which needs an Xcode project target that this SwiftPM build doesn't have.
