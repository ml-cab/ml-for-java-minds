#!/usr/bin/env bash
# run-ollama.sh
# Run a model with Ollama. The first word of the argument can be:
#   - a local model file (.gguf or .llamafile): it is imported as "local-<name>" and run
#   - an Ollama model name (e.g. nomic-embed-text, llama3.2:1b): it is pulled from the
#     Ollama registry if not already downloaded, then run
#
# Everything after the first space of the argument (the "ollamaArgLine") is passed to
# "ollama run" after the model name. Quotes group words, e.g. "model --verbose 'hi there'".
# Extra shell arguments after the first one are passed through as well.
#
# Usage:   ./run-ollama.sh /path/to/model.gguf
#          ./run-ollama.sh model-name
#          ./run-ollama.sh "<model> <ollamaArgLine>"    e.g. "llama3.2:1b --verbose"
#          ./run-ollama.sh                              (lists .gguf/.llamafile files in the current folder)
# Options: FORCE=1 ./run-ollama.sh ...                  (rebuild the local model / pull the registry model again)

set -euo pipefail

die()       { echo "Error: $*" >&2; exit 1; }
have()      { command -v "$1" >/dev/null 2>&1; }
server_up() { ollama list >/dev/null 2>&1; }
usage() {
  echo "Usage: $0 /path/to/model.gguf" >&2
  echo "       $0 model-name                  (pulled from the Ollama registry)" >&2
  echo "       $0 \"<model> <ollamaArgLine>\"   (everything after the first space goes to 'ollama run')" >&2
}

OLLAMA_ARGS=()   # extra arguments for "ollama run"

# Split a line into words (quotes group words, no shell expansion) -> OLLAMA_ARGS
parse_arg_line() {
  local line="$1"
  OLLAMA_ARGS=()
  line="${line#"${line%%[![:space:]]*}"}"   # trim leading whitespace
  [ -n "$line" ] || return 0

  mapfile -d '' -t OLLAMA_ARGS < <(printf '%s' "$line" | xargs -r printf '%s\0' 2>/dev/null) || true
  [ "${#OLLAMA_ARGS[@]}" -gt 0 ] \
    || die "could not parse the ollama arguments (unbalanced quotes?): $line"
}

# True if the argument is clearly meant to be a file path rather than a model name.
# (Ollama names may contain "/", e.g. hf.co/user/repo:Q4_K_M, so "/" alone isn't enough.)
looks_like_path() {
  case "$1" in
    /*|./*|../*|~*) return 0 ;;
    *.[gG][gG][uU][fF]|*.[lL][lL][aA][mM][aA][fF][iI][lL][eE]) return 0 ;;
    *) return 1 ;;
  esac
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
    echo ">> Repairing Ollama service home directory: $home"
    sudo install -d -o ollama -g "$group" -m 755 "$home" "$home/.ollama"
    sudo chown -R "ollama:$group" "$home"
  fi
}

# A .llamafile is an executable that is also a zip archive containing a .gguf.
# Ollama can't import a .llamafile directly, so pull the GGUF out of it.
# Prints the path of the extracted file on stdout (everything else goes to stderr).
extract_gguf() {
  local src="$1" dest="$2" entry err rc=0

  if ! have unzip; then
    have apt-get || die "unzip is required to unpack a .llamafile"
    sudo apt-get update >&2
    sudo apt-get install -y unzip >&2
  fi

  # If several .gguf files are inside (e.g. weights + a small mmproj file),
  # take the largest one: that is the main model.
  entry="$(unzip -l "$src" 2>/dev/null \
    | awk '{ size=$1; sub(/^[ ]*[0-9]+[ ]+[0-9-]+[ ]+[0-9:]+[ ]+/, "");
             if (tolower($0) ~ /\.gguf$/) print size "\t" $0 }' \
    | sort -n | tail -n 1 | cut -f2-)" || true

  [ -n "$entry" ] || die "no .gguf file found inside $src"

  echo ">> Extracting '$entry' from $(basename "$src") (this can take a while)..." >&2
  # unzip exits with 1 on harmless warnings (llamafiles have a shell/ELF header
  # before the zip data), so only treat exit codes above 1 as failures.
  err="$(unzip -o -j -q "$src" "$entry" -d "$dest" 2>&1)" || rc=$?
  [ "$rc" -le 1 ] || die "failed to extract '$entry' from $src: $err"

  printf '%s\n' "$dest/$(basename "$entry")"
}

# --- 1. Decide which model to use --------------------------------------------
MODE=""   # "file" (local model file) or "registry" (Ollama model name)

if [ $# -eq 0 ]; then
  shopt -s nullglob nocaseglob
  candidates=(*.gguf *.llamafile)
  shopt -u nullglob nocaseglob

  if [ "${#candidates[@]}" -eq 0 ]; then
    usage
    exit 1
  fi
  if [ ! -t 0 ]; then
    usage
    exit 1
  fi

  echo "Models found in $PWD:" >&2
  i=1
  for f in "${candidates[@]}"; do
    size="$(numfmt --to=iec "$(stat -c %s "$f")" 2>/dev/null || echo "?")"
    printf '  %d) %s (%s)\n' "$i" "$f" "$size" >&2
    i=$((i + 1))
  done

  while true; do
    read -r -p "Select a model [1-${#candidates[@]}, q to quit]: " choice \
      || { echo >&2; die "cancelled"; }

    if [ -z "$choice" ] && [ "${#candidates[@]}" -eq 1 ]; then
      choice=1
    fi
    case "$choice" in
      q|Q) echo "Cancelled."; exit 0 ;;
    esac

    if [[ "$choice" =~ ^[0-9]+$ ]]; then
      choice=$((10#$choice))
      if [ "$choice" -ge 1 ] && [ "$choice" -le "${#candidates[@]}" ]; then
        MODEL_INPUT="${candidates[$((choice - 1))]}"
        MODE="file"
        break
      fi
    fi
    echo "Invalid choice, try again." >&2
  done
else
  RAW_ARG="$1"
  shift
  SHELL_EXTRA=("$@")                                  # any further shell arguments
  RAW_ARG="${RAW_ARG#"${RAW_ARG%%[![:space:]]*}"}"    # trim leading whitespace

  # Split at the first space: <model> <ollamaArgLine>.
  # If the whole argument is an existing path, keep it whole (paths may contain spaces).
  ARG_LINE=""
  if [ ! -e "$RAW_ARG" ] && [[ "$RAW_ARG" == *[[:space:]]* ]]; then
    MODEL_INPUT="${RAW_ARG%%[[:space:]]*}"
    ARG_LINE="${RAW_ARG#"$MODEL_INPUT"}"
  else
    MODEL_INPUT="$RAW_ARG"
  fi

  [ -n "$MODEL_INPUT" ] || { usage; die "no model given"; }
  case "$MODEL_INPUT" in
    -h|--help) usage; exit 0 ;;
    -*)        usage; die "unknown option: $MODEL_INPUT" ;;
  esac

  parse_arg_line "$ARG_LINE"
  OLLAMA_ARGS+=(${SHELL_EXTRA[@]+"${SHELL_EXTRA[@]}"})

  if [ -e "$MODEL_INPUT" ]; then
    MODE="file"
  elif looks_like_path "$MODEL_INPUT"; then
    msg="path not found: $MODEL_INPUT"
    if [ -n "$ARG_LINE" ]; then
      msg+=$'\n'"(Everything after the first space is treated as ollama arguments. If the path itself contains spaces, pass it on its own, without extra arguments.)"
    fi
    die "$msg"
  else
    MODE="registry"
  fi
fi

if [ "$MODE" = "file" ]; then
  MODEL_PATH="$(realpath "$MODEL_INPUT")"
fi

# --- 2. Install Ollama if missing --------------------------------------------
if ! have ollama; then
  echo ">> Ollama not found, installing..."

  if have apt-get; then
    need=()
    have curl || need+=(curl)
    have zstd || need+=(zstd)
    if [ "${#need[@]}" -gt 0 ]; then
      sudo apt-get update
      sudo apt-get install -y "${need[@]}"
    fi
  fi

  have curl || die "curl is required to install Ollama"
  curl -fsSL https://ollama.com/install.sh | sh
fi

# --- 3. Make sure the Ollama server is running -------------------------------
if ! server_up; then
  echo ">> Starting Ollama server..."

  USING_SYSTEMD=0
  if systemctl cat ollama.service >/dev/null 2>&1; then
    USING_SYSTEMD=1
    fix_service_home
    sudo systemctl reset-failed ollama.service 2>/dev/null || true
    sudo systemctl restart ollama.service
  else
    nohup ollama serve >/tmp/ollama-serve.log 2>&1 &
  fi

  for _ in $(seq 1 30); do
    server_up && break
    sleep 1
  done

  if ! server_up; then
    echo "" >&2
    if [ "$USING_SYSTEMD" -eq 1 ]; then
      echo "---- systemctl status ollama ----" >&2
      systemctl status ollama.service --no-pager >&2 || true
      echo "" >&2
      echo "---- last 20 log lines ----" >&2
      journalctl -u ollama.service -n 20 --no-pager >&2 || true
    else
      echo "---- /tmp/ollama-serve.log ----" >&2
      tail -n 20 /tmp/ollama-serve.log >&2 || true
    fi
    echo "" >&2
    die "Ollama server did not start (see output above)"
  fi
fi

existing="$(ollama list | awk 'NR>1 {print $1}')"

if [ "$MODE" = "registry" ]; then
  # --- 4a. Registry model: pull it if it isn't downloaded yet -----------------
  MODEL_NAME="$MODEL_INPUT"

  # "ollama list" shows names with a tag, so add the default one if none was given.
  want="$MODEL_NAME"
  case "${want##*/}" in
    *:*) ;;
    *)   want="$want:latest" ;;
  esac

  if [ "${FORCE:-0}" != "1" ] && grep -Fxq "$want" <<<"$existing"; then
    echo ">> Model '$MODEL_NAME' is already downloaded (use FORCE=1 to pull it again)."
  else
    echo ">> '$MODEL_NAME' is not a local file, pulling it from the Ollama registry..."
    ollama pull "$MODEL_NAME" \
      || die "'$MODEL_NAME' is not an existing file and could not be pulled from the Ollama registry.
Check the model name (see https://ollama.com/library) and your internet connection."
  fi
else
  # --- 4b. Local file: build the name local-<sanitized-filename> --------------
  base="$(basename "$MODEL_PATH")"
  base="${base%.[gG][gG][uU][fF]}"
  base="${base%.[lL][lL][aA][mM][aA][fF][iI][lL][eE]}"
  slug="$(printf '%s' "$base" \
    | tr '[:upper:]' '[:lower:]' \
    | sed -E 's/[^a-z0-9._-]+/-/g; s/^[-.]+//; s/[-.]+$//')"
  [ -n "$slug" ] || die "could not derive a model name from: $MODEL_PATH"
  MODEL_NAME="local-${slug}"

  # --- 5. Create the model from a generated Modelfile -------------------------
  if [ "${FORCE:-0}" != "1" ] && grep -Fxq "${MODEL_NAME}:latest" <<<"$existing"; then
    echo ">> Model '$MODEL_NAME' already exists, skipping create (use FORCE=1 to rebuild)."
  else
    WORKDIR="$(mktemp -d "${TMPDIR:-/tmp}/run-ollama.XXXXXX")"
    trap 'rm -rf "$WORKDIR"' EXIT

    GGUF_PATH="$MODEL_PATH"
    case "${MODEL_PATH,,}" in
      *.llamafile) GGUF_PATH="$(extract_gguf "$MODEL_PATH" "$WORKDIR")" ;;
    esac

    printf 'FROM %s\n' "$GGUF_PATH" > "$WORKDIR/Modelfile"

    echo ">> Creating model '$MODEL_NAME' from $GGUF_PATH ..."
    ollama create "$MODEL_NAME" -f "$WORKDIR/Modelfile"
  fi
fi

# --- 6. Run it (the extra arguments only apply to "ollama run") --------------
if [ "${#OLLAMA_ARGS[@]}" -gt 0 ]; then
  printf '>> Running: ollama run %q' "$MODEL_NAME"
  printf ' %q' "${OLLAMA_ARGS[@]}"
  printf '\n'
else
  echo ">> Running '$MODEL_NAME' (type /bye to exit)"
fi

rc=0
ollama run "$MODEL_NAME" ${OLLAMA_ARGS[@]+"${OLLAMA_ARGS[@]}"} || rc=$?

if [ "$rc" -ne 0 ] && [ "$MODE" = "registry" ]; then
  echo "" >&2
  echo "Note: if '$MODEL_NAME' is an embedding model, it can't be chatted with." >&2
  echo "It is downloaded and ready to use through the API: http://127.0.0.1:11434/api/embed" >&2
fi
exit "$rc"
