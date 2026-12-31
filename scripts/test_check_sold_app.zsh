#!/bin/zsh
# check-sold-app.zsh lets one launch daemon through, the file sharing helper, and nothing beside it. Made-up apps only.
set -euo pipefail
check=${0:A:h}/check-sold-app.zsh out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
label=com.surajmandal.macpowertoys.smb-helper
app=$out/Test.app daemons=$out/Test.app/Contents/Library/LaunchDaemons program=$out/Test.app/Contents/Helpers/macpowertoys_smb_helper
# No certificate here: this stand-in says yes only to the right question about the right program.
mkdir "$out/bin"
print -r -- '#!/bin/zsh
[[ $* == "--verify --strict -R=identifier \"'$label'\" and anchor apple generic and certificate leaf[subject.OU] = \"GF57JXJF5A\" "*/Contents/Helpers/macpowertoys_smb_helper ]]' > "$out/bin/codesign"
chmod +x "$out/bin/codesign"

# fresh: an app with the helper as it ships.
fresh() {
  rm -rf "$app"
  mkdir -p "$app/Contents/MacOS" "$app/Contents/Helpers" "$daemons"
  print app > "$app/Contents/MacOS/MacPowerToys"
  chmod +x "$app/Contents/MacOS/MacPowerToys"
  plutil -create xml1 "$app/Contents/Info.plist"
  cp /usr/bin/true "$program"
  print -r -- '{"Label":"'$label'","BundleProgram":"Contents/Helpers/macpowertoys_smb_helper","MachServices":{"'$label'":true},"AssociatedBundleIdentifiers":["com.surajmandal.macpowertoys"]}' > "$out/job.json"
  plutil -convert xml1 -o "$daemons/$label.plist" "$out/job.json"
}
passes() { PATH=$out/bin:$PATH zsh "$check" "$app" >/dev/null || { echo "FAIL: the check stopped $1"; exit 1 } }
stops() { ! PATH=$out/bin:$PATH zsh "$check" "$app" >/dev/null || { echo "FAIL: the check missed $1"; exit 1 } }

fresh; passes "the app with its file sharing helper"
fresh; rm -r "$daemons" "$program"; passes "an app without the helper"
fresh; cp "$daemons/$label.plist" "$daemons/other.plist"; stops "a second daemon"
fresh; mkdir "$daemons/more"; stops "a folder beside the daemon"
fresh; ln -s /tmp/other.plist "$daemons/other.plist"; stops "a link beside the daemon"
fresh; mv "$daemons/$label.plist" "$daemons/other.plist"; stops "another name"
fresh; mv "$daemons/$label.plist" "$out/job.plist"; ln -s "$out/job.plist" "$daemons/$label.plist"; stops "a link in place of the plist"
fresh; plutil -replace BundleProgram -string Contents/MacOS/MacPowerToys "$daemons/$label.plist"; stops "another program"
fresh; plutil -insert ProgramArguments -json '["sh","-c","true"]' "$daemons/$label.plist"; stops "arguments"
fresh; plutil -insert RunAtLoad -bool true "$daemons/$label.plist"; stops "a start at login"
fresh; plutil -insert MachServices.other -bool true "$daemons/$label.plist"; stops "a second service"
fresh; rm "$program"; stops "a daemon without its program"
fresh; rm "$daemons/$label.plist"; stops "a program without its daemon"
fresh; mkdir -p "$app/Contents/Library/LaunchServices"; touch "$app/Contents/Library/LaunchServices/helper"; stops "the root helper of a separate app"
fresh; print 'do shell script (item 1 of argv) with prompt (item 2 of argv) with administrator privileges' >> "$app/Contents/MacOS/MacPowerToys"; stops "a password window"
# The real codesign: the right name with no certificate of ours.
fresh; codesign --force --sign - -i $label "$program" 2>/dev/null
! zsh "$check" "$app" >/dev/null || { echo "FAIL: the check missed a program that is not ours"; exit 1 }
