#!/bin/zsh
# Runs the unit tests (Swift Testing). Extra arguments go to `swift test`, e.g. --filter GitTests.
set -euo pipefail
cd "$(dirname "$0")/.."
TEST_EXTRA=()
source scripts/env.sh
swift test "${SWIFT_EXTRA[@]}" "${TEST_EXTRA[@]}" "$@"
