#!/bin/zsh
# MacPowerToys itself must hold none of the tools that ship as their own apps (powertoys/Core/Companion.swift).
# `make verify-app` runs it on each build.
# Usage: check-sold-app.zsh <MacPowerToys.app> [file with more]
# Each line of the file is `type <Swift type>`, `text <words>` or `part <path in the app>`; a # starts a comment.
set -uo pipefail
app=$1 fail=0
typeset -a types texts parts
if [[ -n ${2:-} ]]; then
  [[ -r $2 ]] || { echo "FAIL  cannot read $2"; exit 1 }
  while read -r kind value; do
    case $kind in
      type) types+=("$value") ;;
      text) texts+=("$value") ;;
      part) parts+=("$value") ;;
      ''|\#*) ;;
      *) echo "FAIL  $2 has an unknown line: $kind"; exit 1 ;;
    esac
  done < "$2"
fi
bad() { print -r -- "FAIL  $1"; fail=1 }
[[ -x $app/Contents/MacOS/MacPowerToys ]] || { bad "no app at $app"; exit 1 }
# Swift keeps each type's name in the program.
names=$(strings -a "$app/Contents/MacOS/MacPowerToys")
for type in FanControlService FanHelperService PortmanService LogsWindowView \
  SystemControlTool MainPanelProcessQuit MacPowerToysHelperContract SandboxRecoveryStatus $types; do
  [[ $names == *$type* ]] && bad "the app holds $type; wrap its file in #if MPT_EXTRAS"
done
# Texts a person would only see in a moved tool.
for text in "with administrator privileges" "fan helper" "Fan control" "Ports & processes" "Each port now opens on this Mac" "Extra protected process names" \
  "Could not export logs" "mpt-portman" "mpt-fans" "Your SSH hosts are kept" "SidebarGlyphPortman" $texts; do
  [[ $names == *$text* ]] && bad "the app holds the text \"$text\"; it belongs to a separate app"
done
for part in "Contents/Library/LaunchServices" $parts; do
  [[ -n $(find "$app/$part" -type f 2>/dev/null | head -1) ]] && bad "the app holds $part"
done
# One program may run as root: the helper that turns on File Sharing. Its plist and its program come together, the plist says
# exactly this, and the program is ours. Anything else in LaunchDaemons, also a folder or a link, belongs to a separate app.
smb=com.surajmandal.macpowertoys.smb-helper smb_program=Contents/Helpers/macpowertoys_smb_helper
daemons=$app/Contents/Library/LaunchDaemons
smb_plist=$daemons/$smb.plist
smb_job='{"AssociatedBundleIdentifiers":["com.surajmandal.macpowertoys"],"BundleProgram":"'$smb_program'","Label":"'$smb'","MachServices":{"'$smb'":true}}'
smb_signed='identifier "'$smb'" and anchor apple generic and certificate leaf[subject.OU] = "GF57JXJF5A"'
[[ -n $(find "$daemons/" -mindepth 1 ! -name "$smb.plist" 2>/dev/null | head -1) ]] && bad "the app holds another launch daemon than $smb"
if [[ -e $smb_plist || -L $smb_plist || -e $app/$smb_program || -L $app/$smb_program ]]; then
  [[ -f $smb_plist && ! -L $smb_plist && $(plutil -convert json -o - "$smb_plist" 2>/dev/null | jq -cS .) == "$smb_job" ]] || bad "$smb.plist is missing or says something else"
  [[ -f $app/$smb_program && ! -L $app/$smb_program ]] && codesign --verify --strict -R="$smb_signed" "$app/$smb_program" 2>/dev/null || bad "$smb_program is missing or not signed as $smb"
fi
plutil -extract SMPrivilegedExecutables raw "$app/Contents/Info.plist" >/dev/null 2>&1 && bad "Info.plist names the root helper"
exit $fail
