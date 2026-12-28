# 龙头战法（Dragon Leader）

面向 A 股短线研究的 Android 客户端 + FastAPI 后端。当前后端版本：**1.7.0**（兼容 Android 1.6.0）。

## 已纳入仓库的源码

- `backend/app/`：FastAPI 服务、AKShare/东方财富行情适配、行业/概念板块快照、成分股查询、全市场股票快照、涨停池、连板梯队、规则评分、情绪观察、SQLite 扫描记录；1.6.0 增加分钟线与日K历史数据 API。
- `backend/Dockerfile`、`backend/docker-compose.yml`：后端容器化部署。
- `mobile/`：Flutter Android 客户端，支持配置后台地址/API Key、刷新看板和手动触发扫描；点击候选股可进入分时与日K图表页。
- `backend/requirements.txt`：后端依赖。

## Android APK

GitHub Actions 已完成一次 Android release 构建：

- Workflow run：`52184579663`
- Artifact：`dragon-leader-android-apk`
- 构建产物：`app-release.apk`（约 49.5 MB）
- 构建结果：成功；APK 尚未完成真实设备安装与运行验收。

请从 GitHub 仓库 Actions 页面打开对应 run，在 Artifacts 区下载 APK。Artifact 有效期有限；正式长期分发应创建 GitHub Release 并附加 APK。

## 后端本地启动

在 `backend/` 目录：

```bash
python -m venv .venv
# Windows: .venv\\Scripts\\activate
# macOS/Linux: source .venv/bin/activate
pip install -r requirements.txt
cp .env.example .env
```

编辑 `.env`，设置至少 24 位随机 `DRAGON_API_KEY`，然后运行：

```uvicorn app.main:app --host 0.0.0.0 --port 8000
```

健康检查：`GET /health`。API 使用 `X-API-Key` 请求头鉴权。交互式接口文档：`/docs`。

Docker 部署：

```bash
docker compose up -d --build
```

## 行情 API（1.6.0）\n\n以下接口均要求请求头 `X-API-Key`：\n\n- `GET /api/v1/stocks/{code}/intraday?period=1`：分钟线，支持 `1`、`5`、`15`、`30`、`60` 分钟。\n- `GET /api/v1/stocks/{code}/daily?start_date=YYYYMMDD&end_date=YYYYMMDD&adjust=`：日K，默认最近约 180 天；`adjust` 支持空字符串、`qfq`、`hfq`。\n\n返回统一 OHLCV 字段：`time/open/close/high/low/volume/amount`，并附数据源和延迟风险提示。Android 端已增加候选股详情页，可切换分时/日K并查看最近数据；图表需连接已部署且可访问的后端才能显示真实数据。数据源接口可用性需在实际部署网络中验收。\n\n## 重要配置

| 环境变量 | 默认值 | 说明 |
|---|---|---|
| `DRAGON_API_KEY` | 弱默认值（启动时拒绝） | 必须替换为至少 24 位随机密钥 |
| `DRAGON_DB_PATH` | `/data/dragon.db` | SQLite 数据库位置 |
| `SCAN_INTERVAL_SECONDS` | `60` | 自动扫描间隔，最小 60 秒 |
| `ENABLE_SCHEDULER` | `true` | 是否启用后台定时扫描 |
| `MARKET_DATA_MODE` | `multi` | 腾讯/新浪多源模式；旧东方财富模式为 `akshare`，不提供模拟行情兜底 |

## 多源模式（后端 1.7.0）

- 先从新浪股票列表初始化主板股票池并缓存一天，随后优先使用腾讯批量报价；腾讯失败会尝试新浪。每个提供者独立限速、冷却，HTTP 403/429 停止请求 45 分钟。已有缓存只用于带显式延迟说明的观察。
- 新浪行业、概念目录和成分通过公开列表获取；成分缓存保存至原 SQLite 数据库独立表，逐批初始化，每次扫描最多尝试 3 个行业和 3 个概念。已有缓存则从真实主板报价计算等权涨跌幅、上涨宽度、领涨股。未达到覆盖阈值的板块不进入热度排行。不同提供者板块分类有差异。
- 排名范围：沪深主板、非 ST，排除创业板、科创板、北交所等。额外字段缺失不伪造。新浪列表仅提供交易时刻而非日期；腾讯报价包含日期时间。收盘后默认降低请求频率；盘中目标 60 秒，实际受网络、分页和限流影响。首次全市场初始化可能超过一分钟。
- 仅腾讯实际报价含有效涨停价并且日期可验证时统计触及涨停价的股票；不把单一快照推断成连板或炸板数据。连板梯队和情绪周期暂不判定，分时/日K仍未迁移，旧东方财富模式保留作显式回退。
- 已有服务器只需设置 `MARKET_DATA_MODE=multi` 并重建后端容器。原 API 地址、Key 和数据库不变；Android 1.6.0 无需重新安装。手动扫描改为后台执行，稍后刷新看板可看到结果。

## 当前验收边界与已知限制

1. GitHub Actions 构建成功只证明 APK 编译产物已生成，不代表已在用户手机上安装、联网或完成端到端验收。
2. 多源行情使用腾讯与新浪公开接口；分时/日K仍使用 AKShare 东方财富接口。接口可用性、字段变化、限流和网络可达性会影响数据完整度。免费接口无 SLA，不能承诺严格 1 分钟实时性。
3. 规则评分是透明的观察排序，不是预测模型，也不产生自动买卖指令。
4. 后端可通过 Docker 部署至服务器。公网部署需配置 HTTPS 和安全访问策略；实际服务状态以健康检查与鉴权验收为准。
5. 分时图、日 K 图、历史回测及实盘级交易能力不应视为已完成，须以实际代码与验收为准。

## 安全提示

不要把真实 API Key 提交到 Git 仓库。生产环境应启用 HTTPS、限制访问来源、定期轮换密钥并备份 SQLite 数据。项目仅用于行情研究，不构成投资建议。
