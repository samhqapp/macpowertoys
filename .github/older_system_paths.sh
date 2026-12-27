#!/bin/bash
# Makes this runner's sources take the code for the oldest macOS on every system: each `#available(macOS N, *)` asks for
# macOS 99. GitHub has no macOS 14 Mac, so this runs that code on the Macs it has. Run it after fetch-packages.sh.
set -euo pipefail

older() {
  grep -rlE '#available\(macOS [0-9.]+, \*\)' "$1" --include='*.swift' | while read -r file; do
    sed -i '' -E 's/#available\(macOS [0-9.]+, \*\)/#available(macOS 99, *)/' "$file"
    echo "$file"
  done
}

package="$RUNNER_TEMP/sam-ui"
older powertoys
older "$package/Sources"

git -C "$package" -c user.name=ci -c user.email=ci@localhost commit --quiet -am "Take the paths for older systems"
bash .github/pin_local_package.sh sam-ui
# SwiftPM keeps each version's first revision and refuses another one.
rm -rf "$HOME/Library/Caches/org.swift.swiftpm" "$HOME/Library/org.swift.swiftpm/security" "$HOME/.swiftpm/security"
