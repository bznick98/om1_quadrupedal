#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

KOKORO_DIR="${KOKORO_DIR:-$ROOT_DIR/services/kokoro}"
KOKORO_APP_DIR="${KOKORO_APP_DIR:-$KOKORO_DIR/Kokoro-FastAPI}"
KOKORO_FASTAPI_REPO="${KOKORO_FASTAPI_REPO:-https://github.com/remsky/Kokoro-FastAPI.git}"
KOKORO_FASTAPI_REF="${KOKORO_FASTAPI_REF:-}"
KOKORO_MODEL_REPO="${KOKORO_MODEL_REPO:-hexgrad/Kokoro-82M}"
KOKORO_MODEL_DIR="${KOKORO_MODEL_DIR:-$KOKORO_DIR/models/$KOKORO_MODEL_REPO}"
KOKORO_MODEL_V1_DIR="${KOKORO_MODEL_V1_DIR:-$KOKORO_MODEL_DIR/v1_0}"
KOKORO_VOICES_DIR="${KOKORO_VOICES_DIR:-$KOKORO_DIR/voices/v1_0}"
KOKORO_VOICE_FILES="${KOKORO_VOICE_FILES:-af_bella.pt,am_michael.pt,zf_xiaobei.pt,zm_yunxi.pt}"
KOKORO_PORT="${KOKORO_PORT:-8880}"
UV_PYTHON="${UV_PYTHON:-3.10}"

log() {
  printf '[install_tts] %s\n' "$1"
}

ensure_base_tools() {
  local missing=()
  for cmd in git curl; do
    if ! command -v "$cmd" >/dev/null 2>&1; then
      missing+=("$cmd")
    fi
  done

  if [ "${#missing[@]}" -eq 0 ]; then
    return
  fi

  log "Missing tools: ${missing[*]}"
  if command -v brew >/dev/null 2>&1; then
    brew install git curl
    return
  fi

  if command -v apt-get >/dev/null 2>&1; then
    sudo apt-get update
    sudo apt-get install -y git curl
    return
  fi

  log "Please install required tools manually: git, curl."
  exit 1
}

ensure_uv() {
  if command -v uv >/dev/null 2>&1; then
    return
  fi

  if command -v brew >/dev/null 2>&1; then
    log "Installing uv with Homebrew..."
    brew install uv
    return
  fi

  log "Installing uv with official installer..."
  curl -LsSf https://astral.sh/uv/install.sh | sh
  export PATH="$HOME/.local/bin:$PATH"

  if ! command -v uv >/dev/null 2>&1; then
    log "uv installation failed."
    exit 1
  fi
}

install_python_runtime() {
  log "Ensuring Python $UV_PYTHON via uv..."
  uv python install "$UV_PYTHON"
}

install_kokoro_fastapi() {
  mkdir -p "$KOKORO_DIR"
  if [ ! -d "$KOKORO_APP_DIR/.git" ]; then
    log "Cloning Kokoro-FastAPI into $KOKORO_APP_DIR..."
    git clone --depth 1 "$KOKORO_FASTAPI_REPO" "$KOKORO_APP_DIR"
  else
    log "Using existing Kokoro-FastAPI checkout at $KOKORO_APP_DIR."
  fi

  if [ -n "$KOKORO_FASTAPI_REF" ]; then
    log "Checking out Kokoro-FastAPI ref: $KOKORO_FASTAPI_REF"
    git -C "$KOKORO_APP_DIR" fetch --depth 1 origin "$KOKORO_FASTAPI_REF" || true
    git -C "$KOKORO_APP_DIR" checkout "$KOKORO_FASTAPI_REF"
  fi

  log "Installing Kokoro-FastAPI dependencies with uv (python $UV_PYTHON)..."
  if (
    cd "$KOKORO_APP_DIR"
    uv sync --python "$UV_PYTHON" --extra cpu
  ); then
    return
  fi

  log "Default sync failed. Retrying with lowest-direct resolution (Cargo lock compatibility workaround)..."
  (
    cd "$KOKORO_APP_DIR"
    uv sync --python "$UV_PYTHON" --extra cpu --resolution lowest-direct
  )
}

download_kokoro_assets() {
  mkdir -p "$KOKORO_MODEL_V1_DIR" "$KOKORO_VOICES_DIR"
  log "Downloading Kokoro model and bilingual voices from $KOKORO_MODEL_REPO..."
  KOKORO_MODEL_REPO="$KOKORO_MODEL_REPO" \
  KOKORO_MODEL_V1_DIR="$KOKORO_MODEL_V1_DIR" \
  KOKORO_VOICES_DIR="$KOKORO_VOICES_DIR" \
  KOKORO_VOICE_FILES="$KOKORO_VOICE_FILES" \
  uv run --python "$UV_PYTHON" --with huggingface_hub python - <<'PY'
import os
import shutil
from huggingface_hub import hf_hub_download

repo = os.environ["KOKORO_MODEL_REPO"]
model_dir = os.environ["KOKORO_MODEL_V1_DIR"]
voices_dir = os.environ["KOKORO_VOICES_DIR"]
voice_files = [
    item.strip() for item in os.environ["KOKORO_VOICE_FILES"].split(",") if item.strip()
]

for file_name in ("config.json", "kokoro-v1_0.pth"):
    hf_hub_download(
        repo_id=repo,
        filename=file_name,
        local_dir=model_dir,
        local_dir_use_symlinks=False,
        resume_download=True,
    )
    print(f"Downloaded {repo}/{file_name} -> {model_dir}")

for voice_file in voice_files:
    voice_path = voice_file if voice_file.startswith("voices/") else f"voices/{voice_file}"
    downloaded = hf_hub_download(
        repo_id=repo,
        filename=voice_path,
        local_dir=model_dir,
        local_dir_use_symlinks=False,
        resume_download=True,
    )
    target = os.path.join(voices_dir, os.path.basename(voice_path))
    os.makedirs(os.path.dirname(target), exist_ok=True)
    if os.path.abspath(downloaded) != os.path.abspath(target):
        shutil.copy2(downloaded, target)
    print(f"Downloaded {repo}/{voice_path} -> {target}")
PY
}

print_help() {
  cat <<EOF
[install_tts] Local uv runtime is ready.
  Kokoro app:    $KOKORO_APP_DIR
  Model base:    $KOKORO_MODEL_DIR
  Model file:    $KOKORO_MODEL_V1_DIR/kokoro-v1_0.pth
  Voices dir:    $KOKORO_VOICES_DIR
  Python runtime: $UV_PYTHON (managed by uv)

[install_tts] Start TTS service:
  /Users/ppnk/om1_quadpedal/scripts/start_tts.sh

[install_tts] Endpoint:
  http://127.0.0.1:$KOKORO_PORT/v1
EOF
}

main() {
  log "Installing Kokoro bilingual TTS with local uv runtime..."
  ensure_base_tools
  ensure_uv
  install_python_runtime
  install_kokoro_fastapi
  download_kokoro_assets
  log "Done."
  print_help
}

main "$@"
