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
