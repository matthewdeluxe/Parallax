#!/bin/zsh
# Runs the end-to-end self-tests against a debug build. Each opens the app, drives it, prints PASS/FAIL and quits.
# Server round trips run when PARALLAX_REMOTE_SELFTEST is set (see README).
#   PARALLAX_BIN=path/to/Parallax   test that executable (e.g. a release build) instead of building one
#   SELFTESTS="ZIP POLISH"          run only these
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
for t in ${=SELFTESTS:-ZIP WORKSPACE TERMINAL TOOLS POLISH DRAGSELECT}; do
  out=$(env PARALLAX_${t}_SELFTEST=1 "$BIN" 2>/dev/null)
  if print -r -- "$out" | grep -q "^ALL PASS"; then echo "✓ $t"; else echo "✗ $t"; print -r -- "$out" | grep FAIL; failed=1; fi
done
if [[ -n ${PARALLAX_REMOTE_SELFTEST:-} ]]; then
  out=$("$BIN" 2>/dev/null); print -r -- "$out" | grep -q "^ALL PASS" && echo "✓ REMOTE" || { echo "✗ REMOTE"; print -r -- "$out" | grep FAIL; failed=1; }
fi
exit $failed
