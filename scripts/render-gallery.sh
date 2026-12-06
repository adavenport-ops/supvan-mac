#!/usr/bin/env bash
# Render every starter template with its sample values to docs/templates/<id>.png.
# Uses `e11print render`, so the PNGs are the exact dots the printer would get.
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release --product e11print >/dev/null
bin=$(swift build -c release --show-bin-path)/e11print
tmp=$(mktemp -d)
for f in Sources/SupvanLabels/Resources/Templates/*.json; do
  id=$(basename "$f" .json)
  "$bin" render --template "$id" --out "$tmp/$id" --scale "${SCALE:-2}" >/dev/null
  mv "$tmp/$id/label-001.png" "docs/templates/$id.png"
  echo "docs/templates/$id.png"
done
rm -rf "$tmp"
