# CLAUDE.md

Guidance for Claude Code (claude.ai/code) in this repository.

## Rules that override everything below

All agent, protocol-parity and hardware-safety rules live in [AGENTS.md](AGENTS.md).
Follow it in full and copy its rules into every subagent brief.

@AGENTS.md

The ones most likely to be broken by accident:

- Protocol bytes are never guessed. Port from a pinned reference, verify against
  golden digests, then print (AGENTS.md section 1).
- Never print on real hardware without the owner's go-ahead in this session. Use `--simulate`.
- Never touch `Tests/SupvanCoreTests/Fixtures/` or `LZMAEncoder.swift` to make a test pass.
- Never merge without code-owner approval and a clean automated review (AGENTS.md section 3).

## Commands

```sh
swift build                                   # all targets (macOS); SupvanCore + CLI stub on Linux
swift test                                    # unit + golden tests; runs on Linux too
swift test --filter GoldenE11Tests            # just the vendor-parity digests
swift run e11print test-pattern --simulate    # full print flow against the simulated printer
make app                                      # dist/Supvan Print.app (macOS)
make linux-test                               # tests in the swift:6.2 Docker image
```

## Layout

| Path | What |
|---|---|
| `Sources/SupvanCore/` | Pure Swift. `Protocol/` framing, buffers, replies. `LZMA/` encoder port and decoder. `Driver/` channel, print flows, simulated printer. `Raster/` bitmaps, layout, test pattern. `Lineup.swift` model tables. |
| `Sources/SupvanMac/` | CoreBluetooth transport, image loader, frame log. |
| `Sources/e11print/` | CLI. |
| `Sources/SupvanPrintApp/` | SwiftUI app. |
| `Tests/SupvanCoreTests/` | Golden scenarios (read-only fixtures), unit tests. |
| `docs/adr/` | Decisions. |
