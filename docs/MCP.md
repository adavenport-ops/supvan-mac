# MCP server

`supvan-mcp` lets Claude (or any MCP client) check the printer, preview labels at true dot size, and print them, so you don't need the app. It talks MCP over stdio. The design and its safety model are in [ADR 0002](adr/0002-mcp-server.md).

## Connect from the installed Mac app

Open **Printer → Connect an MCP client** to copy the configuration for a JSON-based client. For Codex or Claude Code, register the bundled executable with the client you use.

```sh
codex mcp add supvan -- "$HOME/Applications/Supvan Print.app/Contents/MacOS/supvan-mcp"
claude mcp add supvan -- "$HOME/Applications/Supvan Print.app/Contents/MacOS/supvan-mcp"
```

Append `--simulate` to the server command for a paper-free trial. When `Supvan Print` is idle, it automatically yields Bluetooth to local `supvan-mcp` requests and restores afterwards; pass `{"cached": true}` to `printer_status` to read cached read-only telemetry without opening Bluetooth. See [Local bridge and Bluetooth handover](BRIDGE-AND-HANDOVER.md) for the loopback bridge contract and handover details. Developers can also build the standalone server with `swift build -c release --product supvan-mcp`.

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

## Suggest label ideas

`suggest_label_ideas` takes loose words and returns up to five rendered ideas for one label length, the same ideas Describe a Label shows on the Mac.

```json
{"description":"smoked paprika, opened today","length_mm":40,"limit":3}
```

Each idea has its title, subtitle, icon, date offset, QR data, the printed title height (`title_cap_height_mm`) and a `template_json`. Show the PNG proofs, let the person choose, then pass that `template_json` to `preview_label` or `print_labels`. The tool only renders; staging still needs `print_labels` and printing still needs `confirm_print`. Quoted text is copied verbatim.

## Options

| Flag | Meaning |
|---|---|
| `--simulate` | Use the simulated printer; nothing reaches hardware |
| `--printer <uuid>` | Connect to this printer (from `e11print scan`) |
| `--log <path>` | Frame log path (default `~/Library/Logs/SupvanMac/frames-YYYY-MM-DD.log`) |
| `--client-id <id>` | Client identifier for scoped local quota accounting (default `supvan-mcp`) |
| `--max-job-copies <n>` | Optional per-job cap on total label copies (`pages × copies`) |
| `--max-job-tape-mm <mm>` | Optional per-job cap on estimated tape in millimetres |
| `--max-client-copies <n>` | Optional per-client rolling-window cap on label copies |
| `--max-client-tape-mm <mm>` | Optional per-client rolling-window cap on estimated tape in millimetres |
| `--limit-window-seconds <s>` | Rolling quota window in seconds (default `86400`, max `604800`) |

## Tools

| Tool | Prints? | What it does |
|---|---|---|
| `list_templates` | No | Built-in starter templates and local personal templates (`my:<slug>`) with tags, pins, fields and samples |
| `inspect_template` | No | Layer IDs, dot bounds, unused printable regions, warnings and 1-bit proof for a template |
| `patch_template` | No | Atomic edits (`resize_text`, `move`, `nudge`, `place_edge`, `align`, `swap_icon`, `border`, `resize_length`, etc.) via `TemplateEditor`, returning updated `template_json` and 1-bit proof |
| `search_household_catalogue` | No | Find household catalogue items by name, room or location; read-only, no notes returned ([Household catalogue](HOUSEHOLD.md#mcp)) |
| `lookup_household_item` | No | Resolve a `supvanprint://item/<code>` link or code to its record; read-only |
| `suggest_label_ideas` | No | Up to five rendered label ideas from loose words, each with its fields, title height and `template_json` |
| `search_icons` | No | Icons by name or tag, with a preview sheet |
| `printer_status` | No | Model, firmware, battery, loaded tape, errors |
| `preview_label` | No | PNG(s) rendered exactly as they would print, with scan preflight and warnings |
| `batch_contact_sheet` | No | Paginated numbered contact-sheet PNG proof (up to 24 labels/page), full batch manifest, tape total and optional roll usage |
| `print_labels` | Stages only | Same as preview, plus a `job_id` |
| `test_pattern` | Preview, or stages with `print: true` | The 50 mm bring-up pattern |
| `confirm_print` | **Yes** | Prints a staged job; needs `job_id` and `confirm: true` |

Common arguments: `tape` (`continuous` or `die-cut`), `density`, `copies`, `profile` (`e-series` or `g15`), `length_mm`, `threshold`, `sensitive` (boolean, default `false`). For images: `path`, `paths` or `folder`. For templates: `template` or `template_json`, with `data` (a .csv, .tsv or .xlsx path, plus `sheet` for workbooks), `records` or `fields` (docs/TEMPLATES.md).

### Sensitive label mode (`sensitive: true`)

Pass `"sensitive": true` to `preview_label`, `print_labels`, `batch_contact_sheet` or `build_household_kit` for opt-in private printing:

- **Assistant diagnostics stay redacted:** Tool responses omit PNG raster images and redact label names, layout warnings, error details and scan-preflight payloads, returning dimensions, tape estimates, pass/fail preflight status and the `job_id` for `confirm_print`.
- **Zero history or frame payload logs:** `confirm_print` skips `history.json` completely and redacts all transmitted `DATA` frame payloads at source before they reach the frame log. If a host logging path cannot redact payloads at source, sensitive staging and printing are withheld before any command is sent.
- **Aggregate usage preserved:** `PrintUsageStore` continues updating confirmed label counts and remaining roll estimates without storing any label text or raster.

### Scoped local agent limits

By default, no extra agent caps are applied so existing configurations keep working unchanged. Pass any combination of `--client-id`, `--max-job-copies`, `--max-job-tape-mm`, `--max-client-copies`, `--max-client-tape-mm` and `--limit-window-seconds` to bound single-job and rolling-window per-client usage. Aggregate client totals are persisted in `agent-quota.json` with zero label text or artwork.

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

### Batch contact sheet and scan preflight

Call `batch_contact_sheet` with any `preview_label` input (such as a `series`, `records` or CSV/XLSX `data` batch) to get one bounded 1-bit contact-sheet PNG (up to 24 labels per page) plus a complete numbered manifest listing every identifier, copy count and total tape estimate. For batches larger than 24 labels, pass `page` (`1..N`) and optional `page_size` (`1..24`); no labels are silently omitted. Pass `remaining_roll` (or `printer_id` and optional `roll_tag` to read `PrintUsageStore`) to include tracked roll usage percentage and shortage warnings.

`preview_label` and `print_labels` automatically run scan preflight on rendered printer dots for QR and Code 128 layers, checking quiet zones (4 modules for QR, 10 for Code 128), rotated codes, edge clipping and 1-dot thermal risk, plus on-device Apple Vision raw and simulated-bloom decoding on macOS.

## Browse icon collections

Call `search_icons` with `{"set":"home"}` for all 13 household storage and care pictograms and their preview sheet. Add `"query":"care"` or `"query":"pantry"` to narrow the results, or `"preview":false` to receive only names and tags. Use the returned qualified ID in a template to reproduce the exact artwork in the proof.

## Personal templates and interactive patching

Templates saved in **My Templates** on the Mac (`~/Library/Application Support/SupvanMac/Templates/`) appear in local `list_templates` under the `my:<slug>` namespace (for example `my:lunchbox-nut-free`), with their tags and pin state and without exposing filesystem paths. Filter `list_templates` with `query`, `tag`, `source` (`starter` or `personal`) or `pinned_only: true`, and pass `my:<slug>` as `template` to `preview_label`, `print_labels`, `inspect_template` or `patch_template`.

Use `inspect_template` to read layer indices/IDs (`el-0`, `el-1`, …), dot bounds, unused printable regions and clipping warnings. Use `patch_template` with a `patches` array (`resize_text`, `move`, `nudge`, `place_edge`, `update_field`, `resize_length`, `align`, `swap_icon`, `border`, `rotate`, `add`, `delete`, `reorder`) to adjust specific layers via `TemplateEditor` while leaving unrelated layers intact. `patch_template` never prints and never modifies files on disk; it returns the updated `template_json`, change summary, warnings and 1-bit PNG proof ready for `preview_label` or `print_labels`.

## Proposed hosted service

The installed helper currently uses stdio on the Mac. A first hosted release could offer icon discovery, starter templates and bitmap previews over Streamable HTTP. Remote requests would accept bundled template IDs and inline label data. Local paths and folders belong to the installed helper. Verify the first release by comparing PNG bytes from the same design locally and remotely, including a household icon and a date resolved at a fixed instant.

For physical output, a paired Mac could collect approved jobs over an outbound connection and send them to its Bluetooth printer. A staged job should bind the final artwork, printer, copy count and expiry to the approving user. Retrying a request should return its existing receipt. If the Mac loses contact after starting a label, show the uncertain result and require inspection before another print. Test this by interrupting the connection before and after the printer starts. The Mac should remain usable offline.

Use authenticated Streamable HTTP with an explicit origin policy and scoped access for previews, staging and approval. [MCP transports](https://modelcontextprotocol.io/specification/2025-11-25/basic/transports) · [MCP authorisation](https://modelcontextprotocol.io/specification/2025-11-25/basic/authorization)

## Reaching it from a web or phone assistant

`supvan-mcp` is stdio only. For assistants that need HTTP, the separate [local preview service](PREVIEW-SERVICE.md) offers preview and stage-only tools on loopback, with no printer access.
## Household kits

Call `build_household_kit` with `{"kit":"cable_pairs","items":[{"end_a":"Desk","end_b":"Switch"}],"copies":3}` to preview six 70 mm flags and their 420 mm tape estimate. Choose `spice_rack` with a list of names or `breaker_panel` with numbered circuit titles. A preview is the default. Pass `stage: true` to create a job for the existing confirmation step.

## Fill a template form and patch panel strips

Call `fill_template_form` with `{"template":"radio-unit-tag","values":{"unit":"R-07","channel":"Channel 4","holder":"Front desk"},"copies":3}` to preview a saved or starter template with only its fields changed. It applies the Mac app's Fill and Print Form review: every field needs a value, a QR code or barcode that would not scan is refused, and copies are 1 to 99. It never edits the template. `build_patch_panel_strip` with `{"ports":12,"pitch_mm":14.5,"labels":["NAS-01","Switch 1"]}` previews a graduated strip and reports its divider columns. Both preview by default; `stage: true` creates a job for the existing `confirm_print` step. See [FORM-STATION.md](FORM-STATION.md).

Use `suggest_label_project` with a short project description such as `{"project":"I want a wire label"}` over stdio or local HTTP. Each suggestion includes the starter ID, fields, length and icon. For the single-name wire flag, fill `wire-flag` with `{"name":"Monitor HDMI"}`. Preview via `fill_template_form` on stdio or `preview_label` with `template_id` and `fields` on HTTP. The suggestion tool reads the bundled catalogue and never stages a job.


### Review a project list

Call `build_project_label_set` over stdio or loopback HTTP. For example:

```json
{
  "project": "I'm organising my pantry",
  "items": [
    {"name": "Red lentils", "detail": "Dry goods", "copies": 2},
    {"name": "Plain flour"},
    {"name": "plain flour"},
    {"name": "Brown rice"}
  ]
}
```

The response includes row numbers, which matching entries were skipped, a printable contact sheet, a label count and estimated continuous tape. The example selects four labels and estimates 180 mm. Use `proof_order` to map contact-sheet positions back to source rows. For larger sets call again with a different `page`. Supply `existing_labels` to check known names, optionally in the form `Name · Detail`. The Mac app checks names in its own Queue and History.

To make edits, submit the revised name, detail, copies or include choice and review the updated proof. Set `include` to true to keep a duplicate deliberately. Once you have approved a version, resend its inputs with `stage: true` and its `review_id`. The stdio response contains one job for the usual `confirm_print`. Local HTTP creates one pending ticket per selected row, with its quantity, for review on the paired Mac. Projects use one size of continuous tape per set and add no dates automatically.
