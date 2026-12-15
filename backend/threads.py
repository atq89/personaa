"""Conversation chains: which messages are about the same subject, who has to act now, and whether it is resolved.

A chain ("thread") is a list of events, one per message, plus a status:
  open       the owner has to act (a request or question for him is unanswered)
  waiting    someone promised to act, or the owner replied: the owner waits on <owner_now>
  other      the ask is for someone else (the owner is only informed): it is with <owner_now>
  handed_off the task moved to someone else ("forwarded to Khalid", "Sara will take over"): it is with <owner_now>
  resolved   done, approved, cancelled, or the owner marked it done
  info       nothing was ever asked

Keys: e-mail by Gmail thread id, then Message-ID / In-Reply-To / References, then a normalised subject; chat messages by chat
(group or person) and a 3-day window, so a new request in the same chat after a resolved one starts a new chain.
Pure functions over the state dict (st["threads"]); no I/O.
"""
from __future__ import annotations

import hashlib
import re
import time
from typing import Any

import addressee
import lexicon

CHAT_WINDOW_S = 3 * 24 * 3600
OPEN_STATES = ("open", "waiting", "other", "handed_off")
_PREFIX = re.compile(r"^\s*(?:(?:re|fw|fwd|fyi|aw|sv|رد|ردا|الرد|اعاده توجيه|إعادة توجيه|توجيه|تحويل)\s*(?:\[\d+\])?\s*[:：]\s*|\[(?:external|ext|secure|encrypted|caution)[^\]]*\]\s*)+", re.I)
_GENERIC_SUBJECTS = {"", "(no subject)", "no subject", "hello", "hi", "hey", "update", "question", "request", "urgent", "important", "reminder", "meeting", "follow up", "followup", "thanks", "مرحبا", "تحية", "استفسار", "طلب", "تذكير"}

# Said about the matter: it is finished, approved, or cancelled.
RESOLVED = lexicon.rx("|".join([
    r"\b(done|completed?|finished|resolved|sorted|fixed|closed|settled|approved|signed|paid|sent|delivered|received|cancel+ed|called off|no longer (needed|required)|not needed anymore|all set|taken care of|problem solved|issue (is )?(resolved|fixed|closed))\b",
    r"\b(it|this|that) (is|has been|was) (done|completed|approved|signed|sent|paid|resolved|fixed|closed)\b",
    r"\b(i|we) (have|'ve|did|already) (sent|done|approved|signed|paid|fixed|resolved|completed|closed)\b",
    r"\bplease (ignore|disregard) (my |the )?(previous|last|earlier)\b", r"\bno action (is )?(needed|required)\b",
    r"\bتم (ال)?(حل|اغلاق|انجاز|اعتماد|ارسال|توقيع|سداد|دفع|تسليم|استلام|الغاء|التنفيذ|الانتهاء)", r"\b(تم|تمت|خلص|خلصت|خلصنا|انتهي|انتهينا|انتهت|انحلت|انحلت المشكله|تمت الموافقه|تم الموافقه|اعتمدنا|اعتمدت|الغي|الغيت|لا حاجه|لا داعي|ما عاد يحتاج)\b",
    r"\b(حلينا|حليت|صلحنا|صلحت|سلمت|ارسلت|دفعت|وقعت|اعتمدت)\b",
]))
# "forwarded this to Khalid", "Sara will take over", "please contact Omar instead", "حولته لخالد", "خالد راح يتابع".
_NAME_EN = r"@?([A-Z][A-Za-z'\-]{1,19}(?:\s+(?:Al|El|Bin|Abu)[\s\-]?[A-Z][A-Za-z'\-]{1,19}|\s+[A-Z][A-Za-z'\-]{1,19})?)"
_NAME_AR = r"((?:ابو |ام |عبد )?[؀-ۿ]{2,15})"
_HANDOFF_EN = [
    re.compile(rf"\b(?:forward(?:ed|ing)?|pass(?:ed|ing)?|hand(?:ed|ing)?(?: over)?|assign(?:ed|ing)?|reassign(?:ed|ing)?|escalat(?:ed|ing)|delegat(?:ed|ing)|redirect(?:ed|ing)?|route[d]?|moved?)(?: (?:this|it|that|the \w+(?: \w+)?|you))? (?:over )?(?:to|over to) {_NAME_EN}"),
    re.compile(rf"\b(?:looping|loop(?:ed)?|adding|added|cc'?ing|copying|bringing|brought) (?:in )?{_NAME_EN}"),
    re.compile(rf"\b{_NAME_EN} (?:will|is going to|'ll|can|shall|to) (?:now )?(?:take (?:it )?over|take care of (?:this|it)|handle (?:this|it)|follow ?up|pick (?:this|it) up|take (?:the )?lead|be (?:your|the) (?:point of contact|contact))"),
    re.compile(rf"\b(?:please |kindly )?(?:contact|reach out to|coordinate with|speak (?:to|with)|talk to|work with|check with|ask) {_NAME_EN}(?: (?:instead|from now|going forward|directly))"),
    re.compile(rf"\b(?:over to|ask|per|as per) {_NAME_EN} (?:now|from here|from now)"),
]
_HANDOFF_AR = [
    re.compile(rf"(?:حولت(?:ه|ها)?|حولنا(?:ه|ها)?|احلت(?:ه|ها)?|وجهت(?:ه|ها)?|سلمت(?:ه|ها)?|رفعت(?:ه|ها)?|مررت(?:ه|ها)?)\s*(?:الموضوع|الطلب|الامر|المعامله)?\s*(?:الي|الى|ل|لـ)\s*{_NAME_AR}"),
    re.compile(rf"{_NAME_AR}\s+(?:راح|بيتولي|سيتولي|يتولي|بيتابع|سيتابع|يتابع|بياخذ|سيتكفل|يتكفل|بيتكفل|بيتصرف|سيقوم|بيقوم)\b"),
    re.compile(rf"(?:تواصل|كلم|اتصل|راجع|تابع)\s+(?:مع\s+)?{_NAME_AR}\s+(?:بدل|بدلا|من الان|مباشره)"),
]
_BAD_NAMES = {"me", "you", "us", "them", "him", "her", "it", "this", "that", "the", "all", "please", "thanks", "team", "everyone", "I", "We", "He", "She", "They", "If", "When", "Also", "And", "But", "So", "Then"}
_STATUS_AR = {"open": "مفتوح عليك", "waiting": "بانتظار", "other": "عند", "handed_off": "تحوّل إلى", "resolved": "تم الحل", "info": "للعلم"}


def subject_key(subj: str) -> str:
    s = subj or ""
    for _ in range(4):
        n = _PREFIX.sub("", s)
        if n == s:
            break
        s = n
    s = lexicon.norm(s)
    return re.sub(r"[^\w؀-ۿ ]+", " ", s).strip()[:90].strip()


def _tid(key: str) -> str:
    """A URL-safe id for a conversation key (subjects contain spaces and colons)."""
    return "t" + hashlib.sha1(key.encode("utf-8", "replace")).hexdigest()[:12]


def _strong_subject(key: str) -> bool:
    return key not in _GENERIC_SUBJECTS and (len(key) >= 12 or bool(re.search(r"\d{3,}", key)))


def _now(ts: float | None = None) -> str:
    return time.strftime("%Y-%m-%dT%H:%M:%S", time.localtime(ts if ts is not None else time.time()))


def store(st: dict[str, Any]) -> dict[str, Any]:
    t = st.get("threads")
    if not isinstance(t, dict):
        t = {}
        st["threads"] = t
    return t


def _conv_name(chan: str, sname: str, saddr: str, is_group: bool) -> str:
    base = sname if (is_group or not saddr or saddr.lower() == "unknown") else (saddr or sname)
    return f"{chan.strip().lower()}:{lexicon.norm(re.sub(r'<[^>]+>', '', base)).strip()}"


def find(
    st: dict[str, Any], *, chan: str, sname: str, saddr: str, subj: str, ext_thread: str = "", in_reply_to: str = "",
    refs: list[str] | None = None, is_group: bool = False, create: bool = True, now: float | None = None,
) -> dict[str, Any] | None:
    """The chain a new message belongs to (created when none fits and create=True)."""
    ths = store(st)
    now_t = now if now is not None else time.time()
    chan_l = chan.strip().lower()
    if chan_l == "email":
        ids = [x for x in ([in_reply_to] + list(refs or [])) if x]
        key = ""
        if ext_thread:
            key = _tid(f"gm:{ext_thread}")
        if not key and ids:
            for th in ths.values():
                if set(th.get("mids", [])) & set(ids):
                    key = th["id"]
                    break
            if not key:
                sk0 = subject_key(subj)
                key = _tid(f"subj:{sk0}") if (_strong_subject(sk0) and _tid(f"subj:{sk0}") in ths) else _tid(f"mid:{ids[0]}")
        if not key:
            sk = subject_key(subj)
            if _strong_subject(sk):
                key = _tid(f"subj:{sk}")
        if key:
            th = ths.get(key)
            if th is None and create:
                th = _new(key, chan_l, subj, key, now_t)
                ths[key] = th
            return th
    # chats (and e-mails without a usable subject): by conversation and a time window
    conv = _conv_name(chan, sname, saddr, is_group)
    best: dict[str, Any] | None = None
    for th in ths.values():
        if th.get("conv") == conv and now_t - float(th.get("updated_ts", 0)) <= CHAT_WINDOW_S and th.get("status") in OPEN_STATES + ("info",):
            if best is None or th["updated_ts"] > best["updated_ts"]:
                best = th
    if best is not None or not create:
        return best
    st["thread_seq"] = int(st.get("thread_seq", 0)) + 1
    key = f"c{st['thread_seq']}"
    th = _new(key, chan_l, subj or sname, conv, now_t)
    ths[key] = th
    return th


def _new(key: str, chan: str, subject: str, conv: str, now_t: float) -> dict[str, Any]:
    return {
        "id": key, "conv": conv, "channel": chan, "subject": (subject or "").strip()[:140], "status": "info", "owner_now": "",
        "created": _now(now_t), "updated": _now(now_t), "updated_ts": now_t, "events": [], "mids": [], "tracked": False, "note": "",
    }


def handoff_target(text: str) -> str:
    """Rule fallback: who the text says the task moves to ("" when nothing says so)."""
    if not text:
        return ""
    for rxp in _HANDOFF_EN:
        m = rxp.search(text)
        if m and m.group(1).strip() not in _BAD_NAMES:
            return m.group(1).strip()
    nt = lexicon.norm(text)
    for rxp in _HANDOFF_AR:
        m = rxp.search(nt)
        if m and m.group(1).strip() not in _BAD_NAMES:
            return m.group(1).strip()
    return ""


def says_resolved(text: str) -> bool:
    return bool(RESOLVED.search(lexicon.norm(text or "")))


def is_owner(name: str, variants: set[str]) -> bool:
    n = lexicon.norm(name or "")
    if n in ("me", "owner", "you", "i", "انا", "انت", "انتم"):
        return True
    return any(p in variants for p in re.split(r"[\s,]+", n) if p)


def record(
    st: dict[str, Any], th: dict[str, Any], row: dict[str, Any], *, kind: str, owner_after: str = "", handoff_to: str = "",
    action: str = "", role: str = "", variants: set[str] | None = None, mid_header: str = "", now: float | None = None,
) -> dict[str, Any]:
    """Adds one event to the chain and recomputes its status. kind: request | request_other | promise | handoff | resolved | update | sent | done."""
    now_t = now if now is not None else time.time()
    sender = re.sub(r"<[^>]+>", "", str(row.get("sender_name", ""))).strip().strip('"')
    summary = str(row.get("needs_summary") or row.get("body") or "")[:200]
    ev = {
        "msg_id": row.get("id"), "at": _now(now_t), "from": sender, "kind": kind, "action": action[:240], "text": summary,
        "handoff_to": handoff_to, "role": role,
    }
    status, owner_now = th.get("status", "info"), th.get("owner_now", "")
    variants = variants or set()
    if kind == "resolved":
        status, owner_now = "resolved", ""
    elif kind == "handoff" and handoff_to:
        if is_owner(handoff_to, variants):
            status, owner_now = "open", "me"
        else:
            status, owner_now = "handed_off", handoff_to
    elif kind == "request":
        status, owner_now = "open", "me"
    elif kind == "request_other":
        status, owner_now = "other", owner_after or ""
    elif kind == "promise":
        status, owner_now = "waiting", owner_after or sender
    elif kind == "sent":
        if status in ("open", "info", "resolved") and owner_after:
            status, owner_now = "waiting", owner_after
    elif kind == "done":
        status, owner_now = "resolved", ""
    elif kind == "update" and status == "info" and not th["events"]:
        status = "info"
    ev["status_after"], ev["owner_after"] = status, owner_now
    th["events"].append(ev)
    th["events"] = th["events"][-60:]
    th["status"], th["owner_now"] = status, owner_now
    th["updated"], th["updated_ts"] = _now(now_t), now_t
    if mid_header and mid_header not in th["mids"]:
        th["mids"].append(mid_header)
        th["mids"] = th["mids"][-40:]
    if not th.get("subject") and row.get("subject"):
        th["subject"] = str(row["subject"])[:140]
    row["thread_id"] = th["id"]
    return ev


def context_for_prompt(th: dict[str, Any] | None, owner_label: str = "the owner") -> str:
    """The earlier part of the conversation, for the AI that reads the new message."""
    if not th or not th.get("events"):
        return ""
    lines = []
    for e in th["events"][-5:]:
        who = e.get("from") or "someone"
        what = e.get("action") or e.get("text") or ""
        tail = {"request": f"asked {owner_label} to act", "request_other": "asked someone else to act", "promise": "promised to act",
                "handoff": f"moved it to {e.get('handoff_to', '')}", "resolved": "said it is done", "sent": f"{owner_label} replied", "done": f"{owner_label} marked it done"}.get(e.get("kind", ""), "wrote")
        lines.append(f"- {e.get('at', '')[:16].replace('T', ' ')} {who} {tail}: {what[:140]}")
    return (
        f"EARLIER IN THIS SAME CONVERSATION (oldest first; status now: {th.get('status')}"
        + (f", with {th['owner_now']}" if th.get("owner_now") and th.get("owner_now") != "me" else "") + "):\n" + "\n".join(lines) + "\n"
    )


def status_label(th: dict[str, Any], ar: bool = False) -> str:
    s, who = th.get("status", "info"), th.get("owner_now", "")
    who = "" if who == "me" else who
    if ar:
        return (_STATUS_AR.get(s, s) + (f" {who}" if who and s in ("waiting", "other", "handed_off") else "")).strip()
    return {
        "open": "Open: your action", "waiting": f"Waiting on {who or 'them'}", "other": f"With {who or 'someone else'}",
        "handed_off": f"Handed to {who or 'someone else'}", "resolved": "Resolved", "info": "Information only",
    }.get(s, s)


def summary(th: dict[str, Any]) -> dict[str, Any]:
    return {
        "id": th["id"], "subject": th.get("subject", ""), "channel": th.get("channel", ""), "status": th.get("status", "info"),
        "owner_now": th.get("owner_now", ""), "count": len(th.get("events", [])), "updated": th.get("updated", ""),
        "tracked": bool(th.get("tracked")), "note": th.get("note", ""),
        "label": status_label(th), "label_ar": status_label(th, True),
        "last": (th["events"][-1].get("action") or th["events"][-1].get("text") or "")[:160] if th.get("events") else "",
    }


def detail(st: dict[str, Any], th: dict[str, Any]) -> dict[str, Any]:
    """The whole chain: one entry per message with who wrote it, what it asked, who had it after, and the full original text."""
    by_id = {m.get("id"): m for m in st.get("messages", [])}
    items = []
    for e in th.get("events", []):
        m = by_id.get(e.get("msg_id")) or {}
        items.append({
            **e, "subject": m.get("subject", ""), "channel": m.get("channel", th.get("channel", "")),
            "body": str(m.get("body", ""))[:6000], "sender_address": m.get("sender_address", ""),
        })
    return {**summary(th), "events": items}


def set_status(st: dict[str, Any], th: dict[str, Any], status: str, owner: str = "", note: str = "") -> None:
    """The owner corrects the chain by hand."""
    if status not in ("open", "waiting", "other", "handed_off", "resolved", "info"):
        return
    th["status"] = status
    th["owner_now"] = "me" if status == "open" else ("" if status in ("resolved", "info") else (owner or th.get("owner_now", "")))
    if note:
        th["note"] = note[:200]
    th["updated"], th["updated_ts"] = _now(), time.time()
    th["events"].append({"msg_id": None, "at": _now(), "from": "You", "kind": "manual", "action": note[:200], "text": "Marked by you", "handoff_to": owner,
                         "role": "", "status_after": status, "owner_after": th["owner_now"]})


def list_chains(st: dict[str, Any], status: str = "", limit: int = 60) -> list[dict[str, Any]]:
    out = []
    for th in store(st).values():
        if status == "active" and th.get("status") not in OPEN_STATES:
            continue
        if status and status != "active" and th.get("status") != status:
            continue
        if not th.get("events"):
            continue
        out.append(th)
    out.sort(key=lambda t: t.get("updated_ts", 0), reverse=True)
    return [summary(t) for t in out[:limit]]


def decorate(st: dict[str, Any], rows: list[dict[str, Any]]) -> list[dict[str, Any]]:
    """Adds the live chain state to message rows for the phone (copies; the stored rows are not changed)."""
    ths = store(st)
    out = []
    for r in rows:
        tid = r.get("thread_id")
        th = ths.get(tid) if tid else None
        if th and len(th.get("events", [])) >= 1:
            r = {**r, "thread_status": th["status"], "thread_owner": th.get("owner_now", ""), "thread_count": len(th["events"]), "thread_label": status_label(th), "thread_label_ar": status_label(th, True)}
        out.append(r)
    return out


def on_message_status(st: dict[str, Any], msg: dict[str, Any], new_status: str) -> None:
    """The owner marked a message replied / done: the chain follows."""
    th = store(st).get(msg.get("thread_id") or "")
    if not th or new_status not in ("replied", "done"):
        return
    who = re.sub(r"<[^>]+>", "", str(msg.get("sender_name", ""))).strip()
    if new_status == "replied" and th["status"] in ("open", "info"):
        record(st, th, {**msg, "sender_name": "You", "needs_summary": "You replied"}, kind="sent", owner_after=who)
    elif new_status == "done" and th["status"] != "resolved":
        record(st, th, {**msg, "sender_name": "You", "needs_summary": "You marked it done"}, kind="done")


_QUOTE_START = re.compile(
    r"(?im)^\s*(?:on .{5,120}wrote:|-{2,}\s*(?:original message|forwarded message)\s*-{2,}|_{5,}|from:\s.{3,80}\n\s*sent:|"
    r"في .{5,100}(?:كتب|كتبت)|-{2,}\s*(?:الرسالة الاصلية|رسالة محولة)\s*-{2,}|الرسالة الاصلية)"
)


def strip_quoted(text: str) -> str:
    """The new part of an e-mail: the reply history ("On Monday X wrote:", "-----Original Message-----", "> ..." lines) is cut off, so
    names and requests in OLD messages are not read as part of this one. Never returns an empty string for a non-empty input."""
    t = text or ""
    m = _QUOTE_START.search(t)
    new = t[:m.start()] if m else t
    new = "\n".join(ln for ln in new.splitlines() if not ln.lstrip().startswith(">"))
    new = new.strip()
    return new if len(new) >= 3 else t.strip()


def backfill(st: dict[str, Any], variants: set[str], limit: int = 400) -> int:
    """Groups messages stored before chains existed into conversations, with the rules only (no AI). Returns how many were added."""
    todo = [m for m in st.get("messages", []) if not m.get("thread_id") and m.get("addressed_to") not in (None, "")]
    todo.sort(key=lambda m: int(m.get("id", 0)))
    todo = todo[-limit:]
    added = 0
    for m in todo:
        try:
            ts = time.mktime(time.strptime(str(m.get("received_at", ""))[:19], "%Y-%m-%dT%H:%M:%S"))
        except ValueError:
            ts = time.time()
        chan = str(m.get("channel", ""))
        sname = str(m.get("sender_name", ""))
        th = find(st, chan=chan, sname=sname, saddr=str(m.get("sender_address", "")), subj=str(m.get("subject", "")), now=ts)
        if th is None:
            continue
        text = str(m.get("body", ""))
        to = str(m.get("addressed_to", ""))
        active = th.get("status") in OPEN_STATES
        handoff = handoff_target(text)
        mine = int(m.get("action_required") or 0) == 1
        if not mine and active and th["events"] and says_resolved(text) and len(text) < 600:
            kind, owner_after = "resolved", ""
        elif handoff:
            kind, owner_after = "handoff", handoff
        elif mine:
            kind, owner_after = "request", "me"
        elif to.startswith("other") and str(m.get("message_type", "")) in ("request", "question", "problem"):
            kind, owner_after = "request_other", to.partition(":")[2]
        elif m.get("action_owner") == "them":
            kind, owner_after = "promise", re.sub(r"<[^>]+>", "", sname).strip()
        else:
            kind, owner_after = "update", ""
        record(st, th, m, kind=kind, owner_after=owner_after, handoff_to=handoff, action=str(m.get("request_text", "")), variants=variants,
               mid_header=str(m.get("message_id_header", "")), now=ts)
        if m.get("status") == "replied" and th["status"] in ("open",):
            record(st, th, {**m, "sender_name": "You", "needs_summary": "You replied"}, kind="sent", owner_after=re.sub(r"<[^>]+>", "", sname).strip(), now=ts + 1)
        elif m.get("status") == "done" and th["status"] != "resolved":
            record(st, th, {**m, "sender_name": "You", "needs_summary": "You marked it done"}, kind="done", now=ts + 1)
        m["thread_id"] = th["id"]
        added += 1
    return added
