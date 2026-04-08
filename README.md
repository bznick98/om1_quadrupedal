# om1_quadpedal

Wrapper repository for OpenMind OM1.

This repo keeps upstream OM1 as a submodule and puts all project-specific logic in wrapper-owned folders.

## What this project is

This project is a local-first voice-control wrapper around the OpenMind `OM1` runtime for a quadruped robot assistant named Tessa. It turns spoken user input into two outputs in one pass:
- `assistant_say`: natural-language speech that is played back to the user
- `robot_cmd`: a structured command object that can later be connected to robot control or AVR-style downstream executors

The goal is to keep upstream OM1 unmodified while adding a practical local interaction stack around it:
- speech recognition for microphone input
- a local LLM for bilingual reasoning and command extraction
- text-to-speech for spoken replies
- a deterministic structured-output contract for future robot execution

In practice, this repository is the integration layer that wires those pieces together, adds the custom OM1 extensions, and defines the runtime contract for local robot control experiments.

## What the project does

At a high level, the runtime loop is:
1. Capture spoken input from the operator.
2. Transcribe it locally with Whisper.
3. Feed the transcript into OM1 as `INPUT: Voice`.
4. Ask a local LLM to produce a structured response with both user-facing speech and machine-facing robot intent.
5. Speak the reply through Kokoro TTS.
6. Persist the structured robot command to a local sink for inspection and future control integration.

This means the repository is not just a model-serving bundle. It is an orchestration and contract layer that makes OM1, ASR, LLM, and TTS work together as one robot interaction pipeline.

## What comes from existing packages, tools, and models

The stack is intentionally mixed: some parts are reused directly from upstream/open-source projects, and some parts are specific to this wrapper repo.

### Existing packages / tools / models
- `om1/`: upstream OpenMind OM1 runtime and its core orchestration framework
- `services/llama.cpp/`: local LLM server used through an OpenAI-compatible API
- `services/whisper.cpp/`: local ASR server used for speech-to-text
- `services/kokoro/`: Kokoro FastAPI app and model assets for text-to-speech
- default local model assets:
  - LLM: Qwen GGUF served by `llama.cpp`
  - ASR: Whisper model plus Silero VAD served by `whisper.cpp`
  - TTS: Kokoro v1.0 voices and model files

### Wrapper-owned project components
- `agent_configs/robot_control.json5`: runtime contract, prompt rules, local endpoints, and action wiring
- `scripts/run_robot_control.py`: OM1 launcher that injects wrapper extensions without modifying upstream OM1
- `services/local_asr_gateway.py`: websocket-to-HTTP adapter between OM1-style ASR flow and local Whisper service
- `extensions/inputs/plugins/whisper_asr.py`: custom OM1 input plugin for local voice input
- `extensions/actions/tessa_response/...`: custom structured-output action and connector
- `services/run/robot_cmd_events.jsonl`: local sink for structured command output

### Why that split matters
- Upstream tools and models handle inference: ASR, LLM serving, and TTS.
- OM1 provides the agent runtime and prompt/action loop.
- This wrapper repo provides the integration logic, structured response contract, and local robot-control workflow.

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

## High-level process

```mermaid
flowchart LR
    user["Operator<br/>voice input"] --> mic["Microphone audio"]
    mic --> asr_input["OM1 input layer<br/>WhisperASRInput"]
    asr_input --> gateway["Local ASR gateway<br/>services/local_asr_gateway.py<br/>WS adapter"]
    gateway --> whisper["ASR service<br/>whisper.cpp server"]
    whisper --> transcript["Transcript"]
    transcript --> om1["OM1 runtime<br/>upstream core + wrapper launcher"]
    config["robot_control.json5<br/>prompt rules, endpoints,<br/>voices, sink settings"] --> om1
    om1 --> llm["LLM service<br/>llama.cpp OpenAI-compatible API"]
    llm --> structured["Structured response<br/>{ assistant_say, robot_cmd }"]
    structured --> action["Wrapper action connector<br/>tessa_response / kokoro_structured_sink"]
    action --> tts["TTS service<br/>Kokoro FastAPI"]
    action --> sink["Robot command sink<br/>JSONL / stdout"]
    tts --> audio["Spoken reply"]
    audio --> user
    sink --> downstream["Future robot bridge / AVR / control integration"]
```

## Component interactions
- `scripts/start.sh` launches four local processes: `llama.cpp`, `whisper.cpp`, Kokoro TTS, and the OM1 runtime plus the local ASR websocket gateway.
- `agent_configs/robot_control.json5` is the contract point between OM1 and the wrapper stack. It sets the local endpoints, the bilingual system prompt, the structured-output action, the Kokoro voices, and the `robot_cmd` sink path.
- `extensions/inputs/plugins/whisper_asr.py` captures mic audio through OM1's input loop, forwards it to the local websocket gateway, and injects the resulting transcript into OM1 as `INPUT: Voice`.
- `services/local_asr_gateway.py` adapts OM1's websocket-style ASR flow to the local Whisper HTTP server, so OM1 can stay unchanged while ASR runs locally.
- OM1 sends the current prompt context to the local `llama.cpp` server and expects a structured payload with exactly two top-level keys: `assistant_say` and `robot_cmd`.
- `extensions/actions/tessa_response/connector/kokoro_structured_sink.py` validates that payload, speaks `assistant_say` through Kokoro, and persists non-null `robot_cmd` events for downstream robot integration.

## Models and tools used

| Layer | Tool / service | Default local endpoint | Default model / asset |
| --- | --- | --- | --- |
| Orchestration | OpenMind `OM1` runtime | local process | upstream OM1 core plus wrapper extensions |
| Config | `agent_configs/robot_control.json5` | n/a | bilingual prompt contract and structured-output rules |
| ASR adapter | `services/local_asr_gateway.py` | `ws://127.0.0.1:6790` | websocket-to-HTTP adapter |
| Speech recognition | `whisper.cpp` server | `http://127.0.0.1:8081` | `ggml-base.bin` plus `ggml-silero-v6.2.0.bin` VAD |
| LLM serving | `llama.cpp` server | `http://127.0.0.1:8080/v1` | startup default is `Qwen3-0.6B-Q4_K_M.gguf`; OM1 model label is configurable via `LOCAL_LLM_MODEL` |
| Response action | `tessa_response` + `kokoro_structured_sink` | in-process OM1 action | schema validation for `{ assistant_say, robot_cmd }` |
| Text-to-speech | Kokoro FastAPI | `http://127.0.0.1:8880/v1` | Kokoro v1.0 with default voices `af_bella` and `zf_xiaobei` |
| Command output | JSONL sink | `./services/run/robot_cmd_events.jsonl` | structured `robot_cmd` events for future robot control |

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
