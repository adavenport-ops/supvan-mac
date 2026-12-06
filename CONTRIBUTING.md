# Contributing

Thanks for helping. Hardware reports, bug fixes, docs and tests are all welcome.

## Ground rules

1. **Do not guess at the protocol.** Every byte the driver sends must trace to a
   reference (see [NOTICE.md](NOTICE.md)) or to a frame log from real hardware.
   Cite it in a code comment and in the PR.
2. **The golden tests are the contract.** `GoldenE11Tests` must stay green. Do not
   edit `Tests/SupvanCoreTests/Fixtures/e11-golden.json` or the scenarios to make a
   change pass. If the vendor behaviour really changed, that needs a new ADR and a
   regenerated fixture from the upstream oracle.
3. **Never skip, disable or loosen a test** to get CI green.
4. **Protocol changes need an ADR** in `docs/adr/`, plus a frame log
   (`~/Library/Logs/SupvanMac/`) from a real print that shows the effect.
5. Preserve native dots in the print path. Use the explicit [artwork preparation workflow](docs/ARTWORK.md) to convert high-resolution originals into a new label.
6. Keep `SupvanCore` free of Apple frameworks so it keeps building on Linux.

## Getting started

```sh
git clone https://github.com/adavenport-ops/supvan-mac && cd supvan-mac
swift build
swift test
swift run e11print test-pattern --simulate
```

No printer? `--simulate` and the app's Simulator toggle run the full print flow
against the emulated printer.

## Workflow

1. Open an issue first for anything bigger than a small fix, so we agree on the approach.
2. Fork, then branch from `main`: `fix/short-name`, `feat/short-name`, `docs/short-name`.
3. Commit with [Conventional Commits](https://www.conventionalcommits.org/):
   `fix(ble): retry notify subscription`, `docs: add die-cut photos`.
4. Add or update tests. Run `swift test` locally.
5. Update `CHANGELOG.md` under Unreleased.
6. Open a PR using the template. Outside contributions need passing macOS and Linux CI, an approving code-owner review and a completed CodeRabbit review with all findings resolved.

The sole maintainer, `@adavenport-ops`, may merge his own tested changes or direct an agent to merge work prepared for him. Additional reviews are optional on that path.

## Reporting a hardware result

Use the **Hardware report** issue template. Include the printer model, firmware
(`e11print status`), tape, profile, a photo of the print and the frame log. A
report that a profile works is as useful as one that it does not.

## Style

- Swift API Design Guidelines. 4-space indent. Keep lines under about 140 characters.
- Comments say why, and name the reference and commit a protocol constant came from.
- British spelling in prose and docs, American spelling in code identifiers.

## Licence

By contributing you agree that your work is released under the [MIT licence](LICENSE).
