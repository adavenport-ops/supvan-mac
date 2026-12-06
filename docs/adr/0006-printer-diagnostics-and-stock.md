# ADR 0006 – Read-only diagnostics and stock accounting

Accepted 2026-12-06.

The Mac app has one printer channel. Diagnostic refresh waits for status polling to finish, uses the established E11 queries and reserves the driver channel while it reads. CoreBluetooth service discovery, characteristic discovery and characteristic reads run on the existing peripheral. The standard inspection reads Device Information and Battery Service values. A user can request additional characteristic values and read the available descriptors of non-reserved characteristics, including those whose own value is write-only or notify-only. Printing owns its framing characteristics throughout the connection. Capture a fresh inventory after reconnecting because services and permissions can differ between units. [Device Information Service](https://www.bluetooth.com/wp-content/uploads/Files/Specification/HTML/DIS_v1.2/out/en/index-en.html) · [Battery Service](https://www.bluetooth.com/wp-content/uploads/Files/Specification/HTML/BAS_v1.1/out/en/index-en.html)

The following excerpt from the test Mac's E11 frame log records a read-only query at 2026-12-06 09:22:44 PST. The little-endian value 800 is the printer's 8.00 dots/mm pitch. Keep protocol fallback values out of reported measurements. The firmware reported version 1 and the advertised E11 returned G15 for its device name.

```text
TX READ_DPI(0, 0) 7e5a0c001001aa220100000100000000
RX READ_DPI       7e5a14001003552223000000000000000000000000002003
```

The application accounts for physical output only at verified completion boundaries. E-series confirms individual copies. Grouped G15 output is accounted after the print flow completes and its status check passes. An interrupted in-flight label may have used stock and can be corrected manually. The updated Mac app, CLI and MCP server share one per-user ledger. Staging a job or running a simulator leaves it untouched. Durable counts start with this release. Retained history can be incomplete, contains different forms of legacy records and cannot reliably identify all printers. The material reply supplies a separate raw field whose units have only been observed on one continuous stock. [Stock evidence and validation priorities](../PRINTER-CAPABILITIES.md) · [Wire profiles](0001-two-protocol-profiles.md)


G15 alignment reuses the existing horizontal and vertical shift commands and their signed arguments. Each step is two dots, capped at nine steps in either direction. The Mac stores the chosen adjustment for the connected peripheral and applies it at print time. E-series retains its existing wire sequence. [G15 source](https://github.com/khromov/supvan-katasymbol-printer-web-ui/blob/fd7b53e/src/lib/printer/families/e11.ts)
