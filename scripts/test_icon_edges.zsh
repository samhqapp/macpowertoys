#!/bin/zsh
# Proves that `icon_edges.swift check` still finds a light edge (the Awake icon before 2026-12-29) and a square corner.
set -euo pipefail
cd "${0:A:h}/.."
fails_with() {
  out=$(swift scripts/icon_edges.swift check "$2" 2>&1) && { echo "The icon check passed $2."; exit 1 }
  [[ $out == *$1* ]] || { echo "The icon check gave the wrong reason for $2: $out"; exit 1 }
}
fails_with "light edge" scripts/fixtures/old_icon_light_edge.webp
fails_with "not rounded" site/public/assets/icons/apple-touch-icon.png
swift scripts/icon_edges.swift check site/public/assets/tools/awake.webp
