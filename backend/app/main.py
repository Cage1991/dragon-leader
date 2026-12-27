from contextlib import asynccontextmanager
from fastapi import FastAPI, Header, HTTPException, Query
import secrets
from apscheduler.schedulers.background import BackgroundScheduler
from .config import settings
from .db import init_db, list_scans
from .scanner import run_scan
from .market import get_board_constituents

scheduler = BackgroundScheduler(timezone="Asia/Shanghai")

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

app = FastAPI(title="Dragon Leader API", version="1.5.3", lifespan=lifespan)

@app.get("/health")
def health():
    return {"status":"ok","version":"1.5.3","scan_interval_seconds":settings.scan_interval_seconds,"market_data_mode":settings.market_data_mode}

@app.get("/api/v1/dashboard")
def dashboard(x_api_key: str = Header(default="")):
    authorize(x_api_key)
    history = list_scans(1)
    if history:
        return history[0]["payload"] | {"scanned_at":history[0]["scanned_at"],"scan_status":history[0]["status"],"scan_message":history[0]["message"],"mode":history[0]["mode"]}
    return {"sectors":[],"warning":"尚无扫描记录，请先手动扫描"}

@app.post("/api/v1/scan")
def scan(x_api_key: str = Header(default="")):
    authorize(x_api_key)
    return run_scan()

@app.get("/api/v1/stocks")
def stocks(limit: int = Query(default=50, ge=1, le=100), x_api_key: str = Header(default="")):
    authorize(x_api_key)
    history = list_scans(1)
    if not history:
        return {"items":[],"warning":"尚无扫描记录"}
    payload = history[0]["payload"]
    return {"items":payload.get("stocks",[])[:limit],"stock_count":payload.get("stock_count",0),"limit_up_pool":payload.get("limit_up_pool",[]),"market_sentiment":payload.get("market_sentiment",{})}

@app.get("/api/v1/boards/{kind}/{name}/constituents")
def constituents(kind: str, name: str, x_api_key: str = Header(default="")):
    authorize(x_api_key)
    try:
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
