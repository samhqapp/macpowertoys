#!/bin/sh
# Run in RELEASE_DIR after stapling and validating the installer.
set -eu
version=$1 edition=$2 backend=$3 build=$4
repo=samhqapp/macpowertoys
tag=v$version
dmg=MacPowerToys-$version.dmg
test -s "$dmg" || { echo "Missing or empty installer: $dmg" >&2; exit 1; }
checksum=$(shasum -a 256 "$dmg")
printf '%s\n' "$checksum" | tee "$dmg.sha256"
printf '{"version":"%s","edition":"%s","notarized":true}\n' "$version" "$edition" > release.json
test -f "$backend/releases.json" || { echo "Not published: RELEASE_BACKEND ($backend) has no releases.json."; exit 0; }

set -- "$dmg" "$dmg.sha256" release.json
view_release() {
    gh release view -R "$repo" "$tag" --json tagName,isDraft,databaseId
}
if info=$(view_release); then
    draft=$(printf '%s' "$info" | jq --arg tag "$tag" 'select(.tagName == $tag) | .isDraft')
    case "$draft" in
        true) gh release upload -R "$repo" "$tag" --clobber "$@" ;;
        false) ;; # A public retry may only resume registration.
        *) echo "Cannot confirm release status for $tag." >&2; exit 1 ;;
    esac
else
    gh release create -R "$repo" "$tag" --draft --verify-tag --title "MacPowerToys $version" --generate-notes "$@"
    info=$(view_release)
    draft=true
fi

id=$(printf '%s' "$info" | jq -e '.databaseId | numbers')
release=$(gh api "repos/$repo/releases/$id")
for file do
    if [ "$file" = "$dmg" ]; then sum=$checksum; else sum=$(shasum -a 256 "$file"); fi
    size=$(wc -c < "$file")
    printf '%s' "$release" | jq -e --arg tag "$tag" --argjson draft "$draft" \
        --arg file "$file" --argjson size "$size" --arg digest "sha256:${sum%% *}" '
        .tag_name == $tag and .draft == $draft and
        any(.assets[]; .name == $file and .state == "uploaded" and
            .size == $size and .size > 0 and .digest == $digest)' >/dev/null || {
        echo "Cannot verify $file on $tag. Check the release and restore the matching files before retrying." >&2
        exit 1
    }
done
if [ "$draft" = true ]; then
    gh release edit -R "$repo" "$tag" --draft=false
fi
zsh "$backend/scripts/publish-release.zsh" --no-upload --sha256 "${checksum%% *}" \
    --url "https://github.com/$repo/releases/download/$tag/$dmg" macpowertoys "$version" "$build" macpowertoys
