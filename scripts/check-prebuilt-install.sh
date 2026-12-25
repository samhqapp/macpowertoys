#!/bin/sh
set -eu

normal=$(make -n install ALLOW_INSTALL=1)
prebuilt=$(make -n install ALLOW_INSTALL=1 PREBUILT_APP=/tmp/MacPowerToys.app)

printf '%s\n' "$normal" | grep -q xcodebuild
! printf '%s\n' "$prebuilt" | grep -q xcodebuild
printf '%s\n' "$prebuilt" | grep -q 'MPTSourceCommit'
printf '%s\n' "$prebuilt" | grep -q 'codesign --verify --deep --strict'
printf '%s\n' "$prebuilt" | grep -q 'TeamIdentifier='
printf '%s\n' "$prebuilt" | grep -q 'pgrep -f'
