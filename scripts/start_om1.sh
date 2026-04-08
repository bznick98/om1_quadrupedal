#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

RUNTIME_PYTHON="${RUNTIME_PYTHON:-$ROOT_DIR/.venv_runtime/bin/python}"
CONFIG_PATH="${CONFIG_PATH:-$ROOT_DIR/agent_configs/robot_control.json5}"
LOG_LEVEL="${LOG_LEVEL:-INFO}"

ASR_URL="${ASR_URL:-http://127.0.0.1:8081}"
ASR_WS_HOST="${ASR_WS_HOST:-127.0.0.1}"
ASR_WS_PORT="${ASR_WS_PORT:-6790}"
ASR_TRANSCRIBE_PATH="${ASR_TRANSCRIBE_PATH:-/inference}"

SAVE_LOG=0
DETACH=0

RUN_DIR="$ROOT_DIR/services/run"
LOG_DIR="$ROOT_DIR/services/logs"
OM1_PID_FILE="$RUN_DIR/om1.pid"
ASR_GATEWAY_PID_FILE="$RUN_DIR/asr_gateway.pid"
OM1_LOG_FILE="$LOG_DIR/om1.log"
ASR_LOG_FILE="$LOG_DIR/asr_gateway.log"

log() {
  printf '[start_om1] %s\n' "$1"
}

usage() {
  cat <<'EOF'
Usage: start_om1.sh [--save-log] [--detach]

Options:
  --save-log   Save OM1/gateway logs under services/logs
  --detach     Run OM1 and local ASR gateway in background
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

cleanup_stale_pid() {
  local pid_file="$1"
  if [ -f "$pid_file" ]; then
    local pid
    pid="$(cat "$pid_file")"
    if pid_is_running "$pid"; then
      return 0
    fi
    rm -f "$pid_file"
  fi
  return 1
}

start_asr_gateway_detached() {
  if [ "$SAVE_LOG" -eq 1 ]; then
    nohup "$RUNTIME_PYTHON" "$ROOT_DIR/services/local_asr_gateway.py" \
      --asr-url "$ASR_URL" \
      --ws-host "$ASR_WS_HOST" \
      --ws-port "$ASR_WS_PORT" \
      --transcribe-path "$ASR_TRANSCRIBE_PATH" \
      --log-level "$LOG_LEVEL" \
      >"$ASR_LOG_FILE" 2>&1 &
  else
    nohup "$RUNTIME_PYTHON" "$ROOT_DIR/services/local_asr_gateway.py" \
      --asr-url "$ASR_URL" \
      --ws-host "$ASR_WS_HOST" \
      --ws-port "$ASR_WS_PORT" \
      --transcribe-path "$ASR_TRANSCRIBE_PATH" \
      --log-level "$LOG_LEVEL" \
      >/dev/null 2>&1 &
  fi
  echo "$!" > "$ASR_GATEWAY_PID_FILE"
}

start_asr_gateway_foreground_mode() {
  if [ "$SAVE_LOG" -eq 1 ]; then
    "$RUNTIME_PYTHON" "$ROOT_DIR/services/local_asr_gateway.py" \
      --asr-url "$ASR_URL" \
      --ws-host "$ASR_WS_HOST" \
      --ws-port "$ASR_WS_PORT" \
      --transcribe-path "$ASR_TRANSCRIBE_PATH" \
      --log-level "$LOG_LEVEL" \
      > >(tee -a "$ASR_LOG_FILE") 2> >(tee -a "$ASR_LOG_FILE" >&2) &
  else
    "$RUNTIME_PYTHON" "$ROOT_DIR/services/local_asr_gateway.py" \
      --asr-url "$ASR_URL" \
      --ws-host "$ASR_WS_HOST" \
      --ws-port "$ASR_WS_PORT" \
      --transcribe-path "$ASR_TRANSCRIBE_PATH" \
      --log-level "$LOG_LEVEL" &
  fi
  echo "$!" > "$ASR_GATEWAY_PID_FILE"
}

main() {
  parse_args "$@"

  "$ROOT_DIR/scripts/setup_runtime_env.sh"

  if [ ! -x "$RUNTIME_PYTHON" ]; then
    log "Missing runtime python: $RUNTIME_PYTHON"
    exit 1
  fi

  if [ ! -f "$CONFIG_PATH" ]; then
    log "Missing config: $CONFIG_PATH"
    exit 1
  fi

  mkdir -p "$RUN_DIR" "$LOG_DIR"

  if cleanup_stale_pid "$OM1_PID_FILE"; then
    log "OM1 already running (pid=$(cat "$OM1_PID_FILE"))."
    exit 0
  fi

  if cleanup_stale_pid "$ASR_GATEWAY_PID_FILE"; then
    log "ASR gateway already running (pid=$(cat "$ASR_GATEWAY_PID_FILE"))."
    exit 0
  fi

  if port_in_use "$ASR_WS_PORT"; then
    log "Port $ASR_WS_PORT is already in use. Refusing to start duplicate ASR gateway."
    exit 1
  fi

  if [ "$DETACH" -eq 1 ]; then
    log "Starting OM1 (detached)..."
    start_asr_gateway_detached
    sleep 1
    if ! pid_is_running "$(cat "$ASR_GATEWAY_PID_FILE")"; then
      log "Failed to start local ASR gateway."
      exit 1
    fi

    if [ "$SAVE_LOG" -eq 1 ]; then
      nohup "$RUNTIME_PYTHON" "$ROOT_DIR/scripts/run_robot_control.py" \
        --config "$CONFIG_PATH" \
        --log-level "$LOG_LEVEL" \
        >"$OM1_LOG_FILE" 2>&1 &
    else
      nohup "$RUNTIME_PYTHON" "$ROOT_DIR/scripts/run_robot_control.py" \
        --config "$CONFIG_PATH" \
        --log-level "$LOG_LEVEL" \
        >/dev/null 2>&1 &
    fi
    echo "$!" > "$OM1_PID_FILE"
    sleep 1
    if ! pid_is_running "$(cat "$OM1_PID_FILE")"; then
      log "Failed to start OM1 runtime."
      exit 1
    fi

    if [ "$SAVE_LOG" -eq 1 ]; then
      log "Started OM1 (pid=$(cat "$OM1_PID_FILE")) and ASR gateway (pid=$(cat "$ASR_GATEWAY_PID_FILE"))."
      log "Logs: $OM1_LOG_FILE , $ASR_LOG_FILE"
    else
      log "Started OM1 (pid=$(cat "$OM1_PID_FILE")) and ASR gateway (pid=$(cat "$ASR_GATEWAY_PID_FILE"))."
    fi
    return
  fi

  log "Running OM1 in foreground. Press Ctrl-C to stop."
  start_asr_gateway_foreground_mode

  cleanup() {
    if [ -f "$ASR_GATEWAY_PID_FILE" ]; then
      local asr_pid
      asr_pid="$(cat "$ASR_GATEWAY_PID_FILE")"
      if pid_is_running "$asr_pid"; then
        kill "$asr_pid" >/dev/null 2>&1 || true
      fi
      rm -f "$ASR_GATEWAY_PID_FILE"
    fi
    rm -f "$OM1_PID_FILE"
  }
  trap cleanup EXIT INT TERM

  if [ "$SAVE_LOG" -eq 1 ]; then
    "$RUNTIME_PYTHON" "$ROOT_DIR/scripts/run_robot_control.py" \
      --config "$CONFIG_PATH" \
      --log-level "$LOG_LEVEL" \
      2>&1 | tee -a "$OM1_LOG_FILE"
  else
    "$RUNTIME_PYTHON" "$ROOT_DIR/scripts/run_robot_control.py" \
      --config "$CONFIG_PATH" \
      --log-level "$LOG_LEVEL"
  fi
}

main "$@"
