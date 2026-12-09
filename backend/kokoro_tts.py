"""Optional Kokoro TTS integration for Twilio <Play>, with safe fallback."""
from __future__ import annotations

import os
import uuid
from pathlib import Path

import requests

from .config import DATA_DIR

AUDIO_DIR = DATA_DIR / "audio"

KOKORO_VOICES: list[dict[str, str]] = [
    {"id": "af_heart", "label": "Heart (US Female)"},
    {"id": "af_alloy", "label": "Alloy (US Female)"},
    {"id": "af_aoede", "label": "Aoede (US Female)"},
    {"id": "af_bella", "label": "Bella (US Female)"},
    {"id": "af_jessica", "label": "Jessica (US Female)"},
    {"id": "af_kore", "label": "Kore (US Female)"},
    {"id": "af_nicole", "label": "Nicole (US Female)"},
    {"id": "af_nova", "label": "Nova (US Female)"},
    {"id": "af_river", "label": "River (US Female)"},
    {"id": "af_sarah", "label": "Sarah (US Female)"},
    {"id": "af_sky", "label": "Sky (US Female)"},
    {"id": "am_adam", "label": "Adam (US Male)"},
    {"id": "am_echo", "label": "Echo (US Male)"},
    {"id": "am_eric", "label": "Eric (US Male)"},
    {"id": "am_fenrir", "label": "Fenrir (US Male)"},
    {"id": "am_liam", "label": "Liam (US Male)"},
    {"id": "am_michael", "label": "Michael (US Male)"},
    {"id": "am_onyx", "label": "Onyx (US Male)"},
    {"id": "am_puck", "label": "Puck (US Male)"},
    {"id": "bf_alice", "label": "Alice (UK Female)"},
    {"id": "bf_emma", "label": "Emma (UK Female)"},
    {"id": "bf_isabella", "label": "Isabella (UK Female)"},
    {"id": "bf_lily", "label": "Lily (UK Female)"},
    {"id": "bm_daniel", "label": "Daniel (UK Male)"},
    {"id": "bm_fable", "label": "Fable (UK Male)"},
    {"id": "bm_george", "label": "George (UK Male)"},
    {"id": "bm_lewis", "label": "Lewis (UK Male)"},
]


def synthesize_kokoro_wav(text: str, language: str = "en", voice: str = "af_heart") -> Path | None:
    """
    Generate a WAV file via local `kokoro` package or `KOKORO_TTS_URL` (OpenAI-compatible
    /v1/audio/speech). Returns None if Kokoro is unavailable or language is Arabic
    (Kokoro-82M does not natively support Arabic; caller falls back to Google WaveNet).
    """
    if language.lower().startswith("ar"):
        return None

    AUDIO_DIR.mkdir(parents=True, exist_ok=True)
    out_path = AUDIO_DIR / f"{uuid.uuid4().hex}.wav"

    kokoro_url = os.environ.get("KOKORO_TTS_URL", "").strip()
    if kokoro_url:
        try:
            resp = requests.post(
                f"{kokoro_url.rstrip('/')}/v1/audio/speech",
                json={"model": "kokoro", "input": text, "voice": voice, "response_format": "wav"},
                timeout=12,
            )
            resp.raise_for_status()
            out_path.write_bytes(resp.content)
            return out_path
        except (requests.RequestException, OSError):
            return None

    try:
        import soundfile as sf  # type: ignore[import-not-found]
        from kokoro import KPipeline  # type: ignore[import-not-found]

        pipeline = KPipeline(lang_code="a")
        chunks = [audio for _, _, audio in pipeline(text, voice=voice)]
        if not chunks:
            return None
        import numpy as np

        full_audio = np.concatenate(chunks)
        sf.write(str(out_path), full_audio, 24000)
        return out_path
    except (ImportError, RuntimeError, ValueError, OSError):
        return None


def synthesize_openai_tts_wav(
    text: str,
    api_key: str,
    voice: str = "coral",
) -> Path | None:
    """Generate ChatGPT-voice-quality WAV via OpenAI gpt-4o-mini-tts (supports EN & AR)."""
    if not api_key.strip() or not text.strip():
        return None
    AUDIO_DIR.mkdir(parents=True, exist_ok=True)
    out_path = AUDIO_DIR / f"{uuid.uuid4().hex}.wav"
    try:
        resp = requests.post(
            "https://api.openai.com/v1/audio/speech",
            headers={"Authorization": f"Bearer {api_key.strip()}"},
            json={
                "model": "gpt-4o-mini-tts",
                "input": text,
                "voice": voice or "coral",
                "response_format": "wav",
            },
            timeout=12,
        )
        resp.raise_for_status()
        out_path.write_bytes(resp.content)
        return out_path
    except (requests.RequestException, OSError):
        return None
