#!/bin/bash
# bundle-app-icons.sh <app bundle> <version> <build>
# Adds what switching the app icon needs to a built app bundle: the Dock tile plug-in
# with the alternate icon bundles in its resources, and an icon bundle for the default
# icon that shares the app's own catalog. The caller signs the plug-in and the app.
set -euo pipefail
cd "$(dirname "$0")/../.."
APP="$1"
VERSION="$2"
BUILD_NUMBER="$3"
PLUGIN="$APP/Contents/PlugIns/CrackDockTilePlugIn.plugin"
SDK="${CRACK_MACOS_SDK:-$(xcrun --sdk macosx --show-sdk-path)}"
DEPLOYMENT="$(plutil -extract LSMinimumSystemVersion raw resources/Info.plist)"

rm -rf "$PLUGIN" "$APP/Contents/Resources/AppIcons"
mkdir -p "$PLUGIN/Contents/MacOS" "$PLUGIN/Contents/Resources/AppIcons"
xcrun clang -bundle -fobjc-arc -Os -isysroot "$SDK" "-mmacosx-version-min=$DEPLOYMENT" \
  "-ffile-prefix-map=$PWD/=" -framework AppKit \
  -o "$PLUGIN/Contents/MacOS/CrackDockTilePlugIn" Sources/CrackDockTilePlugIn/CrackDockTilePlugIn.m
sed -e "s/__VERSION__/$VERSION/" -e "s/__BUILD__/$BUILD_NUMBER/" \
  resources/DockTilePlugIn-Info.plist > "$PLUGIN/Contents/Info.plist"
for icon in resources/AppIcons/*.xpc; do
  if [ -d "$icon" ]; then cp -R "$icon" "$PLUGIN/Contents/Resources/AppIcons/"; fi
done

# The default icon's bundle only names the app's catalog, so the settings pane can show
# the default icon in the current icon style even while another icon is applied.
ORIGINAL="$APP/Contents/Resources/AppIcons/Original.xpc"
mkdir -p "$ORIGINAL/Contents/Resources"
ln -s ../../../../Assets.car "$ORIGINAL/Contents/Resources/Assets.car"
ln -s ../../../../AppIcon.icns "$ORIGINAL/Contents/Resources/AppIcon.icns"
cat > "$ORIGINAL/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleIdentifier</key>
	<string>com.mayjunejuly.crack.icon.Original</string>
	<key>CFBundleInfoDictionaryVersion</key>
	<string>6.0</string>
	<key>CFBundleName</key>
	<string>Original</string>
	<key>CFBundlePackageType</key>
	<string>BNDL</string>
	<key>CFBundleIconFile</key>
	<string>AppIcon</string>
	<key>CFBundleIconName</key>
	<string>AppIcon</string>
</dict>
</plist>
PLIST
