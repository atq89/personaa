"""Reversible PII masking/unmasking before calling external AI models."""
from __future__ import annotations

import re
from typing import Iterable


def mask_pii(text: str, known_names: Iterable[str] = ()) -> tuple[str, dict[str, str]]:
    """Replace emails, phone numbers, long IDs, and known names with reversible tokens."""
    token_map: dict[str, str] = {}
    out = text
    counters = {"EMAIL": 1, "PHONE": 1, "ID": 1, "PERSON": 1}

    def _register(prefix: str, real_val: str) -> str:
        for tok, existing in token_map.items():
            if existing == real_val:
                return tok
        idx = counters[prefix]
        counters[prefix] = idx + 1
        tok = f"[{prefix}_{idx}]"
        token_map[tok] = real_val
        return tok

    out = re.sub(
        r"\b[\w.+-]+@[\w-]+\.[\w.-]+\b",
        lambda m: _register("EMAIL", m.group(0)),
        out,
    )

    def _phone_repl(m: re.Match[str]) -> str:
        raw = m.group(0)
        digits = re.sub(r"\D", "", raw)
        if len(digits) < 7 or len(digits) > 16:
            return raw
        if re.match(r"^\d{4}-\d{2}-\d{2}$", raw.strip()):
            return raw
        return _register("PHONE", raw)

    out = re.sub(r"(?<!\w)(?:\+?\d[\d\s\-()]{6,16}\d)(?!\w)", _phone_repl, out)
    out = re.sub(r"\b\d{8,20}\b", lambda m: _register("ID", m.group(0)), out)

    cleaned_names = sorted(
        {n.strip() for n in known_names if n and len(n.strip()) >= 2},
        key=len,
        reverse=True,
    )
    for name in cleaned_names:
        rx = re.compile(rf"(?<!\w){re.escape(name)}(?!\w)", re.IGNORECASE)
        if rx.search(out):
            tok = _register("PERSON", name)
            out = rx.sub(tok, out)

    return out, token_map


def unmask_pii(text: str, token_map: dict[str, str]) -> str:
    """Restore masked placeholders back to the real values for local display."""
    out = text
    for tok, real_val in token_map.items():
        out = out.replace(tok, real_val)
    return out
