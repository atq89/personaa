"""Speech-to-text for call recordings on the PC (offline, private): faster-whisper + noise clean-up + VAD.

Why this engine: Whisper large-v3 class models understand many accents, background noise, Arabic dialects
(Gulf, Levantine, Egyptian...) and Arabic/English mixed in one sentence far better than a phone's recognizer.

Nothing here talks to the internet except the one-time model download from Hugging Face on first use.
"""

from __future__ import annotations

import os
import re
import shutil
import subprocess
import tempfile
import threading
from pathlib import Path
from typing import Any

_MODEL_LOCK = threading.Lock()
_MODEL: Any = None
_MODEL_NAME = ""
_LOAD_ERROR = ""

# Typical Whisper "hallucinations" on silence/noise (it invents closing credits). Dropped from the result.
_HALLUCINATIONS = (
    "thanks for watching", "thank you for watching", "subtitles by", "please subscribe", "like and subscribe",
    "اشترك في القناة", "اشتركوا في القناة", "ترجمة نانسي قنقر", "شكرا على المشاهدة", "شكراً على المشاهدة",
    "لا تنسى الاشتراك", "مترجم للقناة",
)

# Short Gulf/Levantine/Egyptian vocabulary + English, so slang and mixed speech are spelled the way people say them.
_BASE_PROMPT = (
    "مكالمة هاتفية بالعامية. هلا والله، شلونك؟ كيف حالك؟ إن شاء الله، يا أخوي، طيب، ماشي، تمام، "
    "الحين، بكرة، موعد، اجتماع، ودي، وش رايك، مو مشكلة. Hello, how are you? Okay, meeting, tomorrow, appointment."
)


def _env(name: str, default: str = "") -> str:
    return os.environ.get(name, default).strip()


def ffmpeg_path() -> str:
    return shutil.which("ffmpeg") or ""


def _pick_model() -> tuple[str, str, str]:
    """Returns (model, device, compute_type). PA_STT_MODEL overrides; otherwise the best model the PC can run."""
    forced = _env("PA_STT_MODEL")
    try:
        import ctranslate2  # type: ignore

        gpu = ctranslate2.get_cuda_device_count() > 0
    except Exception:
        gpu = False
    if gpu:
        return forced or "large-v3", "cuda", "float16"
    cores = os.cpu_count() or 4
    return forced or ("large-v3-turbo" if cores >= 6 else "small"), "cpu", "int8"


def status() -> dict[str, Any]:
    """Cheap check for the app: is the engine installed, which model would run, is ffmpeg present."""
    try:
        import importlib.util

        installed = importlib.util.find_spec("faster_whisper") is not None
    except Exception:
        installed = False
    model, device, compute = _pick_model()
    return {
        "installed": installed,
        "model": _MODEL_NAME or model,
        "device": device,
        "compute": compute,
        "loaded": _MODEL is not None,
        "denoise": bool(ffmpeg_path()),
        "error": _LOAD_ERROR,
    }


def _get_model(models_dir: Path) -> Any:
    global _MODEL, _MODEL_NAME, _LOAD_ERROR
    with _MODEL_LOCK:
        if _MODEL is not None:
            return _MODEL
        from faster_whisper import WhisperModel  # type: ignore

        name, device, compute = _pick_model()
        models_dir.mkdir(parents=True, exist_ok=True)
        try:
            _MODEL = WhisperModel(name, device=device, compute_type=compute, download_root=str(models_dir))
            _MODEL_NAME = name
        except Exception as exc:  # download failed / not enough memory: fall back to a smaller model once
            _LOAD_ERROR = f"{name}: {exc}"
            fallback = "small" if name != "small" else "base"
            _MODEL = WhisperModel(fallback, device="cpu", compute_type="int8", download_root=str(models_dir))
            _MODEL_NAME = fallback
        return _MODEL


def prepare_audio(src: Path, workdir: Path) -> Path:
    """Mono 16 kHz WAV with the phone-call band kept, hiss/hum reduced and the level evened out (needs ffmpeg).

    Without ffmpeg the original file is used as is (the VAD below still removes silence and most noise)."""
    ff = ffmpeg_path()
    if not ff:
        return src
    out = workdir / "clean.wav"
    # highpass: rumble/hum; lowpass: hiss above speech; afftdn: spectral noise reduction; dynaudnorm: quiet voices louder.
    flt = "highpass=f=70,lowpass=f=7600,afftdn=nf=-28,dynaudnorm=f=150:g=13"
    try:
        subprocess.run(
            [ff, "-y", "-v", "error", "-i", str(src), "-vn", "-ac", "1", "-ar", "16000", "-af", flt, str(out)],
            check=True, timeout=600,
            creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
        )
        if out.exists() and out.stat().st_size > 1000:
            return out
    except Exception:
        pass
    return src


def _clean_segments(segs: list[dict[str, Any]]) -> list[dict[str, Any]]:
    out: list[dict[str, Any]] = []
    repeats = 0
    last = ""
    for s in segs:
        t = re.sub(r"\s+", " ", str(s.get("text", ""))).strip()
        if not t:
            continue
        low = t.lower().strip(" .!?؟،,")
        if any(low == h or low.startswith(h) and len(low) < len(h) + 12 for h in _HALLUCINATIONS):
            continue
        if low == last:
            repeats += 1
            if repeats >= 2:  # the same line 3+ times in a row is a decoding loop, not speech
                continue
        else:
            repeats, last = 0, low
        out.append({"start": round(float(s["start"]), 2), "end": round(float(s["end"]), 2), "text": t})
    return out


_COMMAND_PROMPT = (
    "أوامر صوتية لمساعد شخصي اسمه بيرسونا. Personaa, create a PowerPoint, Word, Excel, Ollama, summarize, reminder, calendar, "
    "اعمل لي عرض تقديمي، ملف إكسل، ملخص، ذكّرني، موعد."
)


def transcribe(src: Path, models_dir: Path, terms: list[str] | None = None, language: str | None = None,
               base_prompt: str | None = None) -> dict[str, Any]:
    """Transcribes one recording. `terms` = names/words to favour (owner, contacts); `language` forces en/ar when known."""
    model = _get_model(models_dir)
    names = [t for t in (terms or []) if t and len(t) < 40][:25]
    prompt = (base_prompt or _BASE_PROMPT) + (" " + "، ".join(names) + "." if names else "")
    with tempfile.TemporaryDirectory(prefix="pa_stt_") as td:
        wav = prepare_audio(src, Path(td))
        kwargs: dict[str, Any] = dict(
            language=language,
            beam_size=5,
            best_of=5,
            temperature=(0.0, 0.2, 0.4),
            condition_on_previous_text=False,
            no_speech_threshold=0.6,
            compression_ratio_threshold=2.4,
            vad_filter=True,
            vad_parameters={"min_silence_duration_ms": 400, "speech_pad_ms": 250},
            initial_prompt=prompt,
            hotwords=" ".join(names) or None,
            multilingual=language is None,  # lets one call switch between Arabic and English
            hallucination_silence_threshold=2.0,
        )
        try:
            seg_iter, info = model.transcribe(str(wav), **kwargs)
        except TypeError:  # older faster-whisper without some options
            for k in ("multilingual", "hotwords", "hallucination_silence_threshold"):
                kwargs.pop(k, None)
            seg_iter, info = model.transcribe(str(wav), **kwargs)
        raw = [{"start": s.start, "end": s.end, "text": s.text} for s in seg_iter]
    segs = _clean_segments(raw)
    text = "\n".join(s["text"] for s in segs)
    arabic = len(re.findall(r"[؀-ۿ]", text))
    latin = len(re.findall(r"[A-Za-z]", text))
    lang = "ar" if arabic > latin else "en" if latin else str(getattr(info, "language", "") or "")
    return {
        "language": lang,
        "mixed": arabic > 20 and latin > 20,
        "segments": segs,
        "text": text,
        "duration_s": round(float(getattr(info, "duration", 0.0) or 0.0), 1),
        "model": _MODEL_NAME,
    }
