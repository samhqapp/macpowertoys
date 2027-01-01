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
for part in $parts; do
  [[ -n $(find "$app/$part" -type f 2>/dev/null | head -1) ]] && bad "the app holds $part"
done
# One program may run as root: the helper that turns on File Sharing. Its plist and its program come together, the plist says
# exactly this, and the program is ours. Anything else in LaunchDaemons, also a folder or a link, belongs to a separate app.
smb=com.surajmandal.macpowertoys.smb-helper smb_program=Contents/Helpers/macpowertoys_smb_helper
daemons=$app/Contents/Library/LaunchDaemons
smb_plist=$daemons/$smb.plist
smb_job='{"AssociatedBundleIdentifiers":["com.surajmandal.macpowertoys"],"BundleProgram":"'$smb_program'","Label":"'$smb'","MachServices":{"'$smb'":true}}'
smb_signed='identifier "'$smb'" and anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] and certificate leaf[field.1.2.840.113635.100.6.1.13] and certificate leaf[subject.OU] = "GF57JXJF5A"'
[[ -n $(find "$daemons/" -mindepth 1 ! -name "$smb.plist" 2>/dev/null | head -1) ]] && bad "the app holds another launch daemon than $smb"
# macOS starts programs from these folders of an app, also of an app inside the app, whatever the case of the letters.
find "$app" \( -iname LaunchDaemons -o -iname LaunchAgents -o -iname LaunchServices \) -print0 2>/dev/null | while IFS= read -r -d '' folder; do
  [[ $folder == "$daemons" && ! -L $folder ]] && continue
  [[ ! -d $folder || -L $folder || -n $(find "$folder/" ! -type d | head -1) ]] && bad "macOS could start a program from ${folder#$app/}"
done
# A job can also wait under another name for something to install it.
find "$app" -type f -iname '*.plist' ! -path "$smb_plist" -print0 2>/dev/null | while IFS= read -r -d '' plist; do
  if plutil -extract Label raw "$plist" >/dev/null 2>&1; then
    for key in Program ProgramArguments BundleProgram; do
      plutil -extract $key raw "$plist" >/dev/null 2>&1 && bad "${plist#$app/} is a job for launchd"
    done
  fi
  plutil -extract SMPrivilegedExecutables raw "$plist" >/dev/null 2>&1 && bad "${plist#$app/} names a root helper"
done
# What a link outside the app points to is not in this check, and not in the signature.
find "$app" -type l -print0 2>/dev/null | while IFS= read -r -d '' link; do
  # A broken link can point outside and still look inside, so it fails too.
  [[ -e $link && ${link:A} == ${app:A}/* ]] || bad "${link#$app/} is a broken link or points outside the app"
done
# Every program that comes beside the app is on this list.
for item in "$app"/Contents/Helpers/*(DN); do
  case ${item:t} in
    "MacPowerToys Pro.app"|macpowertoys|${smb_program:t}) [[ -L $item ]] && bad "Contents/Helpers/${item:t} is a link" ;;
    *) bad "Contents/Helpers holds ${item:t}, which is not on the list in scripts/check-sold-app.zsh" ;;
  esac
done
# root_program <program>: ours by Developer ID, with the hardened runtime and no entitlements, for each kind of processor.
root_program() {
  local arch archs=($(lipo -archs "$1" 2>/dev/null))
  (( $#archs )) || return 1
  for arch in $archs; do
    codesign --verify --strict -a $arch -R="$smb_signed" "$1" 2>/dev/null || return 1
    # Not a pipe to `grep -q`: that ends early, and then codesign counts as failed now and then.
    [[ $(codesign -dv -a $arch "$1" 2>&1) =~ 'flags=0x[0-9a-f]+\(([a-z-]+,)*runtime[,)]' ]] || return 1
    [[ -z $(codesign -d -a $arch --entitlements - --xml "$1" 2>/dev/null) ]] || return 1
  done
}
if [[ -e $smb_plist || -L $smb_plist || -e $app/$smb_program || -L $app/$smb_program ]]; then
  [[ -f $smb_plist && ! -L $smb_plist && $(plutil -convert json -o - "$smb_plist" 2>/dev/null | jq -cS .) == "$smb_job" ]] || bad "$smb.plist is missing or says something else"
  [[ -f $app/$smb_program && ! -L $app/$smb_program ]] && root_program "$app/$smb_program" ||
    bad "$smb_program is missing, or not signed as $smb with our Developer ID, the hardened runtime and no entitlements"
fi
exit $fail
