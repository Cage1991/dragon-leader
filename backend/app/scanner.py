from datetime import datetime
from zoneinfo import ZoneInfo
from .config import settings
from .market import get_sector_snapshot,get_all_stock_snapshot,get_limit_up_pool
from .strategy import score_stock,market_sentiment,build_limit_ladder
from .db import save_scan

from threading import Lock
from time import monotonic

_scan_lock = Lock()
_retry_at = 0.0
_multi_last_start = -1000.0

def run_scan():
    global _retry_at, _multi_last_start
    if not _scan_lock.acquire(blocking=False):
        return {"status":"busy","warning":"扫描正在进行","sectors":[],"stocks":[]}
    try:
        if settings.market_data_mode == "multi":
            if monotonic() - _multi_last_start < 50:
                return {"status":"cached","warning":"多源扫描间隔保护，请刷新看板","sectors":[],"stocks":[]}
            _multi_last_start = monotonic()
            return _scan_multi()
        remaining = _retry_at - monotonic()
        if remaining > 0:
            return {"status":"cooldown","retry_after":int(remaining)+1,
                    "warning":"行情接口限流，暂停扫描","sectors":[],"stocks":[]}
        result = _scan_once()
        errors = [result.get("error",""), *result.get("data_quality",{}).get("partial_errors",[])]
        if any(_limited(e) for e in errors):
            _retry_at = monotonic() + 2700
            result["retry_after"] = 2700
        return result
    finally:
        _scan_lock.release()


def _scan_multi():
    from .multi_market import build_payload
    now = datetime.now(ZoneInfo("Asia/Shanghai")).isoformat(timespec="seconds")
    try:
        payload = build_payload()
    except Exception as exc:
        msg = f"多源扫描失败：{type(exc).__name__}: {exc}"[:500]
        payload = {"sectors": [], "industry_sectors": [], "concept_sectors": [], "stocks": [],
                   "stock_count": 0, "error": msg, "warning": msg}
        save_scan(now, "multi", "error", msg, 0, payload)
        return {"scanned_at": now, "status": "error", "mode": "multi", "sector_count": 0, **payload}
    count = payload["data_quality"]["total_boards"]
    quality = payload["data_quality"]
    status = "partial" if payload.get("stock_count") else "error"
    if quality["quote_source"] and quality["computed_boards"]:
        msg = f"多源扫描：{payload['stock_count']}只主板股票，{quality['computed_boards']}/{quality['total_boards']}个板块已计算；连板历史待补"
    else:
        msg = "行情或板块数据尚不完整，请查看数据质量"
    save_scan(now, "multi", status, msg, count, payload)
    return {"scanned_at": now, "status": status, "mode": "multi", "sector_count": count, **payload}

def _limited(error):
    return any(token in str(error).lower() for token in ("ratelimit", "限流", "too many requests", "http 429"))

def _scan_once():
    now=datetime.now(ZoneInfo("Asia/Shanghai")).isoformat(timespec="seconds")
    try: industry,concept=get_sector_snapshot(settings.market_data_mode)
    except Exception as e:
        msg=f"板块行情获取失败，未生成有效扫描结果：{type(e).__name__}: {e}"[:500]
        if _limited(msg):
            msg = "行情限流，自动和手动扫描暂停45分钟。" + msg
        save_scan(now,settings.market_data_mode,"error",msg,0,{"sectors":[],"stocks":[],"error":msg})
        return {"scanned_at":now,"status":"error","mode":settings.market_data_mode,"sector_count":0,"sectors":[],"industry_sectors":[],"concept_sectors":[],"stocks":[],"error":msg}
    partial=[]
    try: stocks=get_all_stock_snapshot()
    except Exception as e: stocks=[]; partial.append(f"全市场股票快照不可用：{type(e).__name__}: {e}")
    try:
        if any(_limited(e) for e in partial):
            raise RuntimeError("行情限流，暂停后续请求")
        limit_pool=get_limit_up_pool(); pool_ok=True
    except Exception as e: limit_pool=[]; pool_ok=False; partial.append(f"涨停池数据不可用，连板梯队暂不可判断：{type(e).__name__}: {e}")
    by_code={x["code"]:x for x in limit_pool}
    enriched=[score_stock({**s,**by_code.get(s["code"],{})}) for s in stocks]
    enriched.sort(key=lambda x:x["leader_score"],reverse=True)
    sectors=sorted(industry+concept,key=lambda x:x.get("heat_score",0),reverse=True)
    blasts=sum(int(x.get("blast_count") or 0)>0 for x in limit_pool)
    sentiment=market_sentiment(len(limit_pool),blasts,len(stocks)) if pool_ok else {"phase":"数据不足","description":"涨停池接口不可用，不能判断涨停家数与炸板率"}
    payload={"industry_sectors":industry,"concept_sectors":concept,"sectors":sectors,"stocks":enriched[:100],"stock_count":len(stocks),"limit_up_pool":limit_pool,"limit_up_count":len(limit_pool),"limit_up_ladder":build_limit_ladder(limit_pool) if pool_ok else {"counts":{},"source":"涨停池不可用，梯队数据缺失"},"market_sentiment":sentiment,"data_quality":{"sector_snapshot":"ok","stock_snapshot":"ok" if stocks else "unavailable","limit_up_pool":"ok" if pool_ok else "unavailable","partial_errors":partial},"warning":"数据来自东方财富公开接口经AKShare适配。评分仅用于筛选观察对象，不是买卖信号；接口延迟、限频、字段变化需持续监控。","data_source":"Eastmoney via AKShare","score_method":"涨幅30+换手15+成交额15+量比10+连板25-炸板惩罚15，封顶100；非预测模型"}
    count=len(industry)+len(concept); status="partial" if partial else "ok"
    message="扫描完成（部分数据源不可用）" if partial else "全市场及板块扫描完成"
    save_scan(now,settings.market_data_mode,status,message,count,payload)
    return {"scanned_at":now,"status":status,"mode":settings.market_data_mode,"sector_count":count,**payload}
