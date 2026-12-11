#!/usr/bin/env bash
# run-tests.sh
# Run the example's tests (called by scripts/debian/test.sh):
#
#   1. unit tests: the client against a stub server, offline (mvn test; skipped if Maven is missing)
#   2. the comparison: Embeddings101.java against every server install-servers.sh started.
#      A server that isn't running prints "not running".

set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
cd "$ROOT"

step() { printf '\n\033[1m== %s\033[0m\n' "$*"; }

step "Unit tests (offline, no server needed)"
if command -v mvn >/dev/null 2>&1; then
  mvn -q test
  echo "ok: unit tests passed"
else
  echo "skipped: Maven is not installed (sudo apt-get install -y maven)"
fi

step "Comparison: one request, several engines"
java src/main/java/Embeddings101.java
