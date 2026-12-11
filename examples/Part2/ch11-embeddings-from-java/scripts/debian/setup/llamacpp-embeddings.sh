#!/usr/bin/env bash
# llamacpp-embeddings.sh
# Serve embeddings from a GGUF file with llama.cpp's llama-server: POST /v1/embeddings on PORT.
# If llama-server is not found, llama.cpp is cloned and llama-server built for the CPU first (into
# build/deps/llama.cpp), and what the build needs (git, cmake, a C++ compiler) is installed with apt-get.
# A second run reuses the build.
#
# Usage:   scripts/debian/setup/llamacpp-embeddings.sh --install               only find, or clone and build, llama-server; print its path
#          scripts/debian/setup/llamacpp-embeddings.sh /path/to/model.gguf     serve the file, in the foreground
# Env:     LLAMA_SERVER  your llama-server (default: build/deps/env.sh, PATH, build/deps/, else cloned and built)
#          PORT          API port (default: 8090)
#          POOLING       mean | cls | last (default: mean); for an embedding model, what its file declares

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"   # the example folder
DEPS="$ROOT/build/deps"
PORT="${PORT:-8090}"
POOLING="${POOLING:-mean}"

die()  { echo "Error: $*" >&2; exit 1; }
have() { command -v "$1" >/dev/null 2>&1; }
log()  { echo ">> $*" >&2; }

[ $# -eq 1 ] || die "usage: $0 --install | /path/to/model.gguf"

# A path set in the environment wins over the one install-servers.sh recorded in build/deps/env.sh.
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

# --- 1. llama-server: find it, or clone and build it ---------------------------
find_llama_server() {
  if [ -n "${LLAMA_SERVER:-}" ]; then echo "$LLAMA_SERVER"; return; fi
  if have llama-server; then command -v llama-server; return; fi
  if [ -x "$DEPS/llama.cpp/build/bin/llama-server" ]; then echo "$DEPS/llama.cpp/build/bin/llama-server"; return; fi
  return 1
}

build_llama_server() {
  log "llama-server not found, cloning llama.cpp and building it into $DEPS/llama.cpp (a few minutes)..."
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

if [ "$1" = "--install" ]; then
  log "llama-server: $BIN"
  echo "$BIN"
  exit 0
fi

# --- 2. Serve the model ---------------------------------------------------------
[ -f "$1" ] || die "model file not found: $1"
MODEL="$(realpath "$1")"
log "Serving $(basename "$MODEL") on http://127.0.0.1:$PORT/v1/embeddings ($POOLING pooling)"
exec "$BIN" -m "$MODEL" --embeddings --pooling "$POOLING" --host 127.0.0.1 --port "$PORT"
