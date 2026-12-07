# Local Bridge & Bluetooth Handover

This document specifies the local-only bridge contract between a loopback preview server (`hosted-preview`) and the paired Mac app (`Supvan Print`), plus the local Bluetooth contention arbiter shared with `supvan-mcp`.

## 1. Local Bridge Contract (`/bridge/v1`)

All bridge traffic stays on local loopback (`127.0.0.1` or `::1`). The Mac client rejects non-loopback hosts, embedded URL credentials, query strings, fragments and all HTTP `3xx` redirects.

### Authentication & scoping

- Header on every request: `Authorization: Bearer <bridge credential>`
- The server derives identity and tenant strictly from the credential; clients cannot select another owner's queue.
- Credentials are entered explicitly in **Printer → Local Bridge (Remote Proof Approvals)** and persisted in the macOS Keychain only when the owner clicks **Save Pairing**.
- Credentials never appear in URLs, frame logs, error messages, receipts or the local bridge journal.

### `GET /bridge/v1/jobs`

Returns pending proof tickets for the authenticated credential's queue:

```json
{
  "jobs": [
    {
      "id": "550e8400-e29b-41d4-a716-446655440000",
      "name": "Red lentils",
      "lengthMM": 45,
      "copies": 1,
      "tape": "continuous",
      "expiresAt": "2026-12-31T00:00:00Z",
      "dots": {
        "width": 360,
        "height": 96,
        "bits": "<base64 packed 1-bit row-major MSB-first>"
      },
      "digest": "<64 lowercase hex SHA-256 of decoded packed bits>"
    }
  ]
}
```

Client bounds and validation:

- Maximum response size: `2 MiB` (`BridgeLimits.maxResponseBytes`), enforced while streaming before JSON decode.
- Maximum jobs per poll: `50` (`BridgeLimits.maxPollJobs`), unique UUIDs only.
- One design per ticket; `dots` uses `SupvanLabels.PackedBitmap`.
- `lengthMM`: `5...300` mm, `dots.height == 96`, `dots.width == 8 * lengthMM`.
- `copies`: `1...200`.
- `tape`: strictly `"continuous"` or `"dieCut"`.
- `expiresAt`: valid ISO-8601 timestamp strictly in the future.
- `digest`: 64 lowercase hexadecimal characters equal to `SHA-256(decodedPackedBytes)`.
- Immutable fields (`lengthMM`, `copies`, `tape`, `expiresAt`, `dots`, `digest`) cannot change across polls for the same job ID.
- Polling never invokes the printer driver or `START_PRINT`.

### `POST /bridge/v1/jobs/{id}/claim`

Sent only after the Mac user reviews the 1-bit proof in **Pending Remote Approvals**, local tape/status preflight succeeds, and the user explicitly clicks **Approve & Print**:

```json
{ "digest": "<64 lowercase hex>" }
```

- `200 OK`: atomic claim succeeded; the Mac app persists `.claimed` in `bridge-journal.json` before sending any bytes to the printer, prints the exact approved bitmap at most once, and posts a receipt.
- `409 Conflict` (or `404`/`410`): already claimed or unavailable; never prints.
- Lost response / network error: persisted as `.claimUncertain`; never sends to hardware.
- Crash after claiming: on next launch, recovery transitions `.claimed` to `.receiptPending(.uncertain, completedCopies)` and never replays the physical job.

### `POST /bridge/v1/jobs/{id}/receipt`

```json
{ "status": "printed", "completedCopies": 2 }
```

- `status`: `"printed"`, `"simulated"`, `"uncertain"`, or `"declined"`.
- The relay returns a redacted receipt carrying `id`, `status`, `completedCopies`, `tapeMM`, `tape`, `digest`, `recordedAt`, `sensitive` and `redacted: true` (never label text, field values, QR content or raster).
- Tickets carrying optional `"sensitive": true` reuse the exact same immutable SHA-256 claim and Mac approval flow, store only the redacted name `"Private label"` in `bridge-journal.json`, redact protocol `DATA` frames at source, update aggregate roll usage, and never enter `history.json` or **Reprint Last**.
- Retries are idempotent; unsettled receipts remain in `bridge-journal.json` and flush automatically on subsequent polls or **Retry Receipts** without reprinting.
- Users may click **Decline** before claiming to post `{"status":"declined","completedCopies":0}` with zero printer interaction.

## 2. Local Bluetooth Handover & Cached Read-Only Telemetry

The E11 accepts a single Bluetooth LE connection. `PrinterHandoverCoordinator` coordinates exclusive access between `Supvan Print` and local `supvan-mcp` using a POSIX `flock` lease (`ble-handover.lock`), atomic yield requests (`ble-yield-request.json`) and macOS `DistributedNotificationCenter` signals:

- When `Supvan Print` holds an idle connection and `supvan-mcp` runs `printer_status` or `confirm_print`, the app stops status polling, disconnects cleanly, releases the lease, lets `supvan-mcp` complete its single operation, and automatically restores its connection once `supvan-mcp` releases the lease.
- If `Supvan Print` is actively printing, it finishes the active job before yielding (or `supvan-mcp` times out cleanly without simultaneous ownership).
- If any process crashes while holding the lease, the kernel releases `flock` immediately.
- Both `Supvan Print` and `supvan-mcp` publish read-only cached status snapshots (model, firmware, loaded tape, battery, errors/warnings, last-seen timestamp) to `printer-telemetry.json`.
- MCP clients can pass `{"cached": true}` to `printer_status` to read cached telemetry without opening Bluetooth or waking the radio.

## 3. Integration Notes (`hosted-preview`)

- Start the local preview server bound strictly to `127.0.0.1` or `::1` exposing `/bridge/v1/jobs`, `/bridge/v1/jobs/{id}/claim`, and `/bridge/v1/jobs/{id}/receipt` behind a scoped bearer credential.
- Paste that loopback URL and bearer credential into **Printer → Local Bridge (Remote Proof Approvals)** and click **Save Pairing** (or use **Poll Now** for one-off inspection).
- Optional future integration: if the local preview server later adds a read-only telemetry push endpoint, `PrinterTelemetry` already serialises as clean, credential-free JSON.
