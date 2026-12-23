#!/bin/bash
# Makes a sandboxed, universal build and an Xcode archive of it for TestFlight.
#   scripts/testflight.sh            build and archive only; nothing leaves this Mac
#   scripts/testflight.sh --upload   also sign it for the App Store and upload it to App Store Connect
# Uploading needs Xcode signed in to a paid developer team, and an app record for the bundle identifier.
# TEAM_ID chooses the team. Without it, the paid team Xcode is signed in to is used.
set -euo pipefail
cd "$(dirname "$0")/.."
out=.build/testflight
archive="$out/Storyline.xcarchive"
rm -rf "$out"
mkdir -p "$archive/Products/Applications" "$archive/dSYMs"

OUT_DIR="$out/build" scripts/build-app.sh --universal
app="$archive/Products/Applications/Storyline.app"
mv "$out/build/Storyline.app" "$app"
plist="$app/Contents/Info.plist"
version=$(plutil -extract CFBundleShortVersionString raw "$plist")
id=$(plutil -extract CFBundleIdentifier raw "$plist")
# Every upload needs a higher build number than the last, so it is the time of the build.
build=$(date -u +%Y%m%d.%H%M)
plutil -replace CFBundleVersion -string "$build" "$plist"

# What Xcode would record about the tools used. App Store Connect refuses builds without it.
sdk=$(xcrun --sdk macosx --show-sdk-version)
sdkbuild=$(xcrun --sdk macosx --show-sdk-build-version)
xcode=$(plutil -extract DTXcode raw "$(xcode-select -p)/../Info.plist")
xcodebuild=$(plutil -extract ProductBuildVersion raw "$(xcode-select -p)/../version.plist")
plutil -replace BuildMachineOSBuild -string "$(sw_vers -buildVersion)" "$plist"
plutil -replace CFBundleSupportedPlatforms -json '["MacOSX"]' "$plist"
plutil -replace DTCompiler -string com.apple.compilers.llvm.clang.1_0 "$plist"
plutil -replace DTPlatformName -string macosx "$plist"
plutil -replace DTPlatformVersion -string "$sdk" "$plist"
plutil -replace DTPlatformBuild -string "$sdkbuild" "$plist"
plutil -replace DTSDKName -string "macosx$sdk" "$plist"
plutil -replace DTSDKBuild -string "$sdkbuild" "$plist"
plutil -replace DTXcode -string "$xcode" "$plist"
plutil -replace DTXcodeBuild -string "$xcodebuild" "$plist"

dsymutil "$app/Contents/MacOS/ColdOpen" -o "$archive/dSYMs/Storyline.app.dSYM" 2>/dev/null || true
team=${TEAM_ID:-$(defaults export com.apple.dt.Xcode - | python3 -c '
import plistlib, sys
teams = plistlib.loads(sys.stdin.buffer.read()).get("IDEProvisioningTeamByIdentifier", {})
print(next((t["teamID"] for list in teams.values() for t in list if not t.get("isFreeProvisioningTeam")), ""))')}
identity=${SIGN_IDENTITY:-Apple Development}
codesign --force --sign "$identity" --options runtime --entitlements Resources/ColdOpen.entitlements "$app"

cat > "$archive/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
	<key>ApplicationProperties</key><dict>
		<key>ApplicationPath</key><string>Applications/Storyline.app</string>
		<key>Architectures</key><array><string>arm64</string><string>x86_64</string></array>
		<key>CFBundleIdentifier</key><string>$id</string>
		<key>CFBundleShortVersionString</key><string>$version</string>
		<key>CFBundleVersion</key><string>$build</string>
		<key>SigningIdentity</key><string>$identity</string>
		<key>Team</key><string>$team</string>
	</dict>
	<key>ArchiveVersion</key><integer>2</integer>
	<key>CreationDate</key><date>$(date -u +%Y-%m-%dT%H:%M:%SZ)</date>
	<key>Name</key><string>Storyline</string>
	<key>SchemeName</key><string>ColdOpen</string>
</dict></plist>
PLIST
echo "Archived version $version, build $build"
[[ "${1:-}" == "--upload" ]] || exit 0

[[ -n "$team" ]] || { echo "No paid developer team found. Sign in to Xcode, or set TEAM_ID."; exit 1; }
cat > "$out/export.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
	<key>method</key><string>app-store-connect</string>
	<key>destination</key><string>upload</string>
	<key>signingStyle</key><string>automatic</string>
	<key>teamID</key><string>$team</string>
	<key>manageAppVersionAndBuildNumber</key><false/>
</dict></plist>
PLIST
xcodebuild -exportArchive -archivePath "$archive" -exportOptionsPlist "$out/export.plist" -exportPath "$out/export" -allowProvisioningUpdates
