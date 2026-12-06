# MCP server

`supvan-mcp` lets Claude (or any MCP client) check the printer, preview labels at true dot size, and print them, so you don't need the app. It talks MCP over stdio. The design and its safety model are in [ADR 0002](adr/0002-mcp-server.md).

## Connect from the installed Mac app

Open **Printer → Connect an MCP client** to copy the configuration for a JSON-based client. For Codex or Claude Code, register the bundled executable with the client you use.

```sh
codex mcp add supvan -- "$HOME/Applications/Supvan Print.app/Contents/MacOS/supvan-mcp"
claude mcp add supvan -- "$HOME/Applications/Supvan Print.app/Contents/MacOS/supvan-mcp"
```

Append `--simulate` to the server command for a paper-free trial. If the app holds the printer’s Bluetooth connection, disconnect in the app before confirming a physical job from a client. Developers can also build the standalone server with `swift build -c release --product supvan-mcp`.

## Describe a household label

Ask your client to make two 45 mm labels reading “Red lentils” with “Dry goods” below. It can call `print_labels` directly with these arguments.

```json
{"description":"A framed label reading “Red lentils” with “Dry goods” below.","length_mm":45,"copies":2}
```

The server returns a PNG proof, the estimated 90 mm of continuous tape and a job ID. After you approve the proof, the client calls `confirm_print` in the same server session. Use `preview_label` with the same arguments for a preview only. Both tools use the Designer’s built-in interpreter and support quoted text, named icons, borders and QR data.

**Claude Desktop**: add this to `claude_desktop_config.json`:

```json
{
  "mcpServers": {
    "supvan": { "command": "/absolute/path/to/supvan-mcp" }
  }
}
```

macOS asks for Bluetooth permission the first time the server connects. Close the Katasymbol phone app first, because the printer takes only one connection.

## Options

| Flag | Meaning |
|---|---|
| `--simulate` | Use the simulated printer; nothing reaches hardware |
| `--printer <uuid>` | Connect to this printer (from `e11print scan`) |
| `--log <path>` | Frame log path (default `~/Library/Logs/SupvanMac/frames-YYYY-MM-DD.log`) |

## Tools

| Tool | Prints? | What it does |
|---|---|---|
| `list_templates` | No | Starter templates with their fields and sample values |
| `search_icons` | No | Icons by name or tag, with a preview sheet |
| `printer_status` | No | Model, firmware, battery, loaded tape, errors |
| `preview_label` | No | PNG(s) rendered exactly as they would print, with warnings |
| `print_labels` | Stages only | Same as preview, plus a `job_id` |
| `test_pattern` | Preview, or stages with `print: true` | The 50 mm bring-up pattern |
| `confirm_print` | **Yes** | Prints a staged job; needs `job_id` and `confirm: true` |

Common arguments: `tape` (`continuous` or `die-cut`), `density`, `copies`, `profile` (`e-series` or `g15`), `length_mm`, `threshold`. For images: `path`, `paths` or `folder`. For templates: `template` or `template_json`, with `data` (a .csv, .tsv or .xlsx path, plus `sheet` for workbooks), `records` or `fields` (docs/TEMPLATES.md).

## Why two calls

Printing uses tape and can't be undone. The model has to show you the preview and get a yes before it calls `confirm_print`. A staged job prints once and expires after 10 minutes.

Confirmed physical MCP prints appear in the Mac app’s History. Search for the label name or **MCP**. **Reprint Last** sends one copy of the last confirmed page, including after an interrupted batch. History embeds the approved artwork so you can remove the source file.
The server releases Bluetooth after status checks and print attempts so the Mac app can take the next connection.

### Numbered labels

Use a template with a `series` argument to number up to 200 labels. Pass the same arguments to `preview_label` and `print_labels`. For six 45 mm storage labels, use:

```json
{
  "template": "numbered-storage",
  "series": { "field": "number", "first": "BIN-001", "count": 6 }
}
```

The result lists every identifier and the estimated tape and shows the first three proofs. For equipment tags, select `asset-tag-qr`, number its `asset` field and provide `name` and `owner` in `fields`. The identifier changes in both text and QR artwork. Stage and confirm the job as usual.
