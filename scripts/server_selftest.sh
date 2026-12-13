#!/bin/zsh
# Runs the server round-trip self-test (PARALLAX_REMOTE_SELFTEST) against local SFTP, WebDAV and S3 servers,
# so the remote code is covered without accounts. Servers come from scripts/fake_servers.py, installed
# (pinned, hash-checked) into build/fakes-venv on first use. Needs Python 3.10 or later.
#   PARALLAX_BIN=path/to/Parallax   test that executable instead of building one
#   SERVERS="sftp webdav"           run only these
set -uo pipefail
cd "$(dirname "$0")/.."
if [[ -n ${PARALLAX_BIN:-} ]]; then
  BIN=$PARALLAX_BIN
else
  source scripts/env.sh
  swift build "${SWIFT_EXTRA[@]}" || exit 1
  BIN=$(swift build "${SWIFT_EXTRA[@]}" --show-bin-path)/Parallax
fi

PY=
for p in python3.14 python3.13 python3.12 python3.11 python3.10 python3; do
  if command -v $p >/dev/null && $p -c 'import sys; sys.exit(sys.version_info < (3, 10))' 2>/dev/null; then PY=$p; break; fi
done
[[ -n $PY ]] || { echo "Server self-tests need Python 3.10 or later (brew install python)." >&2; exit 1; }

VENV=build/fakes-venv
if [[ ! -x $VENV/bin/python || scripts/fakes-requirements.txt -nt $VENV/bin/python ]]; then
  rm -rf $VENV
  $PY -m venv $VENV || exit 1
  $VENV/bin/pip install --quiet --disable-pip-version-check --only-binary :all: --require-hashes \
    -r scripts/fakes-requirements.txt || exit 1
fi

WORK=$(mktemp -d -t px-servers)
pids=()
trap 'kill ${pids[@]} 2>/dev/null; rm -rf $WORK' EXIT

typeset -A port=(sftp 2222 webdav 8081 s3 9000)
typeset -A spec=(
  sftp   "sftp|127.0.0.1|${port[sftp]}|px|secret|/|0"
  webdav "webdav|127.0.0.1|${port[webdav]}|px|secret|/|0"
  s3     "s3|127.0.0.1|${port[s3]}|px|secret|/px-selftest|0"
)

failed=0
for kind in ${=SERVERS:-sftp webdav s3}; do
  log=$WORK/$kind.log
  PYTHONUNBUFFERED=1 $VENV/bin/python -W ignore scripts/fake_servers.py $kind ${port[$kind]} $WORK/$kind >$log 2>&1 &
  pids+=($!)
  # The first start compiles the servers' Python; moto in particular can take a while.
  for _ in {1..240}; do grep -q '^READY' $log && break; sleep 0.5; done
  if ! grep -q '^READY' $log; then echo "✗ ${(U)kind} (server didn’t start)"; cat $log; failed=1; continue; fi
  # A crash prints a symbolicated backtrace to the app log.
  out=$(env SWIFT_BACKTRACE=enable=yes,interactive=no,color=no PARALLAX_REMOTE_SELFTEST=${spec[$kind]} "$BIN" 2>$WORK/$kind.app.log)
  code=$?
  if print -r -- "$out" | grep -q "^ALL PASS"; then
    echo "✓ ${(U)kind}"
  else
    echo "✗ ${(U)kind} (exit $code)"; print -r -- "$out" | tail -40
    echo "--- app stderr"; head -150 $WORK/$kind.app.log
    echo "--- server log"; tail -20 $log
    failed=1
  fi
  [[ -n ${VERBOSE:-} ]] && print -r -- "$out"
  kill ${pids[-1]} 2>/dev/null
done
exit $failed
