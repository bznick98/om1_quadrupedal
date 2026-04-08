#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FORWARD_ARGS=()

usage() {
  cat <<'EOF'
Usage: start.sh [--save-log]

Options:
  --save-log   Stream service logs to console and append to files in services/logs
  -h, --help   Show this help message

Notes:
  start.sh starts services in detached mode.
EOF
}

parse_args() {
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --save-log)
        FORWARD_ARGS+=("$1")
        ;;
      -h|--help)
        usage
        exit 0
        ;;
      *)
        echo "[start] Unknown argument: $1" >&2
        usage
        exit 1
        ;;
    esac
    shift
  done
}

parse_args "$@"

echo "[start] Launching local OM1 services..."
"$SCRIPT_DIR/start_llama.sh" --detach "${FORWARD_ARGS[@]}"
"$SCRIPT_DIR/start_whisper.sh" --detach "${FORWARD_ARGS[@]}"
"$SCRIPT_DIR/start_tts.sh" --detach "${FORWARD_ARGS[@]}"
"$SCRIPT_DIR/start_om1.sh" --detach "${FORWARD_ARGS[@]}"

cat <<EOF
[start] All requested services were started.

[start] Endpoints:
  LLM (llama.cpp):   http://127.0.0.1:8080/v1
  ASR (whisper.cpp): http://127.0.0.1:8081
  TTS (Kokoro):      http://127.0.0.1:8880/v1
  OM1 runtime:       /Users/ppnk/om1_quadpedal/scripts/start_om1.sh
EOF
