"""Text recognition (OCR) for scanned PDFs and photos of documents, Arabic and English, using Tesseract on this PC.

Tesseract is a free program; this module only calls it. Language data for Arabic and English is downloaded once into
backend/data/tessdata if the installed Tesseract lacks it. Results are cached per file (backend/data/documents/ocr), and long
scans are read by a background thread, so a 40-page scan never blocks a chat request: the chat shows progress and the next
request finds the finished text in the cache.
"""
from __future__ import annotations

import hashlib
import io
import json
import os
import re
import shutil
import subprocess
import threading
import urllib.request
from pathlib import Path
from typing import Any

_DATA_DIR: Path | None = None
_LOCK = threading.Lock()
_RUNNING: dict[str, threading.Thread] = {}
_LANG_CACHE: dict[str, set[str]] = {}
_DL_TRIED = False
TESSDATA_URL = "https://github.com/tesseract-ocr/tessdata_fast/raw/main/{lang}.traineddata"
WANT = ("ara", "eng")


class OcrMissing(Exception):
    """Tesseract is not installed."""

    ar = "برنامج التعرف على النصوص Tesseract غير مثبت على الكمبيوتر."


def configure(data_dir: Path) -> None:
    global _DATA_DIR
    _DATA_DIR = Path(data_dir)


def _dirs() -> tuple[Path, Path]:
    base = _DATA_DIR or Path(__file__).resolve().parent / "data"
    cache = base / "documents" / "ocr"
    tess = base / "tessdata"
    cache.mkdir(parents=True, exist_ok=True)
    return cache, tess


def _run(args: list[str], data: bytes | None = None, timeout: int = 90) -> subprocess.CompletedProcess:
    kw: dict[str, Any] = {}
    if os.name == "nt":
        kw["creationflags"] = 0x08000000  # no console window flashing on Windows
    return subprocess.run(args, input=data, capture_output=True, timeout=timeout, **kw)


def find_tesseract() -> str | None:
    env = os.environ.get("PA_TESSERACT", "").strip()
    if env and Path(env).exists():
        return env
    found = shutil.which("tesseract")
    if found:
        return found
    for p in (
        r"C:\Program Files\Tesseract-OCR\tesseract.exe",
        r"C:\Program Files (x86)\Tesseract-OCR\tesseract.exe",
        str(Path.home() / "AppData" / "Local" / "Programs" / "Tesseract-OCR" / "tesseract.exe"),
    ):
        if Path(p).exists():
            return p
    return None


def _system_langs(exe: str) -> set[str]:
    if exe not in _LANG_CACHE:
        try:
            out = _run([exe, "--list-langs"], timeout=30).stdout.decode("utf-8", "replace").splitlines()
            _LANG_CACHE[exe] = {l.strip() for l in out[1:] if l.strip()}
        except Exception:
            _LANG_CACHE[exe] = set()
    return _LANG_CACHE[exe]


def _download_langdata(tess: Path) -> None:
    global _DL_TRIED
    if _DL_TRIED:
        return
    _DL_TRIED = True
    tess.mkdir(parents=True, exist_ok=True)
    for lang in WANT:
        dest = tess / f"{lang}.traineddata"
        if dest.exists() and dest.stat().st_size > 100_000:
            continue
        try:
            with urllib.request.urlopen(TESSDATA_URL.format(lang=lang), timeout=120) as r:
                blob = r.read()
            if len(blob) > 100_000:
                tmp = dest.with_suffix(".part")
                tmp.write_bytes(blob)
                tmp.replace(dest)
        except Exception:
            pass


def language_setup(exe: str) -> tuple[str, list[str], bool]:
    """(-l value, extra tesseract args, has_arabic). Uses the installed data, else downloads Arabic + English once."""
    have = _system_langs(exe)
    if all(l in have for l in WANT):
        return "ara+eng", [], True
    _, tess = _dirs()
    ours = {p.stem for p in tess.glob("*.traineddata")} if tess.exists() else set()
    if not all(l in ours for l in WANT):
        _download_langdata(tess)
        ours = {p.stem for p in tess.glob("*.traineddata")} if tess.exists() else set()
    if all(l in ours for l in WANT):
        return "ara+eng", ["--tessdata-dir", str(tess)], True
    if "eng" in have:
        return "eng", [], "ara" in have
    return "eng", [], False


def status() -> dict[str, Any]:
    exe = find_tesseract()
    if not exe:
        return {"ok": False, "exe": "", "arabic": False}
    lang, _, ara = language_setup(exe)
    return {"ok": True, "exe": exe, "lang": lang, "arabic": ara}


def ocr_png(png: bytes, timeout: int = 90) -> str:
    exe = find_tesseract()
    if not exe:
        raise OcrMissing()
    lang, extra, _ = language_setup(exe)
    r = _run([exe, "stdin", "stdout", "-l", lang, "--psm", "3", *extra], data=png, timeout=timeout)
    text = re.sub("[\u200e\u200f\u202a-\u202e\u2066-\u2069]", "", r.stdout.decode("utf-8", "replace")).strip()  # invisible direction marks
    if not text and r.returncode != 0:
        raise RuntimeError(r.stderr.decode("utf-8", "replace")[:200] or "tesseract failed")
    return text


def to_png(img: Any, max_side: int = 4500, min_side: int = 1400) -> bytes:
    """Grayscale PNG, scaled so small photos are big enough to read and huge ones stay fast."""
    from PIL import Image  # type: ignore
    img = img.convert("L")
    w, h = img.size
    big = max(w, h)
    if big < min_side:
        f = min(3.0, min_side / big)
        img = img.resize((int(w * f), int(h * f)), Image.LANCZOS)
    elif big > max_side:
        f = max_side / big
        img = img.resize((int(w * f), int(h * f)), Image.LANCZOS)
    buf = io.BytesIO()
    img.save(buf, "PNG")
    return buf.getvalue()


def ocr_image_file(path: Path) -> str:
    from PIL import Image, ImageOps  # type: ignore
    img = ImageOps.exif_transpose(Image.open(str(path)))  # phone photos carry their rotation in metadata
    return ocr_png(to_png(img))


# ---- scanned PDFs: page-by-page in a background thread, cached ----------------------------------------------------
def file_key(path: Path) -> str:
    st = Path(path).stat()
    return hashlib.sha1(f"{Path(path).name}|{st.st_size}|{int(st.st_mtime)}".encode("utf-8")).hexdigest()[:20]


def _cache_file(key: str) -> Path:
    return _dirs()[0] / f"{key}.json"


def cached_pages(path: Path) -> dict[int, str]:
    try:
        raw = json.loads(_cache_file(file_key(path)).read_text(encoding="utf-8"))
        return {int(k): str(v) for k, v in raw.items()}
    except Exception:
        return {}


def _store(key: str, pages: dict[int, str]) -> None:
    f = _cache_file(key)
    tmp = f.with_suffix(".tmp")
    tmp.write_text(json.dumps({str(k): v for k, v in pages.items()}, ensure_ascii=False), encoding="utf-8")
    tmp.replace(f)


def page_image(doc: Any, idx: int) -> Any:
    """The picture of a PDF page for OCR. A scanned page is one big image: use it at its own resolution (re-rendering it larger only
    blurs it and makes Arabic worse). Pages made of real text and vectors are rendered at 3x."""
    page = doc[idx]
    try:
        import pypdfium2.raw as raw  # type: ignore
        w, h = page.get_size()
        best = None
        for obj in page.get_objects(filter=[raw.FPDF_PAGEOBJ_IMAGE]):
            l, b, r, t = obj.get_bounds()
            area = (r - l) * (t - b) / max(1.0, w * h)
            if area >= 0.6 and (best is None or area > best[0]):
                best = (area, obj)
        if best:
            return best[1].get_bitmap().to_pil()
    except Exception:
        pass
    return page.render(scale=3.0).to_pil()


def _worker(key: str, path: Path, pages: list[int]) -> None:
    try:
        import pypdfium2 as pdfium  # type: ignore
        doc = pdfium.PdfDocument(str(path))
        for p in pages:
            cur = cached_pages(path)
            if p in cur:
                continue
            try:
                png = to_png(page_image(doc, p - 1))
                cur[p] = ocr_png(png, timeout=120)
            except OcrMissing:
                return
            except Exception:
                cur[p] = ""  # an unreadable page must not make the job retry forever
            _store(key, cur)
    finally:
        with _LOCK:
            _RUNNING.pop(key, None)


def request_pages(path: Path, pages: list[int], wait: float = 0.0) -> tuple[dict[int, str], list[int]]:
    """Text of the requested PDF pages already read, and the pages still missing. Starts (or continues) a background job for the
    missing ones and waits up to `wait` seconds for it. Raises OcrMissing when Tesseract is not installed."""
    if not find_tesseract():
        raise OcrMissing()
    path = Path(path)
    key = file_key(path)
    have = cached_pages(path)
    missing = [p for p in pages if p not in have]
    if missing:
        with _LOCK:
            th = _RUNNING.get(key)
            if th is None or not th.is_alive():
                th = threading.Thread(target=_worker, args=(key, path, missing), daemon=True)
                _RUNNING[key] = th
                th.start()
        th.join(timeout=max(0.0, wait))
        have = cached_pages(path)
        missing = [p for p in pages if p not in have]
    return {p: have[p] for p in pages if p in have}, missing
