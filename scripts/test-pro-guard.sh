#!/bin/zsh
# Self-test for make pro-guard: without PRO_ROOT and PRO=0 it fails, with a PRO_ROOT that has no sources too, and the
# message names the fix. PRO=0 and a real PRO_ROOT pass.
root="${0:A:h:h}"
# The outer make passes its command-line values down through MAKEFLAGS; the test must not inherit them.
unset MAKEFLAGS MFLAGS MAKELEVEL PRO PRO_ROOT
real=$(mktemp -d "${TMPDIR:-/tmp}/pro-guard.XXXXXX") && mkdir -p "$real/Sources/MacPowerToysPro" || exit 1
trap 'rmdir "$real/Sources/MacPowerToysPro" "$real/Sources" "$real"' EXIT
guard() { make -s -C "$root" pro-guard "$@" 2>&1 }
fail() { echo "FAIL: $1"; exit 1 }

out=$(guard PRO_ROOT=) && fail "install without PRO_ROOT and without PRO=0 passed"
[[ $out == *"PRO_ROOT"* ]] || fail "the message does not name PRO_ROOT: $out"
out=$(guard PRO_ROOT=/nonexistent) && fail "a PRO_ROOT without sources passed"
[[ $out == *"/nonexistent/Sources/MacPowerToysPro is missing"* ]] || fail "the message does not name the missing folder: $out"
guard PRO_ROOT= PRO=1 >/dev/null && fail "PRO=1 without PRO_ROOT passed"
guard PRO_ROOT= PRO=0 >/dev/null || fail "PRO=0 was refused"
guard PRO_ROOT=/nonexistent PRO=0 >/dev/null || fail "PRO=0 was refused with a wrong PRO_ROOT"
guard PRO_ROOT="$real" >/dev/null || fail "a checkout with Pro sources was refused"
echo "pro-guard self-test passed"
