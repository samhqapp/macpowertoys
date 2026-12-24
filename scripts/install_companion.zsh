#!/bin/zsh
# Puts one separate app (`make companion`) in /Applications and restarts it when it ran. `make install-companion` runs it.
# The old copy always quits first: an app that keeps running after its files changed shows old tools beside the new ones.
# Usage: install_companion.zsh <built app>
set -uo pipefail
app=${1:A}
name=${app:t:r}
dest=/Applications/$name.app
tool=$(plutil -extract MPTCompanionTool raw "$app/Contents/Info.plist" 2>/dev/null) || { echo "$app is not a separate app."; exit 1 }
codesign --verify --deep --strict -R='anchor apple generic and certificate leaf[subject.OU] = "GF57JXJF5A"' "$app" || exit 1

# Companion One restarts Helper from the new copy, and that ends every question a question waits for.
inbox="$HOME/Library/Application Support/MPTCompanion/inbox.json"
if [[ $tool == companion-one && -f $inbox ]] && jq -e 'any(.[]; .state == "waiting" or .state == "reviewing")' "$inbox" >/dev/null; then
  echo "A question waits for your answer in Companion One. Answer it, then run this again."
  exit 1
fi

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
# Helper outlives Companion One. A new Companion One replaces an Helper app that still runs from the old copy.
helper="^$dest/Contents/Helpers/MacPowerToys Helper.app/Contents/MacOS/MacPowerToysCompanion( --sam-permission.*)?\$"
old=$(pgrep -f "$helper" | head -1)
[[ -n $old ]] && ran=1

zsh "${0:A:h}/swap-installed-app.sh" "$app" || exit 1
echo "$name $(plutil -extract MPTSourceCommit raw "$dest/Contents/Info.plist") installed."

(( ran )) || exit 0
# Right after a swap, macOS can still refuse the first open.
for _ in {1..5}; do open -g "$dest" 2>/dev/null; sleep 2; pgrep -f "$running" >/dev/null && break; done
pgrep -f "$running" >/dev/null || { echo "$name did not start. Open it from /Applications."; exit 1 }
echo "$name restarted."

[[ -n $old ]] || exit 0
for _ in {1..60}; do
  now=$(pgrep -f "$helper" | head -1)
  [[ -n $now && $now != $old ]] && { echo "Helper restarted."; exit 0 }
  sleep 0.5
done
echo "Helper did not restart. Open Companion One and click Open."
exit 1
