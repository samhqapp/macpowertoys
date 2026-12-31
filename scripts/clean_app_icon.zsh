#!/bin/zsh
# Replaces the .icns that Xcode made with one without the light rim, then signs the app again as it was signed.
# macOS 14 and 15, the separate apps' rows in MacPowerToys and the Agents app show this file. Newer macOS draws the icon
# from the asset catalog.
# Usage: clean_app_icon.zsh <app> <source.icon>
set -euo pipefail
app=$1 source=$2
icns="$app/Contents/Resources/${source:t:r}.icns"
[[ -f $icns ]] || { echo "${app:t} has no ${icns:t}."; exit 1 }
swift "${0:A:h}/icon_edges.swift" render "$source" "$icns"
identity=$(codesign -dv --verbose=4 "$app" 2>&1 | sed -n 's/^Authority=\(Developer ID Application.*\)/\1/p')
timestamp=--timestamp
[[ -n $identity ]] || { identity=- timestamp=--timestamp=none }
codesign --force --sign "$identity" $timestamp --preserve-metadata=entitlements,requirements,flags,runtime "$app"
