#!/usr/bin/env python3
"""
Local ASR gateway for OM1.

Bridges OM1's ASR WebSocket streaming protocol to a local Whisper-style HTTP endpoint.

OM1 client input:
- WebSocket messages containing JSON: {"audio": "<base64>", "rate": 16000, "language_code": "zh-CN"}

Gateway output back to OM1:
- WebSocket JSON: {"asr_reply": "..."}
"""

import argparse
import asyncio
import base64
import contextlib
import io
import json
import logging
import wave
from dataclasses import dataclass, field
from time import monotonic
from typing import Any, Dict, Optional

import aiohttp
import websockets
from websockets.server import WebSocketServerProtocol


@dataclass
class SessionState:
    rate: int = 16000
    language_code: str = "zh"
    chunk_counter: int = 0
    buffer: bytearray = field(default_factory=bytearray)
    last_chunk_at: float = field(default_factory=monotonic)
    last_emitted_text: str = ""
    lock: asyncio.Lock = field(default_factory=asyncio.Lock)


class LocalASRGateway:
    def __init__(
        self,
        asr_url: str,
        ws_host: str = "127.0.0.1",
        ws_port: int = 6790,
        transcribe_path: str = "/inference",
        model: str = "whisper-1",
        flush_chunks: int = 12,
        flush_idle_seconds: float = 0.8,
        request_timeout: float = 30.0,
    ) -> None:
        self.ws_host = ws_host
        self.ws_port = ws_port
        self.asr_url = asr_url.rstrip("/")
        self.transcribe_path = transcribe_path
        self.model = model
        self.flush_chunks = flush_chunks
        self.flush_idle_seconds = flush_idle_seconds
        self.request_timeout = request_timeout

        self._http: Optional[aiohttp.ClientSession] = None

    async def _ensure_http(self) -> aiohttp.ClientSession:
        if self._http is None or self._http.closed:
            timeout = aiohttp.ClientTimeout(total=self.request_timeout)
            self._http = aiohttp.ClientSession(timeout=timeout)
        return self._http

    @staticmethod
    def _pcm_to_wav_bytes(pcm_bytes: bytes, sample_rate: int) -> bytes:
        out = io.BytesIO()
        with wave.open(out, "wb") as wav_file:
            wav_file.setnchannels(1)
            wav_file.setsampwidth(2)  # 16-bit PCM
            wav_file.setframerate(sample_rate)
            wav_file.writeframes(pcm_bytes)
        return out.getvalue()

    @staticmethod
    def _extract_text(payload: Any) -> str:
        if isinstance(payload, str):
            return payload.strip()

        if isinstance(payload, dict):
            for key in (
                "text",
                "transcript",
                "asr_reply",
                "result",
                "output",
                "message",
            ):
                value = payload.get(key)
                if isinstance(value, str) and value.strip():
                    return value.strip()

            data = payload.get("data")
            if data is not None:
                nested = LocalASRGateway._extract_text(data)
                if nested:
                    return nested

            results = payload.get("results")
            if isinstance(results, list):
                for item in results:
                    nested = LocalASRGateway._extract_text(item)
                    if nested:
                        return nested

        return ""

    async def _transcribe_openai_style(
        self,
        wav_bytes: bytes,
        language_code: str,
    ) -> str:
        url = f"{self.asr_url}{self.transcribe_path}"
        http = await self._ensure_http()

        form = aiohttp.FormData()
        form.add_field(
            "file",
            wav_bytes,
            filename="audio.wav",
            content_type="audio/wav",
        )
        form.add_field("model", self.model)
        if language_code:
            form.add_field("language", language_code.split("-")[0])

        async with http.post(url, data=form) as resp:
            body = await resp.text()
            if resp.status >= 400:
                raise RuntimeError(f"ASR HTTP {resp.status}: {body[:300]}")

            try:
                payload = json.loads(body)
            except json.JSONDecodeError:
                return body.strip()

            return self._extract_text(payload)

    async def _transcribe_fallback_json(
        self,
        pcm_bytes: bytes,
        sample_rate: int,
        language_code: str,
    ) -> str:
        http = await self._ensure_http()

        base64_audio = base64.b64encode(pcm_bytes).decode("utf-8")
        candidates = ["/asr", "/transcribe", "/inference"]

        payload = {
            "audio": base64_audio,
            "rate": sample_rate,
            "sample_rate": sample_rate,
            "language": language_code,
            "language_code": language_code,
        }

        for path in candidates:
            url = f"{self.asr_url}{path}"
            try:
                async with http.post(url, json=payload) as resp:
                    if resp.status >= 400:
                        continue
                    try:
                        body = await resp.json(content_type=None)
                    except Exception:
                        body = await resp.text()
                    text = self._extract_text(body)
                    if text:
                        return text
            except Exception:
                continue

        return ""

    async def _transcribe(
        self,
        pcm_bytes: bytes,
        sample_rate: int,
        language_code: str,
    ) -> str:
        wav_bytes = self._pcm_to_wav_bytes(pcm_bytes, sample_rate)

        try:
            return await self._transcribe_openai_style(wav_bytes, language_code)
        except Exception as exc:
            logging.warning("OpenAI-style ASR request failed: %s", exc)
            return await self._transcribe_fallback_json(
                pcm_bytes,
                sample_rate,
                language_code,
            )

    async def _flush_session(
        self,
        ws: WebSocketServerProtocol,
        state: SessionState,
    ) -> None:
        async with state.lock:
            if not state.buffer:
                return

            pcm_bytes = bytes(state.buffer)
            state.buffer.clear()
            state.chunk_counter = 0

        text = await self._transcribe(pcm_bytes, state.rate, state.language_code)
        if not text:
            return

        if text == state.last_emitted_text:
            return

        state.last_emitted_text = text
        message = json.dumps({"asr_reply": text}, ensure_ascii=False)
        await ws.send(message)
        logging.info("ASR -> OM1: %s", text)

    async def _idle_flush_loop(
        self,
        ws: WebSocketServerProtocol,
        state: SessionState,
    ) -> None:
        try:
            while True:
                await asyncio.sleep(0.2)
                idle_for = monotonic() - state.last_chunk_at
                if state.buffer and idle_for >= self.flush_idle_seconds:
                    await self._flush_session(ws, state)
        except asyncio.CancelledError:
            return

    async def _handle_ws(self, ws: WebSocketServerProtocol) -> None:
        state = SessionState()
        logging.info("ASR gateway client connected")

        idle_task = asyncio.create_task(self._idle_flush_loop(ws, state))
        try:
            async for raw_message in ws:
                if isinstance(raw_message, bytes):
                    try:
                        raw_message = raw_message.decode("utf-8")
                    except Exception:
                        continue

                try:
                    payload: Dict[str, Any] = json.loads(raw_message)
                except Exception:
                    continue

                audio_b64 = payload.get("audio")
                if not isinstance(audio_b64, str):
                    continue

                try:
                    chunk = base64.b64decode(audio_b64)
                except Exception:
                    continue

                state.rate = int(payload.get("rate", state.rate) or state.rate)
                state.language_code = str(
                    payload.get("language_code", state.language_code)
                )

                state.buffer.extend(chunk)
                state.chunk_counter += 1
                state.last_chunk_at = monotonic()

                if state.chunk_counter >= self.flush_chunks:
                    await self._flush_session(ws, state)

        except websockets.ConnectionClosed:
            logging.info("ASR gateway client disconnected")
        finally:
            idle_task.cancel()
            await self._flush_session(ws, state)
            with contextlib.suppress(Exception):
                await idle_task

    async def run(self) -> None:
        logging.info(
            "Starting local ASR gateway ws://%s:%s -> %s%s",
            self.ws_host,
            self.ws_port,
            self.asr_url,
            self.transcribe_path,
        )
        async with websockets.serve(self._handle_ws, self.ws_host, self.ws_port):
            await asyncio.Future()

    async def close(self) -> None:
        if self._http and not self._http.closed:
            await self._http.close()


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Run local ASR gateway for OM1")
    parser.add_argument("--asr-url", default="http://127.0.0.1:8081")
    parser.add_argument("--ws-host", default="127.0.0.1")
    parser.add_argument("--ws-port", type=int, default=6790)
    parser.add_argument("--transcribe-path", default="/inference")
    parser.add_argument("--model", default="whisper-1")
    parser.add_argument("--flush-chunks", type=int, default=12)
    parser.add_argument("--flush-idle-seconds", type=float, default=0.8)
    parser.add_argument("--request-timeout", type=float, default=30.0)
    parser.add_argument("--log-level", default="INFO")
    return parser.parse_args()


async def _main() -> None:
    args = parse_args()
    logging.basicConfig(
        level=getattr(logging, args.log_level.upper(), logging.INFO),
        format="%(asctime)s %(levelname)s %(message)s",
    )

    gateway = LocalASRGateway(
        asr_url=args.asr_url,
        ws_host=args.ws_host,
        ws_port=args.ws_port,
        transcribe_path=args.transcribe_path,
        model=args.model,
        flush_chunks=args.flush_chunks,
        flush_idle_seconds=args.flush_idle_seconds,
        request_timeout=args.request_timeout,
    )

    try:
        await gateway.run()
    finally:
        await gateway.close()


if __name__ == "__main__":
    asyncio.run(_main())
