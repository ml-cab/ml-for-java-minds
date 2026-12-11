#!/usr/bin/env bash
# stop-servers.sh
# Stop the servers install-servers.sh started. Ollama keeps running as its own service.

set -uo pipefail
cd "$(dirname "$0")"
for pidfile in logs/*.pid; do
  [ -e "$pidfile" ] || continue
  name="$(basename "$pidfile" .pid)"
  pid="$(cat "$pidfile")"
  if kill -- "-$pid" 2>/dev/null; then echo "$name: stopped"; else echo "$name: was not running"; fi
  rm -f "$pidfile"
done
