# Start a label set on your phone

Open **Household → Find labels for a project → Start on Phone…** in Supvan Print. Connect both devices to the same trusted Wi-Fi, start the session, and scan the code with your iPhone camera. Open Safari from the code. You can also copy the pairing link.

1. Describe the project and type or paste one item per line.
2. Choose **Edit labels**. Change names, second lines, quantities or which labels to include. The Mac checks matching names from its Queue and History. You can include a match deliberately.
3. Choose **Review labels** after editing. Check the dots, total quantity and estimated continuous tape. Choose **Send to Mac**.
4. The Mac shows the submitted PNGs, quantities and tape estimate. Choose **Approve and Add to Queue** to keep the set. Print later using the usual Queue controls.

You can also [create a project set directly on the Mac](HOUSEHOLD.md#create-a-project-label-set).

The phone sends one set per session. Edits stay in the open browser page until sent. If you refresh or close Safari, scan the code again and re-enter any unsent edits. Closing the Mac window stops the session. The temporary listener expires after 20 minutes. A submission that arrived before expiry can still be reviewed in the open Mac window. Project sets use the printer profile selected when the session starts.

## Local connection

The phone editor comes from the installed app. It uses HTTP on the trusted local network, with a random pairing link, and requires no account or external assets. Keep the link within your household. Avoid public or guest Wi-Fi. If Safari cannot reach the Mac, confirm the devices share a network that allows them to talk to each other and select the matching Mac address when several appear. Use Phone Capture's file import when network access is unavailable.

The original stdio MCP and loopback-only HTTP MCP remain separate. The phone session serves only its bundled editor plus preview and submit. It uses one exact in-memory snapshot for the phone and Mac and never starts a print or exposes existing queue records.
