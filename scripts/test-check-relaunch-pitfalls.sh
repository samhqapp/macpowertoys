#!/bin/zsh
# Self-test for check-relaunch-pitfalls.sh: a direct permission ask outside PermissionCenter.swift fails, inside passes.
check="${0:A:h}/check-relaunch-pitfalls.sh"
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
mkdir -p "$dir/bad" "$dir/good"
print 'func ask() { _ = CGRequestScreenCaptureAccess(); open("x-apple.systempreferences:Privacy_ScreenCapture") }' > "$dir/bad/Feature.swift"
print 'func ask() { _ = CGRequestScreenCaptureAccess() }' > "$dir/good/PermissionCenter.swift"
zsh "$check" "$dir/bad/Feature.swift" >/dev/null && { echo "FAIL: direct ask outside PermissionCenter.swift passed"; exit 1 }
zsh "$check" "$dir/good/PermissionCenter.swift" >/dev/null || { echo "FAIL: ask inside PermissionCenter.swift failed"; exit 1 }
print 'let on = SMAppService.mainApp.status == .enabled' > "$dir/bad/LoginRow.swift"
print 'static func read() async -> SMAppService.Status { SMAppService.mainApp.status }' > "$dir/good/LoginItemStatus.swift"
zsh "$check" "$dir/bad/LoginRow.swift" >/dev/null && { echo "FAIL: login status read outside LoginItemStatus.swift passed"; exit 1 }
zsh "$check" "$dir/good/LoginItemStatus.swift" >/dev/null || { echo "FAIL: login status read inside LoginItemStatus.swift failed"; exit 1 }
print 'func flip() { try? SMAppService.mainApp.register() }' > "$dir/bad/LoginToggle.swift"
zsh "$check" "$dir/bad/LoginToggle.swift" >/dev/null && { echo "FAIL: login register outside LoginItemStatus.swift passed"; exit 1 }
echo "check-relaunch-pitfalls self-test passed"
