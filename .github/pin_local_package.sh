#!/bin/bash
# Points the version pinned in Package.resolved at the commit checked out in this runner's clone of the package.
set -euo pipefail

package=$1
lock=powertoys.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved
clone="$RUNNER_TEMP/$package"
revision=$(git -C "$clone" rev-parse HEAD)
tag=$(jq -er --arg id "$package" '.pins[] | select(.identity == $id) | .state.version' "$lock")
git -C "$clone" tag --force "$tag" >/dev/null
jq --arg id "$package" --arg revision "$revision" \
  '(.pins[] | select(.identity == $id) | .state.revision) = $revision' "$lock" > "$RUNNER_TEMP/Package.resolved"
cp "$RUNNER_TEMP/Package.resolved" "$lock"
echo "Pinned $package $tag to $revision on this runner"
