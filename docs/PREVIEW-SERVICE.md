# Local preview service

`supvan-preview` is a preview-only label service that listens on **127.0.0.1 or ::1 only**. An assistant connects over Streamable HTTP MCP, renders exact 1-bit proofs, and stages jobs. A staged job prints only after a person opens it on the Mac, checks the proof and approves it there. The service has no Bluetooth code and no print tool. Design and rules: [ADR 0007](adr/0007-local-preview-service.md).

Nothing here is deployed, public or hosted. Everything runs on your own machine.

## Run the tests

```sh
swift test --filter SupvanPreviewTests
```

This runs 55 tests with no hardware, network or display: same-pixels checks against `Renderer`, tenant isolation, scopes, expiry, revocation, one-time links, atomic claim, hostile HTTP input, real loopback sockets, and a full stage → approve → claim → simulated print → receipt round trip. The module uses only Foundation and POSIX sockets, guarded for Darwin and Glibc, so the CI Linux job (`swift test` in the `swift:6.2` image) compiles and runs it too.

## Run it locally

Throwaway smoke test (a random tenant; tokens go to a `0600` file, never to the terminal):

```sh
swift run supvan-preview serve --ephemeral --credentials-out /tmp/supvan-preview.json
# url, preview_token and bridge_token are in that file
```

The installed app includes the same executable at `"$HOME/Applications/Supvan Print.app/Contents/MacOS/supvan-preview"`. Use an unused credentials filename for each ephemeral session.

A persistent setup uses hashes in a config file. Create each token yourself, hash it, and store the token in your own password manager:

```sh
printf '%s' "$TOKEN" | swift run supvan-preview hash-token      # prints the SHA-256 for the config
```

```json
{
  "host": "127.0.0.1",
  "port": 8787,
  "defaultAgentLimits": {
    "maxCopiesPerJob": 10,
    "maxTapeMMPerJob": 500,
    "maxCopiesPerClient": 24,
    "maxTapeMMPerClient": 3000,
    "windowSeconds": 86400
  },
  "credentials": [
    {"id": "assistant", "tenant": "home", "sha256": "<hash>", "scopes": ["supvan:preview"],
     "limits": {"maxCopiesPerJob": 5, "maxTapeMMPerJob": 250, "maxCopiesPerClient": 12, "maxTapeMMPerClient": 1200, "windowSeconds": 3600}},
    {"id": "mac",       "tenant": "home", "sha256": "<hash>", "scopes": ["supvan:bridge"]}
  ]
}
```

`defaultAgentLimits` and per-credential `limits` are optional; existing configs without them remain fully compatible. Per-client limits are scoped strictly by credential `id` over a rolling window and are checked atomically across multi-record batches.

```sh
swift run supvan-preview serve --config ~/Library/Application\ Support/SupvanMac/preview.json
```

Credentials with the same `tenant` share one queue. A different `tenant` is a different household member with a separate queue. Restart the service to change credentials. The service logs one redacted line per request (method, route, status, credential id) to stderr.

An MCP client points at `http://127.0.0.1:8787/mcp` with `Authorization: Bearer <preview token>`.

## MCP tools (`supvan:preview`)

| Tool | Does |
|---|---|
| `list_templates`, `search_icons` | Starter templates and icon names |
| `preview_label` | PNG proofs of a starter template, an inline template or a description. Stores nothing |
| `stage_remote_job` | One job per design: id, SHA-256 digest, expiry, PNG proof. `copies` 1-200, `tape`, `expires_in_minutes` (default 240, max 1440). `records` (up to 24) stage one job each |
| `job_status` | `pending`, `claimed`, `printed`, `simulated`, `uncertain`, `declined`, `revoked`, `handed_off`, `expired` |
| `revoke_job` | Withdraw a pending job and its links |
| `create_share_link` | `proof` (web page, opens once) or `handoff` (`supvanprint://import-ticket?share=…&sha256=…`, moves the job to the Mac that redeems it). Default 15 minutes, never outlives the job |
| `revoke_share_link` | Cancel a link before use |

Inputs are `template_id`, `template_json`, `description`, `fields`, `records`, `length_mm` and optional `sensitive` (boolean, default `false`). There is no path, folder, URL or CSV input, and unknown arguments are an error.

When `"sensitive": true` is passed to `preview_label` or `stage_remote_job`:

- Assistant-facing MCP responses omit PNG raster proofs and redact names, warnings and errors.
- Unauthenticated `proof` share links (`GET /s/{token}`) are refused so private proofs are reviewed only on the paired Mac using the existing immutable SHA-256 approval flow.
- In-memory raster and proof PNG bytes are scrubbed immediately once the ticket reaches a terminal state (`printed`, `simulated`, `uncertain`, `declined`, `revoked` or `handed_off`).

## Bridge API (`supvan:bridge`), JSON over HTTP

The Mac sends `Authorization: Bearer <bridge credential>`. The tenant comes from the credential.

| Request | Result |
|---|---|
| `GET /bridge/v1/jobs` | `{"jobs":[{"id","name","lengthMM","copies","tape":"continuous"\|"dieCut","expiresAt","dots":{"width","height","bits"},"digest"}]}`. Pending, unexpired jobs only, oldest first, at most 20 jobs and 1 MiB |
| `POST /bridge/v1/jobs/{id}/claim` `{"digest"}` | `200` once. `409` already claimed or declined. `410` expired or withdrawn. `422` digest mismatch (job stays pending). `404` unknown |
| `POST /bridge/v1/jobs/{id}/receipt` `{"status","completedCopies"}` | `printed` (1…copies, default all), `simulated` (all copies, no tape), `uncertain` (0…copies), `declined` (0). Same body again is `200`; a different outcome is `409`. Returns a redacted receipt (`id`, `status`, `completedCopies`, `tapeMM`, `tape`, `digest`, `recordedAt`, `sensitive`, `redacted: true`) with no label text or raster. Only `declined` is accepted before a claim. `422` out-of-range count, `410` withdrawn |
| `POST /bridge/v1/handoff` `{"token"}` | Redeem a handoff link into the caller's tenant; returns the new job in the list shape. `404` for a used, expired or revoked token, `429` over quota |

`dots` is `SupvanLabels.PackedBitmap`: `width` is exactly `8 × lengthMM`, `height` exactly 96, `bits` base64 of one bit per dot, row-major, MSB first. `digest` is the lowercase SHA-256 of the decoded bytes. Dimensions, tape, copies and expiry never change after staging.

A job reaches the printer only through this order on the Mac: show the proof, wait for explicit approval, claim, print, receipt. If a claim response is lost the job is never offered again; report it `uncertain` rather than retrying the print. Polling, viewing and link opening never claim or print.

`GET /s/{token}` serves the proof card once with no credential. It loads nothing external, escapes every value, and sends `Cache-Control: no-store`.

## Limits (`PreviewLimits`)

256 KiB body, 16 KiB headers, 16 connections, 10 s per read, 15 s per request, 2 concurrent renders (a third is told to retry), 64 template elements, 8 KiB of template text, 24 records, 50 pending jobs and 100 links per tenant, tickets 24 h at most, links 24 h at most.

## OAuth and remote deployment

Not authorised and not built in: do not bind anywhere but loopback. The code refuses it. Before any remote deployment, the owner must authorise it and supply:

1. A TLS-terminating front end with a real certificate and a canonical HTTPS resource URI. The listener speaks plain HTTP.
2. An authorization server (hosted or self-run) that implements OAuth 2.1 with PKCE, issues short-lived tokens bound to that resource (RFC 8707), and publishes metadata (RFC 8414). The MCP authorization spec (2025-11-25) also wants client ID metadata documents or dynamic registration at that server.
3. A `TokenVerifier` that validates the token signature or introspects it, and rejects any token whose audience is not this resource. `PreviewConfig.resource` and `authorizationServers` already switch on the RFC 9728 metadata at `/.well-known/oauth-protected-resource` and the `WWW-Authenticate: Bearer resource_metadata=…` challenge, and `403 insufficient_scope` carries the needed scope. The tests exercise this path with a stand-in verifier.
4. A way for the Mac to reach it that keeps the Mac's bridge credential out of URLs and logs, and a host with persistent state, backups and rate limiting (below).
5. Vendor accounts, DNS, billing and credential storage in the owner's own vault, created by the owner.

### Gaps today

- Plain HTTP, loopback only. No TLS, no remote listener.
- Static hashed bearer tokens only. No OAuth server, no JWT or introspection verifier, no token expiry, no dynamic registration. The `supvan-preview` command does not expose the OAuth settings.
- State is in memory: a restart drops tickets and links. There is no audit log and no authentication-failure throttling.
- No SSE stream, sessions, resumability or server-to-client messages.
- Share and handoff tokens live in URLs, which is what makes them links. They are one-time, hashed at rest and short-lived, but a link-preview crawler that fetches a proof URL consumes it.
- Open the proof card’s review link on the paired Mac. Its QR encodes the same identifier and digest. A one-time transfer link can move a ticket into the paired queue. Each path opens a proof for explicit approval.
- One process. There is no multi-instance consistency.
