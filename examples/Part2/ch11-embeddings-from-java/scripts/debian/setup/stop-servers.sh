#!/usr/bin/env bash
# stop-servers.sh
# Stop the servers install-servers.sh started (called by scripts/debian/test.sh when it's done).
# Ollama keeps running if it is installed as a system service.

set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
cd "$ROOT"

step() { printf '\n\033[1m== %s\033[0m\n' "$*"; }

step "Stopping the servers"
for pidfile in build/logs/*.pid; do
  [ -e "$pidfile" ] || continue
  name="$(basename "$pidfile" .pid)"
  pid="$(cat "$pidfile")"
  if kill -- "-$pid" 2>/dev/null; then echo "$name: stopped"; else echo "$name: was not running"; fi
  rm -f "$pidfile"
done
