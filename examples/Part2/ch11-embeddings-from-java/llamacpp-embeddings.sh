#!/usr/bin/env bash
# llamacpp-embeddings.sh
# Serve embeddings from a GGUF with llama.cpp's llama-server, so engines can be compared on the same file.
# A chat model is mean-pooled like Juno's default. For an embedding model, set POOLING to what its file
# declares: mean for nomic-embed-text, cls for bge-small-en-v1.5.
#
# Why not Ollama itself? Ollama decides from the GGUF whether a model is an embedding model. For a
# chat model like TinyLlama it reports only the "completion" capability, and /api/embed and
# /v1/embeddings answer "This server does not support embeddings". Ollama does ship the
# llama-server binary it runs underneath, so this script uses that one when no other is on PATH.
#
# Usage:   ./llamacpp-embeddings.sh /path/to/model.gguf
# Env:     LLAMA_SERVER  path to llama-server (default: on PATH, else Ollama's bundled copy)
#          PORT          API port (default: 8090)
#          POOLING       mean | cls | last (default: mean)

set -euo pipefail

PORT="${PORT:-8090}"
POOLING="${POOLING:-mean}"

[ $# -ge 1 ] && [ -f "$1" ] || { echo "Usage: $0 /path/to/model.gguf" >&2; exit 1; }
MODEL="$(realpath "$1")"

if [ -n "${LLAMA_SERVER:-}" ]; then
  BIN="$LLAMA_SERVER"
elif command -v llama-server >/dev/null 2>&1; then
  BIN="$(command -v llama-server)"
else
  for dir in /usr/local/lib/ollama /usr/lib/ollama; do
    [ -x "$dir/llama-server" ] && { BIN="$dir/llama-server"; break; }
  done
fi
[ -n "${BIN:-}" ] || { echo "Error: llama-server not found. Install llama.cpp or Ollama, or set LLAMA_SERVER." >&2; exit 1; }

# Ollama's copy loads its shared libraries from its own folder.
export LD_LIBRARY_PATH="$(dirname "$BIN")${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
exec "$BIN" -m "$MODEL" --embeddings --pooling "$POOLING" --host 127.0.0.1 --port "$PORT"
