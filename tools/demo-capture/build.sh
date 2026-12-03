#!/bin/zsh
# Builds the demo window capture tool. Output never goes into the repo.
set -euo pipefail
main=${$(git -C "${0:A:h}" rev-parse --path-format=absolute --git-common-dir):h}
out="${1:-$main/tmp/demo-capture/demo-capture}"
mkdir -p "${out:h}"
xcrun swiftc -O -o "$out" "${0:A:h}/main.swift"
echo "$out"
