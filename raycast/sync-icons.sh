#!/bin/sh
set -eu

repo_dir=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
host_assets="$repo_dir/powertoys/Assets.xcassets"
# Pro art lives in the private checkout; a public clone keeps the committed PNGs.
pro_dir="$repo_dir/../macpowertoys-pro/Sources/MacPowerToysPro"
mode=${1:-write}
status=0

if [ "$mode" = "--check" ]; then
  output_dir=$(mktemp -d "${TMPDIR:-/tmp}/macpowertoys-raycast-icons.XXXXXX")
  trap 'rm -rf "$output_dir"' EXIT
else
  output_dir="$repo_dir/raycast/assets"
fi

compare() {
  if [ "$mode" = "--check" ] && ! cmp -s "$output_dir/$1" "$repo_dir/raycast/assets/$1"; then
    echo "Stale Raycast icon: $1"
    status=1
  fi
}

# render <imageset dir> <command name>: icon-dark.svg also gives Raycast's dark theme icon (<name>@dark.png).
render() {
  if [ -f "$1/icon.png" ]; then
    cp "$1/icon.png" "$output_dir/$2.png"
  else
    render_svg "$1/icon.svg" "$output_dir/$2.png"
  fi
  compare "$2.png"
  if [ -f "$1/icon-dark.svg" ]; then
    render_svg "$1/icon-dark.svg" "$output_dir/$2@dark.png"
    compare "$2@dark.png"
  fi
}

render_svg() {
  if command -v rsvg-convert >/dev/null 2>&1; then
    rsvg-convert -w 512 -h 512 --output "$2" "$1"
  elif command -v magick >/dev/null 2>&1; then
    magick -background none "$1" -resize 512x512 "$2"
  else
    echo "SVG icon rendering needs rsvg-convert or ImageMagick." >&2
    exit 1
  fi
}

render "$host_assets/CloudSyncLogo.imageset" cloud-sync
render "$host_assets/LogsLogo.imageset" logs
render "$host_assets/RulerLogo.imageset" ruler
render "$host_assets/AwakeLogo.imageset" awake
render "$host_assets/ColorPickerLogo.imageset" color-picker
render "$host_assets/TextExtractorLogo.imageset" text-extractor
render "$host_assets/InputDevicesLogoA.imageset" input-devices
render "$host_assets/PortmanLogo.imageset" portman
if [ -d "$pro_dir" ]; then
  render "$pro_dir/NotesArt.xcassets/NotesLogo.imageset" notes
  render "$pro_dir/OpenWithArt.xcassets/OpenWithLogo.imageset" open-with
fi

render_svg "$repo_dir/raycast/assets/extension-icon.svg" "$output_dir/extension-icon.png"
compare extension-icon.png

exit "$status"
