"""Who is a message FOR? The owner, someone else, everyone, or nobody in particular (a group chat with no name in it).

Pure functions. Reads the e-mail To/Cc lines, a leading name ("Hi Khalid,", "يا خالد", "Sara, please..."), @mentions, and
group-chat context. Owner names are matched in both scripts (Ahmed = أحمد = Ahmad) so an Arabic message that greets the owner by
his Arabic name is recognised as his.
"""
from __future__ import annotations

import re
from typing import Any

import lexicon

# Spellings of the same first name. Folded with lexicon.norm() when the table is built.
_NAME_GROUPS = [
    "ahmed ahmad ahmet احمد", "mohammed muhammad mohamed mohammad mohamad محمد", "abdullah abdulla abdalla عبدالله عبد الله", "abdulrahman abdelrahman abd alrahman عبدالرحمن عبد الرحمن",
    "abdulaziz abdelaziz عبدالعزيز", "ali علي", "omar umar عمر", "othman osman uthman عثمان", "khalid khaled خالد", "fahad fahd فهد", "faisal faysal فيصل", "saud saoud سعود",
    "salman سلمان", "sultan سلطان", "turki تركي", "nasser nasir ناصر", "saad sad سعد", "saleh salih صالح", "hassan hasan حسن", "hussein hussain husain حسين", "ibrahim إبراهيم ابراهيم",
    "ismail ismael اسماعيل", "yusuf youssef yousef yousuf يوسف", "yaser yasser ياسر", "tariq tarek طارق", "waleed walid وليد", "majed majid ماجد", "mansour mansoor منصور", "mishari مشاري",
    "bandar بندر", "badr بدر", "nawaf نواف", "mazen مازن", "mahmoud mahmood محمود", "mustafa moustafa مصطفى", "kareem karim كريم", "samir sameer سمير", "sami سامي", "hamad حمد",
    "hamza حمزة", "hani hany هاني", "hisham هشام", "jamal gamal جمال", "jaber jabir جابر", "rashid rashed راشد", "rayan rayyan ريان", "zaid zayd زيد", "ziyad زياد", "adel عادل",
    "anas أنس انس", "ayman أيمن ايمن", "bilal بلال", "emad عماد", "fares faris فارس", "firas فراس", "ghazi غازي", "habib حبيب", "imad عماد", "issa isa عيسى", "lutfi لطفي", "maher ماهر",
    "marwan مروان", "nader nadir نادر", "nabil نبيل", "osama usama اسامة أسامة", "qasim قاسم", "ramy rami رامي", "sherif sharif شريف", "talal طلال", "thamer ثامر", "wael وائل",
    "fatima fatimah فاطمة", "aisha aysha عائشة", "mariam maryam مريم", "sara sarah سارة", "noura nora نورة", "norah نوره", "huda هدى", "layla laila ليلى", "amal أمل", "reem ريم",
    "lama لمى", "dana دانة", "hanan حنان", "hind هند", "jood جود", "lina لينا", "nada ندى", "rana رنا", "salma سلمى", "sultana سلطانة", "tahani تهاني", "wafa وفاء", "yasmin ياسمين",
    "zainab zaynab زينب", "abeer عبير", "afnan أفنان", "alanoud العنود", "haifa هيفاء", "maha مها", "muna منى", "najla نجلاء", "rawan روان", "shahd شهد", "suha سهى", "sumaya سمية",
]
_VARIANTS: dict[str, frozenset[str]] = {}
for _g in _NAME_GROUPS:
    _words = frozenset(lexicon.norm(w) for w in _g.split())
    for _w in _words:
        _VARIANTS[_w] = _words

_EVERYONE = {
    "all", "everyone", "everybody", "team", "guys", "folks", "colleagues", "friends", "gentlemen", "ladies", "sir", "madam", "madame", "sirs", "dear", "hi", "hello", "hey", "good", "morning", "evening",
    "الجميع", "جميعا", "الاخوه", "الاخوان", "الشباب", "الزملاء", "الاصدقاء", "الفريق", "السادة", "السادة الزملاء", "الاخوة", "اخواني", "احبابي", "يا جماعه", "جماعه", "ياشباب", "شباب", "اخوان", "زملاء",
}
_NOT_NAMES = {
    "thanks", "thank", "please", "sorry", "yes", "no", "ok", "okay", "note", "reminder", "update", "urgent", "fyi", "regards", "best", "dear", "the", "this", "that", "just", "also", "kindly",
    "السلام", "مرحبا", "اهلا", "صباح", "مساء", "شكرا", "تمام", "ممكن", "الله", "نعم", "لا", "حياك", "حياكم", "تذكير", "ملاحظه", "عاجل", "تحديث", "الرجاء", "ارجو", "مع", "هلا", "اسعد", "بارك",
}
_TITLES = r"(?:يا|اخ|اخي|اخوي|ابو|ابا|ام|استاذ|دكتور|د\.|م\.|مهندس|شيخ|الاخ|الاخت|الاستاذ|الدكتور|المهندس|سعاده|سعادة|حضره|حضرة|mr\.?|mrs\.?|ms\.?|dr\.?|eng\.?|engr\.?|prof\.?|sheikh)"
_ASK_AFTER_NAME = r"(?:please|pls|plz|can you|could you|would you|will you|kindly|need you|i need you|do you|are you|did you|have you|ممكن|لو سمحت|لو تكرمت|تقدر|تقدرين|تقدرون|ابغاك|ابيك|ارجوك|ارجو|لازم|وين|متى|شو|وش|ايش|هل|كيف|ما|هلا)"


def owner_variants(owner_name: str, aliases: list[str] | None = None) -> set[str]:
    """Every spelling the owner may be called by: each name part, its Arabic/English forms, and the saved aliases."""
    out: set[str] = set()
    parts = [p for p in re.split(r"[\s,]+", lexicon.norm(owner_name)) if len(p) >= 2]
    for a in aliases or []:
        parts += [p for p in re.split(r"[\s,]+", lexicon.norm(str(a))) if len(p) >= 2]
    for p in parts:
        if p in ("user", "mr", "mrs", "dr", "eng"):
            continue
        out.add(p)
        out |= _VARIANTS.get(p, frozenset())
    return {w for w in out if len(w) >= 2}


def _tokens(text: str) -> list[str]:
    return [t for t in re.split(r"[^\w؀-ۿ@]+", lexicon.norm(text)) if t]


def _mentions(text: str, variants: set[str], email: str, phone_tail: str) -> bool:
    t = lexicon.norm(text)
    if email and email.lower() in t:
        return True
    if phone_tail and re.sub(r"\D", "", t) and phone_tail in re.sub(r"\D", "", t):
        return True
    toks = {w.lstrip("@") for w in _tokens(t)}
    toks |= {w[1:] for w in toks if w.startswith("ال") and len(w) > 4}  # الاستاذ is a title; "الخالد" -> خالد
    # Arabic clitics: "لاحمد", "باحمد", "واحمد" (to/with/and Ahmed)
    extra = {w[1:] for w in toks if len(w) > 3 and w[0] in "لبوفك"}
    return bool((toks | extra) & variants)


def strip_group_prefix(text: str) -> tuple[str, str]:
    """"Khalid: please send it" in a group chat -> ("Khalid", "please send it"); the app builds this form for group messages."""
    m = re.match(r"^\s*([^:\n]{1,40}?):\s+(\S[\s\S]*)$", text)
    return (m.group(1).strip(), m.group(2)) if m else ("", text)


def _vocative(body: str) -> tuple[str, bool]:
    """The first name the message opens with, and whether it is clearly a name. ("", False) if none."""
    b = body.strip()
    b = re.sub(r"^[\W_]*(?:السلام عليكم(?: ورحمه الله(?: وبركاته)?)?|السلام عليكم ورحمة الله(?: وبركاته)?|السلام|مرحبا|اهلا|هلا|صباح الخير|مساء الخير|hi|hello|hey|dear|good (?:morning|evening|afternoon)|salam|salaam)[\s,،:\-–!.]*", "", b, flags=re.I)
    # "يا فهد ارسل..." / "ابو فهد ممكن" / "Dr. Mohammed": a title or يا before a name names the person, whatever follows.
    t = re.match(rf"^(?:يا\s+)?(?:{_TITLES}\s+)?([\u0600-\u06FFA-Za-z][\u0600-\u06FFA-Za-z\.'\-]{{1,19}})(?:\s+([\u0600-\u06FFA-Za-z][\u0600-\u06FFA-Za-z\.'\-]{{1,19}}))?", b, re.I)
    if t and re.match(rf"^(?:يا|{_TITLES})\s+", b, re.I):
        w1 = lexicon.norm(t.group(1))
        if w1 in ("ابو", "ام", "ابا") and t.group(2):
            w1 = f"{w1} {lexicon.norm(t.group(2))}"
        if w1 and w1 not in _NOT_NAMES and w1 not in _EVERYONE:
            return w1, True
    m = re.match(rf"^(?:{_TITLES}\s+)?(@?[A-Za-z؀-ۿ][A-Za-z؀-ۿ\.'\-]{{1,19}})(?:\s+([A-Za-z؀-ۿ][A-Za-z؀-ۿ\.'\-]{{1,19}}))?\s*([,،:\-–!]|\s+{_ASK_AFTER_NAME}\b|$)", b, re.I)
    if not m:
        return "", False
    first = m.group(1).lstrip("@")
    n = lexicon.norm(first)
    had_title = bool(re.match(rf"^{_TITLES}\s+", b, re.I))
    punct = bool(m.group(3)) and m.group(3)[0] in ",،:-–!"
    asked = bool(m.group(3)) and not punct and m.group(3) != ""
    if n in _NOT_NAMES or n in _EVERYONE:
        return ("", False) if n in _NOT_NAMES else (n, False)
    known = n in _VARIANTS
    latin_cap = first[:1].isupper() and first.isascii()
    if known or had_title or (latin_cap and (punct or asked)) or (m.group(0).startswith("@")):
        return n, True
    if punct and len(n) >= 3 and re.match(r"^[؀-ۿ]+$", first):  # Arabic word + comma: only when it is a known name or titled
        return n, False
    return "", False


def who_is_it_for(
    text: str,
    owner_name: str,
    owner_email: str = "",
    aliases: list[str] | None = None,
    phone: str = "",
    to_header: str = "",
    cc_header: str = "",
    is_group: bool = False,
) -> dict[str, Any]:
    """{"for": "me" | "other" | "everyone" | "group" | "unclear", "name": other person's name if known, "why": short reason}.

    - me: the owner is named, mentioned, or is the only direct recipient.
    - other: the message opens with someone else's name, or the owner is only Cc'd / not a recipient.
    - everyone: addressed to all/the team (the owner is part of it).
    - group: a group chat message that names nobody, so it is not clearly for the owner.
    - unclear: a private chat or mail with no addressing words (it is for the owner: he is the one who received it).
    """
    variants = owner_variants(owner_name, aliases)
    email = owner_email.strip().lower()
    phone_tail = re.sub(r"\D", "", phone)[-8:] if phone else ""
    has_identity = bool(variants or email)

    prefix, body = strip_group_prefix(text) if is_group else ("", text)

    # --- e-mail recipients
    if to_header.strip() and has_identity:
        in_to = _mentions(to_header, variants, email, phone_tail)
        in_cc = bool(cc_header.strip()) and _mentions(cc_header, variants, email, phone_tail)
        broadcast = "undisclosed" in to_header.lower()
        n_to = len([x for x in re.split(r"[;,]", to_header) if x.strip()])
        if not in_to and not broadcast and not _mentions(body, variants, email, phone_tail):
            return {"for": "other", "name": "", "why": "Cc only" if in_cc else "not in the To line"}
        if in_to and n_to <= 1:
            return {"for": "me", "name": "", "why": "only recipient"}

    named_me = _mentions(body, variants, email, phone_tail)
    voc, is_name = _vocative(body)
    if voc and voc in _EVERYONE:
        return {"for": "everyone", "name": "", "why": "addressed to everyone"}
    if re.match(r"^\W*(?:to all|dear all|hi all|hello all|all,|team,|everyone|everybody|guys|folks|الجميع|الاخوه|الاخوان|الشباب|الزملاء|جماعه|يا جماعه|يا شباب|السلام عليكم جميعا)", lexicon.norm(body), re.I) and not named_me:
        return {"for": "everyone", "name": "", "why": "addressed to everyone"}
    if voc and has_identity:
        if voc in variants or any(w in variants for w in voc.split()):
            return {"for": "me", "name": "", "why": "named in the greeting"}
        if is_name:
            return {"for": "other", "name": voc, "why": "greeting names someone else"}
    if named_me:
        return {"for": "me", "name": "", "why": "owner named in the text"}
    if re.search(r"@\w+", body) and not named_me:
        return {"for": "other", "name": "", "why": "mentions someone else"}
    if is_group:
        return {"for": "group", "name": prefix, "why": "group message that names nobody"}
    return {"for": "unclear", "name": "", "why": "private message, no name"}


# --------------------------------------------------------------------------- finer reading: role, assignees, mentions

_PUNCT = r"[,،:;\-–!?.\n•*]"
_TOK = re.compile(rf"@?[\w؀-ۿ'’]+|{_PUNCT}")
_MODAL_AFTER = {
    "please", "pls", "plz", "kindly", "to", "will", "should", "must", "can", "could", "would", "shall", "needs", "need", "needed", "is", "are", "has", "have", "had", "may", "might", "also",
    "ممكن", "لو", "ارجو", "يرجي", "لازم", "يجب", "تقدر", "ابغاك", "ابيك", "راح", "سوف", "بيقوم", "سيقوم", "عليك", "مطلوب", "المطلوب", "تولي", "يتولي", "يتابع", "بتابع", "بترسل", "يرسل", "يراجع", "يعتمد", "وين", "متي", "هل", "كيف",
}
_OBJECT_PREPS = {
    "to", "with", "from", "tell", "ask", "inform", "call", "contact", "cc", "ccd", "ccing", "bcc", "notify", "ping", "update", "told", "asked", "informed", "thank", "thanks", "including", "include", "attn", "regarding",
    "send", "give", "show", "forward", "copy", "loop", "looping", "add", "adding", "about", "for", "by", "and",
    "ل", "لل", "مع", "من", "الي", "عند", "قول", "بلغ", "ابلغ", "كلم", "اتصل", "تواصل", "عن", "سلم", "ارسل",
}
# "assigned to Ahmed", "action: Ahmed", "owner: Ahmed", "responsible: Ahmed" make the name the one who acts.
_ASSIGN_BEFORE = {"assigned", "assign", "owner", "responsible", "action", "actions", "attention", "pic", "lead", "handled", "mentor", "approver", "reviewer", "المسؤول", "مسؤول", "المكلف", "اسناد", "المسند"}
_STOP_AFTER_FIRST = _NOT_NAMES | _EVERYONE | {
    "can", "could", "would", "will", "should", "shall", "may", "must", "please", "pls", "kindly", "are", "is", "do", "did", "have", "has", "had", "thanks", "and", "the", "to", "for", "what", "when", "where",
    "how", "why", "need", "needs", "let", "send", "share", "check", "review", "approve", "sign", "call", "confirm", "update", "add", "ok", "from", "with", "about", "also", "has", "was", "were", "you", "your",
}


def _tokens_raw(text: str) -> list[str]:
    return _TOK.findall(text or "")


def _norm_tok(t: str) -> str:
    n = lexicon.norm(t).lstrip("@").strip("'’")
    return n


def _role_of(tokens: list[str], i: int) -> str:
    """"actor" when the name at tokens[i] is the one asked to act, "cc" when it is only copied, "object" when it is the target of
    someone else's action ("tell Ahmed", "send to Ahmed"), else "ambiguous"."""
    raw = tokens[i]
    prev = _norm_tok(tokens[i - 1]) if i > 0 else ""
    prev2 = _norm_tok(tokens[i - 2]) if i > 1 else ""
    nxt = _norm_tok(tokens[i + 1]) if i + 1 < len(tokens) else ""
    if raw.startswith("@"):
        return "actor"
    if prev in ("cc", "ccd", "ccing", "bcc") or (prev == ":" and prev2 in ("cc", "bcc")):
        return "cc"
    if prev in _ASSIGN_BEFORE or (prev in ("to", ":") and prev2 in _ASSIGN_BEFORE) or (prev in (":", "-", "–") and prev2 in _ASSIGN_BEFORE):
        return "actor"
    object_before = (prev in _OBJECT_PREPS or (len(prev) > 3 and prev[0] in "وف" and prev[1:] in _OBJECT_PREPS)) and prev != "and"
    if prev == "and" or prev == "و":  # "Khalid and Ahmed, please ..." / "Khalid, Ahmed to send"
        j = i - 2
        while j >= 0 and _norm_tok(tokens[j]) in (",", "،"):
            j -= 1
        object_before = False
    after_ask = nxt in _MODAL_AFTER or bool(re.fullmatch(_PUNCT, nxt or "x")) and nxt in (",", "،", ":", "-", "–")
    if after_ask and not object_before:
        return "actor"
    at_start = i == 0 or prev in (".", "\n", "!", "?", "•", "*", ";", ":")
    if at_start and nxt and not object_before:  # "Ahmed review the contract" / "احمد راجع العقد": a name opening a clause is who acts
        return "actor"
    return "object" if object_before else "ambiguous"


def owner_role(text: str, variants: set[str]) -> str:
    """How the owner appears in the text: "actor" (asked to act), "ambiguous", "cc", "object" (just referred to) or "" (absent)."""
    toks = _tokens_raw(text)
    best = ""
    rank = {"": 0, "object": 1, "cc": 2, "ambiguous": 3, "actor": 4}
    for i, t in enumerate(toks):
        n = _norm_tok(t)
        base = {n} | ({n[2:]} if n.startswith("ال") and len(n) > 4 else set()) | ({n[1:]} if len(n) > 3 and n[0] in "لبوفك" else set())
        if base & variants:
            r = _role_of(toks, i)
            if rank[r] > rank[best]:
                best = r
    return best


def other_actors(text: str, variants: set[str]) -> list[str]:
    """Names (not the owner) that the text asks to act: "Khalid, please...", "@Sara", "Ahmed to send", "Sara and Omar will...", "يا فهد ..."."""
    toks = _tokens_raw(text)
    out: list[str] = []
    for i, t in enumerate(toks):
        n = _norm_tok(t)
        if not n or len(n) < 2 or n in variants or n in _NOT_NAMES or n in _EVERYONE or n in _STOP_AFTER_FIRST or n in _ASSIGN_BEFORE:
            continue
        if i > 0 and _norm_tok(toks[i - 1]) in variants:  # the surname right after the owner's first name ("Ahmed Ali")
            continue
        latin_cap = t.lstrip("@")[:1].isupper() and t.lstrip("@").isascii() and len(n) >= 3
        known_ar = bool(re.match(r"^[؀-ۿ]+$", n)) and n in _VARIANTS
        if not (t.startswith("@") or latin_cap or known_ar):
            continue
        # a sentence-initial capitalised word is only a name when it is a known first name or has a name-like role after it
        if _role_of(toks, i) == "actor":
            name = t.lstrip("@")
            if name not in out:
                out.append(name)
    return out[:6]


def _lines_about(text: str, variants: set[str], names: list[str]) -> tuple[list[str], list[str]]:
    mine: list[str] = []
    theirs: list[str] = []
    for ln in re.split(r"(?<=[.!?؟])\s+|\n+", text or ""):
        s = ln.strip()
        if not s or len(s) < 4:
            continue
        toks = {_norm_tok(t) for t in _tokens_raw(s)}
        toks |= {x[1:] for x in toks if len(x) > 3 and x[0] in "لبوفك"}
        if toks & variants:
            mine.append(s[:220])
        elif any(lexicon.norm(n) in toks for n in names):
            theirs.append(s[:220])
    return mine[:3], theirs[:3]


def _other_surname(text: str, owner_name: str, variants: set[str]) -> str:
    """"Ahmed Ali" when the owner is "Ahmed Qanadeely": the same first name with another surname is another person."""
    parts = [p for p in re.split(r"\s+", owner_name.strip()) if p]
    if len(parts) < 2:
        return ""
    first = lexicon.norm(parts[0])
    own_rest = {lexicon.norm(p) for p in parts[1:]}
    fvars = _VARIANTS.get(first, frozenset({first}))
    for m in re.finditer(r"(?<![\w])(?=@?([A-Za-z][A-Za-z'\-]{1,19})\s+([A-Z][A-Za-z'\-]{2,19})\b)", text or ""):
        a, b = lexicon.norm(m.group(1)), lexicon.norm(m.group(2))
        if a in fvars and b not in own_rest and b not in _STOP_AFTER_FIRST and b not in variants:
            return f"{m.group(1)} {m.group(2)}"
    return ""


def analyze(
    text: str,
    owner_name: str,
    owner_email: str = "",
    aliases: list[str] | None = None,
    phone: str = "",
    to_header: str = "",
    cc_header: str = "",
    is_group: bool = False,
) -> dict[str, Any]:
    """who_is_it_for() plus the detail the Inbox shows and the AI is given:

    role      to | cc | list (not in To/Cc: distribution list or Bcc) | named | group | direct
    n_to      how many people are in the To line (e-mail)
    mentioned the owner is referred to but not asked to act ("tell Ahmed", "cc Ahmed")
    others    other people the text asks to act
    owner_lines / other_lines   the sentences about the owner / about others (so a long mail is read by line)
    for       "shared" is added: sent to several people and names none of them
    """
    base = who_is_it_for(text, owner_name, owner_email, aliases, phone, to_header, cc_header, is_group)
    variants = owner_variants(owner_name, aliases)
    email = owner_email.strip().lower()
    phone_tail = re.sub(r"\D", "", phone)[-8:] if phone else ""
    has_identity = bool(variants or email)
    prefix, body = strip_group_prefix(text) if is_group else ("", text)
    out: dict[str, Any] = dict(base)
    out.update(role="direct", n_to=0, mentioned=False, others=[], owner_lines=[], other_lines=[])
    role_in_text = owner_role(body, variants) if variants else ""
    others = other_actors(body, variants) if has_identity else []
    out["others"] = others
    out["owner_lines"], out["other_lines"] = _lines_about(body, variants, others)

    in_to = in_cc = False
    n_to = 0
    if to_header.strip() and has_identity:
        in_to = _mentions(to_header, variants, email, phone_tail)
        in_cc = bool(cc_header.strip()) and _mentions(cc_header, variants, email, phone_tail)
        n_to = len([x for x in re.split(r"[;,]", to_header) if x.strip()])
        out["n_to"] = n_to
        out["role"] = "to" if in_to else ("cc" if in_cc else "list")
    elif is_group:
        out["role"] = "group"

    # 1. a greeting names someone else, but the text also asks the owner to act ("Khalid, send X. Ahmed, approve Y.")
    if base["for"] == "other" and role_in_text == "actor":
        out.update({"for": "me", "name": "", "why": "also asked to act in the text" + (f" (with {', '.join(others)})" if others else "")})
        out["role"] = "named"
    # 2. the owner's name is only referred to ("tell Ahmed", "cc Ahmed") in a message that is not clearly his
    elif base["for"] == "me" and role_in_text in ("object", "cc") and base["why"] == "owner named in the text" and (is_group or n_to > 1 or (in_cc and not in_to)):
        out.update({"for": "group" if is_group else "other", "name": others[0] if others else "", "why": "mentions the owner without asking him to act", "mentioned": True})
    elif base["for"] == "me" and base["why"] in ("named in the greeting", "owner named in the text") and role_in_text == "actor":
        out["role"] = "named"
    # 3. the same first name with another surname is another person ("Ahmed Ali, please ...")
    if out["for"] == "me" and (is_group or n_to > 1) and base["why"] in ("named in the greeting", "owner named in the text"):
        diff = _other_surname(body, owner_name, variants)
        if diff and role_in_text != "actor" or (diff and re.match(rf"^\W*@?{re.escape(diff.split()[0])}\b", body, re.I)):
            out.update({"for": "other", "name": diff, "why": f"{diff} is another person with the same first name"})
    # 4. sent to several people and names none: it is shared, the ask may be for someone else
    if out["for"] == "unclear" and in_to and n_to > 1:
        out.update({"for": "shared", "why": f"sent to {n_to} people and names none of them"})
    if out["for"] == "other" and out["role"] == "list" and not out["why"].startswith("Cc"):
        out["why"] = "not in the To or Cc line (distribution list or Bcc)"
    if role_in_text in ("object", "cc"):
        out["mentioned"] = True
    return out
