"""Builds and edits real Word, PowerPoint and Excel files on the PC.

Folder layout (under backend/data/documents/):
    templates/   .docx / .pptx / .xlsx templates. Built-in ones (letter, memo, report, deck, tracker, budget, comparison) are
                 written here on first use, so you can open them, restyle them, or drop in your own with the same name.
    files/       every file made so far, plus any file you drop in yourself. A later request that names the same file updates
                 THIS file (a copy of the old version goes to versions/) instead of making a new one.
    versions/    older copies, one per update.
    index.json   what was made (name, kind, template, version, dates).

The language model is passed in as a function, so this module has no network or server code and can be tested alone.
Library imports are lazy: without python-docx / python-pptx / openpyxl the module still imports and says what to install.
"""
from __future__ import annotations

import copy
import json
import re
import shutil
import threading
import time
from pathlib import Path
from typing import Any, Callable

import docstyle
import lexicon

LLM = Callable[[str], str]

KINDS = ("docx", "pptx", "xlsx")  # the kinds this module can build and edit
READ_KINDS = KINDS + ("pdf", "txt", "md", "csv", "png", "jpg", "jpeg", "webp", "bmp", "tif", "tiff")  # files in files/ that can also be found, read and summarized
BUILTIN_TEMPLATES = {
    "letter": "docx", "memo": "docx", "report": "docx",
    "deck": "pptx",
    "tracker": "xlsx", "budget": "xlsx", "comparison": "xlsx",
    "proposal": "docx", "minutes": "docx", "resume": "docx", "press-release": "docx", "agenda": "docx", "checklist": "docx",
    "pitch": "pptx", "training": "pptx", "status": "pptx",
    "project-plan": "xlsx", "inventory": "xlsx", "timesheet": "xlsx", "kpi": "xlsx",
}
DEFAULT_THEME = {"deck": "professional", "status": "professional", "pitch": "vibrant", "training": "modern"}  # PowerPoint templates only
_MIME = {
    "docx": "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
    "pptx": "application/vnd.openxmlformats-officedocument.presentationml.presentation",
    "xlsx": "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
    "pdf": "application/pdf",
    "txt": "text/plain; charset=utf-8",
    "md": "text/markdown; charset=utf-8",
    "csv": "text/csv; charset=utf-8",
    "png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg", "webp": "image/webp", "bmp": "image/bmp", "tif": "image/tiff", "tiff": "image/tiff",
}


class DocError(Exception):
    """A plain-language problem; `ar` is the same message in Arabic when there is one."""

    def __init__(self, msg: str, ar: str = "") -> None:
        super().__init__(msg)
        self.ar = ar


def mime_for(kind: str) -> str:
    return _MIME.get(kind, "application/octet-stream")


def _need(pkg: str, module: str) -> Any:
    try:
        return __import__(module, fromlist=["*"])
    except ImportError as exc:  # pragma: no cover - depends on the PC
        raise DocError(f"{pkg} is not installed on the PC. Run: pip install {pkg}", f"المكتبة {pkg} غير مثبتة على الكمبيوتر. شغّل: pip install {pkg}") from exc


# --------------------------------------------------------------------------- folders and index

_INDEX_LOCK = threading.RLock()


class Library:
    def __init__(self, root: Path) -> None:
        self.root = Path(root)
        self.templates = self.root / "templates"
        self.files = self.root / "files"
        self.versions = self.root / "versions"
        self.index_path = self.root / "index.json"
        for d in (self.templates, self.files, self.versions):
            d.mkdir(parents=True, exist_ok=True)

    # index ---------------------------------------------------------------
    def _load(self) -> list[dict[str, Any]]:
        try:
            data = json.loads(self.index_path.read_text(encoding="utf-8"))
            return data if isinstance(data, list) else []
        except Exception:
            return []

    def _save(self, items: list[dict[str, Any]]) -> None:
        self.index_path.write_text(json.dumps(items, ensure_ascii=False, indent=1), encoding="utf-8")

    def list_files(self) -> list[dict[str, Any]]:
        """Indexed files plus any file the user dropped into files/ (picked up here)."""
        items = [i for i in self._load() if (self.files / i.get("file", "")).exists()]
        known = {i["file"] for i in items}
        changed = len(items) != len(self._load())
        for p in sorted(self.files.iterdir()):
            ext = p.suffix.lower().lstrip(".")
            if p.is_file() and ext in READ_KINDS and p.name not in known and not p.name.startswith("~$"):
                items.append({"id": _new_id(items), "file": p.name, "name": p.stem, "kind": ext, "template": "", "version": 1,
                              "created": _now(), "updated": _now(), "title": p.stem, "source": "dropped in"})
                changed = True
        if changed:
            self._save(items)
        for i in items:
            try:
                i["size"] = (self.files / i["file"]).stat().st_size
            except OSError:
                i["size"] = 0
        return items

    def get(self, ref: str | int) -> dict[str, Any] | None:
        ref_s = str(ref).strip().lower()
        for i in self.list_files():
            if str(i["id"]) == ref_s or i["file"].lower() == ref_s or i["name"].lower() == ref_s:
                return i
        return None

    def put(self, entry: dict[str, Any]) -> dict[str, Any]:
        with _INDEX_LOCK:
            return self._put(entry)

    def _put(self, entry: dict[str, Any]) -> dict[str, Any]:
        items = self._load()
        for n, i in enumerate(items):
            if i.get("id") == entry.get("id"):
                items[n] = entry
                break
        else:
            items.append(entry)
        self._save(items)
        return entry

    def new_id(self) -> int:
        return _new_id(self._load())

    def unique_file(self, stem: str, ext: str) -> str:
        stem = safe_name(stem) or "document"
        name, n = f"{stem}.{ext}", 2
        while (self.files / name).exists():
            name = f"{stem} ({n}).{ext}"
            n += 1
        return name

    # templates -------------------------------------------------------------
    def list_templates(self) -> list[dict[str, str]]:
        ensure_templates(self)
        out = []
        for p in sorted(self.templates.iterdir()):
            ext = p.suffix.lower().lstrip(".")
            if p.is_file() and ext in KINDS and not p.name.startswith("~$"):
                out.append({"name": p.stem, "kind": ext, "builtin": p.stem in BUILTIN_TEMPLATES, "file": p.name})
        return out

    def find_template(self, kind: str, wanted: str = "") -> Path:
        ensure_templates(self)
        wanted = (wanted or "").strip().lower()
        cands = [p for p in self.templates.iterdir() if p.suffix.lower() == f".{kind}" and not p.name.startswith("~$")]
        for p in cands:
            if wanted and p.stem.lower() == wanted:
                return p
        for p in cands:
            if wanted and wanted in p.stem.lower():
                return p
        default = {"docx": "report", "pptx": "deck", "xlsx": "tracker"}[kind]
        for p in cands:
            if p.stem.lower() == default:
                return p
        if cands:
            return cands[0]
        raise DocError(f"No {kind} template found in {self.templates}")


def _now() -> str:
    return time.strftime("%Y-%m-%dT%H:%M:%S")


def _new_id(items: list[dict[str, Any]]) -> int:
    return max([int(i.get("id", 0)) for i in items] + [0]) + 1


def safe_name(s: str) -> str:
    s = re.sub(r"[^\w؀-ۿ .\-]", " ", s or "", flags=re.UNICODE)
    return re.sub(r"\s+", " ", s).strip(" .")[:60]


def has_arabic(text: str) -> bool:
    return bool(re.search(r"[؀-ۿ]", text or ""))


# --------------------------------------------------------------------------- built-in templates

def ensure_templates(lib: Library) -> None:
    """Writes the built-in templates that are missing. Existing files (yours) are never overwritten."""
    for stem, kind in BUILTIN_TEMPLATES.items():
        path = lib.templates / f"{stem}.{kind}"
        if path.exists():
            continue
        try:
            {"docx": _make_docx_template, "pptx": _make_pptx_template, "xlsx": _make_xlsx_template}[kind](stem, path)
        except DocError:
            raise
        except Exception as exc:  # pragma: no cover
            raise DocError(f"Could not write template {path.name}: {exc}") from exc


def _make_docx_template(stem: str, path: Path) -> None:
    docx = _need("python-docx", "docx")
    from docx.shared import Pt, Cm, RGBColor  # type: ignore
    d = docx.Document()
    sec = d.sections[0]
    sec.left_margin = sec.right_margin = Cm(2.3)
    sec.top_margin = sec.bottom_margin = Cm(2.2)
    st = d.styles["Normal"]
    st.font.name = "Calibri"
    st.font.size = Pt(11)
    for name, size in (("Heading 1", 16), ("Heading 2", 13), ("Title", 24)):
        try:
            d.styles[name].font.name = "Calibri"
            d.styles[name].font.size = Pt(size)
            d.styles[name].font.color.rgb = RGBColor(0x1F, 0x3A, 0x5F)
        except KeyError:
            pass
    if stem == "letter":
        for line in ("{{from}}", "{{date}}", "", "{{to}}", "", "Subject: {{subject}}", "", "{{greeting}}", "{{body}}", "", "{{closing}}", "", "{{sender}}"):
            d.add_paragraph(line)
    elif stem == "memo":
        d.add_paragraph("{{title}}", style="Title")
        t = d.add_table(rows=4, cols=2)
        for r, (k, v) in enumerate((("To", "{{to}}"), ("From", "{{from}}"), ("Date", "{{date}}"), ("Subject", "{{subject}}"))):
            t.cell(r, 0).text = k
            t.cell(r, 1).text = v
            for run in t.cell(r, 0).paragraphs[0].runs:
                run.bold = True
        d.add_paragraph("")
        d.add_paragraph("{{body}}")
    else:  # report
        d.add_paragraph("{{title}}", style="Title")
        d.add_paragraph("{{subtitle}}")
        d.add_paragraph("{{date}}")
        d.add_paragraph("")
        d.add_paragraph("{{body}}")
    d.save(str(path))


def _make_pptx_template(stem: str, path: Path) -> None:
    pptx = _need("python-pptx", "pptx")
    from pptx.util import Inches  # type: ignore
    prs = pptx.Presentation()
    prs.slide_width, prs.slide_height = Inches(13.333), Inches(7.5)
    prs.save(str(path))


def _make_xlsx_template(stem: str, path: Path) -> None:
    openpyxl = _need("openpyxl", "openpyxl")
    wb = openpyxl.Workbook()
    ws = wb.active
    ws.title = "Data"
    headers = {
        "tracker": ["#", "Item", "Owner", "Status", "Due date", "Notes"],
        "budget": ["Category", "Item", "Planned", "Actual", "Difference"],
        "comparison": ["Criteria", "Option A", "Option B", "Option C"],
        "project-plan": ["#", "Task", "Owner", "Start", "End", "Status", "% done"],
        "inventory": ["SKU", "Item", "Location", "Quantity", "Unit cost", "Value"],
        "timesheet": ["Date", "Task", "Hours", "Notes"],
        "kpi": ["KPI", "Target", "Actual", "Variance", "Status"],
    }[stem]
    _style_header(ws, 1, headers)
    wb.create_sheet("Summary")
    wb.save(str(path))


def _style_header(ws: Any, row: int, headers: list[str]) -> None:
    from openpyxl.styles import Alignment, Font, PatternFill  # type: ignore
    for c, h in enumerate(headers, 1):
        cell = ws.cell(row=row, column=c, value=h)
        cell.font = Font(bold=True, color="FFFFFF")
        cell.fill = PatternFill("solid", fgColor="1F3A5F")
        cell.alignment = Alignment(horizontal="center", vertical="center", wrap_text=True)
        ws.column_dimensions[cell.column_letter].width = max(14, min(40, len(str(h)) + 6))


# --------------------------------------------------------------------------- LLM planning (JSON in, JSON out)

def _json_from(raw: str) -> Any:
    raw = (raw or "").strip()
    raw = re.sub(r"<think>[\s\S]*?</think>", "", raw)
    raw = re.sub(r"^```(?:json)?|```$", "", raw.strip(), flags=re.M).strip()
    pairs = (("{", "}"), ("[", "]"))
    if 0 <= raw.find("[") < (raw.find("{") if raw.find("{") >= 0 else len(raw)):
        pairs = (("[", "]"), ("{", "}"))  # a JSON array that holds a single object must come back as the array
    for opener, closer in pairs:
        a, b = raw.find(opener), raw.rfind(closer)
        if a != -1 and b > a:
            try:
                return json.loads(raw[a:b + 1])
            except Exception:
                continue
    return None


_SCHEMA = {
    "docx": (
        '{"title":"","subtitle":"","date":"","to":"","from":"","subject":"","greeting":"","closing":"","sender":"",'
        '"sections":[{"heading":"","paragraphs":[""],"bullets":[""],"numbered":[""],"table":{"headers":[""],"rows":[[""]]}}]}'
    ),
    "pptx": (
        '{"title":"","subtitle":"","slides":[{"title":"","bullets":[""],"notes":"","table":{"headers":[""],"rows":[[""]]}}]}'
    ),
    "xlsx": (
        '{"sheets":[{"name":"Data","headers":[""],"rows":[["",1,2]],"totals":true,'
        '"chart":{"type":"bar","title":"","label_column":1,"value_columns":[2]}}]}'
    ),
}
_STYLE_HINT = {
    ("docx", "letter"): "A formal business letter: fill to, from, date, subject, greeting, closing, sender; put the letter in ONE section with no heading, one paragraph per entry.",
    ("docx", "memo"): "An internal memo: fill to, from, date, subject; sections with short headings; purpose first, then details, then actions.",
    ("docx", "report"): "A report or proposal: title, subtitle, an executive summary section first, numbered-feeling headings, a table only where figures are compared, and a final 'Next steps' section.",
    ("pptx", "deck"): "10-12 slides unless told otherwise: opening, agenda, 6-8 content slides (one message per slide, at most 5 short bullets each), key numbers, recommendation / next steps, closing. Notes for each slide.",
    ("xlsx", "tracker"): "A tracker: columns #, Item, Owner, Status, Due date, Notes (adapt to the request). No totals row unless numbers are summed.",
    ("xlsx", "budget"): "A budget: Category, Item, Planned, Actual, Difference. totals true. Difference as the formula =D{row}-C{row}. Add a chart of Planned vs Actual per category.",
    ("docx", "proposal"): "A business proposal: title, subtitle, executive summary, the need / background, proposed solution, scope and deliverables, timeline (table), pricing (table, only figures the request gives), why us, next steps.",
    ("docx", "minutes"): "Meeting minutes: title, then sections: Date and attendees (paragraph), Agenda, Discussion (short bullets per item), Decisions, Action items as a table with columns Action, Owner, Due date.",
    ("docx", "resume"): "A one-to-two page resume / CV: title = the person's name, subtitle = headline; sections Summary, Experience (bullets with results), Education, Skills, Languages. Never invent employers, dates or qualifications; use [placeholders].",
    ("docx", "press-release"): "A press release: title = headline, subtitle = one-line summary, date, then dateline paragraph, 3-4 body paragraphs, a quote from [SPOKESPERSON], 'About [COMPANY]' section, media contact placeholder.",
    ("docx", "agenda"): "A meeting agenda: title, a section with date/time/place/attendees, then a numbered agenda with time slots and owners (a table with Time, Topic, Owner), then 'Preparation needed'.",
    ("docx", "checklist"): "A checklist or SOP: title, purpose and scope, then sections whose steps are short numbered or bullet items, ending with 'Sign-off' (a table with Name, Role, Date).",
    ("pptx", "pitch"): "A pitch deck of 10-12 slides: title, problem, solution, market, product, how it works, traction/proof, business model, competition, team, the ask / next steps. One message per slide, at most 4 short bullets.",
    ("pptx", "training"): "A training deck: title, objectives, agenda, 5-8 lesson slides (concept, short example, takeaway), a practice/quiz slide, summary, resources. Notes with the speaker script.",
    ("pptx", "status"): "A project status deck of 6-8 slides: summary (RAG status), progress vs plan, milestones, key numbers, risks and issues, decisions needed, next steps.",
    ("xlsx", "project-plan"): "A project plan: columns #, Task, Owner, Start, End, Status, % done; group phases as rows; no invented dates (use [date]) unless given.",
    ("xlsx", "inventory"): "An inventory list: SKU, Item, Location, Quantity, Unit cost, Value; Value as the formula =D{row}*E{row}; totals true.",
    ("xlsx", "timesheet"): "A timesheet: Date, Task, Hours, Notes; totals true.",
    ("xlsx", "kpi"): "A KPI scorecard: KPI, Target, Actual, Variance (=D{row}-C{row}), Status; add a bar chart of Target vs Actual.",
    ("xlsx", "comparison"): "A comparison matrix: a Criteria column and one column per option, plus a final 'Total' or 'Verdict' row. Scores as numbers where possible.",
}


def plan_create_prompt(kind: str, template: str, brief: str, lang_ar: bool, facts: str = "", visuals: bool = False) -> str:
    hint = _STYLE_HINT.get((kind, template), "")
    if template in BUILTIN_TEMPLATES:
        hint += f' Also add "theme": the best fit for the audience, one of: {", ".join(docstyle.THEMES)}.'
    if visuals and kind in ("docx", "pptx"):
        hint += (' VISUALS: where a picture or chart really helps, add to a slide/section: "chart":{"type":"bar|line|pie","title":"","categories":[""],'
                 '"series":[{"name":"","values":[0]}]} using ONLY numbers the request gives (never invent data), and/or "image":{"query":"2-5 plain English words for a generic stock photo, '
                 'no names or confidential terms","caption":""}. At most 5 images in the whole file.')
    return (
        "You write the CONTENT of a business file as JSON. Output ONLY the JSON, no commentary.\n"
        f"File type: {kind}. Template: {template or 'default'}. {hint}\n"
        f"Language of all text: {'Arabic (clear professional Modern Standard Arabic, Gulf business tone)' if lang_ar else 'English (clear professional business English)'}.\n"
        "Rules: never invent figures, names, dates or quantities that the request does not give; use [placeholders] such as [AMOUNT] where something is missing. "
        "Keep bullets short. Do not add keys that are not in the schema.\n"
        f"JSON schema (fill what applies, leave the rest empty): {_SCHEMA[kind]}\n\n"
        f"REQUEST:\n{brief.strip()}\n" + (f"\nFACTS GIVEN:\n{facts.strip()}\n" if facts.strip() else "")
    )


def plan_update_prompt(kind: str, outline: str, instruction: str, lang_ar: bool) -> str:
    ops = {
        "docx": '{"op":"replace","p":12,"text":""} | {"op":"insert_after","p":12,"style":"Normal|Heading 1|Heading 2|List Bullet|List Number","text":""} | {"op":"delete","p":5} | '
                '{"op":"set_cell","t":0,"r":1,"c":2,"text":""} | {"op":"add_row","t":0,"cells":[""]} | {"op":"replace_text","find":"","replace":""} | '
                '{"op":"append_section","heading":"","paragraphs":[""],"bullets":[""]}',
        "pptx": '{"op":"replace_text","find":"","replace":""} | {"op":"set_title","slide":2,"text":""} | {"op":"set_body","slide":2,"bullets":[""]} | '
                '{"op":"add_slide","after":3,"title":"","bullets":[""],"notes":""} | {"op":"delete_slide","slide":4} | {"op":"set_notes","slide":2,"text":""}',
        "xlsx": '{"op":"set_cell","sheet":"Data","ref":"C5","value":""} | {"op":"append_row","sheet":"Data","values":[""]} | {"op":"add_sheet","name":"","headers":[""],"rows":[[""]]} | '
                '{"op":"replace_text","find":"","replace":""} | {"op":"delete_row","sheet":"Data","row":5}',
    }[kind]
    return (
        "You edit an EXISTING file by listing small changes. Output ONLY a JSON object {\"ops\":[ ...operations... ]}, nothing else.\n"
        "Change only what the instruction asks; keep everything else exactly as it is. Use the numbers in the outline to point at the item to change. "
        "Never invent figures that the instruction does not give. "
        f"Write new text in {'Arabic' if lang_ar else 'English'} unless the surrounding text of the file uses another language.\n"
        f"Allowed operations: {ops}\n\n"
        f"FILE OUTLINE:\n{outline}\n\nINSTRUCTION:\n{instruction.strip()}\n"
    )


# --------------------------------------------------------------------------- normalising what the model returned

def _s(v: Any, n: int = 4000) -> str:
    return str(v if v is not None else "").strip()[:n]


def _list(v: Any, limit: int = 60) -> list[str]:
    if isinstance(v, str):
        v = [x for x in re.split(r"\n+", v) if x.strip()]
    return [_s(x, 1200) for x in (v if isinstance(v, list) else []) if _s(x)][:limit]


def _table(v: Any) -> dict[str, Any] | None:
    if not isinstance(v, dict):
        return None
    headers = _list(v.get("headers"), 12)
    rows = []
    for r in (v.get("rows") if isinstance(v.get("rows"), list) else [])[:80]:
        if isinstance(r, list):
            rows.append([_s(x, 300) for x in r][:12])
    return {"headers": headers, "rows": rows} if (headers or rows) else None


def fallback_spec(kind: str, brief: str) -> dict[str, Any]:
    """Used when the model returns nothing usable: a clean file with the request as its content, never an error."""
    lines = [l.strip() for l in brief.strip().splitlines() if l.strip()]
    title = (lines[0] if lines else "Document")[:90]
    if kind == "docx":
        return {"title": title, "sections": [{"heading": "", "paragraphs": lines[1:] or [brief.strip()[:1500]], "bullets": [], "numbered": [], "table": None}]}
    if kind == "pptx":
        return {"title": title, "subtitle": "", "slides": [{"title": "Overview", "bullets": [l[:120] for l in lines[1:6]] or [brief.strip()[:120]], "notes": "", "table": None}]}
    return {"sheets": [{"name": "Data", "headers": ["Item", "Notes"], "rows": [[l[:80], ""] for l in lines[:20]] or [["", ""]], "totals": False, "chart": None}]}


def normalize_spec(kind: str, data: Any, brief: str) -> dict[str, Any]:
    if not isinstance(data, dict) or not data:
        return fallback_spec(kind, brief)
    if kind == "docx":
        secs = []
        for s in (data.get("sections") if isinstance(data.get("sections"), list) else [])[:30]:
            if not isinstance(s, dict):
                continue
            sec = {"heading": _s(s.get("heading"), 160), "paragraphs": _list(s.get("paragraphs")), "bullets": _list(s.get("bullets")),
                   "numbered": _list(s.get("numbered")), "table": _table(s.get("table")),
                   "chart": docstyle.norm_chart(s.get("chart")), "image": docstyle.norm_image(s.get("image"))}
            if sec["heading"] or sec["paragraphs"] or sec["bullets"] or sec["numbered"] or sec["table"] or sec["chart"]:
                secs.append(sec)
        spec = {k: _s(data.get(k), 300) for k in ("title", "subtitle", "date", "to", "from", "subject", "greeting", "closing", "sender")}
        spec["sections"] = secs
        spec["theme"] = str(data.get("theme") or "").lower() if str(data.get("theme") or "").lower() in docstyle.THEMES else ""
        if not secs and not spec["title"]:
            return fallback_spec(kind, brief)
        return spec
    if kind == "pptx":
        slides = []
        for s in (data.get("slides") if isinstance(data.get("slides"), list) else [])[:40]:
            if isinstance(s, dict) and (_s(s.get("title")) or _list(s.get("bullets")) or docstyle.norm_chart(s.get("chart"))):
                slides.append({"title": _s(s.get("title"), 140), "bullets": _list(s.get("bullets"), 8), "notes": _s(s.get("notes"), 1500), "table": _table(s.get("table")),
                               "chart": docstyle.norm_chart(s.get("chart")), "image": docstyle.norm_image(s.get("image"))})
        if not slides and not _s(data.get("title")):
            return fallback_spec(kind, brief)
        th = str(data.get("theme") or "").lower()
        return {"title": _s(data.get("title"), 140), "subtitle": _s(data.get("subtitle"), 200), "slides": slides, "theme": th if th in docstyle.THEMES else ""}
    sheets = []
    for sh in (data.get("sheets") if isinstance(data.get("sheets"), list) else [])[:8]:
        if not isinstance(sh, dict):
            continue
        headers = _list(sh.get("headers"), 20)
        rows = []
        for r in (sh.get("rows") if isinstance(sh.get("rows"), list) else [])[:500]:
            if isinstance(r, list):
                rows.append([_cell(x) for x in r][:20])
        if headers or rows:
            ch = sh.get("chart") if isinstance(sh.get("chart"), dict) else None
            sheets.append({"name": re.sub(r"[\\/*?:\[\]]", " ", _s(sh.get("name"), 31) or "Data")[:31], "headers": headers, "rows": rows,
                           "totals": bool(sh.get("totals")), "chart": ch})
    th = str(data.get("theme") or "").lower()
    return {"sheets": sheets, "theme": th if th in docstyle.THEMES else ""} if sheets else fallback_spec(kind, brief)


def _cell(v: Any) -> Any:
    if isinstance(v, (int, float)) and not isinstance(v, bool):
        return v
    s = _s(v, 500)
    if re.fullmatch(r"-?\d+(\.\d+)?", s):
        return float(s) if "." in s else int(s)
    return s


# --------------------------------------------------------------------------- Word

def _set_rtl(p: Any) -> None:
    from docx.oxml import OxmlElement  # type: ignore
    from docx.oxml.ns import qn  # type: ignore
    pPr = p._p.get_or_add_pPr()
    if pPr.find(qn("w:bidi")) is None:
        pPr.append(OxmlElement("w:bidi"))
    # no explicit alignment: in a right-to-left paragraph the default "start" edge is already the right-hand side
    # (an explicit "right" would be mirrored by Word and land on the left).
    for r in p.runs:
        rPr = r._r.get_or_add_rPr()
        if rPr.find(qn("w:rtl")) is None:
            rPr.append(OxmlElement("w:rtl"))


def _style_or_none(doc: Any, name: str) -> str | None:
    try:
        doc.styles[name]
        return name
    except KeyError:
        return None


def _replace_in_paragraph(p: Any, mapping: dict[str, str]) -> bool:
    text = "".join(r.text for r in p.runs) if p.runs else p.text
    if "{{" not in text:
        return False
    new = text
    for k, v in mapping.items():
        new = new.replace("{{" + k + "}}", v)
    new = re.sub(r"\{\{\w+\}\}", "", new)
    if new == text:
        return False
    if p.runs:
        p.runs[0].text = new
        for r in p.runs[1:]:
            r.text = ""
    else:
        p.add_run(new)
    return True


def _add_docx_table(doc: Any, tbl: dict[str, Any], before: Any, rtl: bool) -> None:
    headers, rows = tbl["headers"], tbl["rows"]
    ncols = max([len(headers)] + [len(r) for r in rows] + [1])
    t = doc.add_table(rows=(1 if headers else 0) + len(rows), cols=ncols)
    st = _style_or_none(doc, "Table Grid")
    if st:
        t.style = st
    r0 = 0
    if headers:
        for c, h in enumerate(headers):
            cell = t.cell(0, c)
            cell.text = h
            for run in cell.paragraphs[0].runs:
                run.bold = True
        r0 = 1
    for r, row in enumerate(rows):
        for c in range(ncols):
            t.cell(r0 + r, c).text = row[c] if c < len(row) else ""
    if rtl:
        for row in t.rows:
            for cell in row.cells:
                for p in cell.paragraphs:
                    _set_rtl(p)
    before._p.addprevious(t._tbl)


def _fill_body(doc: Any, marker: Any, sections: list[dict[str, Any]], rtl: bool, letter: bool,
               images: dict[str, dict[str, str]] | None = None, theme_name: str = "") -> None:
    """Inserts the sections before `marker` (a paragraph), then removes the marker."""
    def para(text: str, style: str | None = None) -> Any:
        p = marker.insert_paragraph_before(text, style=style)
        if rtl:
            _set_rtl(p)
        return p
    for sec in sections:
        if sec["heading"]:
            para(sec["heading"], _style_or_none(doc, "Heading 1"))
        for t in sec["paragraphs"]:
            para(t)
        for t in sec["bullets"]:
            para(t, _style_or_none(doc, "List Bullet"))
        for t in sec["numbered"]:
            para(t, _style_or_none(doc, "List Number"))
        if sec.get("table"):
            _add_docx_table(doc, sec["table"], marker, rtl)
            para("")
        img = (images or {}).get((sec.get("image") or {}).get("query", "")) if sec.get("image") else None
        if img:
            from docx.shared import Cm, Pt  # type: ignore
            pp = para("")
            pp.add_run().add_picture(img["path"], width=Cm(14))
            cap = para("Image: " + img["credit"][:170])
            for r in cap.runs:
                r.italic = True
                r.font.size = Pt(8)
        if sec.get("chart"):
            from docx.shared import Cm  # type: ignore
            png = docstyle.chart_png(sec["chart"], docstyle.theme(theme_name or "professional"))
            if png:
                import io as _io
                para("").add_run().add_picture(_io.BytesIO(png), width=Cm(15))
            else:  # Arabic labels cannot be drawn as a picture here: give the numbers as a table instead
                ch = sec["chart"]
                _add_docx_table(doc, {"headers": [""] + [x["name"] or f"Series {i + 1}" for i, x in enumerate(ch["series"])],
                                      "rows": [[c] + [f"{x['values'][i]:g}" for x in ch["series"]] for i, c in enumerate(ch["categories"])]}, marker, rtl)
                para("")
    marker._p.getparent().remove(marker._p)


def build_docx(template: Path, spec: dict[str, Any], out: Path) -> None:
    docx = _need("python-docx", "docx")
    doc = docx.Document(str(template))
    sample = " ".join([spec.get("title", ""), spec.get("subject", "")] + [t for s in spec["sections"] for t in s["paragraphs"][:2]])
    rtl = has_arabic(sample)
    mapping = {k: spec.get(k, "") for k in ("title", "subtitle", "date", "to", "from", "subject", "greeting", "closing", "sender")}
    if not mapping["date"]:
        mapping["date"] = time.strftime("%d %B %Y")
    paragraphs = list(doc.paragraphs)
    for t in doc.tables:
        for row in t.rows:
            for cell in row.cells:
                paragraphs += list(cell.paragraphs)
    for p in paragraphs:
        if "{{body}}" in p.text:
            continue
        if _replace_in_paragraph(p, mapping) and rtl:
            _set_rtl(p)
    marker = next((p for p in doc.paragraphs if "{{body}}" in p.text), None)
    if marker is None:  # a template without a body marker: content goes at the end
        marker = doc.add_paragraph("")
    else:
        for r in marker.runs:
            r.text = ""
    _fill_body(doc, marker, spec["sections"], rtl, letter=False, images=spec.get("_images"), theme_name=spec.get("_theme", ""))
    # drop paragraphs left empty by unused placeholders at the top (keep one blank line at most)
    prev_blank = False
    for p in list(doc.paragraphs):
        blank = not p.text.strip() and not p._p.xpath(".//w:drawing")
        if blank and prev_blank:
            p._p.getparent().remove(p._p)
        prev_blank = blank
    if spec.get("_theme"):
        docstyle.theme_docx(doc, spec["_theme"])
    doc.save(str(out))


def outline_docx(path: Path) -> str:
    docx = _need("python-docx", "docx")
    doc = docx.Document(str(path))
    lines = []
    for i, p in enumerate(doc.paragraphs):
        if p.text.strip():
            lines.append(f"P{i} [{p.style.name}] {p.text.strip()[:220]}")
    for j, t in enumerate(doc.tables):
        lines.append(f"T{j}: table {len(t.rows)} rows x {len(t.columns)} cols")
        for r, row in enumerate(t.rows[:25]):
            lines.append(f"  T{j}.r{r}: " + " | ".join(c.text.strip()[:40] for c in row.cells))
    return "\n".join(lines)[:9000]


def apply_docx_ops(path: Path, ops: list[dict[str, Any]]) -> list[str]:
    docx = _need("python-docx", "docx")
    doc = docx.Document(str(path))
    done: list[str] = []
    paras = list(doc.paragraphs)  # indices refer to the outline the model saw
    rtl = has_arabic(" ".join(p.text for p in paras[:30]))

    def new_after(ref: Any, text: str, style: str | None) -> Any:
        from docx.text.paragraph import Paragraph  # type: ignore
        from docx.oxml import OxmlElement  # type: ignore
        np_ = OxmlElement("w:p")
        ref._p.addnext(np_)
        p = Paragraph(np_, ref._parent)
        p.add_run(text)
        st = _style_or_none(doc, style) if style else None
        if st:
            p.style = st
        if rtl:
            _set_rtl(p)
        return p

    to_delete = []
    for op in ops:
        kind = op.get("op")
        try:
            if kind == "replace" and 0 <= int(op["p"]) < len(paras):
                p = paras[int(op["p"])]
                text = _s(op.get("text"))
                if p.runs:
                    p.runs[0].text = text
                    for r in p.runs[1:]:
                        r.text = ""
                else:
                    p.add_run(text)
                done.append(f"Changed paragraph {op['p']}")
            elif kind == "insert_after" and 0 <= int(op["p"]) < len(paras):
                new_after(paras[int(op["p"])], _s(op.get("text")), _s(op.get("style")) or None)
                done.append(f"Added a paragraph after {op['p']}")
            elif kind == "delete" and 0 <= int(op["p"]) < len(paras):
                to_delete.append(paras[int(op["p"])])
                done.append(f"Removed paragraph {op['p']}")
            elif kind == "set_cell":
                doc.tables[int(op["t"])].cell(int(op["r"]), int(op["c"])).text = _s(op.get("text"), 600)
                done.append(f"Changed table {op['t']} cell {op['r']},{op['c']}")
            elif kind == "add_row":
                t = doc.tables[int(op["t"])]
                row = t.add_row()
                for c, v in enumerate(_list(op.get("cells"), 20)):
                    if c < len(row.cells):
                        row.cells[c].text = v
                done.append(f"Added a row to table {op['t']}")
            elif kind == "replace_text" and _s(op.get("find")):
                n = 0
                for p in doc.paragraphs + [pp for t in doc.tables for row in t.rows for c in row.cells for pp in c.paragraphs]:
                    if op["find"] in p.text:
                        full = p.text.replace(op["find"], _s(op.get("replace")))
                        if p.runs:
                            p.runs[0].text = full
                            for r in p.runs[1:]:
                                r.text = ""
                        n += 1
                if n:
                    done.append(f"Replaced '{op['find'][:30]}' in {n} place(s)")
            elif kind == "append_section":
                last = doc.add_paragraph("")
                spec = [{"heading": _s(op.get("heading"), 160), "paragraphs": _list(op.get("paragraphs")), "bullets": _list(op.get("bullets")), "numbered": [], "table": None}]
                _fill_body(doc, last, spec, rtl, letter=False)
                done.append(f"Added section '{_s(op.get('heading'))[:40]}'")
        except (KeyError, ValueError, IndexError, TypeError):
            continue
    for p in to_delete:
        p._p.getparent().remove(p._p)
    doc.save(str(path))
    return done


# --------------------------------------------------------------------------- PowerPoint

def _drop_all_slides(prs: Any) -> None:
    sldIdLst = prs.slides._sldIdLst
    for sldId in list(sldIdLst):
        prs.part.drop_rel(sldId.rId)
        sldIdLst.remove(sldId)


def _layout(prs: Any, *names: str, fallback: int) -> Any:
    for n in names:
        for lay in prs.slide_layouts:
            if n in lay.name.lower():
                return lay
    return prs.slide_layouts[min(fallback, len(prs.slide_layouts) - 1)]


def _pptx_rtl(shape: Any) -> None:
    if not getattr(shape, "has_text_frame", False):
        return
    from pptx.enum.text import PP_ALIGN  # type: ignore
    for p in shape.text_frame.paragraphs:
        p._p.get_or_add_pPr().set("rtl", "1")
        p.alignment = PP_ALIGN.RIGHT


def _fill_body_placeholder(slide: Any, bullets: list[str], rtl: bool) -> Any:
    body = None
    for ph in slide.placeholders:
        if ph.placeholder_format.idx != 0 and ph.has_text_frame and ph.placeholder_format.type is not None and "TITLE" not in str(ph.placeholder_format.type):
            body = ph
            break
    if body is None:
        from pptx.util import Inches  # type: ignore
        w = slide.part.package.presentation_part.presentation.slide_width
        body = slide.shapes.add_textbox(Inches(0.8), Inches(1.7), w - Inches(1.6), Inches(4.8))
    tf = body.text_frame
    tf.clear()
    tf.word_wrap = True
    for i, b in enumerate(bullets):
        p = tf.paragraphs[0] if i == 0 else tf.add_paragraph()
        p.text = b
    if rtl:
        _pptx_rtl(body)
    return body


def build_pptx(template: Path, spec: dict[str, Any], out: Path) -> None:
    pptx = _need("python-pptx", "pptx")
    from pptx.util import Inches, Pt  # type: ignore
    prs = pptx.Presentation(str(template))
    if len(prs.slides):
        _drop_all_slides(prs)
    sample = " ".join([spec.get("title", "")] + [s["title"] for s in spec["slides"][:3]])
    rtl = has_arabic(sample)
    title_layout = _layout(prs, "title slide", fallback=0)
    content_layout = _layout(prs, "title and content", "title, content", fallback=1)
    if spec.get("title"):
        s = prs.slides.add_slide(title_layout)
        if s.shapes.title is not None:
            s.shapes.title.text = spec["title"]
            if rtl:
                _pptx_rtl(s.shapes.title)
        for ph in s.placeholders:
            if ph.placeholder_format.idx == 1 and ph.has_text_frame:
                ph.text_frame.text = spec.get("subtitle", "") or time.strftime("%d %B %Y")
                if rtl:
                    _pptx_rtl(ph)
    for sd in spec["slides"]:
        s = prs.slides.add_slide(content_layout)
        if s.shapes.title is not None:
            s.shapes.title.text = sd["title"]
            if rtl:
                _pptx_rtl(s.shapes.title)
        tbl = sd.get("table")
        if tbl and (tbl["headers"] or tbl["rows"]):
            for ph in list(s.placeholders):
                if ph.placeholder_format.idx != 0:
                    ph._element.getparent().remove(ph._element)
            ncols = max([len(tbl["headers"])] + [len(r) for r in tbl["rows"]] + [1])
            nrows = (1 if tbl["headers"] else 0) + len(tbl["rows"])
            w = prs.slide_width
            shape = s.shapes.add_table(max(nrows, 1), ncols, Inches(0.7), Inches(1.8), w - Inches(1.4), Inches(0.4) * max(nrows, 1))
            t = shape.table
            r0 = 0
            if tbl["headers"]:
                for c, h in enumerate(tbl["headers"][:ncols]):
                    t.cell(0, c).text = h
                r0 = 1
            for r, row in enumerate(tbl["rows"]):
                for c in range(ncols):
                    t.cell(r0 + r, c).text = row[c] if c < len(row) else ""
                    for p in t.cell(r0 + r, c).text_frame.paragraphs:
                        for run in p.runs:
                            run.font.size = Pt(14)
        elif sd["bullets"]:
            _fill_body_placeholder(s, sd["bullets"], rtl)
        else:
            for ph in list(s.placeholders):
                if ph.placeholder_format.idx != 0:
                    ph._element.getparent().remove(ph._element)
        if sd.get("notes"):
            s.notes_slide.notes_text_frame.text = sd["notes"]
    docstyle.finish_pptx(prs, spec, spec.get("_theme", ""), spec.get("_images") or {}, rtl)
    prs.save(str(out))


def outline_pptx(path: Path) -> str:
    pptx = _need("python-pptx", "pptx")
    prs = pptx.Presentation(str(path))
    lines = []
    for n, s in enumerate(prs.slides, 1):
        title = s.shapes.title.text_frame.text.strip() if s.shapes.title is not None and s.shapes.title.has_text_frame else ""
        lines.append(f"S{n}: {title[:140]}")
        for sh in s.shapes:
            if sh.has_text_frame and sh != s.shapes.title:
                for p in sh.text_frame.paragraphs:
                    if p.text.strip():
                        lines.append(f"   - {p.text.strip()[:160]}")
            elif getattr(sh, "has_table", False) and sh.has_table:
                lines.append(f"   [table {len(sh.table.rows)}x{len(sh.table.columns)}]")
        if s.has_notes_slide and s.notes_slide.notes_text_frame.text.strip():
            lines.append(f"   notes: {s.notes_slide.notes_text_frame.text.strip()[:160]}")
    return "\n".join(lines)[:9000]


def apply_pptx_ops(path: Path, ops: list[dict[str, Any]]) -> list[str]:
    pptx = _need("python-pptx", "pptx")
    prs = pptx.Presentation(str(path))
    done: list[str] = []
    content_layout = _layout(prs, "title and content", "title, content", fallback=1)
    rtl = has_arabic(" ".join(s.shapes.title.text_frame.text for s in prs.slides if s.shapes.title is not None and s.shapes.title.has_text_frame))
    delete_ids = []

    def slide_at(n: Any) -> Any:
        i = int(n) - 1
        if not 0 <= i < len(prs.slides):
            raise IndexError
        return prs.slides[i]

    for op in ops:
        kind = op.get("op")
        try:
            if kind == "replace_text" and _s(op.get("find")):
                n = 0
                for s in prs.slides:
                    for sh in s.shapes:
                        if sh.has_text_frame:
                            for p in sh.text_frame.paragraphs:
                                for r in p.runs:
                                    if op["find"] in r.text:
                                        r.text = r.text.replace(op["find"], _s(op.get("replace")))
                                        n += 1
                if n:
                    done.append(f"Replaced '{op['find'][:30]}' in {n} place(s)")
            elif kind == "set_title":
                s = slide_at(op["slide"])
                if s.shapes.title is not None:
                    s.shapes.title.text = _s(op.get("text"), 160)
                    done.append(f"Changed the title of slide {op['slide']}")
            elif kind == "set_body":
                s = slide_at(op["slide"])
                _fill_body_placeholder(s, _list(op.get("bullets"), 8), rtl)
                done.append(f"Rewrote the bullets of slide {op['slide']}")
            elif kind == "set_notes":
                slide_at(op["slide"]).notes_slide.notes_text_frame.text = _s(op.get("text"), 1500)
                done.append(f"Changed the notes of slide {op['slide']}")
            elif kind == "add_slide":
                s = prs.slides.add_slide(content_layout)
                if s.shapes.title is not None:
                    s.shapes.title.text = _s(op.get("title"), 160)
                _fill_body_placeholder(s, _list(op.get("bullets"), 8), rtl)
                if _s(op.get("notes")):
                    s.notes_slide.notes_text_frame.text = _s(op.get("notes"), 1500)
                lst = prs.slides._sldIdLst
                el = lst[-1]
                lst.remove(el)
                after = max(0, min(int(op.get("after", len(lst))), len(lst)))
                lst.insert(after, el)
                done.append(f"Added slide '{_s(op.get('title'))[:40]}' after slide {after}")
            elif kind == "delete_slide":
                delete_ids.append(slide_at(op["slide"]).slide_id)
                done.append(f"Removed slide {op['slide']}")
        except (KeyError, ValueError, IndexError, TypeError):
            continue
    if delete_ids:
        lst = prs.slides._sldIdLst
        for sldId in list(lst):
            if sldId.id in delete_ids:
                prs.part.drop_rel(sldId.rId)
                lst.remove(sldId)
    prs.save(str(path))
    return done


# --------------------------------------------------------------------------- Excel

def _fill_sheet(ws: Any, sh: dict[str, Any], start_row: int = 1) -> int:
    from openpyxl.styles import Alignment, Border, Font, Side  # type: ignore
    from openpyxl.utils import get_column_letter  # type: ignore
    headers, rows = sh["headers"], sh["rows"]
    r = start_row
    if headers:
        _style_header(ws, r, headers)
        ws.freeze_panes = ws.cell(row=r + 1, column=1)
        r += 1
    first = r
    thin = Side(style="thin", color="BFBFBF")
    for row in rows:
        for c, v in enumerate(row, 1):
            cell = ws.cell(row=r, column=c, value=v)
            cell.border = Border(top=thin, bottom=thin, left=thin, right=thin)
            if isinstance(v, (int, float)):
                cell.number_format = "#,##0.00" if isinstance(v, float) else "#,##0"
            elif isinstance(v, str) and has_arabic(v):
                cell.alignment = Alignment(horizontal="right", wrap_text=True)
            else:
                cell.alignment = Alignment(wrap_text=True, vertical="top")
        r += 1
    last = r - 1
    ncols = max([len(headers)] + [len(x) for x in rows] + [1])
    if sh.get("totals") and rows:
        ws.cell(row=r, column=1, value="Total").font = Font(bold=True)
        for c in range(2, ncols + 1):
            col = [x[c - 1] for x in rows if len(x) >= c]
            if col and all(isinstance(v, (int, float)) or (isinstance(v, str) and v.startswith("=")) for v in col if v != ""):
                letter = get_column_letter(c)
                cell = ws.cell(row=r, column=c, value=f"=SUM({letter}{first}:{letter}{last})")
                cell.font = Font(bold=True)
                cell.number_format = "#,##0.00"
        r += 1
    if headers and rows:
        ws.auto_filter.ref = f"A{start_row}:{get_column_letter(ncols)}{last}"
    for c in range(1, ncols + 1):
        width = max([len(str(ws.cell(row=x, column=c).value or "")) for x in range(start_row, min(last, start_row + 60) + 1)] + [10])
        ws.column_dimensions[get_column_letter(c)].width = min(max(width + 2, 12), 48)
    return last


def _add_chart(ws: Any, last_row: int, ch: dict[str, Any], header_row: int) -> None:
    from openpyxl.chart import BarChart, LineChart, PieChart, Reference  # type: ignore
    try:
        label_col = int(ch.get("label_column", 1))
        value_cols = [int(x) for x in (ch.get("value_columns") or [2])][:4]
    except (TypeError, ValueError):
        return
    kind = str(ch.get("type", "bar")).lower()
    chart = {"line": LineChart, "pie": PieChart}.get(kind, BarChart)()
    chart.title = _s(ch.get("title"), 80) or None
    for vc in value_cols:
        chart.add_data(Reference(ws, min_col=vc, min_row=header_row, max_row=last_row), titles_from_data=True)
    chart.set_categories(Reference(ws, min_col=label_col, min_row=header_row + 1, max_row=last_row))
    chart.width, chart.height = 18, 9
    anchor_col = max(ws.max_column + 2, 8)
    from openpyxl.utils import get_column_letter  # type: ignore
    ws.add_chart(chart, f"{get_column_letter(anchor_col)}2")


def build_xlsx(template: Path, spec: dict[str, Any], out: Path) -> None:
    openpyxl = _need("openpyxl", "openpyxl")
    wb = openpyxl.load_workbook(str(template))
    first = True
    for sh in spec["sheets"]:
        if first and wb.worksheets:
            ws = wb.worksheets[0]
            for row in ws.iter_rows():  # start clean: the template's sample header is replaced by the new content
                for c in row:
                    c.value = None
            ws.title = sh["name"]
            first = False
        else:
            ws = wb.create_sheet(sh["name"])
            first = False
        last = _fill_sheet(ws, sh)
        if has_arabic(" ".join(sh["headers"] + [str(c) for r in sh["rows"][:5] for c in r])):
            ws.sheet_view.rightToLeft = True  # Arabic sheets open right-to-left, like Excel does for an Arabic workbook
        if sh.get("chart") and sh["rows"]:
            _add_chart(ws, last - (1 if sh.get("totals") else 0), sh["chart"], 1)
    # a template's empty leftover sheets (e.g. an unused "Summary") are removed
    for ws in list(wb.worksheets):
        if len(wb.worksheets) > 1 and ws.max_row <= 1 and ws.max_column <= 1 and ws["A1"].value is None:
            wb.remove(ws)
    if spec.get("_theme"):
        docstyle.theme_xlsx(wb, spec["_theme"])
    wb.save(str(out))


def outline_xlsx(path: Path) -> str:
    openpyxl = _need("openpyxl", "openpyxl")
    wb = openpyxl.load_workbook(str(path))
    lines = []
    for ws in wb.worksheets:
        lines.append(f"SHEET '{ws.title}' ({ws.max_row} rows x {ws.max_column} cols)")
        for r in range(1, min(ws.max_row, 45) + 1):
            vals = []
            for c in range(1, min(ws.max_column, 12) + 1):
                v = ws.cell(row=r, column=c).value
                if v is not None:
                    vals.append(f"{ws.cell(row=r, column=c).coordinate}={str(v)[:40]}")
            if vals:
                lines.append("  " + " ; ".join(vals))
    return "\n".join(lines)[:9000]


def apply_xlsx_ops(path: Path, ops: list[dict[str, Any]]) -> list[str]:
    openpyxl = _need("openpyxl", "openpyxl")
    wb = openpyxl.load_workbook(str(path))
    done: list[str] = []

    def sheet(name: Any) -> Any:
        n = _s(name)
        if n in wb.sheetnames:
            return wb[n]
        for t in wb.sheetnames:
            if t.lower() == n.lower():
                return wb[t]
        return wb.worksheets[0]

    for op in ops:
        kind = op.get("op")
        try:
            if kind == "set_cell":
                ws = sheet(op.get("sheet"))
                ws[_s(op.get("ref"), 12).upper()] = _cell(op.get("value"))
                done.append(f"Set {ws.title}!{_s(op.get('ref')).upper()}")
            elif kind == "append_row":
                ws = sheet(op.get("sheet"))
                vals = [_cell(v) for v in (op.get("values") if isinstance(op.get("values"), list) else [])][:20]
                # keep a Total row at the bottom: insert above it
                last = ws.max_row
                if str(ws.cell(row=last, column=1).value or "").strip().lower() in ("total", "الإجمالي", "المجموع"):
                    ws.insert_rows(last)
                    target = last
                else:
                    target = last + 1
                for c, v in enumerate(vals, 1):
                    cell = ws.cell(row=target, column=c, value=v)
                    above = ws.cell(row=target - 1, column=c)
                    if above.has_style:
                        cell._style = copy.copy(above._style)
                done.append(f"Added a row to {ws.title}")
            elif kind == "delete_row":
                ws = sheet(op.get("sheet"))
                ws.delete_rows(int(op["row"]))
                done.append(f"Removed row {op['row']} of {ws.title}")
            elif kind == "add_sheet":
                name = re.sub(r"[\\/*?:\[\]]", " ", _s(op.get("name"), 31) or "Sheet")[:31]
                if name in wb.sheetnames:
                    name = (name[:27] + " 2")
                ws = wb.create_sheet(name)
                spec = normalize_spec("xlsx", {"sheets": [{"name": name, "headers": op.get("headers"), "rows": op.get("rows")}]}, "")
                _fill_sheet(ws, spec["sheets"][0])
                done.append(f"Added sheet '{name}'")
            elif kind == "replace_text" and _s(op.get("find")):
                n = 0
                for ws in wb.worksheets:
                    for row in ws.iter_rows():
                        for c in row:
                            if isinstance(c.value, str) and op["find"] in c.value and not c.value.startswith("="):
                                c.value = c.value.replace(op["find"], _s(op.get("replace")))
                                n += 1
                if n:
                    done.append(f"Replaced '{op['find'][:30]}' in {n} cell(s)")
        except (KeyError, ValueError, IndexError, TypeError):
            continue
    wb.save(str(path))
    return done


# --------------------------------------------------------------------------- top level: create, update, find

_BUILD = {"docx": build_docx, "pptx": build_pptx, "xlsx": build_xlsx}
_OUTLINE = {"docx": outline_docx, "pptx": outline_pptx, "xlsx": outline_xlsx}
_APPLY = {"docx": apply_docx_ops, "pptx": apply_pptx_ops, "xlsx": apply_xlsx_ops}


# --------------------------------------------------------------------------- staged building (big files: outline first, then one small call per slide / section)
def is_big(kind: str, template: str, brief: str, facts: str = "") -> bool:
    """True when one model call is too much for a local model: decks, long reports/proposals, or a long brief."""
    n = len(brief) + len(facts)
    if kind == "pptx":
        m = re.search(r"\b(\d{1,2})\s*(?:-|\s)?(?:slides?|شرائح|شريحة)", lexicon.norm(brief))
        return not (m and int(m.group(1)) <= 5) or n > 1500
    if kind == "docx":
        return template in ("report", "proposal") or n > 1200
    return False


def estimate_items(kind: str, brief: str) -> int:
    m = re.search(r"\b(\d{1,2})\s*(?:-|\s)?(?:slides?|شرائح|شريحة|pages?|صفحات|sections?|اقسام)", lexicon.norm(brief))
    if m:
        return max(2, min(14, int(m.group(1))))
    return 11 if kind == "pptx" else 6


def _lang_line(ar: bool) -> str:
    return ("Arabic (clear professional Modern Standard Arabic, Gulf business tone)" if ar else "English (clear professional business English)")


_PLAN_SCHEMA = {
    "pptx": '{"title":"","subtitle":"","theme":"","slides":[{"title":"","goal":"one sentence: the single message of this slide"}]}',
    "docx": '{"title":"","subtitle":"","date":"","to":"","from":"","subject":"","greeting":"","closing":"","sender":"","theme":"",'
            '"sections":[{"heading":"","goal":"one sentence: what this section must say"}]}',
}
_PIECE_SCHEMA = {
    "pptx": '{"title":"","bullets":[""],"notes":"","table":{"headers":[""],"rows":[[""]]}}',
    "docx": '{"heading":"","paragraphs":[""],"bullets":[""],"numbered":[""],"table":{"headers":[""],"rows":[[""]]}}',
}


def _trim(t: str, n: int) -> str:
    t = (t or "").strip()
    return t if len(t) <= n else t[:n].rsplit(" ", 1)[0] + " …"


def _ask_json(llm: LLM, prompt: str) -> tuple[Any, str]:
    """One model call that must return JSON; asks once more when the answer was not JSON. Returns (data, problem)."""
    raw = ""
    try:
        raw = llm(prompt)
        data = _json_from(raw)
        if data is None and (raw or "").strip():
            raw = llm(prompt + "\nYour previous answer was not valid JSON. Reply with ONE valid JSON object only, starting with { and ending with }.")
            data = _json_from(raw)
    except Exception:
        return None, "empty"
    return data, ("" if data is not None else ("badjson" if (raw or "").strip() else "empty"))


def staged_data(llm: LLM, kind: str, template: str, brief: str, ar: bool, facts: str = "", visuals: bool = False,
                progress: Callable[[int, int], None] | None = None, budget_s: float = 900.0) -> tuple[Any, str, list[str]]:
    """Builds the content of a deck / document in stages. Returns (data like a one-call answer, problem, titles that could not be written)."""
    t0 = time.time()
    hint = _STYLE_HINT.get((kind, template), "")
    if template in BUILTIN_TEMPLATES:
        hint += f' Also set "theme": the best fit for the audience, one of: {", ".join(docstyle.THEMES)}.'
    rules = ("Never invent figures, names, dates or quantities that the request does not give; use [placeholders] such as [AMOUNT] where something is missing. "
             "Output ONLY the JSON.")
    plan, problem = _ask_json(llm, (
        f"You plan the OUTLINE of a {kind} file. {rules}\nTemplate: {template or 'default'}. {hint}\nLanguage of all text: {_lang_line(ar)}.\n"
        f"JSON schema: {_PLAN_SCHEMA[kind]}\n\nREQUEST:\n{_trim(brief, 2500)}\n" + (f"\nFACTS GIVEN:\n{_trim(facts, 1500)}\n" if facts.strip() else "")))
    key = "slides" if kind == "pptx" else "sections"
    tkey = "title" if kind == "pptx" else "heading"
    items = [i for i in ((plan or {}).get(key) if isinstance(plan, dict) else []) or [] if isinstance(i, dict) and str(i.get(tkey) or "").strip()][: 14 if kind == "pptx" else 12]
    if not items:
        return None, problem or "badjson", []
    titles = [str(i.get(tkey)).strip()[:100] for i in items]
    outline = "\n".join(f"{n + 1}. {t}" for n, t in enumerate(titles))
    vis = ""
    if visuals:
        vis = (' You MAY add "chart":{"type":"bar|line|pie","title":"","categories":[""],"series":[{"name":"","values":[0]}]} using ONLY numbers the request gives, and/or '
               '"image":{"query":"2-5 plain English words for a generic stock photo, no names or confidential terms","caption":""}, only where it really helps.')
    pieces: list[dict[str, Any]] = []
    failed: list[str] = []
    for n, it in enumerate(items):
        if progress:
            progress(n, len(items))
        goal = str(it.get("goal") or "").strip()[:200]
        piece = None
        if time.time() - t0 < budget_s:
            what = "ONE slide of a presentation" if kind == "pptx" else "ONE section of a document"
            fill = ("At most 5 short bullets (about 12 words each) and 1-3 sentences of speaker notes. Use a table only to compare figures the request gives."
                    if kind == "pptx" else "1-3 short paragraphs (or bullets / a table if the content is a list or figures).")
            piece, _ = _ask_json(llm, (
                f"You write {what} as JSON. {rules}\nWhole file: \"{str((plan or {}).get('title') or '')[:100]}\". Outline in order:\n{outline}\n"
                f"This is item {n + 1} of {len(items)}: \"{titles[n]}\". Goal: {goal or 'cover this topic'}.\n{fill}{vis}\n"
                f"Language of all text: {_lang_line(ar)}.\nJSON schema: {_PIECE_SCHEMA[kind]}\n\nREQUEST:\n{_trim(brief, 1800)}\n"
                + (f"\nFACTS GIVEN:\n{_trim(facts, 1200)}\n" if facts.strip() else "")))
        if not isinstance(piece, dict) or not piece:
            failed.append(titles[n])
            piece = {tkey: titles[n], "bullets": [goal] if goal else [], "paragraphs": [goal] if goal else []}
        piece.setdefault(tkey, titles[n])
        if not str(piece.get(tkey) or "").strip():
            piece[tkey] = titles[n]
        pieces.append(piece)
    if progress:
        progress(len(items), len(items))
    data = {k: v for k, v in (plan or {}).items() if k != key}
    data[key] = pieces
    return data, ("empty" if len(failed) == len(items) else ""), failed


def create(lib: Library, llm: LLM, kind: str, brief: str, template: str = "", name: str = "", facts: str = "",
           staged: bool = False, progress: Callable[[int, int], None] | None = None) -> dict[str, Any]:
    """Builds a new file from a template and a request. Returns the index entry (id, file, name, kind, version...).
    staged=True writes a deck / document outline-first, one small model call per slide or section (used for big files)."""
    if kind not in KINDS:
        raise DocError(f"Unknown file type '{kind}' (use docx, pptx or xlsx)", "نوع الملف غير معروف (استخدم docx أو pptx أو xlsx)")
    tpath = lib.find_template(kind, template)
    ar = has_arabic(brief)
    data, problem, failed = None, "", []
    visuals = docstyle.want_visuals(brief)
    if staged and kind in ("pptx", "docx"):
        data, problem, failed = staged_data(llm, kind, tpath.stem, brief, ar, facts, visuals, progress)
    else:
        data, problem = _ask_json(llm, plan_create_prompt(kind, tpath.stem, brief, ar, facts, visuals))
    spec = normalize_spec(kind, data, brief)
    title = spec.get("title") or (spec.get("sheets") or [{}])[0].get("name", "") or ""
    file = lib.unique_file(name or title or brief.strip().splitlines()[0][:40] or tpath.stem, kind)
    out = lib.files / file
    # look: a theme named in the request wins; otherwise the model's pick or the template's default, but only on the built-in
    # templates (a template you dropped in keeps its own design unless you ask for a theme).
    builtin = tpath.stem in BUILTIN_TEMPLATES
    theme_name = docstyle.resolve_theme(brief) or ((spec.get("theme") or DEFAULT_THEME.get(tpath.stem, "")) if builtin else "")
    spec["_theme"] = theme_name
    import tempfile
    with tempfile.TemporaryDirectory(prefix="pa_img_") as td:
        if visuals and getattr(lib, "web_images", True) and kind in ("docx", "pptx"):
            qs = [(x.get("image") or {}).get("query", "") for x in (spec.get("slides") or spec.get("sections") or []) if isinstance(x, dict)]
            spec["_images"] = docstyle.prefetch([q for q in qs if q], Path(td))
        _BUILD[kind](tpath, spec, out)
    entry = {"id": lib.new_id(), "file": file, "name": Path(file).stem, "kind": kind, "template": tpath.stem, "version": 1,
             "created": _now(), "updated": _now(), "title": title, "source": "created", "used_ai": data is not None, "ai_problem": problem, "theme": theme_name,
             "staged": bool(staged and kind in ("pptx", "docx")), "incomplete": failed}
    lib.put(entry)
    return entry


def update(lib: Library, llm: LLM, ref: str | int, instruction: str) -> dict[str, Any]:
    """Edits an existing file in place (the old copy goes to versions/). Returns the entry plus `changes`."""
    entry = lib.get(ref)
    if not entry:
        raise DocError(f"No file named '{ref}' in {lib.files}", f"لا يوجد ملف باسم '{ref}' في {lib.files}")
    kind, path = entry["kind"], lib.files / entry["file"]
    if kind not in KINDS:
        raise DocError(f"“{entry['file']}” is a .{kind} file: I can read and summarize it, but I can only edit Word, PowerPoint and Excel files.",
                       f"«{entry['file']}» ملف .{kind}: أستطيع قراءته وتلخيصه لكن لا أعدّل إلا ملفات Word وPowerPoint وExcel.")
    outline = _OUTLINE[kind](path)
    ar = has_arabic(instruction) or has_arabic(outline[:600])
    data = None
    try:
        data = _json_from(llm(plan_update_prompt(kind, outline, instruction, ar)))
    except Exception:
        data = None
    ops = [o for o in (data if isinstance(data, list) else (data.get("ops") if isinstance(data, dict) else []) or []) if isinstance(o, dict)][:60]
    if not ops:
        raise DocError("I could not turn that into changes to the file. Say which part to change and what it should say.",
                       "لم أستطع تحويل طلبك إلى تعديلات على الملف. حدد الجزء المراد تغييره وما يجب أن يكتب فيه.")
    backup = lib.versions / f"{Path(entry['file']).stem}.v{entry['version']}{path.suffix}"
    shutil.copy2(path, backup)
    changes = _APPLY[kind](path, ops)
    if not changes:
        shutil.copy2(backup, path)
        backup.unlink(missing_ok=True)
        raise DocError("The changes I planned did not match anything in the file. Point me at the slide, paragraph or cell to change.",
                       "التعديلات التي خططت لها لا تطابق أي شيء في الملف. حدد الشريحة أو الفقرة أو الخلية المطلوب تغييرها.")
    entry["version"] = int(entry["version"]) + 1
    entry["updated"] = _now()
    lib.put(entry)
    entry = dict(entry)
    entry["changes"] = changes
    return entry


_STOP = set("a an the of for to and or in on at with from by my our your this that it its is are be new old latest please make create update edit change add use using file document doc word excel sheet spreadsheet powerpoint ppt pptx xlsx docx slides slide deck presentation report letter memo tracker budget comparison".split())


_KIND_WORDS = set("file document doc word excel sheet spreadsheet powerpoint ppt pptx xlsx docx slides slide deck presentation report letter memo tracker budget comparison".split())


def _toks(s: str, keep_kind_words: bool = False) -> set[str]:
    stop = (_STOP - _KIND_WORDS) if keep_kind_words else _STOP
    return {t for t in re.split(r"[^\w؀-ۿ]+", lexicon.norm(s)) if len(t) >= 2 and t not in stop}


def find_existing(lib: Library, text: str, kind: str = "") -> dict[str, Any] | None:
    """The file the request is about, when one with a matching name already exists ("update the Q3 budget" -> Q3 budget.xlsx)."""
    want = _toks(text)
    if not want:
        return None
    best, best_score = None, 0.0
    for i in lib.list_files():
        if kind and i["kind"] != kind:
            continue
        have = _toks(f"{i['name']} {i.get('title', '')}")
        w = want
        if not have:  # a file called just "Budget": its name is all "kind" words, so compare the plain words instead
            have = _toks(i["name"], keep_kind_words=True)
            w = _toks(text, keep_kind_words=True)
            if not have:
                continue
        hit = len(w & have)
        score = hit / len(have)  # how much of the file's own name the request mentions
        if hit >= 1 and score > best_score and (score >= 0.5 or hit >= 2):
            best, best_score = i, score
    return best


_UPDATE_CUE = re.compile(
    r"\b(update|edit|change|modify|revise|amend|fix|correct|add (a |an |the )?(row|slide|section|paragraph|column|line|sheet|item)|remove|delete|replace|rename|extend|append|continue|redo|adjust|refresh)\b|"
    + lexicon.norm("(حدث|حدّث|تحديث|عدل|عدّل|تعديل|غير|غيّر|بدل|اضف|اضيف|ضيف|احذف|شيل|امسح|صحح|راجع الملف|كمل|كمّل|حسن|حسّن|عدلي|حدثلي)"),
    re.I,
)


def wants_update(text: str) -> bool:
    return bool(_UPDATE_CUE.search(lexicon.norm(text)))


def kind_from_text(text: str, default: str = "") -> str:
    t = lexicon.norm(text)
    if re.search(r"\b(ppt|pptx|powerpoint|slides?|deck|presentation)\b|عرض تقديمي|بوربوينت|باوربوينت|شرائح|سلايد", t):
        return "pptx"
    if re.search(r"\b(xlsx|excel|spreadsheet|sheet|tracker|budget|table of|comparison matrix)\b|اكسل|إكسل|جدول بيانات|ميزانيه|متتبع|مقارنه", t):
        return "xlsx"
    if re.search(r"\b(word|docx|document|report|proposal|letter|memo|minutes|contract|cv|resume)\b|ورد|مستند|تقرير|خطاب|رساله رسميه|مذكره|محضر|عقد|سيره ذاتيه", t):
        return "docx"
    return default


def template_from_text(text: str, kind: str) -> str:
    t = lexicon.norm(text)
    if kind == "docx":
        if re.search(r"\b(letter|cover letter)\b|خطاب|رساله رسميه", t):
            return "letter"
        if re.search(r"\b(minutes|mom)\b|محضر", t):
            return "minutes"
        if re.search(r"\b(memo|memorandum)\b|مذكره|تعميم", t):
            return "memo"
        if re.search(r"\b(proposal|quotation|bid)\b|عرض سعر|مقترح", t):
            return "proposal"
        if re.search(r"\b(resume|cv|curriculum)\b|سيره ذاتيه", t):
            return "resume"
        if re.search(r"\b(press release|announcement)\b|بيان صحفي|خبر صحفي", t):
            return "press-release"
        if re.search(r"\b(agenda)\b|جدول اعمال", t):
            return "agenda"
        if re.search(r"\b(checklist|sop|procedure|instructions)\b|قائمه تحقق|اجراءات|دليل اجراءات", t):
            return "checklist"
        return "report"
    if kind == "xlsx":
        if re.search(r"\b(project plan|gantt|schedule|timeline)\b|خطه مشروع|جدول زمني", t):
            return "project-plan"
        if re.search(r"\b(inventory|stock|warehouse)\b|مخزون|جرد", t):
            return "inventory"
        if re.search(r"\b(timesheet|attendance|hours)\b|ساعات العمل|حضور", t):
            return "timesheet"
        if re.search(r"\b(kpi|scorecard|dashboard)\b|مؤشرات الاداء|مؤشرات", t):
            return "kpi"
        if re.search(r"\b(budget|cost|expenses?)\b|ميزانيه|تكاليف|مصاريف", t):
            return "budget"
        if re.search(r"\b(compar\w+|vs|versus|evaluation|scoring)\b|مقارنه|تقييم", t):
            return "comparison"
        return "tracker"
    if re.search(r"\b(pitch|investor|startup)\b|عرض استثماري|مستثمر", t):
        return "pitch"
    if re.search(r"\b(training|course|lesson|workshop|onboarding)\b|تدريب|دوره|ورشه", t):
        return "training"
    if re.search(r"\b(status|progress|update report|weekly update)\b|حاله المشروع|تقرير تقدم", t):
        return "status"
    return "deck"
