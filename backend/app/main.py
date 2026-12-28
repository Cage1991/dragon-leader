from contextlib import asynccontextmanager
from datetime import datetime, timedelta
import re
from fastapi import BackgroundTasks, FastAPI, Header, HTTPException, Query
import secrets
from apscheduler.schedulers.background import BackgroundScheduler
from .config import settings
from .db import init_db, list_scans
from .scanner import run_scan
from .market import get_board_constituents, get_intraday_bars, get_daily_bars

scheduler = BackgroundScheduler(timezone="Asia/Shanghai")

def validate_code(code: str):
    if not re.fullmatch(r"\d{6}", code):
        raise HTTPException(status_code=400, detail="股票代码必须为6位数字")

def authorize(x_api_key):
    if not x_api_key or not secrets.compare_digest(x_api_key, settings.api_key):
        raise HTTPException(status_code=401, detail="API Key无效")

@asynccontextmanager
async def lifespan(app: FastAPI):
    if settings.api_key == "change-this-before-deploy" or len(settings.api_key) < 24:
        raise RuntimeError("请先设置至少24位随机DRAGON_API_KEY，拒绝使用默认弱密钥")
    init_db()
    if settings.enable_scheduler:
        scheduler.add_job(run_scan, "interval", seconds=settings.scan_interval_seconds, id="sector_scan", replace_existing=True, max_instances=1, coalesce=True, misfire_grace_time=60)
        scheduler.start()
    yield
    if scheduler.running:
        scheduler.shutdown(wait=False)

app = FastAPI(title="Dragon Leader API", version="1.7.0", lifespan=lifespan)

@app.get("/health")
def health():
    return {"status":"ok","version":"1.7.0","scan_interval_seconds":settings.scan_interval_seconds,"market_data_mode":settings.market_data_mode}

@app.get("/api/v1/dashboard")
def dashboard(x_api_key: str = Header(default="")):
    authorize(x_api_key)
    history = list_scans(1)
    if history:
        return history[0]["payload"] | {"scanned_at":history[0]["scanned_at"],"scan_status":history[0]["status"],"scan_message":history[0]["message"],"mode":history[0]["mode"]}
    return {"sectors":[],"warning":"尚无扫描记录，请先手动扫描"}

@app.post("/api/v1/scan")
def scan(background_tasks: BackgroundTasks, x_api_key: str = Header(default="")):
    authorize(x_api_key)
    if settings.market_data_mode == "multi":
        # The old Android client has a 30-second POST timeout. A universe
        # bootstrap takes longer; send the latest snapshot immediately.
        background_tasks.add_task(run_scan)
        history = list_scans(1)
        payload = history[0]["payload"] if history else {"sectors": [], "stocks": []}
        return {**payload, "status": "queued", "scanned_at": history[0]["scanned_at"] if history else None,
                "data_source": "扫描已排队，请刷新 · " + str(payload.get("data_source", "正在初始化"))}
    return run_scan()

@app.get("/api/v1/stocks")
def stocks(limit: int = Query(default=50, ge=1, le=100), x_api_key: str = Header(default="")):
    authorize(x_api_key)
    history = list_scans(1)
    if not history:
        return {"items":[],"warning":"尚无扫描记录"}
    payload = history[0]["payload"]
    return {"items":payload.get("stocks",[])[:limit],"stock_count":payload.get("stock_count",0),"limit_up_pool":payload.get("limit_up_pool",[]),"market_sentiment":payload.get("market_sentiment",{})}

@app.get("/api/v1/stocks/{code}/intraday")
def intraday(code: str, period: str = Query(default="1"), x_api_key: str = Header(default="")):
    authorize(x_api_key)
    validate_code(code)
    try:
        items=get_intraday_bars(code,period)
        return {"code":code,"period":period,"count":len(items),"items":items,"source":"Eastmoney via AKShare","warning":"分钟线接口受数据源、交易时段和限流影响，不保证实时或完整。"}
    except ValueError as exc:
        raise HTTPException(status_code=400,detail=str(exc)) from exc
    except Exception as exc:
        raise HTTPException(status_code=502,detail=f"分时数据获取失败：{type(exc).__name__}: {exc}") from exc

@app.get("/api/v1/stocks/{code}/daily")
def daily(code: str, start_date: str = Query(default=""), end_date: str = Query(default=""), adjust: str = Query(default=""), x_api_key: str = Header(default="")):
    authorize(x_api_key)
    validate_code(code)
    today=datetime.now().strftime("%Y%m%d")
    end=end_date or today
    start=start_date or (datetime.now()-timedelta(days=180)).strftime("%Y%m%d")
    if not re.fullmatch(r"\d{8}",start) or not re.fullmatch(r"\d{8}",end):
        raise HTTPException(status_code=400,detail="日期格式必须为YYYYMMDD")
    if start>end:
        raise HTTPException(status_code=400,detail="开始日期不能晚于结束日期")
    try:
        items=get_daily_bars(code,start,end,adjust)
        return {"code":code,"period":"daily","start_date":start,"end_date":end,"adjust":adjust,"count":len(items),"items":items,"source":"Eastmoney via AKShare","warning":"日K数据可能延迟；复权参数需保持一致后再比较历史价格。"}
    except ValueError as exc:
        raise HTTPException(status_code=400,detail=str(exc)) from exc
    except Exception as exc:
        raise HTTPException(status_code=502,detail=f"日K数据获取失败：{type(exc).__name__}: {exc}") from exc

@app.get("/api/v1/boards/{kind}/{name}/constituents")
def constituents(kind: str, name: str, x_api_key: str = Header(default="")):
    authorize(x_api_key)
    try:
        if settings.market_data_mode == "multi":
            from .multi_market import get_constituents
            items = get_constituents(kind, name)
        else:
            items = get_board_constituents(kind,name)
        return {"kind":kind,"name":name,"count":len(items),"items":items}
    except Exception as exc:
        raise HTTPException(status_code=502, detail=f"成分股获取失败，未返回虚假数据：{exc}") from exc

@app.get("/api/v1/ladder")
def ladder(x_api_key: str = Header(default="")):
    authorize(x_api_key)
    history = list_scans(1)
    if not history:
        return {"counts":{},"warning":"尚无扫描记录"}
    return history[0]["payload"].get("limit_up_ladder",{"counts":{},"warning":"当前扫描未包含梯队数据"})

@app.get("/api/v1/scans")
def scans(limit: int = Query(default=20, ge=1, le=100), x_api_key: str = Header(default="")):
    authorize(x_api_key)
    return {"items":list_scans(limit)}
