"""Chooses between a small and a large local model per task, and installs the large one when this PC can run it.

Small (default qwen3:8b): chat, inbox triage, short replies. Large (default qwen3:14b): building and editing big files,
long prompts. If the large model is missing or this PC has no suitable GPU, everything runs on the small one.
Env: PA_LARGE_MODEL (name, or "off"), PA_LARGE_MIN_VRAM_MB (default 11500), PA_FORCE_LARGE=1 (install even without a detected GPU).
"""
from __future__ import annotations

import json
import os
import subprocess
import threading
import time
import urllib.error
import urllib.request
from typing import Any

LARGE_DEFAULT = "qwen3:14b"
BIG_PROMPT_CHARS = 12000  # an "auto" prompt longer than this goes to the large model
_STATUS: dict[str, Any] = {"large_model": "", "large": "not checked", "small": "", "gpu_mb": 0, "gpu": "", "pulling": ""}
_LOCK = threading.Lock()


def large_name() -> str:
    v = (os.environ.get("PA_LARGE_MODEL", LARGE_DEFAULT) or "").strip()
    return "" if v.lower() in ("off", "none", "0", "no") else v


def _windows_gpus() -> list[tuple[str, int]]:
    """(name, dedicated memory in MB) of every display adapter, from the Windows registry. Works for AMD, Intel and NVIDIA;
    unlike WMI's AdapterRAM it is not capped at 4 GB."""
    out: list[tuple[str, int]] = []
    try:
        import winreg  # Windows only
        base = r"SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}"
        with winreg.OpenKey(winreg.HKEY_LOCAL_MACHINE, base) as k:
            i = 0
            while True:
                try:
                    sub = winreg.EnumKey(k, i)
                except OSError:
                    break
                i += 1
                if not sub.isdigit():
                    continue
                try:
                    with winreg.OpenKey(k, sub) as sk:
                        name = str(winreg.QueryValueEx(sk, "DriverDesc")[0])
                        try:
                            raw = winreg.QueryValueEx(sk, "HardwareInformation.qwMemorySize")[0]
                        except OSError:
                            raw = winreg.QueryValueEx(sk, "HardwareInformation.MemorySize")[0]
                        mem = int.from_bytes(raw, "little") if isinstance(raw, (bytes, bytearray)) else int(raw)
                        out.append((name, mem // (1024 * 1024)))
                except (OSError, ValueError):
                    continue
    except Exception:
        pass
    return out


def gpu_info() -> tuple[str, int]:
    """(name, dedicated memory MB) of the biggest GPU: NVIDIA through nvidia-smi, AMD/Intel through the Windows registry."""
    best: tuple[str, int] = ("", 0)
    try:
        out = subprocess.run(["nvidia-smi", "--query-gpu=name,memory.total", "--format=csv,noheader,nounits"],
                             capture_output=True, text=True, timeout=8, creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0)).stdout
        for line in out.splitlines():
            nm, _, mem = line.rpartition(",")
            if mem.strip().isdigit() and int(mem) > best[1]:
                best = (nm.strip(), int(mem))
    except Exception:
        pass
    for nm, mem in _windows_gpus():
        if mem > best[1]:
            best = (nm, mem)
    return best


def gpu_vram_mb() -> int:
    """Dedicated memory of the biggest GPU in MB (0 when none can be read)."""
    return gpu_info()[1]


def _has(names: list[str], want: str) -> str:
    for n in names:
        if n == want:
            return n
    for n in names:
        if n.startswith(want + "-") or n.startswith(want + ":"):
            return n
    return ""


def large_installed(names: list[str]) -> str:
    lg = large_name()
    return _has(names, lg) if lg else ""


def choose(tier: str, prompt_chars: int, names: list[str], small: str) -> str:
    """tier: "small" | "large" | "auto" (long prompts go large). Falls back to `small` when the large model is not installed."""
    big = large_installed(names)
    if big and big != small and (tier == "large" or (tier == "auto" and prompt_chars > BIG_PROMPT_CHARS)):
        return big
    return small


def status() -> dict[str, Any]:
    with _LOCK:
        return dict(_STATUS)


def _set(**kw: Any) -> None:
    with _LOCK:
        _STATUS.update(kw)


def _tags(url: str) -> list[str] | None:
    try:
        with urllib.request.urlopen(f"{url}/api/tags", timeout=4) as r:
            return [m.get("name", "") for m in json.loads(r.read().decode("utf-8")).get("models", []) if m.get("name")]
    except Exception:
        return None


def pull(url: str, model: str, say: Any = print) -> bool:
    """Downloads a model through Ollama's API, printing progress about every 10 %."""
    _set(pulling=model)
    say(f"[models] downloading {model} (first time only, this can take a while)...")
    last = -10
    ok = False
    try:
        req = urllib.request.Request(f"{url}/api/pull", data=json.dumps({"name": model, "stream": True}).encode("utf-8"),
                                     headers={"Content-Type": "application/json"}, method="POST")
        with urllib.request.urlopen(req, timeout=3600) as resp:
            for raw in resp:
                try:
                    j = json.loads(raw.decode("utf-8"))
                except Exception:
                    continue
                if j.get("error"):
                    say(f"[models] {model}: {j['error']}")
                    return False
                if j.get("total") and j.get("completed") is not None:
                    pct = int(j["completed"] * 100 / j["total"])
                    if pct - last >= 10:
                        last = pct - pct % 10
                        _set(large=f"downloading {pct}%" if model == large_name() else _STATUS["large"])
                        say(f"[models] {model}: {pct}%")
                if j.get("status") == "success":
                    ok = True
    except Exception as exc:
        say(f"[models] could not download {model}: {type(exc).__name__}")
    finally:
        _set(pulling="")
    if ok:
        say(f"[models] {model} is ready.")
    return ok


def ensure(url: str, small_model: str, say: Any = print, wait_s: int = 150) -> None:
    """Background job at server start: make sure a small model exists and, on a capable GPU, the large one."""
    names = None
    deadline = time.time() + wait_s
    while time.time() < deadline:
        names = _tags(url)
        if names is not None:
            break
        time.sleep(5)
    if names is None:
        _set(large="Ollama is not running")
        return
    lg = large_name()
    gpu_name, vram = gpu_info()
    _set(large_model=lg, gpu_mb=vram, gpu=gpu_name, small=small_model)
    say(f"[models] GPU: {gpu_name or 'not detected'} ({vram} MB)")
    if not names:  # nothing installed at all: get the small one first so chat works
        if not pull(url, small_model, say):
            return
        names = _tags(url) or []
    if not lg:
        _set(large="off (PA_LARGE_MODEL=off)")
        return
    if large_installed(names):
        _set(large="ready")
        say(f"[models] large model {lg} ready; small model handles quick tasks.")
        return
    min_vram = int(os.environ.get("PA_LARGE_MIN_VRAM_MB", "11500") or 11500)
    if vram < min_vram and os.environ.get("PA_FORCE_LARGE", "") != "1":
        _set(large=f"not installed: needs a GPU with about {min_vram // 1024} GB (found {vram // 1024 if vram else 'none'} GB{', ' + gpu_name if gpu_name else ''}); using {small_model}")
        say(f"[models] {lg} skipped: GPU memory {vram} MB is below {min_vram} MB. Set PA_FORCE_LARGE=1 to install it anyway.")
        say("[models] (If this is wrong, run: ollama ps  while a chat runs; it shows how much runs on the GPU.)")
        return
    _set(large="downloading 0%")
    if pull(url, lg, say):
        _set(large="ready")
    else:
        _set(large=f"download of {lg} failed (will retry next start)")


def start(url: str, small_model: str, say: Any = print) -> threading.Thread:
    t = threading.Thread(target=lambda: ensure(url, small_model, say), daemon=True, name="models-ensure")
    t.start()
    return t
