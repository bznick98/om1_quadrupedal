import asyncio
import difflib
import json
import logging
import re
import time
from typing import Dict, List, Optional
from uuid import uuid4

from pydantic import Field

from inputs.base import Message, SensorConfig
from inputs.base.loop import FuserInput
from providers.asr_provider import ASRProvider
from providers.io_provider import IOProvider
from providers.sleep_ticker_provider import SleepTickerProvider


class WhisperASRSensorConfig(SensorConfig):
    """
    Configuration for local Whisper ASR input.

    This input streams microphone audio over WebSocket to a local ASR gateway,
    which then forwards to a local Whisper HTTP service.
    """

    api_key: Optional[str] = Field(default=None, description="Optional API key")
    rate: int = Field(default=16000, description="Sampling rate")
    chunk: int = Field(default=12144, description="Chunk size")
    base_url: str = Field(
        default="ws://127.0.0.1:6790",
        description="Local ASR gateway websocket URL",
    )
    language_code: str = Field(default="zh-CN", description="ASR language code")
    microphone_device_id: Optional[int] = Field(
        default=None,
        description="Microphone device ID",
    )
    microphone_name: Optional[str] = Field(default=None, description="Microphone name")
    remote_input: bool = Field(default=False, description="Use remote audio input")
    enable_tts_interrupt: bool = Field(
        default=True,
        description="Allow speech interruption during TTS playback",
    )
    min_words: int = Field(default=1, description="Minimum words for accepted ASR")
    descriptor_for_llm: str = Field(
        default="Voice",
        description="Input descriptor label exposed in LLM prompt",
    )
    publish_zenoh: bool = Field(
        default=False,
        description="Publish ASR transcripts to Zenoh topic om/asr/text",
    )
    suppress_tts_echo: bool = Field(
        default=True,
        description="Drop ASR text likely to be echo from recent TTS playback",
    )
    tts_echo_window_sec: float = Field(
        default=4.0,
        description="Suppression window after TTS output timestamp",
    )
    tts_echo_similarity_threshold: float = Field(
        default=0.72,
        description="Normalized similarity threshold for echo suppression",
    )


class WhisperASRInput(FuserInput[WhisperASRSensorConfig, Optional[str]]):
    """Local Whisper Automatic Speech Recognition (ASR) input handler."""

    def __init__(self, config: WhisperASRSensorConfig):
        super().__init__(config)

        self.messages: List[str] = []
        self.descriptor_for_LLM = self.config.descriptor_for_llm
        self.io_provider = IOProvider()

        self.message_buffer: asyncio.Queue[str] = asyncio.Queue()

        self.asr: ASRProvider = ASRProvider(
            rate=self.config.rate,
            chunk=self.config.chunk,
            ws_url=self.config.base_url,
            device_id=self.config.microphone_device_id,
            microphone_name=self.config.microphone_name,
            language_code=self.config.language_code,
            remote_input=self.config.remote_input,
            enable_tts_interrupt=self.config.enable_tts_interrupt,
        )
        self.asr.start()
        self.asr.register_message_callback(self._handle_asr_message)

        self.global_sleep_ticker_provider = SleepTickerProvider()

        self.asr_topic = "om/asr/text"
        self.session = None
        self.asr_publisher = None
        self._asr_msg_cls = None
        self._prepare_header = None

        if self.config.publish_zenoh:
            try:
                from zenoh_msgs import ASRText, open_zenoh_session, prepare_header

                self.session = open_zenoh_session()
                self.asr_publisher = self.session.declare_publisher(self.asr_topic)
                self._asr_msg_cls = ASRText
                self._prepare_header = prepare_header
                logging.info("Zenoh ASR publisher initialized on topic 'om/asr/text'")
            except Exception as e:
                logging.warning(f"Could not initialize Zenoh for ASR broadcast: {e}")
                self.session = None
                self.asr_publisher = None

    def _handle_asr_message(self, raw_message: str):
        """Process incoming ASR websocket messages from local gateway."""
        try:
            json_message: Dict = json.loads(raw_message)
            asr_reply = None
            if "asr_reply" in json_message:
                asr_reply = json_message["asr_reply"]
            elif "text" in json_message:
                asr_reply = json_message["text"]

            if isinstance(asr_reply, str):
                normalized_reply = self._extract_latest_utterance(asr_reply)
                if len(normalized_reply.split()) < self.config.min_words:
                    return
                if self._is_recent_tts_echo(normalized_reply):
                    logging.info("Suppressed Whisper ASR echo: %s", normalized_reply)
                    return
                self.message_buffer.put_nowait(normalized_reply)
                logging.info("Detected Whisper ASR message: %s", normalized_reply)
        except json.JSONDecodeError:
            pass

    @staticmethod
    def _extract_latest_utterance(asr_reply: str) -> str:
        # Some local Whisper servers return multi-line partial+final text in one payload.
        # Keep the latest non-empty line to represent current user intent.
        lines = [line.strip() for line in re.split(r"[\r\n]+", asr_reply) if line.strip()]
        if not lines:
            return asr_reply.strip()
        return lines[-1]

    @staticmethod
    def _normalize_text(value: str) -> str:
        value = value.lower()
        value = re.sub(r"\s+", " ", value).strip()
        value = re.sub(r"[^\w\u4e00-\u9fff]+", "", value)
        return value

    def _is_recent_tts_echo(self, asr_reply: str) -> bool:
        if not self.config.suppress_tts_echo:
            return False

        tts_meta = self.io_provider.get_dynamic_variable("last_tts_output")
        if not isinstance(tts_meta, dict):
            return False

        last_tts_text = str(tts_meta.get("text", "")).strip()
        last_tts_ts = tts_meta.get("timestamp")
        if not last_tts_text or not isinstance(last_tts_ts, (int, float)):
            return False

        age = time.time() - float(last_tts_ts)
        if age < 0 or age > self.config.tts_echo_window_sec:
            return False

        asr_norm = self._normalize_text(asr_reply)
        tts_norm = self._normalize_text(last_tts_text)
        if not asr_norm or not tts_norm:
            return False

        if asr_norm == tts_norm or asr_norm in tts_norm or tts_norm in asr_norm:
            return True

        similarity = difflib.SequenceMatcher(None, asr_norm, tts_norm).ratio()
        if similarity >= self.config.tts_echo_similarity_threshold:
            return True

        return False

    async def _poll(self) -> Optional[str]:
        try:
            return self.message_buffer.get_nowait()
        except asyncio.QueueEmpty:
            await asyncio.sleep(0.01)
            return None

    async def _raw_to_text(self, raw_input: Optional[str]) -> Optional[Message]:
        if raw_input is None:
            return None

        return Message(timestamp=time.time(), message=raw_input)

    async def raw_to_text(self, raw_input: Optional[str]):
        pending_message = await self._raw_to_text(raw_input)
        if pending_message is None:
            if len(self.messages) != 0:
                self.global_sleep_ticker_provider.skip_sleep = True

        if pending_message is not None:
            if len(self.messages) == 0:
                self.messages.append(pending_message.message)
            else:
                # Keep latest ASR hypothesis for this tick to avoid intent dilution.
                self.messages[-1] = pending_message.message

    def formatted_latest_buffer(self) -> Optional[str]:
        if len(self.messages) == 0:
            return None

        result = f"""
INPUT: {self.descriptor_for_LLM}
// START
{self.messages[-1]}
// END
"""

        self.io_provider.add_input(
            self.descriptor_for_LLM,
            self.messages[-1],
            time.time(),
        )
        self.io_provider.add_mode_transition_input(self.messages[-1])

        if self.asr_publisher:
            try:
                asr_msg = self._asr_msg_cls(
                    header=self._prepare_header(str(uuid4())),
                    text=self.messages[-1],
                )
                self.asr_publisher.put(asr_msg.serialize())
            except Exception as e:
                logging.warning(f"Failed to publish ASR to Zenoh: {e}")

        self.messages = []
        return result

    def stop(self):
        if self.asr:
            self.asr.stop()

        if self.session:
            self.session.close()
            logging.info("Whisper ASR Zenoh session closed")
