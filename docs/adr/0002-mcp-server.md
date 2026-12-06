# ADR 0002: MCP server design

- Status: Accepted
- Date: 2026-12-06
- Issue: #8

## Context

The project wants Claude and other MCP clients to print labels and run automations without opening the app. Two things make that riskier than a normal tool:

- Printing uses tape and can't be undone.
- A model can call tools without a person watching each call.

## Decision

1. **Zero dependencies.** `SupvanMCP` implements the small part of MCP we need: JSON-RPC 2.0 over newline-delimited stdio with `initialize`, `ping`, `tools/list` and `tools/call`. The official Swift SDK needs Swift 6.1 and brings a dependency tree. For a public hardware driver, a supply chain we can read in one sitting is worth more than SDK features we don't use. If we later need resources, prompts or HTTP transport, we'll revisit.
2. **Printing takes two calls.** `print_labels`, and `test_pattern` with `print: true`, only stage a job: they return the preview PNGs and a `job_id`. Only `confirm_print` with that `job_id` and `confirm: true` sends anything to the printer. Jobs expire after 10 minutes and print once. No tool prints in a single call.
3. **Previews show what prints.** Preview images are the printed dots, after thresholding and end trimming, encoded as 1-bit PNG at 2x with nearest-neighbour scaling. That's the same truth the app shows.
4. **stdio only in v1.** No network listener, so the server is only reachable by the client that launched it.
5. **Logs.** stdout carries only JSON-RPC. Diagnostics go to stderr, and every frame goes to the same frame log as the CLI.
6. **Linux-testable core.** Protocol, tools and PNG encoding live in `SupvanMCP` and run against `SimulatedPrinter` in CI. CoreBluetooth and ImageIO stay in the macOS executable.

## Consequences

- Clients see five tools: `printer_status`, `preview_label`, `print_labels`, `test_pattern` and `confirm_print`.
- MCP protocol changes are ours to track. `MCPServer.supportedVersions` lists the versions we answer to.
- The confirmation step adds friction by design. Automations (#9) must keep a human-approved or explicitly configured path. They must never bypass `confirm_print`.
