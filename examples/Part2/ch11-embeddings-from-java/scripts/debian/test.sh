#!/usr/bin/env bash
# test.sh
# The one command for this example, on Debian or Ubuntu. Run it from anywhere:
#
#   1. installs what isn't installed: Ollama, llama.cpp, Juno and the models   (setup/install-servers.sh)
#   2. starts the servers that aren't running, and waits until each answers    (setup/install-servers.sh)
#   3. runs the tests: the offline unit tests, then the comparison             (setup/run-tests.sh)
#   4. shuts the servers down again, even when a test fails                    (setup/stop-servers.sh)
#
# Usage:   scripts/debian/test.sh          all servers (about 5 GB of memory)
#          scripts/debian/test.sh nomic    Ollama, llama.cpp and Juno serving nomic-embed-text
#          scripts/debian/test.sh chat     Ollama with nomic, llama.cpp and Juno serving TinyLlama
# Already have llama-server or Juno? Point at them and those builds are skipped:
#   LLAMA_SERVER=/path/to/llama-server JUNO_HOME=/path/to/juno scripts/debian/test.sh

set -euo pipefail
SETUP="$(cd "$(dirname "${BASH_SOURCE[0]}")/setup" && pwd)"
GROUP="${1:-all}"
case "$GROUP" in all|nomic|chat) ;; *) echo "Usage: $0 [all|nomic|chat]" >&2; exit 1 ;; esac

trap '"$SETUP/stop-servers.sh"' EXIT
"$SETUP/install-servers.sh" "$GROUP"
"$SETUP/run-tests.sh"
