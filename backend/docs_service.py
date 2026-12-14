"""Glue between the assistant/server and docgen: file links, listing, and the chat flow for "make / update a document"."""
from __future__ import annotations

import hashlib
import hmac
import re
import shutil
import time
import urllib.parse
from pathlib import Path
from typing import Any, Callable

import docgen
import docreader
import lexicon
import ocr

_LIBS: dict[str, docgen.Library] = {}
LINK_SECONDS = 600


def library(data_dir: Path) -> docgen.Library:
    key = str(data_dir)
    if key not in _LIBS:
        _LIBS[key] = docgen.Library(Path(data_dir) / "documents")
        ocr.configure(Path(data_dir))
    return _LIBS[key]


# ---- short-lived download links: the app asks (with its token) for a link, then opens it in the browser/downloader ----
def sign(token: str, doc_id: int | str, exp: int) -> str:
    return hmac.new(token.encode("utf-8"), f"{doc_id}.{exp}".encode("utf-8"), hashlib.sha256).hexdigest()[:40]


def link_path(token: str, doc_id: int | str, now: float | None = None) -> str:
    exp = int((now if now is not None else time.time()) + LINK_SECONDS)
    return f"/documents/{doc_id}/download?exp={exp}&sig={sign(token, doc_id, exp)}"


def verify(token: str, doc_id: str, query: str, now: float | None = None) -> bool:
    q = urllib.parse.parse_qs(query)
    try:
        exp = int((q.get("exp") or ["0"])[0])
    except ValueError:
        return False
    sig = (q.get("sig") or [""])[0]
    if exp < (now if now is not None else time.time()):
        return False
    return hmac.compare_digest(sig, sign(token, doc_id, exp))


def content_disposition(filename: str) -> str:
    ascii_name = re.sub(r"[^A-Za-z0-9._ -]", "_", filename)
    return f"attachment; filename=\"{ascii_name}\"; filename*=UTF-8''{urllib.parse.quote(filename)}"


def listing(lib: docgen.Library) -> dict[str, Any]:
    files = sorted(lib.list_files(), key=lambda i: i.get("updated", ""), reverse=True)
    return {"templates": lib.list_templates(), "files": files, "folder": str(lib.root)}


# ---- phone -> PC: a file sent from the phone is stored in files/; the same name again REPLACES it (old copy kept in versions/) ----
MAX_UPLOAD = 60 * 1024 * 1024
_MAGIC = {"pdf": (b"%PDF",), "docx": (b"PK",), "pptx": (b"PK",), "xlsx": (b"PK",), "png": (b"\x89PNG",), "jpg": (b"\xff\xd8",), "jpeg": (b"\xff\xd8",),
          "webp": (b"RIFF",), "bmp": (b"BM",), "tif": (b"II*\x00", b"MM\x00*"), "tiff": (b"II*\x00", b"MM\x00*")}


def _err(exc: Exception, ar: bool) -> str:
    return (getattr(exc, "ar", "") or str(exc)) if ar else str(exc)


def warm(path: Path) -> None:
    """After an upload: start OCR in the background so a scan is already read when the user asks about it."""
    def run() -> None:
        try:
            if path.suffix.lower() == ".pdf":
                docreader.extract(path, wait=0)
        except Exception:
            pass
    import threading
    threading.Thread(target=run, daemon=True).start()


def save_upload(lib: docgen.Library, filename: str, data: bytes) -> dict[str, Any]:
    stem, _, ext = (filename or "").rpartition(".")
    ext = ext.lower()
    if not stem:
        stem, ext = filename or "file", ""
    if ext not in docgen.READ_KINDS:
        raise docgen.DocError("Send a PDF, Word, PowerPoint, Excel, image, txt, md or csv file.", "أرسل ملف PDF أو Word أو PowerPoint أو Excel أو صورة أو نص.")
    if not data:
        raise docgen.DocError("The file is empty.", "الملف فارغ.")
    if len(data) > MAX_UPLOAD:
        raise docgen.DocError(f"The file is larger than {MAX_UPLOAD // (1024 * 1024)} MB.")
    magic = _MAGIC.get(ext)
    if magic and not data.startswith(magic):
        raise docgen.DocError(f"This does not look like a real .{ext} file.", f"هذا لا يبدو ملف .{ext} سليماً.")
    file = f"{docgen.safe_name(stem) or 'file'}.{ext}"
    path = lib.files / file
    old = lib.get(file)
    replaced = False
    if old and path.exists():
        shutil.copy2(path, lib.versions / f"{Path(file).stem}.v{old['version']}.{ext}")
        entry = dict(old)
        entry["version"] = int(old["version"]) + 1
        replaced = True
    else:
        entry = {"id": lib.new_id(), "file": file, "name": Path(file).stem, "kind": ext, "template": "", "version": 1,
                 "created": docgen._now(), "title": Path(file).stem}
    path.write_bytes(data)
    entry.update({"updated": docgen._now(), "source": "phone upload"})
    entry.pop("size", None)
    lib.put(entry)
    remember(entry)
    warm(path)
    out = dict(entry)
    out["replaced"] = replaced
    out["size"] = len(data)
    return out


# ---- chat flow -------------------------------------------------------------------------------------------------
_NEW_CUE = re.compile(r"\b(new|another|fresh|from scratch|separate)\b|" + lexicon.norm("(جديد|جديده|من الصفر|منفصل|ثاني|اخر)"), re.I)
_PROMPT_ONLY = re.compile(r"\b(prompt|prompts)\b|برومبت|بروبمت", re.I)
_LIST_CUE = re.compile(
    r"\b(list|show|what|which)\b[^.?!]{0,30}\b(templates?|my files|my documents|documents folder)\b|" + lexicon.norm("(قوالبي|القوالب|ملفاتي|مستنداتي)"),
    re.I,
)
def wants_listing(query: str) -> bool:
    return bool(_LIST_CUE.search(lexicon.norm(query)) or _LIST_CUE.search(query))


MARKER = "[[FILE|{id}|{file}|{kind}|{version}]]"


def _pick_template(lib: docgen.Library, query: str, kind: str) -> str:
    ql = query.lower()
    for t in lib.list_templates():  # a template the user dropped in, named in the request
        if t["kind"] == kind and not t["builtin"] and t["name"].lower() in ql:
            return t["name"]
    return docgen.template_from_text(query, kind)


# ---- "the file we are talking about": follow-ups such as "change the deadline in it" refer to the last file used -----
_LAST: dict[str, Any] = {"file": "", "t": 0.0}
LAST_SECONDS = 45 * 60


def remember(entry: dict[str, Any] | None) -> None:
    if entry:
        _LAST["file"], _LAST["t"] = entry["file"], time.time()


def last_entry(lib: docgen.Library) -> dict[str, Any] | None:
    if not _LAST["file"] or time.time() - float(_LAST["t"]) > LAST_SECONDS:
        return None
    return lib.get(_LAST["file"])


_SUM_CUE = re.compile(
    r"\b(summari[sz]e|summary|summarisation|sum up|tl;?dr|key points|main points|go through|read|review|brief me on|what(?:'s| is) in)\b|"
    + lexicon.norm("(لخص|لخصلي|تلخيص|ملخص|اقرا|اقرأ|راجع|ايش فيه|وش فيه|النقاط الرئيسيه)"),
    re.I,
)
_MAKE_CUE = re.compile(r"\b(make|create|write|draft|prepare|build|generate|compose)\b|" + lexicon.norm("(اكتب|اعمل|انشئ|جهز|حضر|صمم)"), re.I)
_REF = re.compile(
    r"\b(it|its|that|this|them|the file|the document|the doc|the deck|the sheet|the report|the contract|the pdf|the presentation|the letter|the memo)\b|"
    + lexicon.norm("(هذا|هذه|ذلك|الملف|المستند|العقد|التقرير|العرض|الجدول|فيه|منه|عنه)"),
    re.I,
)
_PART = re.compile(
    r"\b(row|rows|column|slide|slides|section|paragraph|clause|page|table|heading|title|date|deadline|amount|price|total|cell|sheet|bullet|line)\b|"
    + lexicon.norm("(صف|عمود|شريحه|الشرائح|قسم|فقره|بند|صفحه|جدول|عنوان|تاريخ|موعد|مبلغ|سعر|المجموع|خليه|ورقه|نقطه)"),
    re.I,
)
_QUESTION = re.compile(
    r"\?|؟|\b(what|which|when|where|who|how|does|do|is|are|can|list|show|tell|find)\b|" + lexicon.norm("(ماذا|ما |متى|اين|من |كم|هل|ايش|وش|كيف|اذكر|اعطني|وضح)"), re.I,
)
_FILEISH = re.compile(r"\b(pdf|file|document|doc|docx|word|excel|powerpoint|ppt|presentation|spreadsheet|contract|report)\b|" + lexicon.norm("(ملف|مستند|وثيقه|عقد|تقرير|عرض تقديمي|اكسل)"), re.I)
_LATEST = re.compile(r"\b(latest|last|newest|most recent|recent)\b|" + lexicon.norm("(اخر|الاخير|الاحدث|الجديد)"), re.I)


def relevant(query: str) -> bool:
    """Cheap pre-check: could this message be about reading a file, or a follow-up about the file we were just using?"""
    nq = lexicon.norm(query)
    if len(query) >= 600:
        return False
    fresh = bool(_LAST["file"]) and time.time() - float(_LAST["t"]) <= LAST_SECONDS
    return bool(_SUM_CUE.search(nq) or _SUM_CUE.search(query) or (fresh and _REF.search(nq)))


def _newest(lib: docgen.Library) -> dict[str, Any] | None:
    best, best_t = None, -1.0
    for i in lib.list_files():
        try:
            t = (lib.files / i["file"]).stat().st_mtime
        except OSError:
            continue
        if t > best_t:
            best, best_t = i, t
    return best


def _open_marker(entry: dict[str, Any]) -> str:
    return "\n" + MARKER.format(id=entry["id"], file=entry["file"], kind=entry["kind"], version=entry["version"])


def _read_reply(lib: docgen.Library, entry: dict[str, Any], query: str, summarize: bool, llm: Callable[..., str], ar: bool) -> dict[str, Any]:
    t0 = time.time()
    try:
        ex = docreader.extract(lib.files / entry["file"], wait=40)
        left = max(40, int(105 - (time.time() - t0)))  # the phone waits about two minutes in total
        if summarize:
            body = docreader.summarize(llm, ex, entry["file"], ar, budget_s=left)
        else:
            body = docreader.answer(llm, ex, entry["file"], query, ar)
    except docreader.Pending as pend:
        remember(entry)
        msg = (f"⏳ «{entry['file']}» ملف ممسوح ضوئياً. أقرأه الآن بالتعرف على النصوص (OCR): {pend.done} من {pend.total} صفحة. "
               "أكمل في الخلفية؛ اسألني مرة أخرى بعد قليل وسأجيبك عند اكتمال القراءة."
               if ar else
               f"⏳ “{entry['file']}” is a scan. I am reading it with OCR now: {pend.done} of {pend.total} pages done. "
               "I keep going in the background; ask me again in a minute and I will answer as soon as it is read.")
        return {"reply": msg, "entry": None, "existing": ""}
    except docreader.ReadError as exc:
        return {"reply": f"⚠️ {_err(exc, ar)}", "entry": None, "existing": ""}
    remember(entry)
    unit = "صفحة/شريحة" if ar else ("pages" if ex["kind"] == "pdf" else "slides/sheets")
    pages = f" · {ex['pages']} {unit}" if ex.get("pages") and ex["kind"] not in docreader.IMAGE_KINDS else ""
    can_edit = entry["kind"] in docgen.KINDS
    if ar:
        tail = "اسألني عن أي جزء منه" + (" أو قل لي ماذا أغيّر فيه وسأعدّله على الكمبيوتر." if can_edit else " (أقرأ هذا النوع من الملفات ولا أعدّله).")
    else:
        tail = "Ask me about any part of it" + (", or tell me what to change and I will edit it on the PC." if can_edit else " (I can read this kind of file but not edit it).")
    extra = ""
    if ex.get("ocr_pages"):
        extra += ("\nℹ️ قُرئ بالتعرف على النصوص (OCR) — تحقق من الأرقام المهمة." if ar else "\nℹ️ Read with OCR (Arabic + English): double-check important figures.")
    for note in ex.get("notes", []):
        extra += f"\nℹ️ {note}"
    return {"reply": f"📄 “{entry['file']}”{pages}\n\n{body}{extra}\n\n{tail}" + _open_marker(entry), "entry": None, "existing": ""}


def handle_chat(lib: docgen.Library, query: str, doc_kind: str, owner: str, llm: Callable[..., str], ar: bool) -> dict[str, Any] | None:
    """Returns {"reply": str, "entry": dict|None, "existing": str} when the request is about a file the PC can read, build or edit;
    None when the normal assistant should answer. `doc_kind` is the kind agent_tools already detected ("" if none).
    `llm(prompt, timeout_seconds)` calls the local model."""
    if _PROMPT_ONLY.search(query):
        return None  # they only want a paste-ready prompt for Claude / Gemini / ChatGPT
    nq = lexicon.norm(query)
    if wants_listing(query):
        info = listing(lib)
        tl = ", ".join(f"{t['name']}.{t['kind']}" for t in info["templates"]) or "-"
        fl = "\n".join(f"• {f['file']} (v{f['version']})" for f in info["files"][:15]) or ("لا توجد ملفات بعد" if ar else "No files yet")
        head = "القوالب" if ar else "Templates"
        files_h = "الملفات" if ar else "Files"
        return {"reply": f"{head}: {tl}\n\n{files_h}:\n{fl}\n\n📁 {info['folder']}", "entry": None, "existing": ""}

    llm1 = lambda p: llm(p, 80)  # noqa: E731  (docgen builds/edits with one model call)
    updating = docgen.wants_update(query)
    make = bool(_MAKE_CUE.search(nq)) and bool(doc_kind)
    recent = last_entry(lib)
    named = docgen.find_existing(lib, query, "") if len(query) < 600 else None  # any file type: a word like "contract" must not hide a PDF
    target = named
    if not target and _LATEST.search(nq) and _FILEISH.search(nq) and not make:
        target = _newest(lib)
    by_ref = False
    if not target and recent and _REF.search(nq) and not make:
        target, by_ref = recent, True

    # --- read / summarize / answer a question about a file --------------------------------------------------------------
    if len(query) < 600 and not make and not updating:
        if _SUM_CUE.search(nq) or _SUM_CUE.search(query):
            if target:
                return _read_reply(lib, target, query, True, llm, ar)
            if _FILEISH.search(nq):  # clearly about a file, but none matches the words: say where to put it
                files = ", ".join(f["file"] for f in lib.list_files()[:8]) or "-"
                return {"reply": (f"لم أجد ملفاً بهذا الاسم في {lib.files}.\nالملفات الموجودة: {files}" if ar else
                                  f"I could not find a file matching that in {lib.files}. Put the file there (PDF, Word, PowerPoint, Excel or text) and ask again.\nFiles I can see: {files}"),
                        "entry": None, "existing": ""}
        elif target and _QUESTION.search(nq) and (named or by_ref):
            return _read_reply(lib, target, query, False, llm, ar)

    # --- build or edit ----------------------------------------------------------------------------------------------
    kind = doc_kind if doc_kind in docgen.KINDS else (docgen.kind_from_text(query) if updating else "")
    existing = docgen.find_existing(lib, query, kind) if (updating or kind) else None
    if not existing and updating and not make and len(query) < 600:
        existing = docgen.find_existing(lib, query, "")  # a file of another type that the words name (e.g. a PDF): say so, do not edit something else
    if not existing and updating and recent and recent["kind"] in docgen.KINDS and (_REF.search(nq) or _PART.search(nq)) and not make \
            and (not docgen.kind_from_text(query) or docgen.kind_from_text(query) == recent["kind"]):
        existing = recent  # "change the deadline in it": the file we were just talking about
    if existing and not kind:
        kind = existing["kind"]
    if kind not in docgen.KINDS and not (existing and existing["kind"] not in docgen.KINDS):
        return None
    if existing and _NEW_CUE.search(query) and not updating:
        existing = None
    if updating and not existing:
        if not doc_kind:
            return None  # an "update ..." sentence that is not about a known file: let the normal assistant answer
        existing = None  # asked to make something and nothing matches: create it
    where = "backend\\data\\documents\\files"
    try:
        if existing:
            entry = docgen.update(lib, llm1, existing["id"], query)
            changes = "\n".join(f"• {c}" for c in entry.get("changes", [])[:10])
            if ar:
                reply = f"✅ حدّثت الملف «{entry['file']}» (النسخة {entry['version']}). النسخة السابقة محفوظة في مجلد versions.\n{changes}"
            else:
                reply = f"✅ Updated “{entry['file']}” in place (now v{entry['version']}; the previous copy is kept in versions).\n{changes}"
        else:
            template = _pick_template(lib, query, kind)
            entry = docgen.create(lib, llm1, kind, query, template, facts=f"Owner / sender name: {owner}" if owner else "")
            if ar:
                reply = f"✅ أنشأت «{entry['file']}» من القالب «{entry['template']}». الملف محفوظ على الكمبيوتر في {where}."
            else:
                reply = f"✅ Created “{entry['file']}” from the “{entry['template']}” template. It is saved on the PC in {where}."
            if not entry.get("used_ai"):
                reply += ("\n⚠️ الذكاء المحلي لم يرد فصنعت ملفاً أساسياً من نصّك فقط؛ شغّل Ollama ثم اطلب «حدّث الملف»."
                          if ar else
                          "\n⚠️ The local AI did not answer, so this is a basic file built from your words only. Start Ollama, then ask me to update it.")
        remember(entry)
        reply += ("\n\nاضغط «فتح» لتنزيله على الهاتف." if ar else "\n\nTap Open to download it to this phone.")
        reply += _open_marker(entry)
        return {"reply": reply, "entry": entry, "existing": existing["file"] if existing else ""}
    except docgen.DocError as exc:
        return {"reply": f"⚠️ {_err(exc, ar)}", "entry": None, "existing": existing["file"] if existing else ""}
