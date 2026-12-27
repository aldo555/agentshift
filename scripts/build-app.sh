#!/bin/bash
# Builds dist/AgentShift.app.
#   scripts/build-app.sh             release build for this Mac
#   UNIVERSAL=1 scripts/build-app.sh Apple silicon and Intel
#   CONFIG=debug scripts/build-app.sh  with the pictures and click test, see CONTRIBUTING.md
#   SIGN_IDENTITY="Developer ID Application: …" scripts/build-app.sh   signed for giving to other people
#   FEED_URL=… scripts/build-app.sh   gets its updates from there. Without it, the app never looks for any
# scripts/release.sh does all of that for a release.
set -euo pipefail
cd "$(dirname "$0")/.."
config="${CONFIG:-release}"
version=$(sed -n 's/.*version = "\(.*\)".*/\1/p' Sources/AgentShiftCore/Support.swift | head -1)
arch=(); [[ "${UNIVERSAL:-0}" == 1 ]] && arch=(--arch arm64 --arch x86_64)

swift build -c "$config" ${arch[@]+"${arch[@]}"}
bin=$(swift build -c "$config" ${arch[@]+"${arch[@]}"} --show-bin-path)

app=dist/AgentShift.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Helpers" "$app/Contents/Resources" .build/icon
cp "$bin/AgentShiftApp" "$app/Contents/MacOS/AgentShift"
cp "$bin/agentshift" "$app/Contents/Helpers/agentshift"
# Sparkle installs updates. Its XPC services are only for sandboxed apps, and headers only for compiling.
sparkle="$app/Contents/Frameworks/Sparkle.framework"
mkdir -p "$app/Contents/Frameworks"
ditto .build/artifacts/sparkle/Sparkle/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework "$sparkle"
for part in XPCServices Headers PrivateHeaders Modules; do rm -rf "${sparkle:?}/$part" "${sparkle:?}/Versions/B/$part"; done
cp .build/artifacts/sparkle/Sparkle/LICENSE "$app/Contents/Resources/Sparkle License.txt"
cp LICENSE "$app/Contents/Resources/License.txt"
# Look for Sparkle inside the app, and forget the folder this was built in.
otool -l "$app/Contents/MacOS/AgentShift" | sed -n 's/^ *path \(.*\) (offset.*/\1/p' | sort -u | while read -r path; do
  install_name_tool -delete_rpath "$path" "$app/Contents/MacOS/AgentShift" 2>/dev/null
done
install_name_tool -add_rpath @executable_path/../Frameworks "$app/Contents/MacOS/AgentShift" 2>/dev/null
[[ "$config" == release ]] && strip -S "$app/Contents/MacOS/AgentShift" "$app/Contents/Helpers/agentshift" 2>/dev/null
# Swift packages are stamped with the oldest macOS they run on, and macOS then draws them the old
# way. Stamping the real SDK gives the app the current look.
minos=26.0
sdk=$(xcrun --sdk macosx --show-sdk-version)
for file in "$app/Contents/MacOS/AgentShift" "$app/Contents/Helpers/agentshift"; do
  xcrun vtool -set-build-version macos "$minos" "$sdk" -replace -output "$file" "$file" 2>/dev/null
done
xcrun actool Resources/AppIcon.icon --compile "$app/Contents/Resources" --platform macosx --minimum-deployment-target "$minos" \
  --app-icon AppIcon --output-partial-info-plist .build/icon/icon.plist >/dev/null
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>AgentShift</string>
  <key>CFBundleDisplayName</key><string>AgentShift</string>
  <key>CFBundleIdentifier</key><string>io.github.aldo555.agentshift</string>
  <key>CFBundleExecutable</key><string>AgentShift</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleIconName</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$version</string>
  <key>CFBundleVersion</key><string>$version</string>
  <key>LSMinimumSystemVersion</key><string>$minos</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSSupportsAutomaticTermination</key><false/>
  <key>NSSupportsSuddenTermination</key><false/>
  <key>NSHumanReadableCopyright</key><string>© 2026 aldo555. MIT license.</string>
</dict></plist>
PLIST
if [[ -n "${FEED_URL:-}" ]]; then
  plist() { /usr/libexec/PlistBuddy -c "Add :$1 $2 $3" "$app/Contents/Info.plist"; }
  plist SUFeedURL string "$FEED_URL"
  plist SUPublicEDKey string "9Vn5k8ugauOvoBwhOAhyH8T9mF1bdcI9FZURerhF5Fg="
  plist SUEnableAutomaticChecks bool true
  plist SUAutomaticallyUpdate bool true
  plist SUScheduledCheckInterval integer 86400
fi
identity="${SIGN_IDENTITY:--}"
options=(--force --sign "$identity"); [[ "$identity" != "-" ]] && options+=(--options runtime --timestamp)
# Inside out, because each signature covers what's inside.
for part in "$sparkle/Versions/B/Autoupdate" "$sparkle/Versions/B/Updater.app" "$sparkle" "$app/Contents/Helpers/agentshift" "$app"; do
  codesign "${options[@]}" "$part" 2>&1 | grep -v "replacing existing signature" || true
done
codesign --verify --strict --deep "$app"
echo "Built $app ($version)"
