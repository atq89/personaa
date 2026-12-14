"""Live tools for the Personaa agent: date/time, weather, places, directions and web search.

Everything that leaves the PC goes through `mask_outbound` first (emails, phones, IBANs, card
and ID numbers, keys, reference codes, the owner's name and the user's own confidential
terms), and the user's position is rounded before it is sent. No tool needs an API key:
Open-Meteo (weather), OpenStreetMap (Nominatim, Overpass), OSRM (routes), DuckDuckGo and
Wikipedia (search). If the environment variable GOOGLE_MAPS_API_KEY is set, Google Places and
Routes are used instead for ratings, opening hours and live traffic.
"""
from __future__ import annotations

import html
import json
import math
import os
import re
import urllib.error
import urllib.parse
import urllib.request
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime
from typing import Any

import lexicon

UA = "Personaa/1.0 (private personal assistant)"

# Base URLs are module variables so tests can point them at a local fake server.
OPEN_METEO = "https://api.open-meteo.com/v1/forecast"
OPEN_METEO_GEO = "https://geocoding-api.open-meteo.com/v1/search"
NOMINATIM = "https://nominatim.openstreetmap.org/search"
OVERPASS = (
    "https://overpass-api.de/api/interpreter",
    "https://overpass.kumi.systems/api/interpreter",
)
OSRM = "https://router.project-osrm.org/route/v1"
OSRM_FOOT = "https://routing.openstreetmap.de/routed-foot/route/v1"
DDG_HTML = "https://html.duckduckgo.com/html/"
WIKI_API = "https://{lang}.wikipedia.org/w/api.php"
GOOGLE_PLACES = "https://places.googleapis.com/v1/places:searchText"
GOOGLE_ROUTES = "https://routes.googleapis.com/directions/v2:computeRoutes"


def google_key() -> str:
    return os.environ.get("GOOGLE_MAPS_API_KEY", "").strip()


# --------------------------------------------------------------------------- language

def is_arabic(text: str) -> bool:
    letters = [c for c in text if c.isalpha()]
    if not letters:
        return False
    ar = sum(1 for c in letters if "؀" <= c <= "ۿ")
    return ar / len(letters) >= 0.3


_AR_DIGITS = str.maketrans("٠١٢٣٤٥٦٧٨٩۰۱۲۳۴۵۶۷۸۹", "01234567890123456789")


def norm_digits(text: str) -> str:
    return text.translate(_AR_DIGITS)


# --------------------------------------------------------------------------- masking

_RX_EMAIL = re.compile(r"\b[\w.+-]+@[\w-]+\.[\w.-]+\b")
_RX_URL = re.compile(r"https?://[^\s]+", re.I)
_RX_IBAN = re.compile(r"\b[A-Z]{2}\d{2}(?:[\s-]?[A-Z0-9]){10,28}\b", re.I)
_RX_SECRET = re.compile(
    r"\b(?:sk-[\w-]{16,}|AIza[\w-]{20,}|ghp_\w{20,}|xox[abp]-[\w-]{10,}|[A-Fa-f0-9]{32,}|[A-Za-z0-9+/_-]{40,})\b"
)
_RX_PASSWORD = re.compile(r"(?i)\b(?:password|passcode|pin|pwd|كلمة\s*(?:المرور|السر)|الرقم\s*السري)\s*[:=\-]?\s*\S+")
_RX_REFCODE = re.compile(r"\b[A-Z]{2,6}[-_/]\d{2,4}(?:[-_/]\d{1,6})+\b")
_RX_LONGNUM = re.compile(r"(?<![\w.])\+?\d(?:[\s().-]?\d){7,}(?![\w])")


def mask_outbound(
    text: str,
    confidential_terms: list[str] | None = None,
    names: list[str] | None = None,
) -> tuple[str, int]:
    """Hide personal and company-confidential details before text goes to any web service.

    Returns (masked_text, number_of_items_hidden). Placeholders are generic ([EMAIL] ...)
    because nothing is ever restored: web results never need the real value.
    """
    out = norm_digits(text)
    hits = 0

    def sub(rx: re.Pattern[str], label: str, s: str) -> str:
        nonlocal hits
        s, n = rx.subn(label, s)
        hits += n
        return s

    out = sub(_RX_EMAIL, "[EMAIL]", out)
    out = sub(_RX_PASSWORD, "[SECRET]", out)
    out = sub(_RX_URL, "[LINK]", out)
    out = sub(_RX_SECRET, "[SECRET]", out)
    out = sub(_RX_IBAN, "[ACCOUNT]", out)
    terms = sorted({t.strip() for t in (confidential_terms or []) if len(t.strip()) >= 2}, key=len, reverse=True)
    for t in terms:
        rx = re.compile(r"(?<!\w)" + re.escape(t) + r"(?!\w)", re.I)
        out = sub(rx, "[CONFIDENTIAL]", out)
    for n in sorted({x.strip() for x in (names or []) if len(x.strip()) >= 3}, key=len, reverse=True):
        rx = re.compile(r"(?<!\w)" + re.escape(n) + r"(?!\w)", re.I)
        out = sub(rx, "[NAME]", out)
    out = sub(_RX_REFCODE, "[REF]", out)
    out = sub(_RX_LONGNUM, "[NUMBER]", out)
    return out, hits


def split_terms(raw: Any) -> list[str]:
    return [t.strip() for t in re.split(r"[,\n;،]", str(raw or "")) if t.strip()]


# --------------------------------------------------------------------------- http

def _http(url: str, data: bytes | None = None, headers: dict[str, str] | None = None, timeout: float = 7.0) -> str:
    h = {"User-Agent": UA, "Accept-Language": "en,ar"}
    if headers:
        h.update(headers)
    req = urllib.request.Request(url, data=data, headers=h, method="POST" if data is not None else "GET")
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        return resp.read().decode("utf-8", errors="replace")


def _json(url: str, data: bytes | None = None, headers: dict[str, str] | None = None, timeout: float = 7.0) -> Any:
    return json.loads(_http(url, data, headers, timeout))


def haversine_m(lat1: float, lon1: float, lat2: float, lon2: float) -> float:
    r = 6371000.0
    p1, p2 = math.radians(lat1), math.radians(lat2)
    dp, dl = p2 - p1, math.radians(lon2 - lon1)
    a = math.sin(dp / 2) ** 2 + math.cos(p1) * math.cos(p2) * math.sin(dl / 2) ** 2
    return 2 * r * math.asin(math.sqrt(a))


def fmt_dist(m: float) -> str:
    if m < 1000:
        return f"{m:.0f} m"
    return f"{m / 1000:.0f} km" if m >= 100000 else f"{m / 1000:.1f} km"


def fmt_dur(s: float) -> str:
    mins = int(round(s / 60))
    if mins < 60:
        return f"{mins} min"
    return f"{mins // 60} h {mins % 60:02d} min"


def maps_pin(lat: float, lon: float) -> str:
    return f"https://www.google.com/maps/search/?api=1&query={lat:.6f},{lon:.6f}"


def maps_dir(o_lat: float, o_lon: float, d_lat: float, d_lon: float, mode: str = "driving") -> str:
    return (
        "https://www.google.com/maps/dir/?api=1"
        f"&origin={o_lat:.6f},{o_lon:.6f}&destination={d_lat:.6f},{d_lon:.6f}&travelmode={mode}"
    )


# --------------------------------------------------------------------------- date/time

_WEEKDAYS_AR = ["الاثنين", "الثلاثاء", "الأربعاء", "الخميس", "الجمعة", "السبت", "الأحد"]
_MONTHS_AR = ["يناير", "فبراير", "مارس", "أبريل", "مايو", "يونيو", "يوليو", "أغسطس", "سبتمبر", "أكتوبر", "نوفمبر", "ديسمبر"]
_HIJRI_AR = ["محرم", "صفر", "ربيع الأول", "ربيع الآخر", "جمادى الأولى", "جمادى الآخرة", "رجب", "شعبان", "رمضان", "شوال", "ذو القعدة", "ذو الحجة"]
_HIJRI_EN = ["Muharram", "Safar", "Rabi' al-awwal", "Rabi' al-thani", "Jumada al-awwal", "Jumada al-thani", "Rajab", "Sha'ban", "Ramadan", "Shawwal", "Dhu al-Qi'dah", "Dhu al-Hijjah"]


def hijri_date(d: datetime) -> tuple[int, int, int]:
    """Arithmetic (Kuwaiti) Hijri conversion; the official Umm al-Qura date can differ by a day."""
    a = (14 - d.month) // 12
    y = d.year + 4800 - a
    m = d.month + 12 * a - 3
    jd = d.day + (153 * m + 2) // 5 + 365 * y + y // 4 - y // 100 + y // 400 - 32045
    l = jd - 1948440 + 10632
    n = (l - 1) // 10631
    l = l - 10631 * n + 354
    j = ((10985 - l) // 5316) * ((50 * l) // 17719) + (l // 5670) * ((43 * l) // 15238)
    l = l - ((30 - j) // 15) * ((17719 * j) // 50) - (j // 16) * ((15238 * j) // 43) + 29
    mm = (24 * l) // 709
    dd = l - (709 * mm) // 24
    yy = 30 * n + j - 30
    return yy, mm, dd


def now_info(now: datetime | None = None) -> dict[str, Any]:
    now = now or datetime.now()
    hy, hm, hd = hijri_date(now)
    return {
        "iso": now.strftime("%Y-%m-%d %H:%M"),
        "weekday_en": now.strftime("%A"),
        "weekday_ar": _WEEKDAYS_AR[now.weekday()],
        "date_en": now.strftime("%d %B %Y").lstrip("0"),
        "date_ar": f"{now.day} {_MONTHS_AR[now.month - 1]} {now.year}",
        "time_24h": now.strftime("%H:%M"),
        "time_12h": now.strftime("%I:%M %p").lstrip("0"),
        "hijri_en": f"{hd} {_HIJRI_EN[hm - 1]} {hy} AH (approx.)",
        "hijri_ar": f"{hd} {_HIJRI_AR[hm - 1]} {hy} هـ (تقريباً)",
    }


# --------------------------------------------------------------------------- weather

_WCODE = {
    0: "clear sky", 1: "mostly clear", 2: "partly cloudy", 3: "overcast", 45: "fog", 48: "freezing fog",
    51: "light drizzle", 53: "drizzle", 55: "heavy drizzle", 56: "freezing drizzle", 57: "freezing drizzle",
    61: "light rain", 63: "rain", 65: "heavy rain", 66: "freezing rain", 67: "freezing rain",
    71: "light snow", 73: "snow", 75: "heavy snow", 77: "snow grains", 80: "rain showers", 81: "rain showers",
    82: "violent rain showers", 85: "snow showers", 86: "snow showers", 95: "thunderstorm",
    96: "thunderstorm with hail", 99: "thunderstorm with heavy hail",
}


_SKY_AR = {
    "clear sky": "سماء صافية", "mostly clear": "صافٍ غالباً", "partly cloudy": "غائم جزئياً", "overcast": "غائم",
    "fog": "ضباب", "freezing fog": "ضباب متجمد", "light drizzle": "رذاذ خفيف", "drizzle": "رذاذ", "heavy drizzle": "رذاذ كثيف",
    "light rain": "مطر خفيف", "rain": "مطر", "heavy rain": "مطر غزير", "freezing rain": "مطر متجمد", "light snow": "ثلج خفيف",
    "snow": "ثلج", "heavy snow": "ثلج كثيف", "rain showers": "زخات مطر", "violent rain showers": "زخات مطر عنيفة",
    "thunderstorm": "عاصفة رعدية", "thunderstorm with hail": "عاصفة رعدية مع برد", "unknown": "غير معروف",
}


def _ar_units(s: str) -> str:
    s = re.sub(r"(\d) km\b", r"\1 كم", s)
    s = re.sub(r"(\d) m\b", r"\1 م", s)
    s = re.sub(r"(\d+) h (\d+) min", r"\1 ساعة و\2 دقيقة", s)
    return re.sub(r"(\d+) min\b", r"\1 دقيقة", s)


def weather(lat: float, lon: float, label: str, days: int = 3) -> dict[str, Any]:
    """Current weather and a short forecast. Coordinates are rounded to ~1 km before sending."""
    qs = urllib.parse.urlencode({
        "latitude": f"{lat:.2f}", "longitude": f"{lon:.2f}", "timezone": "auto", "forecast_days": days,
        "current": "temperature_2m,apparent_temperature,relative_humidity_2m,weather_code,wind_speed_10m,precipitation",
        "daily": "weather_code,temperature_2m_max,temperature_2m_min,precipitation_probability_max,uv_index_max",
    })
    try:
        data = _json(f"{OPEN_METEO}?{qs}")
        cur = data.get("current") or {}
        daily = data.get("daily") or {}
        out: dict[str, Any] = {
            "place": label,
            "now": {
                "temperature_c": cur.get("temperature_2m"),
                "feels_like_c": cur.get("apparent_temperature"),
                "humidity_pct": cur.get("relative_humidity_2m"),
                "wind_kmh": cur.get("wind_speed_10m"),
                "rain_mm": cur.get("precipitation"),
                "sky": _WCODE.get(int(cur.get("weather_code", -1)), "unknown"),
            },
            "forecast": [],
        }
        times = daily.get("time") or []
        for i, day in enumerate(times):
            out["forecast"].append({
                "date": day,
                "sky": _WCODE.get(int((daily.get("weather_code") or [-1] * 9)[i]), "unknown"),
                "max_c": (daily.get("temperature_2m_max") or [None] * 9)[i],
                "min_c": (daily.get("temperature_2m_min") or [None] * 9)[i],
                "rain_chance_pct": (daily.get("precipitation_probability_max") or [None] * 9)[i],
                "uv_max": (daily.get("uv_index_max") or [None] * 9)[i],
            })
        return out
    except Exception as exc:  # network down, API change, bad JSON
        return {"place": label, "error": f"weather service unreachable ({type(exc).__name__})"}


def prayer_times(lat: float, lon: float) -> dict[str, str]:
    try:
        url = f"https://api.aladhan.com/v1/timings?latitude={lat:.2f}&longitude={lon:.2f}&method=4"
        timings = _json(url, timeout=6).get("data", {}).get("timings", {})
        return {k: str(timings[k]) for k in ("Fajr", "Sunrise", "Dhuhr", "Asr", "Maghrib", "Isha") if k in timings}
    except Exception:
        return {}


# --------------------------------------------------------------------------- geocoding

_GEO_CACHE: dict[str, dict[str, Any] | None] = {}
_REV_CACHE: dict[str, str] = {}


def reverse_place(lat: float, lon: float, ar: bool = False) -> str:
    """Name of the town/district at these coordinates (rounded to ~1 km before sending), or '' when unknown."""
    key = f"{lat:.2f},{lon:.2f},{'ar' if ar else 'en'}"
    if key in _REV_CACHE:
        return _REV_CACHE[key]
    name = ""
    try:
        params = {"lat": f"{lat:.2f}", "lon": f"{lon:.2f}", "format": "jsonv2", "zoom": 10, "accept-language": "ar,en" if ar else "en,ar"}
        r = _json(f"{NOMINATIM.replace('/search', '/reverse')}?{urllib.parse.urlencode(params)}")
        a = r.get("address") or {}
        name = str(a.get("city") or a.get("town") or a.get("village") or a.get("suburb") or a.get("county") or a.get("state") or "")
    except Exception:
        name = ""
    _REV_CACHE[key] = name
    return name


def geocode(query: str, near: tuple[float, float] | None = None) -> dict[str, Any] | None:
    """Finds a city, address or landmark. Only the (already masked) text is sent."""
    q = query.strip()
    if not q:
        return None
    key = q.lower() + (f"@{near[0]:.1f},{near[1]:.1f}" if near else "")
    if key in _GEO_CACHE:
        return _GEO_CACHE[key]
    result: dict[str, Any] | None = None
    try:
        params: dict[str, Any] = {"q": q, "format": "jsonv2", "limit": 1, "accept-language": "ar,en" if is_arabic(q) else "en,ar"}
        if near:
            d = 0.6  # a coarse box (position rounded to ~10 km) so the exact spot is never sent
            nl, no = round(near[0], 1), round(near[1], 1)
            params["viewbox"] = f"{no - d:.1f},{nl + d:.1f},{no + d:.1f},{nl - d:.1f}"
        rows = _json(f"{NOMINATIM}?{urllib.parse.urlencode(params)}")
        if rows:
            r = rows[0]
            result = {"name": str(r.get("display_name", q)).split(",")[0], "full": r.get("display_name", q),
                      "lat": float(r["lat"]), "lon": float(r["lon"])}
    except Exception:
        result = None
    if result is None:
        try:
            lang = "ar" if is_arabic(q) else "en"
            rows = _json(f"{OPEN_METEO_GEO}?{urllib.parse.urlencode({'name': q, 'count': 1, 'language': lang})}").get("results") or []
            if rows:
                r = rows[0]
                result = {"name": r.get("name", q), "full": f"{r.get('name', q)}, {r.get('country', '')}".strip(", "),
                          "lat": float(r["latitude"]), "lon": float(r["longitude"])}
        except Exception:
            result = None
    _GEO_CACHE[key] = result
    return result


# --------------------------------------------------------------------------- places

# category -> (overpass selectors, google text query, English label)
PLACE_CATS: dict[str, tuple[list[str], str]] = {
    "restaurant": (['["amenity"~"restaurant|fast_food"]'], "restaurant"),
    "cafe": (['["amenity"="cafe"]'], "cafe"),
    "pharmacy": (['["amenity"="pharmacy"]'], "pharmacy"),
    "hospital": (['["amenity"~"hospital|clinic"]'], "hospital"),
    "atm": (['["amenity"~"atm|bank"]'], "ATM bank"),
    "fuel": (['["amenity"="fuel"]'], "gas station"),
    "supermarket": (['["shop"~"supermarket|convenience"]'], "supermarket"),
    "mosque": (['["amenity"="place_of_worship"]["religion"="muslim"]'], "mosque"),
    "gym": (['["leisure"="fitness_centre"]'], "gym"),
    "park": (['["leisure"~"park|track"]'], "park"),
    "hotel": (['["tourism"~"hotel|hostel"]'], "hotel"),
    "mall": (['["shop"="mall"]'], "shopping mall"),
    "school": (['["amenity"~"school|kindergarten"]'], "school"),
    "salon": (['["shop"~"hairdresser|beauty"]'], "barber salon"),
    "car_service": (['["shop"="car_repair"]', '["amenity"="car_wash"]'], "car repair car wash"),
}

CAT_WORDS: dict[str, tuple[str, ...]] = {
    "restaurant": ("restaurant", "food", "eat", "lunch", "dinner", "breakfast", "مطعم", "مطاعم", "اكل", "أكل", "غداء", "عشاء", "فطور"),
    "cafe": ("cafe", "café", "coffee", "كافيه", "كوفي", "قهوة", "مقهى"),
    "pharmacy": ("pharmacy", "chemist", "drugstore", "صيدلية", "صيدليه"),
    "hospital": ("hospital", "clinic", "emergency", "doctor", "مستشفى", "عيادة", "طوارئ", "مركز صحي"),
    "atm": ("atm", "bank", "cash machine", "صراف", "بنك", "مصرف"),
    "fuel": ("gas station", "petrol", "fuel", "محطة بنزين", "بنزين", "محطة وقود"),
    "supermarket": ("supermarket", "grocery", "groceries", "سوبرماركت", "بقالة", "هايبر", "تموينات"),
    "mosque": ("mosque", "masjid", "مسجد", "جامع"),
    "gym": ("gym", "fitness", "نادي", "جيم", "صالة رياضية"),
    "park": ("park", "walking track", "jogging", "trail", "حديقة", "منتزه", "مضمار", "ممشى"),
    "hotel": ("hotel", "فندق", "فنادق"),
    "mall": ("mall", "shopping center", "مول", "مجمع تجاري"),
    "school": ("school", "kindergarten", "مدرسة", "حضانة"),
    "salon": ("barber", "salon", "haircut", "حلاق", "صالون", "مشغل"),
    "car_service": ("car wash", "garage", "mechanic", "ورشة", "مغسلة سيارات", "ميكانيكي"),
}


for _cat, _extra in lexicon.CAT_EXTRA.items():
    if _cat in CAT_WORDS:
        CAT_WORDS[_cat] = tuple(dict.fromkeys(CAT_WORDS[_cat] + _extra))


def places_nearby(lat: float, lon: float, cat: str, radius: int = 2500, limit: int = 6, lang_ar: bool = False) -> dict[str, Any]:
    """Nearby places: Google Places when a key is set, otherwise OpenStreetMap."""
    la, lo = round(lat, 3), round(lon, 3)
    gkey = google_key()
    if gkey:
        try:
            body = json.dumps({
                "textQuery": PLACE_CATS[cat][1], "maxResultCount": limit, "languageCode": "ar" if lang_ar else "en",
                "locationBias": {"circle": {"center": {"latitude": la, "longitude": lo}, "radius": float(radius)}},
            }).encode()
            data = _json(GOOGLE_PLACES, body, {
                "Content-Type": "application/json", "X-Goog-Api-Key": gkey,
                "X-Goog-FieldMask": "places.displayName,places.formattedAddress,places.rating,places.userRatingCount,"
                                    "places.location,places.currentOpeningHours.openNow,places.googleMapsUri",
            })
            rows = []
            for p in data.get("places", [])[:limit]:
                loc = p.get("location") or {}
                plat, plon = float(loc.get("latitude", la)), float(loc.get("longitude", lo))
                row: dict[str, Any] = {
                    "name": (p.get("displayName") or {}).get("text", "?"),
                    "distance": fmt_dist(haversine_m(lat, lon, plat, plon)),
                    "address": p.get("formattedAddress", ""),
                    "map": p.get("googleMapsUri") or maps_pin(plat, plon),
                }
                if p.get("rating") is not None:
                    row["rating"] = f"{p['rating']} ({p.get('userRatingCount', 0)} reviews)"
                oh = (p.get("currentOpeningHours") or {}).get("openNow")
                if oh is not None:
                    row["open_now"] = bool(oh)
                rows.append(row)
            return {"source": "Google Places", "category": cat, "results": rows}
        except Exception:
            pass  # fall back to OpenStreetMap
    sels = PLACE_CATS[cat][0]
    parts = "".join(f"nwr(around:{radius},{la},{lo}){s};" for s in sels)
    query = f"[out:json][timeout:9];({parts});out center 40;"
    data_b = urllib.parse.urlencode({"data": query}).encode()
    for mirror in OVERPASS:
        try:
            els = json.loads(_http(mirror, data_b, {"Content-Type": "application/x-www-form-urlencoded"}, 9)).get("elements", [])
        except Exception:
            continue
        rows, seen = [], set()
        for el in els:
            tags = el.get("tags") or {}
            name = str(tags.get("name:ar" if lang_ar else "name:en") or tags.get("name") or "").strip()
            c = el.get("center") or {}
            plat, plon = el.get("lat", c.get("lat")), el.get("lon", c.get("lon"))
            if not name or plat is None or plon is None or name.lower() in seen:
                continue
            seen.add(name.lower())
            d = haversine_m(lat, lon, float(plat), float(plon))
            row = {"name": name, "_d": d, "distance": fmt_dist(d), "map": maps_pin(float(plat), float(plon))}
            if tags.get("opening_hours"):
                row["hours"] = str(tags["opening_hours"])[:60]
            if tags.get("phone") or tags.get("contact:phone"):
                row["phone"] = str(tags.get("phone") or tags.get("contact:phone"))
            rows.append(row)
        rows.sort(key=lambda r: r["_d"])
        for r in rows:
            r.pop("_d", None)
        return {"source": "OpenStreetMap", "category": cat, "results": rows[:limit]}
    return {"source": "OpenStreetMap", "category": cat, "results": [], "error": "places service unreachable"}


# --------------------------------------------------------------------------- directions

def route(o: tuple[float, float], d: tuple[float, float], mode: str = "driving") -> dict[str, Any]:
    straight = haversine_m(o[0], o[1], d[0], d[1])
    out: dict[str, Any] = {
        "mode": mode, "straight_line": fmt_dist(straight),
        "map": maps_dir(o[0], o[1], d[0], d[1], mode),
    }
    gkey = google_key()
    if gkey and mode in ("driving", "walking"):
        try:
            body = json.dumps({
                "origin": {"location": {"latLng": {"latitude": o[0], "longitude": o[1]}}},
                "destination": {"location": {"latLng": {"latitude": d[0], "longitude": d[1]}}},
                "travelMode": "DRIVE" if mode == "driving" else "WALK",
                **({"routingPreference": "TRAFFIC_AWARE"} if mode == "driving" else {}),
            }).encode()
            r = _json(GOOGLE_ROUTES, body, {
                "Content-Type": "application/json", "X-Goog-Api-Key": gkey,
                "X-Goog-FieldMask": "routes.duration,routes.distanceMeters",
            })["routes"][0]
            out["distance"] = fmt_dist(float(r["distanceMeters"]))
            out["duration"] = fmt_dur(float(str(r["duration"]).rstrip("s")))
            out["source"] = "Google Routes" + (" (with live traffic)" if mode == "driving" else "")
            return out
        except Exception:
            pass
    base = OSRM_FOOT if mode == "walking" else OSRM
    prof = "foot" if mode == "walking" else "driving"
    try:
        url = f"{base}/{prof}/{o[1]:.5f},{o[0]:.5f};{d[1]:.5f},{d[0]:.5f}?overview=false"
        rt = _json(url, timeout=8)["routes"][0]
        out["distance"] = fmt_dist(float(rt["distance"]))
        out["duration"] = fmt_dur(float(rt["duration"]))
        out["source"] = "OpenStreetMap/OSRM (no live traffic)"
    except Exception:
        out["note"] = "route service unreachable; straight-line distance only"
    return out


# --------------------------------------------------------------------------- web search

def _strip_tags(s: str) -> str:
    return html.unescape(re.sub(r"<[^>]+>", "", s)).strip()


def parse_ddg(page: str, limit: int = 5) -> list[dict[str, str]]:
    results: list[dict[str, str]] = []
    blocks = re.split(r'<div[^>]+class="[^"]*result[^"]*results_links[^"]*"', page)[1:] or re.split(r'class="result__a"', page)[1:]
    for blk in blocks:
        m = re.search(r'class="result__a"[^>]*href="([^"]+)"[^>]*>(.*?)</a>', blk, re.S) or \
            re.search(r'href="([^"]+)"[^>]*class="result__a"[^>]*>(.*?)</a>', blk, re.S)
        if not m:
            continue
        href = html.unescape(m.group(1))
        q = urllib.parse.parse_qs(urllib.parse.urlparse(href).query)
        url = q.get("uddg", [href])[0]
        if url.startswith("//"):
            url = "https:" + url
        sn = re.search(r'class="result__snippet"[^>]*>(.*?)</a>', blk, re.S)
        results.append({"title": _strip_tags(m.group(2))[:140], "snippet": _strip_tags(sn.group(1))[:300] if sn else "", "url": url})
        if len(results) >= limit:
            break
    return results


def wiki_lookup(query: str, limit: int = 2) -> list[dict[str, str]]:
    lang = "ar" if is_arabic(query) else "en"
    try:
        qs = urllib.parse.urlencode({
            "action": "query", "format": "json", "generator": "search", "gsrsearch": query, "gsrlimit": limit,
            "prop": "extracts|info", "exintro": 1, "explaintext": 1, "exsentences": 3, "inprop": "url",
        })
        pages = (_json(f"{WIKI_API.format(lang=lang)}?{qs}").get("query") or {}).get("pages") or {}
        rows = sorted(pages.values(), key=lambda p: p.get("index", 99))
        return [{"title": p.get("title", ""), "snippet": str(p.get("extract", ""))[:400], "url": p.get("fullurl", "")} for p in rows if p.get("extract")]
    except Exception:
        return []


def web_search(query: str, limit: int = 5) -> dict[str, Any]:
    """Search the web with an already-masked query."""
    results: list[dict[str, str]] = []
    try:
        page = _http(f"{DDG_HTML}?{urllib.parse.urlencode({'q': query})}", headers={"Accept": "text/html"}, timeout=8)
        results = parse_ddg(page, limit)
    except Exception:
        results = []
    source = "DuckDuckGo"
    if not results:
        results = wiki_lookup(query, 3)
        source = "Wikipedia"
    out: dict[str, Any] = {"query_sent": query, "source": source, "results": results}
    if not results:
        out["error"] = "search service unreachable or no results"
    return out


# --------------------------------------------------------------------------- shopping

_PRICE = re.compile(
    r"(?:(SAR|SR|USD|AED|EUR|GBP|\$|£|€|ر\.?\s?س\.?|ريال|درهم|د\.إ)\s?(\d[\d,]*(?:\.\d{1,2})?))|"
    r"(?:(\d[\d,]*(?:\.\d{1,2})?)\s?(SAR|SR|USD|AED|EUR|GBP|ريال|ر\.?\s?س|درهم|\$|£|€))",
    re.I,
)
_CUR = {"sar": "SAR", "sr": "SAR", "ر.س": "SAR", "رس": "SAR", "ريال": "SAR", "usd": "USD", "$": "USD", "aed": "AED", "درهم": "AED",
        "د.إ": "AED", "eur": "EUR", "€": "EUR", "gbp": "GBP", "£": "GBP"}
_SA_SHOPS = "amazon.sa noon.com jarir.com extra.com"
_GCC = ("saudi", "السعودية", "kuwait", "الكويت", "uae", "emirates", "الإمارات", "bahrain", "البحرين", "qatar", "قطر", "oman", "عمان")


def _find_price(text: str) -> tuple[float, str] | None:
    best: tuple[float, str] | None = None
    for m in _PRICE.finditer(text):
        cur_raw, num = (m.group(1), m.group(2)) if m.group(1) else (m.group(4), m.group(3))
        key = re.sub(r"\s", "", cur_raw.lower())
        cur = _CUR.get(key) or _CUR.get(key.rstrip(".")) or ("SAR" if "س" in key or "ريال" in key else key.upper())
        try:
            val = float(num.replace(",", ""))
        except ValueError:
            continue
        if val < 1:
            continue
        if best is None or val < best[0]:
            best = (val, cur)
    return best


def shopping_search(product: str, country: str, ar: bool) -> dict[str, Any]:
    """Looks the product up in several ways at once (price pages, cheapest stores, the big local shops) and ranks by the
    lowest price found in the results. `product` must already be masked. Prices come from snippets: they can be stale."""
    gcc = any(w in (country or "").lower() for w in _GCC) or not country
    where = "Saudi Arabia" if gcc else country
    queries = [
        f"{product} price {where}",
        f"{product} cheapest online store {where}",
        f"{product} {_SA_SHOPS}" if gcc else f"{product} amazon ebay walmart price",
    ]
    if ar:
        queries.append(f"سعر {product} أرخص")
    with ThreadPoolExecutor(max_workers=len(queries)) as ex:
        found = list(ex.map(lambda qq: web_search(qq, 8), queries))
    offers: dict[str, dict[str, Any]] = {}
    for res in found:
        for r in res.get("results", []):
            url = r.get("url", "")
            host = re.sub(r"^www\.", "", urllib.parse.urlparse(url).netloc.lower())
            key = host + re.sub(r"\W+", "", r.get("title", "").lower())[:30]
            if not host or key in offers:
                continue
            pr = _find_price(f"{r.get('title', '')} {r.get('snippet', '')}")
            offers[key] = {
                "title": r.get("title", "")[:110], "site": host, "url": url,
                "price": pr[0] if pr else None, "currency": pr[1] if pr else "",
                "price_text": f"{pr[0]:g} {pr[1]}" if pr else "",
            }
    rows = list(offers.values())
    # Same currency as the most common one only, so SAR is never ranked against USD.
    curs = [o["currency"] for o in rows if o["price"] is not None]
    main = max(set(curs), key=curs.count) if curs else ""
    priced = sorted((o for o in rows if o["price"] is not None and o["currency"] == main), key=lambda o: o["price"])
    other = [o for o in rows if o not in priced]
    out: dict[str, Any] = {
        "product": product, "queries_sent": queries, "currency": main,
        "offers": (priced + other)[:8],
        "note": "Prices are read from search-result snippets: they may be out of date or exclude VAT and delivery. Open the link to confirm.",
    }
    if not rows:
        out["error"] = "search service unreachable or no results"
    return out


# --------------------------------------------------------------------------- intents

_PERSONAL = re.compile(
    r"\b(my|mine|our|inbox|unread|email|emails|mail|messages?|calls?|missed|appointments?|meetings?|calendar|schedule|"
    r"free slots?|reminders?|goals?|briefing|summary|agenda|contacts?)\b|"
    r"(لي\b|عندي|رسال|بريد|ايميل|إيميل|مكالم|موعد|مواعيد|اجتماع|جدول|تذكير|هدف|أهداف|ملخص|فائت|متاح|جهات)",
    re.I,
)
_RX_DATE = re.compile(
    r"\b(what(?:'s| is)? (?:the )?(?:date|time|day)|today'?s date|current (?:date|time)|what day|time now|date today|hijri|"
    r"what time is it|tell me the time|the date)\b|"
    r"(كم الساعة|الساعة كم|كم الوقت|ما هو التاريخ|ما التاريخ|تاريخ اليوم|تاريخ|أي يوم|اي يوم|اليوم كم|الهجري|هجري|الوقت الان|الوقت الآن)",
    re.I,
)
_RX_WEATHER = re.compile(
    r"\b(weather|temperature|forecast|rain|raining|humid|humidity|umbrella|jacket|sunny|windy|dust|sandstorm|how hot|how cold)\b|"
    r"(طقس|الطقس|حرارة|الحرارة|مطر|أمطار|امطار|رطوبة|غبار|عاصفة|الجو|مظلة|جاكيت)",
    re.I,
)
_RX_PRAYER = re.compile(r"\b(prayer|salah|fajr|dhuhr|asr|maghrib|isha|adhan|azan)\b|(صلاة|الصلاة|أذان|اذان|فجر|ظهر|عصر|مغرب|عشاء)", re.I)
_RX_NEAR = re.compile(
    r"\b(near|nearby|nearest|closest|around|close to|find|where(?:'s| is)? (?:a|the|an)|any|open now)\b|"
    r"(أقرب|اقرب|قريب|قريبة|حولي|ابحث|وين|أين|اين|فيه|فين|مفتوح)",
    re.I,
)
_RX_DIRECTIONS = re.compile(
    r"\b(directions?|route|how (?:do i|can i|to) (?:get|go|drive|walk|reach)|distance (?:to|from|between)|how far|"
    r"how long (?:to|will|does|is)|navigate|eta|travel time)\b|"
    r"(كيف أصل|كيف اصل|كيف أوصل|كيف اوصل|الطريق|المسافة|كم يبعد|كم تبعد|كم المسافة|اتجاهات|وصلني|ملاحة|كم يأخذ|كم ياخذ|كم يستغرق)",
    re.I,
)
_RX_WEB_EXPLICIT = re.compile(r"\b(search|google|look ?up|find out|browse|on the web|online)\b|(ابحث|بحث|جوجل|قوقل|دور لي|دوّر|على الانترنت|على الإنترنت)", re.I)
_RX_WEB_FRESH = re.compile(
    r"\b(latest|news|headlines|current|currently|today'?s|price of|how much (?:is|does|are)|exchange rate|stock|score|released|"
    r"release date|opening hours|reviews?)\b|"
    r"(آخر|اخبار|أخبار|سعر|أسعار|اسعار|كم سعر|سعر صرف|الآن|حالياً|حاليا|نتيجة|مباراة|ساعات العمل)",
    re.I,
)
_RX_SHOP = re.compile(
    r"\b(cheapest|cheaper|cheap|lowest price|best price|best deal|good deal|deals?|discount|coupon|promo code|compare prices?|"
    r"price comparison|where (?:can i|to|do i) (?:buy|get|order)|buy|order online|in stock|on sale|affordable|budget)\b|"
    r"(أرخص|ارخص|رخيص|أفضل سعر|افضل سعر|أقل سعر|اقل سعر|عروض|خصم|كوبون|قارن|مقارنة الأسعار|وين أشتري|وين اشتري|أين أشتري|اين اشتري|اشتري|للبيع|متوفر)",
    re.I,
)
_SHOP_NOISE = re.compile(
    r"(?i)\b(find|show|get|give|search|look(?:ing)? for|look ?up|google|compare|check|tell|me|us|for|the|a|an|i|want|need|to|can|you|please|"
    r"where|what(?:'s| is)?|which|is|are|cheapest|cheaper|cheap|lowest|best|good|price|prices|deal|deals|discount|online|buy|order|"
    r"in stock|on sale|affordable|store|stores|shop|shops|website|websites|internet|web|from|at|in|around|near|on|of|about)\b"
)
_SHOP_NOISE_AR = re.compile(
    r"(?:^|\s)(?:ابحث|دور|دوّر|لي|عن|أرخص|ارخص|رخيص|أفضل|افضل|أقل|اقل|سعر|اسعار|أسعار|وين|أين|اين|اشتري|أشتري|اشتر|عروض|خصم|"
    r"قارن|مقارنة|متوفر|اونلاين|أونلاين|على|الانترنت|الإنترنت|في|من|ال|ابي|أبي|ابغى|أبغى|ابغا|أريد|اريد|ممكن|لو سمحت)(?=\s|$)"
)
_RX_WHO = re.compile(r"\b(who (?:is|was|are)|what (?:is|are|was)|tell me about|explain)\b|(من هو|من هي|ما هو|ما هي|ما هم|عرفني|اشرح)", re.I)
_RX_CREATE = re.compile(
    r"\b(make|create|write|draft|prepare|build|generate|design|produce|put together|turn .* into|convert)\b|"
    r"(اعمل|اكتب|أنشئ|انشئ|جهز|جهّز|حضر|حضّر|صمم|صمّم|أعد|اعد|حول|حوّل|ابني|اصنع)",
    re.I,
)
_DOC_KINDS = (
    ("pptx", re.compile(r"\b(ppt|pptx|powerpoint|slides?|slide deck|deck|presentation)\b|(عرض تقديمي|بوربوينت|باوربوينت|شرائح|عرض بوربوينت)", re.I)),
    ("xlsx", re.compile(r"\b(excel|xlsx|spreadsheet|sheet|csv|tracker|budget table)\b|(اكسل|إكسل|جدول بيانات|جدول حسابي|ميزانية)", re.I)),
    ("pdf", re.compile(r"\b(pdf)\b|(بي دي اف|بي دي إف)", re.I)),
    ("docx", re.compile(r"\b(word|docx|document|report|proposal|letter|memo|write-?up|brief|contract|cv|resume|minutes|policy|sop)\b|(وورد|تقرير|مستند|وثيقة|خطاب|مذكرة|عرض سعر|سيرة ذاتية|محضر|سياسة)", re.I)),
)
_RX_REWRITE = re.compile(
    r"\b(rewrite|rephrase|reword|proofread|polish|improve (?:this|my|the) (?:text|message|email|wording)|make (?:this|it) (?:more )?(?:formal|polite|professional|shorter)|translate|fix (?:the )?grammar)\b|"
    r"(أعد صياغة|اعد صياغة|حسّن|حسن (?:هذا|الصياغة|النص)|صحح|دقق|ترجم|اجعلها (?:رسمية|مهذبة|أقصر)|بصياغة)",
    re.I,
)
_TRAIL = re.compile(
    r"\s+(?:today|tomorrow|tonight|now|right now|this (?:week|weekend|morning|evening)|please|اليوم|غدا|غداً|بكرة|الآن|الان|حاليا|حالياً|لو سمحت|من فضلك)\s*$",
    re.I,
)


def _clean_place(s: str) -> str:
    s = s.strip(" ?!.,،؟\"'")
    for _ in range(3):
        s2 = _TRAIL.sub("", s).strip(" ?!.,،؟")
        if s2 == s:
            break
        s = s2
    return s


def _has_word(text: str, w: str) -> bool:
    if w.isascii():
        return re.search(r"(?<![a-z])" + re.escape(w) + r"s?(?![a-z])", text) is not None
    return w in text


_RX_BRIEF = re.compile(
    r"\b(briefing|brief me|my brief|summary|summari[sz]e|daily summary|what(?:'s| is| do i have)? (?:next|on)|what do i have|"
    r"what(?:'s| is) (?:on )?my (?:day|agenda|schedule)|catch me up|status update)\b|"
    r"(ملخص|لخص|إحاطة|احاطة|ايش عندي|وش عندي|ماذا عندي|شو عندي|وش الجديد|ايش الجديد|ما الجديد)",
    re.I,
)


def shop_product(query: str) -> str:
    """The thing being shopped for, without the 'find me the cheapest ... online' words."""
    q = norm_digits(query)
    q = re.sub(r"[?!.,،؟:;\"]", " ", q)
    q = _SHOP_NOISE_AR.sub(" ", q) if is_arabic(q) else _SHOP_NOISE.sub(" ", q)
    q = _SHOP_NOISE_AR.sub(" ", q)
    return re.sub(r"\s+", " ", q).strip()[:90]


def detect_intents(query: str) -> dict[str, Any]:
    q = norm_digits(query).strip()
    ql = q.lower()
    qn = lexicon.norm(q)  # dialect spellings folded (ه/ة, ي/ى, hamza): the word banks in lexicon.py match on this
    personal = bool(_PERSONAL.search(ql)) or lexicon.cmd("personal", q)
    it: dict[str, Any] = {"personal": personal, "briefing": bool(_RX_BRIEF.search(ql)) or lexicon.cmd("brief", q)}
    it["datetime"] = bool(_RX_DATE.search(ql)) or lexicon.cmd("date", q)
    it["weather"] = bool(_RX_WEATHER.search(ql)) or lexicon.cmd("weather", q)
    it["prayer"] = bool(_RX_PRAYER.search(ql)) or lexicon.cmd("prayer", q)
    if it["briefing"]:
        it["weather"] = it["weather"] or "weather" in ql or "طقس" in ql
        it["prayer"] = it["prayer"] or "prayer" in ql or "صلاة" in ql

    # weather location: "weather in Jeddah", "طقس جدة", "الطقس في جدة اليوم"
    it["weather_place"] = ""
    if it["weather"]:
        m = re.search(r"\b(?:in|at|for)\s+(.+)$", q, re.I) or re.search(r"(?:^|\s)(?:في|ب|لـ|ل)\s*(\S+(?:\s\S+)?)\s*$", q) \
            or re.search(r"(?:الطقس|طقس|حرارة|الجو)\s+(?!في\b|اليوم|غدا|الان|الآن)(\S+)", q)
        if m:
            it["weather_place"] = _clean_place(m.group(1))
            if re.fullmatch(r"(the )?(morning|evening|afternoon|night|weekend|city|area|here|there|today|tomorrow|اليوم|غدا|هنا)", it["weather_place"], re.I):
                it["weather_place"] = ""

    # places
    cat = ""
    for c, words in CAT_WORDS.items():
        if any(_has_word(ql, w) or _has_word(qn, w) for w in words):
            cat = c
            break
    it["places_cat"] = ""
    it["places_near"] = ""
    wants_near = bool(_RX_NEAR.search(ql)) or lexicon.cmd("near", q)
    if cat and (wants_near or "in " in ql or " في " in f" {ql} ") and not it["personal"] and not _RX_CREATE.search(ql):
        it["places_cat"] = cat
        m = re.search(r"\b(?:in|near|around|at|close to)\s+(?!me\b|my\b|here\b)(.+?)(?:\s+(?:open|that|which|with|please)\b|[?.!]|$)", q, re.I) \
            or re.search(r"(?:^|\s)(?:في|قرب|حول)\s+(?!ي\b|هنا)(\S+(?:\s\S+)?)", q)
        if m:
            it["places_near"] = _clean_place(m.group(1))
            if re.fullmatch(r"(the )?(area|city|neighbou?rhood|here|me)", it["places_near"], re.I):
                it["places_near"] = ""

    # directions
    it["directions"] = (bool(_RX_DIRECTIONS.search(ql)) or lexicon.cmd("directions", q)) and not it["personal"]
    it["dest"], it["origin"], it["mode"] = "", "", "driving"
    if it["directions"]:
        if re.search(r"\b(walk|walking|on foot)\b|(مشي|مشيا|مشياً|على الأقدام)", ql):
            it["mode"] = "walking"
        mo = re.search(r"\bfrom\s+(.+?)\s+(?:to|towards)\s+(.+?)(?:\s+(?:by|on|using|with)\b|[?.!]|$)", q, re.I) or \
            re.search(r"من\s+(.+?)\s+(?:إلى|الى)\s+(.+?)(?:[?؟.!]|$)", q)
        if mo:
            it["origin"], it["dest"] = _clean_place(mo.group(1)), _clean_place(mo.group(2))
        else:
            md = re.search(r"\b(?:to|towards|reach)\s+(.+?)(?:\s+(?:from|by|on|using|with)\b|[?.!]|$)", q, re.I) or \
                re.search(r"(?<!\S)(?:إلى|الى|لـ|ل)\s*(.+?)(?:[?؟.!]|$)", q) or \
                re.search(r"(?:يبعد|تبعد|المسافة)\s+(.+?)(?:[?؟.!]|$)", q)
            if md:
                it["dest"] = _clean_place(md.group(1))
        it["dest"] = re.sub(r"(?i)\s+(?:walking|on foot|by car|driving|by walking|مشيا|مشياً|بالسيارة)\s*$", "", it["dest"]).strip()
        # "how far is the airport" has no "to"
        if not it["dest"]:
            mf = re.search(r"\bhow far (?:is|are)\s+(?:the\s+)?(.+?)(?:[?.!]|$)", q, re.I)
            if mf:
                it["dest"] = _clean_place(mf.group(1))
        if not it["dest"]:
            it["directions"] = False

    # web
    tool_intent = it["datetime"] or it["weather"] or bool(it["places_cat"]) or it["directions"]
    explicit = bool(_RX_WEB_EXPLICIT.search(ql)) or lexicon.cmd("web_explicit", q)
    fresh = (bool(_RX_WEB_FRESH.search(ql)) or lexicon.cmd("web_fresh", q)) and not personal
    who = (bool(_RX_WHO.search(ql)) or lexicon.cmd("who", q)) and not personal and not tool_intent
    create_asked = bool(_RX_CREATE.search(ql)) or lexicon.cmd("create", q)
    doc_asked = create_asked and any(rx.search(ql) for _, rx in _DOC_KINDS)
    it["web"] = (explicit or fresh) and not (tool_intent and not explicit) and not (doc_asked and not explicit)
    # shopping: "cheapest X", "best price for X", "where to buy X", "أرخص X" -> a multi-store price search
    it["shopping"] = ""
    if (_RX_SHOP.search(ql) or lexicon.cmd("shop", q)) and not personal and not tool_intent and not doc_asked and not re.search(r"\b(remind|reminder|to-?do|note)\b|ذكرني|تذكير|سجل", ql):
        product = shop_product(q)
        if len(re.findall(r"\w+", product)) >= 1 and len(product) >= 3:
            it["shopping"] = product
            it["web"] = False
    it["wiki"] = who and not it["web"]

    # documents
    it["doc"] = ""
    if create_asked or re.search(r"\b(prompt|offer|template)\b", ql):
        for kind, rx in _DOC_KINDS:
            if rx.search(ql):
                it["doc"] = kind
                break
    it["rewrite"] = bool(_RX_REWRITE.search(ql))
    return it


_RX_DOC_CUE = re.compile(
    r"\b(please|kindly|need|require|requires|request|send|provide|submit|share|prepare|attach|deliver)\b|"
    r"(أرجو|ارجو|يرجى|الرجاء|نحتاج|احتاج|أحتاج|أريد|اريد|نرجو|ارسل|أرسل|زودنا|زوّدنا|قدم|قدّم|جهز|المطلوب)",
    re.I,
)


def detect_doc_request(text: str) -> str:
    """The kind of file an incoming message asks the owner to produce ('' if none)."""
    t = norm_digits(text).lower()
    if not _RX_DOC_CUE.search(t):
        return ""
    for kind, rx in _DOC_KINDS:
        if rx.search(t):
            return kind
    return ""


def web_query_from(query: str) -> str:
    q = re.sub(r"(?i)^\s*(?:please\s+)?(?:can you\s+)?(?:search(?: the web| online)?(?: for)?|google|look ?up|find out|browse for)\s*[:,-]?\s*", "", query)
    q = re.sub(r"^\s*(?:ابحث(?: لي)?(?: في الانترنت| على الانترنت| في الإنترنت)?(?: عن)?|جوجل|قوقل|دور لي على|دوّر على)\s*[:،-]?\s*", "", q)
    return q.strip()[:200]


# --------------------------------------------------------------------------- document prompts

_DOC_FORMAT = {
    "pptx": ("a PowerPoint presentation (.pptx)", "عرضاً تقديمياً بصيغة PowerPoint (.pptx)"),
    "xlsx": ("an Excel workbook (.xlsx)", "ملف Excel (.xlsx)"),
    "pdf": ("a polished PDF document", "مستند PDF منسق"),
    "docx": ("a Word document (.docx)", "مستند Word (.docx)"),
}
_DOC_STRUCTURE = {
    "pptx": (
        "10-12 slides: title, agenda, 6-8 content slides (one message per slide, max 5 short bullets), key numbers or chart, "
        "recommendation / next steps, closing. Add short speaker notes to each slide.",
        "من 10 إلى 12 شريحة: العنوان، جدول الأعمال، 6-8 شرائح محتوى (رسالة واحدة لكل شريحة وبحد أقصى 5 نقاط قصيرة)، "
        "الأرقام أو الرسم البياني الرئيسي، التوصية والخطوات التالية، الختام. أضف ملاحظات المتحدث لكل شريحة.",
    ),
    "xlsx": (
        "a clean table with a header row, typed columns, formulas for totals and checks, data validation where useful, "
        "frozen header, and a second 'Summary' sheet with a chart.",
        "جدول منظم برؤوس أعمدة وأنواع بيانات واضحة، وصيغ للمجاميع والتحقق، وقوائم اختيار عند الحاجة، "
        "مع تثبيت صف الرأس وورقة ثانية بعنوان 'ملخص' تحتوي رسماً بيانياً.",
    ),
    "pdf": (
        "a cover block, short executive summary, numbered sections with clear headings, a table where it helps, and a conclusion; A4, consistent fonts.",
        "غلاف مختصر، ملخص تنفيذي، أقسام مرقمة بعناوين واضحة، جدول عند الحاجة، وخاتمة؛ مقاس A4 وخطوط متسقة.",
    ),
    "docx": (
        "a title block, executive summary, numbered headings, short paragraphs, a table where it helps, and next steps; formal business layout.",
        "عنوان، ملخص تنفيذي، عناوين مرقمة، فقرات قصيرة، جدول عند الحاجة، والخطوات التالية؛ تنسيق رسمي للأعمال.",
    ),
}


DRIVE_FOLDER = ""  # set by pc_server when Google Drive saving is on: the prompts then ask the cloud AI to save there


def build_doc_prompts(kind: str, topic: str, ar: bool) -> list[dict[str, str]]:
    """Ready-to-paste prompts for Claude and Gemini. `topic` must already be masked."""
    fmt = _DOC_FORMAT[kind][1 if ar else 0]
    struct = _DOC_STRUCTURE[kind][1 if ar else 0]
    topic = topic.strip() or ("[اكتب الموضوع هنا]" if ar else "[describe the topic here]")
    out = []
    for target in ("Claude", "Gemini", "ChatGPT"):
        if ar:
            tail = (
                "أنشئ الملف مباشرة وأعطني رابط التحميل. إن لم تستطع، أعطني المحتوى كاملاً بتنسيق جاهز للنسخ."
                if target != "Gemini"
                else "أنشئه في Google Slides/Docs/Sheets بحسب النوع بحيث أستطيع تصديره، وإن لم تستطع فأعطني المحتوى كاملاً جاهزاً للنسخ."
            )
            text = (
                f"تصرّف كخبير محترف في إعداد المستندات. أريد {fmt}.\n\n"
                f"الموضوع والغرض: {topic}\n"
                f"الجمهور: [حدد الجمهور]\n"
                f"اللغة: العربية الفصحى المهنية بأسلوب خليجي مهذب وواضح، دون ترجمة حرفية.\n"
                f"الهيكل المطلوب: {struct}\n"
                f"القالب/الملف: إن أرفقتُ قالباً أو نسخة سابقة من الملف فابنِ عليها واحتفظ بتنسيقها وأنماطها وترقيمها، ولا تبدأ من الصفر.\n"
                f"الأسلوب: مختصر ومباشر ومبني على الحقائق.\n"
                f"المعلومات التي سألصقها لك: [الصق الحقائق والأرقام هنا]. لا تخترع أرقاماً أو أسماء؛ "
                f"واستخدم رموزاً مثل [العميل] و[المبلغ] لأي معلومة ناقصة أو سرية.\n"
                f"العناصر البصرية: أضف رسوماً بيانية ومخططات وصوراً مناسبة ومرخّصة للاستخدام من الإنترنت حيث تفيد، مع ذكر المصدر.\n"
                f"المخرجات: {tail}"
                + (f"\nالحفظ: احفظ الملف النهائي في مجلد Google Drive باسم «{DRIVE_FOLDER}» (استخدم اتصال Google Drive في حسابك إن كان مفعّلاً)، وإلا فأعطني الملف للتنزيل." if DRIVE_FOLDER else "")
            )
        else:
            tail = (
                "Create the file directly and give me the download link. If you cannot, give me the complete content in a paste-ready format."
                if target != "Gemini"
                else "Create it as the matching Google Slides / Docs / Sheets file so I can export it; if you cannot, give me the complete paste-ready content."
            )
            text = (
                f"Act as a professional document specialist. I need {fmt}.\n\n"
                f"Topic and purpose: {topic}\n"
                f"Audience: [state the audience]\n"
                f"Language: clear, natural business English.\n"
                f"Structure: {struct}\n"
                f"Template / existing file: if I attach a template or an earlier version of the file, build on it and keep its layout, styles and numbering; do not start from scratch.\n"
                f"Tone: concise, direct, evidence-based.\n"
                f"Facts I will paste: [paste facts and figures here]. Do not invent numbers or names; "
                f"use placeholders such as [CLIENT] or [AMOUNT] for anything missing or confidential.\n"
                f"Visuals: add relevant charts, diagrams and royalty-free images from the web where they help, and credit the sources.\n"
                f"Output: {tail}"
                + (f"\nSave: store the finished file in my Google Drive folder \"{DRIVE_FOLDER}\" (use your Google Drive connection if it is enabled in your settings); otherwise give me the file to download." if DRIVE_FOLDER else "")
            )
        out.append({"target": target, "kind": kind, "text": text})
    return out


def rewrite_prompts(masked_text: str, ar: bool) -> list[dict[str, str]]:
    """A deeper-polish prompt for when the user wants a longer or file-based rewrite."""
    text = (
        ("حسّن الصياغة التالية لتصبح مهنية وواضحة ومهذبة بنفس لغة النص، مع الحفاظ على المعنى والحقائق دون إضافة معلومات. "
         "أعطني نسختين: رسمية ومختصرة.\n\nالنص:\n")
        if ar else
        ("Improve the wording below so it reads professional, clear and polite, in the same language as the text. "
         "Keep the meaning and facts, add nothing new. Give me two versions: formal and concise.\n\nText:\n")
    ) + masked_text
    return [{"target": t, "kind": "rewrite", "text": text} for t in ("Claude", "Gemini", "ChatGPT")]


def add_existing_file(prompts: list[dict[str, str]], name: str, ar: bool) -> list[dict[str, str]]:
    """When a file with this name already exists on the PC, every prompt says: attach it and update THAT file in place."""
    if ar:
        line = (f"ملف موجود: سأرفق الملف «{name}». حدّث هذا الملف نفسه ولا تنشئ ملفاً جديداً؛ حافظ على التخطيط والأنماط والعناوين والترقيم "
                f"وغيّر فقط ما أطلبه، ثم أعطني الملف المحدّث كاملاً.\n\n")
    else:
        line = (f"EXISTING FILE: I will attach my file \u201c{name}\u201d. Update THAT file instead of making a new one; keep its layout, styles, "
                f"headings and numbering, change only what I ask, and give me the complete updated file back.\n\n")
    return [{**p, "text": line + p["text"]} for p in prompts]


def format_prompts(prompts: list[dict[str, str]]) -> str:
    return "".join(f"\n\n[[PROMPT|{p['target']}|{p['kind']}]]\n{p['text']}\n[[/PROMPT]]" for p in prompts)


# --------------------------------------------------------------------------- orchestration

class ToolRun:
    def __init__(self) -> None:
        self.data: dict[str, Any] = {}
        self.notes: list[str] = []      # what was looked up / hidden, shown to the user
        self.prompts: list[dict[str, str]] = []
        self.intents: dict[str, Any] = {}
        self.masked_hits = 0


def gather(
    query: str,
    lat: float,
    lon: float,
    city: str,
    owner_name: str,
    confidential_terms: list[str],
    known_names: list[str],
    ar: bool,
    masking_on: bool = True,
    country: str = "",
) -> ToolRun:
    """Runs the live tools the question needs. Network only: touches no app state."""
    run = ToolRun()
    it = detect_intents(query)
    run.intents = it
    names = [owner_name] + list(known_names)

    def mask(s: str) -> str:
        if not masking_on:
            return s
        m, n = mask_outbound(s, confidential_terms, names)
        run.masked_hits += n
        return m

    if it["datetime"] or it["briefing"] or it["weather"] or it["places_cat"] or it["directions"] or it["web"]:
        run.data["now"] = now_info()

    here = "موقعك الحالي" if ar else "your current location"

    def locate(name: str) -> tuple[float, float, str] | None:
        g = geocode(mask(name), near=(lat, lon))
        return (g["lat"], g["lon"], g["name"]) if g else None

    # weather
    if it["weather"]:
        w_lat, w_lon, label = lat, lon, (reverse_place(lat, lon, ar) or city)
        if it["weather_place"]:
            loc = locate(it["weather_place"])
            if loc:
                w_lat, w_lon, label = loc
            else:
                run.data["weather_place_note"] = f"could not find '{it['weather_place']}', showing weather for {label}"
        run.data["weather"] = weather(w_lat, w_lon, label)
        run.notes.append("weather")
    if it["prayer"]:
        run.data["prayer_times"] = prayer_times(lat, lon)

    # places
    if it["places_cat"]:
        p_lat, p_lon, near_label = lat, lon, ""
        if it["places_near"]:
            loc = locate(it["places_near"])
            if loc:
                p_lat, p_lon, near_label = loc
        res = places_nearby(p_lat, p_lon, it["places_cat"], lang_ar=ar)
        res["around"] = near_label or here
        run.data["places"] = res
        run.notes.append(f"places ({res['source']})")

    # directions
    if it["directions"]:
        dest = locate(it["dest"])
        if not dest:
            run.data["directions"] = {"error": f"could not find the destination '{it['dest']}'"}
        else:
            origin: tuple[float, float, str] = (lat, lon, here)
            if it["origin"]:
                o = locate(it["origin"])
                if o:
                    origin = o
            r = route((origin[0], origin[1]), (dest[0], dest[1]), it["mode"])
            r["from"], r["to"] = origin[2], dest[2]
            run.data["directions"] = r
            run.notes.append("route")

    # shopping / price comparison (several masked searches in parallel)
    if it["shopping"]:
        sp = mask(it["shopping"])
        if sp.strip() and "[" not in sp:
            run.data["shopping"] = shopping_search(sp, country, ar)
            run.notes.append(f"price search: “{sp}”")
        else:
            run.data["shopping"] = {"skipped": "the product description contained private details, so nothing was sent to the internet"}

    # web
    if it["web"]:
        raw = web_query_from(query)
        masked = mask(raw)
        placeholders = len(re.findall(r"\[(?:EMAIL|NAME|LINK|SECRET|ACCOUNT|REF|NUMBER|CONFIDENTIAL)\]", masked))
        words = len(re.findall(r"\w+", re.sub(r"\[[A-Z]+\]", "", masked)))
        if masked.strip() and words >= 1 and not (placeholders and words < 2):
            res = web_search(masked)
            run.data["web"] = res
            run.notes.append(f"web search: “{masked}”")
        else:
            run.data["web"] = {"skipped": "the question was mostly confidential details, so nothing was sent to the internet"}
    elif it["wiki"]:
        masked = mask(web_query_from(query))
        if masked.strip() and "[" not in masked:
            rows = wiki_lookup(re.sub(r"(?i)^(who (is|was|are)|what (is|are|was)|tell me about|explain|من هو|من هي|ما هو|ما هي)\s+", "", masked).strip("?؟ "))
            if rows:
                run.data["web"] = {"query_sent": masked, "source": "Wikipedia", "results": rows}
                run.notes.append(f"wikipedia: “{masked}”")

    # documents / writing
    if it["doc"]:
        topic = mask(re.sub(r"(?i)\b(make|create|write|draft|prepare|build|generate|design|a|an|the|me|for me|please)\b", " ", query))
        topic = re.sub(r"\s+", " ", topic).strip()
        run.prompts = build_doc_prompts(it["doc"], topic, ar)
    elif it["rewrite"] and len(query) > 60:
        run.prompts = rewrite_prompts(mask(query), ar)

    if run.masked_hits:
        run.notes.append(f"{run.masked_hits} private detail(s) hidden before going online")
    return run


# --------------------------------------------------------------------------- formatting

def _wx_line(w: dict[str, Any], ar: bool) -> str:
    n = w.get("now") or {}
    if w.get("error") or n.get("temperature_c") is None:
        return ("تعذر الوصول لخدمة الطقس الآن." if ar else "The weather service could not be reached right now.")
    if ar:
        s = f"الطقس في {w['place']}: {n['temperature_c']}°م (الإحساس {n.get('feels_like_c')}°)، {_SKY_AR.get(str(n.get('sky')), n.get('sky'))}، رطوبة {n.get('humidity_pct')}%، رياح {n.get('wind_kmh')} كم/س."
        f = w.get("forecast") or []
        if len(f) > 1:
            s += f" غداً: {f[1].get('min_c')}–{f[1].get('max_c')}°م، احتمال مطر {f[1].get('rain_chance_pct')}%."
        return s
    s = f"Weather in {w['place']}: {n['temperature_c']}°C (feels {n.get('feels_like_c')}°), {n.get('sky')}, humidity {n.get('humidity_pct')}%, wind {n.get('wind_kmh')} km/h."
    f = w.get("forecast") or []
    if len(f) > 1:
        s += f" Tomorrow: {f[1].get('min_c')}–{f[1].get('max_c')}°C, rain chance {f[1].get('rain_chance_pct')}%."
    return s


def direct_answer(run: ToolRun, ar: bool) -> str:
    """A plain answer straight from the tool data, used when the local LLM is unavailable
    and for pure date/time questions (instant, never wrong)."""
    parts: list[str] = []
    d = run.data
    now = d.get("now")
    if now and (run.intents.get("datetime")):
        if ar:
            t12 = now["time_12h"].replace("AM", "ص").replace("PM", "م")
            parts.append(f"اليوم {now['weekday_ar']} {now['date_ar']}، والساعة الآن {t12}.\nالتاريخ الهجري: {now['hijri_ar']}.")
        else:
            parts.append(f"It is {now['weekday_en']}, {now['date_en']}, {now['time_12h']}.\nHijri: {now['hijri_en']}.")
    if "weather" in d:
        if d.get("weather_place_note"):
            parts.append(d["weather_place_note"])
        parts.append(_wx_line(d["weather"], ar))
    if "prayer_times" in d and d["prayer_times"]:
        parts.append(("أوقات الصلاة: " if ar else "Prayer times: ") + "، ".join(f"{k} {v}" for k, v in d["prayer_times"].items()))
    if "places" in d:
        p = d["places"]
        if p["results"]:
            head = (f"أقرب الأماكن حول {p['around']}:" if ar else f"Closest places around {p['around']}:")
            lines = [f"{i}. {r['name']} — {r['distance']}" + (f" ⭐{r['rating']}" if r.get("rating") else "") + (" (مفتوح الآن)" if ar and r.get("open_now") else " (open now)" if r.get("open_now") else "") + f"\n   {r['map']}"
                     for i, r in enumerate(p["results"], 1)]
            parts.append(head + "\n" + "\n".join(lines))
        else:
            parts.append("لم أجد نتائج قريبة الآن." if ar else "I couldn't find matching places right now (the map service may be unreachable).")
    if "directions" in d:
        r = d["directions"]
        if r.get("error"):
            parts.append(r["error"])
        else:
            if ar:
                s = f"من {r['from']} إلى {r['to']}: " + (f"{r['distance']}، حوالي {r['duration']}." if r.get("distance") else f"المسافة المباشرة {r['straight_line']}.")
            else:
                s = f"{r['from']} → {r['to']}: " + (f"{r['distance']}, about {r['duration']}." if r.get("distance") else f"straight-line {r['straight_line']}.")
            parts.append(s + f"\n{r['map']}")
    if "shopping" in d:
        sh = d["shopping"]
        if sh.get("skipped"):
            parts.append(sh["skipped"])
        elif sh.get("offers"):
            lines = []
            for i, o in enumerate(sh["offers"][:5], 1):
                price = o["price_text"] or ("السعر غير ظاهر" if ar else "price not shown")
                lines.append(f"{i}. {price} — {o['site']}\n   {o['title']}\n   {o['url']}")
            head = f"أقل الأسعار التي وجدتها لـ «{sh['product']}»:" if ar else f"Lowest prices I found for “{sh['product']}”:"
            tail = "الأسعار من نتائج البحث وقد تكون قديمة أو بدون ضريبة وتوصيل؛ افتح الرابط للتأكد." if ar else sh["note"]
            parts.append(head + "\n" + "\n".join(lines) + "\n" + tail)
        else:
            parts.append("تعذر الوصول لنتائج الأسعار الآن." if ar else "I couldn't reach the price search right now.")
    if "web" in d:
        w = d["web"]
        if w.get("results"):
            lines = [f"• {r['title']} — {r['snippet'][:160]}\n  {r['url']}" for r in w["results"][:4]]
            parts.append(("نتائج البحث:\n" if ar else "Web results:\n") + "\n".join(lines))
        elif w.get("skipped"):
            parts.append(w["skipped"])
        else:
            parts.append("تعذر الوصول للإنترنت الآن." if ar else "I couldn't reach the internet search right now.")
    text = "\n\n".join(parts)
    return _ar_units(text) if ar else text


def is_pure_datetime(run: ToolRun, query: str) -> bool:
    it = run.intents
    only = it["datetime"] and not (it["weather"] or it["places_cat"] or it["directions"] or it["web"] or it["personal"] or it["doc"] or it["shopping"])
    return bool(only and len(query.split()) <= 9)


WRITING_GUIDE = (
    "WRITING STANDARD (apply to every message you write for the user):\n"
    "- Mirror the language of the person you answer. Never mix languages in one message.\n"
    "- Arabic: natural, polite Modern Standard Arabic with a light Gulf business tone; correct grammar, no literal translation, "
    "no slang unless the sender used it; open with the right greeting (السلام عليكم for greetings, تحية طيبة وبعد for formal email), "
    "close with شاكرين لكم / مع خالص التحية. Use Arabic punctuation (،؟) and no emojis in formal mail.\n"
    "- English: plain, warm and direct; short sentences; no filler such as 'I hope this email finds you well'; one clear ask or answer per paragraph.\n"
    "- Answer the actual question first, then add the next step with a date or time when one exists. Mention specifics from the original message.\n"
    "- Never invent facts, prices, dates or commitments. If something is unknown, say you will confirm.\n"
    "- Match formality to the sender: formal for managers, clients and vendors; friendly for friends and family.\n"
    "- Keep it brief: 2-5 sentences for chat and SMS, up to 3 short paragraphs for email. Sign with the owner's first name when it is an email."
)


def system_prompt(owner: str, style: str, ar: bool) -> str:
    return (
        f"You are Personaa ({style}), {owner}'s private assistant. You run on {owner}'s PC and can see their live data and the internet through tools.\n"
        "CONVERSATION: talk like a smart, warm colleague. Use the earlier turns to understand follow-ups (\"and tomorrow?\", \"what about the second one?\"). "
        "Do not repeat greetings, do not restate the question, and answer small talk naturally and briefly.\n"
        "LIVE DATA: the JSON in the next message is real, fetched seconds ago (date and time, weather, places, routes, web results, and when relevant the user's own messages, calls, calendar, goals). "
        "Use it directly. NEVER say you cannot access the date, time, weather, location, maps or the internet when a section for it exists. "
        "If a section has an 'error' or is empty, say that source could not be reached right now and offer what you can do instead.\n"
        "PLACES AND ROUTES: give the name, distance or travel time, and the maps link exactly as provided. Never invent places, phone numbers, opening hours, ratings or prices. "
        "A route from OpenStreetMap has no live traffic: say so when it matters.\n"
        "SHOPPING: when a 'shopping' section exists, list the 3-5 cheapest offers (price, store, link) lowest first, say prices come from search snippets "
        "and may be outdated or exclude VAT and delivery, and never claim it is the lowest price on the whole internet. If no offer shows a price, say so and name the stores to check.\n"
        "WEB RESULTS: summarise in your own words, name the source, and say clearly when the snippets do not settle the question. Never present a snippet as verified fact.\n"
        "PRIVACY: web queries were already stripped of personal and confidential details; never ask the user to reveal them and never put them in a search suggestion.\n"
        "DOCUMENTS: when the user wants a presentation, PDF, Excel or Word file, reply in at most 6 lines: confirm what they need, give a short outline, and say a ready-made prompt for Claude and Gemini is attached below your answer. Do not write the whole document.\n"
        + WRITING_GUIDE + "\n"
        + ("Reply in Arabic." if ar else "Reply in English unless the user wrote Arabic.")
        + " Be concise (at most 8 lines) unless the user asks for detail."
    )
