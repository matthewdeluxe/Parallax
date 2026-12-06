#!/bin/zsh
setopt extendedglob
# Regenerates Acknowledgements.md (bundled into the app) from the licenses of everything Parallax ships with.
set -euo pipefail
cd "$(dirname "$0")/.."
OUT=Acknowledgements.md
{
  echo "# Acknowledgements"
  echo
  echo "Parallax is MIT-licensed (see LICENSE). It includes the following open-source software."
  echo
  apache=()
  for d in Vendor/Citadel .build/checkouts/*(/); do
    name=${d:t}
    [[ $name == Citadel && $d == .build/* ]] && continue   # the vendored copy is the one shipped
    [[ $name == swift-argument-parser ]] && continue        # build tool only
    lic=( $d/(LICENSE|COPYING)*(N.) ); lic=${lic[1]:-}
    [[ -z $lic ]] && continue
    if grep -q "Apache License" $lic && grep -q "Version 2.0" $lic; then apache+=($name); continue; fi
    echo "## $name"; echo; echo '```'; cat $lic; echo '```'; echo
  done
  echo "## Apache License 2.0"
  echo
  echo "Used by: ${(j:, :)apache}."
  echo
  echo '```'
  cat .build/checkouts/swift-nio/LICENSE.txt
  echo '```'
} > $OUT
echo "Wrote $OUT ($(wc -l < $OUT) lines)"
