# ADR 0008 · Temporary browser session for phone projects

Accepted on 2026-12-06.

The shared project renderer remains on the Mac. A browser on the same trusted network can edit a draft, preview it and submit one immutable result. The Mac operator sees the identical PNG bytes and approves the queued label artwork. The normal Queue starts physical printing.

The Mac creates a temporary listener on a selected private IPv4 interface. Its small request parser shares the bounded HTTP transport with the preview executable. The MCP service remains loopback-only. This listener serves three bundled assets and accepts only same-origin requests with the matching Host and a randomly generated bearer secret. The QR carries the secret in the URL fragment. Requests, connection count, render cadence, row count and session lifetime are bounded. The session holds no data across restart and never exposes the current queue, history, bridge, MCP or printer endpoints. Known local names are only used to annotate matching drafts. A newer review supersedes the previous receipt. Repeating a successful submission returns the same acknowledgement. Only the Mac can take the approved set, and it can take it once.

HTTP keeps the first local workflow compatible with Safari without installing a certificate. It is intended for trusted Wi-Fi. Authenticated transport for shared or remote networks is a separate design.
