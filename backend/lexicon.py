"""Word banks that recognise what a message ASKS for: English, Modern Standard Arabic, Gulf/Saudi, Egyptian and Levantine
wording, and the Latin-letter Arabic people type on WhatsApp ("kalimni", "mawid").

Pure data + small functions (no I/O). Everything is matched on text folded by norm(): lower-case, no diacritics,
أإآ→ا, ى→ي, ة→ه, Arabic digits → 0-9, so a pattern must be written through rx() to fold the same way.

The banks answer "is something being asked, and what?". They never decide to act on their own: pc_server and
dialogue_intel combine them with the AI's reading, and a request is only recognised when the words really ask for it
(a request frame such as "please / can you / need / ابغى / لازم / ?" next to the topic), not on a topic word alone.
"""
from __future__ import annotations

import re
from typing import Any

_AR_FOLD = str.maketrans({"أ": "ا", "إ": "ا", "آ": "ا", "ى": "ي", "ة": "ه", "ؤ": "و", "ئ": "ي"})


def norm(text: str) -> str:
    t = (text or "").lower()
    t = re.sub(r"[ً-ٰٟـ]", "", t)  # tashkeel, tatweel
    t = t.translate(_AR_FOLD)
    t = t.translate(str.maketrans("٠١٢٣٤٥٦٧٨٩", "0123456789"))
    return re.sub(r"\s+", " ", t).strip()


def rx(pattern: str, flags: int = 0) -> "re.Pattern[str]":
    """Compiles a pattern whose Arabic letters are folded the same way norm() folds the text."""
    return re.compile(pattern.translate(_AR_FOLD), flags)


def is_arabic(text: str) -> bool:
    return bool(re.search(r"[؀-ۿ]", text or ""))


def _words(*items: str) -> "re.Pattern[str]":
    """Alternation of words/phrases (regex allowed), already folded."""
    return rx("|".join(items))


# --------------------------------------------------------------------------- urgency, incidents, deadlines

URGENT = _words(
    r"\burgent(ly)?\b", r"\basap\b", r"\bimmediately\b", r"\bemergency\b", r"\bright now\b", r"\bas soon as (possible|you can|u can)\b",
    r"\bat once\b", r"\bpriority\b", r"\btime[- ]sensitive\b", r"\bcritical\b", r"\bnow\b.{0,12}\bplease\b", r"\bhigh priority\b",
    r"\bcall me now\b", r"\bpls urgent\b", r"\bwithin the hour\b", r"\bbefore (noon|lunch|eod|end of day|close of business|cob)\b",
    r"طارئ", r"طارىء", r"فورا", r"حالا", r"مستعجل", r"ضروري جدا", r"بسرعه", r"باسرع وقت", r"باقرب وقت", r"بأقرب وقت", r"باقرب فرصه",
    r"في اسرع وقت", r"في اقرب وقت", r"الان\b.{0,10}\bلو سمحت", r"لا يحتمل التاخير", r"ما يتاخر", r"اهم شي", r"الحقني", r"الحق علي", r"لحقني",
    r"\b(3ajil|3agel|asra3|b2asra3|ba2rab wa2t)\b",
)
INCIDENT = _words(
    r"\boutage\b", r"\bserver (is )?down\b", r"\b(is|are|went) down\b", r"\bproduction down\b", r"\bdata loss\b", r"\bbreach(ed)?\b", r"\bhacked\b",
    r"\bfire\b", r"\baccident\b", r"\bhospital\b", r"\binjur(ed|y)\b", r"\bcritical failure\b", r"\bmalfunction\b", r"\bshut ?down\b", r"\btripped\b",
    r"\bleak(age|ing)?\b", r"\bpower (cut|failure|loss)\b", r"\bsafety (issue|incident)\b", r"\bemergency\b",
    r"عطل", r"حادث", r"حريق", r"اختراق", r"توقف النظام", r"اصابه", r"إصابة", r"تسرب", r"انقطاع (الكهرباء|التيار|الخدمه)", r"طارئ", r"السيستم واقف",
    r"النظام (واقف|معطل|طايح|ساقط)", r"السيرفر (واقف|طايح|ساقط)", r"مستشفي", r"سقط", r"انفجار", r"شب حريق",
)
DEADLINE = _words(
    r"\bby (today|tonight|tomorrow|eod|cob|end of (the )?(day|week|month)|monday|tuesday|wednesday|thursday|friday|saturday|sunday|noon|\d{1,2}(:\d{2})?\s*(am|pm)?)\b",
    r"\bdeadline\b", r"\bdue (today|tomorrow|on|by)\b", r"\bbefore (the )?(end of|close of|\d)", r"\bno later than\b", r"\bnot later than\b", r"\buntil (today|tomorrow|friday)\b",
    r"قبل (نهايه|اخر|الظهر|العصر|المغرب|الدوام|يوم)", r"اخر موعد", r"الموعد النهايي", r"بحد اقصي", r"لا يتجاوز", r"خلال (ساعه|ساعتين|يوم|يومين|اليوم|الاسبوع)", r"قبل بكره", r"قبل بكرا",
    r"مهلة", r"الاجل", r"آخر وقت",
)

# --------------------------------------------------------------------------- the frame of a request

# Words that turn a topic ("the contract") into a request ("please send the contract").
ASK_FRAME = _words(
    r"\bplease\b", r"\bpls\b", r"\bplz\b", r"\bkindly\b", r"\bcan (you|u)\b", r"\bcould (you|u)\b", r"\bwould (you|u)\b", r"\bwill (you|u)\b",
    r"\bneed(s)? (you|u|to|it|this|that|the|a|an|your)\b", r"\bi need\b", r"\bwe need\b", r"\bmust\b", r"\bhave to\b", r"\bshould\b", r"\brequire[sd]?\b",
    r"\blet me know\b", r"\bget back to me\b", r"\bdon'?t forget\b", r"\bremember to\b", r"\bmake sure\b", r"\bwant you to\b", r"\bwould like you\b",
    r"\bi'?d appreciate\b", r"\bwould appreciate\b", r"\bany update\b", r"\bany news\b", r"\bwhen (will|can|could)\b", r"\bhow soon\b", r"\bstatus of\b", r"\bfollow(ing)? up\b",
    r"\bwaiting (for|on)\b", r"\bawaiting\b", r"\bplease (advise|confirm|revert)\b", r"\brevert\b",
    r"ارجو", r"ارجوك", r"جيب ?لي", r"هات ?لي", r"احضر ?لي", r"اشتر[يى] ?لي", r"وصل ?لي", r"نرجو", r"يرجي", r"الرجاء", r"لو سمحت", r"لو تكرمت", r"تكرم", r"من فضلك", r"الله يعافيك", r"يعافيك", r"ياليت", r"يا ليت", r"ممكن", r"هل يمكن", r"هل تقدر", r"هل تستطيع",
    r"تقدر", r"تقدرون", r"تستطيع", r"يمكنك", r"يمكنكم", r"ابغي", r"ابغاك", r"ابيك", r"ابي ", r"ابا ", r"اريد", r"ودي", r"احتاج", r"نحتاج", r"بحاجه", r"مطلوب", r"لازم", r"ضروري", r"يجب", r"لا تنسي", r"لا تنسو", r"ما تنسي", r"تذكر",
    r"خلني اعرف", r"عطني خبر", r"اخبرني", r"افدني", r"افدنا", r"بلغني", r"بلغنا", r"نبي", r"نبغي", r"شو رايك", r"وش رايك", r"ايش رايك", r"منتظر", r"انتظر", r"بانتظار", r"ننتظر", r"متي تخلص",
    r"\b(3afak|law samaht|arju|lazem|mathoora)\b", r"؟|\?",
)
# Said about something already finished: a topic word is then information, not a request.
DONE = _words(
    r"\balready\b", r"\bhas been\b", r"\bhave been\b", r"\bwas (sent|paid|done|received|approved|signed)\b", r"\bwere (sent|paid|done|received)\b",
    r"\b(received|completed|done|finished|paid|sent|signed|approved|delivered|shipped|transferred)\b",
    r"\bthank(s| you)\b", r"\bno need\b", r"\bno worries\b", r"\bnot needed\b", r"\bnever ?mind\b", r"\bfyi\b", r"\bfor your (info|information|records|reference)\b",
    r"\bpayment (received|confirmed|successful)\b", r"\bsuccessfully\b",
    r"\bتم\b", r"\bتمت\b", r"\bتم (ال)?(ارسال|تحويل|سداد|دفع|استلام|اعتماد|توقيع)", r"استلمت", r"وصلني", r"وصلت (الحواله|الفلوس|المبلغ|الدفعه)", r"سددت", r"حولت", r"دفعت", r"ارسلت", r"خلصت", r"خلاص",
    r"شكرا", r"مشكور", r"يعطيك العافيه", r"ما يحتاج", r"لا داعي", r"لا حاجه", r"للعلم", r"للاطلاع", r"للمعلوميه", r"تمت العمليه", r"عمليه ناجحه",
)

# --------------------------------------------------------------------------- the kinds of request

_KIND_TOPICS: list[tuple[str, "re.Pattern[str]"]] = [
    ("payment", _words(
        r"\b(pay|paying|payment|transfer|wire|remit|settle|settlement|invoice|bill|outstanding|overdue|balance due|refund|deposit|instal?lment|fees?|dues?|top ?up|reimburse\w*)\b",
        r"\bsend (me |us )?(the )?(money|funds|amount|cash)\b", r"\bpay (me|us|him|her|them)\b",
        r"دفع", r"ادفع", r"ادفعي", r"سداد", r"سدد", r"حواله", r"تحويل", r"فاتوره", r"مبلغ", r"رسوم", r"مستحقات", r"دفعه", r"عربون", r"قسط", r"ايداع", r"استرداد", r"رجع (لي )?(الفلوس|المبلغ)", r"فلوسي", r"سلفه", r"اقساط",
        r"\b(fatoora|fatora|7awwil|hawil)\b",
    )),
    ("send_file", _words(
        r"\b(send|share|forward|email|e-?mail|mail|attach|upload|provide|submit|resend|re-send|drop|whatsapp|text) (me |us |it |them |over |a |an |the |your |that |this |those |all )*"
        r"(file|files|document|documents|doc|docs|report|pdf|photo|photos|picture|pictures|pic|pics|screenshot|video|link|details|detail|copy|copies|contract|invoice|quotation|quote|offer|cv|resume|id|certificate|list|schedule|slides|presentation|minutes|draft|proposal|sample|samples|specs?|drawings?|plan|data|info|information|number|address|email|price|prices|catalog(ue)?|brochure|receipt|statement|location|pin|account details|iban)\b",
        r"\bsend it (over|now|again|to me)\b", r"\bsend me\b", r"\bsend us\b", r"\bforward (it|this|that)\b", r"\bshare (it|this|that|with me)\b",
        r"(ارسل|ارسلي|ارسلو|ارسلوا|ابعث|ابعثلي|ابعثوا|شارك|شاركني|زودني|زودنا|زوّدني|وافني|وافونا|رسل|رسل لي|رسلي|عطني|اعطني|اعطيني|هات|ورسل|ورسلي|حط لي|نزل لي)\s+(?:\S+\s+){0,3}?"
        r"(ملف|الملف|ورقه|مستند|المستند|تقرير|التقرير|صوره|الصوره|صور|فيديو|رابط|الرابط|تفاصيل|التفاصيل|نسخه|عقد|العقد|فاتوره|الفاتوره|عرض سعر|سيره|السيره|شهاده|قايمه|القايمه|جدول|الجدول|ملخص|مسوده|عينه|اللوكيشن|لوكيشن|الموقع|موقعك|رقم|الرقم|العنوان|ايميل|الايميل|الاسعار|السعر|كتالوج|ايصال|الايصال|كشف|حساب|ايبان|الايبان|اوراق|الاوراق|بيانات|معلومات)",
        r"(ارسل|ارسلي|ابعث|ابعثلي|رسل لي|رسلي|وافني|زودني) لي", r"ارسلها لي", r"ارسله لي", r"ابعثها لي", r"ابعثه لي", r"\b(ersel|ebe3th|ab3ath)\b",
    )),
    ("approval", _words(
        r"\b(approve|approval|sign|signature|sign off|authori[sz]e|authori[sz]ation|countersign|endorse|accept|reject|green ?light|go ahead|ok it|your (decision|approval|consent|go-ahead|signoff))\b",
        r"\b(confirm|confirmation)\b", r"\bdecide\b", r"\bdecision\b",
        r"اعتماد", r"اعتمد", r"اعتمدو", r"وقع", r"وقعي", r"توقيع", r"وافق", r"موافقه", r"موافقتك", r"صادق", r"مصادقه", r"اجازه", r"اذن", r"قرر", r"قرارك", r"تأكيد", r"اكد", r"اكدلي", r"اكدوا", r"رد علي بالموافقه", r"سماح", r"تصريح",
    )),
    ("location", _words(
        r"\bwhere (are|r) (you|u)\b", r"\bwhere('s| is) (the|your) (location|place|office|address)\b", r"\b(share|send|drop) (me )?(your |the )?(live )?(location|pin)\b", r"\bwhat'?s your (location|address)\b",
        r"\bi'?m (outside|downstairs|at the door|at your door|at the gate|at reception|here|waiting outside|in front of)\b", r"\bi (have )?arrived\b", r"\bi'?m at\b.{0,30}\b(waiting|for you)\b", r"\bon my way\b", r"\bi'?m here\b",
        r"\bwaiting (for you )?(outside|downstairs|at the gate|at reception)\b", r"\bhow far are you\b", r"\bwhen will you (arrive|be here|get here)\b", r"\bwhat'?s your eta\b",
        r"وين انت", r"وينك", r"وين وصلت", r"فين انت", r"فينك", r"وش موقعك", r"ايش موقعك", r"ارسل (لي )?(الموقع|لوكيشن|موقعك)", r"لوكيشنك", r"شارك (لي )?(موقعك|الموقع)", r"انا (برا|بره|تحت|عند الباب|عند البوابه|عند الاستقبال|قدام)", r"وصلت\b", r"انا واصل", r"في الطريق", r"في الطريق اليك", r"كم باقي", r"متي توصل", r"متي بتوصل", r"كم تحتاج وقت",
        r"\b(wen|wein|weinak|wenak)\b",
    )),
    ("change", _words(
        r"\b(reschedul\w*|postpone\w*|move|push|shift|delay|change|swap)\b.{0,25}\b(meeting|appointment|call|booking|reservation|session|time|date|it|slot|visit)\b",
        r"\b(meeting|appointment|call|booking|reservation|session|slot|visit)\b.{0,25}\b(reschedul\w*|postpone\w*|moved|pushed|shifted|delayed|changed)\b",
        r"\bcancel(l?ed|l?ing)?\b.{0,25}\b(meeting|appointment|call|booking|reservation|order|session|visit|subscription)\b", r"\b(meeting|appointment|call|booking|reservation|order|session|visit)\b.{0,20}\bcancel",
        r"\bcan'?t make it\b", r"\bcannot make it\b", r"\bwon'?t be able to (make|attend|come|join)\b", r"\bunable to (attend|make|join|come)\b", r"\bcan'?t (attend|come|join)\b", r"\b(running|going to be) late\b", r"\bsomething (came up|has come up)\b", r"\bapologi[sz]e for (missing|not)\b", r"\bsorry,? (i )?can'?t\b",
        r"(اجل|ناجل|نأجل|نأجله|اجلنا|اجلو|تاجيل|اوجل|نوجل)", r"(غير|غيرنا|نغير|تغيير|بدل|نبدل|تبديل|نقل|ننقل|قدم|نقدم|اخر|ناخر|نأخر)\s+(?:\S+\s+){0,2}?(الموعد|الاجتماع|المقابله|الحجز|الجلسه|الزياره|الوقت|اللقاء)",
        r"(الغ[يا]|الغاء|نلغي|ابغي الغي|ابي الغي|بلغي|الغو)\s+(?:\S+\s+){0,2}?(الموعد|الاجتماع|المقابله|الحجز|الجلسه|الزياره|الطلب|اللقاء)", r"ما اقدر (احضر|اجي|اجيك|الحق|اوصل|اشارك)", r"ما راح (اقدر|اجي|احضر|الحق)", r"مااقدر", r"اعتذر عن (الحضور|الاجتماع|الموعد|المجي)", r"ظرف طارئ", r"طرا لي", r"جاني ظرف", r"جاتني ظروف", r"متاخر عليك", r"بتاخر", r"راح اتاخر", r"مو قادر احضر", r"ما اقدر اكمل",
    )),
    ("review", _words(
        r"\b(review|check|look at|take a look|have a look|go through|proofread|verify|validate|double[- ]check|give (me )?(your )?(feedback|thoughts|opinion|comments)|what do you think|your (thoughts|opinion|feedback|view)|any (comments|feedback|thoughts)|let me know what you think)\b",
        r"(راجع|راجعو|راجعي|شوف|شوفو|شوفي|تفضل بمراجعه|اطلع على|اطلع|دقق|تاكد|تأكد|تحقق|رايك|وش رايك|ايش رايك|شو رايك|عطني رايك|ابدي رايك|ملاحظاتك|ملاحظات|تعليقاتك|وش تشوف|ايش تشوف|تقييمك)",
    )),
    ("delivery", _words(
        r"\b(pick up|pickup|collect|deliver|delivery|drop off|drop it|ship|shipment|bring|bring me|grab|get me|buy|courier|pass by|stop by|swing by|come by)\b", r"\border (me|us|it|some|a|an)\b",
        r"(جيب|جيبلي|جيب لي|هات|هاتلي|احضر|احضرلي|اشتري|اشتري لي|اشتر|اطلب|اطلب لي|وصل|وصلني|وصلها|وصله|تسليم|استلم|استلام|مر علي|عدي علي|مر على|تعدي|طلب|توصيل|شحنه|الشحنه|المندوب)",
    )),
    ("join", _words(
        r"\b(join|connect to|dial in|log ?in to|hop on|jump on|get on)\b.{0,25}\b(call|meeting|zoom|teams|meet|webex|link|session|room|conference|webinar)\b", r"\b(zoom|teams|meet|webex) (link|call)\b",
        r"(انضم|ادخل|ادخلو|ادخلي|ادخل على|الحق|اتصل بالاجتماع)\s+(?:\S+\s+){0,3}?(الاجتماع|الاجتماعات|المكالمه|الكول|الرابط|زوم|تيمز|الجلسه|الغرفه|الميتنج)", r"(زوم|تيمز|ميتنج|ميت) (الان|حاليا|جاهز|بدا|بدأ)", r"\b(meeting|call) (is )?(starting|started|about to start|now)\b",
    )),
    ("reminder", _words(
        r"\bdon'?t forget\b", r"\bremember to\b", r"\bremind (me|you)\b", r"\bplease remember\b", r"\bmake sure (you|to|that)\b", r"\bkeep in mind\b", r"\bdon'?t miss\b",
        r"لا تنسي", r"لا تنسو", r"ما تنسي", r"ما تنسو", r"تذكر", r"تذكري", r"ذكرني", r"ذكرني بـ", r"خذ بالك", r"انتبه تنسي", r"لا يفوتك", r"لا تفوت", r"لا تنسا",
    )),
    ("info", _words(
        r"\b(what|when|where|who|which|how much|how many|how long|how do|how can|is there|are there|do you (know|have)|any idea|could you (tell|let)|can you (tell|let|advise|explain))\b.{0,80}(\?|؟)",
        r"(وش|ايش|شو|متي|وين|فين|مين|كم|كيف|هل|ليش|لماذا|ما هو|ما هي|ماهو|ماهي|تعرف|عندك|عندكم|في عندك|فيه عندك).{0,80}(؟|\?)",
        r"\bany (update|news|progress|status)\b", r"\bstatus (update|of)\b", r"\bupdate (me|us)\b", r"\bkeep me (posted|updated|in the loop)\b",
        r"(فيه جديد|في جديد|اي جديد|ايش صار|وش صار|شو صار|وش اخر|ايش اخر|اخر اخبار|ما فيه تحديث|حدثني|حدثنا|طمني|طمنا|طمنوني|ابغي اعرف|ابي اعرف|ابغى اعرف|خبرني|خبرنا|عطني خبر)",
    )),
]
_KIND_NEEDS_FRAME = {"payment", "send_file", "approval", "review", "delivery", "join", "info", "reminder"}  # topic alone is not a request
_KIND_LABELS = {
    "appointment": ("Meeting", "موعد"), "callback": ("Call back", "اتصال"), "change": ("Change / cancel", "تغيير / إلغاء"),
    "payment": ("Payment", "دفع"), "send_file": ("Send something", "إرسال"), "approval": ("Approval", "اعتماد"),
    "location": ("Location", "موقع"), "review": ("Review", "مراجعة"), "delivery": ("Errand", "توصيل"), "join": ("Join", "انضمام"),
    "reminder": ("Reminder", "تذكير"), "info": ("Question", "سؤال"),
}

# --- meeting / call-back requests (the dialogue and the triage both use these)
APPOINTMENT_FRAME = _words(
    r"\b(?:can|could|would|may|shall|should|do|will)\s+(?:we|i|you)\s+(?:\w+\s+){0,3}?(?:meet|see|visit|talk|speak|catch up|get together|sit down|discuss|connect|chat|schedule|book|arrange|fix)\b",
    r"\b(?:i|we)\s*(?:would|'d|d)?\s*(?:like|love|want|need|wanna|hope|wish)\s+(?:to\s+)?(?:\w+\s+){0,3}?(?:meet|see you|visit|come|an appointment|a meeting|appointment|a visit|to discuss|to catch up)\b",
    r"\b(?:need|want|request|requesting|looking for|seeking)\s+(?:an?\s+)?(?:appointment|meeting|slot|visit|session)\b",
    r"\b(?:book|schedule|arrange|fix|set|make|get|organi[sz]e)\s+(?:me\s+|us\s+)?(?:up\s+)?(?:an?|the|our)?\s*(?:\w+\s+){0,2}?(?:appointment|meeting|slot|visit|session)\b",
    r"\blet'?s\s+(?:\w+\s+)?(?:meet|catch up|get together|sit down|discuss|connect|sync|chat|talk)\b",
    r"\b(?:are|r)\s+you\s+(?:free|available|around|in)\b", r"\bwhen\s+(?:are|can|could|will)\s+you\s+(?:be\s+)?(?:free|available|in|around)\b",
    r"\bwhat\s+time\s+(?:are\s+you\s+free|can\s+(?:we|you|i)|works\s+for\s+you|suits\s+you|is\s+good\s+for\s+you)\b", r"\bwhen\s+works\s+for\s+you\b", r"\bwhat'?s\s+your\s+availability\b",
    r"\bany\s+(?:slot|time|availability)\b", r"\bavailable\s+(?:on|at|for|this|next|tomorrow|today)\b", r"\bdo you have (?:a |some |any )?(?:time|slot|availability|opening)\b",
    r"\bgot (?:a )?(?:minute|few minutes|moment|time)\b.{0,30}\b(?:meet|discuss|chat|catch up)\b", r"\b(?:swing|stop|drop|pop|come|pass) by\b", r"\bgrab (?:a )?(?:coffee|lunch|dinner|tea)\b",
    r"\b(?:touch base|sync up|catch up)\b.{0,20}\b(?:tomorrow|today|this week|next week|monday|tuesday|wednesday|thursday|sunday)\b",
    r"(?:ابغي|ابي|ابا|اريد|ودي|احتاج|اود|حابب|ابغاك|ابيك|بغيت|نبغي|نبي|بدي|عايز|عاوز|محتاج)\s+(?:\S+\s+){0,3}?(?:موعد|اشوفك|اقابلك|نلتقي|نتقابل|مقابله|احجز|حجز|زياره|اجيك|اجي لك|اجيلك|اشوفكم|اقابلكم|لقاء|اجتماع|جلسه|نتواعد|اتواعد|اسولف معك|اتكلم معك وجه لوجه)",
    r"(?:ممكن|هل يمكن|هل ممكن|تقدر|تسمح|يمكن|تقدرون|امكن|ينفع|يصلح|تسمحلي|تتسع)\s+(?:\S+\s+){0,3}?(?:نلتقي|نتقابل|اشوفك|اقابلك|موعد|احجز|نحجز|زيارتك|ازورك|اجيك|اجي|نجتمع|اجتماع|نتواعد|اتواعد|نشوف بعض|نشوفك|نشوفكم|اشوف بعض|نتلاقي|نتلاقا|نتشوف|نتزاور|نتغدي|نفطر|نتعشي|نشرب قهوه)",
    r"(?:حدد|حددلي|حدد لي|رتب|رتبلي|رتب لي|سوي|سويلي|سوي لي|اعطني|اعطيني|خذ|ضبط|ضبطلي|اعطنا|حدد لنا|رتب لنا)\s+(?:\S+\s+){0,2}?(?:موعد|اجتماع|مقابله|لقاء|وقت)",
    r"متي\s+(?:تكون|تبقي|راح تكون|بتكون|انت|يناسبك|تناسبك|تقدر|تقدرون|فاضي|متاح)", r"هل\s+(?:انت|حضرتك|حضرتكم)\s+(?:فاضي|متاح|موجود)", r"(?:انت|حضرتك)\s+(?:فاضي|متاح)", r"(?:فاضي|متاح)\s+(?:بكره|اليوم|الاسبوع|بعد)",
    r"(?:احجز|احجزلي|احجز لي|نحجز|احجزوا)\s+(?:\S+\s+){0,2}?(?:موعد|حجز|وقت)", r"عندك\s+(?:وقت|فرصه|مجال)", r"عندكم\s+(?:وقت|مواعيد|موعد)", r"وش رايك\s+(?:نتقابل|نلتقي|نجتمع)", r"وقتك\s+(?:متي|ايش|وش)", r"\b(?:mawid|maw3id|mow3id|maw3ed)\b",
)
CALLBACK_FRAME = _words(
    r"\b(call me( back)?|give me a (call|ring|buzz|shout)|ring me|phone me|buzz me|ping me|hit me up|please call|pls call|plz call|can you call|could you call|would you call|call me when|"
    r"need you to call|call (me |back )(when|as soon|asap|soon|later|tonight|tomorrow|now)|call back|get back to me by phone|get in touch|reach out to me|contact me|"
    r"call when (you are|you're) free|waiting for your call|expecting your call|need to (talk|speak)|can we (talk|speak)|could we (talk|speak)|let'?s (talk|speak)|have a (quick )?word|quick call|"
    r"give me a minute|free for a (call|chat)|available for a (call|chat)|call me on|try calling|try me|answer your phone|pick up (the|your) phone)\b",
    r"كلمني", r"كلمنا", r"كلميني", r"كلموني", r"اتصل بي", r"اتصل علي", r"اتصل فيني", r"اتصل بنا", r"اتصلوا بي", r"اتصل لي", r"اتصل عليا", r"رجع اتصال", r"ارجع اتصل", r"رد علي اتصال", r"رد علي المكالمه", r"عطني اتصال", r"عطني رنه", r"رن علي", r"رن لي", r"رنلي", r"رنه لي",
    r"ابغاك تتصل", r"ابيك تتصل", r"ابي اتصال", r"ابغي اتصال", r"ابغى اكلمك", r"ابي اكلمك", r"ابغي اكلمك", r"بغيت اكلمك", r"بغيت اتصل", r"ابغى احكي معك", r"ابي احكي معك", r"ابغى اتكلم معك", r"ابي اتكلم معك", r"نبغى نتكلم", r"خلنا نتكلم", r"ممكن نتكلم", r"نتكلم", r"نتحدث",
    r"تواصل معي", r"تواصل معنا", r"تواصلوا معنا", r"ضرب لي", r"ضرب علي", r"اتصل لما", r"بنتظر اتصالك", r"انتظر اتصالك", r"ننتظر اتصالك", r"كلمني لما", r"ابيك في مكالمه", r"محتاج مكالمه", r"عايز اكلمك", r"عاوز اكلمك", r"بدي احكيك", r"بدي كلمك", r"كلمني ضروري",
    r"\b(kalimni|kalemni|kalmni|klmni|ettasel|etasel|etesel bi|ta3al|ta3a|call ?me ya|rin?ni)\b",
)
CALLBACK_NEG = _words(
    r"don'?t call", r"do not call", r"no need to call", r"no need for a call", r"stop calling", r"please don'?t call", r"never call", r"without calling", r"instead of (a )?call", r"returning your call", r"i('| a)m returning", r"i called you", r"i tried calling", r"i'?ll call you", r"i will call you", r"i can call you",
    r"لا تتصل", r"ما تحتاج تتصل", r"لا داعي للاتصال", r"لا تتصلوا", r"رديت على اتصالك", r"اتصلت عليك", r"حاولت اتصل", r"راح اتصل", r"بتصل عليك", r"باتصل", r"ساتصل", r"سوف اتصل", r"ما ترد", r"ما تتصل",
)

# --------------------------------------------------------------------------- promises and replies

PROMISE = _words(
    r"\b(i will|i'll|ill|we will|we'll|i am going to|i'?m going to|i'?m gonna|will (send|get back|revert|call|share|update|check|confirm|forward|follow up|arrange|prepare|bring|do)|"
    r"working on it|on it|will let you know|will keep you posted|let me (check|see|find out|look into)|i'?ll (check|look into|get back|revert|sort|handle|take care|follow up)|leave it with me|consider it done|"
    r"give me (a|some) (minute|moment|time|day|hour)s?|bear with me|shortly|expect (it|my)|coming your way|in the pipeline|under process|being processed|in progress|will be (sent|ready|done|shared|delivered))\b",
    r"ساترك|سارسل|سأرسل|راح ارسل|بنرسل|سنرسل|بنرد|سنرد|راجع لك|سأعود|ساعود|سأتواصل|بتواصل معك|بخبرك|سأخبرك|سأتابع|ساتابع|راح اتابع|بتابع|ابشر|ابشرك|ابشري|خلها علي|خليها علي|علي الموضوع|على علمي|ثواني وارد|لحظه وارد|دقايق وارجع|بشوف وارد|بشوفها|بشوف لك|راح اشوف|بتاكد وارد|بتاكد|راح اتاكد|ساتاكد|قيد المراجعه|قيد التنفيذ|قيد الاجراء|تحت الاجراء|جاري العمل|جاري المتابعه|جاري التنفيذ|جاري العمل عليه|بنوافيك|سنوافيك|بوافيك|راح اوافيك|اوافيك|نوافيكم|بارجع لك|راح ارجع لك|ارجع لك|بنفيدك|راح افيدك|بفيدك|سنفيدكم|بكره ارسل|بكره بجيبه|بكره بارسل",
    r"\b(basheel|bashoof|abshir|ab4er|ana 3ala|3ala ra2si)\b",
)
ACK_ONLY = _words(
    r"^(ok|okay|k|kk|thanks|thank you|thx|ty|great|nice|cool|noted|got it|sure|fine|alright|perfect|good|done|will do|sounds good|👍|🙏|✅|👌)[.!\s]*$",
    r"^(تمام|اوكي|اوك|ok|شكرا|شكرا لك|مشكور|يعطيك العافيه|الله يعطيك العافيه|ممتاز|حاضر|ابشر|ماشي|زين|طيب|كويس|خلاص|تم|وصل|استلمت|مبارك|الله يبارك فيك|جزاك الله خير|بارك الله فيك|👍|🙏|✅|👌)[.!\s،]*$",
)

# --------------------------------------------------------------------------- when (day parts, prayer times, relative days)

# (first hour, last hour) a phrase points to. Prayer-relative phrases are approximate and only narrow the times offered.
DAYPARTS: list[tuple["re.Pattern[str]", tuple[int, int]]] = [
    (_words(r"\b(early morning|first thing)\b", r"الفجر", r"بعد الفجر", r"اول الصبح", r"من بدري", r"بدري"), (7, 10)),
    (_words(r"\b(in the )?morning\b", r"\bbefore (noon|lunch|dhuhr|zuhr)\b", r"الصبح", r"صباحا", r"في الصباح", r"صباح", r"الضحي", r"قبل الظهر", r"اول الدوام"), (9, 12)),
    (_words(r"\b(at )?(noon|midday|lunch ?time)\b", r"\bduring lunch\b", r"الظهر", r"وقت الظهر", r"الغداء", r"صلاه الظهر", r"بعد صلاه الظهر"), (12, 14)),
    (_words(r"\bafternoon\b", r"\bafter (lunch|dhuhr|zuhr|noon|asr)\b", r"\bbefore asr\b", r"بعد الظهر", r"بعد الغداء", r"العصر", r"بعد العصر", r"بعد صلاه العصر", r"قبل العصر", r"عصرا", r"عصرًا"), (13, 17)),
    (_words(r"\bevening\b", r"\bafter (work|maghrib|office hours)\b", r"المساء", r"مساء", r"العشيه", r"بعد المغرب", r"بعد صلاه المغرب", r"بعد الدوام", r"بعد الشغل", r"اخر النهار", r"مغرب"), (16, 20)),
    (_words(r"\b(tonight|night|late evening)\b", r"بعد العشاء", r"بعد صلاه العشاء", r"بالليل", r"الليل", r"الليله", r"ليلا"), (19, 22)),
]

_EN_NUM = {"one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "a": 1, "an": 1, "couple": 2, "few": 3}


_REMIND_HOUR = {(7, 10): 8, (9, 12): 9, (12, 14): 12, (13, 17): 15, (16, 20): 18, (19, 22): 21}


def daypart_hour(text: str) -> int | None:
    """One sensible hour for a reminder in a part of the day ("tomorrow morning" -> 9, "بعد العصر" -> 15, "after maghrib" -> 18)."""
    part = daypart(text)
    return _REMIND_HOUR.get(part) if part else None


def daypart(text: str) -> tuple[int, int] | None:
    """(first hour, last hour) of the part of the day a phrase points to ("tomorrow morning", "بعد العصر"), or None."""
    t = norm(text)
    for pattern, hours in DAYPARTS:
        if pattern.search(t):
            return hours
    return None


# --------------------------------------------------------------------------- the main entry points

def request_kinds(text: str, subject: str = "") -> list[str]:
    """Which kinds of request the words contain, most specific first. [] when nothing is asked (information, thanks, chat).

    A topic word alone ("invoice", "report") is not a request: it needs a request frame next to it (please, can you, need,
    ابغى, لازم, a question mark...), and a message that says it is already done ("payment received", "تم التحويل") is not one.
    """
    t = norm(f"{subject} {text}")
    if not t or ACK_ONLY.search(t):
        return []
    framed = bool(ASK_FRAME.search(t))
    done = bool(DONE.search(t))
    out: list[str] = []
    if APPOINTMENT_FRAME.search(t):
        out.append("appointment")
    if CALLBACK_FRAME.search(t) and not CALLBACK_NEG.search(t):
        out.append("callback")
    for kind, topic in _KIND_TOPICS:
        if not topic.search(t):
            continue
        if kind in _KIND_NEEDS_FRAME and not framed:
            continue
        if done and not re.search(r"\b(please|pls|kindly|can you|could you|need|must|when will|remind)\b|ارجو|يرجي|لو سمحت|لازم|ضروري|ممكن|تقدر|؟|\?", t):
            continue
        if kind == "change" or kind == "location":
            out.append(kind)
        else:
            out.append(kind)
    seen: list[str] = []
    for k in out:
        if k not in seen:
            seen.append(k)
    # a bare question is the weakest signal: drop it when something more specific was found
    if len(seen) > 1 and "info" in seen:
        seen.remove("info")
    return seen[:4]


def kind_label(kind: str, ar: bool = False) -> str:
    en, a = _KIND_LABELS.get(kind, (kind, kind))
    return a if ar else en


def is_urgent(text: str) -> bool:
    return bool(URGENT.search(norm(text)))


def is_incident(text: str) -> bool:
    return bool(INCIDENT.search(norm(text)))


def has_deadline(text: str) -> bool:
    return bool(DEADLINE.search(norm(text)))


def promises(text: str) -> bool:
    """The sender says they (or someone else) will do something: the owner is waiting on them."""
    return bool(PROMISE.search(norm(text)))


def relative_days(text: str, now: Any) -> int | None:
    """"in 3 days", "after two days", "بعد يومين", "بعد 3 ايام", "بعد اسبوع" -> number of days, else None."""
    t = norm(text)
    m = re.search(r"\b(?:in|after|within)\s+(\d{1,2}|one|two|three|four|five|six|seven|a|an|a couple of|a few)\s+(day|days|week|weeks)\b", t)
    if m:
        raw = m.group(1).replace("a couple of", "couple").replace("a few", "few")
        n = int(raw) if raw.isdigit() else _EN_NUM.get(raw, 0)
        return n * (7 if m.group(2).startswith("week") else 1) if n else None
    if re.search(r"بعد يومين", t):
        return 2
    m = re.search(r"بعد\s+(\d{1,2}|ثلاثه|اربعه|خمسه|ستا?|سته|سبعه)\s+(ايام|يوم)", t)
    if m:
        ar_n = {"ثلاثه": 3, "اربعه": 4, "خمسه": 5, "ست": 6, "سته": 6, "سبعه": 7}
        g = m.group(1)
        return int(g) if g.isdigit() else ar_n.get(g)
    if re.search(r"بعد اسبوع|بعد اسبوعين|\bin (a|one) week\b|\bin two weeks\b", t):
        return 14 if re.search(r"اسبوعين|two weeks", t) else 7
    return None


# =========================================================================== COMMANDS: what the owner says to Personaa
# Banks for agent_tools.detect_intents and the reminder command. They are added to the older banks (never replace them) and are
# matched on norm(text): Arabic is folded, so dialect spellings with ه/ي/ا match. Latin-letter Arabic is included for the
# commonest words. A command bank answers "what is the owner asking for?"; the topic words need the right shape (a question or
# an order), so "I read the weather report" or "she reminded me" does not trigger anything.

CMD_REMINDER = _words(
    r"\bremind me\b", r"\bset (a |an |me a |my )?(reminders?|alarms?|alerts?|timers?)\b", r"\b(add|create|make|put|schedule|save)( a| an| me a| me an)? (new )?(reminders?|alarms?|alerts?|to-?do)\b",
    r"\bdon'?t let me forget\b", r"\bmake sure i (remember|don'?t forget)\b", r"\b(notify|alert|ping|nudge|buzz|wake) me\b", r"\bgive me a (heads[- ]?up|nudge|reminder)\b", r"\bremember (for me|to tell me)\b", r"\bnote (it )?down\b.{0,20}\bremind",
    r"ذكرني", r"ذكريني", r"ذكروني", r"فكرني", r"فكريني", r"نبهني", r"نبهيني", r"نبهوني", r"نبهه لي", r"نبه لي", r"نبّهني",
    r"(اضف|اضيف|ضيف|ضف|حط|حطلي|حط لي|سوي|سويلي|سوي لي|اعمل|اعملي|اعمل لي|ضبط|اضبط|ضبطلي|اضبط لي|انشئ|سجل|سجلي|سجل لي|اكتب لي)\s+(?:\S+\s+){0,2}?(تذكير|تذكيرات|منبه|تنبيه|المنبه|التذكير|تنبيها|تذكيرا|ريمايندر|المنبّه)",
    r"(ابغي|ابي|ابا|اريد|ودي|نبغي|بدي|عايز|عاوز)\s+(?:\S+\s+){0,2}?(تذكير|منبه|تنبيه|احد يذكرني|تذكرني|تنبهني|تفكرني|ذكرني)", r"لا تخليني انسي", r"لا تنسيني", r"لا تخلي(ني)? انسي", r"ما ابغي انسي", r"خلني (اتذكر|ما انسي)", r"صحيني", r"صحني", r"ايقظني", r"اوقظني",
    r"\b(zakkirni|zakerni|fakkirni|nabbihni|nabihni)\b",
)
CMD_REMINDER_NEG = _words(
    r"\b(show|list|what|which|how many|any|delete|remove|cancel|clear|stop|turn off|disable|read|open|see|view|check)\b.{0,25}\b(reminders?|alarms?|alerts?)\b",
    r"\b(reminders?|alarms?)\b.{0,12}\b(list|today|tomorrow|do i have|are there)\b", r"\b(she|he|they|you|it) (reminded|remind(s|ed))\b", r"\bremind(s|ed) me of\b", r"\breminds me of\b",
    r"(اعرض|اعرضلي|اقرا|اقرأ|وريني|وش|ايش|شو|كم|هل عندي|الغ|الغي|احذف|امسح|شيل|وقف|اطفي|عطل|افتح).{0,20}(تذكير|تذكيرات|منبه|منبهات|تنبيهات)",
    r"(تذكيراتي|منبهاتي|تنبيهاتي)",
    r"(ما|لا|ولا|محد|احد ما|ما احد)\s+(ذكرني|نبهني|فكرني|ذكرتني|نبهتني)", r"\b(nobody|no ?one|didn'?t|did not|never)\b.{0,15}\b(remind|notify|alert)",
)

CMD_DATE = _words(
    r"\bwhat('?s| is) (the )?(date|time|day)( today| now)?[?.!\s]*$", r"\bwhat day (is it|is today)\b", r"\bwhat time is it\b", r"\bgot the time\b", r"\bis it (friday|jumu'?ah)\b", r"\bhow long (until|till|to) (midnight|noon)\b",
    r"كم الساعه", r"الساعه كم", r"الساعه الان", r"كم صارت الساعه", r"كم صار الوقت", r"الوقت كم", r"الوقت الان", r"كم التاريخ", r"وش التاريخ", r"ايش التاريخ", r"شو التاريخ", r"ما التاريخ", r"تاريخ اليوم", r"التاريخ الهجري", r"التاريخ اليوم", r"اي يوم اليوم", r"ايش اليوم", r"وش اليوم", r"شو اليوم", r"اليوم ايش", r"اليوم وش", r"اليوم كم", r"اي شهر",
    r"\b(el sa3a kam|elsa3a kam|kam el ?sa3a)\b",
)
CMD_BRIEF = _words(
    r"\b(briefing|brief me|catch me up|update me|fill me in|bring me up to speed|run (me )?through|recap|what did i miss|what have i missed|anything (new|important|urgent)|any news for me|what'?s (new|happening|up) (with|for) me|what'?s on (today|tomorrow|my plate)|what do i have (today|tomorrow|on|this week)|my (day|agenda|schedule|plan) (today|tomorrow|looks)|how'?s my (day|week|schedule)|what'?s next)\b",
    r"\bwhat('?s| is) on my (day|agenda|schedule|calendar|plate)\b", r"\bam i (free|busy)\b", r"\bdo i have (anything|any meetings|meetings|appointments)\b", r"\bwhat should i (do|focus on|handle)\b", r"\bstart my day\b",
    r"ملخص", r"لخص", r"خلاصه", r"موجز", r"احاطه", r"وش فاتني", r"ايش فاتني", r"شو فاتني", r"وش مفوتني", r"ايش مفوتني", r"شو فاتني", r"وش عندي", r"ايش عندي", r"شو عندي", r"ماذا عندي", r"وش جدولي", r"ايش جدولي", r"جدولي اليوم", r"جدولي بكره", r"برنامجي", r"وش برنامجي", r"ايش برنامجي", r"طمني", r"طمنيني", r"عطني نظره", r"اعطني نظره", r"كيف يومي", r"كيف جدول", r"وش في اليوم", r"ايش في اليوم", r"شو في اليوم", r"وش الجديد", r"ايش الجديد", r"شو الجديد", r"في جديد", r"فيه جديد", r"ايش صار", r"وش صار", r"وش المهم", r"ايش المهم", r"اهم شي اليوم", r"اهم الاشياء", r"هل انا فاضي", r"هل عندي (مواعيد|اجتماعات|شي)", r"هل في (مواعيد|اجتماعات)", r"عندي (مواعيد|اجتماعات)\s*(اليوم|بكره)?", r"ابدا يومي", r"ابدأ يومي", r"صباح الخير.*(ملخص|جدول)",
)
CMD_WEATHER = _words(
    r"\bwill it (rain|be (hot|cold|sunny|windy|humid|dusty|cloudy))\b", r"\bhow('?s| is) (the )?(weather|outside|it outside)\b", r"\bis it (hot|cold|raining|sunny|windy|humid|dusty|cloudy|freezing|nice) (out|outside|today|now|tonight|tomorrow)?\b", r"\bdo i need (a |an )?(jacket|coat|umbrella|sweater|sunscreen|mask)\b",
    r"\b(weather|forecast|temperature|temp|rain|rainy|showers?|storm|sandstorm|dust|fog|foggy|humidity|heat ?wave|cloudy|snow|thunder|flood|wind|windy|uv)\b",
    r"طقس", r"الجو", r"حراره", r"درجه الحراره", r"كم درجه", r"درجات", r"مطر", r"امطار", r"ممطر", r"تمطر", r"بتمطر", r"راح تمطر", r"يمطر", r"هل بتمطر", r"هل راح تمطر", r"رطوبه", r"غبار", r"عجاج", r"ترابيه", r"عاصفه", r"رياح", r"ضباب", r"سيول", r"مشمس", r"غيم", r"غائم", r"مظله", r"جاكيت", r"اخذ جاكيت", r"احتاج جاكيت", r"كيف الجو", r"وش الجو", r"ايش الجو", r"شو الجو", r"الجو كيف", r"الجو برا", r"الجو بره", r"الجو حلو", r"\b(el ?gaw|aljaw|el ?ta2s|taqs)\b",
)
CMD_PRAYER = _words(
    r"\b(prayer|prayers|salah|salat|namaz|fajr|dhuhr|zuhr|asr|maghrib|isha|adhan|azan|iqama|iqamah|tahajjud|witr|jumu'?ah|friday prayer|qibla|kibla)\b",
    r"صلاه", r"الصلاه", r"صلوات", r"اذان", r"الاذان", r"اقامه", r"الاقامه", r"فجر", r"الفجر", r"ظهر", r"الظهر", r"عصر", r"العصر", r"مغرب", r"المغرب", r"عشاء", r"العشاء", r"وقت الصلاه", r"اوقات الصلاه", r"مواقيت", r"كم باقي على (الاذان|الصلاه|الفجر|الظهر|العصر|المغرب|العشاء)", r"متي (الاذان|الفجر|الظهر|العصر|المغرب|العشاء|الجمعه)", r"تهجد", r"القبله", r"اتجاه القبله", r"خطبه الجمعه",
)
CMD_NEAR = _words(
    r"\b(near|nearby|nearest|closest|around here|around me|close by|close to me|in my area|walking distance|open now|open late|24 ?(hours|/7)|where('?s| is| can i find| do i find) (a|an|the|some))\b",
    r"\b(find|show|locate|look for|search for|get) (me )?(a|an|the|some|any)?\s*\w+(\s\w+)?\s+(near|nearby|around|close)\b",
    r"اقرب", r"قريب", r"قريبه", r"حولي", r"جنبي", r"بالقرب", r"بقربي", r"في منطقتي", r"قريب مني", r"قريب مني", r"مفتوح", r"مفتوحه", r"مفتوح الان", r"٢٤ ساعه", r"24 ساعه", r"وين (فيه|في|الاقي|القي|اقدر)", r"فين (فيه|في|الاقي)", r"اين", r"دلني", r"دليني", r"دور لي", r"دورلي", r"ابحث لي عن", r"ابحثلي عن", r"فيه (قريب|هنا|حولي)", r"في (قريب|هنا) ",
)
CMD_DIRECTIONS = _words(
    r"\b(directions?|route|routes|navigate|navigation|take me to|drive me to|get me to|how (do|can|would|should) i (get|go|drive|walk|reach|find my way|ride)|how to get|how far|how long (does it take|will it take|to get|to drive|to walk|from|to)|distance|travel time|eta|commute|traffic|fastest way|shortest way|best route|which way)\b",
    r"طريق", r"الطريق", r"كيف اروح", r"كيف اوصل", r"كيف اصل", r"كيف اطلع", r"كيف الطريق", r"وصلني", r"وصلني ل", r"خذني", r"ودني", r"وديني", r"روحني", r"ملاحه", r"اتجاهات", r"كم يبعد", r"كم تبعد", r"كم بعد", r"كم المسافه", r"المسافه", r"كم المشوار", r"المشوار", r"كم باخذ", r"كم ياخذ", r"كم يحتاج وقت", r"كم يستغرق", r"زحمه", r"الزحمه", r"ازدحام", r"اسرع طريق", r"اقصر طريق", r"افضل طريق", r"وين اروح",
)
CMD_WEB_EXPLICIT = _words(
    r"\b(search( for| up| the web| online)?|google( it| that| this)?|look ?(it |that |this )?up|look up|find out|find (info|information|details) (on|about)|check online|check the (web|internet|net)|browse|on the (web|internet|net)|online|research|dig up)\b",
    r"ابحث", r"ابحثلي", r"بحث", r"دورلي", r"دور لي", r"دوّر", r"شوفلي", r"شوف لي", r"شوف في النت", r"شوفلي في النت", r"قوقل", r"جوجل", r"قوقلها", r"فتش", r"فتشلي", r"على النت", r"في النت", r"من النت", r"على الانترنت", r"من الانترنت", r"في الانترنت", r"تحقق من النت", r"تاكد من النت", r"اعرف لي", r"ابي اعرف", r"ابغي اعرف", r"ابغى اعرف", r"تفاصيل عن", r"اخبار عن",
)
CMD_WEB_FRESH = _words(
    r"\b(latest|breaking|trending|news|headlines?|current(ly)?|today'?s|price of|how much (is|does|are|do)|exchange rate|stocks?|share price|gold price|oil price|bitcoin|score|scores|who won|standings|fixtures?|schedule of|released?|release date|when (is|does|did|will).{0,30}(release|launch|open|start|come out)|opening hours|working hours|open(s)? at|reviews?|is .{0,30} (open|closed|available|working|down))\b",
    r"اخبار", r"اخباره", r"الاخبار", r"احدث", r"سعر", r"اسعار", r"كم سعر", r"بكم", r"بكم سعر", r"كم يسوي", r"كم صار سعر", r"سعر الصرف", r"سعر الدولار", r"الدولار كم", r"الدولار", r"سعر الذهب", r"الذهب", r"سعر البترول", r"البترول", r"اسعار البنزين", r"البنزين", r"الاسهم", r"تاسي", r"سهم", r"مؤشر", r"بيتكوين", r"نتيجه", r"نتايج", r"نتيجه المباراه", r"مباراه", r"مباراة", r"مين فاز", r"من فاز", r"مين غلب", r"الترتيب", r"جدول المباريات", r"مواعيد المباريات", r"ساعات الدوام", r"ساعات العمل", r"اوقات الدوام", r"متي يفتح", r"متي يقفل", r"متي يفتحون", r"متي يقفلون", r"تقييم", r"تقييمات", r"مراجعات", 
)
CMD_SHOP = _words(
    r"\b(cheapest|cheaper|cheap|lowest price|best price|best deal|good deal|bargain|deals?|discounts?|coupons?|promo ?codes?|vouchers?on sale|clearance|compare (prices?|stores?)|price comparison|price check|worth (buying|it)|where (can|could|do|should|to) (i|we) (buy|get|find|order|purchase)|where to (buy|get|order)|looking (to buy|for a good)|want to buy|wanna buy|need to buy|thinking of buying|which (one )?(should i buy|is better to buy)|in stock|available (at|in|on)|affordable|budget|value for money|buy|purchase|order online|shop for|shopping for)\b",
    r"ارخص", r"الارخص", r"رخيص", r"ارخص سعر", r"افضل سعر", r"اقل سعر", r"اوفر", r"الاوفر", r"افضل عرض", r"عروض", r"تخفيض", r"تخفيضات", r"خصم", r"خصومات", r"كوبون", r"كود خصم", r"كود الخصم", r"اوكازيون", r"تصفيه", r"قارن", r"مقارنه", r"مقارنه الاسعار", r"وين اشتري", r"وين اجيب", r"وين الاقي", r"وين القي", r"وين ألقى", r"وين اطلب", r"فين اشتري", r"فين الاقي", r"اين اشتري", r"من وين اشتري", r"من وين اجيب", r"ابي اشتري", r"ابغي اشتري", r"ابغى اشتري", r"ابا اشتري", r"اريد شراء", r"ابي شراء", r"ابغي شراء", r"انوي اشتري", r"بشتري", r"ودي اشتري", r"اشتري", r"اشتر", r"شراء", r"للبيع", r"متوفر", r"متوفره", r"يستاهل", r"يستحق الشراء", r"ينفع اشتري", r"افضل .{0,20} للشراء", r"طلب اونلاين", r"اطلب اونلاين",
)
CMD_WHO = _words(
    r"\b(who (is|was|are|were|invented|discovered|founded|wrote|created|made)|what (is|are|was|were)|tell me (about|more about)|explain|define|definition of|meaning of|what does .{1,40} mean|history of|info on|information (on|about)|summari[sz]e (the )?(life|history) of|difference between)\b",
    r"من هو", r"من هي", r"من هم", r"مين هو", r"مين هي", r"مين هم", r"ما هو", r"ما هي", r"ما هم", r"ماهو", r"ماهي", r"وش هو", r"وش هي", r"ايش هو", r"ايش هي", r"شو هو", r"شو هي", r"وش معني", r"ايش معني", r"شو معني", r"ما معني", r"معني", r"وش يعني", r"ايش يعني", r"شو يعني", r"ماذا يعني", r"عرفني", r"عرفني ب", r"عرفني علي", r"اشرح", r"اشرحلي", r"اشرح لي", r"حدثني عن", r"احكيلي عن", r"قولي عن", r"قل لي عن", r"اخبرني عن", r"الفرق بين", r"وش الفرق", r"ايش الفرق", r"شو الفرق", r"نبذه عن", 
)
CMD_CREATE = _words(
    r"\b(make|create|write|draft|prepare|build|generate|design|produce|put together|compose|draw up|work up|whip up|knock out|turn .{1,40} into|convert|come up with|help me (write|make|create|draft|prepare|build))\b",
    r"اعمل", r"اعمل لي", r"اعملي", r"سوي", r"سوي لي", r"سويلي", r"اكتب", r"اكتب لي", r"اكتبلي", r"انشئ", r"انشي", r"جهز", r"جهز لي", r"جهزلي", r"حضر", r"حضر لي", r"حضرلي", r"صمم", r"صمم لي", r"ابني", r"ابن لي", r"اصنع", r"رتب لي", r"لخص لي", r"ساعدني (اكتب|اجهز|اسوي|اعمل|احضر)", r"ابغي (عرض|تقرير|ملف|جدول|خطاب|مذكره|رساله|ايميل|بوربوينت|اكسل)", r"ابي (عرض|تقرير|ملف|جدول|خطاب|مذكره|رساله|ايميل|بوربوينت|اكسل)", r"ابغى (عرض|تقرير|ملف|جدول|خطاب|مذكره|رساله|ايميل|بوربوينت|اكسل)", r"احتاج (عرض|تقرير|ملف|جدول|خطاب|مذكره|رساله|ايميل)",
)

CMD_PERSONAL = _words(
    r"رسايلي", r"رسائلي", r"ايميلاتي", r"ايميلي", r"بريدي", r"مواعيدي", r"موعدي", r"اجتماعاتي", r"ميتنجاتي", r"تذكيراتي", r"اهدافي", r"هدفي", r"جدولي", r"مكالماتي", r"اتصالاتي", r"المكالمات الفايته", r"المكالمات الفائته", r"اللي فاتتني", r"الفايته", r"الغير مقروءه", r"غير المقروءه", r"ما قريتها", r"مو مقروءه", r"رسايل جديده", r"رسائل جديده", r"عندي رسايل", r"وصلني شي", r"وصلتني", r"جاني شي", r"احد كلمني", r"احد اتصل", r"مين كلمني", r"مين اتصل", r"مين راسلني", r"وش وصلني",
    r"\b(my (day|week|plan|todo|to-?do|tasks?|notes?|calendar|diary|agenda|schedule|appointments?|meetings?|reminders?|goals?|calls?|texts?|whatsapp|inbox|unread)|who (called|messaged|texted|emailed|wrote)|did (anyone|someone) (call|text|message|email|write)|any (new )?(messages?|emails?|calls?|texts?)|missed (calls?|messages?))\b",
)

CMD_BANKS: dict[str, "re.Pattern[str]"] = {
    "reminder": CMD_REMINDER, "date": CMD_DATE, "brief": CMD_BRIEF, "weather": CMD_WEATHER, "prayer": CMD_PRAYER, "near": CMD_NEAR,
    "directions": CMD_DIRECTIONS, "web_explicit": CMD_WEB_EXPLICIT, "web_fresh": CMD_WEB_FRESH, "shop": CMD_SHOP, "who": CMD_WHO,
    "create": CMD_CREATE, "personal": CMD_PERSONAL,
}

# Extra place words for the categories agent_tools already knows (names stay the same, so nothing else changes).
CAT_EXTRA: dict[str, tuple[str, ...]] = {
    "restaurant": ("shawarma", "burger", "pizza", "grill", "buffet", "seafood", "kabsa", "mandi", "brunch", "takeaway", "take away", "food court", "diner", "bistro", "شاورما", "برجر", "بيتزا", "مشويات", "مندي", "كبسه", "كبسة", "بوفيه", "مطعم", "اكل", "اكلات", "فطور", "عشا", "سمك", "مأكولات", "ماكولات", "بروستد", "شيش", "فلافل", "فول", "كباب", "مضبي", "حنيذ", "مظبي"),
    "cafe": ("tea", "chai", "specialty coffee", "espresso", "latte", "bakery", "dessert", "ice cream", "donut", "pastry", "shisha", "كوفي", "كافي", "كافيه", "شاهي", "شاي", "قهوه مختصه", "محمصه", "مخبز", "حلى", "حلويات", "ايس كريم", "ايسكريم", "دونات", "معجنات", "شيشه", "كوفي شوب", "قهوة"),
    "pharmacy": ("medicine", "meds", "painkiller", "prescription", "drugs", "دواء", "دوا", "ادويه", "ادوية", "الدواء", "نهدي", "الدوا", "صيدليه", "فيتامين", "فيتامينات"),
    "hospital": ("urgent care", "dentist", "dental", "clinic", "laboratory", "x-ray", "ambulance", "medical center", "اسنان", "طبيب", "دكتور", "مستوصف", "مركز طبي", "اسعاف", "مختبر", "مستشفي", "عياده", "عيادة اسنان", "طوارئ", "مركز صحي", "مجمع طبي"),
    "atm": ("money exchange", "exchange office", "withdraw", "صرافه", "صراف الي", "ماكينه", "ماكينة سحب", "سحب", "تحويل فلوس", "بنك", "فرع بنك"),
    "fuel": ("ev charger", "charging station", "charger", "diesel", "petrol", "شحن كهربائي", "محطه شحن", "شاحن سيارات", "ديزل", "وقود", "بنزين", "محطه بنزين", "ساسكو", "ارامكو"),
    "supermarket": ("mart", "vegetables", "fruits", "butcher", "convenience store", "minimart", "بقاله", "دانوب", "بنده", "لولو", "هايبر", "خضار", "فواكه", "جزار", "ملحميه", "سوبر ماركت", "تموينات", "مركز تسوق"),
    "mosque": ("prayer room", "musalla", "friday prayer", "masjid", "مصلي", "مصلى", "مسجد", "جامع", "مسجد قريب"),
    "gym": ("workout", "fitness", "swimming", "crossfit", "yoga", "pilates", "boxing", "مسبح", "سباحه", "تمارين", "نادي رياضي", "يوغا", "جيم"),
    "park": ("playground", "beach", "corniche", "garden", "picnic", "zoo", "camp", "camping", "ملاعب", "كورنيش", "شاطئ", "شاطيء", "بحر", "حديقه حيوان", "حديقه", "نزهه", "مخيم", "كشته", "كشتة", "ممشي", "متنزه", "منتزه"),
    "hotel": ("resort", "chalet", "motel", "hostel", "airbnb", "accommodation", "apartment hotel", "شاليه", "استراحه", "منتجع", "شقق فندقيه", "نزل", "فندق", "شقه مفروشه"),
    "mall": ("souq", "souk", "boulevard", "outlet", "department store", "اسواق", "بوليفارد", "مجمع", "مول", "اوتليت", "مركز تجاري"),
    "school": ("nursery", "university", "college", "institute", "academy", "learning center", "جامعه", "معهد", "كليه", "روضه", "مدرسه", "اكاديميه", "مركز تدريب", "نادي تعليمي"),
    "salon": ("barbershop", "barber", "spa", "massage", "nails", "beauty", "haircut", "حلاق", "حلاقه", "صالون", "مشغل", "تجميل", "مساج", "سبا", "مانيكير", "كوافير", "كوافيره"),
    "car_service": ("tyre", "tire", "oil change", "garage", "car repair", "puncture", "car wash", "mechanic", "dealership", "بنشر", "تغيير زيت", "كراج", "سمكري", "كهربائي سيارات", "مغسله", "مغسلة", "وكاله", "ورشه", "ميكانيكي", "كفرات", "اطارات", "بطاريه", "تشليح", "فحص سياره"),
}


def cmd(name: str, text: str) -> bool:
    """True when `text` (any spelling) matches the named command bank."""
    bank = CMD_BANKS.get(name)
    return bool(bank and bank.search(norm(text)))


def is_reminder_command(text: str) -> bool:
    """The owner orders a reminder ("remind me…", "ذكرني…", "نبهني بعد ساعة"), not asks about the reminder list."""
    t = norm(text)
    return bool(CMD_REMINDER.search(t)) and not CMD_REMINDER_NEG.search(t)


def reminder_clock(text: str, now: Any) -> str | None:
    """HH:MM for a reminder when the words give no clock time: "in 20 minutes", "بعد ساعتين", "tomorrow morning", "بعد العصر"."""
    from datetime import timedelta
    t = norm(text)
    m = re.search(r"\b(?:in|after|within)\s+(\d{1,3}|an?|one|two|three|four|five|half an?)\s*(minutes?|mins?|hours?|hrs?|h)\b", t)
    if m:
        raw = m.group(1)
        n = 0.5 if raw.startswith("half") else (int(raw) if raw.isdigit() else _EN_NUM.get(raw, 1))
        mins = n * (60 if m.group(2).startswith(("h",)) else 1)
        return (now + timedelta(minutes=mins)).strftime("%H:%M")
    if re.search(r"\bin (an|one) hour\b|بعد ساعه\b", t):
        return (now + timedelta(hours=1)).strftime("%H:%M")
    if re.search(r"بعد ساعتين|\bin two hours\b", t):
        return (now + timedelta(hours=2)).strftime("%H:%M")
    if re.search(r"بعد نص ساعه|بعد نصف ساعه|\bin half an hour\b", t):
        return (now + timedelta(minutes=30)).strftime("%H:%M")
    m = re.search(r"بعد\s+(\d{1,3})\s*(دقيقه|دقايق|دقائق|دقيقة|دقيق|ساعه|ساعات|ساعة)", t)
    if m:
        n = int(m.group(1))
        return (now + timedelta(minutes=n * (60 if m.group(2).startswith("ساع") else 1))).strftime("%H:%M")
    if re.search(r"بعد (ربع ساعه)", t):
        return (now + timedelta(minutes=15)).strftime("%H:%M")
    h = daypart_hour(t)
    return f"{h:02d}:00" if h is not None else None
