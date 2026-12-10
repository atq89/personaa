"""Personaa PC Server: Private AI (Ollama / Falcon) + Kokoro Neural TTS + Twilio Bridge.

Runs on Windows/Linux/macOS using Python's standard library (plus optional Kokoro TTS).
Expose remotely via Cloudflare Tunnel (`cloudflared tunnel --url http://127.0.0.1:8787`)
or Tailscale so your Android Personaa app works privately from anywhere.
"""

from __future__ import annotations

import base64
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import importlib.util
import io
import json
import os
from pathlib import Path
import re
import secrets
import threading
import time
from typing import Any
import urllib.error
import urllib.parse
import urllib.request
from xml.sax.saxutils import escape as xml_escape

HOST = os.environ.get("PA_HOST", "127.0.0.1")
PORT = int(os.environ.get("PA_PORT", "8787"))
OLLAMA_URL = os.environ.get("OLLAMA_URL", "http://127.0.0.1:11434").rstrip("/")
OLLAMA_MODEL = os.environ.get("OLLAMA_MODEL", "falcon3:7b")

DATA_DIR = Path(__file__).resolve().parent / "data"
STATE_PATH = DATA_DIR / "personaa_state.json"
TOKEN_PATH = DATA_DIR / "api_token.txt"
STATE_LOCK = threading.Lock()

KOKORO_VOICES = [
    {"id": "af_heart", "label": "Heart (Warm Female)"},
    {"id": "af_bella", "label": "Bella (Clear Female)"},
    {"id": "am_adam", "label": "Adam (Natural Male)"},
    {"id": "bf_emma", "label": "Emma (British Female)"},
    {"id": "bm_george", "label": "George (British Male)"},
]

_KOKORO_PIPELINE = None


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
        },
        "messages": [],
        "calls": [],
        "appointments": [],
        "goals": [],
    }


def _load_state() -> dict[str, Any]:
    DATA_DIR.mkdir(parents=True, exist_ok=True)
    if not STATE_PATH.exists():
        st = _default_state()
        STATE_PATH.write_text(json.dumps(st, ensure_ascii=False, indent=2), encoding="utf-8")
        return st
    try:
        st = json.loads(STATE_PATH.read_text(encoding="utf-8"))
        base = _default_state()
        base.update(st)
        return base
    except (json.JSONDecodeError, OSError):
        return _default_state()


def _save_state(st: dict[str, Any]) -> None:
    DATA_DIR.mkdir(parents=True, exist_ok=True)
    STATE_PATH.write_text(json.dumps(st, ensure_ascii=False, indent=2), encoding="utf-8")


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
    for n in names:
        if "falcon" in n.lower():
            return n
    if names:
        return names[0]
    return OLLAMA_MODEL


def ollama_chat(prompt: str, timeout: int = 45) -> str | None:
    model = _pick_ollama_model()
    payload = json.dumps({
        "model": model,
        "messages": [{"role": "user", "content": prompt}],
        "stream": False,
        "options": {"temperature": 0.3},
    }).encode("utf-8")
    req = urllib.request.Request(
        f"{OLLAMA_URL}/api/chat",
        data=payload,
        headers={"Content-Type": "application/json"},
        method="POST",
    )
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            data = json.loads(resp.read().decode("utf-8"))
            msg = data.get("message", {})
            text = (msg.get("content") or data.get("response") or "").strip()
            return text or None
    except (urllib.error.URLError, TimeoutError, OSError, json.JSONDecodeError):
        return None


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


def synthesize_kokoro_wav(text: str, voice: str = "af_heart") -> bytes | None:
    """Synthesizes WAV audio with local Kokoro (`pip install kokoro soundfile`)."""
    global _KOKORO_PIPELINE
    clean = text.strip()[:1200]
    if not clean:
        return None
    try:
        import soundfile as sf  # type: ignore
        from kokoro import KPipeline  # type: ignore
    except ImportError:
        return None

    try:
        if _KOKORO_PIPELINE is None:
            _KOKORO_PIPELINE = KPipeline(lang_code="a")
        chunks = []
        for _, _, audio in _KOKORO_PIPELINE(clean, voice=voice or "af_heart"):
            chunks.append(audio)
        if not chunks:
            return None
        import numpy as np  # type: ignore

        merged = np.concatenate(chunks)
        buf = io.BytesIO()
        sf.write(buf, merged, 24000, format="WAV")
        return buf.getvalue()
    except Exception:
        return None


def _norm_key(channel: str, sender: str, body: str) -> str:
    ws = re.sub(r"\s+", " ", body.strip().lower())
    return f"{channel.strip().lower()}|{sender.strip().lower()}|{ws}"


class PersonaaHandler(BaseHTTPRequestHandler):
    server_version = "PersonaaPC/1.0"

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

    def _read_json(self) -> dict[str, Any]:
        obj = self._read_any_json()
        return obj if isinstance(obj, dict) else {}

    def _check_auth(self) -> bool:
        tok = self.headers.get("X-PA-Token", "").strip()
        if tok == API_TOKEN:
            return True
        self._send_json(401, {"error": "Unauthorized: invalid X-PA-Token"})
        return False

    def do_GET(self) -> None:
        parsed = urllib.parse.urlparse(self.path)
        path = parsed.path.rstrip("/") or "/"

        if path == "/health":
            ollama_ok, installed = _ollama_tags()
            self._send_json(200, {
                "ok": True,
                "mode": "local_pc",
                "ollama_connected": ollama_ok,
                "ollama_model": _pick_ollama_model(),
                "installed_models": installed,
                "kokoro_available": importlib.util.find_spec("kokoro") is not None,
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
            elif path == "/appointments":
                self._send_json(200, sorted(st["appointments"], key=lambda a: a.get("start_iso", "")))
            elif path == "/goals":
                self._send_json(200, list(reversed(st["goals"])))
            elif path == "/voices/kokoro":
                self._send_json(200, KOKORO_VOICES)
            else:
                self._send_json(404, {"error": f"Unknown endpoint: {path}"})

    def do_PUT(self) -> None:
        if not self._check_auth():
            return
        path = urllib.parse.urlparse(self.path).path.rstrip("/")
        raw_payload = self._read_any_json()
        body = raw_payload if isinstance(raw_payload, dict) else {}
        with STATE_LOCK:
            st = _load_state()
            if path == "/profile":
                for k, v in body.items():
                    if k not in ("gemini_api_key", "openai_api_key", "twilio_account_sid", "twilio_auth_token"):
                        st["profile"][k] = v
                _save_state(st)
                self._send_json(200, st["profile"])
            else:
                self._send_json(404, {"error": f"Unknown PUT: {path}"})

    def do_PATCH(self) -> None:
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
                        if "priority" in body:
                            m["priority"] = body["priority"]
                            m["action_required"] = 1 if body["priority"] in ("critical", "action_needed") else 0
                        _save_state(st)
                        self._send_json(200, m)
                        return
                self._send_json(404, {"error": "Message not found"})
            elif m_goal:
                gid = int(m_goal.group(1))
                for g in st["goals"]:
                    if g["id"] == gid:
                        pct = int(body.get("progress_pct", g.get("progress_pct", 0)))
                        g["progress_pct"] = pct
                        if pct >= 100:
                            g["status"] = "completed"
                        _save_state(st)
                        self._send_json(200, g)
                        return
                self._send_json(404, {"error": "Goal not found"})
            else:
                self._send_json(404, {"error": f"Unknown PATCH: {path}"})

    def do_DELETE(self) -> None:
        if not self._check_auth():
            return
        path = urllib.parse.urlparse(self.path).path.rstrip("/")
        m_goal = re.fullmatch(r"/goals/(\d+)", path)
        if not m_goal:
            self._send_json(404, {"error": f"Unknown DELETE: {path}"})
            return
        gid = int(m_goal.group(1))
        with STATE_LOCK:
            st = _load_state()
            st["goals"] = [g for g in st["goals"] if g["id"] != gid]
            _save_state(st)
        self._send_json(200, {"deleted": gid})

    def do_POST(self) -> None:
        parsed = urllib.parse.urlparse(self.path)
        path = parsed.path.rstrip("/")

        # Twilio webhook uses TwiML response (no X-PA-Token from Twilio)
        if path == "/twilio/voice":
            length = int(self.headers.get("Content-Length", "0") or 0)
            raw_form = self.rfile.read(length).decode("utf-8", errors="replace")
            form = urllib.parse.parse_qs(raw_form)
            call_sid = (form.get("CallSid") or [f"tw_{int(time.time())}"])[0]
            caller = (form.get("From") or ["Caller"])[0]
            speech = (form.get("SpeechResult") or [""])[0]
            with STATE_LOCK:
                st = _load_state()
                owner = st["profile"].get("name", "User")
                ai_reply = ollama_chat(
                    f"You are {owner}'s polite phone secretary. Answer in 1-2 short spoken sentences. Caller ({caller}) said: {speech or 'Hello'}"
                ) or f"Hello, you reached {owner}'s assistant. Please leave your message or request an appointment."
                st["calls"].append({
                    "id": _alloc_id(st),
                    "call_sid": call_sid,
                    "caller_number": caller,
                    "started_at": time.strftime("%Y-%m-%dT%H:%M:%S"),
                    "transcript": f"Caller: {speech}\nAssistant: {ai_reply}\n",
                    "appointment_id": None,
                    "status": "completed",
                })
                _save_state(st)
            twiml = (
                '<?xml version="1.0" encoding="UTF-8"?>'
                "<Response>"
                '<Gather input="speech" timeout="4" action="/twilio/voice" method="POST">'
                f"<Say>{xml_escape(ai_reply)}</Say>"
                "</Gather>"
                "</Response>"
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
            owner = st["profile"].get("name", "User")

            if path == "/messages/ingest":
                chan = str(body.get("channel", "message"))
                sname = str(body.get("sender_name", "Unknown"))
                saddr = str(body.get("sender_address", sname))
                subj = str(body.get("subject", ""))
                text = str(body.get("body", ""))
                ext_id = str(body.get("external_id", ""))
                nkey = _norm_key(chan, sname, text)
                for m in st["messages"]:
                    if (ext_id and m.get("external_id") == ext_id) or _norm_key(
                        m.get("channel", ""), m.get("sender_name", ""), m.get("body", "")
                    ) == nkey:
                        self._send_json(200, m)
                        return

                ai_raw = ollama_chat(
                    f"You are {owner}'s executive assistant.\n"
                    f"Analyze this {chan} from {sname} (Subject: {subj}):\n{text}\n\n"
                    'Return ONLY JSON: {"intent_type":"meeting_request|problem_reported|response_needed|info_delivered|general",'
                    '"priority":"critical|action_needed|attention|not_important",'
                    '"needs_summary":"...","analysis":"specific diagnosis + 2 concrete options/solutions",'
                    '"action_required":true,"suggested_reply":"concrete non-generic reply in message language"}'
                )
                parsed_ai = _extract_json(ai_raw) or {}
                row = {
                    "id": _alloc_id(st),
                    "channel": chan,
                    "sender_name": sname,
                    "sender_address": saddr,
                    "subject": subj,
                    "body": text,
                    "received_at": time.strftime("%Y-%m-%dT%H:%M:%S"),
                    "analysis": str(parsed_ai.get("analysis") or f"From {sname} on {subj or text[:60]}"),
                    "suggested_reply": str(parsed_ai.get("suggested_reply") or f"Hi {sname}, regarding {subj or 'your message'}, let's confirm the next step today."),
                    "action_required": 1 if parsed_ai.get("action_required", True) else 0,
                    "priority": str(parsed_ai.get("priority") or "action_needed"),
                    "status": "unread",
                    "external_id": ext_id,
                    "intent_type": str(parsed_ai.get("intent_type") or "general"),
                    "needs_summary": str(parsed_ai.get("needs_summary") or text[:140]),
                    "transcript": "",
                }
                st["messages"].append(row)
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
                row = {
                    "id": _alloc_id(st),
                    "channel": chan,
                    "sender_name": sname,
                    "sender_address": saddr,
                    "subject": "Voice message",
                    "body": transcript,
                    "received_at": time.strftime("%Y-%m-%dT%H:%M:%S"),
                    "analysis": f"Local PC voice note from {sname}.",
                    "suggested_reply": f"Hi {sname}, I received your voice note.",
                    "action_required": 1,
                    "priority": "action_needed",
                    "status": "unread",
                    "external_id": "",
                    "intent_type": "response_needed",
                    "needs_summary": transcript[:140],
                    "transcript": transcript,
                }
                st["messages"].append(row)
                _save_state(st)
                self._send_json(200, row)
                return

            m_send = re.fullmatch(r"/messages/(\d+)/send", path)
            if m_send:
                mid = int(m_send.group(1))
                for m in st["messages"]:
                    if m["id"] == mid:
                        m["suggested_reply"] = str(body.get("reply_text", m["suggested_reply"]))
                        m["status"] = "replied"
                _save_state(st)
                self._send_json(200, {"ok": True})
                return

            if path == "/agent/ask":
                query = str(body.get("query", ""))
                ctx = {
                    "owner": owner,
                    "unread_messages": [m for m in st["messages"] if m.get("status") == "unread"][-15:],
                    "calls": st["calls"][-10:],
                    "appointments": st["appointments"][-10:],
                    "goals": st["goals"],
                }
                reply = ollama_chat(
                    f"You are Personaa, {owner}'s private AI assistant running locally via Ollama.\n"
                    f"Live data: {json.dumps(ctx, ensure_ascii=False)}\n\n"
                    f"User request: {query}\nAnswer clearly and concretely."
                ) or "Ollama did not respond. Make sure `ollama serve` is running on your PC."
                self._send_json(200, {"reply": reply})
                return

            if path == "/calls/free-turn":
                csid = str(body.get("call_sid", f"free_{int(time.time())}"))
                caller = str(body.get("caller_number", "Caller"))
                speech = str(body.get("speech", ""))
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
                say = ollama_chat(
                    f"You are {owner}'s warm AI phone secretary. Reply in 1-2 short sentences.\n"
                    f"Transcript:\n{row['transcript']}"
                ) or f"I've noted your request for {owner}. Anything else I should pass along?"
                row["transcript"] += f"Assistant: {say}\n"
                _save_state(st)
                self._send_json(200, {"call_sid": csid, "say": say, "done": False})
                return

            if path == "/goals":
                tip = ollama_chat(
                    f"Give 1 short actionable tip for goal '{body.get('title')}' (category: {body.get('category')})."
                ) or "Break this into one 20-minute session today."
                row = {
                    "id": _alloc_id(st),
                    "title": str(body.get("title", "")),
                    "category": str(body.get("category", "personal")),
                    "target_date": str(body.get("target_date", "")),
                    "progress_pct": 0,
                    "reminder_hhmm": str(body.get("reminder_hhmm", "09:00")),
                    "last_tip": tip,
                    "status": "active",
                    "priority": str(body.get("priority", "serious")),
                    "horizon": str(body.get("horizon", "lifetime")),
                }
                st["goals"].append(row)
                _save_state(st)
                self._send_json(200, row)
                return

            m_coach = re.fullmatch(r"/goals/(\d+)/coach", path)
            if m_coach:
                gid = int(m_coach.group(1))
                for g in st["goals"]:
                    if g["id"] == gid:
                        g["last_tip"] = ollama_chat(
                            f"Give 1 motivating coaching tip for '{g['title']}' currently at {g['progress_pct']}%."
                        ) or g["last_tip"]
                        _save_state(st)
                        self._send_json(200, g)
                        return
                self._send_json(404, {"error": "Goal not found"})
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

            if path == "/sync/gmail":
                self._send_json(200, {"synced": 0})
                return

        self._send_json(404, {"error": f"Unknown POST: {path}"})


def main() -> None:
    print("=" * 64)
    print("Personaa Private PC Server")
    print(f"Listening on   : http://{HOST}:{PORT}")
    print(f"Ollama URL     : {OLLAMA_URL} (model: {_pick_ollama_model()})")
    print(f"API Token      : {API_TOKEN}")
    print("Enter your tunnel HTTPS URL & API Token inside Personaa -> Settings.")
    print("=" * 64)
    ThreadingHTTPServer((HOST, PORT), PersonaaHandler).serve_forever()


if __name__ == "__main__":
    main()
