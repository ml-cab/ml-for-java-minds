#!/usr/bin/env bash
# juno-embeddings.sh
# Start Juno's OpenAI-compatible server with POST /v1/embeddings on.
# If Juno is not found, it is cloned and built first (into deps/juno), and what the build needs
# (git, Maven, JDK 25) is installed with apt-get. A second run reuses the build.
#
# An embedding model (nomic-embed-text, bge-small, all-MiniLM) has embeddings on by itself and uses its
# own pooling. A chat model needs --embeddings, and pools its hidden state (mean by default;
# x_juno_pooling per request).
#
# Usage:   ./juno-embeddings.sh                                   (TinyLlama, downloaded once via --hf)
#          ./juno-embeddings.sh /path/to/model.gguf               (a local file)
#          ./juno-embeddings.sh nomic-ai/nomic-embed-text-v1.5-GGUF:Q8_0   (a Hugging Face reference)
#          ./juno-embeddings.sh --install                         (only find or build Juno, print its folder)
# Env:     JUNO_HOME  your Juno checkout (default: deps/env.sh, deps/juno, ~/juno, else cloned and built)
#          JAVA_HOME  a JDK 25 or newer (default: found on the machine, else installed)
#          PORT       API port (default: 8080)
#
# Juno also opens its console in this terminal; leave it running and use another terminal.

set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DEPS="$HERE/deps"
PORT="${PORT:-8080}"

die()  { echo "Error: $*" >&2; exit 1; }
have() { command -v "$1" >/dev/null 2>&1; }
log()  { echo ">> $*" >&2; }

# A path set in the environment wins over the one install-servers.sh recorded in deps/env.sh.
if [ -f "$DEPS/env.sh" ]; then
  explicit="${JUNO_HOME:-}"
  # shellcheck source=/dev/null
  source "$DEPS/env.sh"
  JUNO_HOME="${explicit:-${JUNO_HOME:-}}"
fi

# Install missing packages with apt-get, or say what to install elsewhere.
apt_install() {
  have apt-get || die "missing: $*. Install them with your package manager and run this again."
  log "Installing $* (asks for sudo)..."
  sudo apt-get update >&2
  sudo apt-get install -y "$@" >&2
}

# --- 1. A JDK 25 or newer: Juno is built and run with it ------------------------
jdk25() {   # true if $1 is a JDK (with javac) of version 25 or newer
  local v
  [ -x "$1/bin/javac" ] || return 1
  v="$("$1/bin/java" -XshowSettings:properties -version 2>&1 \
    | awk -F= '/java.specification.version/ {gsub(/ /, "", $2); print $2}')"
  [ "${v%%.*}" -ge 25 ] 2>/dev/null
}

find_jdk25() {
  local home
  if [ -n "${JAVA_HOME:-}" ] && jdk25 "$JAVA_HOME"; then echo "$JAVA_HOME"; return; fi
  if have javac; then
    home="$(dirname "$(dirname "$(readlink -f "$(command -v javac)")")")"
    jdk25 "$home" && { echo "$home"; return; }
  fi
  for home in /usr/lib/jvm/*; do
    jdk25 "$home" && { echo "$home"; return; }
  done
  return 1
}

if ! JAVA_HOME="$(find_jdk25)"; then
  log "No JDK 25 or newer found."
  apt_install openjdk-25-jdk
  JAVA_HOME="$(find_jdk25)" || die "JDK 25 still not found. Install one from https://adoptium.net and set JAVA_HOME."
fi
export JAVA_HOME
export PATH="$JAVA_HOME/bin:$PATH"

# --- 2. Juno: find a checkout, or clone one; build it if it isn't built ------
if [ -n "${JUNO_HOME:-}" ]; then
  [ -x "$JUNO_HOME/juno" ] || die "no Juno launcher at $JUNO_HOME/juno. Set JUNO_HOME to your Juno checkout."
else
  for dir in "$DEPS/juno" "$HOME/juno"; do
    [ -x "$dir/juno" ] && { JUNO_HOME="$dir"; break; }
  done
fi

if [ -z "${JUNO_HOME:-}" ]; then
  have git || apt_install git
  log "Juno not found, cloning it into $DEPS/juno..."
  mkdir -p "$DEPS"
  git clone --depth 1 https://github.com/ml-cab/juno "$DEPS/juno" >&2
  JUNO_HOME="$DEPS/juno"
fi

if ! compgen -G "$JUNO_HOME/juno-player/target/juno-player*.jar" >/dev/null; then
  have mvn || apt_install maven
  log "Building Juno in $JUNO_HOME with Maven (a few minutes)..."
  (cd "$JUNO_HOME" && mvn -q clean package -DskipTests) >&2
fi

if [ "${1:-}" = "--install" ]; then
  log "Juno: $JUNO_HOME (JDK: $JAVA_HOME)"
  echo "$JUNO_HOME"
  exit 0
fi

# --- 3. The model, then the server ------------------------------------------
if [ $# -eq 0 ]; then
  MODEL=(--hf TheBloke/TinyLlama-1.1B-Chat-v1.0-GGUF)
elif [ -f "$1" ]; then
  MODEL=(--model-path "$(realpath "$1")")
elif [[ "$1" == */* && "$1" != /* && "$1" != .* ]]; then
  MODEL=(--hf "$1")
else
  die "model file not found: $1"
fi

cd "$JUNO_HOME"
log "Serving on http://127.0.0.1:$PORT/v1/embeddings"
exec ./juno local "${MODEL[@]}" --api-port "$PORT" --embeddings
