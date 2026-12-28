"""Eastmoney-backed market adapter via AKShare. No simulated data in production mode."""
from __future__ import annotations
from datetime import datetime,timedelta
from zoneinfo import ZoneInfo
from threading import Lock
from typing import Any
import math

_cache:dict[str,tuple[datetime,Any]]={}
_lock=Lock()
TTL=50

def _cached(key,loader):
    now=datetime.now()
    with _lock:
        hit=_cache.get(key)
        if hit and now-hit[0]<timedelta(seconds=TTL): return hit[1]
    value=loader()
    with _lock: _cache[key]=(now,value)
    return value

def _ak():
    try:
        import akshare as ak
        return ak
    except Exception as exc: raise RuntimeError(f"AKShare不可用：{type(exc).__name__}: {exc}") from exc

def _records(df):
    return df.astype(object).where(df.notna(),None).to_dict(orient="records")

def _number(value):
    try:
        n=float(value)
        return n if math.isfinite(n) else None
    except (TypeError,ValueError): return None

def _integer(value,default=0):
    n=_number(value)
    return int(n) if n is not None else default

def _board_rows(kind):
    ak=_ak()
    if kind=="industry": df=ak.stock_board_industry_name_em()
    elif kind=="concept": df=ak.stock_board_concept_name_em()
    else: raise ValueError("kind仅支持industry或concept")
    if "板块名称" not in df.columns: raise RuntimeError(f"{kind}板块接口字段变化：{list(df.columns)}")
    rows=[]
    for raw in _records(df):
        name=raw.get("板块名称")
        if not name: continue
        pct=_number(raw.get("涨跌幅"))
        rows.append({"name":str(name),"code":str(raw.get("板块代码") or ""),"kind":kind,"change_pct":pct,
          "turnover_yuan":_number(raw.get("成交额")),"leading_stock":raw.get("领涨股票"),
          "leading_change_pct":_number(raw.get("领涨股票-涨跌幅")),"heat_score":round(max(0.0,pct or 0.0),2)})
    return sorted(rows,key=lambda x:x["heat_score"],reverse=True)

def get_sector_snapshot(mode="akshare"):
    if mode!="akshare": raise RuntimeError("生产扫描禁止使用模拟行情；请设置MARKET_DATA_MODE=akshare")
    return _cached("industry",lambda:_board_rows("industry")),_cached("concept",lambda:_board_rows("concept"))

def get_board_constituents(kind,name):
    def load():
        ak=_ak()
        if kind=="industry": df=ak.stock_board_industry_cons_em(symbol=name)
        elif kind=="concept": df=ak.stock_board_concept_cons_em(symbol=name)
        else: raise ValueError("kind仅支持industry或concept")
        out=[]
        for r in _records(df):
            code=str(r.get("代码") or r.get("证券代码") or ""); nm=str(r.get("名称") or r.get("证券简称") or "")
            if not code or not nm or "ST" in nm.upper() or code.startswith(("4","8")): continue
            if not code.startswith(("600","601","603","605","000","001","002","003")): continue
            out.append({"code":code,"name":nm,"change_pct":_number(r.get("涨跌幅")),"latest_price":_number(r.get("最新价")),"turnover_yuan":_number(r.get("成交额"))})
        return out
    return _cached(f"cons:{kind}:{name}",load)

def get_all_stock_snapshot():
    def load():
        df=_ak().stock_zh_a_spot_em(); rows=[]
        for r in _records(df):
            code=str(r.get("代码") or ""); name=str(r.get("名称") or "")
            if not code or not name or code.startswith(("4","8")) or "ST" in name.upper(): continue
            rows.append({"code":code,"name":name,"latest_price":_number(r.get("最新价")),"change_pct":_number(r.get("涨跌幅")),
             "turnover_yuan":_number(r.get("成交额")),"turnover_pct":_number(r.get("换手率")),"volume_ratio":_number(r.get("量比")),"amplitude_pct":_number(r.get("振幅"))})
        return rows
    return _cached("all_stocks",load)

def get_limit_up_pool(trade_date=None):
    date_value=trade_date or datetime.now(ZoneInfo("Asia/Shanghai")).strftime("%Y%m%d")
    def load():
        df=_ak().stock_zt_pool_em(date=date_value); rows=[]
        for r in _records(df):
            code=str(r.get("代码") or ""); name=str(r.get("名称") or "")
            if not code or not name: continue
            rows.append({"code":code,"name":name,"change_pct":_number(r.get("涨跌幅")),"latest_price":_number(r.get("最新价")),
             "turnover_yuan":_number(r.get("成交额")),"turnover_pct":_number(r.get("换手率")),
             "consecutive_limit_ups":_integer(r.get("连板数")),"first_limit_time":r.get("首次封板时间"),
             "last_limit_time":r.get("最后封板时间"),"blast_count":_integer(r.get("炸板次数")),"industry":r.get("所属行业")})
        return rows
    return _cached(f"limit_up:{date_value}",load)

def _normalize_bars(df, date_key):
    rows=[]
    for raw in _records(df):
        rows.append({
            "time":str(raw.get(date_key) or ""),
            "open":_number(raw.get("开盘")),
            "close":_number(raw.get("收盘")),
            "high":_number(raw.get("最高")),
            "low":_number(raw.get("最低")),
            "volume":_number(raw.get("成交量")),
            "amount":_number(raw.get("成交额")),
            "change_pct":_number(raw.get("涨跌幅")),
            "turnover_pct":_number(raw.get("换手率")),
        })
    return rows

def get_intraday_bars(code: str, period: str = "1"):
    if period not in {"1","5","15","30","60"}: raise ValueError("分时周期仅支持1、5、15、30、60分钟")
    def load():
        df=_ak().stock_zh_a_hist_min_em(symbol=code,period=period,adjust="")
        return _normalize_bars(df,"时间")
    return _cached(f"intraday:{code}:{period}",load)

def get_daily_bars(code: str, start_date: str, end_date: str, adjust: str = ""):
    if adjust not in {"","qfq","hfq"}: raise ValueError("复权方式仅支持不复权、qfq、hfq")
    def load():
        df=_ak().stock_zh_a_hist(symbol=code,period="daily",start_date=start_date,end_date=end_date,adjust=adjust)
        return _normalize_bars(df,"日期")
    return _cached(f"daily:{code}:{start_date}:{end_date}:{adjust}",load)
