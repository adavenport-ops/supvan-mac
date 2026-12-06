# Roadmap

Tracked as [milestones](https://github.com/adavenport-ops/supvan-mac/milestones) and issues; this page is the summary. **M0 gates everything**: every feature builds on the encoder, so nothing ships to users until real prints confirm it.

| Milestone | Goal | Issues |
|---|---|---|
| **M0 Hardware validation (gate)** | First real E11 prints; verify the density and paper bytes; settle ADR 0001 | #5, #6, #7 |
| M1 MCP server | Print and automate from Claude, no app needed ([docs/MCP.md](docs/MCP.md)) | #8, #9, #10 |
| M2 Data-driven printing | One label per CSV or Excel row | #11, #12 |
| M3 Label templates | Text, icons, barcodes, QR, fields; starter set | #13, #14 |
| M4 Label designer | True-dot SwiftUI canvas that saves templates | #15 |
| M5 Icon and logo library | Fast search; Lucide, Tabler and Material plus original 1-bit glyphs; Simple Icons logos with a trademark notice | #16, #17 |
| M6 Lineup | E12 in the CLI and app, then E10/T10, T50/T80, the USB families | #18, #19, #20 |

## Licensing rules for assets

- Icons ship only under permissive licences (ISC, MIT, Apache-2.0, CC0), each recorded in NOTICE.md.
- SF Symbols can't be redistributed in an open repository, so they are not included.
- Brand logos keep their owners' trademarks, so they are for nominative use only. See TRADEMARKS.md once #17 lands.
- Original icons ship under this repository's MIT licence.

Want to help? Pick an issue labelled `good first issue` or `help wanted`, or file a printer bring-up report.
