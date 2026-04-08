#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

WHISPER_DIR="${WHISPER_DIR:-$ROOT_DIR/services/whisper.cpp}"
WHISPER_BUILD_DIR="$WHISPER_DIR/build"
WHISPER_MODELS_DIR="${WHISPER_MODELS_DIR:-$WHISPER_DIR/models}"
WHISPER_MODEL_PATH="$WHISPER_MODELS_DIR/ggml-base.bin"
WHISPER_VAD_PATH="$WHISPER_MODELS_DIR/ggml-silero-v6.2.0.bin"

log() {
  printf '[install_whisper] %s\n' "$1"
}

jobs_count() {
  if command -v nproc >/dev/null 2>&1; then
    nproc
    return
  fi

  if command -v sysctl >/dev/null 2>&1; then
    sysctl -n hw.logicalcpu
    return
  fi

  echo 4
}

ensure_build_tools() {
  local missing=()
  for cmd in git cmake c++ curl bash; do
    if ! command -v "$cmd" >/dev/null 2>&1; then
      missing+=("$cmd")
    fi
  done

  if [ "${#missing[@]}" -eq 0 ]; then
    return
  fi

  log "Missing required tools: ${missing[*]}"
  if command -v brew >/dev/null 2>&1; then
    log "Installing dependencies with Homebrew..."
    brew install git cmake
    return
  fi

  if command -v apt-get >/dev/null 2>&1; then
    log "Installing dependencies with apt-get..."
    sudo apt-get update
    sudo apt-get install -y git cmake build-essential curl
    return
  fi

  log "Please install required tools manually: git, cmake, c++ compiler, curl."
  exit 1
}

install_whisper_cpp() {
  mkdir -p "$(dirname "$WHISPER_DIR")"
  if [ ! -d "$WHISPER_DIR/.git" ]; then
    log "Cloning whisper.cpp into $WHISPER_DIR..."
    git clone --depth 1 https://github.com/ggml-org/whisper.cpp.git "$WHISPER_DIR"
  else
    log "Using existing whisper.cpp checkout at $WHISPER_DIR."
  fi

  log "Building whisper.cpp..."
  cmake -S "$WHISPER_DIR" -B "$WHISPER_BUILD_DIR" -DCMAKE_BUILD_TYPE=Release -DWHISPER_SDL2=OFF
  cmake --build "$WHISPER_BUILD_DIR" -j "$(jobs_count)"
}

download_models() {
  mkdir -p "$WHISPER_MODELS_DIR"
  if [ ! -f "$WHISPER_MODEL_PATH" ]; then
    log "Downloading Whisper base model..."
    bash "$WHISPER_DIR/models/download-ggml-model.sh" base "$WHISPER_MODELS_DIR"
  else
    log "Model already exists: $WHISPER_MODEL_PATH"
  fi

  if [ ! -f "$WHISPER_VAD_PATH" ]; then
    log "Downloading Whisper VAD model..."
    bash "$WHISPER_DIR/models/download-vad-model.sh" silero-v6.2.0 "$WHISPER_MODELS_DIR"
  else
    log "VAD model already exists: $WHISPER_VAD_PATH"
  fi
}

main() {
  log "Installing whisper.cpp and models..."
  ensure_build_tools
  install_whisper_cpp
  download_models

  log "Done."
  cat <<EOF
[install_whisper] Ready to serve:
  $WHISPER_BUILD_DIR/bin/whisper-server --host 0.0.0.0 --port 8081 -m "$WHISPER_MODEL_PATH" --vad --vad-model "$WHISPER_VAD_PATH"
EOF
}

main "$@"
