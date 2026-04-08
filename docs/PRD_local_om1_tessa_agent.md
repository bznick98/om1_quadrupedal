# PRD: Local OM1 Voice Agent (Tessa) with Structured Output

## 1. Overview
Build a local-first OM1 agent for a quadruped robot (Tessa) that:
1. Receives user voice commands through local ASR (Whisper).
2. Sends normalized prompt context to a local LLM (llama.cpp deployment).
3. Produces one structured response containing:
   - `assistant_say`: natural-language response for TTS playback.
   - `robot_cmd`: flat JSON command object (`null` when no action intent exists).
4. Speaks `assistant_say` through local Kokoro TTS.
5. Emits `robot_cmd` locally (stdout/log/file) for inspection and future robot integration.

The upstream OM1 repo remains unmodified (kept as submodule); all extensions live in this wrapper repository.

## 2. Goals
1. Fully local inference path for ASR, LLM, and TTS.
2. Deterministic structured response contract (`assistant_say` + `robot_cmd`).
3. Bilingual voice interaction behavior (Chinese/English) based on input language.
4. Keep OM1 upstream code pure while enabling custom extensions/services in wrapper repo.

## 3. Non-Goals
1. ROS2 command bridge integration in phase 1.
2. Full autonomy stack design (SLAM/planning/perception beyond voice command control).
3. Robot low-level safety controller implementation.

## 4. User Stories
1. As an operator, I can speak Chinese or English and receive response speech in the same language.
2. As an operator, casual chat yields spoken response with `robot_cmd: null`.
3. As a developer, I can inspect deterministic `robot_cmd` payloads from local logs/files.
4. As a maintainer, I can upgrade upstream OM1 independently of local custom services.

## 5. Functional Requirements

### FR-1 Input Gating
- Only treat voice text as actionable when prompt includes `INPUT: Voice`.
- If no `INPUT: Voice`, output is logically `{}` (no dispatched response action).

### FR-2 Structured Response Contract
- For voice input, model output must always map to:
  - `assistant_say` (string)
  - `robot_cmd` (object or `null`)
- `robot_cmd` must be `null` when user did not request robot action.

### FR-3 Command Schema Rules
- `robot_cmd` object must be flat JSON.
- Keys lowercase.
- Include only user-explicit fields (no hallucinated parameters).
- Required when `robot_cmd != null`:
  - `intent` (enum)
  - `action` (enum/string constrained by intent)

### FR-4 Language Behavior
- `assistant_say` language must match user speech language.
- Chinese output should use Chinese numeral expression where natural.

### FR-5 Execution Routing
- `assistant_say` -> Kokoro TTS.
- `robot_cmd` -> local sink (stdout/log/file) with schema validation.

### FR-6 Local Deployments
- ASR: locally deployed Whisper service.
- LLM: locally deployed llama.cpp server (OpenAI-compatible endpoint).
- TTS: locally deployed Kokoro endpoint.

## 6. Architecture (Phase-1 Target)

### 6.1 Components
1. `OM1 Runtime` (from submodule).
2. `Whisper ASR Gateway` (wrapper service): presents OM1-compatible ASR websocket contract.
3. `llama.cpp Server` (wrapper-managed local service).
4. `Kokoro TTS Service` (local).
5. `Tessa Response Action Connector` (wrapper extension): validates structured output, routes TTS + local robot_cmd sink.

### 6.2 Data Flow
1. Mic audio -> Whisper Gateway -> transcript.
2. OM1 input plugin packages transcript as `INPUT: Voice` context.
3. OM1 calls llama.cpp via OpenAI-compatible API.
4. LLM emits one tool/action call carrying canonical response JSON.
5. Connector validates schema:
   - send `assistant_say` to Kokoro.
   - write `robot_cmd` (if non-null) to configured local sink.

## 7. Canonical Response Schema

### 7.1 Top-Level Response
```json
{
  "assistant_say": "string",
  "robot_cmd": null | {
    "intent": "move|gesture|attitude|navigation|task|map|chat|interrupt|update_priority",
    "action": "string",
    "value": 0.0,
    "location_name": "string",
    "target_name": "string",
    "condition_trigger": "string",
    "condition_action": "string",
    "priority": "low|normal|high|urgent",
    "map_name": "string"
  }
}
```

### 7.2 Intent/Action Governance (from provided prompt)
- `move`: `forward/backward/left/right/turn_left/turn_right/stop/east/west/south/north`
- `gesture`: `stand_up/lie_down/passive/jump/front_jump/backflip/shake_hand/two_leg_stand/two_leg_move`
- `attitude`: `height/roll/pitch/yaw` (正数=高/左/上, 负数=低/右/下)
- `navigation`: `go_to/follow_me/return_base`
- `task`: `search/patrol/inspect/track` (+ optional condition fields)
- `map`: `save/delete/list`
- `chat/interrupt/update_priority`

## 8. Prompt Contract (System)
Use these fields in OM1 config:
- `system_prompt_base`: provided Chinese base rules.
- `system_governance`: provided intent taxonomy/rules.
- `system_prompt_examples`: provided bilingual examples.

## 9. Agent JSON5 Design Target
Design target config path: `/Users/ppnk/om1_quadpedal/agent_configs/robot_control.json5`

Key choices:
1. `agent_inputs`: `RivaASRInput` (pointed to local Whisper gateway websocket).
2. `cortex_llm.type`: `OpenAILLM` with local llama.cpp `base_url` and local model.
3. `agent_actions`: single custom action `tessa_response` to keep response atomic (`assistant_say` + `robot_cmd`).

## 10. Validation Requirements
1. Reject non-JSON or non-object payloads from LLM action arguments.
2. Enforce top-level keys exactly `assistant_say` and `robot_cmd`.
3. Enforce `robot_cmd` is `null` or flat object with allowed keys.
4. On schema failure:
   - do not emit `robot_cmd`;
   - generate fallback TTS reply indicating command could not be parsed.
5. Local sink must timestamp and persist each valid `robot_cmd` event.

## 11. Performance Targets (Phase 1)
1. ASR final transcript latency: <= 1200 ms after speech end.
2. LLM response latency: <= 2500 ms (median on target hardware/model).
3. TTS first audio chunk latency: <= 700 ms after `assistant_say` ready.
4. End-to-end perceived response: <= 4.5 s median.

## 12. Milestones
1. M1: Contracts frozen
   - Finalize response schema and local sink contract.
2. M2: Local service readiness
   - Whisper gateway, llama.cpp server, Kokoro service runnable.
3. M3: OM1 config + custom response connector
   - Load agent config and validate roundtrip with scripted prompts.
4. M4: Stability and guardrails
   - Add schema violation handling, retry behavior, and logs.

## 13. Acceptance Criteria
1. No voice input cycle produces no response action (equivalent to `{}`).
2. Chinese chat input -> Chinese `assistant_say`, `robot_cmd: null`.
3. English chat input -> English `assistant_say`, `robot_cmd: null`.
4. Movement command input (e.g. "向前走两米") -> valid `robot_cmd` with `intent: move`, `action: forward`, `value: 2.0`.
5. Complex task input (A区搜索可疑人员,发现就驱离) -> valid `task` command with condition fields.
6. Gesture input ("用两条腿走") -> `intent: gesture`, `action: two_leg_move`.
7. Invalid model output does not create a `robot_cmd` sink event.

## 14. Risks and Mitigations
1. llama.cpp tool-call incompatibility
   - Mitigation: use model/build with tool support; fallback to JSON-mode parsing in connector.
2. Whisper gateway protocol mismatch
   - Mitigation: strict adapter tests against OM1 ASR input expectations.
3. Over-generation of command fields
   - Mitigation: schema validator drops unknown keys; prompt reinforces "only explicit fields".
4. Upstream OM1 upgrade breaks extension loading
   - Mitigation: wrapper integration tests pinned to submodule commit and CI contract tests.

## 15. Open Decisions
1. Local sink format: JSONL file vs console-only.
2. Whether to store `robot_cmd: null` turns in sink for analytics.
3. Exact Kokoro voice profile(s) for Chinese vs English.
