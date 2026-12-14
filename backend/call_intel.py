"""Call intelligence: turns a call transcript into a summary (Arabic + English), key points and action suggestions.

The local LLM (Ollama) does the understanding. When it is not available a rule-based fallback still finds the
obvious dates, times and promises, so a suggestion list is never empty just because the model is busy.
Everything runs on the PC: transcripts never leave it.
"""

from __future__ import annotations

import json
import re
from datetime import datetime, timedelta
from typing import Any, Callable

import lexicon

_AR_DIGITS = str.maketrans("٠١٢٣٤٥٦٧٨٩۰۱۲۳۴۵۶۷۸۹", "01234567890123456789")
_WD_EN = ["monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday"]
_WD_AR = ["الاثنين", "الثلاثاء", "الأربعاء", "الخميس", "الجمعة", "السبت", "الأحد"]
_WD_AR_ALT = {"الاربعاء": 2, "الإثنين": 0, "الجمعه": 4, "الاحد": 6, "الأثنين": 0}

_ACTION_CUES = re.compile(
    r"\b(meet|meeting|appointment|schedule|book|call (?:me|you|back)|send|email|remind|deadline|follow up|confirm|bring|"
    r"pick up|review|sign|pay|transfer|submit|by (?:tomorrow|monday|tuesday|wednesday|thursday|friday|saturday|sunday))\b|"
    r"(موعد|اجتماع|نتقابل|نتلاقى|نلتقي|اتصل|كلمني|كلمك|ذكرني|ارسل|أرسل|ابعث|ابعثلي|لازم|ضروري|أكد|اكد|وقع|حول|سدد|راجع|جيب)",
    re.IGNORECASE,
)
_MEET_CUES = re.compile(r"\b(meet|meeting|appointment|call you|call me|visit|lunch|dinner|coffee)\b|(موعد|اجتماع|نتقابل|نتلاقى|نلتقي|زيارة|غداء|عشاء|قهوة)", re.IGNORECASE)


def _norm(s: str) -> str:
    return s.translate(_AR_DIGITS)


def parse_when(text: str, now: datetime) -> tuple[str, str]:
    """Best-effort (date 'YYYY-MM-DD', time 'HH:MM') from English/Arabic phrases; '' when absent."""
    t = _norm(text).lower()
    day: datetime | None = None
    if re.search(r"day after tomorrow|بعد بكرة|بعد بكره|بعد غد", t):
        day = now + timedelta(days=2)
    elif re.search(r"\btomorrow\b|بكرة|بكره|غدا|غداً|باكر", t):
        day = now + timedelta(days=1)
    elif re.search(r"\b(today|tonight)\b|اليوم|الليلة|الليله", t):
        day = now
    elif re.search(r"next week|الأسبوع (?:القادم|الجاي|الجاى|الجاى|اللي جاي)|الاسبوع (?:القادم|الجاي|الجاى|اللي جاي|الجاي)", t):
        day = now + timedelta(days=7)
    elif lexicon.relative_days(t, now):
        day = now + timedelta(days=int(lexicon.relative_days(t, now) or 0))
    else:
        for i, name in enumerate(_WD_EN):
            if re.search(rf"\b{name}\b", t):
                day = now + timedelta(days=(i - now.weekday()) % 7 or 7)
                break
        if day is None:
            for i, name in enumerate(_WD_AR):
                if name in t:
                    day = now + timedelta(days=(i - now.weekday()) % 7 or 7)
                    break
        if day is None:
            for name, i in _WD_AR_ALT.items():
                if name in t:
                    day = now + timedelta(days=(i - now.weekday()) % 7 or 7)
                    break
        if day is None:
            m = re.search(r"\b(\d{1,2})[/.-](\d{1,2})(?:[/.-](\d{2,4}))?\b", t)
            if m:
                d, mo = int(m.group(1)), int(m.group(2))
                y = int(m.group(3)) if m.group(3) else now.year
                y = y + 2000 if y < 100 else y
                try:
                    day = datetime(y, mo, d)
                    if not m.group(3) and day.date() < now.date():
                        day = day.replace(year=y + 1)
                except ValueError:
                    day = None
    tm = ""
    mk = r"(?P<mk>a\.?m\.?|p\.?m\.?|صباحا|صباحاً|مساء|مساءً|ظهرا|ظهراً|عصرا|عصراً|ص|م)"
    m = (
        re.search(r"(?:\bat\b|الساعة|الساعه|عند|على)\s*(?P<h>\d{1,2})(?:[:.](?P<mi>\d{2}))?\s*" + mk + "?", t)
        or re.search(r"(?<!\d)(?P<h>\d{1,2})[:.](?P<mi>\d{2})\s*" + mk + "?", t)
        or re.search(r"(?<!\d)(?P<h>\d{1,2})\s*" + mk, t)
    )
    if m:
        h, mi = int(m.group("h")), int(m.group("mi") or 0)
        mark = (m.group("mk") or "").replace(".", "")
        if mark in ("pm", "مساء", "مساءً", "م", "عصرا", "عصراً") and h < 12:
            h += 12
        elif mark in ("ظهرا", "ظهراً") and h < 7:
            h += 12
        elif mark in ("am", "صباحا", "صباحاً", "ص") and h == 12:
            h = 0
        elif not mark and 1 <= h <= 6:  # "at 5" in a business call almost always means the afternoon
            h += 12
        if 0 <= h <= 23 and 0 <= mi <= 59:
            tm = f"{h:02d}:{mi:02d}"
    return (day.strftime("%Y-%m-%d") if day else ""), tm


def _sentences(text: str) -> list[str]:
    parts = re.split(r"(?<=[.!?؟])\s+|\n+", text)
    return [p.strip() for p in parts if len(p.strip()) >= 8]


def _fallback(text: str, now: datetime) -> dict[str, Any]:
    sents = _sentences(text)
    head = " ".join(sents[:2])[:260]
    tail = sents[-1][:160] if len(sents) > 3 else ""
    summary = (head + (" … " + tail if tail else "")).strip()
    actions: list[dict[str, Any]] = []
    seen: set[str] = set()
    for s in sents:
        if not _ACTION_CUES.search(s) and not lexicon.request_kinds(s):
            continue
        key = re.sub(r"\W+", "", s.lower())[:40]
        if key in seen:
            continue
        seen.add(key)
        date, tm = parse_when(s, now)
        meet = bool(_MEET_CUES.search(s))
        kind = "appointment" if (meet and date and tm) else "task" if date else "reminder"
        actions.append({"type": kind, "title": s[:90], "date": date, "time": tm, "person": "", "note": ""})
        if len(actions) >= 6:
            break
    return {"summary_en": summary, "summary_ar": summary, "key_points": sents[:3], "actions": actions, "ai": False}


def _chunks(text: str, size: int = 6000) -> list[str]:
    out, cur = [], ""
    for line in text.split("\n"):
        if len(cur) + len(line) + 1 > size and cur:
            out.append(cur)
            cur = ""
        cur += line + "\n"
    if cur.strip():
        out.append(cur)
    return out


def _prompt(text: str, now: datetime, owner: str, caller: str, source: str) -> str:
    return (
        f"You analyse {'a WhatsApp voice message sent to' if source == 'voice_note' else 'a phone conversation for'} "
        f"{owner or 'the user'} (the owner of this assistant). "
        f"Other party: {caller or 'unknown'}. Recording source: {source}. Today is {now.strftime('%A %Y-%m-%d %H:%M')}.\n"
        "The text is an automatic transcript: it may contain Arabic (any dialect), English or both, and recognition mistakes. "
        "Use only what was actually said; never invent names, dates, amounts or promises.\n"
        "Return ONLY JSON:\n"
        '{"summary_en": "2-4 sentences in English", "summary_ar": "same summary in clear Arabic", '
        '"key_points": ["up to 6 short points, in the language of the call"], '
        '"actions": [{"type": "appointment|task|reminder|goal", "title": "short, in the language of the call", '
        '"date": "YYYY-MM-DD or empty", "time": "HH:MM 24h or empty", "person": "who it concerns or empty", "note": "one line or empty"}]}\n'
        "type rules: appointment = a meeting or call fixed for a specific date AND time; task = something someone must do "
        "(date optional); reminder = something to remember today or at a given time; goal = a long-term aim or habit (rare). "
        "Resolve words like tomorrow/Thursday/بكرة/الخميس using today's date. If nothing needs action, return an empty list.\n\n"
        f"TRANSCRIPT:\n{text}"
    )


def analyze(text: str, now: datetime, owner: str, caller: str, source: str, llm: Callable[[str], str | None]) -> dict[str, Any]:
    """Returns {summary_en, summary_ar, key_points, actions(normalised), ai}."""
    text = text.strip()
    if len(text) < 30:
        return {"summary_en": text, "summary_ar": text, "key_points": [], "actions": [], "ai": False}
    body = text
    if len(text) > 9000:  # long call: condense each part first, then analyse the notes
        notes = []
        for part in _chunks(text):
            n = llm(
                "Condense this part of a phone-call transcript into short bullet notes. Keep every name, number, date, "
                "time, amount and promise exactly. Same language as the text.\n\n" + part
            )
            notes.append(n or part[:1500])
        body = "\n".join(notes)[:9000]
    parsed: dict[str, Any] | None = None
    raw = llm(_prompt(body, now, owner, caller, source))
    if raw:
        cleaned = re.sub(r"^```(?:json)?\s*|\s*```$", "", raw.strip(), flags=re.IGNORECASE)
        m = re.search(r"\{[\s\S]*\}", cleaned)
        try:
            obj = json.loads(m.group(0)) if m else None
            parsed = obj if isinstance(obj, dict) else None
        except json.JSONDecodeError:
            parsed = None
    if not parsed or not (parsed.get("summary_en") or parsed.get("summary_ar")):
        res = _fallback(text, now)
    else:
        res = {
            "summary_en": str(parsed.get("summary_en") or parsed.get("summary_ar") or "").strip(),
            "summary_ar": str(parsed.get("summary_ar") or parsed.get("summary_en") or "").strip(),
            "key_points": [str(k).strip() for k in (parsed.get("key_points") or []) if str(k).strip()][:6],
            "actions": [a for a in (parsed.get("actions") or []) if isinstance(a, dict)][:10],
            "ai": True,
        }
    res["actions"] = normalise_actions(res["actions"], now)
    return res


def normalise_actions(actions: list[dict[str, Any]], now: datetime) -> list[dict[str, Any]]:
    """Cleans model/fallback output into suggestions the app can apply with one tap."""
    out: list[dict[str, Any]] = []
    seen: set[str] = set()
    for a in actions:
        title = re.sub(r"\s+", " ", str(a.get("title", ""))).strip()[:120]
        if len(title) < 3:
            continue
        kind = str(a.get("type", "task")).lower().strip()
        if kind not in ("appointment", "task", "reminder", "goal"):
            kind = "task"
        date = _norm(str(a.get("date", "") or "")).strip()
        tm = _norm(str(a.get("time", "") or "")).strip()
        if not re.fullmatch(r"\d{4}-\d{2}-\d{2}", date):
            date = ""
        if not re.fullmatch(r"([01]?\d|2[0-3]):[0-5]\d", tm):
            tm = ""
        else:
            tm = f"{int(tm.split(':')[0]):02d}:{tm.split(':')[1]}"
        if date:
            try:
                if datetime.strptime(date, "%Y-%m-%d").date() < now.date():
                    date = ""  # a date in the past is a recognition slip, not a plan
            except ValueError:
                date = ""
        if kind == "appointment" and not (date and tm):
            kind = "task" if date else "reminder"
        slug = re.sub(r"\W+", "", title.lower())[:40]
        key = f"{kind}:{slug}"
        if key in seen:
            continue
        seen.add(key)
        out.append({
            "id": f"s{len(out) + 1}",
            "type": kind,
            "title": title,
            "date": date,
            "time": tm,
            "when_iso": f"{date}T{tm}" if date and tm else "",
            "person": str(a.get("person", "") or "").strip()[:60],
            "note": str(a.get("note", "") or "").strip()[:160],
            "status": "new",
        })
        if len(out) >= 8:
            break
    return out


def translate(text: str, to: str, llm: Callable[[str], str | None]) -> str:
    """Translates a transcript into Arabic ('ar') or English ('en'), keeping line breaks. Parts already in the target stay."""
    target = "Arabic (clear, natural; keep names and numbers)" if to == "ar" else "English (natural; keep names and numbers)"
    out = []
    for part in _chunks(text, 2500):
        r = llm(
            f"Translate this phone-call transcript into {target}. Keep one line per original line, add no comments. "
            f"If a line is already in that language, copy it unchanged.\n\n{part}"
        )
        out.append((r or part).strip())
    return "\n".join(out)
