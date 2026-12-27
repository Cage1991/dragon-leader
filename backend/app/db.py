import sqlite3
from pathlib import Path
from .config import settings

def connect():
    Path(settings.db_path).parent.mkdir(parents=True, exist_ok=True)
    conn = sqlite3.connect(settings.db_path, check_same_thread=False)
    conn.row_factory = sqlite3.Row
    return conn

def init_db():
    with connect() as c:
        c.execute("""CREATE TABLE IF NOT EXISTS scans (
            id INTEGER PRIMARY KEY AUTOINCREMENT, scanned_at TEXT NOT NULL,
            mode TEXT NOT NULL, status TEXT NOT NULL, message TEXT NOT NULL,
            sector_count INTEGER NOT NULL DEFAULT 0, payload TEXT NOT NULL)""")
        c.commit()

def save_scan(scanned_at, mode, status, message, sector_count, payload):
    import json
    with connect() as c:
        c.execute("INSERT INTO scans(scanned_at,mode,status,message,sector_count,payload) VALUES(?,?,?,?,?,?)",
                  (scanned_at,mode,status,message,sector_count,json.dumps(payload,ensure_ascii=False)))
        c.commit()

def list_scans(limit=30):
    import json
    with connect() as c:
        rows = c.execute("SELECT * FROM scans ORDER BY id DESC LIMIT ?",(limit,)).fetchall()
    out=[]
    for r in rows:
        item=dict(r); item["payload"]=json.loads(item["payload"]); out.append(item)
    return out
