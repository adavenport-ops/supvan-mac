# ADR 0007: Local preview-only service and bridge API

- Status: Accepted
- Date: 2026-12-06

## Context

Web and phone assistants cannot reach the stdio `supvan-mcp` (ADR 0002). We want them to draft labels, show exact proofs and leave a job for the Mac, without any path from the network to the printer. The owner's constraints: the service and the bridge stay local; bind loopback only; no public deployment; a person approves the exact proof on the Mac before anything prints.

## Decision

1. **A separate module, `SupvanPreview`, and executable, `supvan-preview`.** It depends on `SupvanCore`, `SupvanLabels` and `SupvanMCP` only. It has no CoreBluetooth, no ImageIO and no printer backend, so there is nothing to misconfigure into a remote printer. `confirm_print`, `print_labels` and `printer_status` do not exist on it.
2. **Streamable HTTP, JSON responses, stateless.** One endpoint, `POST /mcp`. No SSE stream (`GET` answers 405), no sessions (`DELETE` answers 405), notifications and responses answer 202. `Origin` is validated (403) and so is `Host`, because the transport spec requires DNS-rebinding protection for local servers. An unsupported `MCP-Protocol-Version` is 400.
3. **Loopback by construction.** `PreviewConfig.validate()` accepts only the literals `127.0.0.1` and `::1`; the listener checks again before `bind`. There is no option to listen elsewhere. A remote deployment is a different, separately authorised change (docs/PREVIEW-SERVICE.md).
4. **Credentials decide identity.** A bearer token maps to a tenant and a scope set on the server. `supvan:preview` reaches `/mcp`; `supvan:bridge` reaches `/bridge/v1`. Neither implies the other, so the assistant that stages a job cannot claim it. Config files hold SHA-256 hashes, never tokens. `TokenVerifier` is the seam for an OAuth resource-server verifier.
5. **No filesystem or network input.** Tools take a starter-template id, an inline template (images carry their own dots) or a description. Unknown arguments, including `path`, `folder`, `url` and `data`, are refused rather than ignored. The service never fetches a URL and never redirects.
6. **Same pixels.** Rendering is `Renderer.render`; the proof is `LabelLayout.printedDots` through `PNG.encode`, the same bytes the app shows. A ticket carries the renderer's bitmap unchanged as `PackedBitmap` plus the lowercase SHA-256 of its packed bits.
7. **One design per ticket; claim then print.** A ticket is `pending` until the Mac claims it with its digest. The claim is atomic: one `200`, then `409` forever, so a lost response can never lead to a second physical print. Receipts (`printed`, `uncertain`, `declined`) are idempotent. `declined` may be sent without a claim.
8. **Links are one-time capabilities.** A *proof* link opens a static HTML card once. A *handoff* link moves a pending ticket into the redeeming tenant's queue once (the original becomes `handed_off`). Tokens are 256 random bits, stored only as hashes, expire no later than the ticket, and can be revoked. Opening a link never prints or claims.
9. **Bounded everything.** Header, body, connection, time, render concurrency, per-tenant job and link counts, list size and response bytes all have limits in `PreviewLimits`.
10. **State is in memory.** A restart drops tickets. The Mac must treat a vanished ticket as "do not print" and a claimed one it cannot receipt as `uncertain`.

## Consequences

- The Mac-side bridge client and its GUI approval are a separate component that speaks the documented JSON contract. The `supvanprint://import-ticket` URL format is defined here (`ProofLinks`); the app's `AppLink` handler is not part of this change.
- Static bearer tokens suit a single household on one machine. They are not an OAuth deployment; the gaps are listed in docs/PREVIEW-SERVICE.md.
- Zero dependencies again means our own small HTTP/1.1 parser: one request per connection, no keep-alive, no chunked bodies, no TLS. That is acceptable only because it never leaves loopback.
