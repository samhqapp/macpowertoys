#!/bin/zsh
# Fails when the install recipe copies the app without stopping it first in the same recipe.
# Usage: zsh scripts/check-install-stops-app.sh [Makefile]
makefile=${1:-${0:A:h:h}/Makefile}
recipe=$(awk '/^install:/ { on = 1; next } on && /^[^\t]/ { exit } on' "$makefile")
stop=$(print -r -- "$recipe" | grep -n 'stop-installed-app.sh' | cut -d: -f1 | head -1)
copy=$(print -r -- "$recipe" | grep -nE 'ditto|swap-installed-app.sh' | cut -d: -f1 | head -1)
if [[ -z $stop || -z $copy ]] || (( stop > copy )); then
  echo "$makefile: the install recipe must run zsh scripts/stop-installed-app.sh before the copy (swap-installed-app.sh). A quit before make install leaves the build's minutes open for a relaunch, and the install then refuses."
  exit 1
fi
