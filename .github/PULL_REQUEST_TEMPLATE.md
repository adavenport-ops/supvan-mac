## Summary

<!-- What this fixes or adds, in a sentence or two. Fixes #123 / Refs #123. -->

## Provenance

<!-- Protocol changes only. Cite the reference file, function and commit (NOTICE.md),
or attach the hardware frame log. Keep evidence categories separate. -->

- Evidence: `[ ] Reference port (file@commit)` | `[ ] Golden / unit vectors` | `[ ] Simulated printer` | `[ ] Real hardware (model, firmware, tape)`
- [ ] No protocol change

## Validation

- [ ] `swift build` and `swift test` pass on macOS
- [ ] `make linux-test` passes (SupvanCore on Linux)
- [ ] `swift run e11print test-pattern --simulate` completes
- [ ] Printed on real hardware (attach photo and frame log), or not applicable

## Guardrails (AGENTS.md)

- [ ] Fixtures and golden scenarios untouched, or a new ADR explains why
- [ ] No test skipped, disabled or loosened
- [ ] Native imports and queued output preserve the approved dots (ADR 0005 covers explicit artwork preparation)
- [ ] ADR added for any protocol change
- [ ] `CHANGELOG.md` updated under Unreleased
