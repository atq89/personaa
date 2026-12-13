"""Call archive: stores transcripts, summaries and suggested actions on the PC and processes new calls in the background.

Sources: "twilio" (calls Personaa answered; the text already exists), "phone_recording" (the phone's own call
recorder files sent by the app), "mic" (a recording made on speaker with the phone microphone) and "voice_note"
(a WhatsApp voice message; its text is also put into the Inbox so the action it asks for shows up there).
Audio is deleted right after it has been transcribed; only the text is kept.
"""

from __future__ import annotations

import json
import os
import queue
import re
import threading
import time
import uuid
from datetime import datetime, timedelta
from pathlib import Path
from typing import Any, Callable

import call_intel
import stt

DEFAULT_SETTINGS: dict[str, Any] = {
    "enabled": False,          # master switch: nothing is transcribed while this is off
    "twilio": True,            # calls Personaa answers
    "phone_recordings": True,  # recordings made by the phone's own call recorder
    "mic": True,               # speaker-phone / in-person recordings made inside Personaa
    "voice_notes": True,       # WhatsApp voice messages picked up from the phone
    "wifi_only": True,         # the app uploads phone recordings only on Wi-Fi (saves mobile data)
    "retention_days": 0,       # 0 = keep forever
    "suggest": True,           # suggest calendar / reminder / goal items after each call
}
SOURCES = ("twilio", "phone_recording", "mic", "voice_note")
MAX_UPLOAD = 300 * 1024 * 1024


class Host:
    """What the archive needs from the server (filled in by pc_server so there is no circular import)."""

    llm: Callable[[str], str | None]
    owner_and_terms: Callable[[], tuple[str, list[str]]]
    twilio_pending: Callable[[], list[dict[str, Any]]]
    twilio_done: Callable[[str], None]
    on_voice_note: Callable[[dict[str, Any]], None] | None = None  # puts a transcribed voice note into the Inbox


def _now_iso() -> str:
    return time.strftime("%Y-%m-%dT%H:%M:%S")


def _guess_lang(text: str) -> str:
    ar = len(re.findall(r"[؀-ۿ]", text))
    la = len(re.findall(r"[A-Za-z]", text))
    return "ar" if ar > la else "en" if la else ""


class Archive:
    def __init__(self, base: Path, host: Host) -> None:
        self.base = base
        self.dir = base / "call_archive"
        self.incoming = self.dir / "incoming"
        self.models = base / "stt_models"
        self.host = host
        self.lock = threading.RLock()
        self.q: "queue.Queue[tuple[Any, ...]]" = queue.Queue()
        self._cache: dict[str, dict[str, Any]] = {}
        self._started = False
        self.dir.mkdir(parents=True, exist_ok=True)
        self.incoming.mkdir(parents=True, exist_ok=True)
        for p in self.dir.glob("*.json"):
            if p.name == "settings.json":
                continue
            try:
                rec = json.loads(p.read_text(encoding="utf-8"))
                self._cache[rec["id"]] = rec
            except (OSError, ValueError, KeyError):
                continue
        # Anything that was mid-way when the server stopped is queued again.
        for rec in list(self._cache.values()):
            if rec.get("status") in ("queued", "transcribing", "analyzing"):
                self.q.put(("audio" if rec.get("source") != "twilio" else "text", rec["id"]))

    # ---------------------------------------------------------------- settings
    def settings(self) -> dict[str, Any]:
        s = dict(DEFAULT_SETTINGS)
        try:
            s.update(json.loads((self.dir / "settings.json").read_text(encoding="utf-8")))
        except (OSError, ValueError):
            pass
        return s

    def set_settings(self, patch: dict[str, Any]) -> dict[str, Any]:
        with self.lock:
            s = self.settings()
            for k, default in DEFAULT_SETTINGS.items():
                if k in patch:
                    v = patch[k]
                    if isinstance(default, bool):
                        s[k] = bool(v)
                    else:
                        try:
                            s[k] = max(0, min(int(v), 3650))
                        except (TypeError, ValueError):
                            pass
            tmp = self.dir / "settings.json.tmp"
            tmp.write_text(json.dumps(s, indent=1), encoding="utf-8")
            os.replace(tmp, self.dir / "settings.json")
            return s

    def source_enabled(self, source: str) -> bool:
        s = self.settings()
        key = {"phone_recording": "phone_recordings", "voice_note": "voice_notes"}.get(source, source)
        return bool(s["enabled"] and s.get(key, True))

    # ---------------------------------------------------------------- store
    def _write(self, rec: dict[str, Any]) -> None:
        with self.lock:
            self._cache[rec["id"]] = rec
            tmp = self.dir / f"{rec['id']}.json.tmp"
            tmp.write_text(json.dumps(rec, ensure_ascii=False, indent=1), encoding="utf-8")
            os.replace(tmp, self.dir / f"{rec['id']}.json")

    def get(self, rid: str) -> dict[str, Any] | None:
        with self.lock:
            rec = self._cache.get(rid)
            return json.loads(json.dumps(rec)) if rec else None

    def delete(self, rid: str) -> bool:
        with self.lock:
            rec = self._cache.pop(rid, None)
            for p in (self.dir / f"{rid}.json", *self.incoming.glob(f"{rid}.*")):
                try:
                    p.unlink()
                except OSError:
                    pass
            return rec is not None

    @staticmethod
    def light(rec: dict[str, Any]) -> dict[str, Any]:
        summ = rec.get("summary") or {}
        main = summ.get(rec.get("language") or "en") or summ.get("en") or summ.get("ar") or ""
        return {
            "id": rec["id"],
            "source": rec.get("source", ""),
            "started_at": rec.get("started_at", ""),
            "duration_s": rec.get("duration_s", 0),
            "caller_name": rec.get("caller_name", ""),
            "caller_number": rec.get("caller_number", ""),
            "language": rec.get("language", ""),
            "status": rec.get("status", ""),
            "error": rec.get("error", ""),
            "preview": str(main)[:180],
            "new_suggestions": sum(1 for s in rec.get("suggestions", []) if s.get("status") == "new"),
        }

    def list(self, q: str = "", limit: int = 300) -> list[dict[str, Any]]:
        ql = q.strip().lower()
        with self.lock:
            items = sorted(self._cache.values(), key=lambda r: r.get("started_at", ""), reverse=True)
            out = []
            for r in items:
                if ql:
                    hay = " ".join([
                        r.get("text", ""), r.get("caller_name", ""), r.get("caller_number", ""),
                        json.dumps(r.get("summary") or {}, ensure_ascii=False),
                    ]).lower()
                    if ql not in hay:
                        continue
                out.append(self.light(r))
                if len(out) >= limit:
                    break
            return out

    # ---------------------------------------------------------------- intake
    def submit_audio(self, data: bytes, meta: dict[str, Any]) -> dict[str, Any]:
        source = meta.get("source") if meta.get("source") in SOURCES else "phone_recording"
        key = str(meta.get("client_key", "") or "")
        with self.lock:
            if key:
                for r in self._cache.values():
                    if r.get("client_key") == key:
                        return self.light(r)  # same recording sent twice
            rid = f"c{int(time.time())}{uuid.uuid4().hex[:5]}"
            ext = re.sub(r"[^a-z0-9]", "", str(meta.get("ext", "m4a")).lower())[:5] or "m4a"
            (self.incoming / f"{rid}.{ext}").write_bytes(data)
            rec = {
                "id": rid, "source": source, "client_key": key,
                "started_at": str(meta.get("started_at") or _now_iso()), "created_at": _now_iso(),
                "duration_s": 0, "caller_name": str(meta.get("caller_name", ""))[:80],
                "caller_number": str(meta.get("caller_number", ""))[:40],
                "language": "", "status": "queued", "error": "", "text": "", "segments": [],
                "summary": {}, "key_points": [], "suggestions": [], "translations": {}, "ext": ext,
            }
            self._write(rec)
        self.q.put(("audio", rid))
        return self.light(rec)

    def submit_twilio(self, row: dict[str, Any]) -> None:
        sid = str(row.get("call_sid", ""))
        with self.lock:
            if any(r.get("client_key") == f"twilio:{sid}" for r in self._cache.values()):
                return
            rid = f"c{int(time.time())}{uuid.uuid4().hex[:5]}"
            text = str(row.get("transcript", "")).strip()
            rec = {
                "id": rid, "source": "twilio", "client_key": f"twilio:{sid}",
                "started_at": str(row.get("started_at") or _now_iso()), "created_at": _now_iso(),
                "duration_s": 0, "caller_name": "", "caller_number": str(row.get("caller_number", "")),
                "language": _guess_lang(text), "status": "queued", "error": "", "text": text,
                "segments": [], "summary": {}, "key_points": [], "suggestions": [], "translations": {},
            }
            self._write(rec)
        self.q.put(("text", rid))

    # ---------------------------------------------------------------- suggestions
    def mark_suggestion(self, rid: str, sid: str, status: str) -> dict[str, Any] | None:
        with self.lock:
            rec = self._cache.get(rid)
            if not rec:
                return None
            for s in rec.get("suggestions", []):
                if s.get("id") == sid:
                    s["status"] = status
                    self._write(rec)
                    return dict(s)
            return None

    def request_translation(self, rid: str, to: str) -> bool:
        if to not in ("ar", "en"):
            return False
        with self.lock:
            rec = self._cache.get(rid)
            if not rec or rec.get("status") != "done":
                return False
            if to in (rec.get("translations") or {}):
                return True
            rec.setdefault("translating", [])
            if to not in rec["translating"]:
                rec["translating"].append(to)
                self._write(rec)
                self.q.put(("translate", rid, to))
        return True

    # ---------------------------------------------------------------- background work
    def start(self) -> None:
        if self._started:
            return
        self._started = True
        threading.Thread(target=self._loop, name="call-archive", daemon=True).start()

    def _loop(self) -> None:
        last_scan = 0.0
        last_sweep = 0.0
        while True:
            try:
                job = self.q.get(timeout=20)
            except queue.Empty:
                job = None
            try:
                if job:
                    kind, rid = job[0], job[1]
                    if kind == "audio":
                        self._do_audio(rid)
                    elif kind == "text":
                        self._do_analyze(rid)
                    elif kind == "translate":
                        self._do_translate(rid, job[2])
                now = time.time()
                if now - last_scan > 45:
                    last_scan = now
                    self._scan_twilio()
                if now - last_sweep > 6 * 3600:
                    last_sweep = now
                    self._sweep()
            except Exception as exc:  # the worker must never die
                print(f"[call-archive] {type(exc).__name__}: {exc}")

    def _scan_twilio(self) -> None:
        if not self.source_enabled("twilio"):
            return
        for row in self.host.twilio_pending():
            self.submit_twilio(row)
            self.host.twilio_done(str(row.get("call_sid", "")))

    def _sweep(self) -> None:
        days = int(self.settings().get("retention_days", 0) or 0)
        if days <= 0:
            return
        cutoff = (datetime.now() - timedelta(days=days)).strftime("%Y-%m-%dT%H:%M:%S")
        for rec in list(self._cache.values()):
            if str(rec.get("started_at", "")) < cutoff and rec.get("status") in ("done", "error"):
                self.delete(rec["id"])

    def _set(self, rid: str, **kw: Any) -> dict[str, Any] | None:
        with self.lock:
            rec = self._cache.get(rid)
            if not rec:
                return None
            rec.update(kw)
            self._write(rec)
            return rec

    def _do_audio(self, rid: str) -> None:
        rec = self.get(rid)
        if not rec:
            return
        path = next(iter(self.incoming.glob(f"{rid}.*")), None)
        if path is None:
            self._set(rid, status="error", error="The audio file is missing on the PC.")
            return
        info = stt.status()
        if not info["installed"]:
            self._set(rid, status="error", error="The speech engine is not installed on the PC. Close and start start_pc_server.bat again (it installs faster-whisper), then press Retry.")
            return
        self._set(rid, status="transcribing", error="")
        owner, terms = self.host.owner_and_terms()
        try:
            res = stt.transcribe(path, self.models, terms=[owner, rec.get("caller_name", "")] + terms)
        except Exception as exc:
            self._set(rid, status="error", error=f"Speech recognition failed: {type(exc).__name__}: {exc}"[:300])
            return
        finally:
            pass
        try:
            path.unlink()
        except OSError:
            pass
        if len(res["text"].strip()) < 5:
            self._set(rid, status="done", language=res["language"], duration_s=res["duration_s"], text="", segments=[],
                      summary={"en": "No speech was recognised in this recording.", "ar": "لم يتم التعرف على كلام في هذا التسجيل."},
                      model=res["model"])
            return
        self._set(rid, language=res["language"], mixed=res["mixed"], duration_s=res["duration_s"], text=res["text"],
                  segments=res["segments"], model=res["model"])
        self._do_analyze(rid)

    def _do_analyze(self, rid: str) -> None:
        rec = self.get(rid)
        if not rec:
            return
        self._set(rid, status="analyzing")
        owner, _terms = self.host.owner_and_terms()
        caller = rec.get("caller_name") or rec.get("caller_number") or ""
        if rec.get("source") == "twilio":
            body = rec.get("text", "")
        else:
            body = "\n".join(s["text"] for s in rec.get("segments", [])) or rec.get("text", "")
        res = call_intel.analyze(body, datetime.now(), owner, caller, rec.get("source", ""), self.host.llm)
        suggestions = res["actions"] if self.settings().get("suggest", True) else []
        self._set(
            rid, status="done", error="",
            language=rec.get("language") or _guess_lang(body),
            summary={"en": res["summary_en"], "ar": res["summary_ar"]},
            key_points=res["key_points"], suggestions=suggestions, ai=res["ai"],
        )
        if rec.get("source") == "voice_note" and self.host.on_voice_note is not None:
            try:
                self.host.on_voice_note(self.get(rid) or rec)
            except Exception:
                pass  # the transcript is saved either way

    def _do_translate(self, rid: str, to: str) -> None:
        rec = self.get(rid)
        if not rec:
            return
        text = rec.get("text", "")
        out = call_intel.translate(text, to, self.host.llm) if text else ""
        with self.lock:
            cur = self._cache.get(rid)
            if not cur:
                return
            cur.setdefault("translations", {})[to] = out
            cur["translating"] = [t for t in cur.get("translating", []) if t != to]
            self._write(cur)
