#!/bin/sh
# Xcode builds take their version from the project file, make builds from VERSION. Fails when they differ.
# Usage: sh scripts/check-version.sh [folder with VERSION and powertoys.xcodeproj, default this repo]
root=${1:-$(dirname "$0")/..}
version=$(cat "$root/VERSION") || exit 1
build=$(echo "$version" | awk -F. '{print $1 * 10000 + $2 * 100 + $3}')
awk -v version="$version" -v build="$build" '
  /MARKETING_VERSION = / { names++; if ($3 != version ";") bad = 1 }
  /CURRENT_PROJECT_VERSION = / { builds++; if ($3 != build ";") bad = 1 }
  END { exit bad || !names || !builds }
' "$root/powertoys.xcodeproj/project.pbxproj" && exit 0
echo "VERSION says $version. In powertoys.xcodeproj/project.pbxproj set every MARKETING_VERSION to $version and every CURRENT_PROJECT_VERSION to $build."
exit 1
