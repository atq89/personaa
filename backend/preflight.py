"""Startup check for the PC server: installs what is missing (Python libraries, OCR language data) and tests the document features.

Run by start_pc_server.bat before the server starts (python preflight.py). It never stops the server from starting: anything it cannot fix
is printed with the exact command to fix it. ASCII only, so it prints safely in any Windows console.
"""
from __future__ import annotations

import importlib
import importlib.util
import json
import os
import shutil
import subprocess
import sys
import tempfile
import urllib.request
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
DATA = HERE / "data"

# (import name, pip name, needed for)
DOC_LIBS = [
    ("docx", "python-docx", "Word files"),
    ("pptx", "python-pptx", "PowerPoint files"),
    ("openpyxl", "openpyxl", "Excel files"),
    ("pypdf", "pypdf", "PDF reading"),
    ("pypdfium2", "pypdfium2", "PDF pages / scans"),
    ("PIL", "pillow", "images / OCR"),
]
OTHER_LIBS = [
    ("qrcode", "qrcode", "QR pairing"),
    ("faster_whisper", "faster-whisper", "call transcripts"),
    ("soundfile", "soundfile", "voice"),
    ("kokoro", "kokoro", "English voice"),
]


def _ok(msg: str) -> None:
    print(f"  [OK] {msg}")


def _warn(msg: str) -> None:
    print(f"  [!!] {msg}")


def _have(mod: str) -> bool:
    try:
        return importlib.util.find_spec(mod) is not None
    except Exception:
        return False


def install_missing() -> None:
    missing = [(m, p, why) for m, p, why in DOC_LIBS + [("qrcode", "qrcode", "QR pairing"), ("googleapiclient", "google-api-python-client", "Google Drive"), ("google_auth_oauthlib", "google-auth-oauthlib", "Google Drive sign-in"), ("google_auth_httplib2", "google-auth-httplib2", "Google Drive")] if not _have(m)]
    if not missing:
        return
    names = [p for _, p, _ in missing]
    print(f"  Installing missing libraries: {', '.join(names)} ...")
    try:
        subprocess.run([sys.executable, "-m", "pip", "install", "--disable-pip-version-check", *names], timeout=900, check=False)
    except Exception as exc:
        _warn(f"pip install failed ({type(exc).__name__}); run:  {sys.executable} -m pip install {' '.join(names)}")
    importlib.invalidate_caches()


def check_libs() -> bool:
    all_ok = True
    for mod, pip_name, why in DOC_LIBS:
        if _have(mod):
            _ok(f"{pip_name} ({why})")
        else:
            all_ok = False
            _warn(f"{pip_name} missing ({why}). Run:  {sys.executable} -m pip install {pip_name}")
    for mod, pip_name, why in OTHER_LIBS:
        if not _have(mod):
            _warn(f"{pip_name} not installed ({why}); that feature is off until it is (pip install {pip_name})")
    return all_ok


def check_ocr(download: bool = True) -> bool:
    import ocr
    ocr.configure(DATA)
    exe = ocr.find_tesseract()
    if not exe:
        _warn("Tesseract OCR not found (needed for scanned PDFs and photos). Install:  winget install -e --id UB-Mannheim.TesseractOCR")
        return False
    if not download:
        _ok(f"Tesseract found: {exe}")
        return True
    lang, _, has_ar = ocr.language_setup(exe)
    if has_ar:
        _ok(f"Tesseract OCR ready, languages: {lang.replace('+', ' + ')}")
    else:
        _warn("Tesseract works for English only: the Arabic language data could not be downloaded (check the internet connection, then restart).")
    return True


def selftest_ocr() -> None:
    """Draws a line of text, reads it back with OCR: proves Pillow + Tesseract + language data work together."""
    try:
        import ocr
        from PIL import Image, ImageDraw, ImageFont  # type: ignore
        img = Image.new("RGB", (900, 160), "white")
        try:
            font = ImageFont.load_default(size=56)
        except TypeError:
            font = ImageFont.load_default()
        ImageDraw.Draw(img).text((30, 40), "Invoice 4500 SAR", fill="black", font=font)
        text = ocr.ocr_png(ocr.to_png(img))
        if "4500" in text.replace(",", "").replace(" ", ""):
            _ok("OCR self-test passed")
        else:
            _warn(f"OCR self-test did not read the test line (got: {text[:40]!r})")
    except Exception as exc:
        _warn(f"OCR self-test failed: {type(exc).__name__}: {exc}")


def selftest_documents() -> None:
    """Builds a Word, PowerPoint and Excel file from the built-in templates and reads them back."""
    try:
        import docgen
        import docreader
        tmp = Path(tempfile.mkdtemp(prefix="personaa_selftest_"))
        try:
            lib = docgen.Library(tmp / "documents")
            for kind, brief in (("docx", "Self test memo"), ("pptx", "Self test deck"), ("xlsx", "Self test sheet")):
                entry = docgen.create(lib, lambda p: "", kind, brief)
                ex = docreader.extract(lib.files / entry["file"], wait=0)
                if "Self test" not in ex["text"] and "Item" not in ex["text"]:
                    raise RuntimeError(f"{kind} could not be read back")
            _ok("Word / PowerPoint / Excel build and read-back self-test passed")
        finally:
            shutil.rmtree(tmp, ignore_errors=True)
    except Exception as exc:
        _warn(f"Document self-test failed: {type(exc).__name__}: {exc}")


def check_ollama() -> None:
    url = os.environ.get("OLLAMA_URL", "http://127.0.0.1:11434").rstrip("/")
    want = os.environ.get("OLLAMA_MODEL", "qwen3:8b")
    try:
        with urllib.request.urlopen(f"{url}/api/tags", timeout=4) as r:
            names = [m.get("name", "") for m in json.loads(r.read().decode("utf-8")).get("models", [])]
        if want in names or any(n.startswith(want) for n in names):
            _ok(f"Local AI (Ollama) running, model {want} installed (quick tasks)")
        else:
            _warn(f"Ollama is running but model {want} is not installed. The server downloads it on start, or run:  ollama pull {want}")
        import models

        big = models.large_name()
        if not big:
            print("  [..] Large model switched off (PA_LARGE_MODEL=off)")
        elif models.large_installed(names):
            _ok(f"Large model {big} installed (big files and long prompts)")
        else:
            vram = models.gpu_vram_mb()
            if vram >= 11500:
                print(f"  [..] GPU {vram // 1024} GB found: the server downloads {big} (about 9 GB) in the background after it starts")
            else:
                print(f"  [..] {big} not installed; it needs a GPU with ~12 GB (found {vram // 1024 if vram else 'none'}). Everything runs on {want}.")
    except Exception:
        _warn("Ollama is not answering yet (the bat starts it; summaries and edits need it).")


def check_folders() -> None:
    try:
        d = DATA / "documents" / "files"
        d.mkdir(parents=True, exist_ok=True)
        t = d / ".write_test"
        t.write_text("ok")
        t.unlink()
        _ok(f"Documents folder ready: {d}")
    except Exception as exc:
        _warn(f"Cannot write to the documents folder ({type(exc).__name__}): {DATA / 'documents'}")


def quick_report() -> None:
    """Called by the server at start-up: only looks, never installs."""
    print("Document / OCR readiness:")
    check_libs()
    check_ocr(download=False)
    check_drive()


def check_drive() -> None:
    try:
        import docs_service
        import drive_sync

        cfg = docs_service.settings(DATA)
        st = drive_sync.status(DATA)
        _ok(f"Documents folder: {docs_service.library(DATA).root}")
        if not cfg["drive_enabled"]:
            print("  [..] Google Drive saving is off (turn it on in Personaa > Settings > Documents & Drive)")
        elif st["connected"]:
            _ok(f"Google Drive connected; files go to the folder '{cfg['drive_folder']}'")
        elif not st["client_secret"]:
            _warn(f"Google Drive is on but not set up: save your OAuth client file as {st['secret_path']}, then press Connect in the app")
        else:
            _warn("Google Drive is on but not connected: press Connect Google Drive in Personaa > Settings")
    except Exception as exc:
        _warn(f"Google Drive check skipped ({type(exc).__name__})")


def main() -> int:
    print("Personaa startup check")
    install_missing()
    libs_ok = check_libs()
    check_folders()
    ocr_ok = check_ocr(download=True)
    if libs_ok:
        selftest_documents()
        if ocr_ok:
            selftest_ocr()
    check_drive()
    check_ollama()
    print("Startup check finished.\n")
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except KeyboardInterrupt:
        raise SystemExit(0)
