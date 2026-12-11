#!/usr/bin/env bash
# ollama-embeddings.sh
# Serve embeddings with Ollama: POST /v1/embeddings on port 11434.
# If Ollama is not found, it is installed first with its official script (curl and zstd come from apt-get
# if missing), then its server is started and the model is pulled. A second run reuses all of it.
#
# Ollama is a daemon: one server serves every model it has, chosen per request by name. So once the
# server is up and the model is pulled, this script is done and exits.
#
# Usage:   scripts/debian/setup/ollama-embeddings.sh --install              only install Ollama and start its server; print its path
#          scripts/debian/setup/ollama-embeddings.sh nomic-embed-text       pull the model, then exit: the daemon serves it

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"   # the example folder
LOGS="$ROOT/build/logs"

die()       { echo "Error: $*" >&2; exit 1; }
have()      { command -v "$1" >/dev/null 2>&1; }
log()       { echo ">> $*" >&2; }
server_up() { ollama list >/dev/null 2>&1; }

[ $# -eq 1 ] || die "usage: $0 --install | <model-name>"

# Install missing packages with apt-get, or say what to install elsewhere.
apt_install() {
  have apt-get || die "missing: $*. Install them with your package manager and run this again."
  log "Installing $* (asks for sudo)..."
  sudo apt-get update >&2
  sudo apt-get install -y "$@" >&2
}

# The Ollama systemd service runs as the "ollama" user, whose home directory
# (normally /usr/share/ollama) must exist and be owned by that user. If it is
# missing, the service crashes on startup with "mkdir /usr/share/ollama:
# permission denied" and systemd restarts it forever. Repair that here.
fix_service_home() {
  getent passwd ollama >/dev/null 2>&1 || return 0

  local home group
  home="$(getent passwd ollama | cut -d: -f6)"
  group="$(id -gn ollama)"

  case "$home" in
    ""|/|/nonexistent) return 0 ;;
    /*) ;;
    *)  return 0 ;;
  esac

  if [ ! -d "$home/.ollama" ] \
     || [ "$(stat -c %U "$home" 2>/dev/null)" != "ollama" ] \
     || [ "$(stat -c %U "$home/.ollama" 2>/dev/null)" != "ollama" ]; then
    log "Repairing Ollama service home directory: $home"
    sudo install -d -o ollama -g "$group" -m 755 "$home" "$home/.ollama"
    sudo chown -R "ollama:$group" "$home"
  fi
}

# --- 1. Install Ollama if missing ---------------------------------------------
if ! have ollama; then
  log "Ollama not found, installing it with its official script (asks for sudo)..."
  need=()
  have curl || need+=(curl)
  have zstd || need+=(zstd)
  [ "${#need[@]}" -eq 0 ] || apt_install "${need[@]}"
  curl -fsSL https://ollama.com/install.sh | sh >&2
fi

# --- 2. Make sure the server is running ---------------------------------------
if ! server_up; then
  log "Starting the Ollama server..."
  USING_SYSTEMD=0
  if systemctl cat ollama.service >/dev/null 2>&1; then
    USING_SYSTEMD=1
    fix_service_home
    sudo systemctl reset-failed ollama.service 2>/dev/null || true
    sudo systemctl restart ollama.service
  else
    mkdir -p "$LOGS"
    setsid nohup ollama serve >"$LOGS/ollama-serve.log" 2>&1 &
    echo $! >"$LOGS/ollama-serve.pid"   # so stop-servers.sh can stop it
  fi

  for _ in $(seq 1 30); do server_up && break; sleep 1; done

  if ! server_up; then
    if [ "$USING_SYSTEMD" -eq 1 ]; then
      systemctl status ollama.service --no-pager >&2 || true
      journalctl -u ollama.service -n 20 --no-pager >&2 || true
    else
      tail -n 20 "$LOGS/ollama-serve.log" >&2 || true
    fi
    die "the Ollama server did not start (see the output above)"
  fi
fi

if [ "$1" = "--install" ]; then
  log "Ollama: $(ollama -v 2>/dev/null | tail -1), serving on http://127.0.0.1:11434"
  command -v ollama
  exit 0
fi

# --- 3. Serve the model: pull it unless it's already there ----------------------
MODEL="$1"
want="$MODEL"
case "${want##*/}" in *:*) ;; *) want="$want:latest" ;; esac   # "ollama list" shows names with a tag
if ollama list | awk 'NR > 1 {print $1}' | grep -Fxq "$want"; then
  log "Model '$MODEL' is already pulled."
else
  log "Pulling '$MODEL' from the Ollama registry..."
  ollama pull "$MODEL" >&2 || die "could not pull '$MODEL'. Check the name at https://ollama.com/library"
fi
log "Serving '$MODEL' on http://127.0.0.1:11434/v1/embeddings"
