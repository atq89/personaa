"""Looks for generated files: colour/font themes, charts and web images (used by docgen)."""
from __future__ import annotations

import io
import json
import re
import threading
import urllib.parse
import urllib.request
from pathlib import Path
from typing import Any, Callable

import lexicon

# --------------------------------------------------------------------------- themes
THEMES: dict[str, dict[str, Any]] = {
    "professional": dict(primary="1F3A5F", accent="2E75B6", bg="FFFFFF", text="1F2937", muted="64748B", band="EEF3F9", font="Calibri", dark=False),
    "executive": dict(primary="0B1F3A", accent="C9A227", bg="FFFFFF", text="1F2937", muted="6B7280", band="F5F0E1", font="Georgia", dark=False),
    "minimalist": dict(primary="222222", accent="8A8A8A", bg="FFFFFF", text="222222", muted="777777", band="F4F4F2", font="Arial", dark=False),
    "modern": dict(primary="0F766E", accent="F59E0B", bg="FFFFFF", text="1F2937", muted="5B7C79", band="E7F4F2", font="Segoe UI", dark=False),
    "vibrant": dict(primary="6D28D9", accent="F97316", bg="FFFFFF", text="1F2937", muted="6B7280", band="F1EAFD", font="Segoe UI", dark=False),
    "nature": dict(primary="166534", accent="65A30D", bg="FFFFFF", text="1F2937", muted="5F7A66", band="E9F5EC", font="Calibri", dark=False),
    "sunset": dict(primary="C2410C", accent="E11D48", bg="FFFBF5", text="292524", muted="78716C", band="FDEEE3", font="Segoe UI", dark=False),
    "ocean": dict(primary="0369A1", accent="06B6D4", bg="FFFFFF", text="0F172A", muted="64748B", band="E6F3FA", font="Calibri", dark=False),
    "royal": dict(primary="4C1D95", accent="EAB308", bg="FFFFFF", text="1F2937", muted="6B7280", band="EFE9F9", font="Georgia", dark=False),
    "elegant": dict(primary="7F1D34", accent="B8860B", bg="FFFFFF", text="2B2B2B", muted="7A6A6E", band="F7ECEE", font="Georgia", dark=False),
    "corporate-red": dict(primary="B91C1C", accent="111827", bg="FFFFFF", text="111827", muted="6B7280", band="FBEAEA", font="Arial", dark=False),
    "slate-dark": dict(primary="38BDF8", accent="A78BFA", bg="0F172A", text="E2E8F0", muted="94A3B8", band="1E293B", font="Segoe UI", dark=True),
}
_WORDS = [  # (theme, regex on lexicon.norm(text)); only explicit colour / style words, so a normal request keeps the template's look
    ("slate-dark", r"\b(dark|night|black)\b|داكن|ليلي|اسود"),
    ("nature", r"\b(green|nature)\b|اخضر"),
    ("ocean", r"\b(ocean|aqua)\b|بحري"),
    ("corporate-red", r"\b(red|crimson)\b|احمر"),
    ("vibrant", r"\b(purple|violet|creative|colou?rful|vibrant|playful)\b|بنفسجي|ملون|ابداعي"),
    ("sunset", r"\b(orange|sunset|coral)\b|برتقالي"),
    ("modern", r"\b(teal)\b"),
    ("executive", r"\b(gold|golden|luxur\w*)\b|ذهبي|فاخر"),
    ("elegant", r"\b(burgundy|elegant|classy)\b|انيق|عنابي"),
    ("royal", r"\b(royal)\b|ملكي"),
    ("minimalist", r"\b(minimal\w*|monochrome|black and white)\b|مينيمال"),
    ("professional", r"\b(blue)\b|ازرق"),
]
VISUAL_WORDS = re.compile(
    r"\b(image|images|picture|pictures|photo|photos|visual|visuals|illustrat\w*|graphic\w*|chart|charts|graph|graphs|diagram\w*|infographic\w*|pie|bar chart)\b"
    r"|صور|صوره|رسم|رسوم|مخطط|مخططات|بياني|مرئي|انفوجرافيك"
)


def resolve_theme(text: str) -> str:
    t = lexicon.norm(text or "")
    m = re.search(r"\btheme\s*[:=]?\s*([a-z\-]+)", t)
    if m and m.group(1) in THEMES:
        return m.group(1)
    tt = t.replace("-", " ")
    for name in THEMES:  # the theme's own name counts only when it is clearly a style request ("executive theme", "theme modern")
        nm = re.escape(name.replace("-", " "))
        if re.search(rf"\b{nm}\s+(theme|style|look|design|colou?rs?)\b|\b(theme|style|look)\s*[:=]?\s*(is\s+)?{nm}\b", tt):
            return name
    for name, rx in _WORDS:
        if re.search(rx, t):
            return name
    return ""


def want_visuals(text: str) -> bool:
    return bool(VISUAL_WORDS.search(lexicon.norm(text or "")))


def theme(name: str) -> dict[str, Any]:
    return THEMES.get(name) or THEMES["professional"]


def palette(th: dict[str, Any]) -> list[str]:
    return [th["primary"], th["accent"], th["muted"], "F59E0B", "10B981", "8B5CF6"]


# --------------------------------------------------------------------------- spec normalising
def _num(v: Any) -> float | None:
    try:
        x = float(str(v).replace(",", "").strip())
        return x if x == x and abs(x) < 1e15 else None
    except Exception:
        return None


def norm_chart(v: Any) -> dict[str, Any] | None:
    if not isinstance(v, dict):
        return None
    cats = [str(c).strip()[:40] for c in (v.get("categories") or []) if str(c).strip()][:12]
    series = []
    for s in (v.get("series") or [])[:4]:
        if not isinstance(s, dict):
            continue
        vals = [_num(x) for x in (s.get("values") or [])][: len(cats)]
        if vals and all(x is not None for x in vals) and len(vals) == len(cats):
            series.append({"name": str(s.get("name") or "")[:40], "values": [float(x) for x in vals]})  # type: ignore[arg-type]
    if len(cats) < 2 or not series:
        return None
    kind = str(v.get("type") or "bar").lower()
    return {"type": kind if kind in ("bar", "line", "pie") else "bar", "title": str(v.get("title") or "")[:80], "categories": cats, "series": series}


def norm_image(v: Any) -> dict[str, str] | None:
    if isinstance(v, str):
        v = {"query": v}
    if not isinstance(v, dict):
        return None
    q = re.sub(r"\s+", " ", str(v.get("query") or "")).strip()[:80]
    return {"query": q, "caption": str(v.get("caption") or "")[:120]} if len(q) >= 3 else None


# --------------------------------------------------------------------------- web images (Openverse, then Wikimedia Commons)
MASK: Callable[[str], str] = lambda q: q  # noqa: E731  (the server sets this: web queries are masked, nothing private leaves the PC)
UA = {"User-Agent": "PersonaaAssistant/1.0 (personal document assistant)"}
MAX_BYTES = 6 * 1024 * 1024


def _get(url: str, timeout: float = 8.0) -> bytes:
    req = urllib.request.Request(url, headers=UA)
    with urllib.request.urlopen(req, timeout=timeout) as r:
        data = r.read(MAX_BYTES + 1)
    if len(data) > MAX_BYTES:
        raise ValueError("image too large")
    return data


def _candidates(query: str) -> list[dict[str, str]]:
    out: list[dict[str, str]] = []
    try:
        q = urllib.parse.urlencode({"q": query, "license_type": "commercial", "page_size": 6, "mature": "false", "category": "photograph,illustration"})
        j = json.loads(_get("https://api.openverse.org/v1/images/?" + q))
        for r in j.get("results", []):
            lic = f"CC {str(r.get('license') or '').upper()} {r.get('license_version') or ''}".strip()
            for u in (r.get("thumbnail"), r.get("url")):
                if u:
                    out.append({"url": u, "credit": f"{r.get('title') or 'Image'} by {r.get('creator') or 'unknown'} ({lic}) via Openverse"})
    except Exception:
        pass
    if not out:
        try:
            q = urllib.parse.urlencode({"action": "query", "generator": "search", "gsrnamespace": 6, "gsrsearch": query + " filetype:bitmap", "gsrlimit": 5,
                                        "prop": "imageinfo", "iiprop": "url|extmetadata", "iiurlwidth": 1400, "format": "json"})
            j = json.loads(_get("https://commons.wikimedia.org/w/api.php?" + q))
            for page in (j.get("query", {}).get("pages", {}) or {}).values():
                info = (page.get("imageinfo") or [{}])[0]
                meta = info.get("extmetadata") or {}
                u = info.get("thumburl") or info.get("url")
                if u:
                    lic = (meta.get("LicenseShortName") or {}).get("value", "")
                    who = re.sub(r"<[^>]+>", "", str((meta.get("Artist") or {}).get("value", "unknown")))[:60]
                    out.append({"url": u, "credit": f"{page.get('title', 'Image').replace('File:', '')} by {who} ({lic}) via Wikimedia Commons"})
        except Exception:
            pass
    return out


def fetch_image(query: str, dest: Path) -> dict[str, str] | None:
    """Downloads one fitting picture (JPEG, max 1600 px). Returns {path, credit} or None when nothing usable was found."""
    try:
        from PIL import Image  # type: ignore
    except Exception:
        return None
    q = MASK(query).strip()
    if len(q) < 3:
        return None
    for c in _candidates(q)[:6]:
        try:
            im = Image.open(io.BytesIO(_get(c["url"])))
            im = im.convert("RGB")
            if im.width < 300 or im.height < 200:
                continue
            im.thumbnail((1600, 1600))
            dest.parent.mkdir(parents=True, exist_ok=True)
            im.save(dest, "JPEG", quality=85)
            return {"path": str(dest), "credit": c["credit"]}
        except Exception:
            continue
    return None


def prefetch(queries: list[str], workdir: Path, limit: int = 6) -> dict[str, dict[str, str]]:
    """Fetches several pictures in parallel (each fails soft). Returns {query: {path, credit}}."""
    out: dict[str, dict[str, str]] = {}
    qs = list(dict.fromkeys(q for q in queries if q))[:limit]
    lock = threading.Lock()

    def work(i: int, q: str) -> None:
        r = fetch_image(q, workdir / f"img{i}.jpg")
        if r:
            with lock:
                out[q] = r

    ths = [threading.Thread(target=work, args=(i, q), daemon=True) for i, q in enumerate(qs)]
    for t in ths:
        t.start()
    for t in ths:
        t.join(timeout=30)
    return out


# --------------------------------------------------------------------------- charts as pictures (Word) - Pillow only
def _font(size: int) -> Any:
    from PIL import ImageFont  # type: ignore

    for name in ("DejaVuSans.ttf", "arial.ttf", "segoeui.ttf"):
        try:
            return ImageFont.truetype(name, size)
        except Exception:
            continue
    try:
        return ImageFont.load_default(size=size)
    except TypeError:
        return ImageFont.load_default()


def chart_png(ch: dict[str, Any], th: dict[str, Any], w: int = 1400, h: int = 760) -> bytes | None:
    """Bar / line / pie chart as PNG. Latin labels only (Pillow cannot shape Arabic): returns None for Arabic labels."""
    if re.search(r"[؀-ۿ]", " ".join(ch["categories"] + [s["name"] for s in ch["series"]] + [ch.get("title", "")])):
        return None
    try:
        from PIL import Image, ImageDraw  # type: ignore
    except Exception:
        return None
    cols = ["#" + c for c in palette(th)]
    im = Image.new("RGB", (w, h), "#" + th["bg"] if th["bg"] != "FFFFFF" else "white")
    d = ImageDraw.Draw(im)
    f_t, f_l = _font(34), _font(24)
    txt = "#" + th["text"]
    if ch.get("title"):
        d.text((w // 2, 18), ch["title"], fill=txt, font=f_t, anchor="mt")
    top, left, right, bottom = 90, 110, w - 40, h - 110
    cats, series = ch["categories"], ch["series"]
    if ch["type"] == "pie":
        vals = [max(x, 0) for x in series[0]["values"]]
        tot = sum(vals) or 1
        box = (80, top + 10, 80 + (bottom - top - 10), bottom)
        ang = -90.0
        for i, v in enumerate(vals):
            sweep = 360.0 * v / tot
            d.pieslice(box, ang, ang + sweep, fill=cols[i % len(cols)], outline="white", width=3)
            ang += sweep
        lx, ly = box[2] + 60, top + 20
        for i, c in enumerate(cats):
            d.rectangle((lx, ly + i * 46, lx + 28, ly + i * 46 + 28), fill=cols[i % len(cols)])
            d.text((lx + 42, ly + i * 46 + 14), f"{c}  ({vals[i] / tot * 100:.0f}%)", fill=txt, font=f_l, anchor="lm")
    else:
        allv = [v for s in series for v in s["values"]]
        lo, hi = min(0.0, min(allv)), max(allv) or 1.0
        span = (hi - lo) or 1.0
        def y_of(v: float) -> float:
            return bottom - (v - lo) / span * (bottom - top)
        for g in range(5):  # grid + value axis
            gv = lo + span * g / 4
            yy = y_of(gv)
            d.line((left, yy, right, yy), fill="#" + th["band"] if th["band"] else "#DDDDDD", width=2)
            d.text((left - 12, yy), f"{gv:,.0f}" if span >= 10 else f"{gv:.2f}", fill=txt, font=f_l, anchor="rm")
        n, m = len(cats), len(series)
        slot = (right - left) / n
        for i, c in enumerate(cats):
            d.text((left + slot * (i + 0.5), bottom + 14), c[:14], fill=txt, font=f_l, anchor="mt")
        if ch["type"] == "line":
            for j, s in enumerate(series):
                pts = [(left + slot * (i + 0.5), y_of(v)) for i, v in enumerate(s["values"])]
                d.line(pts, fill=cols[j % len(cols)], width=6)
                for p in pts:
                    d.ellipse((p[0] - 8, p[1] - 8, p[0] + 8, p[1] + 8), fill=cols[j % len(cols)])
        else:
            bw = slot * 0.72 / m
            for i in range(n):
                for j, s in enumerate(series):
                    x0 = left + slot * i + slot * 0.14 + bw * j
                    d.rectangle((x0, y_of(max(s["values"][i], 0)), x0 + bw - 4, y_of(min(0.0, lo) if lo < 0 else lo)), fill=cols[j % len(cols)])
        if m > 1:
            lx = left
            for j, s in enumerate(series):
                d.rectangle((lx, h - 44, lx + 24, h - 20), fill=cols[j % len(cols)])
                d.text((lx + 34, h - 32), s["name"] or f"Series {j + 1}", fill=txt, font=f_l, anchor="lm")
                lx += 60 + len(s["name"]) * 14
    buf = io.BytesIO()
    im.save(buf, "PNG")
    return buf.getvalue()


# --------------------------------------------------------------------------- PowerPoint
def _rgb(hexs: str) -> Any:
    from pptx.dml.color import RGBColor  # type: ignore

    return RGBColor.from_string(hexs)


def _paint_text(tf: Any, color: str, font: str, size: float | None = None, bold: bool | None = None) -> None:
    from pptx.util import Pt  # type: ignore

    for p in tf.paragraphs:
        runs = list(p.runs)
        for r in runs:
            r.font.name = font
            r.font.color.rgb = _rgb(color)
            if size:
                r.font.size = Pt(size)
            if bold is not None:
                r.font.bold = bold


def _align(tf: Any, rtl: bool) -> None:
    from pptx.enum.text import PP_ALIGN  # type: ignore

    for p in tf.paragraphs:
        p.alignment = PP_ALIGN.RIGHT if rtl else PP_ALIGN.LEFT


def _add_rect(slide: Any, x: Any, y: Any, w: Any, h: Any, color: str, front: bool = False) -> Any:
    from pptx.enum.shapes import MSO_SHAPE  # type: ignore

    sh = slide.shapes.add_shape(MSO_SHAPE.RECTANGLE, x, y, w, h)
    sh.fill.solid()
    sh.fill.fore_color.rgb = _rgb(color)
    sh.line.fill.background()
    if not front:  # behind the text: first drawn shape in the slide's tree
        tree = slide.shapes._spTree
        tree.remove(sh._element)
        tree.insert(2, sh._element)
    return sh


def _pptx_chart(slide: Any, ch: dict[str, Any], th: dict[str, Any], x: Any, y: Any, w: Any, h: Any) -> None:
    from pptx.chart.data import CategoryChartData  # type: ignore
    from pptx.enum.chart import XL_CHART_TYPE, XL_LEGEND_POSITION  # type: ignore
    from pptx.util import Pt  # type: ignore

    data = CategoryChartData()
    data.categories = ch["categories"]
    for s in ch["series"]:
        data.add_series(s["name"] or "Series", s["values"])
    kind = {"bar": XL_CHART_TYPE.COLUMN_CLUSTERED, "line": XL_CHART_TYPE.LINE_MARKERS, "pie": XL_CHART_TYPE.PIE}[ch["type"]]
    gf = slide.shapes.add_chart(kind, x, y, w, h, data)
    chart = gf.chart
    chart.has_title = bool(ch.get("title"))
    if ch.get("title"):
        chart.chart_title.text_frame.text = ch["title"]
        _paint_text(chart.chart_title.text_frame, th["text"], th["font"], 16, True)
    chart.has_legend = ch["type"] == "pie" or len(ch["series"]) > 1
    if chart.has_legend:
        chart.legend.position = XL_LEGEND_POSITION.BOTTOM
        chart.legend.include_in_layout = False
        chart.legend.font.size = Pt(12)
        chart.legend.font.color.rgb = _rgb(th["text"])
    cols = palette(th)
    if ch["type"] == "pie":
        for i, pt in enumerate(chart.plots[0].series[0].points):
            pt.format.fill.solid()
            pt.format.fill.fore_color.rgb = _rgb(cols[i % len(cols)])
    else:
        for j, s in enumerate(chart.plots[0].series):
            if ch["type"] == "line":
                s.format.line.color.rgb = _rgb(cols[j % len(cols)])
            else:
                s.format.fill.solid()
                s.format.fill.fore_color.rgb = _rgb(cols[j % len(cols)])
        for ax in (chart.category_axis, chart.value_axis):
            ax.tick_labels.font.size = Pt(12)
            ax.tick_labels.font.color.rgb = _rgb(th["text"])
        chart.value_axis.major_gridlines.format.line.color.rgb = _rgb(th["band"])


def finish_pptx(prs: Any, spec: dict[str, Any], theme_name: str, images: dict[str, dict[str, str]], rtl: bool) -> None:
    """Lays the deck out on the full slide (also fixes 4:3 layouts on a 16:9 slide), adds charts/pictures, applies the theme."""
    from pptx.util import Inches  # type: ignore

    th = theme(theme_name) if theme_name else None
    W, H = prs.slide_width, prs.slide_height
    margin = Inches(0.7)
    offset = 1 if spec.get("title") else 0
    for idx, slide in enumerate(prs.slides):
        sd = spec["slides"][idx - offset] if idx >= offset and idx - offset < len(spec["slides"]) else None
        is_title = idx < offset
        chart = norm_chart(sd.get("chart")) if sd else None
        img = images.get((sd.get("image") or {}).get("query", "")) if sd and isinstance(sd.get("image"), dict) else None
        has_visual = bool(chart or img)
        if th is None and not has_visual:
            continue
        title_sh = slide.shapes.title
        body = next((p for p in slide.placeholders if p.placeholder_format.idx == 1 and p.has_text_frame), None)
        if th is not None:
            bg = slide.background.fill
            bg.solid()
            bg.fore_color.rgb = _rgb(th["primary"] if (is_title and not th["dark"]) else th["bg"])
        if is_title:
            if title_sh is not None:
                title_sh.left, title_sh.top, title_sh.width, title_sh.height = margin, int(H * 0.30), W - 2 * margin, Inches(1.6)
                if th:
                    _paint_text(title_sh.text_frame, "FFFFFF" if not th["dark"] else th["primary"], th["font"], 44, True)
                    _align(title_sh.text_frame, rtl)
            if body is not None:
                body.left, body.top, body.width, body.height = margin, int(H * 0.30) + Inches(1.8), W - 2 * margin, Inches(1.0)
                if th:
                    _paint_text(body.text_frame, "E5E7EB" if not th["dark"] else th["muted"], th["font"], 22)
                    _align(body.text_frame, rtl)
            if th:
                _add_rect(slide, 0, H - Inches(0.35), W, Inches(0.35), th["accent"])
            continue
        if title_sh is not None:
            title_sh.left, title_sh.top, title_sh.width, title_sh.height = margin, Inches(0.4), W - 2 * margin, Inches(1.0)
            if th:
                _paint_text(title_sh.text_frame, th["primary"], th["font"], 32, True)
                _align(title_sh.text_frame, rtl)
        if th:
            _add_rect(slide, 0, 0, W, Inches(0.14), th["primary"])
            _add_rect(slide, margin, Inches(1.42), Inches(1.3), Inches(0.06), th["accent"])
        top, avail_h = Inches(1.75), H - Inches(1.75) - Inches(0.45)
        text_w = (W - 2 * margin) if not has_visual else int((W - 2 * margin) * 0.52)
        if body is not None:
            body.left, body.top, body.width, body.height = margin, top, text_w, avail_h
            if th:
                _paint_text(body.text_frame, th["text"], th["font"], 22)
        if has_visual:
            vx = margin + (text_w + Inches(0.3) if body is not None else 0)
            vw = (W - margin - vx) if body is not None else (W - 2 * margin)
            if chart:
                _pptx_chart(slide, chart, th or THEMES["professional"], vx, top, vw, avail_h)
            elif img:
                from PIL import Image  # type: ignore

                with Image.open(img["path"]) as im:
                    ar = im.width / im.height
                pw, ph = vw, int(vw / ar)
                if ph > avail_h:
                    ph, pw = avail_h, int(avail_h * ar)
                slide.shapes.add_picture(img["path"], vx + (vw - pw) // 2, top, pw, ph)
                tb = slide.shapes.add_textbox(margin, H - Inches(0.42), W - 2 * margin, Inches(0.3))
                tb.text_frame.text = "Image: " + img["credit"][:170]
                _paint_text(tb.text_frame, (th or THEMES["professional"])["muted"], (th or THEMES["professional"])["font"], 9)
        for shp in slide.shapes:  # tables keep their size but take the theme colours
            if th and shp.has_table:
                shp.left, shp.width = margin, W - 2 * margin
                tbl = shp.table
                for r, row in enumerate(tbl.rows):
                    for cell in row.cells:
                        cell.fill.solid()
                        cell.fill.fore_color.rgb = _rgb(th["primary"] if r == 0 else (th["band"] if r % 2 == 0 else th["bg"]))
                        _paint_text(cell.text_frame, "FFFFFF" if r == 0 else th["text"], th["font"], 14, True if r == 0 else None)


# --------------------------------------------------------------------------- Word / Excel theming
def theme_docx(doc: Any, name: str) -> None:
    from docx.shared import Pt, RGBColor  # type: ignore
    from docx.oxml import OxmlElement  # type: ignore
    from docx.oxml.ns import qn  # type: ignore

    th = theme(name)
    for style, size in (("Title", 26), ("Heading 1", 16), ("Heading 2", 13), ("Heading 3", 12)):
        try:
            stl = doc.styles[style]
            stl.font.name = th["font"]
            stl.font.size = Pt(size)
            stl.font.bold = True
            stl.font.color.rgb = RGBColor.from_string(th["primary"])
        except KeyError:
            continue
    try:
        doc.styles["Normal"].font.name = th["font"]
    except KeyError:
        pass
    for t in doc.tables:  # header row in the theme colour
        if not t.rows:
            continue
        for cell in t.rows[0].cells:
            tcPr = cell._tc.get_or_add_tcPr()
            shd = OxmlElement("w:shd")
            shd.set(qn("w:val"), "clear")
            shd.set(qn("w:color"), "auto")
            shd.set(qn("w:fill"), th["primary"])
            tcPr.append(shd)
            for p in cell.paragraphs:
                for r in p.runs:
                    r.font.color.rgb = RGBColor(255, 255, 255)
                    r.bold = True


def theme_xlsx(wb: Any, name: str) -> None:
    from openpyxl.styles import Font, PatternFill  # type: ignore

    th = theme(name)
    for ws in wb.worksheets:
        for cell in next(ws.iter_rows(min_row=1, max_row=1), []):
            if cell.value not in (None, "") and cell.fill is not None and str(cell.fill.fgColor.rgb or "").endswith("1F3A5F"):
                cell.fill = PatternFill("solid", fgColor=th["primary"])
                cell.font = Font(bold=True, color="FFFFFF", name=th["font"])
        for r in range(3, ws.max_row + 1, 2):  # light banding on every second data row
            for cell in ws[r]:
                if cell.value not in (None, "") and (cell.fill is None or cell.fill.fill_type is None):
                    cell.fill = PatternFill("solid", fgColor=th["band"])
        for ch in getattr(ws, "_charts", []):
            try:
                for j, s in enumerate(ch.series):
                    s.graphicalProperties.solidFill = palette(th)[j % 6]
            except Exception:
                pass
