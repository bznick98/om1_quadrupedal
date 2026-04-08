# scripts

Developer scripts for setup, checks, and maintenance.

- `run_robot_control.py`: Python launcher that composes OM1 core + local `extensions/`.
- `start_om1.sh`: starts OM1 runtime (+ local ASR gateway). Foreground by default; use `--detach` for background.
- `setup_runtime_env.sh`: creates a lightweight runtime venv for OM1 wrapper execution
  without syncing the full OM1 dependency graph.
- `run_robot_control_local.sh`: compatibility wrapper that delegates to `start_om1.sh`.
- `start.sh` / `start_*.sh`: start local model services; pass `--save-log` to save logs.
  - `start_llama.sh` defaults to foreground (Ctrl-C to stop).
  - Use `start_llama.sh --detach` for background mode.
  - `start_whisper.sh` defaults to foreground; use `--detach` for background mode.
  - `start_tts.sh` defaults to foreground; use `--detach` for background mode.
  - `start.sh` starts all components (llama/whisper/tts/om1) in detached mode.
