"""Precise daily brief for Personaa, built from the stored data with plain rules (no LLM).

Why not the LLM: a model paraphrasing the data drops items, rounds times and invents details.
Here every number, time and name comes straight from the state, ordered by what needs the
owner first: critical messages, messages that need an action, the next appointments (with
conflicts and the longest free window), reminders still to come, goals that are overdue or
due, and calls. The result is written once as text and once as speech.
"""
from __future__ import annotations

import re
from datetime import datetime, timedelta
from typing import Any

_PRIO_RANK = {"critical": 0, "action_needed": 1, "attention": 2, "not_important": 3}
_GOAL_RANK = {"critical": 0, "serious": 1, "good_to_do": 2, "fun": 3}


def _parse(iso: Any) -> datetime | None:
    try:
        return datetime.fromisoformat(str(iso))
    except (TypeError, ValueError):
        return None


def _hm(d: datetime) -> str:
    return d.strftime("%H:%M")


def _clip(s: Any, n: int = 90) -> str:
    t = re.sub(r"\s+", " ", str(s or "")).strip()
    return t if len(t) <= n else t[: n - 1].rstrip() + "…"


def _dur(mins: int, ar: bool) -> str:
    mins = max(0, int(mins))
    h, m = divmod(mins, 60)
    if ar:
        if h and m:
            return f"{h} ساعة و{m} دقيقة"
        if h:
            return f"{h} ساعة"
        return f"{m} دقيقة"
    if h and m:
        return f"{h} h {m} min"
    if h:
        return f"{h} h"
    return f"{m} min"


def _in(mins: int, ar: bool) -> str:
    if mins <= 0:
        return "الآن" if ar else "now"
    return f"خلال {_dur(mins, True)}" if ar else f"in {_dur(mins, False)}"


def _ago(mins: int, ar: bool) -> str:
    if mins < 2:
        return "الآن" if ar else "just now"
    return f"منذ {_dur(mins, True)}" if ar else f"{_dur(mins, False)} ago"


_WD_AR = ["الاثنين", "الثلاثاء", "الأربعاء", "الخميس", "الجمعة", "السبت", "الأحد"]


def _day_name(d: datetime, now: datetime, ar: bool) -> str:
    delta = (d.date() - now.date()).days
    if delta == 0:
        return "اليوم" if ar else "today"
    if delta == 1:
        return "غداً" if ar else "tomorrow"
    return _WD_AR[d.weekday()] if ar else d.strftime("%A")


def _sleep_bounds(st: dict[str, Any], day: datetime) -> tuple[datetime, datetime]:
    """Start of the waking day and the start of sleep for `day`."""
    prof = st.get("profile", {})

    def at(hhmm: str, fallback: str) -> datetime:
        m = re.match(r"^\s*(\d{1,2}):(\d{2})", str(hhmm or fallback))
        h, mi = (int(m.group(1)), int(m.group(2))) if m else tuple(int(x) for x in fallback.split(":"))  # type: ignore[assignment]
        return day.replace(hour=h % 24, minute=mi, second=0, microsecond=0)

    wake = at(prof.get("sleep_end", "07:00"), "07:00")
    sleep = at(prof.get("sleep_start", "23:00"), "23:00")
    if sleep <= wake:
        sleep += timedelta(days=1)
    return wake, sleep


def _free_window(st: dict[str, Any], now: datetime, appts: list[tuple[datetime, datetime, dict[str, Any]]]) -> tuple[datetime, datetime] | None:
    """Longest free stretch (>= 45 min) between now and bedtime today."""
    _, sleep = _sleep_bounds(st, now.replace(hour=0, minute=0, second=0, microsecond=0))
    cursor = now.replace(second=0, microsecond=0)
    best: tuple[datetime, datetime] | None = None
    for s, e, _a in sorted(appts, key=lambda x: x[0]):
        if e <= cursor:
            continue
        if s > sleep:
            break
        if s > cursor and (best is None or (s - cursor) > (best[1] - best[0])):
            best = (cursor, s)
        cursor = max(cursor, e)
    if cursor < sleep and (best is None or (sleep - cursor) > (best[1] - best[0])):
        best = (cursor, sleep)
    if best and (best[1] - best[0]) >= timedelta(minutes=45):
        return best
    return None


def build_brief(
    st: dict[str, Any],
    now: datetime | None = None,
    ar: bool = False,
    weather_line: str = "",
    next_prayer: str = "",
    max_items: int = 3,
) -> dict[str, Any]:
    now = (now or datetime.now()).replace(second=0, microsecond=0)
    owner = str(st.get("profile", {}).get("name", "") or "").strip()
    first = owner.split()[0] if owner and owner.lower() != "user" else ""
    lines: list[str] = []  # (written) bullet lines
    speech: list[str] = []  # (spoken) sentences
    counts: dict[str, int] = {}

    def say(written: str, spoken: str | None = None) -> None:
        lines.append(written)
        speech.append(spoken if spoken is not None else written)

    # ---- greeting
    hour = now.hour
    if ar:
        greet = "صباح الخير" if hour < 12 else ("مساء الخير" if hour < 18 else "مساء النور")
        head = f"{greet}{(' ' + first) if first else ''}، اليوم {_WD_AR[now.weekday()]} {now.day}/{now.month} والساعة {_hm(now)}."
    else:
        greet = "Good morning" if hour < 12 else ("Good afternoon" if hour < 18 else "Good evening")
        head = f"{greet}{(' ' + first) if first else ''}. It is {now.strftime('%A')} {now.strftime('%d %B').lstrip('0')}, {_hm(now)}."

    # ---- messages that need the owner
    unread = [m for m in st.get("messages", []) if m.get("status") == "unread"]
    # Items where someone else must act (they promised something, or we offered times and wait for their choice)
    # are shown apart: they are not "needs you".
    waiting = sorted((m for m in unread if m.get("action_owner") == "them"), key=lambda m: str(m.get("received_at", "")), reverse=True)
    unread = [m for m in unread if m.get("action_owner") != "them"]
    by_prio: dict[str, list[dict[str, Any]]] = {k: [] for k in _PRIO_RANK}
    for m in unread:
        by_prio.setdefault(str(m.get("priority") or "attention"), []).append(m)
    for k in by_prio:
        by_prio[k].sort(key=lambda m: str(m.get("received_at", "")), reverse=True)
    crit, act, att = by_prio["critical"], by_prio["action_needed"], by_prio["attention"]
    low = len(by_prio["not_important"])
    counts.update(critical=len(crit), action_needed=len(act), attention=len(att), low=low, waiting_on_others=len(waiting))

    def msg_line(m: dict[str, Any]) -> tuple[str, str]:
        who = _clip(re.sub(r"<[^>]+>", "", str(m.get("sender_name") or "")).strip() or "?", 30)
        what = _clip(m.get("needs_summary") or m.get("subject") or m.get("body"), 80)
        rec = _parse(m.get("received_at"))
        age = _ago(int((now - rec).total_seconds() // 60), ar) if rec and rec <= now else ""
        return f"{who}: {what}" + (f" ({age})" if age else ""), f"{who}: {what}"

    urgent_written: list[str] = []
    if crit:
        urgent_written.append(("حرج" if ar else "CRITICAL") + f" ({len(crit)})")
        for m in crit[:max_items]:
            w, s = msg_line(m)
            urgent_written.append("  - " + w)
        if len(crit) > max_items:
            urgent_written.append(("  - و" + str(len(crit) - max_items) + " أخرى") if ar else f"  - +{len(crit) - max_items} more")
    if act:
        urgent_written.append(("يحتاج إجراء" if ar else "NEEDS ACTION") + f" ({len(act)})")
        for m in act[:max_items]:
            w, s = msg_line(m)
            urgent_written.append("  - " + w)
        if len(act) > max_items:
            urgent_written.append(("  - و" + str(len(act) - max_items) + " أخرى") if ar else f"  - +{len(act) - max_items} more")

    # ---- appointments
    appts: list[tuple[datetime, datetime, dict[str, Any]]] = []
    for a in st.get("appointments", []):
        s, e = _parse(a.get("start_iso")), _parse(a.get("end_iso"))
        if s and e and e > now:
            appts.append((s, e, a))
    appts.sort(key=lambda x: x[0])
    today_end = now.replace(hour=23, minute=59)
    ongoing = [x for x in appts if x[0] <= now < x[1]]
    todays = [x for x in appts if x[0] > now and x[0] <= today_end]
    tomorrow_first = next((x for x in appts if x[0].date() == (now + timedelta(days=1)).date()), None)
    tomorrow_n = sum(1 for x in appts if x[0].date() == (now + timedelta(days=1)).date())
    counts.update(appointments_today=len(todays) + len(ongoing), appointments_tomorrow=tomorrow_n)

    def appt_text(x: tuple[datetime, datetime, dict[str, Any]]) -> str:
        s, e, a = x
        who = str(a.get("with_person") or "").strip()
        withs = ((" مع " if ar else " with ") + _clip(who, 30)) if who else ""
        return f"{_hm(s)}–{_hm(e)} {_clip(a.get('title'), 50)}{withs}"

    # conflicts among upcoming (overlap of consecutive items)
    conflicts: list[str] = []
    for i in range(len(appts) - 1):
        if appts[i + 1][0] < appts[i][1] and appts[i][0].date() <= (now + timedelta(days=1)).date():
            conflicts.append(
                (f"تعارض: {_clip(appts[i][2].get('title'), 30)} و{_clip(appts[i + 1][2].get('title'), 30)} الساعة {_hm(appts[i + 1][0])}")
                if ar else
                f"Conflict: {_clip(appts[i][2].get('title'), 30)} overlaps {_clip(appts[i + 1][2].get('title'), 30)} at {_hm(appts[i + 1][0])}"
            )
    counts["conflicts"] = len(conflicts)

    # ---- reminders still to come today (time_hhmm)
    rems: list[tuple[datetime, dict[str, Any]]] = []
    for r in st.get("reminders", []):
        m = re.match(r"^\s*(\d{1,2}):(\d{2})", str(r.get("time_hhmm", "")))
        if not m:
            continue
        t = now.replace(hour=int(m.group(1)) % 24, minute=int(m.group(2)), second=0, microsecond=0)
        if t > now:
            rems.append((t, r))
    rems.sort(key=lambda x: x[0])
    counts["reminders_today"] = len(rems)

    # ---- goals
    goals = [g for g in st.get("goals", []) if str(g.get("status", "active")) != "completed"]
    goals.sort(key=lambda g: (_GOAL_RANK.get(str(g.get("priority")), 2), -int(g.get("progress_pct") or 0) * 0))
    due_goals: list[tuple[str, str]] = []
    for g in goals:
        td = _parse(g.get("target_date")) if g.get("target_date") else None
        prog = int(g.get("progress_pct") or 0)
        title = _clip(g.get("title"), 50)
        flag = ""
        if td:
            days = (td.date() - now.date()).days
            if days < 0 and prog < 100:
                flag = f"متأخر {-days} يوم، التقدم {prog}%" if ar else f"overdue by {-days} d, {prog}% done"
            elif days <= 7 and prog < 100:
                flag = f"باقي {days} يوم، التقدم {prog}%" if ar else f"due in {days} d, {prog}% done"
        if not flag and str(g.get("priority")) in ("critical", "serious") and prog < 50:
            flag = f"التقدم {prog}% فقط" if ar else f"only {prog}% done"
        if flag:
            due_goals.append((title, flag))
    counts["goals_attention"] = len(due_goals)

    # ---- calls in the last 24 h
    since = now - timedelta(hours=24)
    recent_calls = [c for c in st.get("calls", []) if (_parse(c.get("started_at")) or datetime.min) >= since]
    booked = sum(1 for c in recent_calls if c.get("appointment_id"))
    counts["calls_24h"] = len(recent_calls)

    # ================= assemble =================
    lines.append(head)
    speech.append(head)

    if urgent_written:
        lines.append(("⚠ عليك أنت الآن:" if ar else "⚠ Needs you now:"))
        lines.extend(urgent_written)
        sp_parts: list[str] = []
        if crit:
            sp_parts.append(("لديك " + f"{len(crit)} رسالة حرجة: " + "؛ ".join(msg_line(m)[1] for m in crit[:max_items]) + ".") if ar
                            else f"{len(crit)} critical: " + "; ".join(msg_line(m)[1] for m in crit[:max_items]) + ".")
        if act:
            sp_parts.append((f"و{len(act)} تحتاج إجراء: " + "؛ ".join(msg_line(m)[1] for m in act[:max_items]) + ".") if ar
                            else f"{len(act)} need action: " + "; ".join(msg_line(m)[1] for m in act[:max_items]) + ".")
        speech.append(" ".join(sp_parts))
    else:
        say("لا توجد رسائل حرجة أو تحتاج إجراء." if ar else "No critical messages and nothing needs action.")
    if waiting:
        lines.append(("⏳ بانتظار الآخرين" if ar else "⏳ Waiting on others") + f" ({len(waiting)}):")
        for m in waiting[:max_items]:
            lines.append("  - " + msg_line(m)[0])
        if len(waiting) > max_items:
            lines.append((f"  - و{len(waiting) - max_items} أخرى") if ar else f"  - +{len(waiting) - max_items} more")
        items = ("؛ " if ar else "; ").join(msg_line(m)[1] for m in waiting[:2])
        speech.append((f"بانتظار ردّ الآخرين: {items}." if ar else f"Waiting on others: {items}."))
    if att:
        lines.append(("• للعلم" if ar else "• For your information") + f" ({len(att)}):")
        for m in att[:max_items]:
            lines.append("  - " + msg_line(m)[0])
        if len(att) > max_items:
            lines.append((f"  - و{len(att) - max_items} أخرى") if ar else f"  - +{len(att) - max_items} more")
        if not urgent_written:
            items = ("؛ " if ar else "; ").join(msg_line(m)[1] for m in att[:2])
            speech.append((f"لديك {len(att)} رسالة للعلم: {items}." if ar else f"{len(att)} for your information: {items}."))
    if low:
        lines.append("• " + (f"{low} منخفضة الأهمية (إعلانات وإشعارات)" if ar else f"{low} low-priority (promos and notifications)"))

    if ongoing:
        x = ongoing[0]
        left = int((x[1] - now).total_seconds() // 60)
        say(
            f"الآن: {appt_text(x)} (ينتهي {_in(left, True)})" if ar else f"Now: {appt_text(x)} (ends {_in(left, False)})",
            f"أنت الآن في {_clip(x[2].get('title'), 40)}، وينتهي {_in(left, True)}." if ar else f"You are in {_clip(x[2].get('title'), 40)}, ending {_in(left, False)}.",
        )
    if todays:
        nxt = todays[0]
        mins = int((nxt[0] - now).total_seconds() // 60)
        lines.append(("📅 مواعيد اليوم:" if ar else "📅 Today:"))
        for x in todays[:4]:
            lines.append("  - " + appt_text(x))
        if len(todays) > 4:
            lines.append(f"  - +{len(todays) - 4}" if not ar else f"  - و{len(todays) - 4} أخرى")
        who = str(nxt[2].get("with_person") or "").strip()
        if ar:
            speech.append(f"أقرب موعد: {_clip(nxt[2].get('title'), 40)}{(' مع ' + who) if who else ''} الساعة {_hm(nxt[0])}، {_in(mins, True)}."
                          + (f" وبعده {len(todays) - 1} موعد." if len(todays) > 1 else ""))
        else:
            speech.append(f"Next appointment: {_clip(nxt[2].get('title'), 40)}{(' with ' + who) if who else ''} at {_hm(nxt[0])}, {_in(mins, False)}."
                          + (f" {len(todays) - 1} more after that." if len(todays) > 1 else ""))
    elif not ongoing:
        say("لا مواعيد متبقية اليوم." if ar else "No appointments left today.")
    for c in conflicts[:2]:
        say("⚠ " + c)
    win = _free_window(st, now, appts)
    if win and (todays or ongoing):
        span = int((win[1] - win[0]).total_seconds() // 60)
        say(
            f"أطول وقت فاضي: {_hm(win[0])}–{_hm(win[1])} ({_dur(span, True)})" if ar else f"Longest free window: {_hm(win[0])}–{_hm(win[1])} ({_dur(span, False)})",
            f"أطول وقت فاضي اليوم من {_hm(win[0])} إلى {_hm(win[1])}." if ar else f"Your longest free window today is {_hm(win[0])} to {_hm(win[1])}.",
        )
    if tomorrow_first and (hour >= 16 or not todays):
        s_, _e, a_ = tomorrow_first
        say(
            f"غداً: {tomorrow_n} موعد، أولها {_hm(s_)} {_clip(a_.get('title'), 40)}" if ar
            else f"Tomorrow: {tomorrow_n} appointment(s), first at {_hm(s_)} {_clip(a_.get('title'), 40)}"
        )

    if rems:
        lines.append(("⏰ تذكيرات قادمة:" if ar else "⏰ Reminders coming up:"))
        for t, r in rems[:max_items]:
            lines.append(f"  - {_hm(t)} {_clip(r.get('title'), 60)}")
        t0, r0 = rems[0]
        speech.append((f"أقرب تذكير: {_clip(r0.get('title'), 50)} الساعة {_hm(t0)}." if ar else f"Next reminder: {_clip(r0.get('title'), 50)} at {_hm(t0)}.")
                      + ((f" و{len(rems) - 1} تذكير آخر اليوم." if ar else f" {len(rems) - 1} more today.") if len(rems) > 1 else ""))

    if due_goals:
        lines.append(("🎯 أهداف تحتاج متابعة:" if ar else "🎯 Goals to push:"))
        for title, flag in due_goals[:max_items]:
            lines.append(f"  - {title} — {flag}")
        speech.append(("أهدافك: " + "؛ ".join(f"{t} ({f})" for t, f in due_goals[:2]) + ".") if ar
                      else "Goals: " + "; ".join(f"{t} ({f})" for t, f in due_goals[:2]) + ".")

    if recent_calls:
        say(
            f"مكالمات آخر 24 ساعة: {len(recent_calls)}" + (f"، حُجز منها {booked} موعد" if booked else "") if ar
            else f"Calls in the last 24 h: {len(recent_calls)}" + (f", {booked} booked an appointment" if booked else ""),
            "",
        )
    if weather_line:
        say(weather_line)
    if next_prayer:
        say(next_prayer)

    # ---- one concrete next step
    nxt_step = ""
    if crit:
        nxt_step = (f"ابدأ بـ {msg_line(crit[0])[1]}" if ar else f"Start with {msg_line(crit[0])[1]}")
    elif todays and (todays[0][0] - now) <= timedelta(minutes=60):
        nxt_step = (f"استعد لموعد {_clip(todays[0][2].get('title'), 40)} الساعة {_hm(todays[0][0])}" if ar
                    else f"Get ready for {_clip(todays[0][2].get('title'), 40)} at {_hm(todays[0][0])}")
    elif act:
        nxt_step = (f"ردّ على {msg_line(act[0])[1]}" if ar else f"Reply to {msg_line(act[0])[1]}")
    elif due_goals:
        nxt_step = (f"خصص وقتاً لهدف {due_goals[0][0]}" if ar else f"Make time for the goal: {due_goals[0][0]}")
    else:
        nxt_step = "لا شيء عاجل الآن." if ar else "Nothing urgent right now."
    lines.append(("▶ الخطوة التالية: " if ar else "▶ Next step: ") + nxt_step)
    speech.append(("الخطوة التالية: " if ar else "Next step: ") + nxt_step.rstrip(".") + ".")

    text = "\n".join(lines)
    parts = []
    for s_ in speech:
        s_ = re.sub(r"[•▶⚠📅⏰🎯]", "", s_ or "").strip()
        if s_:
            parts.append(s_ if s_[-1] in ".!?؟…" else s_ + ".")
    spoken = " ".join(parts)
    return {"text": text, "speech": spoken, "counts": counts}


_PRAYERS = (("Fajr", "الفجر"), ("Dhuhr", "الظهر"), ("Asr", "العصر"), ("Maghrib", "المغرب"), ("Isha", "العشاء"))


def next_prayer_line(times: dict[str, str], now: datetime, ar: bool) -> str:
    """'Next prayer: Asr 15:20 (in 1 h 10 min)' from an aladhan timings dict, or ''."""
    best: tuple[datetime, str, str] | None = None
    for en, arn in _PRAYERS:
        m = re.match(r"^\s*(\d{1,2}):(\d{2})", str(times.get(en, "")))
        if not m:
            continue
        t = now.replace(hour=int(m.group(1)), minute=int(m.group(2)), second=0, microsecond=0)
        if t > now and (best is None or t < best[0]):
            best = (t, en, arn)
    if not best:
        return ""
    mins = int((best[0] - now).total_seconds() // 60)
    name = best[2] if ar else best[1]
    return (f"الصلاة القادمة: {name} {_hm(best[0])} ({_in(mins, True)})" if ar
            else f"Next prayer: {name} {_hm(best[0])} ({_in(mins, False)})")
