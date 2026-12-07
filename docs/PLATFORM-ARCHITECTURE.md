# Cross-platform architecture

Decision note, 2026-12-07. Supvan Print should run on macOS, Windows, iOS and Android. Start by separating what a label **is** and what the user **approved** from how each operating system reaches a printer. Keep the Mac’s existing Queue and History as the first implementation and the reference for migrations.

## What is portable today

- **SupvanCore** owns wire profiles, raster layout, compression, frame sequencing and the simulated channel. It builds and tests on macOS and Linux.
- **SupvanLabels** owns templates, deterministic dots, date resolution, project lists and the new description/list print draft. The Mac workspace calls these shared functions. Some optional image, OCR and shaping paths still depend on platform libraries.
- **SupvanMac** owns the current Apple Bluetooth transport and macOS-specific file/image integration. The app owns the local queue, printing controls and history.
- The temporary **phone editor** is an end-to-end precedent. A local browser edits the project, the Mac renders and both views show the same approved pixels. It requires the Mac host and trusted Wi-Fi. It gives a concrete proof contract to extract.

[Swift targets and dependencies](https://github.com/adavenport-ops/supvan-mac/blob/main/Package.swift) · [Phone handoff architecture](adr/0008-phone-project-session.md)

## Proposed target

| Boundary | Owns | Acceptance signal |
| --- | --- | --- |
| Draft and proof | Content, profile, stock, quantity, fixed render context, exact bitmap, warnings and tape estimate | Same canonical input gives the same approved dots and counts across reference builds. |
| Approval and local jobs | A versioned proof, its digest, ordered copies and a pending/confirmed/uncertain receipt | Reopening and reprinting retains its dates and pixels. Changed content needs a fresh proof. An uncertain copy waits for reconciliation. |
| Platform device host | Discovery, permissions, sessions, status, GATT or USB I/O and native storage integration | Simulated wire frames and recovery match the baseline. Physical support is recorded per exact model and platform. |
| Client surfaces | Navigation, accessible editing, previews and approval | The workflow works at desktop and phone widths. UI may vary by platform while its proof stays identical. |

Make the browser editor the initial shared UI experiment, hosted locally inside or beside a native app. Keep the device boundary narrow and validate it on Windows first. The existing native Mac UI stays a valid client. Native UI shells remain an option where OS integration or accessibility warrants them. A whole-app framework migration would be a separate decision after the smaller test provides evidence about the editor and device adapter.

Browser Bluetooth support varies, so the web editor needs a local device host for reliable cross-platform printing. Apple exposes Core Bluetooth. Windows has native GATT client APIs. Android provides native Bluetooth APIs with Nearby devices permissions. Use the existing Mac stock and status gates as the behavioural reference for adapters. [Core Bluetooth](https://developer.apple.com/documentation/corebluetooth) · [Windows GATT client](https://learn.microsoft.com/windows/apps/develop/devices-sensors/gatt-client) · [Android Bluetooth permissions](https://developer.android.com/develop/connectivity/bluetooth/bt-permissions) · [Web Bluetooth compatibility](https://developer.mozilla.org/en-US/docs/Web/API/Web_Bluetooth_API)

## First acceptance gate

Build a small offline Windows host and reuse the existing browser editor for one described label and one pasted list. Exchange a versioned approval artefact with the Mac. The artefact carries the final dot data or a lossless encoding, explicit profile and stock, ordered copies, date context and a digest. The sender’s preview and the Mac’s received proof must match pixel for pixel and give identical counts and tape. The Windows simulator must produce the expected wire frames and preserve an uncertain outcome through restart. The host should build on a clean machine with scripted dependencies.

Run the same artefact through Mac, Windows and Linux fixture jobs. Add iOS and Android simulation once the boundary is stable. Qualify physical BLE separately for each platform. Keep the existing Mac queue, print history and templates in place until conversion and rollback are proven.

## Architecture decisions to defer

- A shared UI framework becomes a commitment when the accessibility, local file and device host prototype pass.
- Direct Bluetooth support is a measured claim for a platform, model and stock. A generic adapter package alone does not establish support.
- Public documentation can be hosted on GitHub Pages. Print jobs, proofs and device control stay local in this plan.
