# MyFood Worker

Cloudflare Worker API，使用 Neon PostgreSQL 与腾讯 COS，为 MyFood iOS 提供美食记录、图片、类别与原料、排名、轨迹、摘抄、统计和版本查询。

## 本地验证

需要 Node.js 24：

```sh
npm ci
npm test
npx wrangler deploy --dry-run
```

`npm test` 用 Node 内置测试器执行真实 Worker handler。数据库查询交给 PGlite（PostgreSQL WASM），覆盖实际 SQL、JSONB、索引、事务性建表和旧库升级；COS、腾讯监控、GitHub 使用受控响应，未配置的外部请求直接失败。PGlite 仅用于开发测试，不打进 Worker。

GitHub Actions 执行相同回归与打包检查，不执行数据库迁移或部署。VM Modules 的 experimental warning 来自 Node 测试隔离接口。

## 运行配置

`wrangler.jsonc` 维护域名、COS 区域/桶与每日 04:00 UTC 清理任务。通过 Worker secrets 或本地 `.dev.vars` 提供：

- `DATABASE_URL`：Neon 连接。
- `COS_SECRET_ID` / `COS_SECRET_KEY`：图片签名、上传、列表与删除。
- `GITHUB_TOKEN`：查询 iOS 最新 release，避免共享出口的匿名 API 限额。
- `CLEANUP_TOKEN`：手动清理需匹配 `X-Cleanup-Token`；未配置时拒绝调用。
- `PLAYLIST_BACKUP_TOKEN`：歌单云备份口令（iOS 离线缓存页"云端备份"填同一个），随 `x-backup-token` 头对比；未配置时全部 401。当前线上值为 `ytmbk-414e20d2f1d4`。

凭证不写入仓库。开发使用 `npm run dev`；正式发布使用现有 Cloudflare 部署流程或 `npm run deploy`。

## 数据库升级

新数据库首次业务请求用一个 DO 块创建当前结构；同一 isolate 共用初始化任务，失败后可重试。`freshness` 是后加列，初始化时的幂等 `ALTER TABLE ... ADD COLUMN IF NOT EXISTS` 会为已有库补齐（默认空串），无需单独迁移。

旧库原来在请求中执行的升级已移到 `migrations/legacy.sql`。旧环境部署新版前，确认目标、备份，然后在维护环境通过 `DATABASE_URL` 执行：

```sh
npm run db:migrate
```

该脚本沿用旧初始化器的迁移：补列、NUMERIC 价格转 JSONB 数组、created_at 转 modify_at、移除旧 created_at/repurchase_count、清理重复 client_key 后建唯一索引。可重复执行；不是通用历史数据恢复器。省份迁移已完成并删除公开入口；特殊归属规则仍可在 `774d717` 历史中查阅。

## 保留的协议

- `POST /api/foods` 与 `POST /api/quotes` 用稳定 `client_key` 幂等创建；空 key 允许独立记录。
- `GET /api/quotes` 的 `day` 精确到分钟（`YYYY-MM-DD HH:MM`），`tz` 为本地相对 UTC 的分钟偏移（东八区 480，缺省 0）；created_at 始终存 UTC 全精度。
- `POST/PATCH /api/foods` 的 `freshness` 只接受 `日清/短保/冻转鲜/长保` 或空串（未选择），省略时 POST 默认空、PATCH 保留原值；读接口始终返回该字段。
- `PATCH /api/foods/:id` 的 `fields` 只更新提交字段；旧 `{comment: [...]}` 请求走同一实现。
- 价格返回 `null` 或 `[原价, 折扣价]`，支持仅折扣价；worth_it 写 Bool/null、读 yes/no/空字符串。
- modify_at 每天最多追加一次；复购为日期数减一；仅修改 category_rank 不追加日期。
- 图片 GET 签名 7 天；上传保留 20 MiB 上限、90 秒超时、JPEG/HEIC 日期和 GPS 解析。无 EXIF 不影响上传。
- 轨迹保存 WGS-84；国内 GCJ-02 显示纠偏在客户端处理。
- `/api/stats` 分别报告监控和 COS 错误；COS 列表缓存 10 分钟。清理重新列桶，记录成功和失败 key。
- `/api/version` 缓存 10 分钟；刷新失败可返回已有缓存，没有旧缓存则报错。

## YouTube Music remote catalog

The music schema is defined in `migrations/music_tracks.sql`. It stores catalog metadata and remote media URLs only. The seed record uses Bilibili video `BV1d6Et6WE8E`. `GET /api/music/tracks` returns the catalog, and `GET /api/music/tracks/:bvid/stream` proxies a short-lived Bilibili DASH URL response. The iOS app uses the returned URLs and never packages the audio or video files.

Run `npm run db:migrate` with the Neon `DATABASE_URL` before the first production request, then deploy the Worker with `npm run deploy`. The existing workflow only runs regression tests and Wrangler dry-run, so production deployment remains an explicit operation.

已删除旧微信桥接页 `/h5pick` 和一次性写库入口 `/api/migrate-regions`，两者现在返回 404。

种子数据维护：`node scripts/seed-categories.js --dry` 先查看计划；`--countries 法国,意大利` 选择国家。API 脚本按名称 upsert；直连 Neon 的 `seed-categories-db.js` 保留作网络受阻时的维护入口，连接从 `NEON_URL` 读取。

提交动机、清理取舍与验证证据见 [历史审查](docs/history-review.md)。
