"""Glue between the assistant/server and docgen: file links, listing, and the chat flow for "make / update a document"."""
from __future__ import annotations

import hashlib
import hmac
import json
import re
import shutil
import threading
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


_DEFAULT_SETTINGS = {"docs_dir": "", "drive_enabled": False, "drive_folder": "Personaa", "drive_folder_id": "", "web_images": True}


def settings(data_dir: Path) -> dict[str, Any]:
    try:
        raw = json.loads((Path(data_dir) / "documents_settings.json").read_text(encoding="utf-8"))
    except Exception:
        raw = {}
    out = dict(_DEFAULT_SETTINGS)
    out.update({k: raw[k] for k in _DEFAULT_SETTINGS if k in raw})
    out["drive_folder"] = str(out["drive_folder"] or "Personaa").strip()[:80] or "Personaa"
    return out


def set_settings(data_dir: Path, body: dict[str, Any]) -> dict[str, Any]:
    cur = settings(data_dir)
    if "docs_dir" in body:
        d = str(body.get("docs_dir") or "").strip().strip('"')
        if d:
            p = Path(d).expanduser()
            try:
                p.mkdir(parents=True, exist_ok=True)
                (p / ".personaa_write_test").write_text("ok")
                (p / ".personaa_write_test").unlink()
            except Exception as exc:
                raise docgen.DocError(f"I cannot write to that folder on the PC ({type(exc).__name__}). Use a folder that exists, e.g. D:\\Documents\\Personaa.",
                                      "لا أستطيع الكتابة في هذا المجلد على الكمبيوتر. استخدم مجلداً موجوداً.")
        cur["docs_dir"] = d
    if "drive_enabled" in body:
        cur["drive_enabled"] = bool(body.get("drive_enabled"))
    if "web_images" in body:
        cur["web_images"] = bool(body.get("web_images"))
    if "drive_folder" in body:
        name = re.sub(r'[\\/:*?"<>|]', " ", str(body.get("drive_folder") or "")).strip()[:80] or "Personaa"
        if name != cur["drive_folder"]:
            cur["drive_folder_id"] = ""
        cur["drive_folder"] = name
    (Path(data_dir) / "documents_settings.json").write_text(json.dumps(cur, ensure_ascii=False, indent=1), encoding="utf-8")
    _LIBS.clear()
    return cur


def library(data_dir: Path) -> docgen.Library:
    cfg = settings(data_dir)
    root = Path(cfg["docs_dir"]).expanduser() if cfg["docs_dir"] else Path(data_dir) / "documents"
    key = f"{data_dir}|{root}"
    if key not in _LIBS:
        try:
            lib = docgen.Library(root)
        except Exception:  # an unplugged / missing custom folder must not take the feature down
            root = Path(data_dir) / "documents"
            lib = docgen.Library(root)
        lib.data_dir = Path(data_dir)  # type: ignore[attr-defined]
        lib.web_images = bool(cfg.get("web_images", True))  # type: ignore[attr-defined]
        _LIBS[key] = lib
        ocr.configure(Path(data_dir))
    return _LIBS[key]


def drive_info(data_dir: Path) -> dict[str, Any]:
    import drive_sync

    return {**settings(data_dir), "drive": drive_sync.status(data_dir), "docs_dir_effective": str(library(data_dir).root)}


def drive_push(lib: docgen.Library, entry: dict[str, Any], ar: bool) -> str:
    """After a file is created/updated: copies it to the chosen Google Drive folder. Returns a line for the reply ('' when off)."""
    data_dir = getattr(lib, "data_dir", None)
    if not data_dir:
        return ""
    cfg = settings(data_dir)
    if not cfg["drive_enabled"]:
        return ""
    import drive_sync

    st = drive_sync.status(data_dir)
    if not st["connected"]:
        return ("\n☁️ Google Drive غير متصل بعد: افتح الإعدادات ‹ المستندات وDrive ثم اضغط اتصال." if ar else
                "\n☁️ Google Drive is not connected yet: open Settings > Documents & Drive and press Connect.")
    try:
        res = drive_sync.upload(data_dir, lib.files / entry["file"], cfg["drive_folder"], docgen.mime_for(entry["kind"]),
                                cfg.get("drive_folder_id", ""), str(entry.get("drive_id", "")))
    except Exception as exc:  # noqa: BLE001  never lose the file because Drive failed
        why = str(exc)[:140]
        return (f"\n☁️ تعذّر الحفظ في Google Drive: {why}" if ar else f"\n☁️ Could not save to Google Drive: {why}")
    if res["folder_id"] != cfg.get("drive_folder_id"):
        cfg["drive_folder_id"] = res["folder_id"]
        (Path(data_dir) / "documents_settings.json").write_text(json.dumps(cfg, ensure_ascii=False, indent=1), encoding="utf-8")
    entry["drive_id"], entry["drive_link"] = res["id"], res["link"]
    lib.put({k: v for k, v in entry.items() if k != "changes"})
    return (f"\n☁️ حُفظ في Google Drive ‹ {cfg['drive_folder']}: {res['link']}" if ar else
            f"\n☁️ Saved to Google Drive > {cfg['drive_folder']}: {res['link']}")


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
LLM_ERROR = ""  # why the last model call failed (set by pc_server)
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


# ---- big files are built in the background (outline first, then one small call per slide/section) --------------------------
# The phone reaches the PC through a tunnel that gives up after ~100 s, so a deck that needs minutes cannot be one request:
# the chat answers at once and "is it ready?" fetches the finished file.
_JOBS: dict[str, dict[str, Any]] = {}
_JOB_LOCK = threading.Lock()
JOB_KEEP_SECONDS = 3 * 3600
_READY = re.compile(lexicon.norm(r"\b(ready|done|finished|complete\w*|progress|status|how long|where is (it|the (file|deck|document|presentation)))\b|جاهز|خلص|انتهى|انتهيت|وين الملف|كم باقي|وصلت"))


def job_status_query(query: str) -> bool:
    """A short "is it ready?" style message while a background build exists (the server then routes it here)."""
    return bool(_JOBS) and len(query) < 90 and bool(_READY.search(lexicon.norm(query)))


def _call_llm(llm: Callable[..., str], p: str, timeout: int, js: bool, tier: str) -> str:
    for args in ((p, timeout, js, tier), (p, timeout, js), (p, timeout)):  # newest signature first; plain callables still work
        try:
            return llm(*args)
        except TypeError:
            continue
    return ""


def _created_text(entry: dict[str, Any], ar: bool) -> str:
    where = "backend\\data\\documents\\files"
    if ar:
        reply = f"✅ أنشأت «{entry['file']}» من القالب «{entry['template']}». الملف محفوظ على الكمبيوتر في {where}."
    else:
        reply = f"✅ Created “{entry['file']}” from the “{entry['template']}” template. It is saved on the PC in {where}."
    if not entry.get("used_ai"):
        why = LLM_ERROR
        if entry.get("ai_problem") == "badjson":
            reply += ("\n⚠️ ردّ الذكاء المحلي بصيغة لم أستطع استخدامها (حاولت مرتين) فصنعت ملفاً أساسياً من نصّك فقط؛ اطلب «حدّث الملف» بتفاصيل أكثر."
                      if ar else
                      "\n⚠️ The local AI answered, but not in a form I could use (I tried twice), so this is a basic file built from your words only. Ask me to update it with more detail.")
        else:
            reply += (f"\n⚠️ الذكاء المحلي لم يرد ({why or 'لا ردّ'}) فصنعت ملفاً أساسياً من نصّك فقط؛ ثم اطلب «حدّث الملف»."
                      if ar else
                      f"\n⚠️ The local AI did not answer ({why or 'no reply'}), so this is a basic file built from your words only. Then ask me to update it.")
    elif entry.get("incomplete"):
        names = ", ".join(entry["incomplete"][:6])
        reply += (f"\n⚠️ لم أستطع كتابة هذه الأجزاء بالكامل فتركت ملخصاً لها: {names}. اطلب «حدّث الملف» لتحسينها." if ar else
                  f"\n⚠️ I could not fully write: {names}. I left a short placeholder; ask me to update those parts.")
    return reply


def _start_job(lib: docgen.Library, kind: str, query: str, template: str, facts: str, bg_llm: Callable[..., str], ar: bool) -> dict[str, Any]:
    key = str(lib.root)
    n_items = docgen.estimate_items(kind, query)
    job: dict[str, Any] = {"state": "running", "done": 0, "total": n_items, "started": time.time(), "query": query[:80], "entry": None,
                           "reply": "", "error": "", "ar": ar, "kind": kind}
    with _JOB_LOCK:
        _JOBS[key] = job

    def progress(i: int, total: int) -> None:
        job["done"], job["total"] = i, total

    def run() -> None:
        try:
            entry = docgen.create(lib, lambda p: _call_llm(bg_llm, p, 150, True, "large"), kind, query, template, facts=facts, staged=True, progress=progress)
            remember(entry)
            job["reply"] = _created_text(entry, ar) + drive_push(lib, entry, ar) + ("\n\nاضغط «فتح» لتنزيله على الهاتف." if ar else "\n\nTap Open to download it to this phone.") + _open_marker(entry)
            job["entry"], job["state"] = entry, "done"
        except docgen.DocError as exc:
            job["error"], job["state"] = _err(exc, ar), "error"
        except Exception as exc:  # noqa: BLE001
            job["error"], job["state"] = f"{type(exc).__name__}: {str(exc)[:160]}", "error"

    threading.Thread(target=run, daemon=True, name="doc-build").start()
    minutes = max(1, round(n_items * 14 / 60))
    what = query.strip().splitlines()[0][:70]
    return {"reply": (f"⏳ أبني «{what}» على مراحل (مخطط ثم كل شريحة/قسم) بالنموذج المحلي الأكبر، نحو {minutes} دقيقة. اسألني «هل هو جاهز؟» بعد قليل وسأرسله هنا." if ar else
                      f"⏳ Building “{what}” in stages (outline first, then each slide/section) with the larger local model, about {minutes} min. Ask me “is it ready?” in a moment and I'll send it here."),
            "entry": None, "existing": ""}


def _job_reply(lib: docgen.Library, ar: bool) -> dict[str, Any] | None:
    with _JOB_LOCK:
        job = _JOBS.get(str(lib.root))
    if not job or time.time() - float(job["started"]) > JOB_KEEP_SECONDS:
        return None
    if job["state"] == "running":
        done, total = int(job["done"]), max(int(job["total"]), 1)
        return {"reply": (f"⏳ ما زلت أبني الملف: {done} من {total} أجزاء جاهزة. اسألني مرة أخرى بعد قليل." if ar else
                          f"⏳ Still building: {done} of {total} parts written. Ask me again in a moment."), "entry": None, "existing": ""}
    job["seen"] = True  # the person has been told, so the phone does not notify about it
    if job["state"] == "error":
        return {"reply": f"⚠️ {job['error']}", "entry": None, "existing": ""}
    return {"reply": job["reply"], "entry": job["entry"], "existing": ""}


def job_notice(lib: docgen.Library) -> dict[str, Any]:
    """The latest background build for the phone's "your document is ready" notification: {"job": null} or
    {"job": {"id", "state": running|done|error, "name", "file", "done", "total"}}."""
    with _JOB_LOCK:
        job = _JOBS.get(str(lib.root))
    if not job or time.time() - float(job["started"]) > JOB_KEEP_SECONDS:
        return {"job": None}
    ent = job.get("entry") or {}
    return {"job": {"id": str(int(float(job["started"]))), "state": job["state"], "name": str(job["query"])[:80],
                    "file": ent.get("file", ""), "fetched": bool(job.get("seen")), "done": int(job["done"]), "total": int(job["total"]), "error": str(job.get("error", ""))[:160]}}


def handle_chat(lib: docgen.Library, query: str, doc_kind: str, owner: str, llm: Callable[..., str], ar: bool,
                bg_llm: Callable[..., str] | None = None) -> dict[str, Any] | None:
    """Returns {"reply": str, "entry": dict|None, "existing": str} when the request is about a file the PC can read, build or edit;
    None when the normal assistant should answer. `doc_kind` is the kind agent_tools already detected ("" if none).
    `llm(prompt, timeout_seconds)` calls the local model."""
    if _PROMPT_ONLY.search(query):
        return None  # they only want a paste-ready prompt for Claude / Gemini / ChatGPT
    nq = lexicon.norm(query)
    if len(query) < 90 and _READY.search(nq) and str(lib.root) in _JOBS and not wants_listing(query):
        jr = _job_reply(lib, ar)
        if jr is not None:
            return jr
    if wants_listing(query):
        info = listing(lib)
        tl = ", ".join(f"{t['name']}.{t['kind']}" for t in info["templates"]) or "-"
        fl = "\n".join(f"• {f['file']} (v{f['version']})" for f in info["files"][:15]) or ("لا توجد ملفات بعد" if ar else "No files yet")
        head = "القوالب" if ar else "Templates"
        files_h = "الملفات" if ar else "Files"
        themes = ", ".join(docgen.docstyle.THEMES)
        th_h = "الأنماط" if ar else "Themes (say e.g. \"dark theme\" or \"green\")"
        return {"reply": f"{head}: {tl}\n\n{th_h}: {themes}\n\n{files_h}:\n{fl}\n\n📁 {info['folder']}", "entry": None, "existing": ""}

    t_end = time.time() + 88  # the phone's tunnel gives up after ~100 s: one request never plans for longer than this

    def mk_llm(tier: str) -> Callable[[str], str]:
        def one(p: str) -> str:  # docgen builds/edits with a model call; JSON mode keeps the answer parseable
            left = t_end - time.time()
            if left < 12:
                return ""
            return _call_llm(llm, p, int(min(90, left)), True, tier)
        return one
    llm1 = mk_llm("auto")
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
        elif target and _QUESTION.search(nq) and (named or by_ref) and not (len(query) < 90 and _READY.search(nq)):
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
            facts_ = f"Owner / sender name: {owner}" if owner else ""
            big = docgen.is_big(kind, template, query, facts_)
            if big and bg_llm is not None and kind in ("pptx", "docx"):
                with _JOB_LOCK:
                    running = _JOBS.get(str(lib.root))
                if running and running["state"] == "running":
                    return _job_reply(lib, ar)
                return _start_job(lib, kind, query, template, facts_, bg_llm, ar)
            entry = docgen.create(lib, mk_llm("large" if big else "small"), kind, query, template, facts=facts_)
            reply = _created_text(entry, ar)
        remember(entry)
        reply += drive_push(lib, entry, ar)
        reply += ("\n\nاضغط «فتح» لتنزيله على الهاتف." if ar else "\n\nTap Open to download it to this phone.")
        reply += _open_marker(entry)
        return {"reply": reply, "entry": entry, "existing": existing["file"] if existing else ""}
    except docgen.DocError as exc:
        return {"reply": f"⚠️ {_err(exc, ar)}", "entry": None, "existing": existing["file"] if existing else ""}
