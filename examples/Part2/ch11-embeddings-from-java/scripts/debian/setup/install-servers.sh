#!/usr/bin/env bash
# install-servers.sh
# Install the three engines the example compares, fetch the models, start the servers in the background
# and wait until each answers (called by scripts/debian/test.sh). Safe to run again: finished steps are
# skipped, servers already up are left alone.
#
#   1. checks the tools: JDK 25+ (Juno is built with it) and curl
#   2. the engines, each with its own script and the same "--install" flag; each one installs what it
#      needs with apt-get if missing:
#        Ollama     official installer, server started   ollama-embeddings.sh --install
#        llama.cpp  cloned, llama-server built for CPU   llamacpp-embeddings.sh --install
#        Juno       cloned and built with JDK 25          juno-embeddings.sh --install
#   3. the models: nomic-embed-text pulled by Ollama, TinyLlama 1.1B Chat (Q4_K_M) from Hugging Face
#   4. the servers (logs in build/logs/, stopped by stop-servers.sh)
#
# Usage:   install-servers.sh [all|nomic|chat]   (see scripts/debian/test.sh)

set -euo pipefail
SETUP="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SETUP/../../.." && pwd)"
cd "$ROOT"
DEPS="$ROOT/build/deps"
MODELS="$ROOT/build/models"
GROUP="${1:-all}"
case "$GROUP" in all|nomic|chat) ;; *) echo "Usage: $0 [all|nomic|chat]" >&2; exit 1 ;; esac
mkdir -p "$DEPS" "$MODELS" build/logs

step() { printf '\n\033[1m== %s\033[0m\n' "$*"; }
have() { command -v "$1" >/dev/null 2>&1; }
die()  { echo "Error: $*" >&2; exit 1; }

step "1/4 Tools: JDK 25+ and curl"
have curl || die "curl is missing. On Debian/Ubuntu: sudo apt-get install -y curl"
have java || die "no java on PATH. On Debian/Ubuntu: sudo apt-get install -y openjdk-25-jdk"
java_major="$(java -XshowSettings:properties -version 2>&1 | awk -F= '/java.specification.version/ {gsub(/ /,"",$2); print $2}')"
[ "${java_major%%.*}" -ge 25 ] || die "JDK 25 or newer needed (Juno is built with it), found $java_major. On Debian/Ubuntu: sudo apt-get install -y openjdk-25-jdk"
echo "ok: JDK $java_major, curl"

step "2/4 Engines: Ollama, llama.cpp, Juno"
OLLAMA="$("$SETUP/ollama-embeddings.sh" --install)"
echo "ok: Ollama $OLLAMA"
LLAMA_SERVER="$("$SETUP/llamacpp-embeddings.sh" --install)"
echo "ok: llama.cpp $LLAMA_SERVER"
JUNO_HOME="$("$SETUP/juno-embeddings.sh" --install)"
echo "ok: Juno $JUNO_HOME"

# The paths settled on, for the engine scripts run on their own later.
# ":=" keeps a path set in the environment ahead of the recorded one.
cat >"$DEPS/env.sh" <<EOF
: "\${LLAMA_SERVER:=$LLAMA_SERVER}"
: "\${JUNO_HOME:=$JUNO_HOME}"
export LLAMA_SERVER JUNO_HOME
EOF
export LLAMA_SERVER JUNO_HOME

step "3/4 Models"
"$SETUP/ollama-embeddings.sh" nomic-embed-text
NOMIC_BLOB="$(ollama show nomic-embed-text --modelfile | awk '/^FROM / {print $2; exit}')"
[ -r "$NOMIC_BLOB" ] || die "cannot read Ollama's nomic file: $NOMIC_BLOB"
ln -sf "$NOMIC_BLOB" "$MODELS/nomic-embed-text-v1.5.f16.gguf"
echo "ok: $MODELS/nomic-embed-text-v1.5.f16.gguf -> Ollama's own copy (the same bytes for every engine)"
TINY="$MODELS/tinyllama-1.1b-chat-v1.0.Q4_K_M.gguf"
if [ ! -s "$TINY" ]; then
  curl -fL --progress-bar -o "$TINY.part" \
    https://huggingface.co/TheBloke/TinyLlama-1.1B-Chat-v1.0-GGUF/resolve/main/tinyllama-1.1b-chat-v1.0.Q4_K_M.gguf
  mv "$TINY.part" "$TINY"
fi
echo "ok: $TINY"

step "4/4 Servers ($GROUP)"
# start NAME PORT COMMAND...: run in its own process group, stdin held open for Juno's console
FAILED=0
start() {
  local name="$1" port="$2"; shift 2
  if curl -s -m 2 -o /dev/null "http://127.0.0.1:$port/v1/models"; then
    echo "$name: already up on port $port"; return
  fi
  setsid bash -c 'tail -f /dev/null | "$@"' _ "$@" >"build/logs/$name.log" 2>&1 &
  echo $! >"build/logs/$name.pid"
  printf '%s: starting on port %s ' "$name" "$port"
  for _ in $(seq 1 120); do
    if [ "$(curl -s -m 2 -o /dev/null -w '%{http_code}' "http://127.0.0.1:$port/v1/models")" = 200 ]; then
      echo "up"; return
    fi
    printf '.'; sleep 2
  done
  echo "no answer after 4 minutes, see build/logs/$name.log" >&2
  FAILED=1
}

start ollama 11434 "$SETUP/ollama-embeddings.sh" nomic-embed-text
if [ "$GROUP" != chat ]; then
  start llamacpp-nomic 8091 env PORT=8091 POOLING=mean "$SETUP/llamacpp-embeddings.sh" build/models/nomic-embed-text-v1.5.f16.gguf
  start juno-nomic 8081 env PORT=8081 "$SETUP/juno-embeddings.sh" nomic-ai/nomic-embed-text-v1.5-GGUF:Q8_0
fi
if [ "$GROUP" != nomic ]; then
  start llamacpp-tinyllama 8090 env PORT=8090 "$SETUP/llamacpp-embeddings.sh" build/models/tinyllama-1.1b-chat-v1.0.Q4_K_M.gguf
  start juno-tinyllama 8080 env PORT=8080 "$SETUP/juno-embeddings.sh" build/models/tinyllama-1.1b-chat-v1.0.Q4_K_M.gguf
fi

[ "$FAILED" -eq 0 ] || die "a server did not start, see build/logs/"
step "Servers up"
