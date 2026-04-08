#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

WHISPER_DIR="${WHISPER_DIR:-$ROOT_DIR/services/whisper.cpp}"
WHISPER_BUILD_DIR="${WHISPER_BUILD_DIR:-$WHISPER_DIR/build}"
WHISPER_BIN="${WHISPER_BIN:-$WHISPER_BUILD_DIR/bin/whisper-server}"
WHISPER_MODEL_PATH="${WHISPER_MODEL_PATH:-$WHISPER_DIR/models/ggml-base.bin}"
WHISPER_VAD_PATH="${WHISPER_VAD_PATH:-$WHISPER_DIR/models/ggml-silero-v6.2.0.bin}"
WHISPER_HOST="${WHISPER_HOST:-127.0.0.1}"
WHISPER_PORT="${WHISPER_PORT:-8081}"
WHISPER_THREADS="${WHISPER_THREADS:-$(sysctl -n hw.logicalcpu 2>/dev/null || echo 4)}"
SAVE_LOG=0
DETACH=0

RUN_DIR="$ROOT_DIR/services/run"
LOG_DIR="$ROOT_DIR/services/logs"
PID_FILE="$RUN_DIR/whisper.pid"
LOG_FILE="$LOG_DIR/whisper.log"

log() {
  printf '[start_whisper] %s\n' "$1"
}

usage() {
  cat <<'EOF'
Usage: start_whisper.sh [--save-log] [--detach]

Options:
  --save-log   Stream logs to console and append to services/logs/whisper.log
  --detach     Run whisper.cpp in background and return immediately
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

  if [ ! -x "$WHISPER_BIN" ]; then
    log "Missing binary: $WHISPER_BIN"
    log "Run /Users/ppnk/om1_quadpedal/scripts/install_whisper.sh first."
    exit 1
  fi

  if [ ! -f "$WHISPER_MODEL_PATH" ]; then
    log "Missing model: $WHISPER_MODEL_PATH"
    log "Run /Users/ppnk/om1_quadpedal/scripts/install_whisper.sh first."
    exit 1
  fi

  if [ ! -f "$WHISPER_VAD_PATH" ]; then
    log "Missing VAD model: $WHISPER_VAD_PATH"
    log "Run /Users/ppnk/om1_quadpedal/scripts/install_whisper.sh first."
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

  if port_in_use "$WHISPER_PORT"; then
    log "Port $WHISPER_PORT is already in use. Refusing to start duplicate service."
    exit 1
  fi

  log "Starting whisper.cpp server on ${WHISPER_HOST}:${WHISPER_PORT}..."
  if [ "$DETACH" -eq 1 ]; then
    if [ "$SAVE_LOG" -eq 1 ]; then
      nohup "$WHISPER_BIN" \
        --host "$WHISPER_HOST" \
        --port "$WHISPER_PORT" \
        -m "$WHISPER_MODEL_PATH" \
        --vad \
        --vad-model "$WHISPER_VAD_PATH" \
        -t "$WHISPER_THREADS" \
        >"$LOG_FILE" 2>&1 &
    else
      nohup "$WHISPER_BIN" \
        --host "$WHISPER_HOST" \
        --port "$WHISPER_PORT" \
        -m "$WHISPER_MODEL_PATH" \
        --vad \
        --vad-model "$WHISPER_VAD_PATH" \
        -t "$WHISPER_THREADS" \
        >/dev/null 2>&1 &
    fi
    pid="$!"
    echo "$pid" > "$PID_FILE"

    sleep 2
    if ! pid_is_running "$pid"; then
      if [ "$SAVE_LOG" -eq 1 ] && [ -f "$LOG_FILE" ]; then
        log "Failed to start whisper.cpp. See log: $LOG_FILE"
        tail -n 50 "$LOG_FILE" || true
      else
        log "Failed to start whisper.cpp in detached mode."
      fi
      exit 1
    fi

    if [ "$SAVE_LOG" -eq 1 ]; then
      log "Started (pid=$pid). Detached with log file: $LOG_FILE"
    else
      log "Started (pid=$pid). Detached mode."
    fi
    log "Note: whisper.cpp server is HTTP; OM1 RivaASRInput expects websocket/gateway."
    return
  fi

  rm -f "$PID_FILE"
  log "Note: whisper.cpp server is HTTP; OM1 RivaASRInput expects websocket/gateway."
  if [ "$SAVE_LOG" -eq 1 ]; then
    log "Running in foreground. Press Ctrl-C to stop. Saving logs to: $LOG_FILE"
    "$WHISPER_BIN" \
      --host "$WHISPER_HOST" \
      --port "$WHISPER_PORT" \
      -m "$WHISPER_MODEL_PATH" \
      --vad \
      --vad-model "$WHISPER_VAD_PATH" \
      -t "$WHISPER_THREADS" \
      2>&1 | tee -a "$LOG_FILE"
  else
    log "Running in foreground. Press Ctrl-C to stop."
    "$WHISPER_BIN" \
      --host "$WHISPER_HOST" \
      --port "$WHISPER_PORT" \
      -m "$WHISPER_MODEL_PATH" \
      --vad \
      --vad-model "$WHISPER_VAD_PATH" \
      -t "$WHISPER_THREADS"
  fi
}

main "$@"
