"""Personaa PC Server: Private AI (Ollama / Qwen) + Kokoro Neural TTS + Full Sync & Twilio Bridge.

Runs on Windows/Linux/macOS using Python's standard library (plus optional Kokoro TTS).
Automatically launches Cloudflare Quick Tunnel so your Android Personaa app
connects privately from anywhere in a single window.
"""

from __future__ import annotations

import base64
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
import threading
import time
from typing import Any
import urllib.error
import urllib.parse
import urllib.request
import wave
from xml.sax.saxutils import escape as xml_escape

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


def _ollama_tags() -> tuple[bool, list[str]]:
    try:
        with urllib.request.urlopen(f"{OLLAMA_URL}/api/tags", timeout=4) as resp:
            data = json.loads(resp.read().decode("utf-8"))
            names = [m.get("name", "") for m in data.get("models", []) if m.get("name")]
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


def ollama_chat(prompt: str, timeout: int = 55) -> str | None:
    model = _pick_ollama_model()
    body: dict[str, Any] = {
        "model": model,
        "messages": [{"role": "user", "content": prompt}],
        "stream": False,
        # Ollama's default 2-4k context silently cuts long prompts (and their
        # instructions); 8k fits the assistant context comfortably.
        "options": {"temperature": 0.3, "num_ctx": 8192},
    }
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
                return text or None
        except urllib.error.HTTPError as exc:
            if exc.code == 400 and "think" in body and attempt == 0:
                _NO_THINK_UNSUPPORTED.add(model)
                body.pop("think", None)
                continue
            return None
        except (urllib.error.URLError, TimeoutError, OSError, json.JSONDecodeError):
            return None
    return None


def ollama_chat_unlocked(st: dict[str, Any], prompt: str, timeout: int = 55) -> str | None:
    """Runs the (slow) LLM call WITHOUT holding STATE_LOCK.

    Caller must hold STATE_LOCK. Pending changes in `st` are saved first; after
    the call the lock is re-acquired and `st` is refreshed in place from disk, so
    other requests (inbox refresh, calendar) never wait a minute behind the AI.
    """
    _save_state(st)
    STATE_LOCK.release()
    try:
        return ollama_chat(prompt, timeout)
    finally:
        STATE_LOCK.acquire()
        fresh = _load_state()
        st.clear()
        st.update(fresh)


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

    prof = st["profile"]
    owner = str(prof.get("name", "User"))
    owner_email = str(prof.get("email", ""))
    addressed_other = _is_addressed_to_other(to_header, cc_header, text, owner, owner_email)
    slots = _find_free_slots(st, days=3) if use_ai else []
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
        f"You are {owner}'s sharp executive assistant (Owner email: {owner_email or 'unknown'}).\n"
        f"Analyze this {chan} from {sname}.\n"
        f"{f'To: {to_header}' + chr(10) if to_header else ''}"
        f"{f'Cc: {cc_header}' + chr(10) if cc_header else ''}"
        f"Subject: {subj}\nBody: {text}\n"
        f"Available calendar slots (next days, local time): {json.dumps(slots[:8])}\n\n"
        "Rules:\n"
        f"1. If addressed primarily to other recipients or {owner} is only CC'd without a direct ask, set action_required: false and priority: not_important.\n"
        "2. priority must be one of: critical, action_needed, attention, not_important.\n"
        "3. If the sender confirms a specific slot from the available list, put it in chosen_slot_iso; if asking to meet without picking a time, offer 2-3 available slots in suggested_reply.\n"
        "4. analysis MUST explain exact subject details, impact, and 2 concrete proposed solutions/options.\n"
        f"5. {lang_rule} Never write generic filler.\n\n"
        'Return ONLY JSON: {"intent_type":"meeting_request|problem_reported|response_needed|info_delivered|general",'
        '"priority":"critical|action_needed|attention|not_important",'
        '"chosen_slot_iso":"","needs_summary":"...","analysis":"...","action_required":true,"suggested_reply":"..."}'
    )
    # Another request may have stored the same message while the AI was busy.
    found = _find_dupe()
    if found is not None:
        return found
    parsed_ai = _extract_json(ai_raw) or {}
    priority = str(parsed_ai.get("priority") or "attention")
    if priority not in ("critical", "action_needed", "attention", "not_important"):
        priority = "action_needed"
    raw_action = parsed_ai.get("action_required", priority in ("critical", "action_needed"))
    action_req = raw_action is True or str(raw_action).strip().lower() in ("true", "1", "yes")
    analysis = str(parsed_ai.get("analysis") or f"From {sname} on {subj or text[:60]}")
    fallback_greeting = (
        (f"السلام عليكم {clean_person}، بخصوص {subj or 'رسالتك'}: تم استلام رسالتك وسنؤكد الخطوة القادمة اليوم." if has_person_name else f"السلام عليكم ورحمة الله، بخصوص {subj or 'رسالتك'}: تم استلام رسالتك وسنؤكد الخطوة القادمة اليوم.")
        if is_msg_ar
        else (f"Hi {clean_person}, regarding {subj or 'your message'}, let's confirm the next step today." if has_person_name else f"Hello, regarding {subj or 'your message'}, let's confirm the next step today.")
    )
    reply = str(parsed_ai.get("suggested_reply") or fallback_greeting)
    intent = str(parsed_ai.get("intent_type") or "general")
    needs_summary = str(parsed_ai.get("needs_summary") or text[:140])
    chosen_slot = str(parsed_ai.get("chosen_slot_iso") or "").strip()

    if addressed_other:
        action_req = False
        priority = "not_important"
        analysis = f"Not addressed directly to {owner} (CC or for another recipient) — FYI only. {analysis}"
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
    }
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
                body_text = _extract_email_body(msg) or subj
                rows.append({
                    "ext_id": ext_id,
                    "msg_id": msg_id,
                    "frm": frm,
                    "frm_addr": frm_addr or frm,
                    "subj": subj,
                    "text": body_text[:4000],
                    "to_h": _decode_mime_header(msg.get("To")),
                    "cc_h": _decode_mime_header(msg.get("Cc")),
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
                "?format=metadata&metadataHeaders=From&metadataHeaders=Subject&metadataHeaders=To&metadataHeaders=Cc",
                token,
                15,
            )
        except Exception:
            return None
        frm, subj, to_h, cc_h = "Unknown", "(No subject)", "", ""
        for h in (detail.get("payload") or {}).get("headers") or []:
            hn = str(h.get("name", "")).lower()
            if hn == "from":
                frm = str(h.get("value", frm))
            elif hn == "subject":
                subj = str(h.get("value", subj))
            elif hn == "to":
                to_h = str(h.get("value", to_h))
            elif hn == "cc":
                cc_h = str(h.get("value", cc_h))
        return {
            "ext_id": mid, "msg_id": "", "frm": frm, "frm_addr": frm, "subj": subj,
            "text": str(detail.get("snippet") or subj), "to_h": to_h, "cc_h": cc_h,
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


class PersonaaHandler(BaseHTTPRequestHandler):
    server_version = "PersonaaPC/1.1"

    def _send_json(self, code: int, data: Any) -> None:
        raw = json.dumps(data, ensure_ascii=False).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(raw)))
        self.end_headers()
        self.wfile.write(raw)

    def _send_bytes(self, code: int, ctype: str, data: bytes) -> None:
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(data)))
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
                "kokoro_available": importlib.util.find_spec("kokoro") is not None,
                "piper_arabic_available": (importlib.util.find_spec("piper") is not None or importlib.util.find_spec("piper_tts") is not None),
            })
            return

        if not self._check_auth():
            return

        with STATE_LOCK:
            st = _load_state()
            if path == "/profile":
                self._send_json(200, st["profile"])
            elif path == "/messages":
                self._send_json(200, list(reversed(st["messages"])))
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
                        if "status" in body and body["status"] in ("unread", "done", "replied", "archived"):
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

    def _do_DELETE(self) -> None:
        if not self._check_auth():
            return
        path = urllib.parse.urlparse(self.path).path.rstrip("/")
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

        raw_payload = self._read_any_json()
        body = raw_payload if isinstance(raw_payload, dict) else {}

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
                )
                _save_state(st)
                self._send_json(200, row)
                return

            if path == "/messages/ingest-voice":
                chan = str(body.get("channel", "whatsapp"))
                sname = str(body.get("sender_name", "Unknown"))
                saddr = str(body.get("sender_address", sname))
                transcript = "(Voice note received on PC server; install whisper for local transcription)"
                audio_b64 = str(body.get("audio_base64", ""))
                if audio_b64:
                    try:
                        import tempfile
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

            m_send = re.fullmatch(r"/messages/(\d+)/send", path)
            if m_send:
                mid = int(m_send.group(1))
                sent_via = "local_only"
                for m in st["messages"]:
                    if m["id"] == mid:
                        reply_txt = str(body.get("reply_text", m["suggested_reply"]))
                        m["suggested_reply"] = reply_txt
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
                    for k in ("name", "email", "phone", "city", "country", "sleep_start", "sleep_end", "assistant_style"):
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
                if ("remind" in q_lower or "exercise" in q_lower or "تذكير" in q_lower or "ذكرني" in q_lower) and any(
                    w in q_lower for w in ("set", "add", "create", "remind me", "أضف", "ذكرني")
                ):
                    hhmm = _parse_time_of_day(query) or "18:00"
                    created_reminder = {"id": _alloc_id(st), "title": query, "time_hhmm": hhmm}
                    st.setdefault("reminders", []).append(created_reminder)
                    action_taken += f"Added reminder at {hhmm}.\n"

                if body.get("device_action"):
                    action_taken += f"{body['device_action']}\n"

                wants_tracks = any(w in q_lower for w in ("walk", "walking", "run", "running", "jog", "track", "park", "trail", "مشي", "جري", "مضمار", "حديقة"))
                wants_poi = wants_tracks or any(w in q_lower for w in ("nearby", "near", "around", "place", "places", "mosque", "restaurant", "cafe", "pharmacy", "hospital", "gym", "قريب", "أماكن", "مسجد", "مطعم", "نادي"))

                with ThreadPoolExecutor(max_workers=3) as pool:
                    fut_w = pool.submit(_fetch_weather, cur_lat, cur_lon, city)
                    fut_p = pool.submit(_fetch_prayers, city, country, cur_lat, cur_lon)
                    fut_n = pool.submit(_fetch_nearby_places, cur_lat, cur_lon, wants_tracks) if wants_poi else None
                    weather = fut_w.result()
                    prayers = fut_p.result()
                    nearby = fut_n.result() if fut_n else []

                ctx: dict[str, Any] = {
                    "owner": {
                        "name": owner,
                        "email": prof.get("email", ""),
                        "phone": prof.get("phone", ""),
                        "style": prof.get("assistant_style", "mate"),
                        "sleep_hours": f"{prof.get('sleep_start', '23:00')} - {prof.get('sleep_end', '07:00')}",
                    },
                    "current_time": datetime.now().strftime("%Y-%m-%d %H:%M (%A)"),
                    "location": {
                        "city": city,
                        "country": country,
                        "lat": cur_lat,
                        "lon": cur_lon,
                        "gps_from_phone": body.get("lat") is not None,
                    },
                    "weather": weather,
                    "prayer_times": prayers,
                    "free_appointment_slots": _find_free_slots(st, days=2)[:8],
                    "unread_messages": [_slim_message(m) for m in st["messages"] if m.get("status") == "unread"][-15:],
                    "recent_messages": [_slim_message(m) for m in st["messages"][-8:]],
                    "calls": [_slim_call(c) for c in st["calls"][-10:]],
                    "appointments": [
                        a for a in sorted(st["appointments"], key=lambda a: str(a.get("start_iso", "")))
                        if str(a.get("end_iso", "")) >= datetime.now().strftime("%Y-%m-%dT%H:%M")
                    ][:15],
                    "reminders": st.get("reminders", [])[-15:],
                    "goals": [
                        {k: g.get(k) for k in ("title", "category", "priority", "horizon", "progress_pct", "target_date", "reminder_hhmm", "status")}
                        for g in st["goals"]
                    ],
                    "goal_alignment": _judge_goal_alignment(st, query),
                    "lifestyle_memory": st.get("lifestyle_memory", {}),
                }
                if nearby:
                    ctx["nearby_places"] = nearby
                if body.get("smart_devices"):
                    ctx["smart_devices"] = body["smart_devices"]
                if body.get("phone_contacts"):
                    ctx["phone_contacts"] = body["phone_contacts"]

                reply = ollama_chat_unlocked(
                    st,
                    f"You are Personaa ({prof.get('assistant_style', 'mate')}), {owner}'s full private AI assistant running locally via Ollama.\n"
                    f"You DO have full live access to location, weather, prayer_times, nearby_places, messages, emails, calls, calendar appointments, reminders, goals, lifestyle_memory, contacts, and smart_devices inside the JSON below—use them directly and NEVER say you lack access.\n"
                    f"Respect goal priority levels (critical > serious > good_to_do > fun) and message priorities (critical > action_needed > attention > not_important).\n"
                    f"Live data: {json.dumps(ctx, ensure_ascii=False)}\n\n"
                    f"User request: {query}\nAnswer concretely and briefly in the user's language (Arabic or English).",
                    timeout=80,
                ) or "Ollama did not respond. Make sure `ollama serve` is running on your PC."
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


def _pairing_uri() -> str:
    q = urllib.parse.urlencode({"url": REMOTE_URL, "token": API_TOKEN})
    return f"personaa://pair?{q}"


def _show_pairing_qr() -> None:
    """Optional QR pairing: Personaa -> Settings -> Connections -> Scan QR.

    Shows the code in this window and in a local page (data/pair_qr.html) that
    opens in the browser. The page holds the token, so it is kept only in
    backend/data (git-ignored) and is never served over the tunnel.
    """
    if not SHOW_PAIR_QR or not REMOTE_URL:
        return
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
    print("=" * 68)
    print("Personaa Private PC Server")
    print(f"Local URL      : http://{HOST}:{PORT}")
    print(f"Remote HTTPS   : {REMOTE_URL or '(cloudflared not found or timed out)'}")
    print(f"Ollama URL     : {OLLAMA_URL} (model: {_pick_ollama_model()})")
    print(f"API Token      : {API_TOKEN}")
    print("Enter Remote HTTPS URL & API Token inside Personaa -> Settings,")
    print("or scan the QR code below (Settings -> Connections -> Scan QR from PC).")
    print("Keep this ONE window open. Press Ctrl+C to stop both server & tunnel.")
    print("=" * 68)
    _show_pairing_qr()
    _BANNER_DONE = True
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
