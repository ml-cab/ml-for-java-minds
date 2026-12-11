#!/usr/bin/env bash
# llamacpp-embeddings.sh
# Serve embeddings from a GGUF with llama.cpp's llama-server, so engines can be compared on the same file.
# If llama-server is not found, it is built from source for the CPU first (into deps/llama.cpp), and the
# build tools it needs are installed with apt-get. A second run reuses the build.
#
# A chat model is mean-pooled like Juno's default. For an embedding model, set POOLING to what its file
# declares: mean for nomic-embed-text, cls for bge-small-en-v1.5.
#
# Why not Ollama itself? Ollama decides from the GGUF whether a model is an embedding model. For a
# chat model like TinyLlama it reports only the "completion" capability, and /api/embed and
# /v1/embeddings answer "This server does not support embeddings".
#
# Usage:   ./llamacpp-embeddings.sh                      (TinyLlama, downloaded once into models/)
#          ./llamacpp-embeddings.sh /path/to/model.gguf
#          ./llamacpp-embeddings.sh --install            (only find or build llama-server, print its path)
# Env:     LLAMA_SERVER  path to llama-server (default: deps/env.sh, PATH, deps/, Ollama's bundled copy,
#                        else built from source)
#          PORT          API port (default: 8090)
#          POOLING       mean | cls | last (default: mean)

set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DEPS="$HERE/deps"
PORT="${PORT:-8090}"
POOLING="${POOLING:-mean}"
TINYLLAMA_URL="https://huggingface.co/TheBloke/TinyLlama-1.1B-Chat-v1.0-GGUF/resolve/main/tinyllama-1.1b-chat-v1.0.Q4_K_M.gguf"

die()  { echo "Error: $*" >&2; exit 1; }
have() { command -v "$1" >/dev/null 2>&1; }
log()  { echo ">> $*" >&2; }

# A path set in the environment wins over the one install-servers.sh recorded in deps/env.sh.
if [ -f "$DEPS/env.sh" ]; then
  explicit="${LLAMA_SERVER:-}"
  # shellcheck source=/dev/null
  source "$DEPS/env.sh"
  LLAMA_SERVER="${explicit:-${LLAMA_SERVER:-}}"
fi

# Install missing packages with apt-get, or say what to install elsewhere.
apt_install() {
  have apt-get || die "missing: $*. Install them with your package manager and run this again."
  log "Installing $* (asks for sudo)..."
  sudo apt-get update >&2
  sudo apt-get install -y "$@" >&2
}

find_llama_server() {
  if [ -n "${LLAMA_SERVER:-}" ]; then echo "$LLAMA_SERVER"; return; fi
  if have llama-server; then command -v llama-server; return; fi
  if [ -x "$DEPS/llama.cpp/build/bin/llama-server" ]; then echo "$DEPS/llama.cpp/build/bin/llama-server"; return; fi
  for dir in /usr/local/lib/ollama /usr/lib/ollama; do
    [ -x "$dir/llama-server" ] && { echo "$dir/llama-server"; return; }
  done
  return 1
}

build_llama_server() {
  log "llama-server not found, building it from source into $DEPS/llama.cpp (a few minutes)..."
  local need=()
  have git   || need+=(git)
  have cmake || need+=(cmake)
  have c++ || have g++ || have clang++ || need+=(build-essential)
  [ "${#need[@]}" -eq 0 ] || apt_install "${need[@]}"

  mkdir -p "$DEPS"
  [ -d "$DEPS/llama.cpp" ] || git clone --depth 1 https://github.com/ggml-org/llama.cpp "$DEPS/llama.cpp" >&2
  # No HTTPS or curl support: this server only reads local files.
  cmake -S "$DEPS/llama.cpp" -B "$DEPS/llama.cpp/build" -DCMAKE_BUILD_TYPE=Release \
    -DLLAMA_CURL=OFF -DLLAMA_OPENSSL=OFF >&2
  cmake --build "$DEPS/llama.cpp/build" --config Release --target llama-server \
    -j "$(getconf _NPROCESSORS_ONLN)" >&2
}

if ! BIN="$(find_llama_server)"; then
  build_llama_server
  BIN="$DEPS/llama.cpp/build/bin/llama-server"
fi
[ -x "$BIN" ] || die "llama-server is not executable: $BIN"

if [ "${1:-}" = "--install" ]; then
  log "llama-server: $BIN"
  echo "$BIN"
  exit 0
fi

if [ $# -eq 0 ]; then
  MODEL="$HERE/models/tinyllama-1.1b-chat-v1.0.Q4_K_M.gguf"
  if [ ! -s "$MODEL" ]; then
    log "Downloading TinyLlama 1.1B Chat (Q4_K_M, about 670 MB) into models/..."
    mkdir -p "$HERE/models"
    curl -fL --progress-bar -o "$MODEL.part" "$TINYLLAMA_URL"
    mv "$MODEL.part" "$MODEL"
  fi
elif [ -f "$1" ]; then
  MODEL="$(realpath "$1")"
else
  die "model file not found: $1 (usage: $0 [/path/to/model.gguf | --install])"
fi

# Ollama's copy loads its shared libraries from its own folder.
export LD_LIBRARY_PATH="$(dirname "$BIN")${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
log "Serving $(basename "$MODEL") on http://127.0.0.1:$PORT/v1/embeddings ($POOLING pooling)"
exec "$BIN" -m "$MODEL" --embeddings --pooling "$POOLING" --host 127.0.0.1 --port "$PORT"
