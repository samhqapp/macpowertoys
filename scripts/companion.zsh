#!/bin/zsh
# Writes the Info.plist of a tool that ships as its own app (powertoys/Core/Companion.swift). `make companion` runs it.
# Usage: companion.zsh <tool id> <name people see> <output plist> [1 when it installs the root helper] [plist of more keys]
set -euo pipefail
tool=$1 name=$2 out=$3 root_helper=${4:-} more=${5:-}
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
if [[ $root_helper == 1 ]]; then
  plutil -insert SMPrivilegedExecutables -json '{}' "$out"
  plutil -insert 'SMPrivilegedExecutables.com\.surajmandal\.macpowertoys\.helper' -string \
    'identifier "com.surajmandal.macpowertoys.helper" and anchor apple generic and certificate leaf[subject.OU] = "GF57JXJF5A"' "$out"
fi
# Merge adds keys and never changes one that is there.
[[ -z $more ]] || /usr/libexec/PlistBuddy -c "Merge \"$more\"" "$out" >/dev/null
plutil -lint -s "$out"
