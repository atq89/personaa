"""SQLite persistence layer with parameterized queries and safe schema init."""
from __future__ import annotations

import sqlite3
from pathlib import Path
from typing import Any

from .config import DB_PATH


def get_connection(db_path: Path | None = None) -> sqlite3.Connection:
    target = db_path or DB_PATH
    target.parent.mkdir(parents=True, exist_ok=True)
    conn = sqlite3.connect(str(target), check_same_thread=False)
    conn.row_factory = sqlite3.Row
    return conn


def init_db(db_path: Path | None = None) -> None:
    conn = get_connection(db_path)
    try:
        cur = conn.cursor()
        cur.executescript(
            """
            CREATE TABLE IF NOT EXISTS profile (
                id INTEGER PRIMARY KEY CHECK (id = 1),
                name TEXT NOT NULL DEFAULT 'User',
                email TEXT NOT NULL DEFAULT '',
                phone TEXT NOT NULL DEFAULT '',
                sleep_start TEXT NOT NULL DEFAULT '23:00',
                sleep_end TEXT NOT NULL DEFAULT '07:00',
                auto_answer_calls INTEGER NOT NULL DEFAULT 1,
                city TEXT NOT NULL DEFAULT 'Riyadh',
                country TEXT NOT NULL DEFAULT 'Saudi Arabia',
                lat REAL NOT NULL DEFAULT 24.7136,
                lon REAL NOT NULL DEFAULT 46.6753,
                language TEXT NOT NULL DEFAULT 'en'
            );

            INSERT OR IGNORE INTO profile (id) VALUES (1);

            CREATE TABLE IF NOT EXISTS messages (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                channel TEXT NOT NULL,
                sender_name TEXT NOT NULL,
                sender_address TEXT NOT NULL,
                subject TEXT NOT NULL DEFAULT '',
                body TEXT NOT NULL,
                received_at TEXT NOT NULL,
                analysis TEXT NOT NULL DEFAULT '',
                suggested_reply TEXT NOT NULL DEFAULT '',
                action_required INTEGER NOT NULL DEFAULT 0,
                status TEXT NOT NULL DEFAULT 'unread'
            );

            CREATE TABLE IF NOT EXISTS appointments (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                title TEXT NOT NULL,
                with_person TEXT NOT NULL DEFAULT '',
                start_iso TEXT NOT NULL,
                end_iso TEXT NOT NULL,
                notes TEXT NOT NULL DEFAULT '',
                source TEXT NOT NULL DEFAULT 'manual'
            );

            CREATE TABLE IF NOT EXISTS call_logs (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                call_sid TEXT NOT NULL UNIQUE,
                caller_number TEXT NOT NULL,
                caller_name TEXT NOT NULL DEFAULT '',
                started_at TEXT NOT NULL,
                transcript TEXT NOT NULL DEFAULT '',
                summary TEXT NOT NULL DEFAULT '',
                appointment_id INTEGER,
                status TEXT NOT NULL DEFAULT 'in_progress'
            );

            CREATE TABLE IF NOT EXISTS reminders (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                kind TEXT NOT NULL DEFAULT 'exercise',
                title TEXT NOT NULL,
                time_hhmm TEXT NOT NULL,
                enabled INTEGER NOT NULL DEFAULT 1
            );

            CREATE TABLE IF NOT EXISTS life_goals (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                title TEXT NOT NULL,
                category TEXT NOT NULL DEFAULT 'personal',
                target_date TEXT NOT NULL DEFAULT '',
                progress_pct INTEGER NOT NULL DEFAULT 0,
                reminder_hhmm TEXT NOT NULL DEFAULT '09:00',
                last_tip TEXT NOT NULL DEFAULT '',
                status TEXT NOT NULL DEFAULT 'active',
                created_at TEXT NOT NULL
            );
            """
        )
        existing_cols = {
            r["name"] for r in cur.execute("PRAGMA table_info(profile)").fetchall()
        }
        migrations = {
            "gemini_api_key": "TEXT NOT NULL DEFAULT ''",
            "twilio_account_sid": "TEXT NOT NULL DEFAULT ''",
            "twilio_auth_token": "TEXT NOT NULL DEFAULT ''",
            "twilio_phone_number": "TEXT NOT NULL DEFAULT ''",
            "setup_completed": "INTEGER NOT NULL DEFAULT 0",
            "kokoro_voice": "TEXT NOT NULL DEFAULT 'af_heart'",
            "auto_reply_emails": "INTEGER NOT NULL DEFAULT 0",
            "auto_reply_messages": "INTEGER NOT NULL DEFAULT 0",
            "openai_api_key": "TEXT NOT NULL DEFAULT ''",
            "openai_voice": "TEXT NOT NULL DEFAULT 'coral'",
        }
        for col, col_def in migrations.items():
            if col not in existing_cols:
                cur.execute(f"ALTER TABLE profile ADD COLUMN {col} {col_def}")

        msg_cols = {r["name"] for r in cur.execute("PRAGMA table_info(messages)").fetchall()}
        msg_migrations = {
            "external_id": "TEXT NOT NULL DEFAULT ''",
            "intent_type": "TEXT NOT NULL DEFAULT 'general'",
            "needs_summary": "TEXT NOT NULL DEFAULT ''",
            "transcript": "TEXT NOT NULL DEFAULT ''",
        }
        for col, col_def in msg_migrations.items():
            if col not in msg_cols:
                cur.execute(f"ALTER TABLE messages ADD COLUMN {col} {col_def}")

        appt_cols = {
            r["name"] for r in cur.execute("PRAGMA table_info(appointments)").fetchall()
        }
        if "external_id" not in appt_cols:
            cur.execute("ALTER TABLE appointments ADD COLUMN external_id TEXT NOT NULL DEFAULT ''")

        call_cols = {
            r["name"] for r in cur.execute("PRAGMA table_info(call_logs)").fetchall()
        }
        call_migrations = {
            "caller_email": "TEXT NOT NULL DEFAULT ''",
            "platform": "TEXT NOT NULL DEFAULT 'phone'",
            "callback_requested": "INTEGER NOT NULL DEFAULT 0",
        }
        for col, col_def in call_migrations.items():
            if col not in call_cols:
                cur.execute(f"ALTER TABLE call_logs ADD COLUMN {col} {col_def}")

        conn.commit()
    finally:
        conn.close()


def fetch_profile(db_path: Path | None = None) -> dict[str, Any]:
    conn = get_connection(db_path)
    try:
        row = conn.execute("SELECT * FROM profile WHERE id = 1").fetchone()
        return dict(row) if row else {}
    finally:
        conn.close()


def update_profile(fields: dict[str, Any], db_path: Path | None = None) -> dict[str, Any]:
    allowed = {
        "name",
        "email",
        "phone",
        "sleep_start",
        "sleep_end",
        "auto_answer_calls",
        "city",
        "country",
        "lat",
        "lon",
        "language",
        "gemini_api_key",
        "twilio_account_sid",
        "twilio_auth_token",
        "twilio_phone_number",
        "setup_completed",
        "kokoro_voice",
        "auto_reply_emails",
        "auto_reply_messages",
        "openai_api_key",
        "openai_voice",
    }
    updates = {k: v for k, v in fields.items() if k in allowed}
    if not updates:
        return fetch_profile(db_path)
    clauses = ", ".join(f"{k} = ?" for k in updates)
    values = list(updates.values())
    conn = get_connection(db_path)
    try:
        conn.execute(f"UPDATE profile SET {clauses} WHERE id = 1", values)
        conn.commit()
    finally:
        conn.close()
    return fetch_profile(db_path)
