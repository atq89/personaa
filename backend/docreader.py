"""Reads PDF, Word, PowerPoint, Excel and text files on the PC and summarizes them / answers questions about them with the local AI.

Nothing leaves the PC: text is extracted here and only sent to the local Ollama model. The language model is passed in as
`llm(prompt, timeout_seconds) -> str`, so this module is testable alone. Long files are summarized in stages, inside a time budget
(the phone waits for the answer), and the reply says which part was covered.
"""
from __future__ import annotations

import re
import time
import unicodedata
from pathlib import Path
from typing import Any, Callable

import lexicon
import ocr

LLM = Callable[[str, int], str]
IMAGE_KINDS = ("png", "jpg", "jpeg", "webp", "bmp", "tif", "tiff")
READ_KINDS = ("pdf", "docx", "pptx", "xlsx", "txt", "md", "csv") + IMAGE_KINDS
MAX_CHARS = 120_000
CHUNK = 5500
SINGLE = 6500
MAX_OCR_PAGES = 80
_RX_AR = re.compile(r"[\u0600-\u06FF]")
_RX_PRESENTATION = re.compile(r"[\uFB50-\uFDFF\uFE70-\uFEFF]")


class ReadError(Exception):
    """A plain-language problem; `ar` is the same message in Arabic when there is one."""

    def __init__(self, msg: str, ar: str = "") -> None:
        super().__init__(msg)
        self.ar = ar


class Pending(Exception):
    """A scan is still being read by OCR in the background."""

    def __init__(self, done: int, total: int) -> None:
        super().__init__(f"OCR {done}/{total}")
        self.done, self.total = done, total


OCR_HELP_EN = ("This file is a scan or an image, so it needs text recognition (OCR), and Tesseract is not installed on the PC. "
               "Install it once with:  winget install --id UB-Mannheim.TesseractOCR -e   then restart the server. Arabic and English language data download automatically.")
OCR_HELP_AR = ("هذا الملف صورة أو مسح ضوئي ويحتاج إلى التعرف على النصوص (OCR)، وبرنامج Tesseract غير مثبت على الكمبيوتر. "
               "ثبّته مرة واحدة بالأمر:  winget install --id UB-Mannheim.TesseractOCR -e  ثم أعد تشغيل الخادم. بيانات اللغتين العربية والإنجليزية تُنزَّل تلقائياً.")


def _need(pkg: str, module: str) -> Any:
    try:
        return __import__(module, fromlist=["*"])
    except ImportError as exc:
        raise ReadError(f"{pkg} is not installed on the PC. Run: pip install {pkg}",
                        f"المكتبة {pkg} غير مثبتة على الكمبيوتر. شغّل: pip install {pkg}") from exc


def _clean(text: str) -> str:
    """Folds Arabic presentation forms and ligatures to normal letters; tidies spaces."""
    if _RX_PRESENTATION.search(text) or "\ufb01" in text or "\ufb02" in text:
        text = unicodedata.normalize("NFKC", text)
    text = re.sub("[\u200e\u200f\u202a-\u202e\u2066-\u2069]", "", text)  # invisible direction marks
    text = text.replace("\r\n", "\n").replace("\r", "\n")
    return re.sub(r"[ \t]+", " ", text).strip()


def _pdf_text_pages(path: Path) -> list[str]:
    """Embedded text per page. pdfium first (reads Arabic better); pypdf when pdfium is not installed."""
    try:
        import pypdfium2 as pdfium  # type: ignore
    except ImportError:
        pdfium = None
    if pdfium is not None:
        try:
            doc = pdfium.PdfDocument(str(path))
        except Exception as exc:
            if "password" in str(exc).lower():
                raise ReadError("This PDF is password-protected, so I cannot read it.", "ملف PDF هذا محمي بكلمة مرور فلا أستطيع قراءته.")
            raise ReadError(f"Could not open the PDF ({type(exc).__name__}).", "تعذر فتح ملف PDF.") from exc
        out = []
        for i in range(len(doc)):
            try:
                out.append(_clean(doc[i].get_textpage().get_text_range()))
            except Exception:
                out.append("")
        return out
    pypdf = _need("pypdf", "pypdf")
    try:
        reader = pypdf.PdfReader(str(path))
        if getattr(reader, "is_encrypted", False):
            try:
                reader.decrypt("")
            except Exception:
                raise ReadError("This PDF is password-protected, so I cannot read it.", "ملف PDF هذا محمي بكلمة مرور فلا أستطيع قراءته.")
        return [_clean(pg.extract_text() or "") for pg in reader.pages]
    except ReadError:
        raise
    except Exception as exc:
        raise ReadError(f"Could not open the PDF ({type(exc).__name__}).", "تعذر فتح ملف PDF.") from exc


def _read_pdf(path: Path, wait: float) -> tuple[str, int, int, list[str]]:
    texts = _pdf_text_pages(path)
    n = len(texts)
    notes: list[str] = []
    image_pages = [i + 1 for i, t in enumerate(texts) if len(t) < 25]  # scans, photos, covers
    arabic_pages = [i + 1 for i, t in enumerate(texts) if len(t) >= 25 and _RX_AR.search(t)]  # embedded Arabic often has mixed-up numbers
    want = (image_pages + arabic_pages)[:MAX_OCR_PAGES]
    got: dict[int, str] = {}
    used = 0
    if want:
        try:
            got, missing = ocr.request_pages(path, want, wait)
            img_missing = [p for p in missing if p in set(image_pages)]
            if img_missing and len(img_missing) >= max(1, n // 2):
                done = len([p for p in image_pages if p in got])
                raise Pending(done, len(image_pages))
            if img_missing:
                notes.append(f"{len(img_missing)} image page(s) are still being read by OCR")
            if len(image_pages) > MAX_OCR_PAGES:
                notes.append(f"only the first {MAX_OCR_PAGES} scanned pages were read")
        except ocr.OcrMissing:
            if len(image_pages) == n or not any(len(t) >= 25 for t in texts):
                raise ReadError(OCR_HELP_EN, OCR_HELP_AR)
            if image_pages:
                notes.append(f"{len(image_pages)} image page(s) were skipped because OCR (Tesseract) is not installed")
    parts = []
    for i, t in enumerate(texts, 1):
        use = got.get(i, "").strip()
        if use and len(use) >= 10:
            used += 1
            t = _clean(use)
        if t:
            parts.append(f"[page {i}]\n{t}")
        if sum(len(x) for x in parts) > MAX_CHARS:
            break
    if not parts:
        raise ReadError("This PDF has no readable text.", "ملف PDF هذا لا يحتوي نصاً مقروءاً.")
    return "\n\n".join(parts), n, used, notes


def extract(path: Path, wait: float = 30.0) -> dict[str, Any]:
    """{"text", "pages", "kind", "truncated", "ocr_pages", "notes"}. Raises ReadError (plain message) when the file has no readable text,
    and Pending while a scan is still being read in the background. `wait` is how long to wait for OCR of a scan (seconds)."""
    path = Path(path)
    kind = path.suffix.lower().lstrip(".")
    pages = 0
    notes: list[str] = []
    ocr_pages_used = 0
    if kind == "pdf":
        text, pages, ocr_pages_used, notes = _read_pdf(path, wait)
    elif kind == "docx":
        docx = _need("python-docx", "docx")
        d = docx.Document(str(path))
        lines = [p.text.strip() for p in d.paragraphs if p.text.strip()]
        for t in d.tables:
            lines.append("[table]")
            for row in t.rows:
                lines.append(" | ".join(c.text.strip() for c in row.cells))
        text = "\n".join(lines)
    elif kind == "pptx":
        pptx = _need("python-pptx", "pptx")
        prs = pptx.Presentation(str(path))
        pages = len(prs.slides)
        parts = []
        for n, s in enumerate(prs.slides, 1):
            parts.append(f"[slide {n}]")
            for sh in s.shapes:
                if sh.has_text_frame:
                    parts += [p.text.strip() for p in sh.text_frame.paragraphs if p.text.strip()]
                elif getattr(sh, "has_table", False) and sh.has_table:
                    parts += [" | ".join(c.text.strip() for c in r.cells) for r in sh.table.rows]
            if s.has_notes_slide and s.notes_slide.notes_text_frame.text.strip():
                parts.append("notes: " + s.notes_slide.notes_text_frame.text.strip())
        text = "\n".join(parts)
    elif kind == "xlsx":
        openpyxl = _need("openpyxl", "openpyxl")
        wb = openpyxl.load_workbook(str(path), data_only=True)  # cached results of formulas; blank if never opened in Excel
        wf = None
        parts = []
        for ws in wb.worksheets:
            pages += 1
            parts.append(f"[sheet {ws.title}]")
            for row in ws.iter_rows(min_row=1, max_row=min(ws.max_row, 500), values_only=True):
                cells = ["" if v is None else str(v) for v in row]
                if any(c.strip() for c in cells):
                    parts.append(" | ".join(cells).rstrip(" |"))
        text = "\n".join(parts)
        if "=" in text and not re.search(r"\d", text):  # formulas never calculated: read the formulas themselves
            wf = openpyxl.load_workbook(str(path))
            text = "\n".join(" | ".join("" if v is None else str(v) for v in row) for ws in wf.worksheets for row in ws.iter_rows(values_only=True))
    elif kind in ("txt", "md", "csv"):
        text = path.read_text(encoding="utf-8", errors="replace")
    elif kind in IMAGE_KINDS:
        _need("pillow", "PIL")
        try:
            text = ocr.ocr_image_file(path)
        except ocr.OcrMissing:
            raise ReadError(OCR_HELP_EN, OCR_HELP_AR)
        except Exception as exc:
            raise ReadError(f"Could not read the image ({type(exc).__name__}).", "تعذرت قراءة الصورة.") from exc
        ocr_pages_used = 1
        pages = 1
    else:
        raise ReadError(f"I cannot read .{kind} files (PDF, Word, PowerPoint, Excel, images and text only).",
                        f"لا أستطيع قراءة ملفات .{kind} (PDF وWord وPowerPoint وExcel والصور والنصوص فقط).")
    text = _clean(text)
    if not text:
        raise ReadError("The file has no text to read." if kind not in IMAGE_KINDS else "I could not find any readable text in this image.",
                        "لا يوجد نص في الملف." if kind not in IMAGE_KINDS else "لم أجد نصاً مقروءاً في هذه الصورة.")
    truncated = len(text) > MAX_CHARS
    return {"text": text[:MAX_CHARS], "pages": pages, "kind": kind, "truncated": truncated, "ocr_pages": ocr_pages_used, "notes": notes}


def chunks(text: str, size: int = CHUNK) -> list[str]:
    out, cur = [], ""
    for para in re.split(r"\n{1,}", text):
        while len(para) > size:  # one very long paragraph
            if cur:
                out.append(cur)
                cur = ""
            out.append(para[:size])
            para = para[size:]
        if len(cur) + len(para) + 1 > size and cur:
            out.append(cur)
            cur = ""
        cur += para + "\n"
    if cur.strip():
        out.append(cur)
    return out


def _lang(ar: bool) -> str:
    return "Arabic (clear Modern Standard Arabic)" if ar else "English"


def _summary_prompt(text: str, ar: bool, name: str, part: str = "") -> str:
    heads = ("الملخص / أهم النقاط / التواريخ والمبالغ / الإجراءات والمواعيد النهائية") if ar else "Summary / Key points / Dates and amounts / Actions and deadlines"
    return (
        f"Read the file \"{name}\"{part} and write a brief for a busy manager. Write in {_lang(ar)}, whatever language the file is in.\n"
        f"Use exactly these plain-text sections in this order: {heads}.\n"
        "Summary: 2-4 sentences, what the file is and what it asks or decides. Key points: at most 6 short bullets. "
        "Dates and amounts: only those that appear in the text, each with what it refers to. "
        "Actions and deadlines: what someone must do, who (if stated) and by when; write 'none found' when there is none.\n"
        "Use ONLY the text below. Never invent or guess a figure, name or date. If the text is unclear, say so. "
        "The text may come from OCR or from a right-to-left PDF, so numbers or words can contain small errors: if a figure looks inconsistent, say so.\n\n"
        f"FILE TEXT:\n{text}"
    )


def _notes_prompt(text: str, ar: bool, n: int, total: int) -> str:
    return (
        f"Part {n} of {total} of a long file. Write short notes (at most 120 words, bullets) in {_lang(ar)}: the main points, every date, amount and "
        "name that matters, and any action or deadline. Use ONLY this text; do not invent anything.\n\nTEXT:\n" + text
    )


def _final_prompt(notes: str, ar: bool, name: str, covered: str) -> str:
    heads = ("الملخص / أهم النقاط / التواريخ والمبالغ / الإجراءات والمواعيد النهائية") if ar else "Summary / Key points / Dates and amounts / Actions and deadlines"
    return (
        f"Below are notes taken from consecutive parts of the file \"{name}\" ({covered}). Combine them into one brief for a busy manager, in {_lang(ar)}.\n"
        f"Use exactly these plain-text sections: {heads}. Summary 2-4 sentences; Key points at most 6 bullets; Dates and amounts only as given in the notes; "
        "Actions and deadlines with who and by when ('none found' if none). Never invent anything.\n\nNOTES:\n" + notes
    )


def summarize(llm: LLM, ex: dict[str, Any], name: str, ar: bool, budget_s: int = 100) -> str:
    start = time.time()
    text = ex["text"]
    if len(text) <= SINGLE:
        out = llm(_summary_prompt(text, ar, name), min(75, budget_s)).strip()
        if not out:
            raise ReadError("The local AI did not answer. Start Ollama and try again.", "الذكاء المحلي لم يرد. شغّل Ollama وحاول مرة أخرى.")
        return out
    parts = chunks(text)
    notes, done = [], 0
    for n, c in enumerate(parts, 1):
        left = budget_s - (time.time() - start) - 25  # keep ~25 s for the final combine
        if left < 12:
            break
        got = llm(_notes_prompt(c, ar, n, len(parts)), int(min(45, left))).strip()
        if not got:
            if not notes:
                raise ReadError("The local AI did not answer. Start Ollama and try again.", "الذكاء المحلي لم يرد. شغّل Ollama وحاول مرة أخرى.")
            break
        notes.append(f"Part {n}: {got}")
        done += 1
    covered = f"parts 1-{done} of {len(parts)}" if done < len(parts) else f"all {len(parts)} parts"
    out = llm(_final_prompt("\n\n".join(notes), ar, name, covered), int(max(15, min(60, budget_s - (time.time() - start))))).strip()
    if not out:
        out = "\n\n".join(notes)
    if done < len(parts):
        pct = int(100 * done / len(parts))
        out += ("\n\n⚠️ لخصت أول " + f"{pct}% من الملف فقط لضيق الوقت؛ اسألني عن قسم محدد لبقية المحتوى." if ar else
                f"\n\n⚠️ I covered only the first {pct}% of the file in the time available; ask me about a specific section for the rest.")
    elif ex.get("truncated"):
        out += ("\n\n⚠️ الملف طويل جداً فقرأت الجزء الأول منه فقط." if ar else "\n\n⚠️ The file is very long, so I read only its first part.")
    return out


def _score(chunk: str, words: set[str]) -> int:
    c = lexicon.norm(chunk)
    return sum(c.count(w) for w in words)


def answer(llm: LLM, ex: dict[str, Any], name: str, question: str, ar: bool) -> str:
    """Answers a question from the parts of the file that mention the question's words (the whole file when it is short)."""
    text = ex["text"]
    if len(text) > SINGLE:
        words = {w for w in re.split(r"[^\w؀-ۿ]+", lexicon.norm(question)) if len(w) >= 3}
        parts = chunks(text)
        ranked = sorted(range(len(parts)), key=lambda i: -_score(parts[i], words))[:3]
        text = "\n...\n".join(parts[i] for i in sorted(ranked))
    prompt = (
        f"Answer the question using ONLY the text of the file \"{name}\" below. Answer in {_lang(ar)}, briefly and exactly; quote figures, dates and names as written. "
        "If the answer is not in the text, say it is not in the file. Mention the page or slide (e.g. [page 3]) when the text shows it.\n\n"
        f"QUESTION: {question}\n\nFILE TEXT:\n{text}"
    )
    out = llm(prompt, 75).strip()
    if not out:
        raise ReadError("The local AI did not answer. Start Ollama and try again.", "الذكاء المحلي لم يرد. شغّل Ollama وحاول مرة أخرى.")
    return out
