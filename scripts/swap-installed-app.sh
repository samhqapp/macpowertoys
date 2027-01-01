#!/bin/zsh
# Puts a new build of MacPowerToys or a separate app at its /Applications path with one atomic swap, then deletes the old
# copy outside /Applications, or keeps it there while a program of it still runs (keep-running-copy.sh). The installed path
# never disappears: AppCleaner's SmartDelete pops up when a bundle there is deleted.
# Usage: zsh scripts/swap-installed-app.sh <new app>
set -e
new=${1:A}
name=${new:t}
dest=/Applications/$name
# Same volume as /Applications, so the swap is a rename and not a copy.
stage=$HOME/Library/Caches/com.surajmandal.macpowertoys.install
[[ -d $new && $name == *.app ]] || { echo "No app at $new."; exit 1 }
rm -rf "$stage"
mkdir -p "$stage"
ditto "$new" "$stage/$name"
if [[ -d $dest ]]; then
  /usr/bin/python3 -c '
import ctypes, os, sys
libc = ctypes.CDLL(None, use_errno=True)
RENAME_SWAP = 2
if libc.renamex_np(sys.argv[1].encode(), sys.argv[2].encode(), RENAME_SWAP) != 0:
    sys.exit("Swap into /Applications failed: " + os.strerror(ctypes.get_errno()))
' "$stage/$name" "$dest"
else
  mv "$stage/$name" "$dest"
fi
# Finder, Raycast and Spotlight keep the old icon until the bundle's date changes and Launch Services reads it again.
touch "$dest"
lsregister=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
$lsregister -f "$dest"
# Xcode registers the build copy too, and a link to an app that does not run could then start that one.
[[ $new == $dest ]] || $lsregister -u "$new" || true
# A program inside that runs on its own goes on, and it needs its files.
[[ ! -d $stage/$name ]] || zsh "${0:A:h}/keep-running-copy.sh" "$stage/$name"
rm -rf "$stage"
