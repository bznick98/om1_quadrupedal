#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

LLAMA_DIR="${LLAMA_DIR:-$ROOT_DIR/services/llama.cpp}"
LLAMA_BUILD_DIR="$LLAMA_DIR/build"
LLAMA_MODEL_REPO="${LLAMA_MODEL_REPO:-lm-kit/qwen-3-0.6b-instruct-gguf}"
LLAMA_GGUF_FILE="${LLAMA_GGUF_FILE:-Qwen3-0.6B-Q4_K_M.gguf}"
LLAMA_MODEL_DIR="${LLAMA_MODEL_DIR:-$LLAMA_DIR/models/$LLAMA_MODEL_REPO}"
LLAMA_MODEL_PATH="$LLAMA_MODEL_DIR/$LLAMA_GGUF_FILE"
UV_PYTHON="${UV_PYTHON:-3.10}"

log() {
  printf '[install_llama] %s\n' "$1"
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
  for cmd in git cmake c++ curl; do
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
    brew install git cmake curl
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

ensure_python_runtime() {
  log "Ensuring Python $UV_PYTHON via uv..."
  uv python install "$UV_PYTHON"
}

install_llama_cpp() {
  mkdir -p "$(dirname "$LLAMA_DIR")"
  if [ ! -d "$LLAMA_DIR/.git" ]; then
    log "Cloning llama.cpp into $LLAMA_DIR..."
    git clone --depth 1 https://github.com/ggml-org/llama.cpp.git "$LLAMA_DIR"
  else
    log "Using existing llama.cpp checkout at $LLAMA_DIR."
  fi

  log "Building llama.cpp..."
  cmake -S "$LLAMA_DIR" -B "$LLAMA_BUILD_DIR" -DCMAKE_BUILD_TYPE=Release -DGGML_NATIVE=ON
  cmake --build "$LLAMA_BUILD_DIR" -j "$(jobs_count)"
}

download_model() {
  mkdir -p "$LLAMA_MODEL_DIR"
  if [ -f "$LLAMA_MODEL_PATH" ]; then
    log "Model already exists at $LLAMA_MODEL_PATH"
    return
  fi

  log "Downloading model $LLAMA_MODEL_REPO/$LLAMA_GGUF_FILE..."
  LLAMA_MODEL_REPO="$LLAMA_MODEL_REPO" \
  LLAMA_GGUF_FILE="$LLAMA_GGUF_FILE" \
  LLAMA_MODEL_DIR="$LLAMA_MODEL_DIR" \
  uv run --python "$UV_PYTHON" --with huggingface_hub python - <<'PY'
import os
from huggingface_hub import hf_hub_download

repo = os.environ["LLAMA_MODEL_REPO"]
filename = os.environ["LLAMA_GGUF_FILE"]
local_dir = os.environ["LLAMA_MODEL_DIR"]

hf_hub_download(
    repo_id=repo,
    filename=filename,
    local_dir=local_dir,
    local_dir_use_symlinks=False,
    resume_download=True,
)
print(f"Downloaded {repo}/{filename} -> {local_dir}")
PY
}

main() {
  log "Installing llama.cpp and model..."
  ensure_build_tools
  ensure_uv
  ensure_python_runtime
  install_llama_cpp
  download_model

  log "Done."
  cat <<EOF
[install_llama] Ready to serve:
  $LLAMA_BUILD_DIR/bin/llama-server -m "$LLAMA_MODEL_PATH" --host 0.0.0.0 --port 8080
EOF
}

main "$@"
