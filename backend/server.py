"""FastAPI server for the Personal Assistant mobile app and Twilio webhooks."""
from __future__ import annotations

from datetime import datetime
import base64
import hashlib
import hmac
from typing import Any
from urllib.parse import parse_qs

import uvicorn
import requests
from fastapi import Depends, FastAPI, Header, HTTPException, Request, Response
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import FileResponse
from pydantic import BaseModel, Field

from .config import get_config
from .db import fetch_profile, get_connection, init_db, update_profile
from .gemini_client import GeminiClient
from .kokoro_tts import AUDIO_DIR, KOKORO_VOICES, synthesize_kokoro_wav
from .telephony import handle_call_turn, handle_incoming_call
from .tools_service import (
    book_appointment,
    find_free_slots,
    get_matches_tonight,
    get_prayer_times,
    get_weather,
)

app = FastAPI(title="Personal Assistant API", version="0.1.0")
app.add_middleware(
    CORSMiddleware,
    allow_origins=["*"],
    allow_methods=["*"],
    allow_headers=["*"],
)


@app.on_event("startup")
def _startup() -> None:
    init_db()


def _verify_token(x_pa_token: str = Header(default="")) -> None:
    expected = get_config().api_token
    if expected and x_pa_token != expected:
        raise HTTPException(status_code=401, detail="Invalid or missing X-PA-Token.")


class ProfileUpdate(BaseModel):
    name: str | None = None
    email: str | None = None
    phone: str | None = None
    sleep_start: str | None = None
    sleep_end: str | None = None
    auto_answer_calls: int | None = None
    city: str | None = None
    country: str | None = None
    lat: float | None = None
    lon: float | None = None
    language: str | None = None
    gemini_api_key: str | None = None
    twilio_account_sid: str | None = None
    twilio_auth_token: str | None = None
    twilio_phone_number: str | None = None
    setup_completed: int | None = None
    kokoro_voice: str | None = None
    auto_reply_emails: int | None = None
    auto_reply_messages: int | None = None
    openai_api_key: str | None = None
    openai_voice: str | None = None


class IncomingMessage(BaseModel):
    channel: str = Field(
        ...,
        pattern="^(email|sms|whatsapp|teams|telegram|skype|webex|message|voice_note)$",
    )
    sender_name: str = Field(..., min_length=1)
    sender_address: str = Field(..., min_length=1)
    subject: str = ""
    body: str = Field(..., min_length=1)
    received_at: str | None = None
    external_id: str = ""


class IncomingVoiceMessage(BaseModel):
    channel: str = Field(
        default="whatsapp",
        pattern="^(email|sms|whatsapp|teams|telegram|skype|webex|message|voice_note)$",
    )
    sender_name: str = Field(..., min_length=1)
    sender_address: str = Field(..., min_length=1)
    audio_base64: str = Field(..., min_length=4)
    mime_type: str = "audio/ogg"
    external_id: str = ""


class SendReplyRequest(BaseModel):
    reply_text: str = Field(..., min_length=1)


class AppointmentCreate(BaseModel):
    title: str = Field(..., min_length=1)
    with_person: str = ""
    start_iso: str = Field(..., min_length=10)
    duration_minutes: int = Field(default=30, ge=5, le=480)
    notes: str = ""


class AgentQuery(BaseModel):
    query: str = Field(..., min_length=1)


class ReminderCreate(BaseModel):
    kind: str = "exercise"
    title: str = Field(..., min_length=1)
    time_hhmm: str = Field(..., pattern=r"^\d{2}:\d{2}$")


class LifeGoalCreate(BaseModel):
    title: str = Field(..., min_length=1)
    category: str = "personal"
    target_date: str = ""
    reminder_hhmm: str = Field(default="09:00", pattern=r"^\d{2}:\d{2}$")


class LifeGoalUpdate(BaseModel):
    progress_pct: int | None = Field(default=None, ge=0, le=100)
    status: str | None = None
    reminder_hhmm: str | None = Field(default=None, pattern=r"^\d{2}:\d{2}$")


class DeviceCalendarEvent(BaseModel):
    external_id: str = Field(..., min_length=1)
    title: str = Field(..., min_length=1)
    start_iso: str = Field(..., min_length=10)
    end_iso: str = Field(..., min_length=10)


class GmailSyncRequest(BaseModel):
    access_token: str = Field(..., min_length=10)


def _sanitize_profile(raw: dict[str, Any]) -> dict[str, Any]:
    """Never return raw API secrets over GET/PUT; expose boolean flags + phone number."""
    safe = dict(raw)
    gemini_key = str(safe.pop("gemini_api_key", "") or "")
    openai_key = str(safe.pop("openai_api_key", "") or "")
    tw_sid = str(safe.pop("twilio_account_sid", "") or "")
    tw_tok = str(safe.pop("twilio_auth_token", "") or "")
    safe["gemini_api_key_set"] = bool(gemini_key.strip() or get_config().gemini_api_key.strip())
    safe["openai_api_key_set"] = bool(openai_key.strip())
    safe["twilio_configured"] = bool(
        (tw_sid.strip() and tw_tok.strip())
        or (get_config().twilio_account_sid.strip() and get_config().twilio_auth_token.strip())
    )
    return safe


@app.get("/health")
def health() -> dict[str, Any]:
    return {"status": "ok", "gemini_configured": GeminiClient().is_configured}


@app.get("/profile", dependencies=[Depends(_verify_token)])
def get_profile() -> dict[str, Any]:
    return _sanitize_profile(fetch_profile())


@app.put("/profile", dependencies=[Depends(_verify_token)])
def put_profile(body: ProfileUpdate) -> dict[str, Any]:
    data = {k: v for k, v in body.model_dump().items() if v is not None}
    return _sanitize_profile(update_profile(data))


@app.post("/setup/test-gemini", dependencies=[Depends(_verify_token)])
def test_gemini_key(body: dict[str, str] | None = None) -> dict[str, Any]:
    key = (body or {}).get("gemini_api_key", "").strip()
    client = GeminiClient(api_key=key if key else None)
    if not client.is_configured:
        return {"ok": False, "detail": "No Gemini API key provided."}
    reply = client._generate("Reply with OK only.", timeout_sec=10)
    if reply:
        return {"ok": True, "detail": "Gemini key verified."}
    return {"ok": False, "detail": "Could not reach Gemini or key was rejected."}


@app.get("/messages", dependencies=[Depends(_verify_token)])
def list_messages() -> list[dict[str, Any]]:
    conn = get_connection()
    try:
        rows = conn.execute(
            "SELECT * FROM messages ORDER BY received_at DESC, id DESC"
        ).fetchall()
        return [dict(r) for r in rows]
    finally:
        conn.close()


@app.post("/messages/ingest", dependencies=[Depends(_verify_token)])
def ingest_message(msg: IncomingMessage) -> dict[str, Any]:
    conn = get_connection()
    try:
        if msg.external_id:
            existing = conn.execute(
                "SELECT * FROM messages WHERE external_id = ?", (msg.external_id,)
            ).fetchone()
            if existing:
                return dict(existing)

        profile = fetch_profile()
        received = msg.received_at or datetime.now().isoformat(timespec="seconds")
        ai = GeminiClient().analyze_message(
            channel=msg.channel,
            sender_name=msg.sender_name,
            subject=msg.subject,
            body=msg.body,
            user_name=profile.get("name", "User"),
        )
        cur = conn.execute(
            """
            INSERT INTO messages (
                channel, sender_name, sender_address, subject, body,
                received_at, analysis, suggested_reply, action_required,
                status, external_id, intent_type, needs_summary
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, 'unread', ?, ?, ?)
            """,
            (
                msg.channel,
                msg.sender_name,
                msg.sender_address,
                msg.subject,
                msg.body,
                received,
                ai["analysis"],
                ai["suggested_reply"],
                1 if ai["action_required"] else 0,
                msg.external_id,
                ai["intent_type"],
                ai["needs_summary"],
            ),
        )
        conn.commit()
        row = conn.execute(
            "SELECT * FROM messages WHERE id = ?", (cur.lastrowid,)
        ).fetchone()
        return dict(row) if row else {}
    finally:
        conn.close()


@app.post("/messages/ingest-voice", dependencies=[Depends(_verify_token)])
def ingest_voice_message(msg: IncomingVoiceMessage) -> dict[str, Any]:
    import base64
    import binascii

    try:
        audio_bytes = base64.b64decode(msg.audio_base64, validate=True)
    except (binascii.Error, ValueError) as exc:
        raise HTTPException(status_code=400, detail="Invalid base64 audio payload.") from exc

    client = GeminiClient()
    transcript = client.transcribe_audio(audio_bytes, mime_type=msg.mime_type)
    if not transcript:
        transcript = "(Voice message received; configure Gemini or OpenAI key for transcription.)"

    profile = fetch_profile()
    ai = client.analyze_message(
        channel=msg.channel,
        sender_name=msg.sender_name,
        subject="Voice message",
        body=transcript,
        user_name=profile.get("name", "User"),
    )
    received = datetime.now().isoformat(timespec="seconds")
    conn = get_connection()
    try:
        cur = conn.execute(
            """
            INSERT INTO messages (
                channel, sender_name, sender_address, subject, body,
                received_at, analysis, suggested_reply, action_required,
                status, external_id, intent_type, needs_summary, transcript
            ) VALUES (?, ?, ?, 'Voice message', ?, ?, ?, ?, ?, 'unread', ?, ?, ?, ?)
            """,
            (
                msg.channel,
                msg.sender_name,
                msg.sender_address,
                transcript,
                received,
                ai["analysis"],
                ai["suggested_reply"],
                1 if ai["action_required"] else 0,
                msg.external_id,
                ai["intent_type"],
                ai["needs_summary"],
                transcript,
            ),
        )
        conn.commit()
        row = conn.execute(
            "SELECT * FROM messages WHERE id = ?", (cur.lastrowid,)
        ).fetchone()
        return dict(row) if row else {}
    finally:
        conn.close()


@app.post("/messages/{message_id}/send", dependencies=[Depends(_verify_token)])
def send_reply(message_id: int, body: SendReplyRequest) -> dict[str, Any]:
    conn = get_connection()
    try:
        row = conn.execute("SELECT * FROM messages WHERE id = ?", (message_id,)).fetchone()
        if not row:
            raise HTTPException(status_code=404, detail="Message not found.")
        conn.execute(
            "UPDATE messages SET suggested_reply = ?, status = 'replied' WHERE id = ?",
            (body.reply_text, message_id),
        )
        conn.commit()
        updated = conn.execute(
            "SELECT * FROM messages WHERE id = ?", (message_id,)
        ).fetchone()
        return {"sent": True, "message": dict(updated) if updated else {}}
    finally:
        conn.close()


@app.get("/appointments", dependencies=[Depends(_verify_token)])
def list_appointments() -> list[dict[str, Any]]:
    conn = get_connection()
    try:
        rows = conn.execute(
            "SELECT * FROM appointments ORDER BY start_iso ASC"
        ).fetchall()
        return [dict(r) for r in rows]
    finally:
        conn.close()


@app.get("/appointments/free-slots", dependencies=[Depends(_verify_token)])
def free_slots() -> dict[str, Any]:
    return {"slots": find_free_slots()}


@app.post("/appointments", dependencies=[Depends(_verify_token)])
def create_appointment(body: AppointmentCreate) -> dict[str, Any]:
    try:
        return book_appointment(
            title=body.title,
            with_person=body.with_person,
            start_iso=body.start_iso,
            duration_minutes=body.duration_minutes,
            notes=body.notes,
        )
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from exc


@app.get("/reminders", dependencies=[Depends(_verify_token)])
def list_reminders() -> list[dict[str, Any]]:
    conn = get_connection()
    try:
        rows = conn.execute("SELECT * FROM reminders ORDER BY time_hhmm ASC").fetchall()
        return [dict(r) for r in rows]
    finally:
        conn.close()


@app.post("/reminders", dependencies=[Depends(_verify_token)])
def create_reminder(body: ReminderCreate) -> dict[str, Any]:
    conn = get_connection()
    try:
        cur = conn.execute(
            "INSERT INTO reminders (kind, title, time_hhmm) VALUES (?, ?, ?)",
            (body.kind, body.title, body.time_hhmm),
        )
        conn.commit()
        row = conn.execute(
            "SELECT * FROM reminders WHERE id = ?", (cur.lastrowid,)
        ).fetchone()
        return dict(row) if row else {}
    finally:
        conn.close()


@app.get("/calls", dependencies=[Depends(_verify_token)])
def list_calls() -> list[dict[str, Any]]:
    conn = get_connection()
    try:
        rows = conn.execute("SELECT * FROM call_logs ORDER BY id DESC").fetchall()
        return [dict(r) for r in rows]
    finally:
        conn.close()


@app.get("/goals", dependencies=[Depends(_verify_token)])
def list_goals() -> list[dict[str, Any]]:
    conn = get_connection()
    try:
        rows = conn.execute("SELECT * FROM life_goals ORDER BY id DESC").fetchall()
        return [dict(r) for r in rows]
    finally:
        conn.close()


@app.post("/goals", dependencies=[Depends(_verify_token)])
def create_goal(body: LifeGoalCreate) -> dict[str, Any]:
    today_prefix = datetime.now().date().isoformat()
    conn = get_connection()
    try:
        appts = [
            dict(r)
            for r in conn.execute(
                "SELECT * FROM appointments WHERE start_iso LIKE ? ORDER BY start_iso ASC",
                (f"{today_prefix}%",),
            ).fetchall()
        ]
        coaching = GeminiClient().coach_life_goal(
            title=body.title,
            category=body.category,
            progress_pct=0,
            target_date=body.target_date,
            today_appointments=appts,
        )
        now_iso = datetime.now().isoformat(timespec="seconds")
        cur = conn.execute(
            """
            INSERT INTO life_goals (
                title, category, target_date, progress_pct,
                reminder_hhmm, last_tip, status, created_at
            ) VALUES (?, ?, ?, 0, ?, ?, 'active', ?)
            """,
            (
                body.title,
                body.category,
                body.target_date,
                body.reminder_hhmm,
                coaching["tip"],
                now_iso,
            ),
        )
        conn.commit()
        row = conn.execute(
            "SELECT * FROM life_goals WHERE id = ?", (cur.lastrowid,)
        ).fetchone()
        return dict(row) if row else {}
    finally:
        conn.close()


@app.post("/goals/{goal_id}/coach", dependencies=[Depends(_verify_token)])
def coach_goal(goal_id: int) -> dict[str, Any]:
    today_prefix = datetime.now().date().isoformat()
    conn = get_connection()
    try:
        row = conn.execute(
            "SELECT * FROM life_goals WHERE id = ?", (goal_id,)
        ).fetchone()
        if not row:
            raise HTTPException(status_code=404, detail="Goal not found.")
        goal = dict(row)
        appts = [
            dict(r)
            for r in conn.execute(
                "SELECT * FROM appointments WHERE start_iso LIKE ? ORDER BY start_iso ASC",
                (f"{today_prefix}%",),
            ).fetchall()
        ]
        coaching = GeminiClient().coach_life_goal(
            title=goal["title"],
            category=goal["category"],
            progress_pct=int(goal["progress_pct"]),
            target_date=goal["target_date"],
            today_appointments=appts,
        )
        conn.execute(
            "UPDATE life_goals SET last_tip = ? WHERE id = ?",
            (coaching["tip"], goal_id),
        )
        conn.commit()
        updated = conn.execute(
            "SELECT * FROM life_goals WHERE id = ?", (goal_id,)
        ).fetchone()
        return dict(updated) if updated else {}
    finally:
        conn.close()


@app.patch("/goals/{goal_id}", dependencies=[Depends(_verify_token)])
def update_goal(goal_id: int, body: LifeGoalUpdate) -> dict[str, Any]:
    updates = {k: v for k, v in body.model_dump().items() if v is not None}
    conn = get_connection()
    try:
        row = conn.execute(
            "SELECT * FROM life_goals WHERE id = ?", (goal_id,)
        ).fetchone()
        if not row:
            raise HTTPException(status_code=404, detail="Goal not found.")
        if updates:
            if updates.get("progress_pct") == 100 and "status" not in updates:
                updates["status"] = "completed"
            clauses = ", ".join(f"{k} = ?" for k in updates)
            conn.execute(
                f"UPDATE life_goals SET {clauses} WHERE id = ?",
                [*updates.values(), goal_id],
            )
            conn.commit()
        updated = conn.execute(
            "SELECT * FROM life_goals WHERE id = ?", (goal_id,)
        ).fetchone()
        return dict(updated) if updated else {}
    finally:
        conn.close()


@app.delete("/goals/{goal_id}", dependencies=[Depends(_verify_token)])
def delete_goal(goal_id: int) -> dict[str, bool]:
    conn = get_connection()
    try:
        conn.execute("DELETE FROM life_goals WHERE id = ?", (goal_id,))
        conn.commit()
        return {"deleted": True}
    finally:
        conn.close()


@app.post("/sync/calendar", dependencies=[Depends(_verify_token)])
def sync_calendar(events: list[DeviceCalendarEvent]) -> dict[str, int]:
    conn = get_connection()
    added = 0
    try:
        for ev in events:
            exists = conn.execute(
                "SELECT id FROM appointments WHERE external_id = ?",
                (ev.external_id,),
            ).fetchone()
            if exists:
                continue
            conn.execute(
                """
                INSERT INTO appointments
                (title, with_person, start_iso, end_iso, notes, source, external_id)
                VALUES (?, '', ?, ?, 'Synced from device calendar', 'device_calendar', ?)
                """,
                (ev.title, ev.start_iso, ev.end_iso, ev.external_id),
            )
            added += 1
        conn.commit()
        return {"synced": added}
    finally:
        conn.close()


@app.post("/sync/gmail", dependencies=[Depends(_verify_token)])
def sync_gmail(body: GmailSyncRequest) -> dict[str, int]:
    headers = {"Authorization": f"Bearer {body.access_token}"}
    try:
        list_resp = requests.get(
            "https://gmail.googleapis.com/gmail/v1/users/me/messages",
            headers=headers,
            params={"q": "is:unread", "maxResults": 10},
            timeout=10,
        )
        list_resp.raise_for_status()
        items = list_resp.json().get("messages") or []
    except (requests.RequestException, ValueError) as exc:
        raise HTTPException(status_code=400, detail=f"Gmail sync failed: {exc}") from exc

    profile = fetch_profile()
    client = GeminiClient()
    conn = get_connection()
    added = 0
    try:
        for item in items:
            msg_id = str(item.get("id", ""))
            if not msg_id:
                continue
            exists = conn.execute(
                "SELECT id FROM messages WHERE external_id = ?", (msg_id,)
            ).fetchone()
            if exists:
                continue
            detail_resp = requests.get(
                f"https://gmail.googleapis.com/gmail/v1/users/me/messages/{msg_id}",
                headers=headers,
                params={"format": "metadata", "metadataHeaders": ["From", "Subject"]},
                timeout=10,
            )
            if detail_resp.status_code != 200:
                continue
            detail = detail_resp.json()
            hdrs = {
                h["name"].lower(): h["value"]
                for h in (detail.get("payload", {}).get("headers") or [])
                if "name" in h and "value" in h
            }
            sender = hdrs.get("from", "Unknown")
            subject = hdrs.get("subject", "(No subject)")
            snippet = str(detail.get("snippet", "")) or subject
            ai = client.analyze_message(
                channel="email",
                sender_name=sender,
                subject=subject,
                body=snippet,
                user_name=str(profile.get("name", "User")),
            )
            conn.execute(
                """
                INSERT INTO messages (
                    channel, sender_name, sender_address, subject, body,
                    received_at, analysis, suggested_reply, action_required,
                    status, external_id, intent_type, needs_summary
                ) VALUES ('email', ?, ?, ?, ?, ?, ?, ?, ?, 'unread', ?, ?, ?)
                """,
                (
                    sender,
                    sender,
                    subject,
                    snippet,
                    datetime.now().isoformat(timespec="seconds"),
                    ai["analysis"],
                    ai["suggested_reply"],
                    1 if ai["action_required"] else 0,
                    msg_id,
                    ai["intent_type"],
                    ai["needs_summary"],
                ),
            )
            added += 1
        conn.commit()
        return {"synced": added}
    finally:
        conn.close()


@app.post("/agent/ask", dependencies=[Depends(_verify_token)])
def ask_agent(body: AgentQuery) -> dict[str, Any]:
    q_lower = body.query.lower()
    action_taken = ""
    if ("remind" in q_lower or "exercise" in q_lower) and any(
        w in q_lower for w in ("set", "add", "create")
    ):
        import re

        m = re.search(r"\b(\d{2}:\d{2})\b", body.query)
        hhmm = m.group(1) if m else "18:00"
        conn = get_connection()
        try:
            conn.execute(
                "INSERT INTO reminders (kind, title, time_hhmm) VALUES ('exercise', ?, ?)",
                (body.query[:60], hhmm),
            )
            conn.commit()
            action_taken = f"Added reminder at {hhmm}."
        finally:
            conn.close()

    profile = fetch_profile()
    today_prefix = datetime.now().date().isoformat()
    conn = get_connection()
    try:
        msgs = [
            dict(r)
            for r in conn.execute(
                "SELECT * FROM messages WHERE status = 'unread' ORDER BY id DESC LIMIT 20"
            ).fetchall()
        ]
        appts = [
            dict(r)
            for r in conn.execute(
                "SELECT * FROM appointments WHERE start_iso LIKE ? ORDER BY start_iso ASC",
                (f"{today_prefix}%",),
            ).fetchall()
        ]
        rems = [
            dict(r)
            for r in conn.execute("SELECT * FROM reminders WHERE enabled = 1").fetchall()
        ]
        goals = [
            dict(r)
            for r in conn.execute(
                "SELECT * FROM life_goals WHERE status = 'active' ORDER BY id DESC"
            ).fetchall()
        ]
        calls = [
            dict(r)
            for r in conn.execute(
                "SELECT * FROM call_logs ORDER BY id DESC LIMIT 20"
            ).fetchall()
        ]
    finally:
        conn.close()

    client = GeminiClient()
    context = {
        "inbox_summary": client.summarize_inbox(msgs),
        "today_appointments": appts,
        "weather": get_weather(
            float(profile.get("lat", 24.7136)),
            float(profile.get("lon", 46.6753)),
            str(profile.get("city", "Riyadh")),
        ),
        "prayer_times": get_prayer_times(
            str(profile.get("city", "Riyadh")),
            str(profile.get("country", "Saudi Arabia")),
        ),
        "matches_tonight": get_matches_tonight(),
        "reminders": rems,
        "life_goals": goals,
        "call_logs": calls,
        "free_slots_today": find_free_slots()[:5],
    }
    result = client.answer_agent_query(body.query, context)
    if action_taken:
        result["action_taken"] = action_taken
        result["reply"] = f"{action_taken}\n{result.get('reply', '')}".strip()
    return result


@app.get("/voices/kokoro")
def list_kokoro_voices() -> list[dict[str, str]]:
    return KOKORO_VOICES


@app.post("/calls/free-turn", dependencies=[Depends(_verify_token)])
def free_call_turn(
    request: Request,
    body: dict[str, str],
) -> dict[str, Any]:
    """100% free in-app AI call turn (no Twilio required)."""
    call_sid = (body.get("call_sid") or "free_call").strip()
    caller_number = (body.get("caller_number") or "In-App Caller").strip()
    caller_speech = (body.get("speech") or "").strip()

    conn = get_connection()
    try:
        exists = conn.execute(
            "SELECT id FROM call_logs WHERE call_sid = ?", (call_sid,)
        ).fetchone()
    finally:
        conn.close()

    if not exists and not caller_speech:
        handle_incoming_call(call_sid, caller_number, "http://local/free")
        profile = fetch_profile()
        owner = profile.get("name", "the owner")
        say_text = (
            f"Hello, you have reached {owner}'s personal assistant. "
            "How can I help you today, or would you like to schedule an appointment?"
        )
        lang = str(profile.get("language", "en"))
        voice = str(profile.get("kokoro_voice", "af_heart"))
        wav = synthesize_kokoro_wav(say_text, language=lang, voice=voice)
        audio_url = f"{str(request.base_url).rstrip('/')}/audio/{wav.name}" if wav else ""
        return {"call_sid": call_sid, "say": say_text, "done": False, "audio_url": audio_url}

    if not exists:
        handle_incoming_call(call_sid, caller_number, "http://local/free")

    _, turn = handle_call_turn(
        call_sid,
        caller_speech,
        "http://local/free",
        audio_base_url=str(request.base_url),
    )
    profile = fetch_profile()
    lang = str(profile.get("language", "en"))
    voice = str(profile.get("kokoro_voice", "af_heart"))
    say_text = str(turn.get("say", ""))
    wav = synthesize_kokoro_wav(say_text, language=lang, voice=voice) if say_text else None
    audio_url = f"{str(request.base_url).rstrip('/')}/audio/{wav.name}" if wav else ""
    return {
        "call_sid": call_sid,
        "say": say_text,
        "done": bool(turn.get("done", False)),
        "audio_url": audio_url,
    }


@app.get("/audio/{filename}")
def serve_audio(filename: str) -> FileResponse:
    if "/" in filename or "\\" in filename or ".." in filename or not filename.endswith(".wav"):
        raise HTTPException(status_code=400, detail="Invalid audio filename.")
    target = (AUDIO_DIR / filename).resolve()
    if not target.is_file() or target.parent != AUDIO_DIR.resolve():
        raise HTTPException(status_code=404, detail="Audio not found.")
    return FileResponse(str(target), media_type="audio/wav")


def _verify_twilio_signature(request: Request, form: dict[str, list[str]]) -> None:
    profile = fetch_profile()
    auth_token = str(
        profile.get("twilio_auth_token") or get_config().twilio_auth_token or ""
    ).strip()
    if not auth_token:
        return
    sig = request.headers.get("X-Twilio-Signature", "").strip()
    if not sig:
        raise HTTPException(status_code=403, detail="Missing X-Twilio-Signature.")
    url = str(request.url)
    pieces = [url]
    for key in sorted(form.keys()):
        pieces.append(key + (form[key][0] if form[key] else ""))
    digest = hmac.new(
        auth_token.encode("utf-8"),
        "".join(pieces).encode("utf-8"),
        hashlib.sha1,
    ).digest()
    expected = base64.b64encode(digest).decode("ascii")
    if not hmac.compare_digest(sig, expected):
        raise HTTPException(status_code=403, detail="Invalid X-Twilio-Signature.")


@app.post("/twilio/voice")
async def twilio_voice(request: Request) -> Response:
    raw = (await request.body()).decode("utf-8", errors="replace")
    form = parse_qs(raw)
    _verify_twilio_signature(request, form)
    call_sid = (form.get("CallSid") or ["sim_call"])[0]
    caller = (form.get("From") or ["unknown"])[0]
    gather_url = str(request.url_for("twilio_gather"))
    twiml = handle_incoming_call(
        call_sid, caller, gather_url, audio_base_url=str(request.base_url)
    )
    return Response(content=twiml, media_type="application/xml")


@app.post("/twilio/gather")
async def twilio_gather(request: Request) -> Response:
    raw = (await request.body()).decode("utf-8", errors="replace")
    form = parse_qs(raw)
    _verify_twilio_signature(request, form)
    call_sid = (form.get("CallSid") or ["sim_call"])[0]
    speech = (form.get("SpeechResult") or [""])[0]
    gather_url = str(request.url_for("twilio_gather"))
    twiml, _ = handle_call_turn(
        call_sid, speech, gather_url, audio_base_url=str(request.base_url)
    )
    return Response(content=twiml, media_type="application/xml")


def main() -> None:
    uvicorn.run("backend.server:app", host="127.0.0.1", port=8000, reload=False)


if __name__ == "__main__":
    main()
