"""Caller dialogue: understands WhatsApp/SMS replies to a missed-call message and plans the next step.

Pure functions (no I/O) so they can be tested on their own. pc_server.py does the sending and booking.

Intents:
  appointment  the person asks to meet / book / schedule
  callback     the person asks to be called
  select       the person answers an offer of slots (1/2/3, a time, "ok")
  decline      none of the offered times suits, or "no need"
  other        anything else: left for the owner (no automatic reply)

Detection is rule-based on purpose: an appointment is only recognised when the person actually asks for one,
so marketing, past meetings, meeting minutes and ordinary chat are never turned into appointments.
"""
from __future__ import annotations

import re
from datetime import datetime, timedelta
from typing import Any, Callable

import call_intel
import lexicon

_AR_DAYS = ["الاثنين", "الثلاثاء", "الأربعاء", "الخميس", "الجمعة", "السبت", "الأحد"]
_AR_MONTHS = ["يناير", "فبراير", "مارس", "أبريل", "مايو", "يونيو", "يوليو", "أغسطس", "سبتمبر", "أكتوبر", "نوفمبر", "ديسمبر"]
_EN_DAYS = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
_EN_MONTHS = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]

OFFICE_START, OFFICE_END = 9, 18  # hours slots are offered in
MAX_ROUNDS = 2  # offers per conversation before handing over to the owner


def _norm(text: str) -> str:
    t = (text or "").lower()
    t = re.sub(r"[ً-ٰٟـ]", "", t)  # tashkeel, tatweel
    t = t.translate(str.maketrans({"أ": "ا", "إ": "ا", "آ": "ا", "ى": "ي", "ة": "ه", "ؤ": "و", "ئ": "ي"}))
    t = t.translate(str.maketrans("٠١٢٣٤٥٦٧٨٩", "0123456789"))
    return re.sub(r"\s+", " ", t).strip()


_AR_FOLD = str.maketrans({"أ": "ا", "إ": "ا", "آ": "ا", "ى": "ي", "ة": "ه", "ؤ": "و", "ئ": "ي"})


def _rx(pattern: str, flags: int = 0) -> "re.Pattern[str]":
    """Compiles a pattern whose Arabic letters are folded the same way _norm() folds the text."""
    return re.compile(pattern.translate(_AR_FOLD), flags)


def is_arabic(text: str) -> bool:
    return bool(re.search(r"[؀-ۿ]", text or ""))


# --------------------------------------------------------------------------- intent rules

_APPT_WORDS = _rx(
    r"\b(appointments?|meeting|meet|book(?:ing)?|schedule|reschedule|visit|availability|available|slots?|come by|see you|catch up)\b"
    r"|موعد|مواعيد|اجتماع|مقابله|نلتقي|التقي|اقابلك|اشوفك|نتقابل|احجز|حجز|متاح|متى تكون فاضي|فاضي|زياره|زيارتك"
)
# A real request to meet: "can we meet", "I'd like to book", "are you free", "ابغى موعد", "ممكن نلتقي" ...
_MEET_VERB = r"(?:meet|see you|see u|catch up|book|schedule|arrange|set up|setup|fix|visit|come by|get together|talk in person|discuss in person)"
_REQUEST_FRAME = _rx(
    r"\b(?:can|could|would|may|shall|should|do|will)\s+(?:we|i|you)\s+(?:\w+\s+){0,3}?" + _MEET_VERB + r"\b"
    r"|\b(?:i|we)\s*(?:would|'d|d)?\s*(?:like|love|want|need|wanna|hope|wish)\s+(?:to\s+)?(?:\w+\s+){0,3}?(?:" + _MEET_VERB + r"|an? appointment|a meeting|appointment)\b"
    r"|\b(?:need|want|request|requesting|looking for|seeking)\s+(?:an?\s+)?(?:appointment|meeting|slot)\b"
    r"|\b(?:book|schedule|arrange|set up|fix)\s+(?:me\s+)?(?:an?|the|our)?\s*(?:appointment|meeting|time|slot|visit)\b"
    r"|\b(?:set|make|get|organi[sz]e|arrange|book|schedule|fix)\s+(?:me\s+|us\s+)?(?:up\s+)?(?:an?|the|our)?\s*(?:\w+\s+){0,2}?(?:appointment|meeting|slot|visit)\b"
    r"|\blet'?s\s+(?:\w+\s+)?" + _MEET_VERB + r"\b"
    r"|\b(?:are|r)\s+you\s+(?:free|available)\b|\bwhen\s+(?:are|can|could|will)\s+you\s+(?:be\s+)?(?:free|available)\b"
    r"|\bwhat\s+time\s+(?:are\s+you\s+free|can\s+(?:we|you|i)|works\s+for\s+you|suits\s+you)\b"
    r"|\bany\s+(?:slot|time|availability)\b|\bavailable\s+(?:on|at|for|this|next|tomorrow|today)\b"
    r"|(?:ابغى|ابي|ابا|اريد|ودي|احتاج|اود|حابب|ابغاك|ابيك)\s+(?:\S+\s+){0,3}?(?:موعد|اشوفك|اقابلك|نلتقي|نتقابل|مقابله|احجز|حجز|زياره)"
    r"|(?:ممكن|هل يمكن|هل ممكن|تقدر|تسمح|يمكن)\s+(?:\S+\s+){0,3}?(?:نلتقي|نتقابل|اشوفك|اقابلك|موعد|احجز|نحجز|زيارتك|ازورك)"
    r"|متى\s+(?:تكون|تبقى|راح تكون|بتكون|انت)\s+(?:\S+\s+)?(?:فاضي|متاح|متواجد)|هل\s+(?:انت|حضرتك|حضرتكم)\s+(?:فاضي|متاح)"
    r"|(?:احجز|احجزلي|احجز لي|نحجز)\s+(?:\S+\s+)?(?:موعد|حجز)"
    r"|(?:حدد|حددلي|رتب|رتبلي|سوي|سويلي|اعطني|اعطيني|خذ|ضبط|ضبطلي)\s+(?:\S+\s+){0,2}?(?:موعد|اجتماع|مقابله|لقاء)"
)
_APPT_NEG = _rx(
    r"(we|i) (had|have had) (a |the )?meeting|meeting (was|went|notes|minutes|link|recording|summary|room)|minutes of|"
    r"after the meeting|since (the|our) meeting|last meeting|previous meeting|no (need|appointment)|don'?t need (an? )?(appointment|meeting)|"
    r"unsubscribe|\bpromo\b|% off|discount|webinar|sale\b|register now|offer ends|"
    r"cancel|canceled|cancelled|الغاء|الغي|ما احتاج موعد|مو ضروري موعد|محضر الاجتماع|بعد الاجتماع|كان عندنا اجتماع|"
    r"خصم|عروض|تسجيل الاجتماع"
)
_CALLBACK = _rx(
    r"\b(call me( back)?|give me a call|ring me|phone me|please call|pls call|can you call|could you call|would you call|"
    r"need you to call|call (me )?(back )?(when|as soon|asap|soon|later|tonight|tomorrow)|call back|get back to me by phone|"
    r"call when (you are|you're) free|waiting for your call|expecting your call)\b"
    r"|كلمني|كلمنا|اتصل بي|اتصل علي|اتصل فيني|اتصل بنا|اتصلوا بي|رجع اتصال|ارجع اتصل|ابغاك تتصل|ابيك تتصل|ابي اتصال|"
    r"تواصل معي|رد علي اتصال|بنتظر اتصالك|انتظر اتصالك|اتصل لما"
)
_CALLBACK_NEG = _rx(
    r"don'?t call|do not call|no need to call|no need for a call|stop calling|please don'?t call|لا تتصل|ما تحتاج تتصل|لا داعي للاتصال|لا تتصلوا|"
    r"returning your call|i('| a)m returning|رديت على اتصالك"
)
_DECLINE = _rx(
    r"\b(no thanks|no thank you|never ?mind|not needed|no need|forget it|doesn'?t work|does not work|not suitable|"
    r"none of (them|these)|none (works|suits|fits)|nothing works|neither|can'?t make|cannot make|not available|another time|different time|other time|later)\b|"
    r"ما يناسب|مو مناسب|غير مناسب|ما يصلح|ما اقدر|لا اقدر|وقت اخر|وقت ثاني|يوم ثاني|يوم اخر|خلاص ما احتاج|ما عاد احتاج|لا شكرا|مو ضروري|لا داعي|"
    r"ما ينفع|ما يمشي|مو مناسبه|ما يناسبني|ما يناسبنا|مشغول|عندي ظرف|عندي شغل|وقت غير|موعد ثاني|موعد اخر|بعدين|لاحقا|مو فاضي|مااقدر|ما راح اقدر|مب مناسب|مش مناسب|مش هينفع|ما بينفع"
)
_YES = _rx(
    r"^(yes|yeah|yep|yup|ok|okay|sure|fine|perfect|great|works|sounds good|that works|confirm(ed)?|agreed|"
    r"تمام|موافق|اوكي|اوك|ايوه|ايوا|نعم|حياك|ممتاز|مناسب|زين|طيب|ابشر|ماشي|حاضر|"
    r"ايوه|اجل|اكيد|بالتاكيد|بالضبط|يصلح|ينفع|يمشي|مناسب لي|تمام عندي|عال|حلو|كويس|خلاص كذا|ان شاء الله|انشالله|ان شا الله|"
    r"yep|aye|absolutely|definitely|deal|booked|go ahead|please do|that'?s fine|that is fine|works for me|good for me|i'?ll take|confirmed?)\b"
)
_ORD = [
    (1, _rx(r"^(?:option |number |no\.? |رقم |الخيار |خيار )?1\b|\b(first|1st)\b|الاول|الاولي|الاولى|واحد")),
    (2, _rx(r"^(?:option |number |no\.? |رقم |الخيار |خيار )?2\b|\b(second|2nd)\b|الثاني|الثانيه|اثنين")),
    (3, _rx(r"^(?:option |number |no\.? |رقم |الخيار |خيار )?3\b|\b(third|3rd)\b|الثالث|الثالثه|ثلاثه")),
]


def detect_intent(text: str, offered: bool = False) -> dict[str, Any]:
    """{'intent': ..., 'strong': bool, 'why': str}. `offered` = slots were offered and an answer is expected."""
    t = _norm(text)
    if not t:
        return {"intent": "other", "strong": False, "why": "empty"}
    callback = bool(_CALLBACK.search(t) or lexicon.CALLBACK_FRAME.search(t)) and not (_CALLBACK_NEG.search(t) or lexicon.CALLBACK_NEG.search(t))
    appt_word = bool(_APPT_WORDS.search(t))
    appt_neg = bool(_APPT_NEG.search(t))
    framed = bool(_REQUEST_FRAME.search(t) or lexicon.APPOINTMENT_FRAME.search(t))
    wants_when = any(call_intel.parse_when(text, datetime.now()))
    if offered:
        if _DECLINE.search(t) and not _ORD[0][1].search(t):
            return {"intent": "decline", "strong": True, "why": "declined offer"}
        if re.fullmatch(r"[1-3]", t) or any(rx.search(t) for _, rx in _ORD) or _YES.match(t) or wants_when or lexicon.daypart(t):
            return {"intent": "select", "strong": True, "why": "answers the offer"}
        if callback:
            return {"intent": "callback", "strong": True, "why": "asks for a call"}
    if appt_neg and not wants_when:
        return {"intent": "other", "strong": False, "why": "mentions a meeting but not as a request"}
    if callback and not (appt_word and framed and re.search(r"appointment|meeting|موعد|اجتماع", t)):
        return {"intent": "callback", "strong": True, "why": "asks for a call"}
    if framed and not appt_neg:
        # "call me as soon as possible AND set an appointment": both are wanted
        return {"intent": "appointment", "strong": True, "why": "asks to meet", "callback": callback}
    if appt_word and "?" in t and not appt_neg and re.search(r"\b(can|could|when|tomorrow|today|available|free)\b|متى|ممكن|بكره|اليوم", t):
        # A meeting in a question with a day or availability: not clear enough to answer for the owner.
        return {"intent": "appointment", "strong": False, "why": "possible request"}
    return {"intent": "other", "strong": False, "why": "no request"}


# --------------------------------------------------------------------------- slots

def fmt_slot(iso: str, ar: bool) -> str:
    d = datetime.fromisoformat(iso)
    if ar:
        h12 = d.hour % 12 or 12
        return f"{_AR_DAYS[d.weekday()]} {d.day} {_AR_MONTHS[d.month - 1]}، {h12}:{d.minute:02d} {'م' if d.hour >= 12 else 'ص'}"
    h12 = d.hour % 12 or 12
    return f"{_EN_DAYS[d.weekday()]} {d.day} {_EN_MONTHS[d.month - 1]}, {h12}:{d.minute:02d} {'PM' if d.hour >= 12 else 'AM'}"


def pick_offer_slots(free: list[str], now: datetime, exclude: set[str] | None = None, n: int = 3) -> list[str]:
    """Up to n well-spread free slots inside office hours, at least ~90 minutes from now, one per day first."""
    exclude = exclude or set()
    earliest = now + timedelta(minutes=90)
    by_day: dict[str, list[datetime]] = {}
    for iso in free:
        if iso in exclude:
            continue
        try:
            d = datetime.fromisoformat(iso)
        except ValueError:
            continue
        if d < earliest or not (OFFICE_START <= d.hour < OFFICE_END):
            continue
        by_day.setdefault(d.strftime("%Y-%m-%d"), []).append(d)
    out: list[datetime] = []
    prefs = [10, 14, 11, 16]
    for i, day in enumerate(sorted(by_day)[:n]):
        want = prefs[i % len(prefs)]
        out.append(min(by_day[day], key=lambda d: abs(d.hour + d.minute / 60 - want)))
    if len(out) < n:  # not enough days: fill with other slots spread through the day
        pool = [d for day in sorted(by_day) for d in by_day[day]]
        for want in (10, 14, 16, 11, 15, 9):
            if len(out) >= n or not pool:
                break
            cand = [d for d in pool if all(abs((d - o).total_seconds()) >= 2 * 3600 for o in out)]
            if cand:
                out.append(min(cand, key=lambda d: (abs(d.hour + d.minute / 60 - want), d)))
    out.sort()
    return [d.strftime("%Y-%m-%dT%H:%M") for d in out[:n]]


# --------------------------------------------------------------------------- wording

def _hello(name: str, ar: bool) -> str:
    n = (name or "").strip()
    if n and not re.fullmatch(r"[\+\d\s\-()]+", n):
        return f"أهلاً {n}،" if ar else f"Hi {n},"
    return "أهلاً،" if ar else "Hi,"


def offer_text(name: str, slots: list[str], ar: bool, again: bool = False, callback: bool = False) -> str:
    lines = "\n".join(f"{i}) {fmt_slot(s, ar)}" for i, s in enumerate(slots, 1))
    if ar:
        head = "لا مشكلة، هذه أوقات أخرى متاحة:" if again else "يسعدني ترتيب موعد. الأوقات المتاحة:"
        if callback and not again:
            head = "سأتصل بك بأقرب وقت. وبخصوص الموعد، الأوقات المتاحة:"
        return f"{_hello(name, True)} {head}\n{lines}\nرد برقم الخيار أو اقترح وقتاً آخر. (رد آلي)"
    head = "No problem, here are some other times I can do:" if again else "Happy to arrange a time. I'm free:"
    if callback and not again:
        head = "I'll call you back as soon as I can. For the appointment, I'm free:"
    return f"{_hello(name, False)} {head}\n{lines}\nReply with the number or suggest another time. (Automatic reply)"


def booked_text(name: str, slot: str, ar: bool, callback: bool = False) -> str:
    if ar:
        extra = " وسأتصل بك بأقرب وقت." if callback else ""
        return f"{_hello(name, True)} تم تأكيد موعدك: {fmt_slot(slot, True)}.{extra} أراك حينها. (رد آلي)"
    extra = " I'll also call you as soon as I can." if callback else ""
    return f"{_hello(name, False)} Confirmed: {fmt_slot(slot, False)}.{extra} See you then. (Automatic reply)"


def clarify_text(name: str, slots: list[str], ar: bool) -> str:
    n = len(slots)
    nums = " / ".join(str(i) for i in range(1, n + 1))
    if ar:
        return f"{_hello(name, True)} أي وقت يناسبك؟ رد بالرقم ({nums}) أو اقترح وقتاً آخر. (رد آلي)"
    return f"{_hello(name, False)} Which time suits you? Reply with the number ({nums}) or suggest another time. (Automatic reply)"


def callback_text(name: str, when_text: str, ar: bool) -> str:
    if ar:
        tail = f"سأتصل بك {when_text}." if when_text else "سأتصل بك في أقرب وقت."
        return f"{_hello(name, True)} تم، {tail} (رد آلي)"
    tail = f"I'll call you {when_text}." if when_text else "I'll call you back as soon as I can."
    return f"{_hello(name, False)} Noted. {tail} (Automatic reply)"


def handover_text(name: str, ar: bool) -> str:
    if ar:
        return f"{_hello(name, True)} سأراجع جدولي وأؤكد لك الوقت قريباً. (رد آلي)"
    return f"{_hello(name, False)} I'll check my calendar and confirm a time shortly. (Automatic reply)"


def _clock(tm: str, ar: bool) -> str:
    h, m = (int(x) for x in tm.split(":"))
    return f"{h % 12 or 12}:{m:02d} " + (("م" if h >= 12 else "ص") if ar else ("PM" if h >= 12 else "AM"))


def _when_phrase(date: str, tm: str, ar: bool, now: datetime | None = None) -> str:
    if date and tm:
        if now is not None:
            dd = (datetime.fromisoformat(date).date() - now.date()).days
            if dd == 0:
                return f"اليوم الساعة {_clock(tm, True)}" if ar else f"today around {_clock(tm, False)}"
            if dd == 1:
                return f"غداً الساعة {_clock(tm, True)}" if ar else f"tomorrow around {_clock(tm, False)}"
        return ("في " if ar else "on ") + fmt_slot(f"{date}T{tm}", ar)
    if tm:
        return ("الساعة " if ar else "around ") + _clock(tm, ar)
    return ""


# --------------------------------------------------------------------------- planning

def plan(
    state: dict[str, Any],
    text: str,
    now: datetime,
    free_slots: list[str],
    is_free: Callable[[str], bool],
    name: str = "",
) -> dict[str, Any]:
    """Decides what to do with one incoming reply.

    `state` is the conversation so far: {"state": "open|offered|booked|callback|handover", "offered": [iso...], "rounds": int}.
    Returns {"action": none|offer|book|callback|clarify|handover|close, "reply": str|None, "slots": [...], "slot": iso, ...}.
    """
    ar = is_arabic(text)
    offered = list(state.get("offered") or []) if state.get("state") == "offered" else []
    info = detect_intent(text, offered=bool(offered))
    intent = info["intent"]
    out: dict[str, Any] = {"action": "none", "reply": None, "intent": intent, "why": info["why"], "ar": ar}

    if state.get("state") in ("booked", "handover") and intent not in ("appointment", "callback"):
        return out  # conversation finished: do not keep answering chit-chat

    if intent == "callback":
        date, tm = call_intel.parse_when(text, now)
        out.update(action="callback", when_date=date, when_time=tm,
                   reply=callback_text(name, _when_phrase(date, tm, ar, now), ar))
        return out

    if intent == "decline" and offered:
        rounds = int(state.get("rounds") or 0)
        if rounds >= MAX_ROUNDS:
            out.update(action="handover", reply=handover_text(name, ar))
            return out
        slots = pick_offer_slots(free_slots, now, exclude=set(offered) | set(state.get("ever_offered") or []))
        if slots:
            out.update(action="offer", slots=slots, reply=offer_text(name, slots, ar, again=True))
        else:
            out.update(action="handover", reply=handover_text(name, ar))
        return out

    if intent == "select" and offered:
        t = _norm(text)
        chosen = ""
        if re.fullmatch(r"[1-3]", t):
            idx = int(t)
            chosen = offered[idx - 1] if idx <= len(offered) else ""
        if not chosen:
            for idx, rx in _ORD:
                if rx.search(t) and idx <= len(offered):
                    chosen = offered[idx - 1]
                    break
        date, tm = call_intel.parse_when(text, now)
        if not chosen and tm:
            hits = [s for s in offered if s[11:16] == tm and (not date or s[:10] == date)]
            if len(hits) == 1:
                chosen = hits[0]
            elif not hits and date:
                own = f"{date}T{tm}"
                if is_free(own) and OFFICE_START <= int(tm[:2]) < OFFICE_END:
                    chosen = own  # the person proposed their own free time
        part = lexicon.daypart(text)
        if not chosen and part:
            hits = [x for x in offered if part[0] <= int(x[11:13]) <= part[1] and (not date or x[:10] == date)]
            if len(hits) == 1:
                chosen = hits[0]
        if not chosen and _YES.match(t) and len(offered) == 1:
            chosen = offered[0]
        if chosen:
            out.update(action="book", slot=chosen, reply=booked_text(name, chosen, ar))
        else:
            out.update(action="clarify", slots=offered, reply=clarify_text(name, offered, ar))
        return out

    if intent == "appointment" and info["strong"]:
        cb = bool(info.get("callback"))
        out["callback"] = cb
        date, tm = call_intel.parse_when(text, now)
        if date and tm:
            own = f"{date}T{tm}"
            if is_free(own) and OFFICE_START <= int(tm[:2]) < OFFICE_END and datetime.fromisoformat(own) > now + timedelta(minutes=30):
                out.update(action="book", slot=own, reply=booked_text(name, own, ar, cb))
                return out
        slots = pick_offer_slots(free_slots, now)
        part = lexicon.daypart(text) if date else None  # "tomorrow afternoon": offer afternoon slots, do not guess an hour
        if date:  # they named a day: prefer slots on that day
            same = [s for s in free_slots if s.startswith(date) and OFFICE_START <= int(s[11:13]) < OFFICE_END
                    and (not part or part[0] <= int(s[11:13]) <= part[1])]
            if same:
                slots = pick_offer_slots(same, now - timedelta(days=1), n=3) or slots
        if slots:
            out.update(action="offer", slots=slots, reply=offer_text(name, slots, ar, callback=cb))
        else:
            out.update(action="handover", reply=handover_text(name, ar))
        return out

    if intent == "appointment":  # weak evidence: leave it to the owner, do not answer for them
        out["action"] = "none"
    return out
