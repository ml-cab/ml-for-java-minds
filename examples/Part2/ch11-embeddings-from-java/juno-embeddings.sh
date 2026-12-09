#!/usr/bin/env bash
# juno-embeddings.sh
# Start Juno's OpenAI-compatible server with POST /v1/embeddings switched on (it is off by default).
# Juno has no separate embedding models: the vectors come from the loaded chat model's hidden state,
# reduced to one vector per input by the pooling mode.
#
# Usage:   ./juno-embeddings.sh                      (TinyLlama, downloaded once via --hf)
#          ./juno-embeddings.sh /path/to/model.gguf
# Env:     JUNO_HOME  your Juno checkout, built with "mvn clean package -DskipTests" (default: ~/juno)
#          PORT       API port (default: 8080)
#          POOLING    mean | cls | last (default: mean, the right choice for chat-tuned models)
#
# Juno also opens its chat REPL in this terminal; leave it running and use another terminal.

set -euo pipefail

JUNO_HOME="${JUNO_HOME:-$HOME/juno}"
PORT="${PORT:-8080}"
POOLING="${POOLING:-mean}"

[ -x "$JUNO_HOME/juno" ] || {
  echo "Error: no Juno launcher at $JUNO_HOME/juno. Set JUNO_HOME to your Juno checkout." >&2
  exit 1
}

if [ $# -ge 1 ]; then
  [ -f "$1" ] || { echo "Error: model file not found: $1" >&2; exit 1; }
  MODEL=(--model-path "$(realpath "$1")")
else
  MODEL=(--hf TheBloke/TinyLlama-1.1B-Chat-v1.0-GGUF)
fi

cd "$JUNO_HOME"
exec ./juno local "${MODEL[@]}" --api-port "$PORT" --embeddings --pooling "$POOLING"
