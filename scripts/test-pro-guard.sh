#!/bin/zsh
# Self-test for make pro-guard: no Pro sources and no PRO=0 fails; PRO=0 or real Pro sources pass.
root="${0:A:h:h}"
# The outer make passes its command-line PRO=0 down through MAKEFLAGS; the test must not inherit it.
unset MAKEFLAGS MFLAGS MAKELEVEL PRO PRO_SOURCES
make -s -C "$root" pro-guard PRO_SOURCES=/nonexistent/MacPowerToysPro >/dev/null 2>&1 && { echo "FAIL: install without Pro and without PRO=0 passed"; exit 1 }
make -s -C "$root" pro-guard PRO_SOURCES=/nonexistent/MacPowerToysPro PRO=0 >/dev/null 2>&1 || { echo "FAIL: PRO=0 was refused"; exit 1 }
make -s -C "$root" pro-guard PRO_SOURCES="$root/scripts" >/dev/null 2>&1 || { echo "FAIL: a checkout with Pro sources was refused"; exit 1 }
echo "pro-guard self-test passed"
