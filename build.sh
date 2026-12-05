#!/bin/zsh
# Builds Parallax.app into ./build
set -euo pipefail
cd "$(dirname "$0")"

# Command Line Tools ship the macOS 27 SDK without the SwiftUI macro plugin; the 26 SDK works.
# With full Xcode installed you can drop SDKROOT.
if [[ -d /Library/Developer/CommandLineTools/SDKs/MacOSX26.sdk ]] && ! xcodebuild -version >/dev/null 2>&1; then
  export SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.sdk
fi

swift build -c release

APP=build/Parallax.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/Parallax "$APP/Contents/MacOS/Parallax"

# Icon
# Uses Design/AppIcon.png (1024×1024) when present, otherwise draws the placeholder icon.
if [[ ! -f build/AppIcon.icns || ( -f Design/AppIcon.png && Design/AppIcon.png -nt build/AppIcon.icns ) ]]; then
  ICONSET=build/AppIcon.iconset
  rm -rf "$ICONSET"; mkdir -p "$ICONSET"
  if [[ -f Design/AppIcon.png ]]; then
    cp Design/AppIcon.png build/icon_1024.png
  else
    swift scripts/make_icon.swift build/icon_1024.png
  fi
  for s in 16 32 128 256 512; do
    sips -z $s $s build/icon_1024.png --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
    sips -z $((s*2)) $((s*2)) build/icon_1024.png --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
  done
  iconutil -c icns "$ICONSET" -o build/AppIcon.icns
fi
cp build/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Parallax</string>
  <key>CFBundleDisplayName</key><string>Parallax</string>
  <key>CFBundleIdentifier</key><string>app.parallax.filemanager</string>
  <key>CFBundleExecutable</key><string>Parallax</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.3.0</string>
  <key>CFBundleVersion</key><string>3</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSDesktopFolderUsageDescription</key><string>Parallax shows the files in your Desktop folder.</string>
  <key>NSDocumentsFolderUsageDescription</key><string>Parallax shows the files in your Documents folder.</string>
  <key>NSDownloadsFolderUsageDescription</key><string>Parallax shows the files in your Downloads folder.</string>
  <key>NSRemovableVolumesUsageDescription</key><string>Parallax shows the files on removable drives.</string>
  <key>NSNetworkVolumesUsageDescription</key><string>Parallax shows the files on network drives.</string>
</dict>
</plist>
PLIST

codesign --force --deep --sign - "$APP" >/dev/null 2>&1 || true
echo "Built $(pwd)/$APP"
