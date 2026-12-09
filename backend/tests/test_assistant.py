"""Targeted backend tests using an isolated temporary SQLite database."""
from __future__ import annotations

import os
import tempfile
import unittest
from datetime import datetime, timedelta
from pathlib import Path
from unittest.mock import patch

from fastapi import HTTPException

from backend import db
from backend.gemini_client import GeminiClient, detect_language
from backend.pii_guard import mask_pii, unmask_pii
from backend.server import (
    AgentQuery,
    AppointmentCreate,
    DeviceCalendarEvent,
    GmailSyncRequest,
    IncomingMessage,
    IncomingVoiceMessage,
    LifeGoalCreate,
    LifeGoalUpdate,
    ProfileUpdate,
    SendReplyRequest,
    ask_agent,
    coach_goal,
    create_appointment,
    create_goal,
    get_profile,
    ingest_message,
    ingest_voice_message,
    list_appointments,
    list_calls,
    list_kokoro_voices,
    list_messages,
    list_reminders,
    put_profile,
    send_reply,
    sync_calendar,
    sync_gmail,
    update_goal,
)
from backend.telephony import handle_call_turn, handle_incoming_call
from backend.tools_service import is_in_sleep_hours


class PersonalAssistantTests(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self.db_path = Path(self._tmp.name) / "test_assistant.db"
        os.environ["GEMINI_API_KEY"] = ""
        db.DB_PATH = self.db_path
        db.init_db(self.db_path)

    def tearDown(self) -> None:
        self._tmp.cleanup()

    def test_sleep_hours_overnight(self) -> None:
        self.assertTrue(is_in_sleep_hours(datetime(2026, 12, 9, 23, 30), "23:00", "07:00"))
        self.assertTrue(is_in_sleep_hours(datetime(2026, 12, 10, 6, 45), "23:00", "07:00"))
        self.assertFalse(is_in_sleep_hours(datetime(2026, 12, 10, 10, 0), "23:00", "07:00"))

    def test_ingest_analyze_and_send_reply(self) -> None:
        data = ingest_message(
            IncomingMessage(
                channel="email",
                sender_name="Sara",
                sender_address="sara@example.com",
                subject="Project sync?",
                body="Can we meet tomorrow at 10:00?",
            )
        )
        self.assertEqual(data["action_required"], 1)
        self.assertTrue(len(data["suggested_reply"]) > 0)

        sent = send_reply(data["id"], SendReplyRequest(reply_text="Yes, 10:00 works for me."))
        self.assertTrue(sent["sent"])
        self.assertEqual(sent["message"]["status"], "replied")

    def test_appointment_blocks_sleep_hours_and_conflicts(self) -> None:
        with self.assertRaises(HTTPException) as ctx1:
            create_appointment(
                AppointmentCreate(
                    title="Late call",
                    with_person="Ali",
                    start_iso="2026-12-10T01:00",
                )
            )
        self.assertEqual(ctx1.exception.status_code, 400)

        appt = create_appointment(
            AppointmentCreate(
                title="Dentist",
                with_person="Clinic",
                start_iso="2026-12-10T14:00",
                duration_minutes=30,
            )
        )
        self.assertEqual(appt["title"], "Dentist")

        with self.assertRaises(HTTPException) as ctx2:
            create_appointment(
                AppointmentCreate(
                    title="Overlap",
                    with_person="Bob",
                    start_iso="2026-12-10T14:15",
                    duration_minutes=30,
                )
            )
        self.assertEqual(ctx2.exception.status_code, 400)

    def test_twilio_call_transcript_and_booking(self) -> None:
        voice_twiml = handle_incoming_call("CA123", "+966500000001", "http://example/gather")
        self.assertIn("<Gather", voice_twiml)

        gather_twiml, _ = handle_call_turn(
            "CA123", "Yes I want to book an appointment", "http://example/gather"
        )
        self.assertIn("<Gather", gather_twiml)

        calls = list_calls()
        self.assertEqual(len(calls), 1)
        self.assertIn("Yes I want to book an appointment", calls[0]["transcript"])

    def test_agent_ask_offline(self) -> None:
        tomorrow = (datetime.now() + timedelta(days=1)).strftime("%Y-%m-%dT11:00")
        create_appointment(
            AppointmentCreate(title="Review", with_person="Team", start_iso=tomorrow)
        )
        with (
            patch(
                "backend.server.get_weather",
                return_value={"city": "Riyadh", "temperature_c": 25, "condition": "Clear sky"},
            ),
            patch(
                "backend.server.get_prayer_times",
                return_value={"city": "Riyadh", "timings": {"Fajr": "05:00", "Dhuhr": "12:00"}},
            ),
        ):
            res = ask_agent(
                AgentQuery(query="Summarize my emails and tell me what appointments I have today")
            )
        self.assertTrue(len(res["reply"]) > 0)

    def test_life_goals_coaching_and_progress(self) -> None:
        goal = create_goal(
            LifeGoalCreate(
                title="Read 12 books",
                category="career",
                target_date="2026-12-31",
                reminder_hhmm="20:00",
            )
        )
        self.assertTrue(len(goal["last_tip"]) > 0)
        self.assertEqual(goal["status"], "active")

        updated = update_goal(goal["id"], LifeGoalUpdate(progress_pct=50))
        self.assertEqual(updated["progress_pct"], 50)

        coached = coach_goal(goal["id"])
        self.assertIn("50%", coached["last_tip"])

        completed = update_goal(goal["id"], LifeGoalUpdate(progress_pct=100))
        self.assertEqual(completed["status"], "completed")

    def test_guided_setup_credentials_saved_and_masked(self) -> None:
        saved = put_profile(
            ProfileUpdate(
                name="Tariq",
                gemini_api_key="test-gemini-secret",
                twilio_account_sid="AC123",
                twilio_auth_token="tok123",
                twilio_phone_number="+15550001111",
                setup_completed=1,
            )
        )
        self.assertTrue(saved["gemini_api_key_set"])
        self.assertTrue(saved["twilio_configured"])
        self.assertNotIn("gemini_api_key", saved)
        self.assertNotIn("twilio_auth_token", saved)
        self.assertEqual(saved["setup_completed"], 1)

        fetched = get_profile()
        self.assertTrue(fetched["gemini_api_key_set"])
        self.assertEqual(GeminiClient().api_key, "test-gemini-secret")

    def test_auto_sync_calendar_and_gmail_deduplication(self) -> None:
        ev = DeviceCalendarEvent(
            external_id="cal-evt-1",
            title="Team Standup",
            start_iso="2026-12-10T09:30",
            end_iso="2026-12-10T10:00",
        )
        self.assertEqual(sync_calendar([ev])["synced"], 1)
        self.assertEqual(sync_calendar([ev])["synced"], 0)
        self.assertEqual(len(list_appointments()), 1)

        class _FakeResp:
            def __init__(self, payload: dict, status_code: int = 200) -> None:
                self._payload = payload
                self.status_code = status_code

            def raise_for_status(self) -> None:
                return None

            def json(self) -> dict:
                return self._payload

        def _fake_get(url: str, **kwargs: object) -> _FakeResp:
            if url.endswith("/messages"):
                return _FakeResp({"messages": [{"id": "gmail-1"}]})
            return _FakeResp(
                {
                    "snippet": "Please confirm the invoice?",
                    "payload": {
                        "headers": [
                            {"name": "From", "value": "billing@example.com"},
                            {"name": "Subject", "value": "Invoice #42"},
                        ]
                    },
                }
            )

        with patch("backend.server.requests.get", side_effect=_fake_get):
            self.assertEqual(sync_gmail(GmailSyncRequest(access_token="tok-1234567890"))["synced"], 1)
            self.assertEqual(sync_gmail(GmailSyncRequest(access_token="tok-1234567890"))["synced"], 0)
        self.assertEqual(len(list_messages()), 1)

    def test_agent_sets_exercise_reminder(self) -> None:
        with (
            patch(
                "backend.server.get_weather",
                return_value={"city": "Riyadh", "temperature_c": 25, "condition": "Clear sky"},
            ),
            patch(
                "backend.server.get_prayer_times",
                return_value={"city": "Riyadh", "timings": {}},
            ),
        ):
            res = ask_agent(AgentQuery(query="Set an exercise reminder at 17:30"))
        self.assertIn("17:30", res["action_taken"])
        self.assertEqual(len(list_reminders()), 1)

    def test_neural_voice_arabic_and_english(self) -> None:
        twiml_en = handle_incoming_call("CA_EN", "+1555", "http://example/gather")
        self.assertIn("Google.en-US-Neural2-F", twiml_en)
        self.assertIn('language="en-US"', twiml_en)

        put_profile(ProfileUpdate(language="ar"))
        twiml_ar = handle_incoming_call("CA_AR", "+9665", "http://example/gather")
        self.assertIn("Google.ar-XA-Wavenet-A", twiml_ar)
        self.assertIn('language="ar-SA"', twiml_ar)

    def test_kokoro_play_when_available(self) -> None:
        fake_wav = Path(self._tmp.name) / "sample.wav"
        fake_wav.write_bytes(b"RIFF")
        with patch("backend.telephony.synthesize_kokoro_wav", return_value=fake_wav):
            twiml = handle_incoming_call(
                "CA_KOKORO",
                "+1555",
                "http://example/gather",
                audio_base_url="http://example/",
            )
        self.assertIn("<Play>http://example/audio/sample.wav</Play>", twiml)

    def test_kokoro_voice_list_and_profile_selection(self) -> None:
        voices = list_kokoro_voices()
        self.assertTrue(len(voices) >= 20)
        ids = {v["id"] for v in voices}
        self.assertIn("af_heart", ids)
        self.assertIn("bm_george", ids)

        saved = put_profile(ProfileUpdate(kokoro_voice="bm_george"))
        self.assertEqual(saved["kokoro_voice"], "bm_george")

    def test_call_summary_arabic_detection_and_agent_report(self) -> None:
        put_profile(ProfileUpdate(name="Ahmed"))
        twiml = handle_incoming_call("CA_SUM", "+9665551234", "http://example/gather", platform="teams")
        self.assertIn("Ahmed", twiml)

        turn_twiml, _ = handle_call_turn(
            "CA_SUM",
            "My name is Omar, email omar@example.com, please call me back about the contract.",
            "http://example/gather",
        )
        self.assertIn("<Gather", turn_twiml)

        ar_twiml, _ = handle_call_turn(
            "CA_SUM",
            "مرحباً أريد حجز موعد",
            "http://example/gather",
        )
        self.assertIn("Google.ar-XA-Wavenet-A", ar_twiml)

        with (
            patch(
                "backend.server.get_weather",
                return_value={"city": "Riyadh", "temperature_c": 25, "condition": "Clear sky"},
            ),
            patch(
                "backend.server.get_prayer_times",
                return_value={"city": "Riyadh", "timings": {}},
            ),
        ):
            res = ask_agent(AgentQuery(query="Summarize all my calls"))
        self.assertIn("Omar", res["reply"])
        self.assertIn("omar@example.com", res["reply"])
        self.assertIn("Asked for callback", res["reply"])

    def test_language_detection_keywords_and_openai_masking(self) -> None:
        self.assertEqual(detect_language("Marhaba, I want mawid"), "ar")
        self.assertEqual(detect_language("أريد حجز موعد"), "ar")
        self.assertEqual(detect_language("Hello, can we book a meeting?"), "en")

        handle_incoming_call("CA_KW", "+966500", "http://example/gather")
        twiml_cb, turn_cb = handle_call_turn(
            "CA_KW", "من فضلك عاود الاتصال بي", "http://example/gather"
        )
        self.assertIn("Google.ar-XA-Wavenet-A", twiml_cb)
        self.assertFalse(turn_cb["done"])

        twiml_end, turn_end = handle_call_turn(
            "CA_KW", "شكراً مع السلامة", "http://example/gather"
        )
        self.assertTrue(turn_end["done"])
        self.assertIn("<Hangup/>", twiml_end)

        saved = put_profile(ProfileUpdate(openai_api_key="sk-test-1234", openai_voice="coral"))
        self.assertTrue(saved["openai_api_key_set"])
        self.assertNotIn("openai_api_key", saved)

    def test_whatsapp_problem_intent_dedup_and_voice_note(self) -> None:
        import base64

        wa = ingest_message(
            IncomingMessage(
                channel="whatsapp",
                sender_name="Khalid",
                sender_address="+9665001122",
                body="عندنا مشكلة عطل في السيرفر ونحتاج حل مستعجل",
                external_id="wa-msg-1",
            )
        )
        self.assertEqual(wa["intent_type"], "problem_reported")
        self.assertEqual(wa["action_required"], 1)

        dup = ingest_message(
            IncomingMessage(
                channel="whatsapp",
                sender_name="Khalid",
                sender_address="+9665001122",
                body="duplicate",
                external_id="wa-msg-1",
            )
        )
        self.assertEqual(dup["id"], wa["id"])

        b64 = base64.b64encode(b"OggSfakeaudio").decode("ascii")
        with patch(
            "backend.gemini_client.GeminiClient.transcribe_audio",
            return_value="Hi, please schedule a Teams meeting tomorrow at 11:00.",
        ):
            voice_msg = ingest_voice_message(
                IncomingVoiceMessage(
                    channel="teams",
                    sender_name="Lina",
                    sender_address="lina@company.com",
                    audio_base64=b64,
                    mime_type="audio/ogg",
                )
            )
        self.assertEqual(voice_msg["intent_type"], "meeting_request")
        self.assertIn("Teams meeting", voice_msg["transcript"])

    def test_pii_masking_and_unmasking_roundtrip(self) -> None:
        raw = "Email Sara at sara@example.com or +966501234567, ref 9876543210 on 2026-12-09."
        masked, tmap = mask_pii(raw, known_names=["Sara"])
        self.assertNotIn("sara@example.com", masked)
        self.assertNotIn("+966501234567", masked)
        self.assertNotIn("9876543210", masked)
        self.assertNotIn("Sara", masked)
        self.assertIn("2026-12-09", masked)
        self.assertEqual(unmask_pii(masked, tmap), raw)


if __name__ == "__main__":
    unittest.main()
