#!/bin/zsh
# Packs build/Parallax.app into a drag-to-install disk image with the Design/DMG background.
#   scripts/make_dmg.sh [output]   default output: build/Parallax.dmg
# Run ./build.sh first. Installs dmgbuild (pinned, hash-checked) into build/dmgbuild-venv on first use.
set -euo pipefail
cd "$(dirname "$0")/.."

APP=build/Parallax.app
OUT=${1:-build/Parallax.dmg}
VENV=build/dmgbuild-venv
[[ -d $APP ]] || { echo "No $APP. Run ./build.sh first." >&2; exit 1; }

if [[ ! -x $VENV/bin/dmgbuild || scripts/dmg-requirements.txt -nt $VENV/bin/dmgbuild ]]; then
  rm -rf $VENV
  python3 -m venv $VENV
  $VENV/bin/pip install --quiet --disable-pip-version-check --only-binary :all: --require-hashes -r scripts/dmg-requirements.txt
fi

VERSION=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' $APP/Contents/Info.plist)
mkdir -p ${OUT:h}
rm -f $OUT
$VENV/bin/dmgbuild -s scripts/dmg_settings.py -D app=$APP "Parallax $VERSION" $OUT
hdiutil verify -quiet $OUT
echo "Built $OUT — Parallax $VERSION, $(du -h $OUT | cut -f1 | tr -d ' ')"
