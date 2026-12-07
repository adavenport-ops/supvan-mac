# Back up and restore your library

Your personal templates (**My Templates**), their tags and menu-bar pins, your pixel stamps and the artwork embedded in those labels can be saved to one ordinary file and restored on this or another Mac. Use it before reinstalling, when moving to a new Mac, or to share a set of labels with someone.

## Export

1. In the Designer, open **Templates → Export Library Backup…**, or open **Browse Template Library…** and choose **Backup → Export Library Backup…**.
2. Choose where to save. The suggested name is `Supvan Library Backup <date>.json`.
3. The app reports how many templates and stamps it saved.

**Backup → Include saved field values** is on by default. A template can keep values you typed in the Designer for later jobs. Turn it off to leave those out, for example before sharing the file; the template's own example values stay. The file never changes your library.

## Restore

1. Open **Templates → Restore from Backup…**, or **Browse Template Library… → Backup → Restore from Backup…**, and choose the file.
2. The app checks the file and shows a preview. Nothing has changed yet. Each item is one of:

| Status | Meaning | What restore does |
|---|---|---|
| **New** | Not in your library | Adds it with its own id and name |
| **Already here** | The same content is already in your library | Skips it, and cannot be selected |
| **Differs** | The id or name is used by something with different content | Keeps both: adds the incoming item as **“Name (imported)”** (then “Name (imported 2)” and so on) |

3. Untick anything you do not want, then choose **Restore Selected**.

Restoring only adds. Nothing in your library is replaced or deleted, and the preview names the item each conflict clashes with. Restoring the same file again adds nothing: identical items are recognised, including a copy that an earlier restore added as “(imported)”. Tags and pins on an item that is **Already here** are left as they are.

Stamps appear in **My Stamps** and keep their dots exactly. Templates keep their embedded images; a restored template is a normal `my:<slug>` template for the Designer, the CLI and MCP.

## What the file holds

A JSON file with `"format": "supvan-library-backup"` and `"version": 1`. It holds, for each template, its id (`slug`), the full version-1 template (see [TEMPLATES.md](TEMPLATES.md), embedded images included), tags, pin state and last-saved time, and for each stamp its id, name, dots and dates. It holds no file paths, queue, print history, printer, settings or reminders.

## Safety limits

The app checks the whole file before it touches your library, and refuses a file that:

- is not a regular file, is larger than 32 MB, or is not valid JSON in this format;
- was made by a newer backup format (update the app to restore it);
- has more than 2,000 templates, 500 stamps, 5,000 layers in one template, or 24 tags on one template;
- has item counts that do not match its contents (a truncated or edited file), a repeated id, or an id that is not lowercase letters, digits and hyphens (so an id can never name a path);
- has a template that fails the normal template checks (size, tape, geometry, image data), or a stamp that is blank, outside 16 to 88 dots a side, or has damaged dots.

A refused file changes nothing. If one item cannot be written during a restore, the app reports it and carries on with the rest. Stamps are written to `stamps.json` in one step, and a stamp file that cannot be written leaves your stamps as they were.

Related: [Designer](DESIGNER.md#pixel-stamps), [Templates](TEMPLATES.md).
