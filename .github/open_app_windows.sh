#!/bin/bash
# Opens every window of a built MacPowerToys.app on a hosted Mac and saves a picture of each.
# Fails when a window does not open, the process ends or changes, or macOS writes a crash report.
# Usage: open_app_windows.sh <MacPowerToys.app> <output folder>
set -uo pipefail

app=$1
out=$2
mkdir -p "$out"
[[ -n "${CI:-}" ]] || { echo "Only for a hosted Mac: it opens windows and resets nothing."; exit 1; }
swiftc -O "$(dirname "$0")/window_list.swift" -o "$RUNNER_TEMP/window_list" || exit 1
failed=0
fail() { echo "::error::$1 ($(sw_vers -productVersion))"; failed=1; }

pid=""
# Status items (layer 25) are always there; anything thinner than the ruler is a helper window.
windows() { "$RUNNER_TEMP/window_list" "$pid" | awk '{ split($3, size, "x") } $2 != 25 && size[1] >= 30 && size[2] >= 30'; }
wait_for() { # open|closed, seconds
  for _ in $(seq $(($2 * 2))); do
    if [[ $1 == open ]]; then [[ -n $(windows) ]] && return 0; else [[ -z $(windows) ]] && return 0; fi
    sleep 0.5
  done
  return 1
}
link() { open -g -a "$app" "macpowertoys://$1"; }

shoot() { # picture name, link, link that closes it
  local name=$1 id rest
  link "$2"
  if ! wait_for open 20; then fail "No window for $2"; screencapture -x "$out/$name-missing.png"; fi
  sleep 2
  windows | tee "$out/$name.txt"
  while read -r id rest; do
    screencapture -x -o -l "$id" "$out/$name-$id.png" || true
  done < "$out/$name.txt"
  [[ $(pgrep -x MacPowerToys) == "$pid" ]] || fail "MacPowerToys ended while $2 was open"
  link "$3"
  wait_for closed 10 || echo "::warning::A window stays after $3"
}

bundle=$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")
tools="rclone awake color-picker text-extractor input-devices stage-manager ruler"
# These runs are not people.
defaults write "$bundle" app.shareDailyCounts -bool false
# A tool's own menu panel needs its own icon.
for tool in $tools; do defaults write "$bundle" "tool.$tool.menuBarDisplayMode" both; done

start() {
  open -g --arch "${APP_ARCH:-arm64}" "$app"
  # The first start of the Intel code waits for Rosetta.
  for _ in $(seq 120); do
    pid=$(pgrep -x MacPowerToys) && return
    sleep 1
  done
}

sw_vers | tee "$out/system.txt"
start
if [[ -z $pid ]]; then fail "MacPowerToys did not start"; else wait_for open 60; fi
sleep 5
# P_TRANSLATED marks a process that runs with Rosetta.
translated=$(($(ps -o flags= -p "${pid:-0}" | awk '{ print "0x" $1 }') + 0 & 0x20000))
[[ ${APP_ARCH:-arm64} == arm64 || $translated != 0 ]] || fail "The app does not run its Intel code"
windows > "$out/00-launch.txt"
screencapture -x "$out/00-launch.png"
echo "Windows after a background launch: $(wc -l < "$out/00-launch.txt")"
if [[ -n $pid && $(pgrep -x MacPowerToys) != "$pid" ]]; then
  fail "MacPowerToys ended right after its start"
  log show --last 5m --info --style compact --predicate 'process == "MacPowerToys"' > "$out/start.log" 2>/dev/null
  pid=""
fi

if [[ -n $pid ]]; then
  link diagnostics/close-panels
  wait_for closed 5
  for page in all-tools favorites settings-general settings-marketplace settings-about apps-by-sam \
    tool/ruler tool/awake tool/color-picker tool/text-extractor; do
    shoot "main-${page//\//-}" "open/main/$page" diagnostics/close-window/main
  done
  # These tools have pages of their own in the main window. The app reads the saved page when it starts.
  for place in stage-manager/{stage-manager,window-manager,appearance,shortcuts,app-rules,overview} \
    rclone/{transfers,remotes,dev-sync,activity,log,limits,ignore,retries,engine,binary,overview} \
    input-devices/{mouse,trackpad,device,buttons,cleaning,overview}; do
    [[ $(pgrep -x MacPowerToys) == "$pid" ]] || fail "MacPowerToys ended before $place"
    pkill -x MacPowerToys
    while pgrep -x MacPowerToys > /dev/null; do sleep 0.5; done
    defaults write "$bundle" "main.tool.${place%/*}.page" "${place#*/}"
    start
    wait_for open 30
    shoot "main-${place//\//-}" "open/main/tool/${place%/*}" diagnostics/close-window/main
  done
  for page in transfers dev-sync activity; do
    shoot "rclone-$page" "open/rclone/$page" diagnostics/close-window/rclone
  done
  shoot input-devices open/input-devices diagnostics/close-window/input-devices
  shoot color-picker open/color-picker diagnostics/close-window/color-picker
  shoot ruler open/ruler diagnostics/close-window/ruler
  for tab in home cloud-sync input-devices stage-manager; do
    shoot "menu-$tab" "diagnostics/open-panel/main?tab=$tab" diagnostics/close-panels
  done
  for tool in $tools; do
    shoot "menu-tool-$tool" "diagnostics/open-tool-panel/$tool" diagnostics/close-panels
  done
  if [[ ${WITH_EXTRAS:-} == true ]]; then
    shoot logs open/logs diagnostics/close-window/logs
    shoot portman open/portman diagnostics/close-panels
    shoot main-fan open/main/fan diagnostics/close-window/main
  fi
  link diagnostics/appearance/light
  shoot light-all-tools open/main/all-tools diagnostics/close-window/main
  link open/main/all-tools
  wait_for open 20
  osascript "$(dirname "$0")/menu_titles.applescript" 2>&1 | tee "$out/menus.txt"
fi
sleep 5
[[ -n $pid && $(pgrep -x MacPowerToys) == "$pid" ]] || fail "MacPowerToys is gone at the end"
for folder in "$HOME/Library/Logs/DiagnosticReports" /Library/Logs/DiagnosticReports; do
  find "$folder" -name 'MacPowerToys*' -exec cp {} "$out/" \; 2>/dev/null
done
if ls "$out" | grep -qE '^MacPowerToys.*\.(ips|crash|hang)$'; then fail "macOS wrote a crash report"; fi
# The app records most crashes itself and ends before macOS can.
crashes="$HOME/Library/Application Support/$bundle/IndieCrumb/crashes"
if [[ -n $(ls "$crashes" 2>/dev/null) ]]; then
  fail "MacPowerToys recorded a crash"
  mkdir -p "$out/crashes" && cp "$crashes"/* "$out/crashes/"
fi
log show --last 30m --style compact \
  --predicate 'process == "MacPowerToys" AND (messageType == error OR messageType == fault)' > "$out/errors.log" 2>/dev/null
exit "$failed"
