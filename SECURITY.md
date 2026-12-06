# Security policy

## Supported versions

Only the latest release and `main` get fixes.

## Reporting a vulnerability

Please do not open a public issue. Use
[private vulnerability reporting](https://github.com/adavenport-ops/supvan-mac/security/advisories/new).
You should get a reply within 7 days.

## Scope

supvan-mac talks to a label printer over Bluetooth LE and reads image files you
choose. Relevant issues include crashes or memory problems from crafted images
or crafted Bluetooth notifications, and anything that sends data somewhere
other than the printer. The app makes no network connections and collects no data.

The frame log records everything sent to the printer, which includes your label
images. Review it before attaching it to a public issue.
