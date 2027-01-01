#!/bin/zsh
# Deletes an app that an install replaced, or keeps it while one of its programs still runs. macOS checks a running
# program against its file. Without the file, a program that goes on running loses its privacy permissions some time
# later, such as the one for an external drive. Each call also deletes the copies from before that nothing uses now.
# Usage: zsh scripts/keep-running-copy.sh [replaced app]
set -u
setopt null_glob
kept=${MPT_KEPT_COPIES:-$HOME/Library/Caches/com.surajmandal.macpowertoys.kept}
lsregister=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

# Looks at the files and not at the names, because a running program keeps the path that it was started with.
runs() {
  local programs=("$1"/**/Contents/MacOS/*(.))
  (( $#programs )) && [[ -n $(/usr/sbin/lsof -t -- $programs 2>/dev/null) ]]
}

for copy in "$kept"/*/*.app; do
  runs "$copy" || rm -rf -- "${copy:h}"
done
[[ -n ${1:-} ]] || exit 0
app=${1:A}
[[ -d $app && $app == *.app && $app != /Applications/* ]] || { echo "No replaced app at $app."; exit 1 }
if runs "$app"; then
  folder=$kept/$(uuidgen)
  # Same volume, so this is a rename and the running programs notice nothing.
  mkdir -p "$folder" && mv "$app" "$folder/" || exit 1
  # Nobody may open the old copy by its name.
  $lsregister -u "$folder/${app:t}" 2>/dev/null
  echo "Programs of the old ${app:t:r} still run. Its files stay until they end."
else
  rm -rf -- "$app"
fi
