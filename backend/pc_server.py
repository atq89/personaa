"""Personaa PC Server: Private AI (Ollama / Qwen) + Kokoro Neural TTS + Full Sync & Twilio Bridge.

Runs on Windows/Linux/macOS using Python's standard library (plus optional Kokoro TTS).
Automatically launches Cloudflare Quick Tunnel so your Android Personaa app
connects privately from anywhere in a single window.
"""

from __future__ import annotations

import base64
import gzip
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timedelta
import email
from email.header import decode_header
from email.message import EmailMessage
from email.utils import parseaddr
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import imaplib
import importlib.util
import io
import json
import os
from pathlib import Path
import re
import secrets
import shutil
import smtplib
import subprocess
import sys
import tempfile
import threading
import time
from typing import Any
import urllib.error
import urllib.parse
import urllib.request
import wave
from xml.sax.saxutils import escape as xml_escape

# Live tools for the agent (date/time, weather, places, routes, web) with outbound masking.
sys.path.insert(0, str(Path(__file__).resolve().parent))
import agent_tools  # noqa: E402
import agent_brief  # noqa: E402
import call_archive  # noqa: E402
import dialogue_intel  # noqa: E402
import lexicon  # noqa: E402
import models  # noqa: E402
import addressee  # noqa: E402
import threads as chains  # noqa: E402
import docs_service  # noqa: E402
import ocr as ocr_engine  # noqa: E402
import stt as call_stt  # noqa: E402

HOST = os.environ.get("PA_HOST", "127.0.0.1")
PORT = int(os.environ.get("PA_PORT", "8787"))
OLLAMA_URL = os.environ.get("OLLAMA_URL", "http://127.0.0.1:11434").rstrip("/")
OLLAMA_MODEL = os.environ.get("OLLAMA_MODEL", "qwen3:8b")
ENABLE_TUNNEL = os.environ.get("PA_NO_TUNNEL", "") != "1"
SHOW_PAIR_QR = os.environ.get("PA_PAIR_QR", "1") != "0"  # set PA_PAIR_QR=0 to turn the QR off
REMOTE_URL = ""
_BANNER_DONE = False

DATA_DIR = Path(__file__).resolve().parent / "data"
STATE_PATH = DATA_DIR / "personaa_state.json"
TOKEN_PATH = DATA_DIR / "api_token.txt"
STATE_LOCK = threading.Lock()
TTS_LOCK = threading.Lock()
MAX_MESSAGES = 1500
MAX_CALLS = 800
IMAP_MAX_NEW_PER_SYNC = 6      # emails per sync that get a full AI analysis
IMAP_WINDOW_MAX = 300          # only the newest N unread emails are considered per sync
IMAP_FETCH_BUDGET_S = 45       # stop downloading bodies after this many seconds; the rest follows next sync
IMAP_AI_BUDGET_S = 60          # after this many seconds remaining emails are stored without an AI pass
IMAP_TIMEOUT_S = 25            # socket timeout for the mail server
_IMAP_BUSY = threading.Lock()
_GMAIL_BUSY = threading.Lock()

KOKORO_VOICES = [
    {"id": "af_heart", "label": "Heart (Warm Female)"},
    {"id": "af_bella", "label": "Bella (Clear Female)"},
    {"id": "am_adam", "label": "Adam (Natural Male)"},
    {"id": "bf_emma", "label": "Emma (British Female)"},
    {"id": "bm_george", "label": "George (British Male)"},
]

_KOKORO_PIPELINE = None
_PIPER_AR_VOICE = None
ARABIC_VOICE_DIR = DATA_DIR / "voices"
PIPER_AR_MODEL = ARABIC_VOICE_DIR / "ar_JO-kareem-medium.onnx"
PIPER_AR_CONFIG = ARABIC_VOICE_DIR / "ar_JO-kareem-medium.onnx.json"
PIPER_AR_BASE_URL = "https://huggingface.co/rhasspy/piper-voices/resolve/main/ar/ar_JO/kareem/medium"


def _load_or_create_token() -> str:
    env_tok = os.environ.get("PA_API_TOKEN", "").strip()
    if env_tok:
        return env_tok
    DATA_DIR.mkdir(parents=True, exist_ok=True)
    if TOKEN_PATH.exists():
        tok = TOKEN_PATH.read_text(encoding="utf-8").strip()
        if tok:
            return tok
    tok = secrets.token_urlsafe(24)
    TOKEN_PATH.write_text(tok, encoding="utf-8")
    return tok


API_TOKEN = _load_or_create_token()


def _default_state() -> dict[str, Any]:
    return {
        "next_id": 1,
        "profile": {
            "name": "User",
            "email": "",
            "phone": "",
            "sleep_start": "23:00",
            "sleep_end": "07:00",
            "auto_answer_calls": 1,
            "auto_reply_emails": 0,
            "auto_reply_messages": 0,
            "city": "Riyadh",
            "country": "Saudi Arabia",
            "lat": 24.7136,
            "lon": 46.6753,
            "kokoro_voice": "af_heart",
            "twilio_phone_number": "",
            "setup_completed": 1,
            "app_lock_enabled": 1,
            "pii_masking_enabled": 1,
            "assistant_style": "mate",
            "confidential_terms": "",
            "gemini_api_key_set": False,
            "openai_api_key_set": False,
            "twilio_configured": False,
            "email_configured": False,
            "email_username": "",
            "email_imap_host": "",
            "email_smtp_host": "",
        },
        "email_secrets": {
            "imap_host": "",
            "imap_port": 993,
            "smtp_host": "",
            "smtp_port": 465,
            "username": "",
            "app_password": "",
        },
        "messages": [],
        "calls": [],
        "appointments": [],
        "goals": [],
        "reminders": [],
        "dialogues": {},
        "lifestyle_memory": {
            "hour_histogram": {},
            "frequent_contacts": {},
            "goal_categories": {},
            "recent_signals": [],
            "preferred_hours": [],
        },
    }


def _load_state() -> dict[str, Any]:
    DATA_DIR.mkdir(parents=True, exist_ok=True)
    if not STATE_PATH.exists():
        st = _default_state()
        STATE_PATH.write_text(json.dumps(st, ensure_ascii=False, indent=2), encoding="utf-8")
        return st
    try:
        st = json.loads(STATE_PATH.read_text(encoding="utf-8"))
        if not isinstance(st, dict):
            raise json.JSONDecodeError("state is not an object", "", 0)
        base = _default_state()
        for k, v in st.items():
            if k == "profile" and isinstance(v, dict):
                base["profile"].update(v)
            elif k == "lifestyle_memory" and isinstance(v, dict):
                base["lifestyle_memory"].update(v)
            else:
                base[k] = v
        return base
    except (json.JSONDecodeError, OSError):
        # Keep the damaged file for recovery instead of silently overwriting it.
        try:
            backup = STATE_PATH.with_name(f"personaa_state.corrupt-{int(time.time())}.json")
            shutil.copy2(STATE_PATH, backup)
            print(f"[warn] State file was unreadable; a copy was kept at {backup}")
        except OSError:
            pass
        return _default_state()


def _save_state(st: dict[str, Any]) -> None:
    """Atomic write (temp file + replace) so a crash never leaves half a JSON file."""
    DATA_DIR.mkdir(parents=True, exist_ok=True)
    for key, cap in (("messages", MAX_MESSAGES), ("calls", MAX_CALLS)):
        items = st.get(key)
        if isinstance(items, list) and len(items) > cap:
            del items[: len(items) - cap]
    tmp = STATE_PATH.with_suffix(".json.tmp")
    tmp.write_text(json.dumps(st, ensure_ascii=False, indent=1), encoding="utf-8")
    os.replace(tmp, STATE_PATH)


def _alloc_id(st: dict[str, Any]) -> int:
    nid = int(st.get("next_id", 1))
    st["next_id"] = nid + 1
    return nid


_TAGS_CACHE: dict[str, Any] = {"t": 0.0, "v": (False, [])}


def _ollama_tags() -> tuple[bool, list[str]]:
    if time.time() - float(_TAGS_CACHE["t"]) < 8 and _TAGS_CACHE["v"][0]:
        return _TAGS_CACHE["v"]
    try:
        with urllib.request.urlopen(f"{OLLAMA_URL}/api/tags", timeout=4) as resp:
            data = json.loads(resp.read().decode("utf-8"))
            names = [m.get("name", "") for m in data.get("models", []) if m.get("name")]
            _TAGS_CACHE.update(t=time.time(), v=(True, names))
            return True, names
    except (urllib.error.URLError, TimeoutError, OSError, json.JSONDecodeError):
        return False, []


def _pick_ollama_model() -> str:
    _, names = _ollama_tags()
    if OLLAMA_MODEL in names:
        return OLLAMA_MODEL
    for prefix in ("qwen3", "qwen2.5", "qwen", "falcon"):
        for n in names:
            if prefix in n.lower():
                return n
    if names:
        return names[0]
    return OLLAMA_MODEL


_NO_THINK_UNSUPPORTED: set[str] = set()


def ollama_chat(prompt: str, timeout: int = 55, messages: list[dict[str, str]] | None = None, json_mode: bool = False,
                tier: str = "auto") -> str | None:
    """tier: "small" (quick tasks), "large" (big file work) or "auto" (long prompts go large). The large model is used only when installed."""
    plen = len(prompt) if not messages else sum(len(str(m.get("content", ""))) for m in messages)
    model = models.choose(tier, plen, _ollama_tags()[1], _pick_ollama_model())
    ollama_chat.last_error = ""  # type: ignore[attr-defined]
    ollama_chat.last_model = model  # type: ignore[attr-defined]
    body: dict[str, Any] = {
        "model": model,
        "messages": messages if messages else [{"role": "user", "content": prompt}],
        "stream": False,
        # Ollama's default 2-4k context silently cuts long prompts (and their
        # instructions); 8k fits the assistant context comfortably.
        "options": {"temperature": 0.3, "num_ctx": 8192},
    }
    if json_mode:
        body["format"] = "json"  # Ollama then only emits valid JSON (used for building files)
    # Qwen3/R1-style models "think" for a long time by default; the assistant
    # needs short answers, so ask them not to (falls back if unsupported).
    lower = model.lower()
    if any(t in lower for t in ("qwen3", "deepseek-r1", "gpt-oss", "magistral")) and model not in _NO_THINK_UNSUPPORTED:
        body["think"] = False
    for attempt in range(2):
        req = urllib.request.Request(
            f"{OLLAMA_URL}/api/chat",
            data=json.dumps(body).encode("utf-8"),
            headers={"Content-Type": "application/json"},
            method="POST",
        )
        try:
            with urllib.request.urlopen(req, timeout=timeout) as resp:
                data = json.loads(resp.read().decode("utf-8"))
                msg = data.get("message", {})
                text = (msg.get("content") or data.get("response") or "").strip()
                # Strip optional <think>...</think> blocks if a reasoning model emits them
                text = re.sub(r"<think>[\s\S]*?</think>", "", text).strip()
                if not text:
                    ollama_chat.last_error = "Ollama sent an empty reply"  # type: ignore[attr-defined]
                return text or None
        except urllib.error.HTTPError as exc:
            if exc.code == 400 and "think" in body and attempt == 0:
                _NO_THINK_UNSUPPORTED.add(model)
                body.pop("think", None)
                continue
            ollama_chat.last_error = f"Ollama answered HTTP {exc.code} for model {model}"  # type: ignore[attr-defined]
            print(f"[ollama] {ollama_chat.last_error}")  # type: ignore[attr-defined]
            return None
        except (urllib.error.URLError, TimeoutError, OSError, json.JSONDecodeError) as exc:
            why = "timed out after %ss" % timeout if isinstance(exc, TimeoutError) or "timed out" in str(exc).lower() else f"{type(exc).__name__}"
            ollama_chat.last_error = f"Ollama {why} (model {model})"  # type: ignore[attr-defined]
            print(f"[ollama] {ollama_chat.last_error}")  # type: ignore[attr-defined]
            return None
    return None


ollama_chat.last_error = ""  # type: ignore[attr-defined]


def ollama_chat_unlocked(
    st: dict[str, Any], prompt: str, timeout: int = 55, messages: list[dict[str, str]] | None = None, json_mode: bool = False,
    tier: str = "auto",
) -> str | None:
    """Runs the (slow) LLM call WITHOUT holding STATE_LOCK.

    Caller must hold STATE_LOCK. Pending changes in `st` are saved first; after
    the call the lock is re-acquired and `st` is refreshed in place from disk, so
    other requests (inbox refresh, calendar) never wait a minute behind the AI.
    """
    _save_state(st)
    STATE_LOCK.release()
    try:
        return ollama_chat(prompt, timeout, messages, json_mode, tier)
    finally:
        STATE_LOCK.acquire()
        fresh = _load_state()
        st.clear()
        st.update(fresh)


def _sync_prompt_drive_folder() -> None:
    """The paste-ready Claude/Gemini/ChatGPT prompts mention the Drive folder only while Drive saving is switched on."""
    try:
        cfg = docs_service.settings(DATA_DIR)
        agent_tools.DRIVE_FOLDER = cfg["drive_folder"] if cfg["drive_enabled"] else ""
    except Exception:
        agent_tools.DRIVE_FOLDER = ""


def _doc_llm_bg(p_: str, t_: int = 80, js_: bool = False, tier_: str = "auto") -> str:
    """Same as _doc_llm_for but for a background thread: it never touches the shared state or its lock."""
    out = ollama_chat(p_, t_, None, js_, tier_) or ""
    docs_service.LLM_ERROR = "" if out else str(getattr(ollama_chat, "last_error", "") or "")
    return out


def _doc_llm_for(st: dict[str, Any]) -> Any:
    """LLM callable for the document builder: (prompt, timeout_seconds, json_mode) -> text; failures are explained to the user."""
    def call(p_: str, t_: int = 80, js_: bool = False, tier_: str = "auto") -> str:
        out = ollama_chat_unlocked(st, p_, timeout=t_, json_mode=js_, tier=tier_) or ""
        docs_service.LLM_ERROR = "" if out else str(getattr(ollama_chat, "last_error", "") or "")
        return out
    return call


def _run_unlocked(st: dict[str, Any], fn: Any, *args: Any) -> Any:
    """Runs slow network work WITHOUT holding STATE_LOCK (caller must hold it).

    Saves `st`, releases the lock for `fn(*args)`, then re-acquires it and refreshes
    `st` in place, so Inbox/Calendar requests never wait behind a mail download.
    """
    _save_state(st)
    STATE_LOCK.release()
    try:
        return fn(*args)
    finally:
        STATE_LOCK.acquire()
        fresh = _load_state()
        st.clear()
        st.update(fresh)


def _extract_json(raw: str | None) -> dict[str, Any] | None:
    if not raw:
        return None
    cleaned = re.sub(r"^```(?:json)?\s*|\s*```$", "", raw.strip(), flags=re.IGNORECASE)
    try:
        obj = json.loads(cleaned)
        if isinstance(obj, dict):
            return obj
    except json.JSONDecodeError:
        pass
    m = re.search(r"\{[\s\S]*\}", cleaned)
    if m:
        try:
            obj = json.loads(m.group(0))
            if isinstance(obj, dict):
                return obj
        except json.JSONDecodeError:
            pass
    return None


def _ensure_piper_arabic() -> Any | None:
    """Loads (and downloads once if missing) the local Piper Arabic voice model."""
    global _PIPER_AR_VOICE
    if _PIPER_AR_VOICE is not None:
        return _PIPER_AR_VOICE
    try:
        try:
            from piper.voice import PiperVoice  # type: ignore
        except ImportError:
            from piper_tts import PiperVoice  # type: ignore
    except ImportError:
        return None

    try:
        ARABIC_VOICE_DIR.mkdir(parents=True, exist_ok=True)
        for target, url in (
            (PIPER_AR_MODEL, f"{PIPER_AR_BASE_URL}/ar_JO-kareem-medium.onnx"),
            (PIPER_AR_CONFIG, f"{PIPER_AR_BASE_URL}/ar_JO-kareem-medium.onnx.json"),
        ):
            if not target.exists() or target.stat().st_size < 100:
                urllib.request.urlretrieve(url, str(target))
        _PIPER_AR_VOICE = PiperVoice.load(str(PIPER_AR_MODEL))
        return _PIPER_AR_VOICE
    except Exception:
        return None


def _clean_tts_text(text: str) -> str:
    cleaned = re.sub(r"https?://\S+", " ", text)
    cleaned = re.sub(r"[*_`#~|•→←<>]+", " ", cleaned)
    cleaned = cleaned.replace("->", ", ").replace("=>", ", ")
    cleaned = re.sub(r"[^\u0600-\u06FFA-Za-z0-9\s.,!?'،؛:\-()\%&]", " ", cleaned)
    return re.sub(r"\s+", " ", cleaned).strip()[:1200]


def _split_tts_segments(text: str) -> list[tuple[str, str]]:
    """Splits text into ordered ('ar'|'en', segment) chunks for dynamic voice switching."""
    tokens = re.findall(r"[\u0600-\u06FF]+|[A-Za-z]+|[^\u0600-\u06FFA-Za-z]+", text)
    segments: list[tuple[str, str]] = []
    cur_lang = ""
    cur_buf: list[str] = []

    def flush() -> None:
        nonlocal cur_buf, cur_lang
        if not cur_buf:
            return
        chunk = "".join(cur_buf).strip()
        if chunk and re.search(r"[\u0600-\u06FFA-Za-z0-9]", chunk):
            segments.append((cur_lang or "en", chunk))
        cur_buf = []

    for tok in tokens:
        if re.search(r"[\u0600-\u06FF]", tok):
            if cur_lang and cur_lang != "ar":
                flush()
            cur_lang = "ar"
            cur_buf.append(tok)
        elif re.search(r"[A-Za-z]", tok):
            if cur_lang and cur_lang != "en":
                flush()
            cur_lang = "en"
            cur_buf.append(tok)
        else:
            if not cur_lang:
                cur_lang = "en"
            cur_buf.append(tok)
    flush()
    return segments


def _synth_kokoro_segment(text: str, voice: str, np: Any) -> Any | None:
    global _KOKORO_PIPELINE
    try:
        from kokoro import KPipeline  # type: ignore
    except ImportError:
        return None
    try:
        lang = "b" if (voice or "").startswith("b") else "a"
        if _KOKORO_PIPELINE is None or getattr(_KOKORO_PIPELINE, "lang_code", "a") != lang:
            _KOKORO_PIPELINE = KPipeline(lang_code=lang)
        chunks = [audio for _, _, audio in _KOKORO_PIPELINE(text, voice=voice or "af_heart")]
        return np.concatenate(chunks) if chunks else None
    except Exception:
        return None


def _synth_piper_ar_segment(text: str, sf: Any, np: Any, target_sr: int = 24000) -> Any | None:
    ar_voice = _ensure_piper_arabic()
    if ar_voice is None:
        return None
    try:
        raw_buf = io.BytesIO()
        with wave.open(raw_buf, "wb") as wf:
            if hasattr(ar_voice, "synthesize_wav"):
                ar_voice.synthesize_wav(text, wf)
            else:
                ar_voice.synthesize(text, wf)
        raw_buf.seek(0)
        audio, sr = sf.read(raw_buf, dtype="float32")
        if getattr(audio, "ndim", 1) > 1:
            audio = audio.mean(axis=1)
        if sr != target_sr and len(audio) > 1:
            new_len = int(round(len(audio) * (target_sr / float(sr))))
            audio = np.interp(
                np.linspace(0, len(audio) - 1, new_len),
                np.arange(len(audio)),
                audio,
            ).astype("float32")
        return audio
    except Exception:
        return None


def synthesize_kokoro_wav(text: str, voice: str = "af_heart") -> bytes | None:
    """Dynamically synthesizes English via Kokoro and Arabic via Piper into one 24kHz WAV."""
    clean = _clean_tts_text(text)
    if not clean:
        return None
    try:
        import numpy as np  # type: ignore
        import soundfile as sf  # type: ignore
    except ImportError:
        return None

    segments = _split_tts_segments(clean)
    if not segments:
        return None

    pause = np.zeros(int(24000 * 0.12), dtype="float32")
    out_parts = []
    with TTS_LOCK:  # the Kokoro/Piper models are not thread-safe
        for lang, seg in segments:
            part = (
                _synth_piper_ar_segment(seg, sf, np, target_sr=24000)
                if lang == "ar"
                else _synth_kokoro_segment(seg, voice, np)
            )
            if part is not None and len(part) > 0:
                if out_parts:
                    out_parts.append(pause)
                out_parts.append(part)

    if not out_parts:
        return None
    merged = np.concatenate(out_parts)
    buf = io.BytesIO()
    sf.write(buf, merged, 24000, format="WAV")
    return buf.getvalue()


def _norm_key(channel: str, sender: str, body: str) -> str:
    ws = re.sub(r"\s+", " ", body.strip().lower())
    return f"{channel.strip().lower()}|{sender.strip().lower()}|{ws}"


def _record_lifestyle_signal(
    st: dict[str, Any],
    contact_name: str = "",
    preferred_hour: int | None = None,
    goal_category: str = "",
    topic: str = "",
) -> None:
    mem = st.setdefault("lifestyle_memory", _default_state()["lifestyle_memory"])
    hours = mem.setdefault("hour_histogram", {})
    if preferred_hour is not None:
        hk = f"{preferred_hour:02d}:00"
        hours[hk] = int(hours.get(hk, 0)) + 1
    contacts = mem.setdefault("frequent_contacts", {})
    if contact_name.strip():
        c = contact_name.strip()
        contacts[c] = int(contacts.get(c, 0)) + 1
    cats = mem.setdefault("goal_categories", {})
    if goal_category.strip():
        cats[goal_category] = int(cats.get(goal_category, 0)) + 1
    signals = mem.setdefault("recent_signals", [])
    if topic:
        signals.insert(0, topic)
        del signals[25:]
    sorted_hours = sorted(hours.items(), key=lambda kv: int(kv[1]), reverse=True)
    mem["preferred_hours"] = [k for k, _ in sorted_hours[:3]]


def _judge_goal_alignment(st: dict[str, Any], query: str) -> str:
    goals = [g for g in st.get("goals", []) if g.get("status") != "completed"]
    if not goals:
        return "No active life goals set yet."
    mem = st.get("lifestyle_memory", {})
    pref_hours = mem.get("preferred_hours", [])
    q_lower = query.lower()
    notes: list[str] = []
    for g in goals:
        title = str(g.get("title", ""))
        rem = str(g.get("reminder_hhmm", ""))
        horizon = str(g.get("horizon", "lifetime"))
        pct = g.get("progress_pct", 0)
        if rem and rem in q_lower:
            notes.append(f'Conflict warning: {rem} overlaps your {horizon} goal "{title}" ({pct}%).')
        else:
            notes.append(f'Active {horizon} goal "{title}" ({pct}%, reminder {rem}).')
    if pref_hours:
        notes.append(f"Learned preferred hours: {', '.join(pref_hours)}.")
    return " ".join(notes)


def _is_in_sleep_hours(dt: datetime, sleep_start: str, sleep_end: str) -> bool:
    def to_mins(hhmm: str) -> int:
        try:
            parts = str(hhmm).strip().split(":")
            return (int(parts[0]) * 60 + int(parts[1])) % 1440 if len(parts) == 2 else 0
        except ValueError:
            return 0

    s_m = to_mins(sleep_start)
    e_m = to_mins(sleep_end)
    cur_m = dt.hour * 60 + dt.minute
    if s_m <= e_m:
        return s_m <= cur_m < e_m
    return cur_m >= s_m or cur_m < e_m


def _find_free_slots(st: dict[str, Any], days: int = 1) -> list[str]:
    prof = st.get("profile", {})
    s_start = str(prof.get("sleep_start", "23:00"))
    s_end = str(prof.get("sleep_end", "07:00"))
    appts = st.get("appointments", [])
    now = datetime.now()
    cursor = now.replace(hour=0, minute=0, second=0, microsecond=0)
    day_end = cursor + timedelta(days=max(1, days))
    slots: list[str] = []
    while cursor < day_end:
        slot_end = cursor + timedelta(minutes=30)
        if cursor > now and not _is_in_sleep_hours(cursor, s_start, s_end):
            conflict = False
            for a in appts:
                try:
                    b_start = datetime.fromisoformat(str(a.get("start_iso", "")))
                    b_end = datetime.fromisoformat(str(a.get("end_iso", "")))
                    if cursor < b_end and slot_end > b_start:
                        conflict = True
                        break
                except ValueError:
                    continue
            if not conflict:
                slots.append(cursor.strftime("%Y-%m-%dT%H:%M"))
        cursor = slot_end
    return slots


def _book_appointment(
    st: dict[str, Any], title: str, with_person: str, start_iso: str, source: str = "ai_call", duration_minutes: int = 30
) -> dict[str, Any] | None:
    try:
        start_dt = datetime.fromisoformat(start_iso)
    except ValueError:
        return None
    end_dt = start_dt + timedelta(minutes=max(5, min(int(duration_minutes or 30), 600)))
    prof = st.get("profile", {})
    if _is_in_sleep_hours(start_dt, str(prof.get("sleep_start", "23:00")), str(prof.get("sleep_end", "07:00"))):
        return None
    for a in st.get("appointments", []):
        try:
            b_start = datetime.fromisoformat(str(a.get("start_iso", "")))
            b_end = datetime.fromisoformat(str(a.get("end_iso", "")))
            if start_dt < b_end and end_dt > b_start:
                return None
        except ValueError:
            continue
    row = {
        "id": _alloc_id(st),
        "title": title,
        "with_person": with_person,
        "start_iso": start_dt.strftime("%Y-%m-%dT%H:%M"),
        "end_iso": end_dt.strftime("%Y-%m-%dT%H:%M"),
        "source": source,
        "external_id": "",
    }
    st["appointments"].append(row)
    _record_lifestyle_signal(st, contact_name=with_person, preferred_hour=start_dt.hour, topic="appointment")
    return row


def _slot_is_free(st: dict[str, Any], start_iso: str, minutes: int = 30) -> bool:
    """True when the time is in the future, outside sleeping hours and does not clash with an appointment."""
    try:
        start_dt = datetime.fromisoformat(start_iso)
    except ValueError:
        return False
    if start_dt <= datetime.now():
        return False
    prof = st.get("profile", {})
    if _is_in_sleep_hours(start_dt, str(prof.get("sleep_start", "23:00")), str(prof.get("sleep_end", "07:00"))):
        return False
    end_dt = start_dt + timedelta(minutes=minutes)
    for a in st.get("appointments", []):
        try:
            if start_dt < datetime.fromisoformat(str(a.get("end_iso", ""))) and end_dt > datetime.fromisoformat(str(a.get("start_iso", ""))):
                return False
        except ValueError:
            continue
    return True


def _dialogue_key(number: str, name: str) -> str:
    digits = re.sub(r"\D", "", number or "")
    if len(digits) >= 7:
        return digits[-9:]
    return _sender_key(name, number) or (name or "").strip().lower()


def _dialogue_message_locked(st: dict[str, Any], body: dict[str, Any]) -> dict[str, Any]:
    """A caller answered the missed-call message: understand it, offer or book a time, note a callback.

    Returns {"reply": str (empty = do not answer), "action": ..., "appointment_id": int|None}.
    Caller must hold STATE_LOCK and save the state.
    """
    chan = str(body.get("channel", "whatsapp"))
    sname = str(body.get("sender_name", "")).strip() or "Unknown"
    number = str(body.get("sender_address", "") or body.get("number", ""))
    text = str(body.get("body", "")).strip()
    ext_id = str(body.get("external_id", ""))
    mode = str(body.get("mode", "auto")).strip().lower()
    out: dict[str, Any] = {"reply": "", "action": "none", "appointment_id": None, "mode": mode}
    if not text or mode == "off":
        return out
    if len(text) < 60 and _VOICE_PLACEHOLDER_RX.search(text):
        return out  # a voice message that has not been turned into text yet: wait for its words
    now = datetime.now()
    key = _dialogue_key(number, sname)
    dlg = st.setdefault("dialogues", {}).setdefault(
        key, {"key": key, "name": sname, "number": number, "channel": chan, "state": "open", "offered": [],
              "ever_offered": [], "rounds": 0, "turns": [], "opened_at": now.isoformat(timespec="seconds")},
    )
    try:
        if now - datetime.fromisoformat(str(dlg.get("updated_at") or dlg["opened_at"])) > timedelta(hours=24):
            dlg.update(state="open", offered=[], rounds=0, ever_offered=[])  # a new conversation
    except ValueError:
        pass
    dlg.update(name=sname, number=number or dlg.get("number", ""), channel=chan)
    free = _find_free_slots(st, days=6)
    res = dialogue_intel.plan(dlg, text, now, free, lambda iso: _slot_is_free(st, iso), name=sname if not re.fullmatch(r"[+\d\s\-()]+", sname) else "")
    action = str(res.get("action", "none"))
    dlg["turns"] = (dlg.get("turns") or [])[-11:] + [{"from": "them", "text": text[:300], "at": now.isoformat(timespec="seconds")}]
    dlg["updated_at"] = now.isoformat(timespec="seconds")
    if action == "none":
        out["intent"] = res.get("intent")
        return out  # an ordinary message: the normal inbox analysis handles it

    row = _ingest_message_locked(st, chan=chan, sname=sname, saddr=number or sname, subj="", text=text, ext_id=ext_id, use_ai=False)
    if row.get("ignored"):
        return out
    # The earlier "waiting for them" item is settled by this reply.
    old_id = dlg.pop("wait_row", None)
    if old_id:
        for m in st["messages"]:
            if m.get("id") == old_id and m.get("action_owner") == "them":
                m.update(action_owner="none", status="done")
    ar = bool(res.get("ar"))
    reply = str(res.get("reply") or "")
    slot = str(res.get("slot") or "")
    auto = mode == "auto"
    appt = None
    if action == "book":
        if auto:
            appt = _book_appointment(st, f"Appointment with {sname}" if not ar else f"موعد مع {sname}", sname, slot, source="dialogue")
            if appt is None:  # taken in the meantime: offer other times instead
                again = dialogue_intel.pick_offer_slots(free, now, exclude=set(dlg.get("ever_offered") or []))
                if again:
                    action, reply = "offer", dialogue_intel.offer_text(sname, again, ar, again=True)
                    res["slots"] = again
                else:
                    action, reply = "handover", dialogue_intel.handover_text(sname, ar)
        else:
            reply = dialogue_intel.offer_text(sname, [slot], ar)
    if action == "offer":
        slots = list(res.get("slots") or [])
        dlg.update(state="offered", offered=slots, rounds=int(dlg.get("rounds") or 0) + 1)
        dlg["ever_offered"] = list(dict.fromkeys((dlg.get("ever_offered") or []) + slots))[-12:]
    elif action == "book" and appt:
        dlg.update(state="booked", offered=[], appt_id=appt["id"])
        row["appointment_id"] = appt["id"]
    elif action == "callback":
        dlg.update(state="callback", offered=[])
    elif action == "handover":
        dlg.update(state="handover", offered=[])
    # clarify keeps the offer open

    label = {"offer": "Asked for an appointment", "book": "Chose a time", "callback": "Asked for a call back",
             "clarify": "Replied to the offered times", "handover": "Asked for an appointment"}.get(action, "Replied")
    wants_slot = slot and dialogue_intel.fmt_slot(slot, False)
    if action == "book" and appt:
        row.update(intent_type="meeting_request", action_required=0, action_owner="none", priority="attention",
                   needs_summary=f"Appointment booked: {wants_slot}",
                   analysis=f"{sname} asked for an appointment and chose {wants_slot}. Booked in your calendar and confirmed to them.")
    elif action == "book":  # ask mode: the owner confirms
        row.update(intent_type="meeting_request", action_required=1, action_owner="me", priority="action_needed",
                   needs_summary=f"Confirm appointment with {sname}: {wants_slot}",
                   analysis=f"{sname} wants an appointment at {wants_slot}. It is free in your calendar. Reply to confirm.")
    elif action == "offer":
        names = ", ".join(dialogue_intel.fmt_slot(x, False) for x in (res.get("slots") or []))
        row.update(intent_type="meeting_request", action_required=0 if auto else 1, action_owner="them" if auto else "me",
                   priority="attention" if auto else "action_needed",
                   needs_summary=(f"Waiting for {sname} to pick a time" if auto else f"{sname} wants an appointment: send the times"),
                   analysis=f"{sname} asked for an appointment. " + (f"Offered: {names}. Waiting for their choice." if auto else f"Suggested times: {names}."))
    elif action == "clarify":
        row.update(intent_type="meeting_request", action_required=0, action_owner="them", priority="attention",
                   needs_summary=f"Waiting for {sname} to pick a time",
                   analysis=f"{sname} replied but did not clearly pick one of the offered times. Asked them to choose.")
    elif action == "callback":
        when = dialogue_intel._when_phrase(str(res.get("when_date") or ""), str(res.get("when_time") or ""), False, now)
        row.update(intent_type="callback_request", action_required=1, action_owner="me", priority="action_needed",
                   needs_summary=f"Call {sname} back" + (f" ({when})" if when else " soon"),
                   analysis=f"{sname} asked you to call back" + (f" {when}" if when else "") + ". Acknowledged automatically.")
        if res.get("when_date") and res.get("when_time"):
            _book_appointment(st, f"Call {sname} back", sname, f"{res['when_date']}T{res['when_time']}", source="callback", duration_minutes=15)
    else:  # handover
        row.update(intent_type="meeting_request", action_required=1, action_owner="me", priority="action_needed",
                   needs_summary=f"{sname} wants an appointment: no suitable time found",
                   analysis=f"{sname} asked for an appointment but none of the offered times worked. Reply to arrange one.")
    if res.get("callback") and action in ("offer", "book", "handover"):
        # "Call me as soon as possible and set an appointment": the owner still has to call, whatever happens to the appointment.
        row.update(intent_type="callback_request", action_required=1, action_owner="me", priority="action_needed",
                   needs_summary=f"Call {sname} back as soon as possible" + (f"; appointment {'booked: ' + wants_slot if action == 'book' and appt else 'times offered'}" if action != "handover" else "; no suitable time found"),
                   analysis=f"{sname} asked you to call back as soon as possible and to set an appointment. "
                            + (f"Booked {wants_slot}. " if action == "book" and appt else (f"Offered times: {', '.join(dialogue_intel.fmt_slot(x, False) for x in (res.get('slots') or []))}. " if action == "offer" else ""))
                            + "Acknowledged automatically.")
        dlg.pop("wait_row", None)
    row["suggested_reply"] = reply if not auto else ""
    row["dialogue_state"] = dlg["state"]
    if row.get("action_owner") == "them":
        dlg["wait_row"] = row["id"]
    if auto and reply:
        dlg["turns"].append({"from": "me", "text": reply[:300], "at": now.isoformat(timespec="seconds")})
    out.update(action=action, reply=reply if auto else "", appointment_id=appt["id"] if appt else None, intent=res.get("intent"))
    return out


def _is_addressed_to_other(to_header: str, cc_header: str, body: str, owner_name: str, owner_email: str) -> bool:
    name_l = owner_name.strip().lower()
    first = name_l.split()[0] if name_l else ""
    email_l = owner_email.strip().lower()
    has_name = bool(name_l) and name_l != "user"

    def mentions_owner(txt: str) -> bool:
        tl = txt.lower()
        if email_l and email_l in tl:
            return True
        if has_name and (name_l in tl or (len(first) >= 3 and re.search(rf"\b{re.escape(first)}\b", tl) is not None)):
            return True
        return False

    if to_header.strip():
        in_to = mentions_owner(to_header)
        in_cc = bool(cc_header.strip()) and mentions_owner(cc_header)
        is_broadcast = "undisclosed" in to_header.lower()
        if not in_to and not is_broadcast and (in_cc or email_l or has_name):
            if not mentions_owner(body):
                return True

    greet = re.match(r"^\s*(?:hi|hello|dear|hey|مرحبا|أهلا|عزيزي|الأخ|الأخت)\s+([A-Za-z\u0600-\u06FF]{3,20})", body, re.I)
    if greet and has_name and not mentions_owner(body):
        greeted = greet.group(1).lower()
        if greeted not in ("all", "team", "everyone", "الجميع", first):
            return True
    return False


def _owner_aliases(prof: dict[str, Any]) -> list[str]:
    """Other names the owner is called (Settings profile "aliases", comma separated) besides the full name."""
    raw = prof.get("aliases", "")
    items = raw if isinstance(raw, list) else re.split(r"[,;\n،]", str(raw))
    return [str(x).strip() for x in items if str(x).strip()]


def _sender_key(name: str, addr: str) -> str:
    """Stable key for "ignore this sender": the e-mail address if there is one, else the name."""
    for src in (addr, name):
        m = re.search(r"[\w.+\-']+@[\w\-]+(?:\.[\w\-]+)+", src or "")
        if m:
            return m.group(0).lower()
    cleaned = re.sub(r"<[^>]+>", "", name or "").strip().lstrip("~").strip().lower()
    cleaned = re.sub(r"\s+", " ", cleaned)
    return "" if cleaned in ("", "unknown") else cleaned


def _ignored_keys(st: dict[str, Any]) -> set[str]:
    return {str(x.get("key", "")) for x in st.get("ignored_senders", []) if isinstance(x, dict)}


def _remember_skipped(st: dict[str, Any], ext_ids: list[str]) -> None:
    """Remembers ignored e-mails so later syncs do not download them again."""
    if not ext_ids:
        return
    lst = st.setdefault("skipped_ext_ids", [])
    lst.extend(i for i in ext_ids if i)
    if len(lst) > 3000:
        del lst[: len(lst) - 3000]


# ---------------------------------------------------------------------------
# Message classification rules (marketing / automated / commercial numbers).
# Mirrored in lib/services/message_rules.dart - keep both in sync.
# ---------------------------------------------------------------------------
_PRIORITY_RANK = {"not_important": 0, "attention": 1, "action_needed": 2, "critical": 3}
_COUNTRY_CODES = ("966", "971", "965", "974", "973", "968", "962", "20", "44", "1")
_TOLL_PREFIXES = ("800", "900", "920", "921", "888", "877", "866", "855", "844", "833")

_NOREPLY_RE = re.compile(r"(?:^|[._\-+])(?:no[-_.]?reply|do[-_.]?not[-_.]?reply|donotreply|mailer[-_.]?daemon|bounce[s]?)(?:[._\-+@]|$)", re.I)
_MKT_LOCAL_RE = re.compile(
    r"(?:^|[._\-+])(?:newsletters?|news|marketing|promo|promos|promotions?|offers?|deals?|campaigns?|mailer|mailing|"
    r"digest|rewards?|loyalty|sales|store|shop|survey|surveys|weekly|daily|updates?|hello|team|info|events?|webinars?)(?:[._\-+@]|$)",
    re.I,
)
_MKT_DOMAIN_RE = re.compile(r"@(?:e|em|email|emails|mail|mkt|marketing|news|newsletter|newsletters|promo|offers|go|click|campaign|send)\.", re.I)
_MKT_STRONG = [
    "unsubscribe", "opt out of", "opt-out", "manage your preferences", "manage preferences", "email preferences",
    "view in browser", "view this email in", "view online", "you are receiving this", "you're receiving this",
    "update your preferences", "إلغاء الاشتراك", "الغاء الاشتراك", "لإلغاء الاشتراك", "لالغاء الاشتراك", "إلغاء اشتراكك",
]
_MKT_WEAK = [
    "% off", "save up to", "sale", "limited time", "limited offer", "exclusive offer", "special offer", "discount",
    "coupon", "promo code", "voucher", "free shipping", "shop now", "buy now", "order now", "book now", "get yours",
    "don't miss", "last chance", "ends today", "ends tonight", "ends soon", "flash sale", "black friday", "cyber monday",
    "new arrivals", "best deals", "deal of the", "giveaway", "free trial", "upgrade now", "claim your", "newsletter",
    "webinar", "register now", "bundle", "exclusive", "% خصم", "خصم", "خصومات", "تخفيضات", "عرض خاص", "عروض",
    "عرض محدود", "كوبون", "قسيمة", "تسوق الآن", "اشتري الآن", "احجز الآن", "لفترة محدودة", "هدية", "مجاناً", "مجانا",
    "سحب", "اشترك الآن", "سجل الآن", "نشرة",
]
_AUTO_PHRASES = [
    "do not reply to this", "don't reply to this", "do not respond to this", "this is an automated", "automatically generated",
    "auto-generated", "this mailbox is not monitored", "unmonitored", "رسالة تلقائية", "لا ترد على هذه", "هذا بريد آلي",
]
_AUTO_IMPORTANT = [
    "security alert", "suspicious", "new sign-in", "new login", "sign-in attempt", "password reset", "password was changed",
    "verification code", "one-time", "one time password", "otp", "payment failed", "payment declined", "payment unsuccessful",
    "overdue", "past due", "bill is due", "invoice due", "invitation:", "invited you", "meeting request", "تنبيه أمني",
    "رمز التحقق", "كلمة المرور", "فشل", "متأخر", "مستحق", "دعوة",
]
_URGENT_WORDS = ["urgent", "asap", "immediately", "emergency", "right now", "as soon as possible", "عاجل", "طارئ", "فوراً", "فورا", "مستعجل", "حالاً"]
_INCIDENT_WORDS = [
    "outage", "server down", "is down", "are down", "production down", "data loss", "breach", "hacked", "fire ", "accident",
    "hospital", "injured", "critical failure", "عطل", "حادث", "حريق", "اختراق", "توقف النظام", "إصابة", "طارئ",
]
_ASK_WORDS = [
    "please", "can you", "could you", "would you", "need you", "i need", "let me know", "confirm", "approve", "sign ",
    "deadline", "by tomorrow", "by today", "by end of", "waiting for", "kindly", "meeting", "schedule", "appointment",
    "هل يمكن", "هل تستطيع", "أرجو", "ارجو", "يرجى", "مطلوب", "تأكيد", "اعتماد", "موعد", "اجتماع", "بحاجة",
]


def _is_sender_id(raw: str) -> bool:
    """Brand-style alphanumeric SMS sender ID such as 'ALRAJHI' or 'STC-PAY' (not a person's name)."""
    t = (raw or "").strip()
    return bool(re.fullmatch(r"[A-Z0-9][A-Z0-9 _.\-]{2,14}", t)) and len(re.findall(r"[A-Z]", t)) >= 3


def _is_commercial_number(raw: str) -> bool:
    """True for toll-free / business / short-code numbers (800, 900, 920 ...) and brand sender IDs."""
    s = (raw or "").strip()
    if not s:
        return False
    digits = re.sub(r"\D", "", s)
    if len(digits) < 3:
        return _is_sender_id(s)
    if re.search(r"[A-Za-z]{3,}", s) and len(digits) < 7:
        return _is_sender_id(s)
    if len(digits) <= 6:
        return True
    d = digits[2:] if digits.startswith("00") else digits
    for cc in _COUNTRY_CODES:
        if d.startswith(cc) and len(d) > len(cc) + 6:
            d = d[len(cc):]
            break
    d = d.lstrip("0")
    return d.startswith(_TOLL_PREFIXES) and 8 <= len(d) <= 10


def _has_any(text_l: str, words: list[str]) -> bool:
    return any(w in text_l for w in words)


def _classify_message(
    chan: str, sname: str, saddr: str, subj: str, text: str, bulk: bool = False, labels: Any = ()
) -> dict[str, Any]:
    """Rule-based triage. kind: marketing | commercial | automated | automated_important | human."""
    chan_l = (chan or "").lower()
    low = f"{subj}\n{text}".lower()
    addr = (saddr or "").lower()
    if not re.search(r"[\w.+\-]+@[\w\-]+\.", addr):
        m = re.search(r"[\w.+\-']+@[\w\-]+(?:\.[\w\-]+)+", sname or "")
        addr = m.group(0).lower() if m else addr
    lbl = {str(x).upper() for x in (labels or ())}

    if chan_l in ("sms", "whatsapp", "call", "voice_note", "telegram"):
        for src in (saddr, sname):
            src = (src or "").strip()
            if src and _is_commercial_number(src):
                if _has_any(low, _AUTO_IMPORTANT):
                    kind = "automated_important"
                elif _is_sender_id(src):
                    kind = "automated"
                else:
                    kind = "commercial"
                return {"kind": kind, "urgent": False, "incident": False, "ask": False}

    score = 0
    if bulk:
        score += 3
    if "CATEGORY_PROMOTIONS" in lbl:
        score += 4
    if lbl & {"CATEGORY_SOCIAL", "CATEGORY_FORUMS"}:
        score += 3
    local = addr.split("@")[0] if "@" in addr else ""
    if local and _MKT_LOCAL_RE.search(local):
        score += 2
    if addr and _MKT_DOMAIN_RE.search(addr):
        score += 1
    if _has_any(low, _MKT_STRONG):
        score += 2
    score += min(3, sum(1 for w in _MKT_WEAK if w in low))
    if "CATEGORY_UPDATES" in lbl:
        score += 1

    if score >= 3:
        return {"kind": "marketing", "urgent": False, "incident": False, "ask": False}

    automated = bool(addr and _NOREPLY_RE.search(addr)) or _has_any(low, _AUTO_PHRASES) or bool(lbl & {"CATEGORY_UPDATES"})
    if automated:
        kind = "automated_important" if _has_any(low, _AUTO_IMPORTANT) else "automated"
        return {"kind": kind, "urgent": False, "incident": False, "ask": False}

    kinds = lexicon.request_kinds(text, subj)
    return {
        "kind": "human",
        "urgent": _has_any(low, _URGENT_WORDS) or lexicon.is_urgent(f"{subj} {text}"),
        "incident": _has_any(low, _INCIDENT_WORDS) or lexicon.is_incident(f"{subj} {text}"),
        "ask": "?" in low or "؟" in low or _has_any(low, _ASK_WORDS) or bool(kinds),
        "kinds": kinds,
    }


# Someone else says they will do something: the owner is waiting on them.
_PROMISE_RX = re.compile(
    r"\b(i will|i'll|we will|we'll|i am going to|will send|will get back|will revert|will let you know|will call you|will share|"
    r"working on it|on it|will update you)\b|سأرسل|سارسل|راح ارسل|بنرسل|سنرسل|بنرد|سنرد|راجع لك|سأعود|سأتواصل|بتواصل معك|بخبرك|سأخبرك"
)


def _addr_hint(addr: dict[str, Any], owner: str, variants: set[str]) -> str:
    """What the PC already knows about who a message is for (read from To/Cc, greeting, names in the text), for the AI prompt."""
    f = addr.get("for")
    if f not in ("me", "other", "everyone", "group", "shared"):
        return ""
    says = {
        "me": "it is for the owner",
        "other": "it is for someone else" + (f" ({addr['name']})" if addr.get("name") else ""),
        "everyone": "it is for everyone, the owner included",
        "group": "it is a group-chat message that names nobody, so it is not clearly for the owner",
        "shared": "it was sent to several people and names none of them: only treat an action as the owner's when it clearly falls on him",
    }[f]
    role = {
        "to": "The owner is in the To line.", "cc": "The owner is only in Cc.", "list": "The owner is not in To or Cc (distribution list or Bcc).",
        "named": "The owner is named for an action in the text.", "group": "This is a group chat.", "direct": "",
    }.get(str(addr.get("role", "")), "")
    out = f"Addressing, read from the text itself: {says}. {role} "
    if addr.get("mentioned"):
        out += "The owner is only mentioned, not asked to act. "
    if addr.get("others"):
        out += "People the text asks to act: " + ", ".join(addr["others"][:5]) + ". "
    if addr.get("owner_lines"):
        out += "Sentences that name the owner: " + " | ".join(addr["owner_lines"]) + ". "
    if addr.get("other_lines"):
        out += "Sentences that name other people: " + " | ".join(addr["other_lines"]) + ". "
    out += "The owner may also be called: " + ", ".join(sorted(variants)[:8]) + ".\n"
    return out


def _clean_actions(raw: Any, owner_variants: set[str]) -> list[dict[str, Any]]:
    out: list[dict[str, Any]] = []
    if not isinstance(raw, list):
        return out
    for a in raw[:8]:
        if not isinstance(a, dict):
            continue
        who = str(a.get("who") or "").strip()[:40]
        do = str(a.get("do") or a.get("action") or "").strip()[:200]
        if not do:
            continue
        out.append({"who": "me" if chains.is_owner(who, owner_variants) else who, "do": do, "due": str(a.get("due") or "").strip()[:40],
                    "mine": chains.is_owner(who, owner_variants)})
    return out


def _chain_for_row(
    st: dict[str, Any], row: dict[str, Any], parsed_ai: dict[str, Any], addr: dict[str, Any], chain_th: dict[str, Any] | None,
    owner_variants: set[str], *, text: str, subj: str, chan: str, sname: str, saddr: str, is_group: bool, ext_thread: str, in_reply_to: str,
    refs: list[str], mid_header: str, mtype: str, action_req: bool, action_owner: str, request_text: str, addressed_other: bool, is_ar: bool,
) -> None:
    """Fills the per-message detail (role, actions, next step) and adds this message to its conversation chain."""
    actions = _clean_actions(parsed_ai.get("actions"), owner_variants)
    if addressed_other:
        actions = [{**a, "who": a["who"] if a["who"] != "me" else (addr.get("name") or "someone else"), "mine": False} for a in actions]
    if action_req and not any(a["mine"] for a in actions) and request_text:
        actions.insert(0, {"who": "me", "do": request_text[:200], "due": "", "mine": True})
    if not action_req:
        actions = [{**a, "who": a["who"] if not a["mine"] else "", "mine": False} for a in actions if not a["mine"]]
    row["actions"] = actions
    row["next_step"] = str(parsed_ai.get("next_step") or "").strip()[:200]
    row["addressed_role"] = str(addr.get("role", ""))
    row["addressed_why"] = str(addr.get("why", ""))
    row["mentioned_only"] = bool(addr.get("mentioned")) and not action_req
    th = chain_th or chains.find(st, chan=chan, sname=sname, saddr=saddr, subj=subj, ext_thread=ext_thread, in_reply_to=in_reply_to, refs=refs, is_group=is_group)
    if th is None:
        return
    active = th.get("status") in chains.OPEN_STATES
    handoff = str(parsed_ai.get("handoff_to") or "").strip()[:40] or chains.handoff_target(text)
    if handoff and (lexicon.norm(handoff) in lexicon.norm(sname) or handoff.lower() in ("none", "no", "n/a")):
        handoff = ""
    ai_resolves = parsed_ai.get("resolves") is True or str(parsed_ai.get("resolves")).strip().lower() == "true"
    rule_resolves = active and not action_req and len(text) < 600 and chains.says_resolved(text)
    resolves = (ai_resolves or rule_resolves) and not action_req and bool(th.get("events"))
    who_other = addr.get("name") or (addr.get("others") or [""])[0]
    if resolves:
        kind_ev, owner_after = "resolved", ""
    elif handoff:
        kind_ev, owner_after = "handoff", handoff
    elif action_req:
        kind_ev, owner_after = "request", "me"
    elif addressed_other and mtype in ("request", "question", "problem"):
        kind_ev, owner_after = "request_other", who_other
    elif action_owner == "them":
        kind_ev, owner_after = "promise", re.sub(r"<[^>]+>", "", sname).strip()
    else:
        kind_ev, owner_after = "update", ""
    act_txt = request_text or (actions[0]["do"] if actions else "")
    chains.record(st, th, row, kind=kind_ev, owner_after=owner_after, handoff_to=handoff, action=act_txt, role=str(addr.get("role", "")),
                  variants=owner_variants, mid_header=mid_header)
    row["thread_id"] = th["id"]


def _ingest_message_locked(
    st: dict[str, Any],
    *,
    chan: str,
    sname: str,
    saddr: str,
    subj: str,
    text: str,
    ext_id: str = "",
    to_header: str = "",
    cc_header: str = "",
    use_ai: bool = True,
    bulk: bool = False,
    labels: Any = (),
    is_group: bool = False,
    ext_thread: str = "",
    in_reply_to: str = "",
    refs: Any = (),
    mid_header: str = "",
) -> dict[str, Any]:
    skey = _sender_key(sname, saddr)
    if skey and skey in _ignored_keys(st):
        # Ignored sender: nothing is stored; callers get a throw-away row.
        return {
            "id": 0, "ignored": True, "channel": chan, "sender_name": sname, "sender_address": saddr,
            "subject": subj, "body": text, "received_at": time.strftime("%Y-%m-%dT%H:%M:%S"),
            "analysis": "", "suggested_reply": "", "action_required": 0, "priority": "not_important",
            "status": "archived", "external_id": ext_id, "intent_type": "general",
            "needs_summary": "", "transcript": "",
        }
    nkey = _norm_key(chan, sname, text)
    chan_l, sender_l = chan.strip().lower(), sname.strip().lower()

    def _find_dupe() -> dict[str, Any] | None:
        # Channel and sender are compared first: normalising every stored body is slow
        # once a mailbox backlog has been imported.
        for m in st["messages"]:
            if ext_id and m.get("external_id") == ext_id:
                return m
            if (
                str(m.get("channel", "")).strip().lower() == chan_l
                and str(m.get("sender_name", "")).strip().lower() == sender_l
                and _norm_key(m.get("channel", ""), m.get("sender_name", ""), m.get("body", "")) == nkey
            ):
                return m
        return None

    found = _find_dupe()
    if found is not None:
        return found

    rules = _classify_message(chan, sname, saddr, subj, text, bulk, labels)
    kind = str(rules["kind"])
    if kind != "human":
        use_ai = False  # marketing / automated / commercial: no need to spend an LLM call

    prof = st["profile"]
    owner = str(prof.get("name", "User"))
    owner_email = str(prof.get("email", ""))
    addr = addressee.analyze(
        text, owner, owner_email, aliases=_owner_aliases(prof), phone=str(prof.get("phone", "")),
        to_header=to_header, cc_header=cc_header, is_group=is_group,
    )
    owner_variants = addressee.owner_variants(owner, _owner_aliases(prof))
    chain_th = chains.find(st, chan=chan, sname=sname, saddr=saddr, subj=subj, ext_thread=ext_thread, in_reply_to=in_reply_to,
                           refs=list(refs or []), is_group=is_group, create=False) if kind == "human" else None
    addressed_other = addr["for"] == "other"
    group_unaddressed = addr["for"] == "group"
    addressed_to = {"other": f"other:{addr['name']}" if addr["name"] else "other", "group": "group"}.get(addr["for"], addr["for"])
    # Free times are only shown to the AI when the sender really asks to meet; otherwise it starts offering appointments to everyone.
    wants_meeting = kind == "human" and dialogue_intel.detect_intent(text, offered=False)["intent"] == "appointment"
    voice_pending = chan.lower() in ("whatsapp", "telegram", "sms") and len(text) < 60 and bool(_VOICE_PLACEHOLDER_RX.search(text))
    if voice_pending:
        use_ai = False  # only the notification "🎤 Voice message (0:09)": its words arrive once the audio is transcribed
    slots = _find_free_slots(st, days=3) if (use_ai and wants_meeting) else []
    is_msg_ar = bool(re.search(r"[\u0600-\u06FF]", f"{subj} {text}"))
    clean_person = re.sub(r"<[^>]+>", "", sname).lstrip("~").strip()
    has_person_name = bool(clean_person) and not re.fullmatch(r"[\+\d\s\-()]+", clean_person) and clean_person.lower() != "unknown"
    lang_rule = (
        (
            f'The incoming message is in ARABIC. "suggested_reply" MUST be written 100% in polite Arabic, '
            f'starting with a warm Arabic greeting addressing "{clean_person}" (e.g. "السلام عليكم {clean_person}،" or "أهلاً {clean_person}،").'
            if has_person_name
            else 'The incoming message is in ARABIC. "suggested_reply" MUST be written 100% in polite Arabic starting with "السلام عليكم ورحمة الله،".'
        )
        if is_msg_ar
        else (
            f'The incoming message is in ENGLISH. "suggested_reply" MUST be written in polite English starting with "Hi {clean_person},".'
            if has_person_name
            else 'The incoming message is in ENGLISH. "suggested_reply" MUST be written in polite English starting with "Hello,".'
        )
    )

    ai_raw = None if not use_ai else ollama_chat_unlocked(
        st,
        f"You are {owner}'s executive assistant (Owner email: {owner_email or 'unknown'}).\n"
        f"Read this {chan} from {sname} carefully. First decide what kind of message it is, then what (if anything) the owner must do.\n"
        f"{f'To: {to_header}' + chr(10) if to_header else ''}"
        f"{f'Cc: {cc_header}' + chr(10) if cc_header else ''}"
        f"Subject: {subj}\nBody: {text}\n"
        f"{_addr_hint(addr, owner, owner_variants)}"
        f"{chains.context_for_prompt(chain_th, owner)}"
        f"{('Available calendar slots (next days, local time): ' + json.dumps(slots[:8]) + chr(10)) if slots else ''}\n"
        f"{('Word cues found in the text (a hint, not proof): ' + ', '.join(rules.get('kinds') or []) + chr(10)) if kind == 'human' and rules.get('kinds') else ''}"
        "STEP 1 - message_type (pick exactly one):\n"
        "  info_only = it only informs or reports: news, a status, a confirmation, thanks, FYI, a receipt, a shared link or file, something that already happened. Nothing is asked of the owner.\n"
        "  request = the sender asks the owner to DO something: send, approve, sign, call back, join, decide, pay, prepare, meet.\n"
        "  question = the sender asks the owner something that needs an answer.\n"
        "  problem = something is broken, late, wrong or at risk and the owner has to act.\n"
        "  social = greeting, congratulations, blessing, small talk. No action.\n"
        "Most messages are info_only or social. NEVER invent a request: if the owner is not explicitly asked, or clearly expected, to act, it is info_only. "
        f"If it is addressed mainly to other people, or {owner} is only CC'd without a direct ask, it is info_only.\n"
        "STEP 2 - fill the fields:\n"
        "summary: 1-2 sentences in the language of the message saying what it actually says (who, what, when, amounts, names). No filler.\n"
        'request: for request/question/problem write exactly what is asked of the owner, and any deadline, in one sentence. For info_only and social write "".\n'
        "priority: critical = a real emergency, outage, safety issue or deadline within hours that needs action now; "
        "action_needed = a real person asks the owner to do, decide, approve or answer something specific; "
        "attention = useful information from a real person or an important account notice (security, payment, appointment) that needs no reply; "
        "not_important = marketing, promotions, newsletters, social chat, app notifications, routine receipts, bulk mail, FYI. "
        "Marketing and promotional mail is NEVER attention or higher, even when it says urgent or limited time. info_only is never action_needed.\n"
        "intent_type: meeting_request ONLY when the sender clearly asks to meet, book or schedule something. A past meeting, meeting notes, a link, a webinar invitation or a question about an existing meeting is NOT a meeting_request. "
        "Otherwise problem_reported, response_needed, info_delivered or general. "
        + ("If the sender confirms a specific slot from the available list, put it in chosen_slot_iso; if they ask to meet without picking a time, offer 2-3 of the available slots in suggested_reply.\n" if slots else "Do not propose meeting times.\n")
        + "action_owner = who must act next: me = the owner must do or answer something; them = the sender (or someone else) promised or must still do something and the owner is just waiting; none = nobody needs to act.\n"
        "actions: EVERY concrete action the message asks, one entry each: who = \"me\" when the owner must do it, otherwise the person's name; do = the specific action in a few words; due = deadline or \"\". "
        "An action belongs to the owner only if he is named for it, is the only addressee, or the task clearly falls to his role. Another person's action is NOT the owner's. "
        "handoff_to = the name of the person the task is passed to when the message forwards, reassigns or says someone else will take over (else \"\"). "
        "resolves = true only if THIS message says an earlier request in the conversation is now done, approved, cancelled or no longer needed (else false). "
        "next_step = ONE concrete suggestion for the owner (what to do now, or \"wait for X\" / \"nothing to do\"), short.\n"
        "analysis: for info_only/social ONE short line: what it means for the owner and that nothing is needed. For request/question/problem: why it matters and the 1-2 sensible options. Never invent facts.\n"
        f"suggested_reply: ONLY for request, question or problem. For info_only and social leave it empty: the owner does not need to reply. {lang_rule} Never write generic filler.\n"
        f"{agent_tools.WRITING_GUIDE}\n\n"
        'Return ONLY JSON: {"message_type":"info_only|request|question|problem|social","summary":"","request":"",'
        '"intent_type":"meeting_request|problem_reported|response_needed|info_delivered|general",'
        '"priority":"critical|action_needed|attention|not_important","action_owner":"me|them|none",'
        '"actions":[{"who":"me","do":"","due":""}],"handoff_to":"","resolves":false,"next_step":"",'
        '"chosen_slot_iso":"","analysis":"","suggested_reply":""}'
    )
    # Another request may have stored the same message while the AI was busy.
    found = _find_dupe()
    if found is not None:
        return found
    parsed_ai = _extract_json(ai_raw) or {}
    priority = str(parsed_ai.get("priority") or "").strip()
    if priority not in _PRIORITY_RANK:
        # No usable AI answer (backlog import, AI offline, bad JSON): triage by rules
        # instead of marking everything "attention".
        if rules.get("incident"):
            priority = "critical"
        elif rules.get("urgent") or rules.get("ask"):
            priority = "action_needed"
        else:
            priority = "attention"
    raw_action = parsed_ai.get("action_required", priority in ("critical", "action_needed"))
    action_req = raw_action is True or str(raw_action).strip().lower() in ("true", "1", "yes")
    # What the message IS decides whether anything is needed: info only / social never needs an action or a reply.
    mtype = str(parsed_ai.get("message_type") or "").strip().lower()
    if mtype not in ("info_only", "request", "question", "problem", "social"):
        mtype = ""
    request_text = str(parsed_ai.get("request") or "").strip()
    if mtype in ("request", "question") and not request_text:
        mtype = "info_only"  # a request that cannot be named is almost always an invention
    if mtype in ("info_only", "social"):
        request_text = ""
    if mtype:
        action_req = mtype in ("request", "question", "problem") and not addressed_other
        if not action_req and priority in ("critical", "action_needed"):
            priority = "attention" if mtype == "info_only" and not addressed_other else "not_important"
        if action_req and priority in ("not_important", "attention"):
            priority = "action_needed"
        if mtype == "social":
            priority = "not_important"
    # Word banks back up the model: no usable AI answer, or an AI that read a clear, framed request as plain information.
    kinds = list(rules.get("kinds") or []) if kind == "human" else []
    firm = [k for k in kinds if k in ("appointment", "callback", "change", "payment", "send_file", "approval", "join", "delivery", "location")]
    if kinds and (not mtype or (mtype == "info_only" and firm and len(text) < 400 and not request_text)):
        ar_lbl = is_msg_ar
        labels_txt = " / ".join(lexicon.kind_label(k, ar_lbl) for k in (firm or kinds)[:3])
        mtype = "question" if kinds == ["info"] else "request"
        flat_text = re.sub(r"\s+", " ", text).strip()[:110]
        request_text = request_text or f"{labels_txt}: {flat_text}"
        action_req = not addressed_other
        if action_req and priority in ("not_important", "attention"):
            priority = "action_needed"
    analysis = str(parsed_ai.get("analysis") or f"From {sname} on {subj or text[:60]}")
    fallback_greeting = (
        (f"السلام عليكم {clean_person}، شكراً لرسالتك، سأعود إليك قريباً." if has_person_name else "السلام عليكم ورحمة الله، شكراً لرسالتك، سأعود إليك قريباً.")
        if is_msg_ar
        else (f"Hi {clean_person}, thanks for your message. I'll get back to you shortly." if has_person_name else "Hello, thanks for your message. I'll get back to you shortly.")
    )
    reply = str(parsed_ai.get("suggested_reply") or fallback_greeting)
    if not action_req:
        reply = ""  # nothing is asked of the owner: no reply to suggest
    intent = str(parsed_ai.get("intent_type") or "general")
    if mtype in ("info_only", "social") and intent in ("meeting_request", "response_needed", "problem_reported"):
        intent = "info_delivered"
    needs_summary = str(parsed_ai.get("summary") or parsed_ai.get("needs_summary") or text[:140])
    chosen_slot = str(parsed_ai.get("chosen_slot_iso") or "").strip()
    # The AI sometimes sees an appointment where there is none: only trust it when the words ask for one.
    explicit = dialogue_intel.detect_intent(text, offered=bool(chosen_slot)) if kind == "human" else {"intent": "other"}
    if intent == "meeting_request" and explicit["intent"] not in ("appointment", "select"):
        intent = "response_needed" if action_req else "general"
    if explicit["intent"] not in ("appointment", "select"):
        chosen_slot = ""
    owner_raw = str(parsed_ai.get("action_owner") or "").strip().lower()
    if owner_raw not in ("me", "them", "none"):
        owner_raw = "me" if action_req else ("them" if (_PROMISE_RX.search(text.lower()) or lexicon.promises(text)) else "none")
    if mtype and not action_req and owner_raw == "me":
        owner_raw = "none"
    action_owner = owner_raw

    if kind in ("marketing", "commercial", "automated", "automated_important"):
        action_req = False
        reply = ""  # nothing to answer: do not respond
        intent = "info_delivered"
        priority = "attention" if kind == "automated_important" else "not_important"
        label_en = {
            "marketing": "Marketing / promotional message",
            "commercial": "Business or toll-free number",
            "automated": "Automated notification",
            "automated_important": "Automated notice worth a look (security, payment, code or invitation)",
        }[kind]
        label_ar = {
            "marketing": "رسالة تسويقية / دعائية",
            "commercial": "رقم تجاري أو مجاني",
            "automated": "إشعار آلي",
            "automated_important": "إشعار آلي يستحق النظر (أمان أو دفع أو رمز أو دعوة)",
        }[kind]
        action_owner = "none"
        analysis = f"{label_ar} — لا حاجة للرد." if is_msg_ar else f"{label_en} — no reply needed."
        needs_summary = (subj or text[:140])[:140]
    elif addressed_other:
        action_req = False
        action_owner = "none"
        priority = "not_important"
        who = f" ({addr['name']})" if addr["name"] else ""
        analysis = f"Not addressed to {owner}: it is for someone else{who} ({addr['why']}) — FYI only. {analysis}"
    elif group_unaddressed and (action_req or mtype in ("request", "question", "problem")) and priority != "critical":
        action_req = False
        action_owner = "none"
        if _PRIORITY_RANK.get(priority, 1) > _PRIORITY_RANK["attention"]:
            priority = "attention"
        analysis = f"Group chat message that does not name {owner}: not clearly for you. {analysis}"
    elif chosen_slot:
        appt = _book_appointment(st, subj or f"Meeting with {sname}", sname, chosen_slot, source="ai_call")
        if appt:
            analysis = f"Auto-booked appointment at {chosen_slot}. {analysis}"

    row = {
        "id": _alloc_id(st),
        "channel": chan,
        "sender_name": sname,
        "sender_address": saddr,
        "subject": subj,
        "body": text,
        "received_at": time.strftime("%Y-%m-%dT%H:%M:%S"),
        "analysis": analysis,
        "suggested_reply": reply,
        "action_required": 1 if action_req else 0,
        "priority": priority,
        "status": "unread",
        "external_id": ext_id,
        "intent_type": intent,
        "needs_summary": needs_summary,
        "transcript": "",
        "action_owner": "me" if action_req else ("them" if action_owner == "them" else "none"),
        "message_type": mtype if kind == "human" else "info_only",
        "request_text": request_text,
        "addressed_to": addressed_to if kind == "human" else "",
    }
    if kind == "human":
        try:
            _chain_for_row(st, row, parsed_ai, addr, chain_th, owner_variants, text=text, subj=subj, chan=chan, sname=sname, saddr=saddr, is_group=is_group,
                           ext_thread=ext_thread, in_reply_to=in_reply_to, refs=list(refs or []), mid_header=mid_header,
                           mtype=mtype, action_req=action_req, action_owner=action_owner, request_text=request_text, addressed_other=addressed_other,
                           is_ar=is_msg_ar)
        except Exception as exc:  # noqa: BLE001  the chain is an extra: a bug there must never lose a message
            print(f"[chains] {type(exc).__name__}: {exc}")
    if voice_pending and kind == "human":
        row.update(
            message_type="voice_pending", priority="attention", action_required=0, action_owner="none", suggested_reply="",
            needs_summary=("🎤 رسالة صوتية — جارٍ تحويلها إلى نص" if is_msg_ar else "🎤 Voice message — being turned into text"),
            analysis="The audio has to reach your PC to be read. If this stays here, open Settings > Call transcripts on the phone and check WhatsApp voice messages.",
        )
    if kind == "human":
        # The sender asks for a presentation / spreadsheet / report: offer ready prompts for Claude and Gemini.
        doc_kind = agent_tools.detect_doc_request(f"{subj}\n{text}")
        if doc_kind:
            doc_topic, _ = agent_tools.mask_outbound(
                (subj or text[:160]).strip(),
                agent_tools.split_terms(prof.get("confidential_terms", "")),
                [owner, clean_person],
            )
            row["doc_prompts"] = agent_tools.build_doc_prompts(doc_kind, doc_topic, is_msg_ar)
    st["messages"].append(row)
    _record_lifestyle_signal(st, contact_name=sname, topic=f"{chan}:{intent}")
    return row


def _decode_mime_header(val: Any) -> str:
    if not val:
        return ""
    parts: list[str] = []
    try:
        decoded = decode_header(str(val))
    except Exception:
        return str(val).strip()
    for chunk, enc in decoded:
        if isinstance(chunk, bytes):
            parts.append(_safe_decode(chunk, enc))
        else:
            parts.append(str(chunk))
    return "".join(parts).strip()


def _safe_decode(raw: bytes, charset: str | None) -> str:
    """Decodes with the declared charset, tolerating bogus names like 'unknown-8bit'."""
    for cs in (charset, "utf-8", "cp1256", "latin-1"):
        if not cs:
            continue
        try:
            return raw.decode(cs, errors="replace")
        except (LookupError, TypeError):
            continue
    return raw.decode("utf-8", errors="replace")


def _extract_email_body(msg: email.message.Message) -> str:
    if msg.is_multipart():
        for part in msg.walk():
            ctype = part.get_content_type()
            disp = str(part.get("Content-Disposition") or "")
            if ctype == "text/plain" and "attachment" not in disp.lower():
                payload = part.get_payload(decode=True)
                if payload:
                    return _safe_decode(payload, part.get_content_charset()).strip()
        for part in msg.walk():
            if part.get_content_type() == "text/html":
                payload = part.get_payload(decode=True)
                if payload:
                    html = _safe_decode(payload, part.get_content_charset())
                    html = re.sub(r"(?is)<(script|style)[^>]*>.*?</\1>", " ", html)
                    return re.sub(r"\s+", " ", re.sub(r"<[^>]+>", " ", html)).strip()
    else:
        payload = msg.get_payload(decode=True)
        if payload:
            return _safe_decode(payload, msg.get_content_charset()).strip()
    return ""


def _imap_tuples(data: Any) -> list[tuple[bytes, bytes]]:
    """(sequence number, raw bytes) pairs from an imaplib FETCH response."""
    out: list[tuple[bytes, bytes]] = []
    for item in data or []:
        if isinstance(item, tuple) and len(item) >= 2 and isinstance(item[1], (bytes, bytearray)):
            head = bytes(item[0]).split()
            if head:
                out.append((head[0], bytes(item[1])))
    return out


def _imap_collect(
    host: str, port: int, user: str, pwd: str, window: int, known_ids: set[Any], deadline: float,
    ignored: set[str] | None = None,
) -> tuple[list[dict[str, Any]], int, int]:
    """Mail-server part of an IMAP sync; runs WITHOUT STATE_LOCK.

    Returns (new emails newest-first, unread total, candidates still not downloaded).
    Already-imported emails are recognised from their Message-ID header alone (a few
    hundred bytes each) instead of downloading every body again.
    """
    with imaplib.IMAP4_SSL(host, port, timeout=IMAP_TIMEOUT_S) as mail:
        mail.login(user, pwd)
        mail.select("INBOX", readonly=True)
        typ, data = mail.search(None, "UNSEEN")
        if typ != "OK" or not data or not data[0]:
            return [], 0, 0
        ids = data[0].split()
        recent = ids[-window:]

        ext_by_num: dict[bytes, tuple[str, str]] = {}
        skip_nums: set[bytes] = set()
        for i in range(0, len(recent), 200):
            chunk = recent[i:i + 200]
            typ, md = mail.fetch(b",".join(chunk), "(BODY.PEEK[HEADER.FIELDS (MESSAGE-ID FROM)])")
            if typ != "OK":
                continue
            for num, raw in _imap_tuples(md):
                hdr = email.message_from_bytes(raw)
                if ignored:
                    hfrom = _decode_mime_header(hdr.get("From"))
                    if _sender_key(hfrom, parseaddr(hfrom)[1]) in ignored:
                        skip_nums.add(num)
                msg_id = _decode_mime_header(hdr.get("Message-ID")) or f"{user}:{num.decode(errors='ignore')}"
                ext_by_num[num] = (f"imap:{msg_id}", msg_id)

        todo: list[bytes] = []
        for num in reversed(recent):  # newest first
            if num in skip_nums:
                continue
            ext = ext_by_num.get(num)
            if ext is None:
                ext = (f"imap:{user}:{num.decode(errors='ignore')}", f"{user}:{num.decode(errors='ignore')}")
                ext_by_num[num] = ext
            if ext[0] not in known_ids:
                todo.append(num)

        rows: list[dict[str, Any]] = []
        for i in range(0, len(todo), 10):
            if time.time() > deadline:
                break
            chunk = todo[i:i + 10]
            # First 40 KB only: enough for headers and the text part, skips huge attachments.
            typ, md = mail.fetch(b",".join(chunk), "(BODY.PEEK[]<0.40000>)")
            if typ != "OK":
                continue
            got = dict(_imap_tuples(md))
            for num in chunk:
                raw = got.get(num)
                if not raw:
                    continue
                msg = email.message_from_bytes(raw)
                ext_id, msg_id = ext_by_num[num]
                frm = _decode_mime_header(msg.get("From")) or "Unknown"
                _, frm_addr = parseaddr(frm)
                subj = _decode_mime_header(msg.get("Subject")) or "(No subject)"
                body_text = chains.strip_quoted(_extract_email_body(msg)) or subj
                rows.append({
                    "ext_id": ext_id,
                    "msg_id": msg_id,
                    "frm": frm,
                    "frm_addr": frm_addr or frm,
                    "subj": subj,
                    "text": body_text[:4000],
                    "to_h": _decode_mime_header(msg.get("To")),
                    "cc_h": _decode_mime_header(msg.get("Cc")),
                    "in_reply_to": (_decode_mime_header(msg.get("In-Reply-To")).split() or [""])[0],
                    "refs": _decode_mime_header(msg.get("References")).split()[-6:],
                    "bulk": bool(msg.get("List-Unsubscribe") or msg.get("List-Id"))
                    or str(msg.get("Precedence", "")).strip().lower() in ("bulk", "list", "junk"),
                })
        return rows, len(ids), len(todo) - len(rows)


def _ingest_email_batch_locked(st: dict[str, Any], rows: list[dict[str, Any]], t0: float) -> tuple[int, int]:
    """Stores downloaded emails newest-first. Only the first few get a (slow) AI pass;
    the rest are stored straight away so a big mailbox never stalls one request."""
    ids_before = {m.get("id") for m in st["messages"]}
    added = ai_used = 0
    skipped: list[str] = []
    for r in rows:
        use_ai = ai_used < IMAP_MAX_NEW_PER_SYNC and (time.time() - t0) < IMAP_AI_BUDGET_S
        row = _ingest_message_locked(
            st,
            chan="email",
            sname=r["frm"],
            saddr=r["frm_addr"],
            subj=r["subj"],
            text=r["text"],
            ext_id=r["ext_id"],
            to_header=r["to_h"],
            cc_header=r["cc_h"],
            use_ai=use_ai,
            bulk=bool(r.get("bulk")),
            labels=r.get("labels") or (),
            ext_thread=str(r.get("thread_id") or ""),
            in_reply_to=str(r.get("in_reply_to") or ""),
            refs=r.get("refs") or (),
            mid_header=str(r.get("msg_id") or ""),
        )
        if row.get("ignored"):
            skipped.append(r["ext_id"])
            continue
        if r.get("msg_id"):
            row["message_id_header"] = r["msg_id"]
        if row.get("id") not in ids_before:
            added += 1
            if use_ai:
                ai_used += 1
    _remember_skipped(st, skipped)
    return added, ai_used


def _sync_imap_locked(st: dict[str, Any], limit: int = 50) -> tuple[int, str]:
    sec = st.get("email_secrets") or {}
    host = str(sec.get("imap_host", "")).strip()
    port = int(sec.get("imap_port", 993) or 993)
    user = str(sec.get("username", "")).strip()
    pwd = str(sec.get("app_password", "")).strip()
    if not (host and user and pwd):
        return 0, "IMAP email not configured."
    if not _IMAP_BUSY.acquire(blocking=False):
        return 0, "An email sync is already running; it will finish on its own."

    t0 = time.time()
    try:
        window = max(1, min(int(limit), IMAP_WINDOW_MAX))
        known = {m.get("external_id") for m in st["messages"]}
        rows, total, left = _run_unlocked(
            st, _imap_collect, host, port, user, pwd, window, known, t0 + IMAP_FETCH_BUDGET_S,
            _ignored_keys(st),
        )
        if total == 0:
            return 0, "Connected cleanly (0 unread emails)."
        added, ai_used = _ingest_email_batch_locked(st, rows, t0)
        parts = [f"Synced {added} new unread emails via IMAP ({total} unread in the mailbox"]
        parts.append(f", newest {window} checked)." if total > window else ").")
        if ai_used < added:
            parts.append(f" {added - ai_used} stored without AI analysis to keep the sync fast.")
        if left > 0:
            parts.append(f" {left} more will follow on the next sync.")
        return added, "".join(parts)
    except Exception as exc:
        return 0, f"IMAP error: {exc}"
    finally:
        _IMAP_BUSY.release()


def _gmail_get(url: str, token: str, timeout: float) -> dict[str, Any]:
    req = urllib.request.Request(url, headers={"Authorization": f"Bearer {token}"})
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        return json.loads(resp.read().decode("utf-8"))


def _gmail_body_text(payload: dict[str, Any]) -> str:
    """Plain text of a Gmail API message payload (text/plain part, else the HTML part with tags removed)."""
    def walk(p: dict[str, Any], want: str) -> str:
        if str(p.get("mimeType", "")).lower() == want and (p.get("body") or {}).get("data"):
            try:
                raw = base64.urlsafe_b64decode(str(p["body"]["data"]) + "=" * (-len(str(p["body"]["data"])) % 4))
                return raw.decode("utf-8", errors="replace")
            except Exception:
                return ""
        for sub in p.get("parts") or []:
            got = walk(sub, want)
            if got:
                return got
        return ""

    txt = walk(payload, "text/plain").strip()
    if txt:
        return txt
    html = walk(payload, "text/html")
    if html:
        html = re.sub(r"(?is)<(script|style)[^>]*>.*?</\1>", " ", html)
        html = re.sub(r"(?i)<br\s*/?>|</p>|</div>|</li>", "\n", html)
        return re.sub(r"[ \t]+", " ", re.sub(r"<[^>]+>", " ", html)).strip()
    return ""


def _gmail_collect(token: str, known_ids: set[Any], window: int, deadline: float) -> tuple[list[dict[str, Any]], int]:
    """Gmail API part of a sync; runs WITHOUT STATE_LOCK. Returns (new emails newest-first, not downloaded)."""
    ids: list[str] = []
    page = ""
    while len(ids) < window:
        url = (
            "https://gmail.googleapis.com/gmail/v1/users/me/messages?q=is:unread"
            f"&maxResults={min(100, window - len(ids))}"
        )
        if page:
            url += "&pageToken=" + urllib.parse.quote(page)
        data = _gmail_get(url, token, 15)
        ids += [str(i.get("id", "")) for i in (data.get("messages") or []) if i.get("id")]
        page = str(data.get("nextPageToken") or "")
        if not page:
            break
    todo = [i for i in ids if i not in known_ids]

    def one(mid: str) -> dict[str, Any] | None:
        try:
            detail = _gmail_get(
                f"https://gmail.googleapis.com/gmail/v1/users/me/messages/{mid}"
                "?format=metadata&metadataHeaders=From&metadataHeaders=Subject&metadataHeaders=To&metadataHeaders=Cc"
                "&metadataHeaders=Message-ID&metadataHeaders=In-Reply-To&metadataHeaders=References"
                "&metadataHeaders=List-Unsubscribe&metadataHeaders=List-Id&metadataHeaders=Precedence",
                token,
                15,
            )
        except Exception:
            return None
        frm, subj, to_h, cc_h = "Unknown", "(No subject)", "", ""
        bulk = False
        msg_id_h = in_reply = ""
        refs_h: list[str] = []
        for h in (detail.get("payload") or {}).get("headers") or []:
            hn = str(h.get("name", "")).lower()
            if hn in ("list-unsubscribe", "list-id") or (
                hn == "precedence" and str(h.get("value", "")).strip().lower() in ("bulk", "list", "junk")
            ):
                bulk = True
            if hn == "from":
                frm = str(h.get("value", frm))
            elif hn == "subject":
                subj = str(h.get("value", subj))
            elif hn == "to":
                to_h = str(h.get("value", to_h))
            elif hn == "cc":
                cc_h = str(h.get("value", cc_h))
            elif hn == "message-id":
                msg_id_h = str(h.get("value", "")).strip()
            elif hn == "in-reply-to":
                in_reply = (str(h.get("value", "")).split() or [""])[0]
            elif hn == "references":
                refs_h = str(h.get("value", "")).split()[-6:]
        labels = detail.get("labelIds") or []
        text = str(detail.get("snippet") or subj)
        if not bulk and not any(str(x).startswith("CATEGORY_") and x != "CATEGORY_PERSONAL" for x in labels):
            # A person's mail: read the whole text (the snippet is only the first ~200 characters, so a task further down was missed).
            try:
                full = _gmail_get(f"https://gmail.googleapis.com/gmail/v1/users/me/messages/{mid}?format=full", token, 20)
                body = chains.strip_quoted(_gmail_body_text(full.get("payload") or {}))
                if body:
                    text = body[:4000]
            except Exception:
                pass
        return {
            "ext_id": mid, "msg_id": msg_id_h, "frm": frm, "frm_addr": frm, "subj": subj,
            "text": text, "to_h": to_h, "cc_h": cc_h,
            "bulk": bulk, "labels": labels, "thread_id": str(detail.get("threadId") or ""), "in_reply_to": in_reply, "refs": refs_h,
        }

    rows: list[dict[str, Any]] = []
    with ThreadPoolExecutor(max_workers=6) as pool:
        for i in range(0, len(todo), 12):
            if time.time() > deadline:
                break
            rows += [r for r in pool.map(one, todo[i:i + 12]) if r]
    return rows, len(todo) - len(rows)


def _sync_gmail_locked(st: dict[str, Any], token: str, limit: int = 100) -> tuple[int, str]:
    if not _GMAIL_BUSY.acquire(blocking=False):
        return 0, "A Gmail sync is already running; it will finish on its own."
    t0 = time.time()
    try:
        window = max(1, min(int(limit), IMAP_WINDOW_MAX))
        known = {m.get("external_id") for m in st["messages"]} | set(st.get("skipped_ext_ids", []))
        rows, left = _run_unlocked(st, _gmail_collect, token, known, window, t0 + IMAP_FETCH_BUDGET_S)
        added, ai_used = _ingest_email_batch_locked(st, rows, t0)
        msg = f"Synced {added} new unread Gmail emails."
        if ai_used < added:
            msg += f" {added - ai_used} stored without AI analysis to keep the sync fast."
        if left > 0:
            msg += f" {left} more will follow on the next sync."
        return added, msg
    except urllib.error.HTTPError as exc:
        return 0, f"Gmail error: HTTP {exc.code}" + (" (sign in to Google again)" if exc.code in (401, 403) else "")
    except Exception as exc:
        return 0, f"Gmail error: {exc}"
    finally:
        _GMAIL_BUSY.release()


def _send_smtp_email(st: dict[str, Any], to_addr: str, subject: str, body: str, in_reply_to: str = "") -> tuple[bool, str]:
    sec = st.get("email_secrets") or {}
    host = str(sec.get("smtp_host", "")).strip()
    port = int(sec.get("smtp_port", 465) or 465)
    user = str(sec.get("username", "")).strip()
    pwd = str(sec.get("app_password", "")).strip()
    _, clean_to = parseaddr(to_addr)
    recipient = clean_to or to_addr.strip()
    if not (host and user and pwd and "@" in recipient):
        return False, "SMTP not configured or invalid recipient"

    msg = EmailMessage()
    msg["From"] = user
    msg["To"] = recipient
    msg["Subject"] = subject if subject.lower().startswith("re:") else f"Re: {subject or 'Message'}"
    if in_reply_to:
        msg["In-Reply-To"] = in_reply_to
        msg["References"] = in_reply_to
    msg.set_content(body)

    try:
        if port == 465:
            with smtplib.SMTP_SSL(host, port, timeout=15) as server:
                server.login(user, pwd)
                server.send_message(msg)
        else:
            with smtplib.SMTP(host, port, timeout=15) as server:
                server.starttls()
                server.login(user, pwd)
                server.send_message(msg)
        return True, "sent_via_smtp"
    except Exception as exc:
        return False, str(exc)


def _fetch_weather(lat: float, lon: float, city: str) -> dict[str, Any]:
    try:
        url = (
            f"https://api.open-meteo.com/v1/forecast?latitude={lat}&longitude={lon}"
            "&current=temperature_2m,relative_humidity_2m,wind_speed_10m"
        )
        with urllib.request.urlopen(url, timeout=6) as resp:
            cur = json.loads(resp.read().decode("utf-8")).get("current", {})
            return {
                "city": city,
                "temperature_c": cur.get("temperature_2m"),
                "humidity_pct": cur.get("relative_humidity_2m"),
                "wind_kmh": cur.get("wind_speed_10m"),
            }
    except Exception:
        return {"city": city, "temperature_c": None}


def _fetch_prayers(city: str, country: str, lat: float, lon: float) -> dict[str, str]:
    try:
        url = f"https://api.aladhan.com/v1/timings?latitude={lat}&longitude={lon}&method=4"
        with urllib.request.urlopen(url, timeout=6) as resp:
            timings = json.loads(resp.read().decode("utf-8")).get("data", {}).get("timings", {})
            return {k: str(timings[k]) for k in ("Fajr", "Sunrise", "Dhuhr", "Asr", "Maghrib", "Isha") if k in timings}
    except Exception:
        return {}


def _fetch_nearby_places(lat: float, lon: float, walking_tracks: bool = False) -> list[dict[str, str]]:
    filt = (
        f'(node(around:3000,{lat},{lon})["leisure"~"park|track"];'
        f'way(around:3000,{lat},{lon})["leisure"~"park|track"];'
        f'way(around:2000,{lat},{lon})["highway"~"footway|pedestrian|path"]["name"];)'
        if walking_tracks
        else f'(node(around:2000,{lat},{lon})["amenity"~"mosque|restaurant|cafe|pharmacy|hospital"];'
        f'node(around:2000,{lat},{lon})["leisure"="fitness_centre"];)'
    )
    query = f"[out:json][timeout:8];{filt};out center 15;"
    data = urllib.parse.urlencode({"data": query}).encode("utf-8")
    for mirror in (
        "https://overpass-api.de/api/interpreter",
        "https://overpass.kumi.systems/api/interpreter",
        "https://maps.mail.ru/osm/tools/overpass/api/interpreter",
    ):
        try:
            req = urllib.request.Request(
                mirror,
                data=data,
                headers={"Content-Type": "application/x-www-form-urlencoded"},
                method="POST",
            )
            with urllib.request.urlopen(req, timeout=8) as resp:
                elements = json.loads(resp.read().decode("utf-8")).get("elements", [])
                seen: set[str] = set()
                results: list[dict[str, str]] = []
                for el in elements:
                    tags = el.get("tags") or {}
                    name = str(tags.get("name:en") or tags.get("name") or "").strip()
                    if not name or name in seen:
                        continue
                    seen.add(name)
                    kind = str(tags.get("leisure") or tags.get("amenity") or tags.get("highway") or "place")
                    results.append({"name": name, "type": kind})
                    if len(results) >= 10:
                        break
                return results
        except Exception:
            continue
    return []


def _slim_message(m: dict[str, Any]) -> dict[str, Any]:
    body = str(m.get("body", ""))
    return {
        "channel": m.get("channel"),
        "from": m.get("sender_name"),
        "subject": m.get("subject"),
        "priority": m.get("priority"),
        "status": m.get("status"),
        "summary": m.get("needs_summary"),
        "body": body[:400] + ("…" if len(body) > 400 else ""),
        "received_at": m.get("received_at"),
    }


def _slim_call(c: dict[str, Any]) -> dict[str, Any]:
    tr = str(c.get("transcript", ""))
    return {
        "caller": c.get("caller_number"),
        "when": c.get("started_at"),
        "status": c.get("status"),
        "appointment_id": c.get("appointment_id"),
        "transcript": tr[-400:],
    }


_AR_DIGITS = str.maketrans("٠١٢٣٤٥٦٧٨٩", "0123456789")


def _parse_time_of_day(text: str) -> str | None:
    """'18:00', '7:30 pm', '6 pm', '٦ مساءً' -> 'HH:MM' (24h); bare numbers are ignored."""
    t = text.translate(_AR_DIGITS).lower().replace("٫", ":")
    rx = re.compile(
        r"(?<!\d)(\d{1,2})(?:[:.](\d{2}))?\s*"
        r"(?:(a\.?m\.?|p\.?m\.?|صباحاً|صباحا|مساءً|مساء|الظهر|العصر|الليل|ص|م)(?![\u0600-\u06FFa-z]))?(?!\d)"
    )
    for m in rx.finditer(t):
        has_min = m.group(2) is not None
        marker = (m.group(3) or "").replace(".", "")
        if not has_min and not marker:
            continue
        h, mi = int(m.group(1)), int(m.group(2) or 0)
        is_pm = marker == "pm" or marker.startswith("مساء") or marker in ("م", "العصر", "الليل") or (marker == "الظهر" and h < 12)
        is_am = marker == "am" or marker.startswith("صباح") or marker == "ص"
        if is_pm and h < 12:
            h += 12
        if is_am and h == 12:
            h = 0
        if 0 <= h <= 23 and 0 <= mi <= 59:
            return f"{h:02d}:{mi:02d}"
    return None


# --------------------------------------------------------------------------- call archive (transcripts)

_ARCHIVE: Any = None
_ARCHIVE_LOCK = threading.Lock()


def _archive_owner_terms() -> tuple[str, list[str]]:
    """Owner name plus names the speech engine should spell correctly (people from messages and appointments)."""
    with STATE_LOCK:
        st = _load_state()
        owner = str(st["profile"].get("name", "") or "")
        names: list[str] = []
        for m in st.get("messages", [])[-60:]:
            n = str(m.get("sender_name", "")).strip()
            if n and "@" not in n and not n.isdigit() and n not in names:
                names.append(n)
        for a in st.get("appointments", [])[-30:]:
            n = str(a.get("with_person", "")).strip()
            if n and n not in names:
                names.append(n)
    return owner, names[:20]


def _archive_twilio_pending() -> list[dict[str, Any]]:
    """Calls Personaa answered that have finished (hung up / idle for 2 minutes) and are not archived yet."""
    out: list[dict[str, Any]] = []
    changed = False
    now = time.time()
    with STATE_LOCK:
        st = _load_state()
        for row in st.get("calls", []):
            if not row.get("call_sid") or row.get("archived"):
                continue
            try:
                started = datetime.fromisoformat(str(row.get("started_at", ""))).timestamp()
            except ValueError:
                started = now
            if now - started > 7 * 86400:
                continue
            last = float(row.get("last_at") or started)
            if row.get("status") != "completed" and now - last < 120:
                continue
            if "Caller:" not in str(row.get("transcript", "")):
                row["archived"] = True  # nobody spoke: nothing to archive
                changed = True
                continue
            out.append(dict(row))
        if changed:
            _save_state(st)
    return out


def _archive_twilio_done(call_sid: str) -> None:
    with STATE_LOCK:
        st = _load_state()
        for row in st.get("calls", []):
            if row.get("call_sid") == call_sid:
                row["archived"] = True
        _save_state(st)


_VOICE_PLACEHOLDER_RX = re.compile(r"🎤|voice message|رسالة صوتية|رساله صوتيه|\bptt\b|\baudio\b|🎧", re.IGNORECASE)


def _archive_on_voice_note(rec: dict[str, Any]) -> None:
    """A WhatsApp voice note has been turned into text: replace the "🎤 Voice message" placeholder in the Inbox with the
    real words, so the normal triage (priority, who must act, suggested reply, appointment) runs on what was said."""
    text = str(rec.get("text", "")).strip()
    if len(text) < 3:
        return
    number = str(rec.get("caller_number", "")).strip()
    name = str(rec.get("caller_name", "")).strip() or number or "WhatsApp contact"
    addr = number or name
    with STATE_LOCK:
        st = _load_state()
        now = datetime.now()
        keep = []
        for m in st["messages"]:
            body = str(m.get("body", ""))
            try:
                age = (now - datetime.fromisoformat(str(m.get("received_at", "")))).total_seconds()
            except ValueError:
                age = 1e9
            if (
                str(m.get("channel", "")).lower() == "whatsapp"
                and str(m.get("status", "")) == "unread"
                and str(m.get("sender_name", "")).strip().lower() == name.lower()
                and len(body) < 60
                and _VOICE_PLACEHOLDER_RX.search(body)
                and 0 <= age < 1800
            ):
                continue  # the placeholder captured from the notification
            keep.append(m)
        st["messages"] = keep
        row = _ingest_message_locked(
            st, chan="whatsapp", sname=name, saddr=addr, subj="Voice message", text=text, ext_id=f"voicenote:{rec.get('id', '')}",
        )
        if isinstance(row, dict) and row.get("id"):
            row["transcript"] = text
        _save_state(st)


def _call_archive() -> Any:
    global _ARCHIVE
    with _ARCHIVE_LOCK:
        if _ARCHIVE is None:
            host = call_archive.Host()
            host.llm = lambda prompt: ollama_chat(prompt, timeout=150)
            host.owner_and_terms = _archive_owner_terms
            host.twilio_pending = _archive_twilio_pending
            host.twilio_done = _archive_twilio_done
            host.on_voice_note = _archive_on_voice_note
            _ARCHIVE = call_archive.Archive(DATA_DIR, host)
            _ARCHIVE.start()
        return _ARCHIVE


def _apply_call_suggestion(rec: dict[str, Any], sug: dict[str, Any]) -> tuple[bool, str, int | None]:
    """Creates the appointment / reminder / goal behind one suggestion. Returns (ok, message, new_id)."""
    title = str(sug.get("title", "")).strip()
    kind = str(sug.get("type", "task"))
    date, tm = str(sug.get("date", "")), str(sug.get("time", ""))
    person = str(sug.get("person", "") or rec.get("caller_name") or rec.get("caller_number") or "")
    today = datetime.now().strftime("%Y-%m-%d")
    with STATE_LOCK:
        st = _load_state()
        new_id: int | None = None
        if kind == "goal":
            row = {
                "id": _alloc_id(st), "title": title, "category": "personal", "target_date": date, "progress_pct": 0,
                "reminder_hhmm": "09:00", "last_tip": "", "last_tip_at": datetime.now().isoformat(), "status": "active",
                "priority": "serious", "horizon": "lifetime",
            }
            st["goals"].append(row)
            _record_lifestyle_signal(st, goal_category="personal", topic=f"goal:serious:{title}")
            new_id = row["id"]
        elif kind == "reminder" and (not date or date == today):
            row = {"id": _alloc_id(st), "title": title, "time_hhmm": tm or "18:00"}
            st.setdefault("reminders", []).append(row)
            new_id = row["id"]
        elif kind == "task" and not date:
            row = {"id": _alloc_id(st), "title": title, "time_hhmm": tm or "09:00"}
            st.setdefault("reminders", []).append(row)
            new_id = row["id"]
        else:
            # Meetings, and dated tasks/reminders: they become calendar items so they alert and show in the brief.
            label = title if kind == "appointment" else f"To do: {title}"
            start = f"{date}T{tm or ('09:00' if kind != 'appointment' else '10:00')}"
            appt = _book_appointment(st, label, person, start, source="call_action", duration_minutes=30 if kind == "appointment" else 15)
            if appt is None:
                return False, "That time is in your sleeping hours, already passed or clashes with another appointment.", None
            new_id = appt["id"]
        _save_state(st)
    return True, "Added.", new_id


class PersonaaHandler(BaseHTTPRequestHandler):
    server_version = "PersonaaPC/1.1"

    def _send_json(self, code: int, data: Any) -> None:
        raw = json.dumps(data, ensure_ascii=False).encode("utf-8")
        gz = False
        # Large answers (such as the message list) are compressed when the client accepts it: saves mobile data.
        if len(raw) > 1024 and "gzip" in (self.headers.get("Accept-Encoding") or "").lower():
            raw = gzip.compress(raw, 5)
            gz = True
        self.send_response(code)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        if gz:
            self.send_header("Content-Encoding", "gzip")
        self.send_header("Content-Length", str(len(raw)))
        self.end_headers()
        self.wfile.write(raw)

    def _send_bytes(self, code: int, ctype: str, data: bytes, headers: dict[str, str] | None = None) -> None:
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(data)))
        for hk, hv in (headers or {}).items():
            self.send_header(hk, hv)
        self.end_headers()
        self.wfile.write(data)

    def _read_any_json(self) -> Any:
        length = int(self.headers.get("Content-Length", "0") or 0)
        if length <= 0:
            return {}
        raw = self.rfile.read(length).decode("utf-8", errors="replace")
        try:
            return json.loads(raw)
        except json.JSONDecodeError:
            return {}

    def _safe(self, fn: Any) -> None:
        """One failing request must answer with JSON, never drop the connection."""
        try:
            fn()
        except (BrokenPipeError, ConnectionResetError):
            pass
        except Exception as exc:  # noqa: BLE001
            print(f"[error] {self.command} {self.path}: {exc!r}")
            try:
                self._send_json(500, {"error": f"Server error: {exc}"})
            except Exception:
                pass

    def do_GET(self) -> None:
        self._safe(self._do_GET)

    def do_PUT(self) -> None:
        self._safe(self._do_PUT)

    def do_PATCH(self) -> None:
        self._safe(self._do_PATCH)

    def do_DELETE(self) -> None:
        self._safe(self._do_DELETE)

    def do_POST(self) -> None:
        self._safe(self._do_POST)

    def log_message(self, format: str, *args: Any) -> None:  # noqa: A002
        # Quieter console: skip the noisy per-request lines for health checks.
        if "/health" not in str(args[0] if args else ""):
            super().log_message(format, *args)

    def _check_auth(self) -> bool:
        tok = self.headers.get("X-PA-Token", "").strip()
        if secrets.compare_digest(tok.encode("utf-8"), API_TOKEN.encode("utf-8")):
            return True
        self._send_json(401, {"error": "Unauthorized: invalid X-PA-Token"})
        return False

    def _do_GET(self) -> None:
        parsed = urllib.parse.urlparse(self.path)
        path = parsed.path.rstrip("/") or "/"

        if path == "/health":
            ollama_ok, installed = _ollama_tags()
            self._send_json(200, {
                "ok": True,
                "mode": "local_pc",
                "remote_url": REMOTE_URL,
                "ollama_connected": ollama_ok,
                "ollama_model": _pick_ollama_model(),
                "installed_models": installed,
                "documents_ready": all(importlib.util.find_spec(m) is not None for m in ("docx", "pptx", "openpyxl", "pypdf")),
                "ocr_ready": ocr_engine.find_tesseract() is not None and importlib.util.find_spec("pypdfium2") is not None,
                "models": models.status(),
                "kokoro_available": importlib.util.find_spec("kokoro") is not None,
                "piper_arabic_available": (importlib.util.find_spec("piper") is not None or importlib.util.find_spec("piper_tts") is not None),
            })
            return

        m_dl = re.fullmatch(r"/documents/([^/]+)/download", path)
        if m_dl:
            # opened by the phone's browser/downloader: authorised by a short-lived signed link, not the header token
            if not docs_service.verify(API_TOKEN, m_dl.group(1), parsed.query):
                self._send_json(403, {"error": "This download link expired. Open the file again from the app."})
                return
            lib = docs_service.library(DATA_DIR)
            ent = lib.get(urllib.parse.unquote(m_dl.group(1)))
            if not ent:
                self._send_json(404, {"error": "File not found"})
                return
            self._send_bytes(
                200, docs_service.docgen.mime_for(ent["kind"]), (lib.files / ent["file"]).read_bytes(),
                {"Content-Disposition": docs_service.content_disposition(ent["file"])},
            )
            return

        if not self._check_auth():
            return

        if path.startswith("/call-archive"):
            self._call_archive_get(path, parsed)
            return

        if path == "/documents" or path.startswith("/documents/"):
            try:
                lib = docs_service.library(DATA_DIR)
                m_link = re.fullmatch(r"/documents/([^/]+)/link", path)
                if path == "/documents/settings":
                    self._send_json(200, docs_service.drive_info(DATA_DIR))
                elif path == "/documents/job":
                    self._send_json(200, docs_service.job_notice(lib))
                elif path == "/documents":
                    self._send_json(200, docs_service.listing(lib))
                elif m_link:
                    ent = lib.get(urllib.parse.unquote(m_link.group(1)))
                    if not ent:
                        self._send_json(404, {"error": "File not found"})
                    else:
                        self._send_json(200, {"path": docs_service.link_path(API_TOKEN, ent["id"]), "file": ent["file"], "kind": ent["kind"]})
                else:
                    self._send_json(404, {"error": "Not found"})
            except Exception as exc:  # a missing python-docx etc. must be a clear message, not a dropped connection
                self._send_json(500, {"error": str(exc)})
            return

        with STATE_LOCK:
            st = _load_state()
            if path == "/profile":
                self._send_json(200, st["profile"])
            elif path == "/messages":
                msgs = list(reversed(st["messages"]))
                try:
                    lim = int((urllib.parse.parse_qs(parsed.query).get("limit") or ["0"])[0])
                except ValueError:
                    lim = 0
                self._send_json(200, chains.decorate(st, msgs[:lim] if lim > 0 else msgs))
            elif path == "/threads":
                qs = urllib.parse.parse_qs(parsed.query)
                self._send_json(200, chains.list_chains(st, (qs.get("status") or [""])[0]))
            elif re.fullmatch(r"/threads/[^/]+", path):
                th = chains.store(st).get(urllib.parse.unquote(path.split("/")[2]))
                if th is None:
                    self._send_json(404, {"error": "Conversation not found"})
                else:
                    self._send_json(200, chains.detail(st, th))
            elif path == "/calls":
                self._send_json(200, list(reversed(st["calls"])))
            elif path == "/ignored-senders":
                self._send_json(200, st.get("ignored_senders", []))
            elif path == "/appointments":
                self._send_json(200, sorted(st["appointments"], key=lambda a: a.get("start_iso", "")))
            elif path == "/goals":
                self._send_json(200, list(reversed(st["goals"])))
            elif path == "/reminders":
                self._send_json(200, st.get("reminders", []))
            elif path == "/voices/kokoro":
                self._send_json(200, KOKORO_VOICES)
            else:
                self._send_json(404, {"error": f"Unknown endpoint: {path}"})

    def _do_PUT(self) -> None:
        if not self._check_auth():
            return
        path = urllib.parse.urlparse(self.path).path.rstrip("/")
        raw_payload = self._read_any_json()
        body = raw_payload if isinstance(raw_payload, dict) else {}
        with STATE_LOCK:
            st = _load_state()
            if path == "/profile":
                sec = st.setdefault("email_secrets", _default_state()["email_secrets"])
                for sk, pk in (
                    ("imap_host", "email_imap_host"),
                    ("smtp_host", "email_smtp_host"),
                    ("username", "email_username"),
                ):
                    if pk in body:
                        sec[sk] = str(body[pk]).strip()
                if "email_imap_port" in body:
                    sec["imap_port"] = int(body["email_imap_port"] or 993)
                if "email_smtp_port" in body:
                    sec["smtp_port"] = int(body["email_smtp_port"] or 465)
                if "email_app_password" in body and str(body["email_app_password"]).strip():
                    sec["app_password"] = str(body["email_app_password"]).strip()
                for k, v in body.items():
                    if k not in ("gemini_api_key", "openai_api_key", "twilio_account_sid", "twilio_auth_token", "home_assistant_token", "email_app_password"):
                        st["profile"][k] = v
                st["profile"]["email_configured"] = bool(
                    sec.get("imap_host") and sec.get("username") and sec.get("app_password")
                )
                _save_state(st)
                self._send_json(200, st["profile"])
            else:
                self._send_json(404, {"error": f"Unknown PUT: {path}"})

    def _do_PATCH(self) -> None:
        if not self._check_auth():
            return
        path = urllib.parse.urlparse(self.path).path.rstrip("/")
        raw_payload = self._read_any_json()
        body = raw_payload if isinstance(raw_payload, dict) else {}
        with STATE_LOCK:
            st = _load_state()
            m_msg = re.fullmatch(r"/messages/(\d+)", path)
            m_goal = re.fullmatch(r"/goals/(\d+)", path)
            if m_msg:
                mid = int(m_msg.group(1))
                for m in st["messages"]:
                    if m["id"] == mid:
                        if "priority" in body and body["priority"] in ("critical", "action_needed", "attention", "not_important"):
                            m["priority"] = body["priority"]
                            m["action_required"] = 1 if body["priority"] in ("critical", "action_needed") else 0
                            if m["action_required"]:
                                m["action_owner"] = "me"
                        if "status" in body and body["status"] in ("unread", "done", "replied", "archived"):
                            if body["status"] != m.get("status"):
                                chains.on_message_status(st, m, body["status"])
                            m["status"] = body["status"]
                        _save_state(st)
                        self._send_json(200, m)
                        return
                self._send_json(404, {"error": "Message not found"})
            elif m_goal:
                gid = int(m_goal.group(1))
                for g in st["goals"]:
                    if g["id"] == gid:
                        pct = max(0, min(100, int(body.get("progress_pct", g.get("progress_pct", 0)))))
                        g["progress_pct"] = pct
                        if pct >= 100:
                            g["status"] = "completed"
                        elif g.get("status") == "completed":
                            g["status"] = "active"
                        _save_state(st)
                        self._send_json(200, g)
                        return
                self._send_json(404, {"error": "Goal not found"})
            else:
                self._send_json(404, {"error": f"Unknown PATCH: {path}"})

    def _call_archive_get(self, path: str, parsed: Any) -> None:
        arc = _call_archive()
        if path == "/call-archive":
            q = (urllib.parse.parse_qs(parsed.query).get("q") or [""])[0]
            self._send_json(200, {"settings": arc.settings(), "engine": call_stt.status(), "items": arc.list(q)})
            return
        if path == "/call-archive/settings":
            self._send_json(200, {"settings": arc.settings(), "engine": call_stt.status()})
            return
        m = re.fullmatch(r"/call-archive/([\w-]+)", path)
        rec = arc.get(m.group(1)) if m else None
        if rec is None:
            self._send_json(404, {"error": "Call not found"})
        else:
            self._send_json(200, rec)

    def _call_archive_upload(self, parsed: Any) -> None:
        arc = _call_archive()
        prm = {k: v[0] for k, v in urllib.parse.parse_qs(parsed.query).items() if v}
        source = prm.get("source", "phone_recording")
        length = int(self.headers.get("Content-Length", "0") or 0)
        if not arc.source_enabled(source if source in call_archive.SOURCES else "phone_recording"):
            self._send_json(403, {"error": "Call transcripts are switched off. Turn them on in Settings > Call transcripts."})
            return
        if length <= 0 or length > call_archive.MAX_UPLOAD:
            self._send_json(400 if length <= 0 else 413, {"error": "Recording is empty or larger than 300 MB."})
            return
        data = self.rfile.read(length)
        name = prm.get("name", "")
        meta = {
            "source": source, "client_key": prm.get("key", ""), "started_at": prm.get("started", ""),
            "caller_name": prm.get("caller_name", ""), "caller_number": prm.get("caller_number", ""),
            "ext": name.rsplit(".", 1)[-1] if "." in name else "m4a",
        }
        self._send_json(200, arc.submit_audio(data, meta))

    def _call_archive_post(self, path: str, body: dict[str, Any]) -> None:
        arc = _call_archive()
        if path == "/call-archive/settings":
            self._send_json(200, arc.set_settings(body))
            return
        m = re.fullmatch(r"/call-archive/([\w-]+)/(suggestion|translate|retry)", path)
        rec = arc.get(m.group(1)) if m else None
        if not m or rec is None:
            self._send_json(404, {"error": "Call not found"})
            return
        rid, action = m.group(1), m.group(2)
        if action == "translate":
            ok = arc.request_translation(rid, str(body.get("to", "")))
            self._send_json(200 if ok else 400, {"queued": ok})
        elif action == "retry":
            if rec.get("status") == "error":
                arc._set(rid, status="queued", error="")
                arc.q.put(("audio" if rec.get("source") != "twilio" else "text", rid))
            self._send_json(200, {"queued": True})
        else:
            sid = str(body.get("suggestion_id", ""))
            sug = next((x for x in rec.get("suggestions", []) if x.get("id") == sid), None)
            if sug is None:
                self._send_json(404, {"error": "Suggestion not found"})
            elif str(body.get("action", "add")) == "dismiss":
                self._send_json(200, {"suggestion": arc.mark_suggestion(rid, sid, "dismissed")})
            else:
                ok, msg, new_id = _apply_call_suggestion(rec, sug)
                if ok:
                    arc.mark_suggestion(rid, sid, "added")
                    self._send_json(200, {"ok": True, "id": new_id, "type": sug.get("type")})
                else:
                    self._send_json(400, {"error": msg})

    def _do_DELETE(self) -> None:
        if not self._check_auth():
            return
        path = urllib.parse.urlparse(self.path).path.rstrip("/")
        mc = re.fullmatch(r"/call-archive/([\w-]+)", path)
        if mc:
            self._send_json(200, {"deleted": _call_archive().delete(mc.group(1))})
            return
        m = re.fullmatch(r"/(goals|messages|appointments)/(\d+)", path)
        if not m:
            self._send_json(404, {"error": f"Unknown DELETE: {path}"})
            return
        coll, rid = m.group(1), int(m.group(2))
        with STATE_LOCK:
            st = _load_state()
            st[coll] = [x for x in st.get(coll, []) if x.get("id") != rid]
            _save_state(st)
        self._send_json(200, {"deleted": rid})

    def _do_POST(self) -> None:
        parsed = urllib.parse.urlparse(self.path)
        path = parsed.path.rstrip("/")

        if path == "/twilio/voice":
            length = int(self.headers.get("Content-Length", "0") or 0)
            raw_form = self.rfile.read(length).decode("utf-8", errors="replace")
            form = urllib.parse.parse_qs(raw_form)
            call_sid = (form.get("CallSid") or [f"tw_{int(time.time())}"])[0]
            caller = (form.get("From") or ["Caller"])[0]
            speech = (form.get("SpeechResult") or [""])[0]
            with STATE_LOCK:
                st = _load_state()
                owner = str(st["profile"].get("name", "User"))
                slots = _find_free_slots(st, days=2)
                row = next((c for c in st["calls"] if c.get("call_sid") == call_sid), None)
                if row is None:
                    row = {
                        "id": _alloc_id(st),
                        "call_sid": call_sid,
                        "caller_number": caller,
                        "started_at": time.strftime("%Y-%m-%dT%H:%M:%S"),
                        "transcript": "",
                        "appointment_id": None,
                        "status": "in_progress",
                    }
                    st["calls"].append(row)
                if speech:
                    row["transcript"] += f"Caller: {speech}\n"
                row["last_at"] = int(time.time())
                transcript_so_far = row["transcript"]
                ai_raw = ollama_chat_unlocked(
                    st,
                    f"You are {owner}'s polite phone secretary. Reply in 1-2 short spoken sentences.\n"
                    f"Free slots: {json.dumps(slots[:5])}\n"
                    f"Transcript:\n{transcript_so_far}\nCaller ({caller}) just said: {speech or 'Connected'}\n"
                    'Return ONLY JSON: {"say": "...", "chosen_slot_iso": "", "done": false}',
                    timeout=12,
                )
                row = next((c for c in st["calls"] if c.get("call_sid") == call_sid), None) or row
                if row not in st["calls"]:
                    st["calls"].append(row)
                parsed_ai = _extract_json(ai_raw) or {}
                say = str(parsed_ai.get("say") or f"Hello, you reached {owner}'s assistant. How may I help you today?")
                chosen = str(parsed_ai.get("chosen_slot_iso") or "")
                done = parsed_ai.get("done") is True
                if chosen:
                    appt = _book_appointment(st, f"Call with {caller}", caller, chosen, source="twilio_ai")
                    if appt:
                        row["appointment_id"] = appt["id"]
                row["transcript"] += f"Assistant: {say}\n"
                if done:
                    row["status"] = "completed"
                _save_state(st)
            twiml = (
                '<?xml version="1.0" encoding="UTF-8"?>'
                "<Response>"
                + (
                    f"<Say>{xml_escape(say)}</Say><Hangup/>"
                    if done
                    else f'<Gather input="speech" timeout="4" action="/twilio/voice" method="POST"><Say>{xml_escape(say)}</Say></Gather>'
                )
                + "</Response>"
            ).encode("utf-8")
            self._send_bytes(200, "application/xml; charset=utf-8", twiml)
            return

        if not self._check_auth():
            return

        if path == "/call-archive/upload":
            self._call_archive_upload(parsed)
            return

        if path == "/voice/transcribe":
            # Phone microphone -> Whisper on this PC (better than the phone's built-in dictation, Arabic + English).
            prm_ = {k: v[0] for k, v in urllib.parse.parse_qs(parsed.query).items() if v}
            length_ = int(self.headers.get("Content-Length", "0") or 0)
            if length_ <= 1000 or length_ > 20 * 1024 * 1024:
                self._send_json(400, {"error": "No audio received."})
                return
            if not call_stt.status()["installed"]:
                self._send_json(503, {"error": "The speech engine is not installed on the PC (run start_pc_server.bat)."})
                return
            lang_ = prm_.get("lang", "").lower()[:2]
            lang_ = lang_ if lang_ in ("ar", "en") else None
            data_ = self.rfile.read(length_)
            with tempfile.TemporaryDirectory(prefix="pa_cmd_") as td_:
                wav_ = Path(td_) / "cmd.wav"
                wav_.write_bytes(data_)
                try:
                    owner_, terms_ = _archive_owner_terms()
                except Exception:
                    owner_, terms_ = "", []
                terms_ = [t for t in ["Personaa", "Ollama", "PowerPoint", "Excel", "Word", owner_] + list(terms_ or []) if t]
                try:
                    res_ = call_stt.transcribe(wav_, _call_archive().models, terms_[:20], lang_, base_prompt=call_stt._COMMAND_PROMPT)
                except Exception as exc:
                    self._send_json(500, {"error": f"{type(exc).__name__}: {exc}"})
                    return
            self._send_json(200, {"text": (res_.get("text") or "").replace("\n", " ").strip(), "language": res_.get("language", ""),
                                  "model": res_.get("model", "")})
            return

        if path == "/documents/upload":
            name_ = (urllib.parse.parse_qs(parsed.query).get("name") or [""])[0]
            length_ = int(self.headers.get("Content-Length", "0") or 0)
            if length_ <= 0 or length_ > docs_service.MAX_UPLOAD:
                self._send_json(400 if length_ <= 0 else 413, {"error": "The file is empty or larger than 60 MB."})
                return
            data_ = self.rfile.read(length_)
            try:
                self._send_json(200, docs_service.save_upload(docs_service.library(DATA_DIR), name_, data_))
            except docs_service.docgen.DocError as exc:
                self._send_json(400, {"error": str(exc)})
            except Exception as exc:
                self._send_json(500, {"error": f"{type(exc).__name__}: {exc}"})
            return

        raw_payload = self._read_any_json()
        body = raw_payload if isinstance(raw_payload, dict) else {}

        if path.startswith("/call-archive"):
            self._call_archive_post(path, body)
            return

        if path == "/documents/summarize":
            try:
                lib = docs_service.library(DATA_DIR)
                ent = lib.get(str(body.get("id") or body.get("name") or ""))
                if not ent:
                    self._send_json(404, {"error": "File not found"})
                    return
                q_ = str(body.get("question", "")).strip()
                ar_ = bool(body.get("arabic", False))
                llm2 = lambda p_, t_=80: ollama_chat(p_, t_) or ""  # noqa: E731
                ex = docs_service.docreader.extract(lib.files / ent["file"])
                text_ = (docs_service.docreader.answer(llm2, ex, ent["file"], q_, ar_) if q_
                         else docs_service.docreader.summarize(llm2, ex, ent["file"], ar_))
                docs_service.remember(ent)
                self._send_json(200, {"file": ent["file"], "summary": text_, "pages": ex.get("pages", 0)})
            except docs_service.docreader.Pending as pend:
                self._send_json(202, {"pending": True, "done": pend.done, "total": pend.total, "message": "Still reading the scan with OCR; ask again shortly."})
            except docs_service.docreader.ReadError as exc:
                self._send_json(400, {"error": str(exc)})
            except Exception as exc:
                self._send_json(500, {"error": f"{type(exc).__name__}: {exc}"})
            return

        if path in ("/documents/settings", "/drive/connect", "/drive/disconnect"):
            import drive_sync

            try:
                if path == "/documents/settings":
                    docs_service.set_settings(DATA_DIR, body)
                    _sync_prompt_drive_folder()
                elif path == "/drive/connect":
                    drive_sync.start_connect(DATA_DIR)
                else:
                    drive_sync.disconnect(DATA_DIR)
                self._send_json(200, docs_service.drive_info(DATA_DIR))
            except (drive_sync.DriveError, docs_service.docgen.DocError) as exc:
                self._send_json(400, {"error": str(exc)})
            except Exception as exc:
                self._send_json(500, {"error": f"{type(exc).__name__}: {exc}"})
            return

        if path in ("/documents/create", "/documents/update"):
            try:
                lib = docs_service.library(DATA_DIR)
                llm = lambda p_: ollama_chat(p_, 100) or ""  # noqa: E731  (no state is touched, so no lock is needed)
                if path == "/documents/create":
                    kind = str(body.get("kind", "")).lower().strip(".")
                    brief = str(body.get("brief", "")).strip()
                    if not brief:
                        self._send_json(400, {"error": "brief is required"})
                        return
                    ent = docs_service.docgen.create(lib, llm, kind, brief, str(body.get("template", "")), str(body.get("name", "")))
                else:
                    ent = docs_service.docgen.update(lib, llm, str(body.get("id") or body.get("name") or ""), str(body.get("instruction", "")))
                self._send_json(200, ent)
            except docs_service.docgen.DocError as exc:
                self._send_json(400, {"error": str(exc)})
            except Exception as exc:
                self._send_json(500, {"error": f"{type(exc).__name__}: {exc}"})
            return

        if path == "/tts/kokoro":
            wav = synthesize_kokoro_wav(
                str(body.get("text", "")),
                str(body.get("voice", "af_heart")),
            )
            if wav:
                self._send_bytes(200, "audio/wav", wav)
            else:
                self._send_json(503, {"error": "Kokoro TTS not installed on PC (pip install kokoro soundfile)"})
            return

        with STATE_LOCK:
            st = _load_state()
            owner = str(st["profile"].get("name", "User"))

            if path == "/messages/bulk":
                ids = {int(i) for i in (body.get("ids") or []) if str(i).lstrip("-").isdigit()}
                action = str(body.get("action", ""))
                if action not in ("done", "unread", "archived", "delete"):
                    self._send_json(400, {"error": "action must be done, unread, archived or delete"})
                    return
                changed = 0
                if action == "delete":
                    before = len(st["messages"])
                    st["messages"] = [m for m in st["messages"] if m.get("id") not in ids]
                    changed = before - len(st["messages"])
                else:
                    for m in st["messages"]:
                        if m.get("id") in ids:
                            m["status"] = action
                            changed += 1
                _save_state(st)
                self._send_json(200, {"changed": changed})
                return

            if path == "/ignored-senders":
                items = body.get("senders")
                if not isinstance(items, list):
                    items = [body]
                lst = st.setdefault("ignored_senders", [])
                have = {str(x.get("key")) for x in lst}
                new_keys: set[str] = set()
                for it in items:
                    if not isinstance(it, dict):
                        continue
                    name = str(it.get("sender_name", ""))
                    addr = str(it.get("sender_address", ""))
                    key = _sender_key(name, addr)
                    if not key:
                        continue
                    new_keys.add(key)
                    if key not in have:
                        label = re.sub(r"<[^>]+>", "", name).strip() or key
                        if "@" in key and label.lower() != key:
                            label = f"{label} ({key})"
                        lst.append({"key": key, "label": label})
                        have.add(key)
                archived = 0
                for m in st["messages"]:
                    if m.get("status") != "archived" and _sender_key(str(m.get("sender_name", "")), str(m.get("sender_address", ""))) in new_keys:
                        m["status"] = "archived"
                        archived += 1
                _save_state(st)
                self._send_json(200, {"ok": True, "archived": archived, "ignored": len(new_keys)})
                return

            if path == "/ignored-senders/remove":
                key = str(body.get("key", ""))
                st["ignored_senders"] = [x for x in st.get("ignored_senders", []) if str(x.get("key")) != key]
                _save_state(st)
                self._send_json(200, {"ok": True})
                return

            if path == "/messages/ingest":
                row = _ingest_message_locked(
                    st,
                    chan=str(body.get("channel", "message")),
                    sname=str(body.get("sender_name", "Unknown")),
                    saddr=str(body.get("sender_address", body.get("sender_name", "Unknown"))),
                    subj=str(body.get("subject", "")),
                    text=str(body.get("body", "")),
                    ext_id=str(body.get("external_id", "")),
                    to_header=str(body.get("to_header", "")),
                    cc_header=str(body.get("cc_header", "")),
                    is_group=bool(body.get("is_group", False)),
                    ext_thread=str(body.get("thread_id", "")),
                    in_reply_to=str(body.get("in_reply_to", "")),
                    refs=[str(x) for x in (body.get("references") or [])][:8] if isinstance(body.get("references"), list) else [],
                    mid_header=str(body.get("message_id", "")),
                )
                _save_state(st)
                self._send_json(200, row)
                return

            if path == "/dialogue/message":
                res = _dialogue_message_locked(st, body)
                _save_state(st)
                self._send_json(200, res)
                return

            if path == "/messages/ingest-voice":
                chan = str(body.get("channel", "whatsapp"))
                sname = str(body.get("sender_name", "Unknown"))
                saddr = str(body.get("sender_address", sname))
                transcript = "(Voice note received on PC server; install whisper for local transcription)"
                audio_b64 = str(body.get("audio_base64", ""))
                if audio_b64:
                    try:
                        import whisper  # type: ignore

                        raw_bytes = base64.b64decode(audio_b64)
                        with tempfile.NamedTemporaryFile(suffix=".ogg", delete=False) as tf:
                            tf.write(raw_bytes)
                            tmp_path = tf.name
                        try:
                            w_model = whisper.load_model("base")
                            transcript = str(w_model.transcribe(tmp_path).get("text", "")).strip() or transcript
                        finally:
                            Path(tmp_path).unlink(missing_ok=True)
                    except Exception:
                        pass
                row = _ingest_message_locked(
                    st,
                    chan=chan,
                    sname=sname,
                    saddr=saddr,
                    subj="Voice message",
                    text=transcript,
                )
                row["transcript"] = transcript
                _save_state(st)
                self._send_json(200, row)
                return

            m_thread = re.fullmatch(r"/threads/([^/]+)/status", path)
            if m_thread:
                th = chains.store(st).get(urllib.parse.unquote(m_thread.group(1)))
                if th is None:
                    self._send_json(404, {"error": "Conversation not found"})
                    return
                chains.set_status(st, th, str(body.get("status", "")), owner=str(body.get("owner", "")), note=str(body.get("note", "")))
                _save_state(st)
                self._send_json(200, chains.detail(st, th))
                return

            m_send = re.fullmatch(r"/messages/(\d+)/send", path)
            if m_send:
                mid = int(m_send.group(1))
                sent_via = "local_only"
                for m in st["messages"]:
                    if m["id"] == mid:
                        reply_txt = str(body.get("reply_text", m["suggested_reply"]))
                        m["suggested_reply"] = reply_txt
                        if m.get("status") != "replied":
                            chains.on_message_status(st, m, "replied")
                        m["status"] = "replied"
                        if m.get("channel") == "email" and st["profile"].get("email_configured"):
                            ok_smtp, _ = _send_smtp_email(
                                st,
                                str(m.get("sender_address", "")),
                                str(m.get("subject", "Message")),
                                reply_txt,
                                str(m.get("message_id_header", "")),
                            )
                            if ok_smtp:
                                sent_via = "smtp"
                _save_state(st)
                self._send_json(200, {"ok": True, "sent_via": sent_via})
                return

            if path == "/agent/ask":
                query = str(body.get("query", ""))
                q_lower = query.lower()
                prof = st["profile"]
                if body.get("lat") is not None and body.get("lon") is not None:
                    prof["lat"] = float(body["lat"])
                    prof["lon"] = float(body["lon"])
                if isinstance(body.get("profile_hint"), dict):
                    for k in ("name", "email", "phone", "city", "country", "sleep_start", "sleep_end", "assistant_style", "aliases"):
                        v = body["profile_hint"].get(k)
                        if v:
                            prof[k] = v
                owner = str(prof.get("name", "User"))
                cur_lat = float(prof.get("lat") or 24.7136)
                cur_lon = float(prof.get("lon") or 46.6753)
                city = str(prof.get("city") or "Riyadh")
                country = str(prof.get("country") or "Saudi Arabia")

                action_taken = ""
                created_reminder: dict[str, Any] | None = None
                if (("remind" in q_lower or "exercise" in q_lower or "تذكير" in q_lower or "ذكرني" in q_lower) and any(
                    w in q_lower for w in ("set", "add", "create", "remind me", "أضف", "ذكرني")
                )) or lexicon.is_reminder_command(query):
                    hhmm = _parse_time_of_day(query) or lexicon.reminder_clock(query, datetime.now()) or "18:00"
                    created_reminder = {"id": _alloc_id(st), "title": query, "time_hhmm": hhmm}
                    st.setdefault("reminders", []).append(created_reminder)
                    action_taken += f"Added reminder at {hhmm}.\n"

                if body.get("device_action"):
                    action_taken += f"{body['device_action']}\n"

                # --- live tools (date/time, weather, places, routes, web) -------------------------
                # Network work runs with STATE_LOCK released; everything sent online is masked first.
                ar_q = agent_tools.is_arabic(query)
                hist_raw = body.get("history") if isinstance(body.get("history"), list) else []
                history_msgs: list[dict[str, str]] = []
                for h in hist_raw[-8:]:
                    if isinstance(h, dict) and str(h.get("text", "")).strip():
                        role = "user" if h.get("role") == "user" else "assistant"
                        history_msgs.append({"role": role, "content": str(h["text"])[:700]})
                if history_msgs and history_msgs[-1]["role"] == "user" and history_msgs[-1]["content"].strip() == query.strip()[:700]:
                    history_msgs.pop()  # the app already included the current question
                conf_terms = agent_tools.split_terms(prof.get("confidential_terms", ""))
                known_names = [str(c.get("name", "")) for c in (body.get("phone_contacts") or []) if isinstance(c, dict)]
                masking_on = bool(prof.get("pii_masking_enabled", 1))
                style = str(prof.get("assistant_style", "mate"))
                tool_run = _run_unlocked(
                    st, agent_tools.gather, query, cur_lat, cur_lon, city, owner, conf_terms, known_names, ar_q, masking_on, country,
                )
                prof = st["profile"]
                it = tool_run.intents

                # Word / PowerPoint / Excel: build or edit a real file on this PC (the same file is updated when one matches)
                doc_res = None
                if it.get("doc") in ("docx", "pptx", "xlsx") or docs_service.docgen.wants_update(query) or docs_service.wants_listing(query) or docs_service.relevant(query) or docs_service.job_status_query(query):
                    # Local model: raw text, nothing is masked. Web picture searches leave the PC, so those queries are masked.
                    docs_service.docgen.docstyle.MASK = (
                        (lambda q_: agent_tools.mask_outbound(q_, conf_terms, [owner] + known_names)[0]) if masking_on else (lambda q_: q_)
                    )
                    doc_res = docs_service.handle_chat(
                        docs_service.library(DATA_DIR), query, str(it.get("doc") or ""), owner,
                        _doc_llm_for(st), ar_q, _doc_llm_bg,
                    )
                if doc_res is not None:
                    reply = doc_res["reply"]
                    if doc_res.get("entry"):
                        prompts_ = tool_run.prompts or agent_tools.build_doc_prompts(
                            doc_res["entry"]["kind"], agent_tools.mask_outbound(query, conf_terms, known_names)[0], ar_q)
                        if doc_res.get("existing"):
                            prompts_ = agent_tools.add_existing_file(prompts_, doc_res["existing"], ar_q)
                        reply += agent_tools.format_prompts(prompts_)
                    resp_payload = {"reply": f"{action_taken}{reply}".strip()}
                    if created_reminder:
                        resp_payload["reminder"] = created_reminder
                    self._send_json(200, resp_payload)
                    return

                # Short date/time questions are answered instantly and exactly, without the LLM.
                if agent_tools.is_pure_datetime(tool_run, query):
                    resp_payload = {"reply": f"{action_taken}{agent_tools.direct_answer(tool_run, ar_q)}".strip()}
                    if created_reminder:
                        resp_payload["reminder"] = created_reminder
                    self._send_json(200, resp_payload)
                    return

                # Briefing / summary: built from the stored data by fixed rules (exact times, counts, order),
                # so it is precise, instant, and works even when Ollama is off.
                if it["briefing"]:
                    d_ = tool_run.data
                    wx = agent_tools._wx_line(d_["weather"], ar_q) if d_.get("weather") else ""
                    pr = agent_brief.next_prayer_line(d_.get("prayer_times") or {}, datetime.now(), ar_q) if d_.get("prayer_times") else ""
                    br = agent_brief.build_brief(st, datetime.now(), ar_q, wx, pr)
                    resp_payload = {"reply": f"{action_taken}{br['text']}".strip(), "speech": br["speech"], "brief_counts": br["counts"]}
                    if created_reminder:
                        resp_payload["reminder"] = created_reminder
                    self._send_json(200, resp_payload)
                    return

                ctx: dict[str, Any] = {
                    "current_time": datetime.now().strftime("%Y-%m-%d %H:%M (%A)"),
                    "owner": {"name": owner, "style": style, "sleep_hours": f"{prof.get('sleep_start', '23:00')} - {prof.get('sleep_end', '07:00')}"},
                    "location": {"city": city, "country": country, "gps_from_phone": body.get("lat") is not None},
                }
                ctx.update(tool_run.data)
                upcoming = [
                    a for a in sorted(st["appointments"], key=lambda a: str(a.get("start_iso", "")))
                    if str(a.get("end_iso", "")) >= datetime.now().strftime("%Y-%m-%dT%H:%M")
                ]
                unread = [m for m in st["messages"] if m.get("status") == "unread"]
                if it["personal"] or it["briefing"]:
                    ctx.update({
                        "free_appointment_slots": _find_free_slots(st, days=2)[:8],
                        "unread_messages": [_slim_message(m) for m in unread][-12:],
                        "recent_messages": [_slim_message(m) for m in st["messages"][-6:]],
                        "calls": [_slim_call(c) for c in st["calls"][-8:]],
                        "appointments": upcoming[:12],
                        "reminders": st.get("reminders", [])[-12:],
                        "goals": [
                            {k: g.get(k) for k in ("title", "category", "priority", "horizon", "progress_pct", "target_date", "reminder_hhmm", "status")}
                            for g in st["goals"]
                        ],
                        "goal_alignment": _judge_goal_alignment(st, query),
                        "lifestyle_memory": st.get("lifestyle_memory", {}),
                    })
                else:
                    # Light context keeps chat fast and the prompt short; full data loads when asked.
                    ctx["overview"] = {
                        "unread_messages": len(unread),
                        "next_appointments": [{"title": a.get("title"), "start": a.get("start_iso")} for a in upcoming[:3]],
                        "active_goals": [g.get("title") for g in st["goals"] if g.get("status", "active") == "active"][:5],
                    }
                if body.get("smart_devices"):
                    ctx["smart_devices"] = body["smart_devices"]
                if body.get("phone_contacts"):
                    ctx["phone_contacts"] = body["phone_contacts"]
                ctx_json = json.dumps(ctx, ensure_ascii=False)
                if len(ctx_json) > 11000:  # stay inside the model's 8k-token window
                    for key in ("recent_messages", "calls", "lifestyle_memory", "unread_messages", "reminders"):
                        ctx.pop(key, None)
                        ctx_json = json.dumps(ctx, ensure_ascii=False)
                        if len(ctx_json) <= 11000:
                            break
                messages = (
                    [{"role": "system", "content": agent_tools.system_prompt(owner, style, ar_q)}]
                    + history_msgs
                    + [{"role": "user", "content": f"LIVE DATA (JSON):\n{ctx_json}\n\nMY REQUEST: {query}"}]
                )
                reply = ollama_chat_unlocked(st, "", timeout=80, messages=messages)
                if not reply:
                    fallback = agent_tools.direct_answer(tool_run, ar_q)
                    reply = (
                        (fallback + "\n\n" if fallback else "")
                        + ("(المساعد المحلي Ollama لا يستجيب؛ شغّل `ollama serve` على الكمبيوتر.)" if ar_q else "(The local AI, Ollama, is not responding: run `ollama serve` on your PC.)")
                    )
                if tool_run.notes and (it["web"] or it["wiki"] or it["shopping"]):
                    reply += "\n\n🔎 " + ("; ".join(tool_run.notes))
                if tool_run.prompts:
                    reply += agent_tools.format_prompts(tool_run.prompts)
                resp_payload: dict[str, Any] = {"reply": f"{action_taken}{reply}".strip()}
                if created_reminder:
                    resp_payload["reminder"] = created_reminder
                self._send_json(200, resp_payload)
                return

            m_hangup = re.fullmatch(r"/calls/([^/]+)/hangup", path)
            if m_hangup:
                csid = m_hangup.group(1)
                for c in st["calls"]:
                    if c.get("call_sid") == csid:
                        c["status"] = "completed"
                _save_state(st)
                self._send_json(200, {"ok": True})
                return

            if path == "/calls/free-turn":
                csid = str(body.get("call_sid", f"free_{int(time.time())}"))
                caller = str(body.get("caller_number", "Caller"))
                speech = str(body.get("speech", ""))
                slots = _find_free_slots(st, days=2)
                row = next((c for c in st["calls"] if c.get("call_sid") == csid), None)
                if row is None:
                    greeting = f"Hello, you've reached {owner}'s private AI secretary. How can I help?"
                    row = {
                        "id": _alloc_id(st),
                        "call_sid": csid,
                        "caller_number": caller,
                        "started_at": time.strftime("%Y-%m-%dT%H:%M:%S"),
                        "transcript": f"Assistant: {greeting}\n",
                        "appointment_id": None,
                        "status": "in_progress",
                    }
                    st["calls"].append(row)
                    _save_state(st)
                    if not speech.strip():
                        self._send_json(200, {"call_sid": csid, "say": greeting, "done": False})
                        return
                row["transcript"] += f"Caller: {speech}\n"
                transcript_so_far = row["transcript"]
                ai_raw = ollama_chat_unlocked(
                    st,
                    f"You are {owner}'s warm AI phone secretary. Reply in 1-2 short sentences in the caller's language.\n"
                    f"Free slots: {json.dumps(slots[:5])}\n"
                    f"Transcript:\n{transcript_so_far}\n"
                    'Return ONLY JSON: {"say": "...", "chosen_slot_iso": "", "done": false}',
                    timeout=25,
                )
                row = next((c for c in st["calls"] if c.get("call_sid") == csid), None)
                if row is None:
                    row = {
                        "id": _alloc_id(st), "call_sid": csid, "caller_number": caller,
                        "started_at": time.strftime("%Y-%m-%dT%H:%M:%S"), "transcript": transcript_so_far,
                        "appointment_id": None, "status": "in_progress",
                    }
                    st["calls"].append(row)
                parsed_ai = _extract_json(ai_raw) or {}
                say = str(parsed_ai.get("say") or ai_raw or f"I've noted your request for {owner}.")
                chosen = str(parsed_ai.get("chosen_slot_iso") or "")
                done = parsed_ai.get("done") is True
                if chosen:
                    appt = _book_appointment(st, f"Call appointment with {caller}", caller, chosen, source="ai_call")
                    if appt:
                        row["appointment_id"] = appt["id"]
                row["transcript"] += f"Assistant: {say}\n"
                if done:
                    row["status"] = "completed"
                _save_state(st)
                self._send_json(200, {"call_sid": csid, "say": say, "done": done})
                return

            if path == "/goals":
                g_title = str(body.get("title", ""))
                g_cat = str(body.get("category", "personal"))
                g_prio = str(body.get("priority", "serious"))
                is_ex = any(w in f"{g_title} {g_cat}".lower() for w in ("exercise", "workout", "pushup", "walk", "run", "gym", "fitness", "رياضة", "تمرين"))
                tip = ollama_chat_unlocked(
                    st,
                    f"Give 1 short actionable spoken hint (1-2 sentences) for goal '{g_title}' "
                    f"(category: {g_cat}, priority: {g_prio}). "
                    + ("If fitness/exercise, give exact reps/activity like 'do 10 pushups and a 10-min walk right now'." if is_ex else "")
                ) or ("It's time to exercise! Do 10 pushups, 15 squats, or a 10-minute walk now." if is_ex else "Break this into one 20-minute session today.")
                row = {
                    "id": _alloc_id(st),
                    "title": g_title,
                    "category": g_cat,
                    "target_date": str(body.get("target_date", "")),
                    "progress_pct": 0,
                    "reminder_hhmm": str(body.get("reminder_hhmm", "09:00")),
                    "last_tip": tip,
                    "last_tip_at": datetime.now().isoformat(),
                    "status": "active",
                    "priority": g_prio,
                    "horizon": str(body.get("horizon", "lifetime")),
                }
                st["goals"].append(row)
                _record_lifestyle_signal(st, goal_category=row["category"], topic=f"goal:{row['priority']}:{row['title']}")
                _save_state(st)
                self._send_json(200, row)
                return

            if path == "/goals/refresh-adaptive":
                now = datetime.now()
                prof = st["profile"]
                if _is_in_sleep_hours(now, str(prof.get("sleep_start", "23:00")), str(prof.get("sleep_end", "07:00"))):
                    self._send_json(200, {"goal": None})
                    return
                intervals = {"critical": 4, "serious": 12, "good_to_do": 24, "fun": 48}
                pref_hours = st.get("lifestyle_memory", {}).get("preferred_hours", [])
                in_meeting = False
                for a in st.get("appointments", []):
                    try:
                        if datetime.fromisoformat(a["start_iso"]) <= now < datetime.fromisoformat(a["end_iso"]):
                            in_meeting = True
                            break
                    except Exception:
                        pass
                sorted_goals = sorted(
                    st["goals"],
                    key=lambda x: {"critical": 0, "serious": 1, "good_to_do": 2, "fun": 3}.get(str(x.get("priority", "serious")), 1),
                )
                for g in sorted_goals:
                    if g.get("status") == "completed":
                        continue
                    prio = str(g.get("priority", "serious"))
                    req_h = intervals.get(prio, 12)
                    try:
                        elapsed = (now - datetime.fromisoformat(str(g.get("last_tip_at", "")))).total_seconds() / 3600.0
                    except Exception:
                        elapsed = 999.0
                    if elapsed < req_h:
                        continue
                    if in_meeting and prio != "critical":
                        continue
                    if prio != "critical" and pref_hours and elapsed < req_h * 2:
                        if not any(abs(now.hour - int(h.split(":")[0])) <= 1 for h in pref_hours if ":" in str(h)):
                            continue
                    is_ex = any(w in f"{g.get('title', '')} {g.get('category', '')}".lower() for w in ("exercise", "workout", "pushup", "walk", "run", "gym", "fitness", "رياضة", "تمرين"))
                    gid = g.get("id")
                    old_tip = g.get("last_tip", "")
                    # Mark first so parallel refreshes do not coach the same goal twice.
                    g["last_tip_at"] = now.isoformat()
                    tip = ollama_chat_unlocked(
                        st,
                        f"Give 1 concrete spoken reminder/advice (1-2 sentences) for goal '{g['title']}' ({prio}, {g.get('progress_pct', 0)}%, active hours: {', '.join(pref_hours) or 'flexible'}). "
                        + ("Give exact exercise reps like 'do 10 pushups right now'." if is_ex else ""),
                    ) or old_tip
                    fresh_goal = next((x for x in st["goals"] if x.get("id") == gid), None)
                    if fresh_goal is None:
                        self._send_json(200, {"goal": None})
                        return
                    fresh_goal["last_tip"] = tip
                    fresh_goal["last_tip_at"] = now.isoformat()
                    _save_state(st)
                    self._send_json(200, {"goal": fresh_goal})
                    return
                self._send_json(200, {"goal": None})
                return

            m_coach = re.fullmatch(r"/goals/(\d+)/coach", path)
            if m_coach:
                gid = int(m_coach.group(1))
                for g in st["goals"]:
                    if g["id"] == gid:
                        title, pct, old_tip = g.get("title", ""), g.get("progress_pct", 0), g.get("last_tip", "")
                        tip = ollama_chat_unlocked(
                            st,
                            f"Give 1 motivating, practical coaching tip (1-2 sentences) for '{title}' currently at {pct}%.",
                        ) or old_tip
                        fresh_goal = next((x for x in st["goals"] if x.get("id") == gid), None)
                        if fresh_goal is None:
                            break
                        fresh_goal["last_tip"] = tip
                        fresh_goal["last_tip_at"] = datetime.now().isoformat()
                        _save_state(st)
                        self._send_json(200, fresh_goal)
                        return
                self._send_json(404, {"error": "Goal not found"})
                return

            if path == "/appointments":
                title = str(body.get("title", "")).strip()
                with_person = str(body.get("with_person", "")).strip()
                start_iso = str(body.get("start_iso", "")).strip()
                source = str(body.get("source", "manual")).strip()
                try:
                    duration = int(body.get("duration_minutes", 30) or 30)
                except (TypeError, ValueError):
                    duration = 30
                appt = _book_appointment(st, title, with_person, start_iso, source=source, duration_minutes=duration)
                if appt is None:
                    self._send_json(400, {"error": "Time is during sleeping hours, invalid, or conflicts with an existing appointment."})
                    return
                _save_state(st)
                self._send_json(200, appt)
                return

            if path == "/sync/calendar":
                raw_events = raw_payload if isinstance(raw_payload, list) else []
                added = 0
                for ev in raw_events:
                    if not isinstance(ev, dict):
                        continue
                    ext = str(ev.get("external_id", ""))
                    if not ext or any(a.get("external_id") == ext for a in st["appointments"]):
                        continue
                    st["appointments"].append({
                        "id": _alloc_id(st),
                        "title": str(ev.get("title", "Event")),
                        "with_person": "",
                        "start_iso": str(ev.get("start_iso", "")),
                        "end_iso": str(ev.get("end_iso", "")),
                        "source": "device_calendar",
                        "external_id": ext,
                    })
                    added += 1
                _save_state(st)
                self._send_json(200, {"synced": added})
                return

            if path == "/sync/email":
                added, detail = _sync_imap_locked(st, limit=int(body.get("limit", 50) or 50))
                _save_state(st)
                self._send_json(200, {"synced": added, "detail": detail})
                return

            if path == "/sync/email/test":
                added, detail = _sync_imap_locked(st, limit=10)
                _save_state(st)
                ok = not detail.startswith("IMAP error:") and not detail.startswith("IMAP email not")
                self._send_json(200, {"ok": ok, "synced": added, "detail": detail})
                return

            if path == "/sync/gmail":
                token = str(body.get("access_token", "")).strip()
                if not token:
                    self._send_json(200, {"synced": 0})
                    return
                try:
                    glimit = int(body.get("limit", 100) or 100)
                except (TypeError, ValueError):
                    glimit = 100
                added, detail = _sync_gmail_locked(st, token, limit=glimit)
                _save_state(st)
                self._send_json(200, {"synced": added, "detail": detail})
                return

        self._send_json(404, {"error": f"Unknown POST: {path}"})


def _find_cloudflared() -> str | None:
    found = shutil.which("cloudflared")
    if found:
        return found
    for candidate in (
        r"C:\Program Files (x86)\cloudflared\cloudflared.exe",
        r"C:\Program Files\cloudflared\cloudflared.exe",
    ):
        if Path(candidate).exists():
            return candidate
    return None


def _start_cloudflared(port: int) -> subprocess.Popen[str] | None:
    global REMOTE_URL
    if not ENABLE_TUNNEL:
        return None
    exe = _find_cloudflared()
    if not exe:
        return None

    proc = subprocess.Popen(
        [exe, "tunnel", "--url", f"http://127.0.0.1:{port}"],
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        text=True,
        encoding="utf-8",
        errors="replace",
    )
    ready = threading.Event()

    def _reader() -> None:
        global REMOTE_URL
        if proc.stdout is None:
            ready.set()
            return
        for line in proc.stdout:
            m = re.search(r"https://[a-zA-Z0-9\-]+\.trycloudflare\.com", line)
            if m and not REMOTE_URL:
                REMOTE_URL = m.group(0)
                ready.set()
                if _BANNER_DONE:
                    # Tunnel came up after the banner was printed: show the QR now.
                    print(f"Remote HTTPS   : {REMOTE_URL}")
                    _show_pairing_qr()

    threading.Thread(target=_reader, daemon=True).start()
    ready.wait(timeout=12)
    return proc


_QR_SHOWN = ""
_QR_LOCK = threading.Lock()


def _pairing_uri() -> str:
    q = urllib.parse.urlencode({"url": REMOTE_URL, "token": API_TOKEN})
    return f"personaa://pair?{q}"


def _show_pairing_qr() -> None:
    """Optional QR pairing: Personaa -> Settings -> Connections -> Scan QR.

    Shows the code in this window and in a local page (data/pair_qr.html) that
    opens in the browser. The page holds the token, so it is kept only in
    backend/data (git-ignored) and is never served over the tunnel.
    """
    global _QR_SHOWN
    if not SHOW_PAIR_QR:
        return
    if not REMOTE_URL:
        if _BANNER_DONE or not ENABLE_TUNNEL or not _find_cloudflared():
            print("QR pairing     : no remote tunnel yet, so no QR. "
                  + ("cloudflared was not found (start_pc_server.bat installs it)." if ENABLE_TUNNEL and not _find_cloudflared()
                     else "It will appear here by itself as soon as the tunnel is up."))
        return
    with _QR_LOCK:
        if _QR_SHOWN == REMOTE_URL:
            return
        _QR_SHOWN = REMOTE_URL
    try:
        import qrcode  # type: ignore
        import qrcode.image.svg  # type: ignore
    except ImportError:
        print("QR pairing     : install it with  .venv\\Scripts\\python -m pip install qrcode  (optional)")
        return
    uri = _pairing_uri()
    try:
        qr = qrcode.QRCode(border=2)
        qr.add_data(uri)
        qr.make(fit=True)
        print("Scan this with Personaa -> Settings -> Connections -> Scan QR from PC:")
        qr.print_ascii(invert=True)
    except Exception:
        print("QR pairing     : (this console cannot draw the QR; use the browser page)")
    try:
        svg = qrcode.make(uri, image_factory=qrcode.image.svg.SvgPathImage, border=2).to_string().decode("utf-8")
        page = DATA_DIR / "pair_qr.html"
        DATA_DIR.mkdir(parents=True, exist_ok=True)
        page.write_text(
            "<!doctype html><meta charset='utf-8'><title>Personaa pairing</title>"
            "<body style='font-family:Segoe UI,Arial;text-align:center;padding:24px;background:#f6f7fb'>"
            "<h2>Pair your phone with this PC</h2>"
            "<p>Personaa &rarr; Settings &rarr; Connections &rarr; <b>Scan QR from PC</b></p>"
            f"<div style='width:320px;margin:auto;background:#fff;padding:16px;border-radius:16px'>{svg}</div>"
            f"<p style='color:#555'>{REMOTE_URL}</p>"
            "<p style='color:#a00'>Keep this private: the code contains your API token. "
            "A new code appears each time the server starts.</p></body>",
            encoding="utf-8",
        )
        if os.environ.get("PA_PAIR_QR_OPEN", "1") != "0":
            if hasattr(os, "startfile"):
                os.startfile(str(page))  # type: ignore[attr-defined]
            else:
                import webbrowser

                webbrowser.open(page.as_uri())
        print(f"QR page        : {page}")
    except Exception as exc:  # noqa: BLE001
        print(f"QR pairing     : could not create the QR page ({exc})")


def main() -> None:
    global _BANNER_DONE
    try:
        sys.stdout.reconfigure(encoding="utf-8")  # type: ignore[attr-defined]
    except Exception:
        pass
    srv = ThreadingHTTPServer((HOST, PORT), PersonaaHandler)
    tunnel_proc = _start_cloudflared(PORT)
    _call_archive()  # starts the background worker (call transcripts) and resumes unfinished jobs
    _sync_prompt_drive_folder()
    models.start(OLLAMA_URL, OLLAMA_MODEL)  # background: installs the large model when this PC can run it
    try:  # messages stored before conversation chains existed are grouped now (rules only, no AI)
        with STATE_LOCK:
            st0 = _load_state()
            n0 = chains.backfill(st0, addressee.owner_variants(str(st0["profile"].get("name", "")), _owner_aliases(st0["profile"])))
            if n0:
                _save_state(st0)
        if n0:
            print(f"Conversations  : grouped {n0} earlier messages into chains")
    except Exception as exc:  # noqa: BLE001
        print(f"[chains] could not group earlier messages: {type(exc).__name__}: {exc}")
    if call_stt.status()["installed"]:  # load the speech model now so the first voice command is not slow
        threading.Thread(target=lambda: call_stt._get_model(_call_archive().models), daemon=True).start()
    print("=" * 68)
    print("Personaa Private PC Server")
    print(f"Local URL      : http://{HOST}:{PORT}")
    print(f"Remote HTTPS   : {REMOTE_URL or '(cloudflared not found or timed out)'}")
    print(f"Ollama URL     : {OLLAMA_URL} (model: {_pick_ollama_model()})")
    try:
        import preflight
        preflight.quick_report()
    except Exception as exc:  # the check must never stop the server
        print(f"Startup check skipped: {type(exc).__name__}")
    _eng = call_stt.status()
    print(f"Call transcripts: speech engine {'ready' if _eng['installed'] else 'NOT installed (run start_pc_server.bat again)'}"
          f" | model {_eng['model']} on {_eng['device']} | noise filter {'on' if _eng['denoise'] else 'off (install ffmpeg to enable)'}")
    print(f"API Token      : {API_TOKEN}")
    print("Enter Remote HTTPS URL & API Token inside Personaa -> Settings,")
    print("or scan the QR code below (Settings -> Connections -> Scan QR from PC).")
    print("Keep this ONE window open. Press Ctrl+C to stop both server & tunnel.")
    print("=" * 68)
    _BANNER_DONE = True
    _show_pairing_qr()
    try:
        srv.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        srv.server_close()
        if tunnel_proc is not None and tunnel_proc.poll() is None:
            tunnel_proc.terminate()


if __name__ == "__main__":
    main()
