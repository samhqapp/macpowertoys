#!/bin/zsh
# Writes the Info.plist of a tool that ships as its own app (powertoys/Core/Companion.swift). `make companion` runs it.
# Usage: companion.zsh <tool id> <name people see> <output plist>
set -euo pipefail
tool=$1 name=$2 out=$3
repo=${0:A:h:h}
mkdir -p "${out:h}"
cp "$repo/powertoys/Info.plist" "$out"
plutil -insert MPTCompanionTool -string "$tool" "$out"
# macOS starts it on its own, so nothing else tells a process list that it belongs to MacPowerToys.
plutil -insert SamParentBundleIdentifier -string com.surajmandal.macpowertoys "$out"
# Its home is the menu bar. It joins the Dock only while a window is open (powertoys/Core/dock_presence.swift).
# Event Viewer has no icon there: it is only its window.
[[ $tool == logs ]] || plutil -insert LSUIElement -bool true "$out"
# The privacy questions name the app that asks.
for key in NSAudioCaptureUsageDescription NSLocationUsageDescription \
           NSScreenCaptureUsageDescription NSLocalNetworkUsageDescription NSMicrophoneUsageDescription \
           NSDesktopFolderUsageDescription NSDocumentsFolderUsageDescription NSDownloadsFolderUsageDescription \
           NSRemovableVolumesUsageDescription; do
  text=$(plutil -extract $key raw "$out")
  plutil -replace $key -string "${text//MacPowerToys/$name}" "$out"
done
# Only these install the root helper, which accepts their bundle IDs (NetToysHelper/Info.plist).
case $tool in
  fan|companion-one)
    plutil -insert SMPrivilegedExecutables -json '{}' "$out"
    plutil -insert 'SMPrivilegedExecutables.com\.surajmandal\.macpowertoys\.helper' -string \
      'identifier "com.surajmandal.macpowertoys.helper" and anchor apple generic and certificate leaf[subject.OU] = "GF57JXJF5A"' "$out" ;;
esac
plutil -lint -s "$out"
