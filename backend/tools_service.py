"""Calendar, sleeping-hours, weather, prayer times, matches, and reminders."""
from __future__ import annotations

from datetime import datetime, time, timedelta
from pathlib import Path
from typing import Any

import requests

from .db import fetch_profile, get_connection


def _parse_hhmm(hhmm: str) -> time:
    parts = hhmm.strip().split(":")
    if len(parts) != 2:
        raise ValueError(f"Invalid HH:MM time: {hhmm}")
    return time(int(parts[0]), int(parts[1]))


def is_in_sleep_hours(dt: datetime, sleep_start: str, sleep_end: str) -> bool:
    """Return True if dt falls inside [sleep_start, sleep_end), supporting overnight spans."""
    start_t = _parse_hhmm(sleep_start)
    end_t = _parse_hhmm(sleep_end)
    cur_t = dt.time()
    if start_t <= end_t:
        return start_t <= cur_t < end_t
    return cur_t >= start_t or cur_t < end_t


def find_free_slots(
    target_date: datetime | None = None,
    slot_minutes: int = 30,
    db_path: Path | None = None,
) -> list[str]:
    """Return free ISO start times on target_date outside sleeping hours and existing events."""
    now = target_date or datetime.now()
    day = now.date()
    profile = fetch_profile(db_path)
    sleep_start = profile.get("sleep_start", "23:00")
    sleep_end = profile.get("sleep_end", "07:00")

    conn = get_connection(db_path)
    try:
        rows = conn.execute(
            "SELECT start_iso, end_iso FROM appointments WHERE start_iso LIKE ?",
            (f"{day.isoformat()}%",),
        ).fetchall()
    finally:
        conn.close()

    busy: list[tuple[datetime, datetime]] = []
    for r in rows:
        try:
            busy.append(
                (datetime.fromisoformat(r["start_iso"]), datetime.fromisoformat(r["end_iso"]))
            )
        except ValueError:
            continue

    slots: list[str] = []
    cursor = datetime.combine(day, time(0, 0))
    end_of_day = cursor + timedelta(days=1)
    step = timedelta(minutes=slot_minutes)
    while cursor < end_of_day:
        slot_end = cursor + step
        if cursor > now and not is_in_sleep_hours(cursor, sleep_start, sleep_end):
            overlaps = any(cursor < b_end and slot_end > b_start for b_start, b_end in busy)
            if not overlaps:
                slots.append(cursor.isoformat(timespec="minutes"))
        cursor += step
    return slots


def book_appointment(
    title: str,
    with_person: str,
    start_iso: str,
    duration_minutes: int = 30,
    notes: str = "",
    source: str = "manual",
    db_path: Path | None = None,
) -> dict[str, Any]:
    """Validate sleeping hours & conflicts, then insert appointment."""
    start_dt = datetime.fromisoformat(start_iso)
    end_dt = start_dt + timedelta(minutes=duration_minutes)
    profile = fetch_profile(db_path)
    if is_in_sleep_hours(
        start_dt,
        profile.get("sleep_start", "23:00"),
        profile.get("sleep_end", "07:00"),
    ):
        raise ValueError("Requested time is during configured sleeping hours.")

    conn = get_connection(db_path)
    try:
        rows = conn.execute(
            "SELECT start_iso, end_iso FROM appointments WHERE start_iso LIKE ?",
            (f"{start_dt.date().isoformat()}%",),
        ).fetchall()
        for r in rows:
            b_start = datetime.fromisoformat(r["start_iso"])
            b_end = datetime.fromisoformat(r["end_iso"])
            if start_dt < b_end and end_dt > b_start:
                raise ValueError("Requested time conflicts with an existing appointment.")

        cur = conn.execute(
            """
            INSERT INTO appointments (title, with_person, start_iso, end_iso, notes, source)
            VALUES (?, ?, ?, ?, ?, ?)
            """,
            (
                title,
                with_person,
                start_dt.isoformat(timespec="minutes"),
                end_dt.isoformat(timespec="minutes"),
                notes,
                source,
            ),
        )
        conn.commit()
        appt_id = cur.lastrowid
        row = conn.execute("SELECT * FROM appointments WHERE id = ?", (appt_id,)).fetchone()
        return dict(row) if row else {}
    finally:
        conn.close()


def get_weather(lat: float, lon: float, city: str) -> dict[str, Any]:
    """Fetch current weather from Open-Meteo (free, no key)."""
    url = (
        "https://api.open-meteo.com/v1/forecast"
        f"?latitude={lat}&longitude={lon}&current=temperature_2m,weather_code"
    )
    try:
        resp = requests.get(url, timeout=8)
        resp.raise_for_status()
        current = resp.json().get("current", {})
        code = int(current.get("weather_code", 0))
        return {
            "city": city,
            "temperature_c": current.get("temperature_2m"),
            "condition": _wmo_label(code),
            "source": "open-meteo",
        }
    except (requests.RequestException, ValueError, TypeError):
        return {
            "city": city,
            "temperature_c": None,
            "condition": "Unavailable (offline)",
            "source": "offline",
        }


def get_prayer_times(city: str, country: str) -> dict[str, Any]:
    """Fetch daily prayer times from Aladhan API (free, no key)."""
    url = f"https://api.aladhan.com/v1/timingsByCity?city={city}&country={country}&method=4"
    try:
        resp = requests.get(url, timeout=8)
        resp.raise_for_status()
        raw = resp.json().get("data", {}).get("timings", {})
        keys = ("Fajr", "Dhuhr", "Asr", "Maghrib", "Isha")
        timings = {k: raw[k] for k in keys if k in raw}
        return {"city": city, "timings": timings, "source": "aladhan"}
    except (requests.RequestException, ValueError, TypeError):
        return {"city": city, "timings": {}, "source": "offline"}


def get_matches_tonight() -> list[str]:
    """Return tonight's featured matches (placeholder feed; extensible via sports API)."""
    return [
        "Check local sports broadcaster for tonight's kickoff times.",
    ]


def _wmo_label(code: int) -> str:
    if code == 0:
        return "Clear sky"
    if code in (1, 2, 3):
        return "Partly cloudy"
    if code in (45, 48):
        return "Foggy"
    if 51 <= code <= 67:
        return "Rain"
    if 71 <= code <= 77:
        return "Snow"
    if 80 <= code <= 99:
        return "Showers / Thunderstorm"
    return "Variable"
