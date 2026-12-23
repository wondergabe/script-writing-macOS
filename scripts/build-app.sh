#!/bin/bash
# Builds "dist/Storyline.app". Pass --universal to include Intel Macs.
set -euo pipefail
cd "$(dirname "$0")/.."
flags=(-c release --product ColdOpen)
[[ "${1:-}" == "--universal" ]] && flags+=(--arch arm64 --arch x86_64)
swift build "${flags[@]}"
bin=$(swift build "${flags[@]}" --show-bin-path)

app="${OUT_DIR:-dist}/Storyline.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin/ColdOpen" "$app/Contents/MacOS/ColdOpen"
# SwiftPM stamps the oldest supported macOS as the SDK, which makes macOS draw the app in its old style.
vtool -set-build-version macos 14.0 "$(xcrun --sdk macosx --show-sdk-version)" -replace \
  -output "$app/Contents/MacOS/ColdOpen" "$app/Contents/MacOS/ColdOpen" 2>/dev/null
cp Resources/Info.plist "$app/Contents/Info.plist"
cp Resources/Sample.fountain "$app/Contents/Resources/"
if [[ ! -f .build/AppIcon.icns || scripts/make-icon.swift -nt .build/AppIcon.icns ]]; then
  swift scripts/make-icon.swift .build/AppIcon.iconset
  iconutil -c icns .build/AppIcon.iconset -o .build/AppIcon.icns
fi
cp .build/AppIcon.icns "$app/Contents/Resources/"
# Ad-hoc signature: enough to run on this Mac. Sharing it needs a Developer ID and notarization.
codesign --force --sign "${SIGN_IDENTITY:--}" --options runtime "$app"
echo "Built $app"
