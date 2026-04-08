#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

LLAMA_DIR="${LLAMA_DIR:-$ROOT_DIR/services/llama.cpp}"
LLAMA_BUILD_DIR="${LLAMA_BUILD_DIR:-$LLAMA_DIR/build}"
LLAMA_BIN="${LLAMA_BIN:-$LLAMA_BUILD_DIR/bin/llama-server}"
LLAMA_MODEL_REPO="${LLAMA_MODEL_REPO:-lm-kit/qwen-3-0.6b-instruct-gguf}"
LLAMA_GGUF_FILE="${LLAMA_GGUF_FILE:-Qwen3-0.6B-Q4_K_M.gguf}"
LLAMA_MODEL_PATH="${LLAMA_MODEL_PATH:-$LLAMA_DIR/models/$LLAMA_MODEL_REPO/$LLAMA_GGUF_FILE}"
LLAMA_HOST="${LLAMA_HOST:-127.0.0.1}"
LLAMA_PORT="${LLAMA_PORT:-8080}"
LLAMA_CTX_SIZE="${LLAMA_CTX_SIZE:-4096}"
LLAMA_THREADS="${LLAMA_THREADS:-$(sysctl -n hw.logicalcpu 2>/dev/null || echo 4)}"
SAVE_LOG=0
DETACH=0

RUN_DIR="$ROOT_DIR/services/run"
LOG_DIR="$ROOT_DIR/services/logs"
PID_FILE="$RUN_DIR/llama.pid"
LOG_FILE="$LOG_DIR/llama.log"

log() {
  printf '[start_llama] %s\n' "$1"
}

usage() {
  cat <<'EOF'
Usage: start_llama.sh [--save-log] [--detach]

Options:
  --save-log   Stream logs to console and append to services/logs/llama.log
  --detach     Run llama.cpp in background and return immediately
  -h, --help   Show this help message
EOF
}

parse_args() {
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --save-log)
        SAVE_LOG=1
        ;;
      --detach)
        DETACH=1
        ;;
      -h|--help)
        usage
        exit 0
        ;;
      *)
        log "Unknown argument: $1"
        usage
        exit 1
        ;;
    esac
    shift
  done
}

pid_is_running() {
  local pid="$1"
  kill -0 "$pid" >/dev/null 2>&1
}

port_in_use() {
  local port="$1"
  if command -v lsof >/dev/null 2>&1; then
    lsof -tiTCP:"$port" -sTCP:LISTEN >/dev/null 2>&1
    return
  fi

  return 1
}

main() {
  parse_args "$@"

  if [ ! -x "$LLAMA_BIN" ]; then
    log "Missing binary: $LLAMA_BIN"
    log "Run /Users/ppnk/om1_quadpedal/scripts/install_llama.sh first."
    exit 1
  fi

  if [ ! -f "$LLAMA_MODEL_PATH" ]; then
    log "Missing model: $LLAMA_MODEL_PATH"
    log "Run /Users/ppnk/om1_quadpedal/scripts/install_llama.sh first."
    exit 1
  fi

  mkdir -p "$RUN_DIR" "$LOG_DIR"

  if [ -f "$PID_FILE" ]; then
    pid="$(cat "$PID_FILE")"
    if pid_is_running "$pid"; then
      log "Already running (pid=$pid)."
      exit 0
    fi
    rm -f "$PID_FILE"
  fi

  if port_in_use "$LLAMA_PORT"; then
    log "Port $LLAMA_PORT is already in use. Refusing to start duplicate service."
    exit 1
  fi

  log "Starting llama.cpp server on ${LLAMA_HOST}:${LLAMA_PORT}..."
  if [ "$DETACH" -eq 1 ]; then
    if [ "$SAVE_LOG" -eq 1 ]; then
      nohup "$LLAMA_BIN" \
        -m "$LLAMA_MODEL_PATH" \
        --host "$LLAMA_HOST" \
        --port "$LLAMA_PORT" \
        -c "$LLAMA_CTX_SIZE" \
        -t "$LLAMA_THREADS" \
        >"$LOG_FILE" 2>&1 &
    else
      nohup "$LLAMA_BIN" \
        -m "$LLAMA_MODEL_PATH" \
        --host "$LLAMA_HOST" \
        --port "$LLAMA_PORT" \
        -c "$LLAMA_CTX_SIZE" \
        -t "$LLAMA_THREADS" \
        >/dev/null 2>&1 &
    fi
    pid="$!"
    echo "$pid" > "$PID_FILE"

    sleep 2
    if ! pid_is_running "$pid"; then
      if [ "$SAVE_LOG" -eq 1 ] && [ -f "$LOG_FILE" ]; then
        log "Failed to start llama.cpp. See log: $LOG_FILE"
        tail -n 50 "$LOG_FILE" || true
      else
        log "Failed to start llama.cpp in detached mode."
      fi
      exit 1
    fi

    if [ "$SAVE_LOG" -eq 1 ]; then
      log "Started (pid=$pid). Detached with log file: $LOG_FILE"
    else
      log "Started (pid=$pid). Detached mode."
    fi
    return
  fi

  rm -f "$PID_FILE"
  if [ "$SAVE_LOG" -eq 1 ]; then
    log "Running in foreground. Press Ctrl-C to stop. Saving logs to: $LOG_FILE"
    "$LLAMA_BIN" \
      -m "$LLAMA_MODEL_PATH" \
      --host "$LLAMA_HOST" \
      --port "$LLAMA_PORT" \
      -c "$LLAMA_CTX_SIZE" \
      -t "$LLAMA_THREADS" \
      2>&1 | tee -a "$LOG_FILE"
  else
    log "Running in foreground. Press Ctrl-C to stop."
    "$LLAMA_BIN" \
      -m "$LLAMA_MODEL_PATH" \
      --host "$LLAMA_HOST" \
      --port "$LLAMA_PORT" \
      -c "$LLAMA_CTX_SIZE" \
      -t "$LLAMA_THREADS"
  fi
}

main "$@"
