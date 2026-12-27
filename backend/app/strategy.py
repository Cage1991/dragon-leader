"""Transparent rule-based ranking; scores are not trade signals."""
from __future__ import annotations
from typing import Any
import math

def _num(value: Any, default: float=0.0) -> float:
    try:
        if value is None or value=="": return default
        number=float(value)
        return number if math.isfinite(number) else default
    except (TypeError,ValueError): return default

def _clamp(value,low,high): return max(low,min(high,value))

def score_stock(row: dict[str,Any]) -> dict[str,Any]:
    pct=_num(row.get("change_pct")); turnover=_num(row.get("turnover_pct"))
    amount=_num(row.get("turnover_yuan")); volume_ratio=_num(row.get("volume_ratio"))
    limit_count=int(_num(row.get("consecutive_limit_ups"))); blasts=int(_num(row.get("blast_count")))
    score=round(_clamp(_clamp(pct/10,0,1)*30+_clamp(turnover/15,0,1)*15+_clamp(amount/2_000_000_000,0,1)*15+_clamp(volume_ratio/3,0,1)*10+_clamp(limit_count/5,0,1)*25-_clamp(blasts/5,0,1)*15,0,100),2)
    stage="高连板观察" if limit_count>=3 else "二板观察" if limit_count==2 else "首板观察" if limit_count==1 else "强势异动观察" if pct>=5 else "普通观察"
    reasons=[]
    if pct>=5: reasons.append("日涨幅较强")
    if turnover>=5: reasons.append("换手活跃")
    if volume_ratio>=1.5: reasons.append("量比放大")
    if limit_count: reasons.append(f"连板数{limit_count}")
    if blasts: reasons.append(f"炸板{blasts}次")
    return {**row,"leader_score":score,"stage":stage,"score_reasons":reasons,"signal":"观察，不构成买卖点"}

def market_sentiment(limit_up_count:int,blast_count:int,stock_count:int):
    if stock_count<=0: return {"phase":"数据不足","description":"全市场股票快照为空，暂不判断情绪周期"}
    rate=blast_count/max(1,limit_up_count+blast_count)
    phase="高潮观察" if limit_up_count>=80 and rate<.2 else "修复/偏强观察" if limit_up_count>=40 and rate<.35 else "退潮/冰点观察" if limit_up_count<=20 or rate>=.5 else "分歧观察"
    return {"phase":phase,"description":"按涨停家数与炸板比例作粗略分类；需结合高度、跌停数及市场环境人工复核","limit_up_count":limit_up_count,"blast_count":blast_count,"blast_rate_pct":round(rate*100,2)}

def build_limit_ladder(limit_pool:list[dict[str,Any]]):
    groups={"first_board":[],"second_board":[],"third_board":[],"high_board":[]}
    for row in limit_pool:
        count=int(_num(row.get("consecutive_limit_ups")))
        if count>0:
            groups["first_board" if count==1 else "second_board" if count==2 else "third_board" if count==3 else "high_board"].append(row)
    for rows in groups.values(): rows.sort(key=lambda x:(_num(x.get("consecutive_limit_ups")),_num(x.get("turnover_yuan"))),reverse=True)
    return {**groups,"counts":{k:len(v) for k,v in groups.items()},"source":"当日涨停池接口；不包含未封板或盘中曾触板但最终未涨停的股票"}
