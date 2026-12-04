#!/bin/zsh
# Self-test for check-install-stops-app.sh: a recipe that copies without stopping fails; one that stops first passes.
check=${0:A:h}/check-install-stops-app.sh
fixture=$(mktemp)
trap 'rm -f "$fixture"' EXIT
print 'install: build\n\t@! pgrep -f MacPowerToys\n\tditto a b\n\nrelease:\n\tzsh scripts/stop-installed-app.sh' >"$fixture"
zsh "$check" "$fixture" >/dev/null && { echo "FAIL: an install that copies without stopping the app passed"; exit 1 }
print 'install: build\n\t@zsh scripts/stop-installed-app.sh\n\tditto a b' >"$fixture"
zsh "$check" "$fixture" >/dev/null || { echo "FAIL: an install that stops the app before the copy was refused"; exit 1 }
zsh "$check" >/dev/null || { zsh "$check"; exit 1 }
