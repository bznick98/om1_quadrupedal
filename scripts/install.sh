#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

echo "[install] Starting OM1 local service install..."
"$SCRIPT_DIR/install_llama.sh"
"$SCRIPT_DIR/install_whisper.sh"
"$SCRIPT_DIR/install_tts.sh"
echo "[install] All services and models are installed."
