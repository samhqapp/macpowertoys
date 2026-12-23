#!/bin/zsh
# MacPowerToys itself must hold none of the tools that ship as their own apps (powertoys/Core/Companion.swift): the
# payment partner does not take apps that watch or tune a Mac. `make verify-app` runs it on each build.
# Usage: check-sold-app.zsh <MacPowerToys.app>
set -uo pipefail
app=$1 fail=0
bad() { print -r -- "FAIL  $1"; fail=1 }
[[ -x $app/Contents/MacOS/MacPowerToys ]] || { bad "no app at $app"; exit 1 }
# Swift keeps each type's name in the program.
names=$(strings -a "$app/Contents/MacOS/MacPowerToys")
for type in FanControlService FanHelperService PortmanService MacTweaksWindowView LogsWindowView CompanionTwo CompanionOneModel CompanionHost \
  AudioReviveService MainPanelProcessQuit MacPowerToysHelperContract SandboxRecoveryStatus; do
  [[ $names == *$type* ]] && bad "the app holds $type; wrap its file in #if MPT_EXTRAS"
done
# Texts a person would only see in a moved tool.
for text in "with administrator privileges" "fan helper" "Fan control" "Ports & processes" "Each port now opens on this Mac" "Extra protected process names" \
  "Mac Tweaks restores" "Could not export logs" "Companion history" "Companion text" \
  "mpt-portman" "mpt-companionone" "Your SSH hosts are kept" "SidebarGlyphPortman"; do
  [[ $names == *$text* ]] && bad "the app holds the text \"$text\"; it belongs to a separate app"
done
for part in "Contents/Library/LaunchServices" "Contents/Library/LaunchDaemons" "Contents/Helpers/MacPowerToys Helper.app"; do
  [[ -n $(find "$app/$part" -type f 2>/dev/null | head -1) ]] && bad "the app holds $part"
done
plutil -extract SMPrivilegedExecutables raw "$app/Contents/Info.plist" >/dev/null 2>&1 && bad "Info.plist names the root helper"
exit $fail
