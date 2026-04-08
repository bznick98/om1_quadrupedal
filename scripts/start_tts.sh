#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

KOKORO_DIR="${KOKORO_DIR:-$ROOT_DIR/services/kokoro}"
KOKORO_APP_DIR="${KOKORO_APP_DIR:-$KOKORO_DIR/Kokoro-FastAPI}"
KOKORO_MODEL_DIR="${KOKORO_MODEL_DIR:-$KOKORO_DIR/models/hexgrad/Kokoro-82M}"
KOKORO_MODEL_V1_DIR="${KOKORO_MODEL_V1_DIR:-$KOKORO_MODEL_DIR/v1_0}"
KOKORO_VOICES_DIR="${KOKORO_VOICES_DIR:-$KOKORO_DIR/voices/v1_0}"
KOKORO_HOST="${KOKORO_HOST:-127.0.0.1}"
KOKORO_PORT="${KOKORO_PORT:-8880}"
UV_PYTHON="${UV_PYTHON:-3.10}"
KOKORO_DEFAULT_VOICE="${KOKORO_DEFAULT_VOICE:-zf_xiaobei}"
SAVE_LOG=0
DETACH=0

RUN_DIR="$ROOT_DIR/services/run"
LOG_DIR="$ROOT_DIR/services/logs"
PID_FILE="$RUN_DIR/kokoro.pid"
LOG_FILE="$LOG_DIR/kokoro.log"

log() {
  printf '[start_tts] %s\n' "$1"
}

usage() {
  cat <<'EOF'
Usage: start_tts.sh [--save-log] [--detach]

Options:
  --save-log   Stream logs to console and append to services/logs/kokoro.log
  --detach     Run Kokoro TTS in background and return immediately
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

  if ! command -v uv >/dev/null 2>&1; then
    log "uv is required. Run /Users/ppnk/om1_quadpedal/scripts/install_tts.sh first."
    exit 1
  fi

  if [ ! -d "$KOKORO_APP_DIR" ] || [ ! -f "$KOKORO_APP_DIR/pyproject.toml" ]; then
    log "Kokoro-FastAPI app not found at $KOKORO_APP_DIR"
    log "Run /Users/ppnk/om1_quadpedal/scripts/install_tts.sh first."
    exit 1
  fi

  if [ ! -d "$KOKORO_APP_DIR/.venv" ]; then
    log "Kokoro uv environment missing at $KOKORO_APP_DIR/.venv"
    log "Run /Users/ppnk/om1_quadpedal/scripts/install_tts.sh first."
    exit 1
  fi

  if [ ! -f "$KOKORO_MODEL_V1_DIR/config.json" ] || [ ! -f "$KOKORO_MODEL_V1_DIR/kokoro-v1_0.pth" ]; then
    log "Missing Kokoro model files in $KOKORO_MODEL_V1_DIR"
    log "Run /Users/ppnk/om1_quadpedal/scripts/install_tts.sh first."
    exit 1
  fi

  if [ ! -d "$KOKORO_VOICES_DIR" ]; then
    log "Missing voices directory: $KOKORO_VOICES_DIR"
    log "Run /Users/ppnk/om1_quadpedal/scripts/install_tts.sh first."
    exit 1
  fi
  if ! ls "$KOKORO_VOICES_DIR"/*.pt >/dev/null 2>&1; then
    log "No .pt voice files found in $KOKORO_VOICES_DIR"
    log "Run /Users/ppnk/om1_quadpedal/scripts/install_tts.sh first."
    exit 1
  fi
  if [ ! -f "$KOKORO_VOICES_DIR/${KOKORO_DEFAULT_VOICE}.pt" ]; then
    log "Default voice '$KOKORO_DEFAULT_VOICE' not found in $KOKORO_VOICES_DIR"
    log "Available voices:"
    ls -1 "$KOKORO_VOICES_DIR"/*.pt | xargs -n1 basename | sed 's/\.pt$//' | sed 's/^/  - /'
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

  if port_in_use "$KOKORO_PORT"; then
    log "Port $KOKORO_PORT is already in use. Refusing to start duplicate service."
    exit 1
  fi

  log "Starting Kokoro TTS on ${KOKORO_HOST}:${KOKORO_PORT} using uv (python $UV_PYTHON)..."
  log "Using default voice: ${KOKORO_DEFAULT_VOICE}"
  if [ "$DETACH" -eq 1 ]; then
    (
      cd "$KOKORO_APP_DIR"
      export USE_GPU="${USE_GPU:-false}"
      export DEVICE_TYPE="${DEVICE_TYPE:-cpu}"
      export MODEL_DIR="$KOKORO_MODEL_DIR"
      export VOICES_DIR="$KOKORO_VOICES_DIR"
      export DEFAULT_VOICE="$KOKORO_DEFAULT_VOICE"
      export WEB_PLAYER_PATH="$KOKORO_APP_DIR/web"
      export PYTHONPATH="$KOKORO_APP_DIR:$KOKORO_APP_DIR/api"

      if [ "$SAVE_LOG" -eq 1 ]; then
        nohup uv run --python "$UV_PYTHON" --no-sync \
          uvicorn api.src.main:app --host "$KOKORO_HOST" --port "$KOKORO_PORT" \
          >"$LOG_FILE" 2>&1 &
      else
        nohup uv run --python "$UV_PYTHON" --no-sync \
          uvicorn api.src.main:app --host "$KOKORO_HOST" --port "$KOKORO_PORT" \
          >/dev/null 2>&1 &
      fi
      echo "$!" > "$PID_FILE"
    )

    pid="$(cat "$PID_FILE")"
    sleep 3
    if ! pid_is_running "$pid"; then
      if [ "$SAVE_LOG" -eq 1 ] && [ -f "$LOG_FILE" ]; then
        log "Failed to start Kokoro TTS. See log: $LOG_FILE"
        tail -n 80 "$LOG_FILE" || true
      else
        log "Failed to start Kokoro TTS in detached mode."
      fi
      exit 1
    fi

    if command -v curl >/dev/null 2>&1; then
      health_ok=0
      for _ in $(seq 1 30); do
        if curl -fsS "http://${KOKORO_HOST}:${KOKORO_PORT}/health" >/dev/null 2>&1; then
          health_ok=1
          break
        fi
        sleep 1
      done

      if [ "$health_ok" -eq 0 ]; then
        if [ "$SAVE_LOG" -eq 1 ]; then
          log "Service started (pid=$pid), but health check did not become ready in 30s. Log: $LOG_FILE"
        else
          log "Service started (pid=$pid), but health check did not become ready in 30s."
        fi
        exit 0
      fi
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
    (
      cd "$KOKORO_APP_DIR"
      export USE_GPU="${USE_GPU:-false}"
      export DEVICE_TYPE="${DEVICE_TYPE:-cpu}"
      export MODEL_DIR="$KOKORO_MODEL_DIR"
      export VOICES_DIR="$KOKORO_VOICES_DIR"
      export DEFAULT_VOICE="$KOKORO_DEFAULT_VOICE"
      export WEB_PLAYER_PATH="$KOKORO_APP_DIR/web"
      export PYTHONPATH="$KOKORO_APP_DIR:$KOKORO_APP_DIR/api"
      uv run --python "$UV_PYTHON" --no-sync \
        uvicorn api.src.main:app --host "$KOKORO_HOST" --port "$KOKORO_PORT" \
        2>&1 | tee -a "$LOG_FILE"
    )
  else
    log "Running in foreground. Press Ctrl-C to stop."
    (
      cd "$KOKORO_APP_DIR"
      export USE_GPU="${USE_GPU:-false}"
      export DEVICE_TYPE="${DEVICE_TYPE:-cpu}"
      export MODEL_DIR="$KOKORO_MODEL_DIR"
      export VOICES_DIR="$KOKORO_VOICES_DIR"
      export DEFAULT_VOICE="$KOKORO_DEFAULT_VOICE"
      export WEB_PLAYER_PATH="$KOKORO_APP_DIR/web"
      export PYTHONPATH="$KOKORO_APP_DIR:$KOKORO_APP_DIR/api"
      uv run --python "$UV_PYTHON" --no-sync \
        uvicorn api.src.main:app --host "$KOKORO_HOST" --port "$KOKORO_PORT"
    )
  fi
}

main "$@"
