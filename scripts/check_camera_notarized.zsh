#!/bin/zsh
# macOS activates a system extension, such as MacPowerToys Camera, only after Apple notarized it. Without that it reports
# "code signature invalid" and keeps the old camera, or none. So an app that holds such an extension is never installed.
# Usage: zsh scripts/check_camera_notarized.zsh <app>
set -e
for extension in "$1"/Contents/Library/SystemExtensions/*.systemextension(N); do
  codesign --verify --strict -R=notarized --check-notarization "$extension" 2>/dev/null || {
    echo "Refusing to install: Apple has not notarized ${extension:t}, so macOS would block the camera. Run make install with NOTARIZE=1 and an internet connection."
    exit 1
  }
done
