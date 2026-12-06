# MCP server

`supvan-mcp` lets Claude (or any MCP client) check the printer, preview labels at true dot size, and print them, so you don't need the app. It talks MCP over stdio. The design and its safety model are in [ADR 0002](adr/0002-mcp-server.md).

> Status: experimental. The E11 encoder has not printed on hardware yet ([M0](https://github.com/adavenport-ops/supvan-mac/milestone/1)). Use `--simulate` until it has.

## Build

```sh
swift build -c release --product supvan-mcp
# binary: .build/release/supvan-mcp
```

## Connect a client

**Claude Code**

```sh
claude mcp add supvan -- "$PWD/.build/release/supvan-mcp"
# or try it without a printer:
claude mcp add supvan-sim -- "$PWD/.build/release/supvan-mcp" --simulate
```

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
