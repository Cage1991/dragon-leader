"""Independent, bounded public quote adapters (Tencent and Sina).

Only mainland Shanghai/Shenzhen main-board non-ST securities enter rankings.
Sina board membership is cached locally; no simulated quote or inferred streak
is used when a provider is unavailable.
"""
from __future__ import annotations

import json
import math
import re
import sqlite3
import time
from contextlib import contextmanager
from datetime import datetime, time as clock
from pathlib import Path
from threading import Lock
from urllib.error import HTTPError
from urllib.parse import urlencode
from urllib.request import Request, urlopen
from zoneinfo import ZoneInfo

from .config import settings
from .strategy import score_stock

TZ = ZoneInfo("Asia/Shanghai")
SINA = "https://vip.stock.finance.sina.com.cn"
NODE = SINA + "/quotes_service/api/json_v2.php/Market_Center."
DIRECTORIES = {
    "industry": SINA + "/q/view/newSinaHy.php",
    "concept": SINA + "/q/view/newFLJK.php?param=class",
}
TX = "https://qt.gtimg.cn/q="
SOURCE_COOLDOWN = 2700
MEMBER_TTL = 86400
UNIVERSE_TTL = 86400
MAX_CACHE_AGE = 7 * 86400
PAGE_SIZE = 100
TX_BATCH = 50
MIN_COVERAGE = .90
_MAIN = re.compile(r"(?:60[0135]|00[0123])\d{3}$")
_NODE = re.compile(r"[a-zA-Z0-9_]{1,80}$")


class ProviderUnavailable(RuntimeError):
    pass


def number(value):
    try:
        n = float(str(value).strip().rstrip("%"))
        return n if math.isfinite(n) else None
    except (TypeError, ValueError):
        return None


def mainboard(code, name):
    return bool(_MAIN.fullmatch(str(code))) and bool(name) and "ST" not in str(name).upper() and "退" not in str(name)


def _positive(value):
    n = number(value)
    return n if n is not None and n > 0 else None


def _now():
    return datetime.now(TZ)


def in_session(now=None):
    now = now or _now()
    t = now.time()
    return now.weekday() < 5 and (clock(9, 30) <= t <= clock(11, 30) or clock(13, 0) <= t <= clock(15, 0))


class PublicHTTP:
    """One request at a time per provider; never retry a throttled endpoint."""
    def __init__(self, min_gap=.65):
        self.min_gap = min_gap
        self.lock = Lock()
        self.next_at = 0.0
        self.blocked_until = 0.0

    def available(self):
        return time.monotonic() >= self.blocked_until

    def fail(self, delay=120):
        self.blocked_until = max(self.blocked_until, time.monotonic() + delay)

    def get(self, url, encoding="utf-8", params=None):
        with self.lock:
            if not self.available():
                raise ProviderUnavailable("数据源暂处冷却期")
            gap = self.next_at - time.monotonic()
            if gap > 0:
                time.sleep(gap)
            try:
                if params:
                    url += ("&" if "?" in url else "?") + urlencode(params)
                request = Request(url, headers={"User-Agent": "DragonLeader/1.7", "Accept": "*/*"})
                with urlopen(request, timeout=8) as resp:
                    content = resp.read(12_000_001)
                if len(content) > 12_000_000 or not content:
                    raise ProviderUnavailable("响应为空或超出大小限制")
                return content.decode(encoding)
            except HTTPError as exc:
                self.fail(SOURCE_COOLDOWN if exc.code in (403, 429) else 120)
                raise ProviderUnavailable(f"HTTP {exc.code}") from exc
            except Exception as exc:
                self.fail()
                raise ProviderUnavailable(f"{type(exc).__name__}: {str(exc)[:120]}") from exc
            finally:
                self.next_at = time.monotonic() + self.min_gap


tx_http = PublicHTTP()
sina_http = PublicHTTP()
# Serialise membership refresh (including interactive endpoint) separately from quotes.
_member_lock = Lock()
_scan_data_lock = Lock()


@contextmanager
def _cache_connection():
    path = Path(settings.db_path)
    path.parent.mkdir(parents=True, exist_ok=True)
    conn = sqlite3.connect(path, timeout=10)
    try:
        with conn:
            conn.execute("CREATE TABLE IF NOT EXISTS market_cache (key TEXT PRIMARY KEY, updated REAL NOT NULL, value TEXT NOT NULL)")
            yield conn
    finally:
        conn.close()


def cache_read(key, max_age=MAX_CACHE_AGE):
    with _cache_connection() as conn:
        row = conn.execute("SELECT updated,value FROM market_cache WHERE key=?", (key,)).fetchone()
    if row and time.time() - row[0] <= max_age:
        return json.loads(row[1]), max(0, time.time() - row[0])
    return None, None


def cache_write(key, value):
    with _cache_connection() as conn:
        conn.execute("INSERT OR REPLACE INTO market_cache(key,updated,value) VALUES(?,?,?)",
                     (key, time.time(), json.dumps(value, ensure_ascii=False, allow_nan=False)))


def parse_tencent(text):
    rows = {}
    for match in re.finditer(r'v_((?:sh|sz)\d{6})\s*=\s*"([^"]*)"', text):
        sym, body = match.groups()
        f = body.split("~")
        if len(f) < 35 or f[2] != sym[2:] or not mainboard(f[2], f[1]):
            continue
        code, name = f[2], f[1].strip()
        price, prev = _positive(f[3]), _positive(f[4])
        if not price or not prev:
            continue
        def field(i):
            return f[i] if i < len(f) else ""
        dt = field(30)
        try:
            quote_time = datetime.strptime(dt, "%Y%m%d%H%M%S").replace(tzinfo=TZ).isoformat()
        except ValueError:
            continue
        pct = (price / prev - 1) * 100
        provider_pct = number(field(32))
        if provider_pct is None or abs(provider_pct - pct) > .15:
            continue
        # Field 35 contains price/shares-lots/amount in yuan. Prefer exact amount.
        trade = field(35).split("/")
        amount = number(trade[2]) if len(trade) >= 3 else None
        if amount is None:
            ten_thousand = number(field(37))
            amount = ten_thousand * 10000 if ten_thousand is not None else None
        limit = _positive(field(47))
        # A provider-supplied price limit is authoritative for this observation only.
        # Suspended/unrestricted stocks may have no validated limit.
        if limit is not None and (limit < prev or limit / prev > 1.5):
            limit = None
        # Suspended/delisted is not an active observation.
        if field(40).strip().upper() in {"S", "D"}:
            continue
        rows[code] = {
            "code": code, "name": name, "latest_price": price,
            "previous_close": prev, "change_pct": round(pct, 3),
            "turnover_yuan": amount, "turnover_pct": number(field(38)),
            "volume_ratio": number(field(49)), "amplitude_pct": number(field(43)),
            "limit_up_price": limit, "quote_time": quote_time,
            "quote_date_verified": True, "source": "Tencent",
        }
    return list(rows.values())


def sina_quote(raw):
    code, name = str(raw.get("code") or ""), str(raw.get("name") or "").strip()
    if not mainboard(code, name):
        return None
    price, prev = _positive(raw.get("trade")), _positive(raw.get("settlement"))
    if not price or not prev:
        return None
    pct = (price / prev - 1) * 100
    hi, lo = _positive(raw.get("high")), _positive(raw.get("low"))
    return {
        "code": code, "name": name, "latest_price": price,
        "previous_close": prev, "change_pct": round(pct, 3),
        "turnover_yuan": number(raw.get("amount")),
        "turnover_pct": number(raw.get("turnoverratio")),
        "volume_ratio": None,
        "amplitude_pct": round((hi - lo) / prev * 100, 3) if hi and lo else None,
        "limit_up_price": None,
        # Sina's market list exposes a time of day, not an authoritative date.
        "quote_time": str(raw.get("ticktime") or ""),
        "quote_date_verified": False, "source": "Sina",
    }


def _sina_node(node):
    """Get all pages; reject incomplete, duplicate or malformed responses."""
    if not _NODE.fullmatch(node):
        raise ValueError("无效板块代码")
    try:
        count = int(json.loads(sina_http.get(NODE + "getHQNodeStockCount", params={"node": node})))
        if count == 0:
            return []
        if not 0 < count <= 12000:
            raise ValueError(f"异常成分数量 {count}")
        rows = {}
        for page in range(1, math.ceil(count / PAGE_SIZE) + 1):
            raw = json.loads(sina_http.get(NODE + "getHQNodeData",
                         params={"node": node, "page": page, "num": PAGE_SIZE, "sort": "symbol", "asc": 1}))
            if not isinstance(raw, list) or not raw:
                raise ValueError(f"第{page}页无数据")
            for item in raw:
                if not isinstance(item, dict) or not item.get("symbol") or not item.get("code") or not item.get("name"):
                    raise ValueError("行情字段缺失")
                rows[str(item["symbol"])] = item
        # A provider's count may drift slightly during listings. No silent large truncation.
        if len(rows) < count * .98:
            raise ValueError(f"分页不完整 {len(rows)}/{count}")
        return list(rows.values())
    except ProviderUnavailable:
        raise
    except Exception as exc:
        sina_http.fail()
        raise ProviderUnavailable(f"新浪列表无效: {exc}") from exc


def _sina_market():
    raw = _sina_node("hs_a")
    universe = sorted({str(r["code"]) for r in raw if mainboard(r["code"], r["name"])})
    if len(universe) < 1000:
        raise ProviderUnavailable("新浪主板股票池过小")
    rows = [row for raw_row in raw if (row := sina_quote(raw_row))]
    if len(rows) < len(universe) * MIN_COVERAGE:
        raise ProviderUnavailable("新浪报价覆盖率不足")
    cache_write("universe", universe)
    return rows, len(universe)


def _tencent_market(universe):
    rows = {}
    for start in range(0, len(universe), TX_BATCH):
        batch = universe[start:start + TX_BATCH]
        symbols = [("sh" if code.startswith("6") else "sz") + code for code in batch]
        text = tx_http.get(TX + ",".join(symbols), encoding="gb18030")
        normalized = parse_tencent(text)
        if not normalized:
            tx_http.fail(SOURCE_COOLDOWN)
            raise ProviderUnavailable("腾讯报价为空或字段不符，暂停重试")
        allowed = set(batch)
        rows.update((row["code"], row) for row in normalized if row["code"] in allowed)
    if len(rows) < len(universe) * MIN_COVERAGE:
        tx_http.fail()
        raise ProviderUnavailable(f"腾讯覆盖率不足 {len(rows)}/{len(universe)}")
    return list(rows.values()), len(universe)


def quotes():
    """Primary Tencent; initial seed & independent fallback Sina; last cache is explicit."""
    old, age = cache_read("quotes")
    session = in_session()
    universe, _ = cache_read("universe", UNIVERSE_TTL)
    # Switch to Tencent promptly after the initial Sina seed.
    refresh = 50 if session or (old and old.get("source") == "Sina" and universe and tx_http.available()) else 900
    if old and age < refresh:
        return {**old, "cache_age_seconds": round(age), "reused": True}
    errors = []
    if universe and tx_http.available():
        try:
            rows, expected = _tencent_market(universe)
            result = {"rows": rows, "expected": expected, "source": "Tencent", "fetched_at": _now().isoformat(),
                      "errors": [], "stale": False}
            cache_write("quotes", result)
            return result
        except Exception as exc:
            errors.append(f"腾讯行情: {str(exc)[:150]}")
    elif universe:
        errors.append("腾讯行情冷却中")
    try:
        rows, expected = _sina_market()
        result = {"rows": rows, "expected": expected, "source": "Sina", "fetched_at": _now().isoformat(),
                  "errors": errors, "stale": False}
        cache_write("quotes", result)
        return result
    except Exception as exc:
        errors.append(f"新浪行情: {str(exc)[:150]}")
    # If daily universe refresh failed, try Tencent with the recent cached universe.
    if not universe and tx_http.available():
        previous_universe, universe_age = cache_read("universe")
        if previous_universe:
            try:
                rows, expected = _tencent_market(previous_universe)
                result = {"rows": rows, "expected": expected, "source": "Tencent", "fetched_at": _now().isoformat(),
                          "errors": [*errors, "股票池使用近期缓存"], "stale": False, "universe_cache_age_seconds": round(universe_age)}
                cache_write("quotes", result)
                return result
            except Exception as exc:
                errors.append(f"缓存股票池腾讯补取: {str(exc)[:120]}")
    # Keep old snapshot for review only. Never label cache as fresh.
    if old:
        return {**old, "errors": errors, "cache_age_seconds": round(age), "stale": True}
    return {"rows": [], "expected": len(universe or []), "source": None, "errors": errors, "stale": True}


def parse_directory(text, kind):
    start, end = text.find("{"), text.rfind("}")
    if start < 0 or end <= start:
        raise ValueError("板块目录格式错误")
    raw = json.loads(text[start:end + 1])
    if not isinstance(raw, dict):
        raise ValueError("板块目录格式错误")
    result = []
    for node, value in raw.items():
        if not isinstance(value, str) or not _NODE.fullmatch(node):
            continue
        fields = value.split(",")
        if len(fields) < 6 or fields[0] != node or not fields[1]:
            continue
        result.append({"kind": kind, "code": node, "name": fields[1],
                       "provider_priority": number(fields[5]) or 0})
    if not result:
        raise ValueError("板块目录为空")
    return result


def directory(kind):
    if kind not in DIRECTORIES:
        raise ValueError("kind仅支持industry或concept")
    key = "directory:" + kind
    data, age = cache_read(key)
    if data and age < 900:
        return data, None
    try:
        data = parse_directory(sina_http.get(DIRECTORIES[kind], encoding="gb18030"), kind)
        cache_write(key, data)
        return data, None
    except Exception as exc:
        if not isinstance(exc, ProviderUnavailable):
            sina_http.fail()
        return data or [], f"{kind}板块目录不可更新: {str(exc)[:120]}"


def _members(board, force=False):
    key = "members:" + board["kind"] + ":" + board["code"]
    cached, age = cache_read(key)
    if cached is not None and (age < MEMBER_TTL or not force):
        return cached, age
    if not force:
        return None, None
    # Manual requests must not duplicate a scheduled membership lookup.
    with _member_lock:
        cached, age = cache_read(key)
        if cached is not None and age < MEMBER_TTL:
            return cached, age
        try:
            raw = _sina_node(board["code"])
            members = [{"code": str(r["code"]), "name": str(r["name"])}
                       for r in raw if mainboard(r["code"], r["name"])]
            members = list({r["code"]: r for r in members}.values())
            cache_write(key, members)
            return members, 0
        except Exception:
            if cached is not None:
                return cached, age
            raise


def _quote_current(row, now):
    if not row.get("quote_date_verified"):
        return False
    try:
        quote_dt = datetime.fromisoformat(row["quote_time"])
        return quote_dt.date() == now.date() and (not in_session(now) or 0 <= (now - quote_dt).total_seconds() <= 300)
    except (ValueError, TypeError, KeyError):
        return False


def board_result(board, members, age, quote_by_code):
    rows = [quote_by_code[item["code"]] for item in members or [] if item["code"] in quote_by_code]
    coverage = len(rows) / len(members) if members else 0
    complete = members is not None and bool(members) and coverage >= MIN_COVERAGE
    rows = [row for row in rows if row["change_pct"] is not None]
    lead = max(rows, key=lambda r: r["change_pct"]) if rows and complete else None
    pct = round(sum(r["change_pct"] for r in rows)/len(rows), 3) if lead else None
    limit_count = sum(at_limit(row) for row in rows) if complete and all(r.get("limit_up_price") is not None for r in rows) else None
    return {"kind": board["kind"], "name": board["name"], "code": board["code"],
            "change_pct": pct, "heat_score": round(max(0, pct or 0), 2),
            "turnover_yuan": sum(r["turnover_yuan"] for r in rows) if complete and all(r["turnover_yuan"] is not None for r in rows) else None,
            "leading_stock": lead["name"] if lead else None,
            "up_breadth_pct": round(100 * sum(r["change_pct"] > 0 for r in rows) / len(rows),2) if lead else None,
            "leading_change_pct": lead["change_pct"] if lead else None,
            "limit_up_count": limit_count, "member_count": len(members) if members is not None else None,
            "quoted_members": len(rows), "membership_age_seconds": round(age) if age is not None else None,
            "coverage": round(coverage, 4), "data_status": "ok" if lead and age < MEMBER_TTL else "partial",
            "source": "Sina constituents + actual main-board quotes"}


def at_limit(row):
    limit = row.get("limit_up_price")
    return bool(limit and row.get("quote_date_verified") and abs(row["latest_price"] - limit) < .005)


def refresh_boards(quote_by_code):
    groups, errors = {}, []
    for kind in DIRECTORIES:
        boards, warning = directory(kind)
        if warning:
            errors.append(warning)
        # First fill hot areas (3 each per pass) then oldest missing caches.
        # Each request is rate limited; never crawl every concept once per minute.
        pending = []
        for board in boards:
            members, age = _members(board)
            if members is None or age >= MEMBER_TTL:
                pending.append((members is not None, -board["provider_priority"], board))
        pending.sort(key=lambda entry: (entry[0], entry[1], entry[2]["code"]))
        for _, _, board in pending[:3]:
            if not sina_http.available():
                break
            try:
                _members(board, force=True)
            except Exception as exc:
                errors.append(f"{kind}成分股: {str(exc)[:120]}")
                break
        groups[kind] = [board_result(board, *_members(board), quote_by_code) for board in boards]
    return groups, errors


def get_constituents(kind, name):
    boards, _ = directory(kind)
    board = next((b for b in boards if name in (b["name"], b["code"])), None)
    if board is None:
        raise ValueError("板块未找到或目录暂不可用")
    members, age = _members(board, force=True)
    if members is None:
        raise ProviderUnavailable("成分股暂不可用")
    snap, snap_age = cache_read("quotes")
    by_code = {r["code"]: r for r in (snap or {}).get("rows", [])}
    out = []
    for item in members:
        quote = by_code.get(item["code"])
        out.append({**item, "latest_price": None, "change_pct": None, "turnover_yuan": None,
                    **(quote or {}), "quote_cache_age_seconds": round(snap_age) if quote and snap_age is not None else None,
                    "membership_age_seconds": round(age), "quote_stale": not quote or not _quote_current(quote, _now())})
    return out


def build_payload():
    """Compatible dashboard schema with real-data provenance and partial status."""
    with _scan_data_lock:
        snap = quotes()
        rows = snap["rows"]
        quote_by_code = {row["code"]: row for row in rows}
        groups, errors = refresh_boards(quote_by_code)
        now = _now()
        errors = [*snap.get("errors", []), *errors]
        current_count = sum(_quote_current(row, now) for row in rows)
        actual_dates = sorted({str(r["quote_time"])[:10] for r in rows if r.get("quote_date_verified")})
        stock_quality = "ok" if rows and current_count >= len(rows) * MIN_COVERAGE and not snap.get("stale") else ("partial" if rows else "unavailable")
        all_boards = groups["industry"] + groups["concept"]
        sectors = sorted((r for r in all_boards if r["change_pct"] is not None),
                         key=lambda r: r["change_pct"], reverse=True)
        computed = len(sectors)
        if computed < len(all_boards):
            errors.append(f"主板板块缓存初始化中：已计算 {computed}/{len(all_boards)} 个板块")
        # Only a quote with an actual provider price limit and date can be counted.
        valid_limit_rows = [row for row in rows if not snap.get("stale") and _quote_current(row, now) and row.get("limit_up_price") is not None]
        limit_pool = [{**row, "consecutive_limit_ups": None, "blast_count": None} for row in valid_limit_rows if at_limit(row)]
        limit_pool.sort(key=lambda row: row.get("turnover_yuan") or 0, reverse=True)
        limit_complete = bool(rows) and len(valid_limit_rows) >= len(rows) * MIN_COVERAGE and not snap.get("stale")
        if not limit_complete:
            errors.append("涨停价格/报价日期不足，涨停数不可视为全市场完整统计")
        errors.append("连板数与炸板次数需要独立历史数据，暂不推断")
        warning = ("仅沪深主板非ST；新浪板块成分缓存逐步初始化，未完成板块不参与实时排名。"
                   "腾讯/新浪为公开免费接口；新浪列表未提供日期，无法证明实时报价。"
                   "收盘后展示最近报价；缓存、延迟及覆盖率请以数据质量为准。评分仅供观察。")
        if snap.get("stale"):
            warning = "行情获取失败，显示旧缓存（非当前行情）。" + warning
        elif stock_quality != "ok":
            warning = "报价日期或实时性未充分核验。" + warning
        candidates = sorted((score_stock(row) for row in rows), key=lambda r: r["leader_score"], reverse=True)
        quote_label = {"Tencent": "腾讯财经", "Sina": "新浪财经"}.get(snap.get("source"), "行情不可用")
        if snap.get("stale"):
            quote_label += "（旧缓存）"
        elif stock_quality != "ok":
            quote_label += "（日期/延迟未核验）"
        elif not in_session(now):
            quote_label += "（非交易时段最近报价）"
        if snap.get("universe_cache_age_seconds") is not None:
            quote_label += " · 股票池旧缓存"
        quote_label += f" · 新浪板块 {computed}/{len(all_boards)}"
        return {
            "industry_sectors": groups["industry"], "concept_sectors": groups["concept"], "sectors": sectors,
            "stocks": candidates[:100], "stock_count": len(rows), "limit_up_pool": limit_pool,
            "limit_up_count": len(limit_pool) if limit_complete else None,
            "limit_up_ladder": {"counts": {}, "source": "连板历史尚未验证，暂不提供梯队"},
            "market_sentiment": {"phase": "数据不足", "description": "缺少独立炸板和连板数据，不推断市场情绪",
                                 "limit_up_count": len(limit_pool) if limit_complete else None},
            "data_quality": {"sector_snapshot": "ok" if sectors and computed == len(all_boards) else "partial",
                             "stock_snapshot": stock_quality, "limit_up_pool": "partial" if limit_pool or limit_complete else "unavailable",
                             "quote_source": snap.get("source"), "quote_fetched_at": snap.get("fetched_at"),
                             "quote_dates": actual_dates, "quote_cache_age_seconds": snap.get("cache_age_seconds", 0),
                             "quote_date_verified_count": current_count, "expected_stocks": snap["expected"],
                             "covered_stocks": len(rows), "universe_cache_age_seconds": snap.get("universe_cache_age_seconds", 0), "computed_boards": computed, "total_boards": len(all_boards),
                             "partial_errors": errors},
            "data_source": quote_label,
            "warning": warning, "score_method": "原规则评分；缺失量比/连板/炸板项不计分，非买卖信号",
        }
