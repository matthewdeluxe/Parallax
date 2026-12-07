# Shared build settings, sourced by build.sh and the scripts in this folder.
# Command Line Tools ship the macOS 27 SDK without the SwiftUI macro plugin; the 26 SDK works.
# With full Xcode installed none of this applies.
SWIFT_EXTRA=()
if [[ -d /Library/Developer/CommandLineTools/SDKs/MacOSX26.sdk ]] && ! xcodebuild -version >/dev/null 2>&1; then
  export SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.sdk
  # …and with that SDK, Swift Testing's macros have to be pointed at explicitly.
  TESTING_PLUGIN=/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing/libTestingMacros.dylib
  [[ -f $TESTING_PLUGIN ]] && TEST_EXTRA=(-Xswiftc -load-plugin-library -Xswiftc $TESTING_PLUGIN)
fi
(( ${+TEST_EXTRA} )) || TEST_EXTRA=()
# SwiftPM otherwise asks the keychain for GitHub credentials when fetching Sparkle, which pops up a dialog.
SWIFT_EXTRA+=(--disable-keychain)
