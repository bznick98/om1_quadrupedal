# om1_quadpedal

Wrapper repository for OpenMind OM1.

This repo keeps upstream OM1 as a submodule and puts all project-specific logic in wrapper-owned folders.

## Structure
- `om1/` upstream OM1 submodule
- `agent_configs/` local agent config files
- `services/` local service code
- `extensions/` OM1 extension modules (custom inputs/actions/connectors without editing upstream)
- `scripts/` helper scripts
- `docs/` project docs

## Why `extensions/` and `scripts/`
- `extensions/` is required because OM1 discovers input/action classes by Python module paths (`actions.*`, `inputs.*`). We extend OM1 by adding our modules to those package paths at runtime, without editing `om1/`.
- `scripts/run_robot_control.py` is the launcher entrypoint that wires OM1 + local extensions + config. Keeping it in `scripts/` avoids an extra top-level `runtime/` folder.

## Local robot control stack
- `agent_configs/robot_control.json5`: OM1 config targeting local endpoints
  - LLM: `http://127.0.0.1:8080/v1`
  - ASR gateway input (WS): `ws://127.0.0.1:6790` -> local ASR HTTP `http://127.0.0.1:8081`
  - TTS: `http://127.0.0.1:8880/v1`
- `services/local_asr_gateway.py`: bridges OM1 ASR websocket stream to local Whisper HTTP endpoint
- `extensions/actions/tessa_response/...`: unified structured-output action
- `extensions/inputs/plugins/whisper_asr.py`: custom `WhisperASRInput` plugin
  - speaks `assistant_say` via Kokoro
  - writes `robot_cmd` events to JSONL sink
- `scripts/run_robot_control.py`: launcher that wires OM1 + local extensions

## Run
```bash
/Users/ppnk/om1_quadpedal/scripts/start_om1.sh
```

The run script bootstraps a lightweight runtime venv (`.venv_runtime`) to avoid
syncing OM1's full optional dependency set.

Start everything in detached mode:
```bash
/Users/ppnk/om1_quadpedal/scripts/start.sh
```

This writes structured command events to:
- `/Users/ppnk/om1_quadpedal/services/run/robot_cmd_events.jsonl`
