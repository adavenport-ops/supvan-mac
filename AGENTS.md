# supvan-mac: agent rules

These rules apply to every agent and subagent working in this repository, and
to humans too. Copy them into any subagent brief that could touch protocol
code, fixtures or a printer.

## Docs pointer map

- `docs/adr/` — architecture decisions. Read 0001 before touching a print flow.
- `docs/HARDWARE-TEST.md` — the first-print procedure and how to read the test pattern.
- `docs/ADDING-A-PRINTER.md` — the loop for bringing up another family in the lineup.
- `HANDOFF.md` — current state and next steps. Update it at the end of a working session.
- `NOTICE.md`, `licenses/` — where every ported line came from.

---

## 1. Protocol parity: derive, port, verify, then print

The goal is to send exactly what the vendor app sends, or exactly what a
hardware-verified open-source driver sends. Never approximations.

1. **Derive** every byte from a reference at a pinned commit (NOTICE.md) or
   from a frame log of real hardware. No guessing, no "try it and see".
2. **Port** the reference faithfully, with a comment naming the file, function
   and commit. Keep reference names where practical so the two read side by side.
3. **Verify offline** with golden digests or unit vectors from the same
   reference before any hardware run. `SimulatedPrinter` exists for this.
4. **Print** only after the offline gate passes, and only with the owner's
   go-ahead (section 2).
5. On a mismatch, find what the reference does differently and fix the cause,
   never the symptom. Record the finding in an ADR with the frame log.

Hard rules:

- `Tests/SupvanCoreTests/Fixtures/` is read-only. Never edit fixtures or the
  scenario list to make a change pass.
- Never skip, disable, loosen or delete a test to get green.
- `LZMAEncoder.swift` is a line-for-line port. Do not refactor or "optimise" it;
  the golden digests depend on every decision it makes.
- Native image import, queueing and wire encoding preserve the approved dots. The explicit Prepare Artwork action creates a derived bitmap from a high-resolution source before queueing, as documented in [ADR 0005](docs/adr/0005-artwork-preparation.md).
- `SupvanCore` imports Foundation only. No Apple-only frameworks, so it keeps
  building and testing on Linux.
- Tests leave nothing behind. Make a throwaway preference suite with
  `ThrowawayDefaults.suite(_:)` and delete it with `ThrowawayDefaults.remove(_:)`.
  Never use a plain suite name: macOS writes its plist back into
  `~/Library/Preferences` after it is deleted. Delete every temporary directory in
  teardown. To check, compare `ls ~/Library/Preferences` and `ls "$TMPDIR"` before
  and after `swift test`. After a run on a real Mac, delete any build worktrees,
  rollback copies and backups you made once they are no longer needed.

## 2. Hardware safety

- **Never print, feed, or send START_PRINT to a real printer without the owner's
  explicit go-ahead in the current session.** Use `--simulate` or the app's
  Simulator toggle otherwise. Thermal paper and labels cost money; a wedged job
  can need a power cycle.
- Run `e11print status` before a print. Do not print with any error reported.
- MCP: never call `confirm_print` on a real printer without that same go-ahead,
  and never add a tool or automation that prints without a staged job and
  `confirm_print` (ADR 0002).
- The printer accepts one Bluetooth connection. If it does not answer, the phone
  app probably holds it. Do not retry in a loop.
- Every hardware run keeps its frame log. Attach it to the issue or PR.

## 3. Review and merge gate

- Every change lands through a pull request. No direct pushes to `main` after
  the initial import.
- Alex (`@adavenport-ops`) is the sole maintainer. He may merge his own tested
  changes, including work prepared at his direction. His instruction to an
  agent to merge in the current session is sufficient approval. A second
  code-owner review and CodeRabbit are optional for these changes.
- For outside contributions, require green macOS and Linux CI, an approving
  code-owner review and a completed CodeRabbit review with all findings
  resolved. Wait for a pending or rate-limited external review to finish.
- Classify a contribution by who supplied the change. Submitting an outside
  patch through the maintainer's account retains the outside review workflow.
- Protocol changes also need an ADR and a frame log (CONTRIBUTING.md).
- Agents draft; they do not merge, release, tag, or change repository settings
  unless the owner asks in the current session.

## 4. Local Mac installation

After landing a stack of app changes on the maintainer's Mac, build from the
merged revision, verify the signed bundle and run its packaged self-test.
Gracefully quit the running copy and install it at `~/Applications/Supvan Print.app`.
Relaunch that bundle and verify its executable path and embedded revision.
Preserve the saved queue and history across the update.
