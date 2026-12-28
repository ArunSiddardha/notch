#!/bin/bash
# Build the optional "Faster clicks" helper into build/helper/NotchClick.app. Notch's build copies it into the app if it is there.
# Needs Xcode's Metal toolchain once: xcodebuild -downloadComponent MetalToolchain
set -e
P=$(cd "$(dirname "$0")/.." && pwd)
D=$P/build/helper
mkdir -p "$D"
cd "$P/NotchClick"
xcodebuild -scheme NotchClick -destination 'platform=macOS,arch=arm64' -configuration Release -derivedDataPath "$D/dd" -skipMacroValidation build 2>&1 | grep -E "error:|BUILD (SUCCEEDED|FAILED)"
R=$D/dd/Build/Products/Release
A=$D/NotchClick.app
if [ -d "$A" ]; then mkdir -p "$D/old" && mv "$A" "$D/old/NotchClick-$(date +%s).app"; fi
mkdir -p "$A/Contents/MacOS" "$A/Contents/Resources"
cp "$R/NotchClick" "$A/Contents/MacOS/NotchClick"
strip -x "$A/Contents/MacOS/NotchClick" 2>/dev/null || true
# macOS 14 and 15 don't have this Swift library; newer ones use their own copy.
mkdir -p "$A/Contents/Frameworks"
cp "$(xcode-select -p)/Toolchains/XcodeDefault.xctoolchain/usr/lib/swift-6.2/macosx/libswiftCompatibilitySpan.dylib" "$A/Contents/Frameworks/"
install_name_tool -add_rpath @executable_path/../Frameworks "$A/Contents/MacOS/NotchClick" 2>/dev/null
for b in "$R"/*.bundle; do ditto "$b" "$A/Contents/Resources/$(basename "$b")"; done
cat > "$A/Contents/Info.plist" <<'PL'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>com.feynixai.notch.click</string>
<key>CFBundleName</key><string>NotchClick</string>
<key>CFBundleExecutable</key><string>NotchClick</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>LSBackgroundOnly</key><true/>
</dict></plist>
PL
codesign --force --deep -s - "$A" 2>/dev/null
du -sh "$A"
