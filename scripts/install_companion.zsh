#!/bin/zsh
# Puts one separate app (`make companion`) in /Applications and restarts it when it ran. `make install-companion` runs it.
# The old copy always quits first: an app that keeps running after its files changed shows old tools beside the new ones.
# Usage: install_companion.zsh <built app> [hook script]
# The hook looks after a program inside the app that runs on its own: `<hook> before <app>` stops the install when it
# fails, `<hook> running <app>` prints that program's process, `<hook> installed <app>` runs right after the new copy is in
# place, and `<hook> after <app> <process>` waits for a new one.
set -uo pipefail
hook=${2:-}
app=${1:A}
name=${app:t:r}
dest=/Applications/$name.app
plutil -extract MPTCompanionTool raw "$app/Contents/Info.plist" >/dev/null 2>&1 || { echo "$app is not a separate app."; exit 1 }
codesign --verify --deep --strict -R='anchor apple generic and certificate leaf[subject.OU] = "GF57JXJF5A"' "$app" || exit 1

[[ -z $hook ]] || zsh "$hook" before "$dest" || exit 1

# By path and with any arguments, so a copy that macOS or a permission change started is found too.
running="^$dest/Contents/MacOS/$name( .*)?\$"
ran=0
if pkill -TERM -f "$running"; then
  ran=1
  for _ in {1..50}; do pgrep -f "$running" >/dev/null || break; sleep 0.2; done
  ! pgrep -f "$running" >/dev/null || { echo "$name did not quit. Quit it, then run this again."; exit 1 }
fi
# A copy with the same identity can also run from a build folder.
for asn in ${(f)"$(lsappinfo find bundleid="$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")")"}; do
  stray=$(lsappinfo info -only pid "${asn%:}" | sed -n 's/.*pid = \([0-9]*\).*/\1/p')
  [[ -n $stray ]] && kill "$stray" 2>/dev/null && ran=1
done
old=
[[ -z $hook ]] || old=$(zsh "$hook" running "$dest")
[[ -n $old ]] && ran=1

zsh "${0:A:h}/swap-installed-app.sh" "$app" || exit 1
echo "$name $(plutil -extract MPTSourceCommit raw "$dest/Contents/Info.plist") installed."
# Also when the app was closed: programs that it started earlier can still run from the old copy.
[[ -z $hook ]] || zsh "$hook" installed "$dest"

(( ran )) || exit 0
# Right after a swap, macOS can still refuse the first open.
for _ in {1..5}; do open -g "$dest" 2>/dev/null; sleep 2; pgrep -f "$running" >/dev/null && break; done
pgrep -f "$running" >/dev/null || { echo "$name did not start. Open it from /Applications."; exit 1 }
echo "$name restarted."

[[ -z $old ]] || zsh "$hook" after "$dest" "$old"
