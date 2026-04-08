#!/usr/bin/env python3
"""Launch OM1 with local extensions and robot_control config."""

import argparse
import ast
import asyncio
import json
import logging
import multiprocessing as mp
import re
import sys
import time
import typing as T
from pathlib import Path

import dotenv
import json5

ROOT = Path(__file__).resolve().parents[1]
EXTENSIONS_DIR = ROOT / "extensions"
OM1_SRC = ROOT / "om1" / "src"
EXT_ACTIONS = EXTENSIONS_DIR / "actions"
EXT_INPUTS = EXTENSIONS_DIR / "inputs"
EXT_INPUT_PLUGINS = EXT_INPUTS / "plugins"

# Keep OM1 core packages primary; project extensions are additive.
sys.path.insert(0, str(OM1_SRC))
sys.path.insert(1, str(EXTENSIONS_DIR))

import actions  # noqa: E402
import inputs  # noqa: E402
import inputs.plugins  # noqa: E402

# Add local action modules without replacing OM1 core `actions` package.
if str(EXT_ACTIONS) not in actions.__path__:
    actions.__path__.append(str(EXT_ACTIONS))

# Add local input modules without replacing OM1 core `inputs` package.
if str(EXT_INPUTS) not in inputs.__path__:
    inputs.__path__.append(str(EXT_INPUTS))
if str(EXT_INPUT_PLUGINS) not in inputs.plugins.__path__:
    inputs.plugins.__path__.append(str(EXT_INPUT_PLUGINS))

# Extend OM1's input plugin class discovery to scan local extension inputs.
_orig_find_module_with_class = inputs.find_module_with_class


def _find_module_with_class_with_ext(class_name: str):
    module_name = _orig_find_module_with_class(class_name)
    if module_name is not None:
        return module_name

    if not EXT_INPUT_PLUGINS.exists():
        return None

    pattern = rf"^class\s+{re.escape(class_name)}\s*\([^)]*FuserInput[^)]*\)\s*:"
    for plugin_file in sorted(EXT_INPUT_PLUGINS.glob("*.py")):
        try:
            content = plugin_file.read_text(encoding="utf-8")
        except Exception:
            continue
        if re.search(pattern, content, re.MULTILINE):
            return plugin_file.stem
    return None


inputs.find_module_with_class = _find_module_with_class_with_ext

from runtime.config import load_mode_config  # noqa: E402
from runtime.cortex import ModeCortexRuntime  # noqa: E402
from runtime.logging import setup_logging  # noqa: E402
from llm.output_model import Action, CortexOutputModel  # noqa: E402
from llm.plugins.openai_llm import OpenAILLM  # noqa: E402
from providers.avatar_llm_state_provider import AvatarLLMState  # noqa: E402
from providers.io_provider import IOProvider  # noqa: E402
from providers.llm_history_manager import LLMHistoryManager  # noqa: E402


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Run local robot_control OM1 runtime")
    parser.add_argument(
        "--config",
        default=str(ROOT / "agent_configs" / "robot_control.json5"),
        help="Absolute or relative path to JSON5 config",
    )
    parser.add_argument("--log-level", default="INFO")
    parser.add_argument("--log-to-file", action="store_true")
    parser.add_argument("--hot-reload", action="store_true")
    parser.add_argument("--check-interval", type=float, default=30.0)
    return parser.parse_args()


def _safe_json(data: T.Any) -> str:
    try:
        return json.dumps(data, ensure_ascii=False)
    except Exception:
        return str(data)


def _serialize_message_raw(message: T.Any) -> dict:
    tool_calls = []
    for tool_call in list(getattr(message, "tool_calls", []) or []):
        fn = getattr(tool_call, "function", None)
        tool_calls.append(
            {
                "id": getattr(tool_call, "id", None),
                "name": getattr(fn, "name", None),
                "arguments": getattr(fn, "arguments", None),
            }
        )
    return {
        "content": getattr(message, "content", None),
        "tool_calls": tool_calls,
    }


def _extract_available_inputs(prompt: str) -> str:
    marker_inputs = "AVAILABLE INPUTS:"
    marker_actions = "AVAILABLE ACTIONS:"
    if marker_inputs not in prompt or marker_actions not in prompt:
        return ""
    after_inputs = prompt.split(marker_inputs, 1)[1]
    return after_inputs.split(marker_actions, 1)[0]


def _extract_latest_voice_input(available_inputs: str) -> T.Optional[str]:
    matches = re.findall(
        r"INPUT:\s*Voice\s*// START\s*(.*?)\s*// END",
        available_inputs,
        flags=re.DOTALL,
    )
    if not matches:
        return None
    latest = matches[-1].strip()
    return latest or None


def _strip_code_fences(text: str) -> str:
    value = text.strip()
    if value.startswith("```") and value.endswith("```"):
        lines = value.splitlines()
        if len(lines) >= 3:
            return "\n".join(lines[1:-1]).strip()
    return value


def _repair_common_payload_shape(text: str) -> str:
    repaired = re.sub(
        r"\}\s*,\s*(['\"]robot_cmd['\"]\s*:)",
        r", \1",
        text,
        count=1,
        flags=re.DOTALL,
    )
    open_braces = repaired.count("{")
    close_braces = repaired.count("}")
    if open_braces > close_braces:
        repaired += "}" * (open_braces - close_braces)
    return repaired


def _parse_structured_content(raw: T.Optional[str], depth: int = 0) -> T.Optional[dict]:
    if raw is None or depth > 2:
        return None

    text = _strip_code_fences(raw)
    if text.strip().lower() in {"", "null", "none"}:
        return {}

    candidates = [text, _repair_common_payload_shape(text)]
    for candidate in candidates:
        for parser in (json.loads, json5.loads, ast.literal_eval):
            try:
                parsed = parser(candidate)
            except Exception:
                continue

            if not isinstance(parsed, dict):
                continue

            if set(parsed.keys()) == {"action"} and isinstance(parsed.get("action"), str):
                nested = _parse_structured_content(parsed["action"], depth=depth + 1)
                if isinstance(nested, dict):
                    return nested

            if parsed == {}:
                return {}
            if "assistant_say" in parsed or "robot_cmd" in parsed:
                return parsed

    normalized = text.replace('\\"', '"').replace("\\'", "'")
    say_match = re.search(
        r"assistant_say['\"]?\s*[:=]\s*(.+?)(?:(?:[,|]\s*)?robot_cmd['\"]?\s*[:=]|$)",
        normalized,
        flags=re.DOTALL,
    )
    cmd_match = re.search(r"robot_cmd['\"]?\s*[:=]\s*(.+)$", normalized, flags=re.DOTALL)
    if not say_match and not cmd_match:
        return None

    assistant_say = ""
    if say_match:
        assistant_say = say_match.group(1).strip().strip(",")
        if assistant_say and assistant_say[0] in {"'", '"'} and assistant_say[-1] == assistant_say[0]:
            assistant_say = assistant_say[1:-1]

    robot_cmd = None
    if cmd_match:
        cmd_text = cmd_match.group(1).strip().strip(",")
        if cmd_text and cmd_text.lower() not in {"null", "none"}:
            for parser in (json.loads, json5.loads, ast.literal_eval):
                try:
                    maybe = parser(cmd_text)
                    if isinstance(maybe, dict):
                        robot_cmd = maybe
                        break
                except Exception:
                    continue

    return {"assistant_say": assistant_say.strip(), "robot_cmd": robot_cmd}


def _build_tessa_action_from_content(content: T.Optional[str]) -> T.Optional[Action]:
    parsed = _parse_structured_content(content)
    if parsed is None or parsed == {}:
        return None

    if "assistant_say" not in parsed or "robot_cmd" not in parsed:
        return None

    if not isinstance(parsed.get("assistant_say"), str):
        return None
    robot_cmd = parsed.get("robot_cmd")
    if robot_cmd is not None and not isinstance(robot_cmd, dict):
        return None

    payload = json.dumps(parsed, ensure_ascii=False)
    value = json.dumps({"action": payload}, ensure_ascii=False)
    return Action(type="tessa_response", value=value)


def _install_runtime_instrumentation() -> None:
    if not getattr(LLMHistoryManager, "_tessa_summary_disabled", False):

        async def _no_summary_llm_call(self: LLMHistoryManager, messages: T.List[T.Any]):
            target_length = self.config.history_length
            if target_length is None or target_length <= 0:
                return
            if len(messages) <= target_length:
                return

            excess = len(messages) - target_length
            del messages[:excess]
            logging.info(
                "[ITER %d] Summary LLM call disabled; trimmed %d history messages (history_length=%d)",
                IOProvider().tick_counter,
                excess,
                target_length,
            )

        LLMHistoryManager.start_summary_task = _no_summary_llm_call
        LLMHistoryManager._tessa_summary_disabled = True

    if not getattr(OpenAILLM, "_tessa_ask_instrumented", False):

        async def _ask_with_iteration_trace(
            self: OpenAILLM,
            prompt: str,
            messages: T.Optional[T.List[T.Dict[str, str]]] = None,
        ) -> T.Optional[CortexOutputModel]:
            if messages is None:
                messages = []

            io_provider = IOProvider()
            tick = io_provider.tick_counter

            available_inputs = _extract_available_inputs(prompt)
            has_voice_input = "INPUT: Voice" in available_inputs
            if not has_voice_input:
                logging.info(
                    "[ITER %d] Skipping LLM request: no fresh Voice input in AVAILABLE INPUTS",
                    tick,
                )
                return None

            voice_text = _extract_latest_voice_input(available_inputs)
            if voice_text:
                logging.info("[ITER %d] ASR detected: %s", tick, voice_text)
            else:
                logging.info("[ITER %d] ASR detected: <unparsed Voice block>", tick)

            request_counts: dict = getattr(self, "_request_counts_by_tick", {})
            request_counts = {
                t: c for t, c in request_counts.items() if t >= max(0, tick - 5)
            }
            request_counts[tick] = request_counts.get(tick, 0) + 1
            self._request_counts_by_tick = request_counts

            if request_counts[tick] > 1:
                logging.error(
                    "[ITER %d] Duplicate LLM ask blocked (request #%d in same iteration)",
                    tick,
                    request_counts[tick],
                )
                return None

            logging.info("[ITER %d] Fused request:\n%s", tick, prompt)
            logging.info("[ITER %d] History messages: %s", tick, _safe_json(messages))

            try:
                self.io_provider.llm_start_time = time.time()
                self.io_provider.set_llm_prompt(prompt)

                formatted_messages = [
                    {"role": msg.get("role", "user"), "content": msg.get("content", "")}
                    for msg in messages
                ]
                formatted_messages.append({"role": "user", "content": prompt})
                request_payload = {
                    "model": self._config.model or "gpt-5",
                    "messages": formatted_messages,
                    "timeout": self._config.timeout,
                    "tools_enabled": False,
                }
                logging.info(
                    "[ITER %d] LLM request payload: %s",
                    tick,
                    _safe_json(request_payload),
                )

                response = await self._client.chat.completions.create(
                    model=self._config.model or "gpt-5",
                    messages=T.cast(T.Any, formatted_messages),
                    timeout=self._config.timeout,
                )

                if not response.choices:
                    logging.warning("[ITER %d] LLM returned empty choices", tick)
                    return None

                message = response.choices[0].message
                self.io_provider.llm_end_time = time.time()
                logging.info(
                    "[ITER %d] LLM raw output: %s",
                    tick,
                    _safe_json(_serialize_message_raw(message)),
                )

                structured_action = _build_tessa_action_from_content(message.content)
                if structured_action is not None:
                    parsed_actions = [
                        {"type": structured_action.type, "value": structured_action.value}
                    ]
                    logging.info(
                        "[ITER %d] Parsed output actions: %s",
                        tick,
                        _safe_json(parsed_actions),
                    )
                    return CortexOutputModel(actions=[structured_action])

                logging.info("[ITER %d] Parsed output actions: []", tick)
                return None
            except Exception as exc:
                logging.error("[ITER %d] OpenAI ask failed: %s", tick, exc)
                return None

        OpenAILLM.ask = AvatarLLMState.trigger_thinking()(
            LLMHistoryManager.update_history()(_ask_with_iteration_trace)
        )
        OpenAILLM._tessa_ask_instrumented = True

    if not getattr(ModeCortexRuntime, "_tessa_tick_logging_instrumented", False):
        original_tick = ModeCortexRuntime._tick

        async def _tick_with_iteration_logging(self: ModeCortexRuntime) -> None:
            tick_before = self.io_provider.tick_counter
            logging.info("[ITER %d] START", tick_before + 1)
            try:
                await original_tick(self)
            finally:
                tick_after = self.io_provider.tick_counter
                if tick_after <= tick_before:
                    logging.info("[ITER %d] END (no-op)", tick_before + 1)
                    return

                logging.info("[ITER %d] END", tick_after)

        ModeCortexRuntime._tick = _tick_with_iteration_logging
        ModeCortexRuntime._tessa_tick_logging_instrumented = True


def main() -> None:
    args = parse_args()

    if mp.get_start_method(allow_none=True) != "spawn":
        mp.set_start_method("spawn")

    dotenv.load_dotenv(ROOT / ".env")
    dotenv.load_dotenv(ROOT / "om1" / ".env")

    config_path = Path(args.config).expanduser().resolve()
    if not config_path.exists():
        raise FileNotFoundError(f"Config not found: {config_path}")

    config_name = config_path.stem
    setup_logging(config_name, args.log_level, args.log_to_file)
    _install_runtime_instrumentation()

    mode_config = load_mode_config(config_name=config_name, mode_source_path=str(config_path))
    runtime = ModeCortexRuntime(
        mode_config,
        config_name,
        hot_reload=args.hot_reload,
        check_interval=args.check_interval,
    )
    asyncio.run(runtime.run())


if __name__ == "__main__":
    main()
