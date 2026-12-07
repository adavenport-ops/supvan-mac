# Using Supvan Print from other apps

Every way in opens a preview. None prints by itself: you press Return in Quick Label, or Print in the main window.

## Services menu

Select text in any app, then choose **Services > Print as Label** from the app menu or the right-click menu. Quick Label opens with that text. **Services > Label Ideas** opens Describe a Label instead, with ideas already drawn for the selection. To give either one a shortcut, go to System Settings > Keyboard > Keyboard Shortcuts > Services.

If the item does not appear, open Supvan Print once from /Applications, then log out and back in. macOS picks up new services at login.

## Links: Shortcuts, scripts and other apps

| Link | Opens |
|---|---|
| `supvanprint://quick?text=Spare%20cables` | Quick Label, filled in |
| `supvanprint://quick?text=Router&icon=router` | The same, with an icon (`e11print icons <words>` lists the names) |
| `supvanprint://designer?template=wifi-qr` | The designer with a starter, or `template=/path/to/file.json` |
| `supvanprint://describe?text=spare%20keys%20for%20the%20shed` | Describe a Label with ideas drawn for the text (up to 500 characters). Without `text`, the sheet opens empty |
| `supvanprint://setup` | Printer Setup |
| `supvanprint://item/<code>` | A household catalogue record, as printed in a label's QR ([Household catalogue](HOUSEHOLD.md)) |

In Shortcuts, use **URL** and then **Open URLs**. Put the text into the link with **URL Encode**. From a terminal:

```sh
open "supvanprint://quick?text=Bin%204"
```

Text is cut to three lines and 200 characters. There is deliberately no link that prints. Any web page can open a link, and tape is not free.

## Finder and the Dock

Drop PNG, BMP, GIF or TIFF files on the Dock icon, or use **Open With > Supvan Print**, and they join the print queue. A template `.json` opens in the designer.

## Siri and Shortcuts actions

The app provides four actions. None queues or prints.

| Action | Siri phrase | What it does |
|---|---|---|
| **Suggest Label Ideas** | “Suggest label ideas in Supvan Print” | Takes your words, a photo, or both, and returns up to three idea proofs as PNG images. Siri asks what you are labelling. The photo is read on this Mac and not kept. Records nothing. |
| **Describe a Label** | “Describe a label in Supvan Print” | Opens Describe a Label with ideas drawn for your words. You pick one, compare layouts and apply it as usual. |
| **Preview Label** | “Preview a label in Supvan Print” | Draws one label's proof and returns it. Records nothing. |
| **Request a Label** | “Request a label in Supvan Print” | Adds a request to the review list. [Label requests](LABEL-REQUESTS.md) |

The phrases also work from Spotlight. Ideas are drawn on the label open in the designer, or on 50 mm tape when the app is not running.

### Label ideas from a photo in Finder

Make a shortcut once, then right-click any photo in Finder:

1. In Shortcuts, create a shortcut named “Label Ideas”. In its details, turn on **Use as Quick Action** and **Finder**, and set it to receive **Images**.
2. Add **Suggest Label Ideas** and set **Photo** to **Shortcut Input**.
3. Add **Quick Look**.

Right-click a photo of a jar, a box or a cable, then choose **Quick Actions > Label Ideas**. The proofs open in Quick Look. To make one, use **Describe a Label** in the app.

## Request files and a request folder

A `.supvanrequest` file opened from Finder joins the review list, and an optional folder you choose is checked for new ones. Both end in a review where you choose Add to Queue or Decline. [Label requests](LABEL-REQUESTS.md)

## Not yet

A Share extension, widgets and Control Centre controls. Each needs an Xcode project target with an app extension, which this SwiftPM build doesn't have. Siri on iPhone needs an iOS app.
