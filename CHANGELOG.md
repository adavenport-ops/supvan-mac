# Changelog

All notable changes are listed here. Format: [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).
Versioning: [SemVer](https://semver.org/).

## [Unreleased]

### Added
- `SupvanCore`: pure-Swift protocol, LZMA encoder (port of the vendor-patched LZMA-JS) and decoder, both print profiles, simulated printer.
- Golden tests: all 30 E11 scenarios from khromov/supvan-katasymbol-printer-web-ui match byte for byte.
- `SupvanMac`: CoreBluetooth transport, PNG loader (hard threshold, no resampling), frame log.
- `e11print` CLI: `scan`, `status`, `test-pattern`, print a file or folder, `--simulate`.
- `SupvanPrintApp`: SwiftUI app with queue, true-dot preview, remembered settings, debug panel.
