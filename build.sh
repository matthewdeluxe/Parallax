#!/bin/zsh
# Builds Parallax.app (Apple silicon) into ./build
set -euo pipefail
cd "$(dirname "$0")"

VERSION=0.6.4
BUILD=10

SWIFT_EXTRA=()
source scripts/env.sh
ARCH_ARGS=(--arch arm64)

swift build -c release "${SWIFT_EXTRA[@]}" "${ARCH_ARGS[@]}"
BIN=$(swift build -c release "${SWIFT_EXTRA[@]}" "${ARCH_ARGS[@]}" --show-bin-path)

APP=build/Parallax.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"
cp "$BIN/Parallax" "$APP/Contents/MacOS/Parallax"
# Sparkle, for updates. The executable looks for it next to itself during development, in Frameworks in the app.
ditto "$BIN/Sparkle.framework" "$APP/Contents/Frameworks/Sparkle.framework"
install_name_tool -add_rpath @executable_path/../Frameworks "$APP/Contents/MacOS/Parallax" 2>/dev/null || true
cp LICENSE Acknowledgements.md "$APP/Contents/Resources/"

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

PUBKEY=$(cat scripts/sparkle_public_key 2>/dev/null || true)
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Parallax</string>
  <key>CFBundleDisplayName</key><string>Parallax</string>
  <key>CFBundleIdentifier</key><string>app.parallax.filemanager</string>
  <key>CFBundleExecutable</key><string>Parallax</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD</string>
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
  <key>NSHumanReadableCopyright</key><string>© 2026 Matthew Schmitz. MIT License.</string>
  <key>SUFeedURL</key><string>https://github.com/matthewdeluxe/Parallax/releases/latest/download/appcast.xml</string>
  <key>SUPublicEDKey</key><string>$PUBKEY</string>
  <key>SUEnableAutomaticChecks</key><true/>
</dict>
</plist>
PLIST

# Signing: the self-signed release certificate when scripts/release-setup.sh has made one, otherwise ad hoc.
# A stable certificate keeps folder access and Full Disk Access across updates; ad hoc signatures change every build.
KC="$HOME/Library/Application Support/Parallax Release/signing.keychain-db"
if [[ -f "$KC" && -z ${ADHOC:-} ]]; then
  security unlock-keychain -p "$(cat "${KC:h}/keychain-password")" "$KC"
  codesign --force --deep --sign "Parallax Self-Signed" --keychain "$KC" "$APP"
  SIGNED="Parallax Self-Signed"
else
  codesign --force --deep --sign - "$APP"
  SIGNED="ad hoc"
fi
codesign --verify --deep --strict "$APP"
echo "Built $(pwd)/$APP — $VERSION ($BUILD), $(lipo -archs "$APP/Contents/MacOS/Parallax"), signed $SIGNED"
