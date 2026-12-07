#!/usr/bin/env bash
# Render documentation illustrations using in-memory fixtures and the simulated printer.
set -euo pipefail
cd "$(dirname "$0")/.."

temporary=$(mktemp -d)
trap 'rm -rf "$temporary"' EXIT
screens=(help-queue help-list-review project-pantry-review)
swift run SupvanPrintApp --help-snapshots "$temporary"
for screen in "${screens[@]}"; do
  test -s "$temporary/$screen-light.png"
done
mkdir -p docs/help-images
for screen in "${screens[@]}"; do
  install -m 644 "$temporary/$screen-light.png" "docs/help-images/$screen-light.png"
done
