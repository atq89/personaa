"""Twilio TwiML webhook helpers for AI call answering and call transcript recording."""
from __future__ import annotations

from datetime import datetime
from html import escape
from pathlib import Path
import random
import re
from typing import Any

from .db import fetch_profile, get_connection
from .gemini_client import GeminiClient, detect_language
from .kokoro_tts import synthesize_kokoro_wav, synthesize_openai_tts_wav
from .tools_service import book_appointment, find_free_slots


def _voice_config(language: str) -> tuple[str, str]:
    """Return (Twilio neural voice, speech recognition locale) for English or Arabic."""
    if language.lower().startswith("ar"):
        return ("Google.ar-XA-Wavenet-A", "ar-SA")
    return ("Google.en-US-Neural2-F", "en-US")


def _speak_tag(
    say_text: str,
    language: str,
    audio_base_url: str = "",
    kokoro_voice: str = "af_heart",
    openai_key: str = "",
    openai_voice: str = "coral",
) -> str:
    """Use OpenAI ChatGPT TTS (if key set) or Kokoro <Play>, else Google Neural/WaveNet <Say>."""
    if audio_base_url:
        wav_path = (
            synthesize_openai_tts_wav(say_text, openai_key, voice=openai_voice)
            if openai_key.strip()
            else None
        )
        if wav_path is None:
            wav_path = synthesize_kokoro_wav(say_text, language=language, voice=kokoro_voice)
        if wav_path is not None:
            safe_url = escape(f"{audio_base_url.rstrip('/')}/audio/{wav_path.name}", quote=True)
            return f"<Play>{safe_url}</Play>"
    safe_say = escape(say_text)
    voice, locale = _voice_config(language)
    return f'<Say voice="{voice}" language="{locale}">{safe_say}</Say>'


def _twiml_gather(
    say_text: str,
    action_url: str,
    language: str = "en",
    audio_base_url: str = "",
    kokoro_voice: str = "af_heart",
) -> str:
    safe_action = escape(action_url, quote=True)
    _, locale = _voice_config(language)
    speak = _speak_tag(
        say_text, language, audio_base_url=audio_base_url, kokoro_voice=kokoro_voice
    )
    fallback = _speak_tag("I did not hear anything. Goodbye.", language)
    return (
        '<?xml version="1.0" encoding="UTF-8"?>'
        "<Response>"
        f'<Gather input="speech" language="{locale}" action="{safe_action}" '
        f'method="POST" speechTimeout="auto">'
        f"{speak}"
        "</Gather>"
        f"{fallback}"
        "</Response>"
    )


def _twiml_hangup(
    say_text: str,
    language: str = "en",
    audio_base_url: str = "",
    kokoro_voice: str = "af_heart",
) -> str:
    speak = _speak_tag(
        say_text, language, audio_base_url=audio_base_url, kokoro_voice=kokoro_voice
    )
    return (
        '<?xml version="1.0" encoding="UTF-8"?>'
        "<Response>"
        f"{speak}"
        "<Hangup/>"
        "</Response>"
    )


def _pick_greeting(owner: str, language: str) -> str:
    if language.lower().startswith("ar"):
        options = [
            f"مرحباً، أنا سكرتير {owner}. كيف يمكنني مساعدتك اليوم؟",
            f"أهلاً بك، معك المساعد الشخصي لـ {owner}. تفضل، كيف أقدر أخدمك؟",
            f"السلام عليكم، أنا سكرتير {owner}. ما الذي تحتاج إليه اليوم أو هل تود حجز موعد؟",
        ]
    else:
        options = [
            f"Hello, I am {owner}'s secretary. How can I help you today?",
            f"Good day, you've reached {owner}'s personal assistant. What can I do for you today?",
            f"Hi there, I'm {owner}'s secretary. Please let me know how I can help or if you'd like an appointment.",
        ]
    return random.choice(options)


def handle_incoming_call(
    call_sid: str,
    caller_number: str,
    gather_url: str,
    db_path: Path | None = None,
    audio_base_url: str = "",
    platform: str = "phone",
) -> str:
    """Greet the caller, create a call_logs record, and ask how we can help."""
    profile = fetch_profile(db_path)
    owner = profile.get("name", "the owner")
    lang = str(profile.get("language", "en"))
    kokoro_voice = str(profile.get("kokoro_voice", "af_heart"))
    if not profile.get("auto_answer_calls", 1):
        return _twiml_hangup(
            f"Hello, {owner} is currently unavailable. Please leave a message by text or email.",
            language=lang,
            audio_base_url=audio_base_url,
            kokoro_voice=kokoro_voice,
        )

    now_iso = datetime.now().isoformat(timespec="seconds")
    greeting = _pick_greeting(owner, lang)
    conn = get_connection(db_path)
    try:
        conn.execute(
            """
            INSERT OR IGNORE INTO call_logs
            (call_sid, caller_number, started_at, transcript, status, platform)
            VALUES (?, ?, ?, ?, 'in_progress', ?)
            """,
            (call_sid, caller_number, now_iso, f"Assistant: {greeting}\n", platform),
        )
        conn.commit()
    finally:
        conn.close()
    return _twiml_gather(
        greeting, gather_url, language=lang, audio_base_url=audio_base_url, kokoro_voice=kokoro_voice
    )


def handle_call_turn(
    call_sid: str,
    caller_speech: str,
    gather_url: str,
    db_path: Path | None = None,
    audio_base_url: str = "",
) -> tuple[str, dict[str, Any]]:
    """Process caller speech, update transcript, optionally book appointment, return TwiML."""
    profile = fetch_profile(db_path)
    owner = profile.get("name", "the owner")
    lang = detect_language(caller_speech, default=str(profile.get("language", "en")))
    kokoro_voice = str(profile.get("kokoro_voice", "af_heart"))

    conn = get_connection(db_path)
    try:
        row = conn.execute(
            "SELECT * FROM call_logs WHERE call_sid = ?", (call_sid,)
        ).fetchone()
        if not row:
            return _twiml_hangup("Call session not found. Goodbye.", language=lang), {}
        transcript = row["transcript"] or ""
        caller_number = row["caller_number"] or ""
    finally:
        conn.close()

    transcript += f"Caller: {caller_speech}\n"
    free_slots = find_free_slots(db_path=db_path)
    client = GeminiClient()
    turn = client.next_call_turn(
        caller_speech=caller_speech,
        transcript_so_far=transcript,
        free_slots=free_slots,
        owner_name=owner,
        language=lang,
    )

    appointment_id = None
    chosen = turn.get("chosen_slot_iso", "")
    if chosen:
        try:
            appt = book_appointment(
                title=f"Call appointment with {caller_number or 'Caller'}",
                with_person=caller_number or "Caller",
                start_iso=chosen,
                notes=f"Booked during AI call ({call_sid})",
                source="ai_call",
                db_path=db_path,
            )
            appointment_id = appt.get("id")
        except ValueError:
            turn["say"] = (
                "That time is unavailable or during sleeping hours. "
                "Would you like another time?"
            )
            turn["done"] = False

    say_text = turn["say"]
    transcript += f"Assistant: {say_text}\n"
    status = "completed" if turn.get("done") else "in_progress"
    call_meta = client.summarize_call(
        transcript=transcript,
        caller_number=caller_number,
        appointment_booked=appointment_id is not None,
    )

    conn = get_connection(db_path)
    try:
        conn.execute(
            """
            UPDATE call_logs
            SET transcript = ?,
                summary = ?,
                caller_name = CASE WHEN ? != '' THEN ? ELSE caller_name END,
                caller_email = CASE WHEN ? != '' THEN ? ELSE caller_email END,
                callback_requested = ?,
                appointment_id = COALESCE(?, appointment_id),
                status = ?
            WHERE call_sid = ?
            """,
            (
                transcript,
                call_meta["summary"],
                call_meta["caller_name"],
                call_meta["caller_name"],
                call_meta["caller_email"],
                call_meta["caller_email"],
                1 if call_meta["callback_requested"] else 0,
                appointment_id,
                status,
                call_sid,
            ),
        )
        conn.commit()
    finally:
        conn.close()

    twiml = (
        _twiml_hangup(
            say_text, language=lang, audio_base_url=audio_base_url, kokoro_voice=kokoro_voice
        )
        if turn.get("done")
        else _twiml_gather(
            say_text, gather_url, language=lang, audio_base_url=audio_base_url, kokoro_voice=kokoro_voice
        )
    )
    return twiml, turn
