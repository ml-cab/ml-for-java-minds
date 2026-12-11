#!/usr/bin/env bash
# install-servers.sh
# One click: install everything the example compares, then start the servers in the background and wait
# until each answers. Safe to run again: finished steps are skipped, servers already up are left alone.
#
#   1. checks the client's tools: JDK 17+ and curl
#   2. Ollama (official installer) and the nomic-embed-text model
#   3. llama.cpp's llama-server, built for the CPU into deps/llama.cpp   (llamacpp-embeddings.sh --install)
#   4. Juno, cloned and built with JDK 25 into deps/juno                 (juno-embeddings.sh --install)
#   5. models/: TinyLlama 1.1B Chat (Q4_K_M) from Hugging Face, and a link to Ollama's nomic F16 file
#   6. starts the servers (logs in logs/, stop them with ./stop-servers.sh)
#
# Steps 3 and 4 install their build tools (git, cmake, a C++ compiler, Maven, JDK 25) with apt-get if missing.
#
# Usage:   ./install-servers.sh          all servers (about 5 GB of memory)
#          ./install-servers.sh nomic    only llama.cpp and Juno serving nomic-embed-text (ports 8091, 8081)
#          ./install-servers.sh chat     only llama.cpp and Juno serving TinyLlama (ports 8090, 8080)
# Already have llama-server or Juno? Point at them and those builds are skipped:
#   LLAMA_SERVER=/path/to/llama-server JUNO_HOME=/path/to/juno ./install-servers.sh

set -euo pipefail
cd "$(dirname "$0")"
HERE="$PWD"
DEPS="$HERE/deps"
MODELS="$HERE/models"
GROUP="${1:-all}"
case "$GROUP" in all|nomic|chat) ;; *) echo "Usage: $0 [all|nomic|chat]" >&2; exit 1 ;; esac
mkdir -p "$DEPS" "$MODELS" logs

step() { printf '\n\033[1m== %s\033[0m\n' "$*"; }
have() { command -v "$1" >/dev/null 2>&1; }
die()  { echo "Error: $*" >&2; exit 1; }

step "1/6 Tools for the client"
have curl || die "curl is missing. On Debian/Ubuntu: sudo apt-get install -y curl"
have java || die "no java on PATH. On Debian/Ubuntu: sudo apt-get install -y openjdk-25-jdk"
java_major="$(java -XshowSettings:properties -version 2>&1 | awk -F= '/java.specification.version/ {gsub(/ /,"",$2); print $2}')"
[ "${java_major%%.*}" -ge 17 ] || die "JDK 17 or newer needed for Embeddings101.java, found $java_major"
echo "ok: JDK $java_major, curl"

step "2/6 Ollama and nomic-embed-text"
if ! have ollama; then
  echo "Installing Ollama with its official script (asks for sudo)..."
  curl -fsSL https://ollama.com/install.sh | sh
fi
if ! ollama list >/dev/null 2>&1; then
  echo "Starting the Ollama server..."
  nohup ollama serve >logs/ollama.log 2>&1 &
  for _ in $(seq 1 30); do ollama list >/dev/null 2>&1 && break; sleep 1; done
  ollama list >/dev/null 2>&1 || die "Ollama server did not start, see logs/ollama.log"
fi
ollama pull nomic-embed-text
echo "ok: $(ollama -v)"

step "3/6 llama.cpp (llama-server)"
LLAMA_SERVER="$(./llamacpp-embeddings.sh --install)"
echo "ok: $LLAMA_SERVER"

step "4/6 Juno"
JUNO_HOME="$(./juno-embeddings.sh --install)"
echo "ok: $JUNO_HOME"

step "5/6 Models"
TINY="$MODELS/tinyllama-1.1b-chat-v1.0.Q4_K_M.gguf"
if [ ! -s "$TINY" ]; then
  curl -fL --progress-bar -o "$TINY.part" \
    https://huggingface.co/TheBloke/TinyLlama-1.1B-Chat-v1.0-GGUF/resolve/main/tinyllama-1.1b-chat-v1.0.Q4_K_M.gguf
  mv "$TINY.part" "$TINY"
fi
NOMIC_BLOB="$(ollama show nomic-embed-text --modelfile | awk '/^FROM / {print $2; exit}')"
[ -r "$NOMIC_BLOB" ] || die "cannot read Ollama's nomic file: $NOMIC_BLOB"
ln -sf "$NOMIC_BLOB" "$MODELS/nomic-embed-text-v1.5.f16.gguf"
echo "ok: $TINY"
echo "ok: $MODELS/nomic-embed-text-v1.5.f16.gguf -> Ollama's own copy (the same bytes for every engine)"

# The paths settled on, for the engine scripts run on their own later.
# ":=" keeps a path set in the environment ahead of the recorded one.
cat >"$DEPS/env.sh" <<EOF
: "\${LLAMA_SERVER:=$LLAMA_SERVER}"
: "\${JUNO_HOME:=$JUNO_HOME}"
export LLAMA_SERVER JUNO_HOME
EOF
export LLAMA_SERVER JUNO_HOME

step "6/6 Servers ($GROUP)"
# start NAME PORT COMMAND...: run in its own process group, stdin held open for Juno's console
FAILED=0
start() {
  local name="$1" port="$2"; shift 2
  if curl -s -m 2 -o /dev/null "http://127.0.0.1:$port/v1/models"; then
    echo "$name: already up on port $port"; return
  fi
  setsid bash -c 'tail -f /dev/null | "$@"' _ "$@" >"logs/$name.log" 2>&1 &
  echo $! >"logs/$name.pid"
  printf '%s: starting on port %s ' "$name" "$port"
  for _ in $(seq 1 120); do
    if [ "$(curl -s -m 2 -o /dev/null -w '%{http_code}' "http://127.0.0.1:$port/v1/models")" = 200 ]; then
      echo "up"; return
    fi
    printf '.'; sleep 2
  done
  echo "no answer after 4 minutes, see logs/$name.log" >&2
  FAILED=1
}

echo "ollama: up on port 11434"
if [ "$GROUP" != chat ]; then
  start llamacpp-nomic 8091 env PORT=8091 POOLING=mean ./llamacpp-embeddings.sh models/nomic-embed-text-v1.5.f16.gguf
  start juno-nomic 8081 env PORT=8081 ./juno-embeddings.sh nomic-ai/nomic-embed-text-v1.5-GGUF:Q8_0
fi
if [ "$GROUP" != nomic ]; then
  start llamacpp-tinyllama 8090 env PORT=8090 ./llamacpp-embeddings.sh models/tinyllama-1.1b-chat-v1.0.Q4_K_M.gguf
  start juno-tinyllama 8080 env PORT=8080 ./juno-embeddings.sh models/tinyllama-1.1b-chat-v1.0.Q4_K_M.gguf
fi

[ "$FAILED" -eq 0 ] || die "a server did not start, see logs/"
step "Done. Next: ./run-tests.sh   (stop the servers with ./stop-servers.sh)"
