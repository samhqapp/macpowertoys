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

sw_vers | tee "$out/system.txt"
open -g "$app"
sleep 10
pid=$(pgrep -x MacPowerToys)
[[ -n $pid ]] || { fail "MacPowerToys did not start"; }
windows > "$out/00-launch.txt"
screencapture -x "$out/00-launch.png"
echo "Windows after a background launch: $(wc -l < "$out/00-launch.txt")"
link diagnostics/close-panels
wait_for closed 5

if [[ -n $pid ]]; then
  for page in all-tools favorites settings-general settings-marketplace settings-about apps-by-sam \
    tool/rclone tool/ruler tool/awake tool/color-picker tool/text-extractor tool/input-devices tool/stage-manager; do
    shoot "main-${page//\//-}" "open/main/$page" diagnostics/close-window/main
  done
  for page in stage-manager window-manager appearance shortcuts app-rules; do
    shoot "window-control-$page" "open/stage-manager/$page" diagnostics/close-window/main
  done
  for page in transfers remotes dev-sync activity log limits; do
    shoot "rclone-$page" "open/rclone/$page" diagnostics/close-window/rclone
  done
  for page in mouse trackpad device buttons cleaning; do
    shoot "input-devices-$page" "open/input-devices/$page" diagnostics/close-window/input-devices
  done
  shoot color-picker open/color-picker diagnostics/close-window/color-picker
  shoot ruler open/ruler diagnostics/close-window/ruler
  for tab in home rclone input-devices stage-manager; do
    shoot "menu-$tab" "diagnostics/open-panel/main?tab=$tab" diagnostics/close-panels
  done
  for tool in rclone awake color-picker text-extractor input-devices stage-manager ruler; do
    shoot "menu-tool-$tool" "diagnostics/open-tool-panel/$tool" diagnostics/close-panels
  done
  if [[ ${WITH_EXTRAS:-} == true ]]; then
    shoot logs open/logs diagnostics/close-window/logs
    shoot portman open/portman diagnostics/close-window/portman
    shoot main-fan open/main/fan diagnostics/close-window/main
    shoot menu-portman diagnostics/open-panel/portman diagnostics/close-panels
  fi
  link diagnostics/appearance/dark
  shoot dark-all-tools open/main/all-tools diagnostics/close-window/main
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
log show --process MacPowerToys --last 15m --style compact --predicate 'messageType == error OR messageType == fault' \
  > "$out/errors.log" 2>/dev/null
exit "$failed"
