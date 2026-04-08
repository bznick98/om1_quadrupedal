import ast
import json
import logging
import re
import time
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Dict, Optional

import json5
from pydantic import Field

from actions.base import ActionConfig, ActionConnector
from actions.tessa_response.interface import TessaResponseInput
from providers.kokoro_tts_provider import KokoroTTSProvider
from providers.io_provider import IOProvider
from tessa.structured_output import (
    StructuredOutputError,
    fallback_message,
    validate_structured_response,
)


class TessaStructuredSinkConfig(ActionConfig):
    """Configuration for unified TTS + structured sink connector."""

    kokoro_base_url: str = Field(default="http://127.0.0.1:8880/v1")
    kokoro_voice_id: str = Field(default="af_bella")
    kokoro_voice_id_zh: str = Field(default="zf_xiaobei")
    kokoro_model_id: str = Field(default="kokoro")
    kokoro_output_format: str = Field(default="pcm")
    kokoro_rate: int = Field(default=24000)
    auto_language_voice: bool = Field(default=True)

    output_sink: str = Field(default="file")  # file | stdout | both | none
    output_file: str = Field(default="./services/run/robot_cmd_events.jsonl")
    schema_enforced: bool = Field(default=True)
    emit_null_robot_cmd: bool = Field(default=False)


class TessaStructuredSinkConnector(
    ActionConnector[TessaStructuredSinkConfig, TessaResponseInput]
):
    """
    Execute unified `tessa_response` action.

    - Speaks `assistant_say` via Kokoro.
    - Persists `robot_cmd` into a local sink for downstream integration.
    """

    def __init__(self, config: TessaStructuredSinkConfig):
        super().__init__(config)
        self.io_provider = IOProvider()

        sink_mode = self.config.output_sink.lower().strip()
        if sink_mode not in {"file", "stdout", "both", "none"}:
            raise ValueError(
                f"Invalid output_sink='{self.config.output_sink}'. Use file/stdout/both/none"
            )

        self._sink_mode = sink_mode
        self._output_file = Path(self.config.output_file).expanduser()
        if sink_mode in {"file", "both"}:
            self._output_file.parent.mkdir(parents=True, exist_ok=True)

        self.tts = KokoroTTSProvider(
            url=self.config.kokoro_base_url,
            voice_id=self.config.kokoro_voice_id,
            model_id=self.config.kokoro_model_id,
            output_format=self.config.kokoro_output_format,
            rate=self.config.kokoro_rate,
            enable_tts_interrupt=False,
        )
        self.tts.start()
        self.tts.configure(
            url=self.config.kokoro_base_url,
            voice_id=self.config.kokoro_voice_id,
            model_id=self.config.kokoro_model_id,
            output_format=self.config.kokoro_output_format,
            rate=self.config.kokoro_rate,
            enable_tts_interrupt=False,
        )
        self._active_voice_id = self.config.kokoro_voice_id
        self._active_lang_code = "a"
        self._set_kokoro_lang_code(self._active_lang_code)

    @staticmethod
    def _strip_code_fences(text: str) -> str:
        value = text.strip()
        if value.startswith("```") and value.endswith("```"):
            lines = value.splitlines()
            if len(lines) >= 3:
                return "\n".join(lines[1:-1]).strip()
        return value

    @staticmethod
    def _repair_common_payload_shape(text: str) -> str:
        """
        Repair common malformed tool payloads produced by local LLMs.

        Example repaired:
            {"assistant_say":"hi"}, "robot_cmd": null
        ->
            {"assistant_say":"hi", "robot_cmd": null}
        """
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

    @classmethod
    def _parse_robot_cmd_fragment(cls, fragment: str) -> Optional[Dict[str, Any]]:
        value = fragment.strip().strip(",")
        if not value:
            return None
        if value.lower().startswith("null"):
            return None
        if value[0] in {"'", '"'} and value[-1] == value[0]:
            value = value[1:-1]
        if value.count("{") > value.count("}"):
            value += "}" * (value.count("{") - value.count("}"))

        for parser in (json.loads, json5.loads, ast.literal_eval):
            try:
                parsed = parser(value)
                if isinstance(parsed, dict):
                    return parsed
            except Exception:
                continue
        return None

    @classmethod
    def _extract_loose_fields(cls, text: str) -> Optional[Dict[str, Any]]:
        normalized = text.replace('\\"', '"').replace("\\'", "'")

        say_match = re.search(
            r"assistant_say['\"]?\s*[:=]\s*(.+?)(?:(?:[,|]\s*)?robot_cmd['\"]?\s*[:=]|$)",
            normalized,
            flags=re.DOTALL,
        )
        cmd_match = re.search(
            r"robot_cmd['\"]?\s*[:=]\s*(.+)$",
            normalized,
            flags=re.DOTALL,
        )
        if not say_match and not cmd_match:
            return None

        assistant_say = ""
        if say_match:
            assistant_say = say_match.group(1).strip().strip(",")
            if assistant_say and assistant_say[0] in {"'", '"'} and assistant_say[-1] == assistant_say[0]:
                assistant_say = assistant_say[1:-1]
            assistant_say = assistant_say.strip()

        robot_cmd = None
        if cmd_match:
            robot_cmd = cls._parse_robot_cmd_fragment(cmd_match.group(1))

        return {
            "assistant_say": assistant_say,
            "robot_cmd": robot_cmd,
        }

    @classmethod
    def _coerce_to_object(cls, raw: Any) -> Dict[str, Any]:
        if isinstance(raw, dict):
            return raw

        if not isinstance(raw, str):
            raise StructuredOutputError("action payload must be JSON string or object")

        text = cls._strip_code_fences(raw)
        if text.strip().lower() in {"", "null", "none"}:
            return {}
        candidates = [text, cls._repair_common_payload_shape(text)]

        for candidate in candidates:
            for parser in (json.loads, json5.loads, ast.literal_eval):
                try:
                    parsed = parser(candidate)
                    if isinstance(parsed, dict):
                        return parsed
                except Exception:
                    continue

        extracted = cls._extract_loose_fields(text)
        if extracted is not None:
            return extracted

        raise StructuredOutputError("failed to parse action payload as object")

    def _write_event(self, event: Dict[str, Any]) -> None:
        line = json.dumps(event, ensure_ascii=False)

        if self._sink_mode in {"stdout", "both"}:
            print(line)

        if self._sink_mode in {"file", "both"}:
            with self._output_file.open("a", encoding="utf-8") as f:
                f.write(line + "\n")

    def _speak(self, text: str) -> None:
        sentence = text.strip()
        if not sentence:
            return

        voice_id = self.config.kokoro_voice_id
        lang_code = "a"
        if self.config.auto_language_voice and re.search(r"[\u4e00-\u9fff]", sentence):
            voice_id = self.config.kokoro_voice_id_zh
            lang_code = "z"

        # AudioOutputLiveStream uses provider-level tts_voice, not per-message voice_id.
        # Reconfigure provider when voice changes so playback actually switches voice.
        if voice_id != self._active_voice_id:
            self.tts.configure(
                url=self.config.kokoro_base_url,
                voice_id=voice_id,
                model_id=self.config.kokoro_model_id,
                output_format=self.config.kokoro_output_format,
                rate=self.config.kokoro_rate,
                enable_tts_interrupt=False,
            )
            self._active_voice_id = voice_id
            logging.info("Switched Kokoro provider voice to: %s", voice_id)
            self._set_kokoro_lang_code(lang_code)
            self._active_lang_code = lang_code

        if lang_code != self._active_lang_code:
            self._set_kokoro_lang_code(lang_code)
            self._active_lang_code = lang_code

        pending = {
            "text": sentence,
            "voice_id": voice_id,
            "model_id": self.config.kokoro_model_id,
            "output_format": self.config.kokoro_output_format,
        }
        self.io_provider.add_dynamic_variable(
            "last_tts_output",
            {
                "text": sentence,
                "voice_id": voice_id,
                "timestamp": time.time(),
            },
        )
        logging.info(
            "[ITER %d] TTS voice selected: %s lang_code=%s (text=%s)",
            self.io_provider.tick_counter,
            voice_id,
            lang_code,
            sentence,
        )
        self.tts.add_pending_message(pending)

    def _set_kokoro_lang_code(self, lang_code: str) -> None:
        try:
            audio_stream = getattr(self.tts, "_audio_stream", None)
            if audio_stream is None:
                return
            audio_stream._extra_body = {"lang_code": lang_code}
            logging.info("Configured Kokoro lang_code hint: %s", lang_code)
        except Exception as exc:
            logging.warning("Failed to set Kokoro lang_code hint: %s", exc)

    async def connect(self, output_interface: TessaResponseInput) -> None:
        tick = self.io_provider.tick_counter
        raw_payload = output_interface.action
        logging.info("[ITER %d] tessa_response raw payload: %s", tick, raw_payload)

        try:
            parsed = self._coerce_to_object(raw_payload)
            # Treat empty object as explicit no-op (no TTS, no robot command event).
            if parsed == {}:
                logging.info("[ITER %d] Parsed tessa_response: {}", tick)
                return
            validated = validate_structured_response(parsed)
        except StructuredOutputError as exc:
            logging.warning("Invalid structured response: %s", exc)
            if self.config.schema_enforced:
                fallback = fallback_message(str(raw_payload))
                self._speak(fallback)
                self._write_event(
                    {
                        "timestamp": datetime.now(timezone.utc).isoformat(),
                        "type": "schema_error",
                        "error": str(exc),
                        "raw": str(raw_payload),
                    }
                )
                return

            validated = {
                "assistant_say": str(raw_payload),
                "robot_cmd": None,
            }

        assistant_say: str = validated["assistant_say"]
        robot_cmd: Optional[Dict[str, Any]] = validated["robot_cmd"]

        logging.info(
            "[ITER %d] Parsed tessa_response assistant_say=%s robot_cmd=%s",
            tick,
            assistant_say,
            json.dumps(robot_cmd, ensure_ascii=False),
        )

        self._speak(assistant_say)

        if robot_cmd is None and not self.config.emit_null_robot_cmd:
            return

        self._write_event(
            {
                "timestamp": datetime.now(timezone.utc).isoformat(),
                "type": "robot_cmd",
                "assistant_say": assistant_say,
                "robot_cmd": robot_cmd,
            }
        )
