#!/bin/zsh
# Compile the shipping callbacks with inert app endpoints. No app, live tap or event injection.
set -euo pipefail
cd "${0:A:h:h}/powertoys/Core"
out=${1:?Pass an absolute path for the check binary}
{
    sed -n '1,/^@Observable/{ /^@Observable/!p; };/^nonisolated final class ScrollEventTap/,/^}/p' InputDevicesManager.swift
    cat InputButtonRules.swift ScrollPoster.swift EventTapThread.swift
    print 'import Carbon.HIToolbox'
    sed -n '/^nonisolated struct GlobalShortcut:/,/^}/p' GlobalShortcutManager.swift
    print '@MainActor final class GlobalShortcutManager {'
    print 'var actions: [UInt32] = []'
    print 'func run(id: UInt32) { actions.append(id) }'
    print 'func reservedTapWasDisabled(timeout: Bool, trusted: Bool) {}'
    sed -n '/nonisolated static let keyLoop/p; /nonisolated struct ReservedShortcutSnapshot/,/nonisolated let reservedSnapshot/p; /nonisolated private static let handleReservedShortcutEvent/,$p' GlobalShortcutManager.swift
    if [[ $# == 2 ]]; then
        zsh "$2"
    else
        print 'nonisolated func checkOtherTaps(_ event: CGEvent) {}'
    fi
    cat ../../scripts/InputTapChecks.swift
} | swiftc -parse-as-library -o "$out" -
"$out"
