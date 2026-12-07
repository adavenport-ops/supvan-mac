# iOS and Android app plan

[Cross-platform architecture](PLATFORM-ARCHITECTURE.md) describes the shared proof boundary and Windows-first validation. This guide covers mobile adapters and device tests.

Build native mobile apps for the E11, starting with foreground printing. Each platform must qualify its own transport and print flow. Use iOS 17 and Android 12 (API 31) as provisional minimums and confirm them in the build and device matrix. The [macOS E11 bring-up](adr/0004-e11-bring-up-results.md) gives both apps a reference for continuous stock, print orientation and observed edge loss. The [feature matrix](FEATURE-PARITY.md) tracks the broader editor and printer scope.

Offline walk-around capture, a shared capture-manifest file and a Mac review step that need no phone app or Bluetooth, are described in [Phone capture](MOBILE-CAPTURE.md). They do not replace the phases below.

## Phases and graduation gates

| Phase | Scope | Graduate when |
|---|---|---|
| 0. Offline protocol | Add an iOS SwiftUI shell with a separate Core Bluetooth transport. Reuse `SupvanCore` and `SupvanLabels` in the iOS build. Add an Android Kotlin and Compose shell with a `BluetoothGatt` transport. Start with a narrow E11 protocol and raster port from the pinned references and gate its output against the Swift implementation. Keep platform UI and permission logic outside the print engine. | Both builds render and stage the same synthetic pattern. They pass existing per-profile vectors and match print-buffer and compression digests from the pinned Swift pipeline. Exercise protocol ordering, fragmented replies, timeouts, bad status and disconnects through a mock transport. Existing macOS and Linux CI remains green. |
| 1. Physical E11 transport | Scan, select and connect to one E11, identify it, read battery/status/tape, preview the 50 mm pattern, confirm and print once. Implement permission and radio state, write pacing, disconnect and cancellation. | A physical iPhone and a physical Android phone independently pass the trial below with the same printer, firmware and continuous stock. The strips match the accepted orientation, physical scale, feed and observed printable area. The app reports an interrupted print without silently transmitting it again. |
| 2. Quick labels and small batches | Add quick text, editable length, density and copies, image import, true-dot preview, tape handling, a saved queue and history. Enable die-cut only after its device trial. Keep printing behind an explicit user action. | On each platform, verify the whole workflow without internet access. Test both stock types, reconnect and relaunch. Skip, pause, reorder and resume a mixed 40-label queue in simulation. Print a small representative batch per platform and confirm the expected count, order and reprint behaviour. |
| 3. Templates and data | Add versioned template JSON, text, boxes, lines, icons, Code 128, QR, starter templates and field values. Deliver CSV/TSV, followed by XLSX worksheet and column selection, row preview and batch queueing. Use the same schema, fixture rows and renderer output checks on both platforms. | The same template round-trips through Mac, iOS and Android. Given the same input, all render the same dots and barcode payload. Multi-sheet imports preserve order and report missing fields without a partial queue. Explicit file export and import work without app accounts or a network connection. |
| 4. Beta and release | Distribute internal builds through TestFlight and Google Play testing when packaging and privacy disclosures are ready. Add authoring features from the parity matrix based on the beta workflows. Qualify E12 and subsequent models independently. | Each advertised model and stock passes the supported OS and hardware matrix on both platforms. Verify clean install, upgrade, queue recovery, VoiceOver/TalkBack, permissions and deletion. Review store declarations against the actual packaged build and publish a support matrix with evidence. |

Beta distribution and privacy references. [TestFlight][testflight] · [Play Console testing tracks][play-tests] · [App Store privacy details][apple-privacy] · [Google Play Data safety][google-privacy]

## Shared fixtures and print contract

- Keep [E11 golden vectors](https://github.com/adavenport-ops/supvan-mac/blob/main/Tests/SupvanCoreTests/Fixtures/e11-golden.json) read-only. The 30 golden scenarios pin the G15 vendor profile. Use the separate e-series test vectors and the recorded hardware baseline for the E11 default. Review [ADR 0001](adr/0001-two-protocol-profiles.md), [ADR 0004](adr/0004-e11-bring-up-results.md) and [NOTICE](https://github.com/adavenport-ops/supvan-mac/blob/main/NOTICE.md) before porting.
- Reuse the [test pattern](https://github.com/adavenport-ops/supvan-mac/blob/main/Sources/SupvanCore/Raster/TestPattern.swift), transport-neutral [frame channel](https://github.com/adavenport-ops/supvan-mac/blob/main/Sources/SupvanCore/Driver/FrameChannel.swift) and [simulator](https://github.com/adavenport-ops/supvan-mac/blob/main/Sources/SupvanCore/Driver/SimulatedPrinter.swift) on the Swift side. On Android, use the same synthetic bytes and expected digests to distinguish rendering, compression, protocol framing and BLE transport failures. Compare reassembled protocol frames so OS-specific GATT chunking can vary within transport limits.
- Reuse [label fixtures](https://github.com/adavenport-ops/supvan-mac/tree/main/Tests/SupvanLabelsTests/Fixtures) for spreadsheet and inflation tests and [renderer tests](https://github.com/adavenport-ops/supvan-mac/blob/main/Tests/SupvanLabelsTests/LabelsTests.swift) for bitmap parity. Keep image placement at integer dots with opt-in whole-number image edits. Use the same rendered bitmap for the dot preview and the job. Follow the [printer family checklist](ADDING-A-PRINTER.md) before enabling further drivers.

## Bluetooth and lifecycle

| | iOS | Android |
|---|---|---|
| Permission and discovery | Use `CBCentralManager` and supply `NSBluetoothAlwaysUsageDescription`. Begin discovery when the user opens printer setup or reconnects. Distinguish denied, restricted, powered-off and unavailable states and give a recovery action. [Core Bluetooth][apple-ble] · [Usage description][apple-permission] | Request Nearby devices `BLUETOOTH_SCAN` and `BLUETOOTH_CONNECT` when needed. Declare `neverForLocation` only if the app never derives location, and test E11 discovery with it because Android filters some advertisements. Supporting pre-Android 12 devices requires a separate legacy permission and device review. Stop scanning on selection, dismissal or timeout. [Permissions][android-permission] · [Scanning][android-scan] |
| Print writes | Use the characteristic write type established by the reference. Size fragments with `maximumWriteValueLength(for:)`. When writing without response, check `canSendWriteWithoutResponse` and resume on `peripheralIsReady`. Track printer acknowledgements separately from successful transport writes. [Write size][apple-write-size] · [Write readiness][apple-write-ready] · [Write semantics][apple-write] | Serialise GATT operations and consume their callbacks. Use the negotiated MTU and the established printer limits. Android 14 and later request a 517-byte ATT MTU on the first client's MTU request and ignore subsequent requests, so the desired request value cannot set application chunk size. Close the GATT client after use or disconnect recovery. [BluetoothGatt][android-gatt] |
| Background and interruption | Start foreground-only. Treat locking, app switches and process termination as interruption cases. If later evidence warrants background work, evaluate `bluetooth-central` and state restoration against Apple's relaunch rules. Restored connections must preserve an ambiguous job for user review. [Background processing][apple-background] · [State restoration][apple-restore] | Start foreground-only. If app switches must later keep an active transfer alive, evaluate the `connectedDevice` foreground service or Companion Device APIs using Android's background rules. The GATT connection closes if the app process dies. Resume the queue through explicit user confirmation after ambiguous delivery. [Background BLE][android-background] |

Both apps keep one active printer session. Before printing, read status and stop on printer errors. If communication breaks before the job starts, preserve the queue for a deliberate retry. After a start may have reached the printer, show an unknown outcome, refresh status and let the user inspect the strip before retrying. A reconnect, restore or app launch must never issue a fresh print on its own.

## Local files and privacy

Keep templates, images, workbooks, queue state and history on-device, with no app account, app-operated sync or analytics in the initial scope. Use app-private storage, explicit import and export through system pickers, and a local delete action. On iOS, use the document picker and Apple's file and backup guidance. On Android, use the Storage Access Framework and review cloud-backup and device-transfer rules separately. Exclude transient imports, job payloads and diagnostic traces from backup as appropriate and describe OS backup behaviour separately from app sync. [iOS document picker][apple-picker] · [iOS backup][apple-backup] · [Android document picker][android-picker] · [Android backup][android-backup]

Use synthetic labels for diagnostics. Keep routine logs to timestamps, job state, command names and timings. Raw frame capture for an authorised hardware trial can contain compressed label data. Keep it local until reviewed and attach only the reviewed synthetic trial trace. Inspect operation offline with Bluetooth enabled and verify that editing, import, queue persistence and printing still work.

## Physical-device trial

Run the same sequence on at least one physical iPhone and one physical Android phone before internal beta. Before release, cover the oldest supported and a current OS on each platform, including a second Android hardware family. Record phone model and OS, build, printer model and firmware, stock dimensions, profile, status, observed outcome and sanitised trace reference. List only combinations backed by a passing trial. [Testing on physical iOS devices][apple-device] · [Testing on physical Android devices][android-device]

1. Pass the offline fixture gate. For every hardware run, obtain the owner's explicit approval in the current session, follow [AGENTS.md](https://github.com/adavenport-ops/supvan-mac/blob/main/AGENTS.md#2-hardware-safety) and complete the [status preflight](HARDWARE-TEST.md#before-you-start). Close other printer clients so the E11's single BLE connection is available.
2. Deny permission, grant it, turn Bluetooth off and restore it. Scan and connect, verify battery and media, disconnect and reconnect, and try with another client holding the printer. Check that the app presents a recovery action and leaves the pending job intact.
3. Use the same synthetic 50 mm orientation and edge patterns on continuous stock. Compare dimensions, feed, clipping and orientation against the desktop baseline. Repeat with supported die-cut stock in phase 2. If the strip shows different edge loss, record that observation by unit and firmware.
4. Check a disconnect before data transfer, an interruption near the start boundary, a screen lock or app switch, and process termination. First drive those states in simulation, then use an approved synthetic hardware run where needed. Confirm that completed jobs keep their state, unstarted jobs remain queued and ambiguous jobs require a decision before another print.

[apple-ble]: https://developer.apple.com/documentation/corebluetooth
[apple-permission]: https://developer.apple.com/documentation/bundleresources/information-property-list/nsbluetoothalwaysusagedescription
[apple-write-size]: https://developer.apple.com/documentation/corebluetooth/cbperipheral/maximumwritevaluelength(for:)
[apple-write-ready]: https://developer.apple.com/documentation/corebluetooth/cbperipheral/cansendwritewithoutresponse
[apple-write]: https://developer.apple.com/documentation/corebluetooth/cbperipheral/writevalue(_:for:type:)
[apple-background]: https://developer.apple.com/library/archive/documentation/NetworkingInternetWeb/Conceptual/CoreBluetooth_concepts/CoreBluetoothBackgroundProcessingForIOSApps/PerformingTasksWhileYourAppIsInTheBackground.html
[apple-restore]: https://developer.apple.com/documentation/technotes/tn3115-bluetooth-state-restoration-app-relaunch-rules
[android-permission]: https://developer.android.com/develop/connectivity/bluetooth/bt-permissions
[android-scan]: https://developer.android.com/develop/connectivity/bluetooth/ble/find-ble-devices
[android-gatt]: https://developer.android.com/reference/android/bluetooth/BluetoothGatt
[android-background]: https://developer.android.com/develop/connectivity/bluetooth/ble/background
[apple-picker]: https://developer.apple.com/documentation/uikit/uidocumentpickerviewcontroller
[apple-backup]: https://developer.apple.com/documentation/foundation/optimizing-your-app-s-data-for-icloud-backup
[android-picker]: https://developer.android.com/training/data-storage/shared/documents-files
[android-backup]: https://developer.android.com/identity/data/autobackup
[apple-device]: https://developer.apple.com/documentation/xcode/running-your-app-on-simulated-or-physical-devices
[android-device]: https://developer.android.com/studio/run/device.html
[testflight]: https://developer.apple.com/testflight/
[play-tests]: https://support.google.com/googleplay/android-developer/answer/9845334
[apple-privacy]: https://developer.apple.com/app-store/app-privacy-details/
[google-privacy]: https://support.google.com/googleplay/android-developer/answer/10787469
