#!/bin/zsh
# Runs the end-to-end self-tests against a debug build. Each opens the app, drives it, prints PASS/FAIL and quits.
# Server round trips run when PARALLAX_REMOTE_SELFTEST is set (see README).
#   PARALLAX_BIN=path/to/Parallax   test that executable (e.g. a release build) instead of building one
#   SELFTESTS="ZIP POLISH"          run only these (CLOUD runs the Dropbox and OneDrive tests; needs python3)
set -uo pipefail
cd "$(dirname "$0")/.."
if [[ -n ${PARALLAX_BIN:-} ]]; then
  BIN=$PARALLAX_BIN
else
  source scripts/env.sh
  swift build "${SWIFT_EXTRA[@]}" || exit 1
  BIN=$(swift build "${SWIFT_EXTRA[@]}" --show-bin-path)/Parallax
fi
failed=0
for t in ${${=SELFTESTS:-ZIP WORKSPACE TERMINAL TOOLS POLISH}:#CLOUD}; do
  out=$(env PARALLAX_${t}_SELFTEST=1 "$BIN" 2>/dev/null)
  if print -r -- "$out" | grep -q "^ALL PASS"; then echo "✓ $t"; else echo "✗ $t"; print -r -- "$out" | grep FAIL; failed=1; fi
done
# Dropbox and OneDrive, including sign-in, against a local stand-in for their APIs.
if [[ ${SELFTESTS:-CLOUD} == *CLOUD* ]] && command -v python3 >/dev/null; then
  CLOUD_DIR=$(mktemp -d)
  python3 scripts/fake_cloud.py 8790 "$CLOUD_DIR" >/dev/null 2>&1 &
  CLOUD_PID=$!
  sleep 1
  for k in dropbox onedrive; do
    out=$(env PARALLAX_REMOTE_SELFTEST="$k|127.0.0.1|8790|-|signin|/|0" PARALLAX_OAUTH_AUTOFOLLOW=1 PARALLAX_CLOUD_SMALL_CHUNKS=1 \
      PARALLAX_DROPBOX_APP_KEY=test PARALLAX_ONEDRIVE_CLIENT_ID=test "$BIN" 2>/dev/null)
    if print -r -- "$out" | grep -q "^ALL PASS"; then echo "✓ ${(U)k}"; else echo "✗ ${(U)k}"; print -r -- "$out" | grep FAIL; failed=1; fi
  done
  kill $CLOUD_PID 2>/dev/null
  rm -rf "$CLOUD_DIR"
fi
if [[ -n ${PARALLAX_REMOTE_SELFTEST:-} ]]; then
  out=$("$BIN" 2>/dev/null); print -r -- "$out" | grep -q "^ALL PASS" && echo "✓ REMOTE" || { echo "✗ REMOTE"; print -r -- "$out" | grep FAIL; failed=1; }
fi
exit $failed
