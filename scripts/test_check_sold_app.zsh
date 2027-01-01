#!/bin/zsh
# check-sold-app.zsh lets one launch daemon through, the file sharing helper, and nothing beside it. Made-up apps only.
set -euo pipefail
check=${0:A:h}/check-sold-app.zsh out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
label=com.surajmandal.macpowertoys.smb-helper
# No certificate here: this stand-in says yes only to the right question about the right program. What is in a signature it
# leaves to the real codesign.
mkdir "$out/bin"
print -r -- '#!/bin/zsh
[[ $1 == --verify ]] || exec /usr/bin/codesign "$@"
[[ $* == "--verify --strict -a "(arm64|x86_64)" -R=identifier \"'$label'\" and anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] and certificate leaf[field.1.2.840.113635.100.6.1.13] and certificate leaf[subject.OU] = \"GF57JXJF5A\" "*/Contents/Helpers/macpowertoys_smb_helper ]]' > "$out/bin/codesign"
chmod +x "$out/bin/codesign"

# The helper's program for both kinds of processors, signed in good and bad ways.
print 'int main(void) { return 0; }' > "$out/main.c"
clang -arch arm64 -arch x86_64 "$out/main.c" -o "$out/plain"
plutil -create xml1 "$out/rights.plist"
plutil -insert 'com\.apple\.security\.get-task-allow' -bool true "$out/rights.plist"
sign() { cp "$out/plain" "$out/$1"; codesign --force --sign - -i $label "${@:2}" "$out/$1" 2>/dev/null }
sign good --options runtime
sign soft
sign rights --options runtime --entitlements "$out/rights.plist"
for kind in good soft rights; do lipo "$out/$kind" -thin x86_64 -output "$out/$kind.x86_64"; done
lipo "$out/good" -thin arm64 -output "$out/good.arm64"
for kind in soft rights; do lipo -create "$out/good.arm64" "$out/$kind.x86_64" -output "$out/half_$kind"; done

# app_case <passes or stops> <what it is> <change>: the app as it ships, then the change, then the check.
app_case() {
  local folder=$(mktemp -d "$out/case.XXXX") code=0
  local app=$folder/Test.app
  local inner="$app/Contents/Helpers/MacPowerToys Pro.app" daemons=$app/Contents/Library/LaunchDaemons program=$app/Contents/Helpers/macpowertoys_smb_helper
  mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$inner/Contents" "$daemons"
  print app > "$app/Contents/MacOS/MacPowerToys"
  chmod +x "$app/Contents/MacOS/MacPowerToys"
  plutil -create xml1 "$app/Contents/Info.plist"
  plutil -create xml1 "$inner/Contents/Info.plist"
  touch "$app/Contents/Helpers/macpowertoys"
  cp "$out/good" "$program"
  print -r -- '{"Label":"'$label'","BundleProgram":"Contents/Helpers/macpowertoys_smb_helper","MachServices":{"'$label'":true},"AssociatedBundleIdentifiers":["com.surajmandal.macpowertoys"]}' > "$folder/job.json"
  plutil -convert xml1 -o "$daemons/$label.plist" "$folder/job.json"
  eval "$3"
  PATH=$out/bin:$PATH zsh "$check" "$app" >"$folder/said" 2>&1 || code=$?
  [[ $1 == passes && $code == 0 || $1 == stops && $code == 1 && -s $folder/said ]] && return
  echo "FAIL: the check $([[ $1 == passes ]] && echo stopped || echo missed) $2"
  cat "$folder/said"
  return 1
}
jobs=()
passes() { app_case passes "$@" & jobs+=($!) }
stops() { app_case stops "$@" & jobs+=($!) }

passes "the app with its file sharing helper" ''
passes "an app without the helper" 'rm -r "$daemons" "$program"'
passes "an app with nothing beside it" 'rm -r "$daemons" "$app/Contents/Helpers"'
passes "a link inside the app" 'ln -s ../Info.plist "$app/Contents/Resources/link.plist"'
stops "a second daemon" 'cp "$daemons/$label.plist" "$daemons/other.plist"'
stops "a folder beside the daemon" 'mkdir "$daemons/more"'
stops "a link to nothing" 'ln -s Info.plist "$app/Contents/Resources/link.plist"'
stops "a link beside the daemon" 'ln -s /tmp/other.plist "$daemons/other.plist"'
stops "another name" 'mv "$daemons/$label.plist" "$daemons/other.plist"'
stops "a link in place of the plist" 'mv "$daemons/$label.plist" "$folder/job.plist"; ln -s "$folder/job.plist" "$daemons/$label.plist"'
stops "another program" 'plutil -replace BundleProgram -string Contents/MacOS/MacPowerToys "$daemons/$label.plist"'
stops "arguments" 'plutil -insert ProgramArguments -json "[\"sh\",\"-c\",\"true\"]" "$daemons/$label.plist"'
stops "a start at login" 'plutil -insert RunAtLoad -bool true "$daemons/$label.plist"'
stops "a second service" 'plutil -insert MachServices.other -bool true "$daemons/$label.plist"'
stops "a daemon without its program" 'rm "$program"'
stops "a program without its daemon" 'rm "$daemons/$label.plist"'
stops "a password window" 'print "do shell script (item 1 of argv) with prompt (item 2 of argv) with administrator privileges" >> "$app/Contents/MacOS/MacPowerToys"'

# Anywhere else in the app.
for place in LaunchServices LaunchAgents launchagents; do
  stops "a file in $place" 'mkdir "$app/Contents/Library/'$place'"; touch "$app/Contents/Library/'$place'/helper"'
done
for place in LaunchDaemons LaunchAgents LaunchServices; do
  stops "$place of an app inside the app" 'mkdir -p "$inner/Contents/Library/'$place'"; touch "$inner/Contents/Library/'$place'/job"'
done
stops "a link as LaunchAgents" 'mkdir "$app/Contents/Resources/jobs"; ln -s ../Resources/jobs "$app/Contents/Library/LaunchAgents"'
stops "a link as LaunchDaemons" 'mv "$daemons" "$app/Contents/Resources/jobs"; ln -s ../Resources/jobs "$daemons"'
stops "a link as Library, to jobs in the app" 'mkdir -p "$app/Contents/Resources/more/LaunchAgents"; touch "$app/Contents/Resources/more/LaunchAgents/job"; ln -s ../../../Resources/more "$inner/Contents/Library"'
stops "a link as Library, to a place outside the app" 'mkdir -p "$folder/more/LaunchAgents"; ln -s "$folder/more" "$inner/Contents/Library"'
stops "a job among the resources" 'cp "$daemons/$label.plist" "$app/Contents/Resources/later.plist"'
stops "an app that names a root helper" 'plutil -insert SMPrivilegedExecutables -json "{\"other\":\"anchor apple\"}" "$app/Contents/Info.plist"'
stops "an app inside the app that names a root helper" 'plutil -insert SMPrivilegedExecutables -json "{\"other\":\"anchor apple\"}" "$inner/Contents/Info.plist"'
stops "another program in Helpers" 'touch "$app/Contents/Helpers/other"'
stops "another app in Helpers" 'mkdir "$app/Contents/Helpers/Other.app"'
stops "a hidden file in Helpers" 'touch "$app/Contents/Helpers/.other"'
stops "a link in Helpers" 'rm "$app/Contents/Helpers/macpowertoys"; ln -s ../MacOS/MacPowerToys "$app/Contents/Helpers/macpowertoys"'

# The signature of the helper.
stops "a helper without the hardened runtime" 'cp "$out/soft" "$program"'
stops "a helper with entitlements" 'cp "$out/rights" "$program"'
stops "a helper without the hardened runtime on Intel" 'cp "$out/half_soft" "$program"'
stops "a helper with entitlements on Intel" 'cp "$out/half_rights" "$program"'
stops "a helper that is no program" 'print text > "$program"'
# Without the stand-in the real codesign answers: the right name, and no certificate of ours.
stops "a program that is not ours" 'out=$folder'

fail=0
for job in $jobs; do wait $job || fail=1; done
(( fail )) || echo "PASS: $#jobs made-up apps"
exit $fail
