#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

UV_PYTHON="${UV_PYTHON:-3.10}"
RUNTIME_VENV_DIR="${RUNTIME_VENV_DIR:-$ROOT_DIR/.venv_runtime}"
OM1_MODULES_REF="${OM1_MODULES_REF:-8502244d94e9592816f3cad9f3df61a903315b35}"

log() {
  printf '[setup_runtime_env] %s\n' "$1"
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

main() {
  ensure_uv

  if [ ! -d "$RUNTIME_VENV_DIR" ]; then
    log "Creating runtime venv at $RUNTIME_VENV_DIR (python $UV_PYTHON)..."
    uv venv --python "$UV_PYTHON" "$RUNTIME_VENV_DIR"
  fi

  local pybin="$RUNTIME_VENV_DIR/bin/python"

  log "Installing minimal runtime dependencies..."
  uv pip install --python "$pybin" \
    pydantic==2.11.7 \
    json5==0.10.0 \
    jsonschema==4.23.0 \
    openai==1.60.1 \
    python-dotenv==1.0.1 \
    aiohttp==3.13.3 \
    websockets==13.1 \
    requests==2.32.5 \
    typer==0.15.1

  log "Installing om1-modules (om1_speech/om1_utils)..."
  uv pip install --python "$pybin" \
    "om1-modules @ git+https://github.com/OpenMind/om1-modules.git@${OM1_MODULES_REF}"

  log "Runtime environment ready: $pybin"
}

main "$@"
