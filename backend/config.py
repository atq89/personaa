"""Application configuration loaded from environment and local SQLite settings."""
from __future__ import annotations

import os
from dataclasses import dataclass
from pathlib import Path

BASE_DIR = Path(__file__).resolve().parent
DATA_DIR = Path(os.environ.get("PA_DATA_DIR", str(BASE_DIR / "data")))
DB_PATH = DATA_DIR / "assistant.db"


@dataclass(frozen=True)
class AppConfig:
    gemini_api_key: str = os.environ.get("GEMINI_API_KEY", "")
    gemini_model: str = os.environ.get("GEMINI_MODEL", "gemini-2.5-flash")
    twilio_account_sid: str = os.environ.get("TWILIO_ACCOUNT_SID", "")
    twilio_auth_token: str = os.environ.get("TWILIO_AUTH_TOKEN", "")
    twilio_phone_number: str = os.environ.get("TWILIO_PHONE_NUMBER", "")
    default_sleep_start: str = os.environ.get("SLEEP_START", "23:00")
    default_sleep_end: str = os.environ.get("SLEEP_END", "07:00")
    default_city: str = os.environ.get("DEFAULT_CITY", "Riyadh")
    default_country: str = os.environ.get("DEFAULT_COUNTRY", "Saudi Arabia")
    default_lat: float = float(os.environ.get("DEFAULT_LAT", "24.7136"))
    default_lon: float = float(os.environ.get("DEFAULT_LON", "46.6753"))
    api_token: str = os.environ.get("PA_API_TOKEN", "")


def get_config() -> AppConfig:
    return AppConfig()
