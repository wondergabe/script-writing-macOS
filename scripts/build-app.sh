#!/bin/bash
# Builds "dist/Cold Open.app". Pass --universal to include Intel Macs.
set -euo pipefail
cd "$(dirname "$0")/.."
flags=(-c release --product ColdOpen)
[[ "${1:-}" == "--universal" ]] && flags+=(--arch arm64 --arch x86_64)
swift build "${flags[@]}"
bin=$(swift build "${flags[@]}" --show-bin-path)

app="dist/Cold Open.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin/ColdOpen" "$app/Contents/MacOS/ColdOpen"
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
