#!/usr/bin/env bash
# run-tests.sh
# One click: run the example's tests.
#
#   1. unit tests: the client against a stub server, offline (mvn test; skipped if Maven is missing)
#   2. the comparison: Embeddings101.java against every server ./install-servers.sh started.
#      A server that isn't running prints "not running".
#
# Usage:   ./run-tests.sh            both
#          ./run-tests.sh unit       only the offline unit tests
#          ./run-tests.sh compare    only the comparison

set -euo pipefail
cd "$(dirname "$0")"
WHAT="${1:-all}"
case "$WHAT" in all|unit|compare) ;; *) echo "Usage: $0 [all|unit|compare]" >&2; exit 1 ;; esac

step() { printf '\n\033[1m== %s\033[0m\n' "$*"; }

if [ "$WHAT" != compare ]; then
  step "Unit tests (offline, no server needed)"
  if command -v mvn >/dev/null 2>&1; then
    mvn -q test
    echo "ok: unit tests passed"
  else
    echo "skipped: Maven is not installed (sudo apt-get install -y maven)"
  fi
fi

if [ "$WHAT" != unit ]; then
  step "Comparison: one request, several engines"
  up=0
  for port in 11434 8091 8081 8090 8080; do
    curl -s -m 2 -o /dev/null "http://127.0.0.1:$port/v1/models" && up=$((up + 1))
  done
  [ "$up" -gt 0 ] || echo "No server is answering. Start them first: ./install-servers.sh"
  java src/main/java/Embeddings101.java
fi
