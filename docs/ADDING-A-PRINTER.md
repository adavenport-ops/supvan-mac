# Adding a printer family

The lineup and which families have a reference are in `Sources/SupvanCore/Lineup.swift`
and the README support matrix. Bringing one up follows the AGENTS.md loop.

1. **Pick the reference.** `Family.reference` names it. Pin a commit and add it to NOTICE.md and `licenses/`.
2. **Port the encoder** into `Sources/SupvanCore/Protocol/` as a pure function: page bitmap in, buffers out. Cite file and commit in comments.
3. **Port the golden scenarios** if the reference has them (khromov has `test-t15.ts`, `test-e12.ts`, `test-t5080.ts` with fixtures). Copy the fixture JSON unchanged into `Tests/SupvanCoreTests/Fixtures/`. They must pass byte for byte before any hardware run.
4. **Write the driver** as a `LabelPrinterDriver` in `Sources/SupvanCore/Driver/`. Transport-specific code (USB HID via IOKit, BLE) goes in `SupvanMac`.
5. **Register it** in `Drivers.make(for:)` and set `Family.support` to `.supported`.
6. **ADR** for anything the references disagree on.
7. **Hardware test** with `docs/HARDWARE-TEST.md`, file a bring-up report, update the support matrix.

USB families (T50/T80, G, SP, TP) need a HID transport in `SupvanMac`; none exists yet.
That is the first piece of work for any of them.
