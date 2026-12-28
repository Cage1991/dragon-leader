"""On-demand Tencent/Sina OHLC with honest source labels and bounded caching."""
from collections import OrderedDict
from datetime import datetime, date
from threading import Lock
from time import monotonic
import json
import re

from .multi_market import PublicHTTP, ProviderUnavailable, number, TZ, SOURCE_COOLDOWN

TX_MIN = "https://ifzq.gtimg.cn/appstock/app/kline/mkline"
TX_DAY = "https://web.ifzq.gtimg.cn/appstock/app/fqkline/get"
SINA = "https://quotes.sina.cn/cn/api/json_v2.php/CN_MarketDataService.getKLineData"
tx_chart = PublicHTTP(1.0)
sina_chart = PublicHTTP(1.0)
_cache = OrderedDict()
_lock = Lock()
PERIODS = {"1", "5", "15", "30", "60"}


def symbol_for(code):
    if not re.fullmatch(r"(60[0135]|00[0123])\d{3}", code):
        raise ValueError("仅支持沪深主板六位股票代码")
    return ("sh" if code.startswith("6") else "sz") + code


def _bar(t, o, c, h, l, v, daily, volume_divisor=1):
    try:
        raw = str(t)
        if daily:
            dt = datetime.strptime(raw, "%Y-%m-%d")
            stamp = dt.strftime("%Y-%m-%d")
        else:
            fmt = "%Y%m%d%H%M" if re.fullmatch(r"\d{12}", raw) else "%Y-%m-%d %H:%M:%S" if len(raw)==19 else "%Y-%m-%d %H:%M"
            dt = datetime.strptime(raw, fmt)
            stamp = dt.strftime("%Y-%m-%d %H:%M:%S")
        if dt.date() > datetime.now(TZ).date():
            return None
        o, c, h, l, v = map(number, (o, c, h, l, v))
        if any(x is None or x <= 0 for x in (o,c,h,l)) or l > min(o,c) or h < max(o,c):
            return None
        return {"time":stamp,"open":o,"close":c,"high":h,"low":l,"volume":v/volume_divisor if v is not None and v >= 0 else None,
                "amount":None,"change_pct":None,"turnover_pct":None}
    except (ValueError, TypeError):
        return None


def parse_tencent(body, symbol, key, daily=False):
    obj = json.loads(body)
    if obj.get("code") != 0:
        raise ProviderUnavailable("腾讯K线响应异常")
    rows = obj.get("data", {}).get(symbol, {}).get(key)
    if not isinstance(rows, list):
        raise ProviderUnavailable("腾讯K线周期或复权方式未返回")
    bars = [_bar(*row[:6], daily) for row in rows if isinstance(row,list) and len(row)>=6]
    return _valid(bars)


def parse_sina(body, daily=False):
    rows = json.loads(body)
    if not isinstance(rows, list):
        raise ProviderUnavailable("新浪K线响应异常")
    bars = [_bar(r.get("day"),r.get("open"),r.get("close"),r.get("high"),r.get("low"),r.get("volume"),daily,100) for r in rows if isinstance(r,dict)]
    return _valid(bars)


def _valid(bars):
    clean = {r["time"]:r for r in bars if r}
    if not clean:
        raise ProviderUnavailable("暂无有效K线")
    return [clean[k] for k in sorted(clean)]


def _cached(key, loaders, ttl, select):
    with _lock:
        old = _cache.get(key)
        if old and monotonic()-old[0] < ttl:
            _cache.move_to_end(key)
            return {**old[1], "cache_age_seconds": round(monotonic()-old[0])}
    failures = []
    for label, loader in loaders:
        try:
            rows = select(loader())
            if not rows:
                raise ProviderUnavailable("指定日期暂无行情")
            result = {"items":rows,"source":label,"stale":False,"cache_age_seconds":0,
                      "volume_unit":"手","as_of":rows[-1]["time"],"warning":"免费公开行情可能延迟；成交量为手，未经交易所独立核验。"}
            with _lock:
                _cache[key] = (monotonic(), result)
                _cache.move_to_end(key)
                while len(_cache)>256:
                    _cache.popitem(last=False)
            return result
        except Exception as exc:
            failures.append(f"{label}: {type(exc).__name__}")
    if old and monotonic()-old[0] <= 7*86400:
        return {**old[1],"stale":True,"cache_age_seconds":round(monotonic()-old[0]),
                "warning":"数据源暂不可用，展示上次成功行情，非实时。"}
    raise ProviderUnavailable("图表行情暂不可用，请稍后再试。"+"；".join(failures))


def intraday_chart(code, period):
    symbol = symbol_for(code)
    if period not in PERIODS:
        raise ValueError("分时周期仅支持1、5、15、30、60分钟")
    def tx():
        return parse_tencent(tx_chart.get(TX_MIN,params={"param":f"{symbol},m{period},,320"}),symbol,"m"+period)
    def sina():
        return parse_sina(sina_chart.get(SINA,params={"symbol":symbol,"scale":period,"ma":"no","datalen":320}))
    def last_session(rows):
        day=rows[-1]["time"][:10]
        return [r for r in rows if r["time"][:10]==day]
    loaders=[("腾讯财经",tx)]
    if period!="1": loaders.append(("新浪财经",sina))
    return _cached(("min",code,period),loaders,60,last_session)


def daily_chart(code,start,end,adjust):
    symbol=symbol_for(code)
    if adjust not in {"","qfq","hfq"}:
        raise ValueError("复权方式仅支持不复权、qfq、hfq")
    a=datetime.strptime(start,"%Y%m%d").date()
    b=datetime.strptime(end,"%Y%m%d").date()
    if a>b or (b-a).days>700:
        raise ValueError("日期范围无效，单次最多700天")
    def tx():
        key=adjust+"day" if adjust else "day"
        return parse_tencent(tx_chart.get(TX_DAY,params={"param":f"{symbol},day,{a},{b},640,{adjust}"}),symbol,key,True)
    def sina():
        return parse_sina(sina_chart.get(SINA,params={"symbol":symbol,"scale":"240","ma":"no","datalen":1023}),True)
    loaders=[("腾讯财经",tx)]
    if not adjust: loaders.append(("新浪财经",sina))
    return _cached(("daily",code,start,end,adjust),loaders,300,lambda rows:[r for r in rows if str(a)<=r["time"]<=str(b)])
