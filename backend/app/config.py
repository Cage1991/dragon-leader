import os
from dataclasses import dataclass

@dataclass(frozen=True)
class Settings:
    api_key: str = os.getenv("DRAGON_API_KEY", "change-this-before-deploy")
    db_path: str = os.getenv("DRAGON_DB_PATH", "/data/dragon.db")
    scan_interval_seconds: int = max(60, int(os.getenv("SCAN_INTERVAL_SECONDS", "60")))
    enable_scheduler: bool = os.getenv("ENABLE_SCHEDULER", "true").lower() == "true"
    market_data_mode: str = os.getenv("MARKET_DATA_MODE", "akshare").lower()

settings = Settings()
