#!/bin/bash
set -euo pipefail

lock=powertoys.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved
config="$RUNNER_TEMP/packages.gitconfig"
export -n SAM_UI_DEPLOY_KEY TELEMETRY_DEPLOY_KEY
: "${SAM_UI_DEPLOY_KEY:?Set the read-only SAM_UI_DEPLOY_KEY Actions secret}"
if [[ "$GITHUB_JOB" != sam-ui ]]; then
  : "${TELEMETRY_DEPLOY_KEY:?Set the read-only TELEMETRY_DEPLOY_KEY Actions secret}"
fi

export GIT_SSH_COMMAND='ssh -F /dev/null -o BatchMode=yes -o StrictHostKeyChecking=yes -o UserKnownHostsFile="$GITHUB_WORKSPACE/.github/known_hosts"'
agent=$(ssh-agent -s)
eval "$agent" >/dev/null
trap 'ssh-agent -k >/dev/null' EXIT

for package in sam-ui samhq-telemetry-swift; do
  pin=$(jq -er --arg id "$package" '.pins[] | select(.identity == $id) | .state' "$lock")
  tag=$(jq -er .version <<< "$pin")
  if [[ "$package" == sam-ui ]]; then
    # A manual run can test a branch of the package before its next version is tagged and pinned.
    tag=${SAM_UI_REF:-$tag}
    ssh-add -q - <<< "$SAM_UI_DEPLOY_KEY"
  else
    tag="v$tag"
    ssh-add -q - <<< "$TELEMETRY_DEPLOY_KEY"
  fi
  url="https://github.com/samhqapp/$package"
  checkout="$RUNNER_TEMP/$package"
  git -c advice.detachedHead=false clone --quiet --single-branch --branch "$tag" \
    "git@github.com:samhqapp/$package.git" "$checkout"
  ssh-add -q -D
  if [[ "$package" == sam-ui && -n "${SAM_UI_REF:-}" ]]; then
    bash .github/pin_local_package.sh sam-ui
  elif [[ $(git -C "$checkout" rev-parse HEAD) != "$(jq -er .revision <<< "$pin")" ]]; then
    echo "::error::$package tag $tag differs from Package.resolved"
    exit 1
  fi
  # Xcode and SwiftPM may normalize the .git suffix differently.
  git config --file "$config" --add "url.$checkout.insteadOf" "$url.git"
  git config --file "$config" --add "url.$checkout.insteadOf" "$url"
  echo "Verified $package $tag"
  if [[ "$GITHUB_JOB" == sam-ui ]]; then break; fi
done
echo "GIT_CONFIG_GLOBAL=$config" >> "$GITHUB_ENV"
