#!/bin/zsh
# Self-test for check_camera_notarized.zsh: an app without a system extension passes, one with an extension that Apple never saw fails.
root="${0:A:h:h}"
app=$(mktemp -d)
trap 'rm -rf "$app"' EXIT
mkdir -p "$app/Contents"
zsh "$root/scripts/check_camera_notarized.zsh" "$app" >/dev/null || { echo "FAIL: an app without a camera was refused"; exit 1 }
extension="$app/Contents/Library/SystemExtensions/test.systemextension"
mkdir -p "$extension/Contents/MacOS"
cp /usr/bin/true "$extension/Contents/MacOS/test"
plutil -create xml1 "$extension/Contents/Info.plist"
plutil -insert CFBundleIdentifier -string com.example.test "$extension/Contents/Info.plist"
plutil -insert CFBundleExecutable -string test "$extension/Contents/Info.plist"
codesign --force --sign - "$extension" 2>/dev/null
codesign --verify --strict "$extension" || { echo "FAIL: the test extension has no valid signature"; exit 1 }
zsh "$root/scripts/check_camera_notarized.zsh" "$app" >/dev/null && { echo "FAIL: a camera without notarization passed"; exit 1 }
echo "camera notarization self-test passed"
