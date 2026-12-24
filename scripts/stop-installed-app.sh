#!/bin/zsh
# make install stops the installed app itself, after the build and right before the copy.
# A quit before make install leaves the build's minutes open, and any `open -g` in that gap
# (another agent's check, a link click) starts the old app again, so the install refused.
app=/Applications/MacPowerToys.app
# With any arguments: after a permission change the app runs as `MacPowerToys --sam-permission-resume …`.
exe="^$app/Contents/MacOS/MacPowerToys( .*)?\$"
pgrep -f "$exe" >/dev/null || exit 0
zsh "${0:A:h}/live-transfers.sh" || exit 1
osascript -e "tell application \"$app\" to quit" >/dev/null
# The quit runs its drains with terminateLater (Cloud Sync up to 30 s), so wait a little longer.
for i in {1..180}; do
  pgrep -f "$exe" >/dev/null || exit 0
  sleep 0.25
done
echo "Refusing to replace the running installed MacPowerToys app: it did not quit within 45 s. Check for its Retry and Keep Open alert, quit it, then run make install again."
exit 1
