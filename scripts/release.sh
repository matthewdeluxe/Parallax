#!/bin/zsh
# Builds a release and everything GitHub needs to serve it as an update.
#   scripts/release.sh            build, zip, sign the update, write the appcast and make the DMG into build/release
#   scripts/release.sh --publish  …then create the GitHub release (tag vVERSION) and upload all three files
#
# Bump VERSION and BUILD in build.sh first. BUILD must go up every release: Sparkle compares it to decide
# whether an update is newer. Needs the keys made by scripts/release-setup.sh.
set -euo pipefail
cd "$(dirname "$0")/.."

REPO=matthewdeluxe/Parallax
SECRETS="$HOME/Library/Application Support/Parallax Release"
VERSION=$(sed -n 's/^VERSION=//p' build.sh)
BUILD=$(sed -n 's/^BUILD=//p' build.sh)
TAG=v$VERSION
OUT=build/release

[[ -f "$SECRETS/ed25519.key" ]] || { echo "No update signing key. Run scripts/release-setup.sh first." >&2; exit 1; }
if gh release view "$TAG" --repo $REPO >/dev/null 2>&1; then
  echo "$TAG is already released. Bump VERSION and BUILD in build.sh." >&2; exit 1
fi

# GitHub tags the release on main's tip, so build exactly that: a clean tree at the pushed origin/main.
[[ -z $(git status --porcelain) ]] || { echo "Commit or stash your changes first: a release is built from a clean tree." >&2; exit 1; }
git fetch -q origin main
[[ $(git rev-parse HEAD) == $(git rev-parse origin/main) ]] || {
  echo "Check out main as pushed to GitHub (HEAD is $(git rev-parse --short HEAD), origin/main is $(git rev-parse --short origin/main))." >&2; exit 1
}
# Installed copies only take an update whose BUILD is higher than theirs.
LIVE_BUILD=$(curl -fsSL "https://github.com/$REPO/releases/latest/download/appcast.xml" 2>/dev/null \
  | sed -n 's:.*<sparkle\:version>\([0-9][0-9]*\)</sparkle\:version>.*:\1:p' | head -1 || true)
if [[ -n $LIVE_BUILD ]] && (( BUILD <= LIVE_BUILD )); then
  echo "BUILD is $BUILD but the published release is already $LIVE_BUILD. Raise BUILD in build.sh." >&2; exit 1
fi

./build.sh
SIGNER=$(codesign -dvv build/Parallax.app 2>&1 | sed -n 's/^Authority=//p' | head -1)
[[ $SIGNER == "Parallax Self-Signed" ]] || { echo "Release builds must be signed with the Parallax certificate (got: ${SIGNER:-ad hoc})." >&2; exit 1; }
# The signing key must match the public key installed copies check updates with, or they reject this one.
KEY_PUB=$(swift scripts/sparkle_key.swift --public "$SECRETS/ed25519.key")
APP_PUB=$(/usr/libexec/PlistBuddy -c 'Print :SUPublicEDKey' build/Parallax.app/Contents/Info.plist)
[[ $KEY_PUB == "$(<scripts/sparkle_public_key)" && $KEY_PUB == "$APP_PUB" ]] || {
  echo "ed25519.key doesn't match scripts/sparkle_public_key or the app's SUPublicEDKey. Updates signed with it would be rejected." >&2; exit 1
}

rm -rf $OUT; mkdir -p $OUT
ditto -c -k --keepParent build/Parallax.app $OUT/Parallax.zip
scripts/make_dmg.sh $OUT/Parallax.dmg

SIGN_UPDATE=$(find .build/artifacts -path '*Sparkle/bin/sign_update' -type f | head -1)
[[ -x $SIGN_UPDATE ]] || { echo "Sparkle's sign_update wasn't found under .build/artifacts." >&2; exit 1; }
SIGNATURE=$("$SIGN_UPDATE" --ed-key-file "$SECRETS/ed25519.key" $OUT/Parallax.zip)
# Make sure the update verifies against the key the app ships with.
"$SIGN_UPDATE" --verify --ed-key-file "$SECRETS/ed25519.key" $OUT/Parallax.zip \
  "$(sed -n 's/.*edSignature="\([^"]*\)".*/\1/p' <<< $SIGNATURE)" >/dev/null

PAGE="https://github.com/$REPO/releases/tag/$TAG"
cat > $OUT/appcast.xml <<XML
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Parallax</title>
    <link>https://github.com/$REPO</link>
    <item>
      <title>Parallax $VERSION</title>
      <pubDate>$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S +0000')</pubDate>
      <sparkle:version>$BUILD</sparkle:version>
      <sparkle:shortVersionString>$VERSION</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>14.0</sparkle:minimumSystemVersion>
      <link>$PAGE</link>
      <!-- Builds before 8 (0.6.1 and earlier) trust update keys that no longer sign releases (the first was lost, the
           second replaced in December 2026), so they can't verify anything signed now. For them this is an
           informational update: Sparkle shows it with a link to the release page instead of downloading it.
           Keep this in every appcast. -->
      <sparkle:informationalUpdate><sparkle:belowVersion>8</sparkle:belowVersion></sparkle:informationalUpdate>
      <description><![CDATA[<p>Parallax $VERSION is ready. <a href="$PAGE">Read what’s new</a>.</p>]]></description>
      <enclosure url="https://github.com/$REPO/releases/download/$TAG/Parallax.zip" type="application/octet-stream" $SIGNATURE />
    </item>
  </channel>
</rss>
XML
xmllint --noout $OUT/appcast.xml

echo
echo "Ready: $OUT/Parallax.dmg, $OUT/Parallax.zip and $OUT/appcast.xml for $VERSION ($BUILD)."
PUBLISH=(gh release create "$TAG" $OUT/Parallax.dmg $OUT/Parallax.zip $OUT/appcast.xml --repo $REPO --title "Parallax $VERSION" --generate-notes)
if [[ ${1:-} == --publish ]]; then
  "${PUBLISH[@]}"
else
  echo "To publish (the appcast must be attached to every release, since apps look for it on the latest one):"
  echo "  ${(q)PUBLISH[@]}"
fi
