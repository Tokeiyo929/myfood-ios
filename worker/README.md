# MyFood Worker

Cloudflare Worker API，使用 Neon PostgreSQL 与腾讯 COS，为 MyFood iOS 提供美食记录、图片、类别与原料、排名、摘抄、统计和版本查询。山河手帖复用原有轨迹读写接口和数据表。

## 本地验证

使用 Node.js 24，从仓库根目录运行：

```sh
cd worker
npm ci
npm test
npx wrangler deploy --dry-run
```

`npm test` 用 Node 内置测试器执行真实 Worker handler。数据库查询交给 PGlite（PostgreSQL WASM），覆盖实际 SQL、JSONB、索引、事务性建表和旧库升级；COS、腾讯监控、GitHub 使用受控响应，未配置的外部请求直接失败。PGlite 仅用于开发测试，不打进 Worker。

GitHub Actions 的 [Worker regression](../.github/workflows/check-worker.yml) 执行相同回归与打包检查，不执行数据库迁移或部署。VM Modules 的 experimental warning 来自 Node 测试隔离接口。

## 自动部署

Cloudflare Workers Builds 关联私有仓库 `Tokeiyo929/myfood-ios`。生产分支为 `master`，构建目录为 `worker`，监听仓库根目录下的 `worker/**`。构建环境使用 `NODE_VERSION=24`，安装依赖后运行 `npm test`，通过后执行 `npx wrangler deploy`。其他分支使用 `npx wrangler preview`。仅改 iOS 时不会重新部署后端。

排查发布问题时，在 Cloudflare 的 `myfood-worker` 部署记录中核对提交 SHA，再检查 `/api/config` 和 `/api/version`。生产凭据保留在 Worker 运行时，构建测试无需数据库或 COS 凭据。

## 运行配置

`wrangler.jsonc` 维护域名、COS 区域/桶与每日 04:00 UTC 清理任务。通过 Worker secrets 或本地 `.dev.vars` 提供：

- `DATABASE_URL`：Neon 连接。
- `COS_SECRET_ID` / `COS_SECRET_KEY`：图片签名、上传、列表与删除。
- `GITHUB_TOKEN`：读取私有仓库的最新 Release。细粒度令牌只需授予 `Tokeiyo929/myfood-ios` 的 Contents 读取权限。该令牌仅供后端检查版本，下载 IPA 需登录有仓库权限的账号。
- `CLEANUP_TOKEN`：手动清理需匹配 `X-Cleanup-Token`；未配置时拒绝调用。
- `PLAYLIST_BACKUP_TOKEN` 仅用于旧版设备播放次数同步，客户端通过 `X-Backup-Token` 提交。未配置时返回 401。

凭证不写入仓库。在 `worker/` 中使用 `npm run dev` 开发，生产发布由 Cloudflare 自动执行。

## 数据库升级

新数据库首次业务请求用一个 DO 块创建当前结构；同一 isolate 共用初始化任务，失败后可重试。`freshness` 是后加列，初始化时的幂等 `ALTER TABLE ... ADD COLUMN IF NOT EXISTS` 会为已有库补齐（默认空串），无需单独迁移。

旧库原来在请求中执行的升级已移到 `migrations/legacy.sql`。旧环境部署新版前，确认目标、备份，然后在维护环境通过 `DATABASE_URL` 执行：

```sh
npm run db:migrate
```

该脚本沿用旧初始化器的迁移：补列、NUMERIC 价格转 JSONB 数组、created_at 转 modify_at、移除旧 created_at/repurchase_count、清理重复 client_key 后建唯一索引。可重复执行；不是通用历史数据恢复器。省份迁移已完成并删除公开入口；特殊归属规则仍可在 `774d717` 历史中查阅。

## 查询与校验

- 食物和原料按字面量搜索，处理方式参考 [Django prep_for_like_query](https://github.com/django/django/blob/75c356457b9c742933124e6dc2eb7422135c5c30/django/db/backends/base/operations.py)。两者共用分页查询，正常页面一次取列表和总数，越界空页才补查总数。
- 批量类别写入合并同名项，最后一个归属生效。克重允许空串或非负有限十进制数文本。轨迹按天查询会校验日历日期。

## 保留的协议

- `POST /api/foods` 与 `POST /api/quotes` 用稳定 `client_key` 幂等创建；空 key 允许独立记录。
- `GET /api/quotes` 的 `day` 精确到分钟（`YYYY-MM-DD HH:MM`），`tz` 为本地相对 UTC 的分钟偏移（东八区 480，缺省 0）；created_at 始终存 UTC 全精度。
- `POST/PATCH /api/foods` 的 `freshness` 只接受 `日清/短保/冻转鲜/长保` 或空串（未选择），省略时 POST 默认空、PATCH 保留原值；读接口始终返回该字段。
- `PATCH /api/foods/:id` 的 `fields` 只更新提交字段；旧 `{comment: [...]}` 请求走同一实现。
- 价格返回 `null` 或 `[原价, 折扣价]`，支持仅折扣价；worth_it 写 Bool/null、读 yes/no/空字符串。
- modify_at 每天最多追加一次；复购为日期数减一；仅修改 category_rank 不追加日期。
- 图片 GET 签名 7 天；上传保留 20 MiB 上限、90 秒超时、JPEG/HEIC 日期和 GPS 解析。无 EXIF 不影响上传。
- 轨迹由山河手帖记录，保存 WGS-84，国内 GCJ-02 显示纠偏在客户端处理。`/api/tracks` 和 `/api/tracks/days` 沿用共享数据，没有账号隔离。
- `/api/stats` 分别报告监控和 COS 错误；COS 列表缓存 10 分钟。清理重新列桶，记录成功和失败 key。
- `/api/version` 缓存 10 分钟；刷新失败可返回已有缓存，没有旧缓存则报错。

## 音乐账号与 Neon

先部署 Worker，再发布音乐客户端。沿用已有的 `DATABASE_URL`，首次初始化会自动建表、视图和版本触发器。此次升级无需执行旧的删表迁移。

- `POST /api/music/session` 临时接收扫码后的 SESSDATA，向 B 站 nav 接口核实登录状态和 UID。凭据不入库，禁止记录请求体。返回的 Bearer 会话有效期为 12 小时，`music_sessions` 只保存令牌摘要、UID 和过期时间。`DELETE /api/music/session` 撤销当前会话。
- `GET /api/music/state` 读取会话账号的 revision 和 state。没有数据时 revision 为 0。`PUT /api/music/state` 提交同一版本和合并后的完整快照，请求体上限 8 MiB。版本不一致返回 409，客户端需重读。UID 只由会话决定。
- 首次验证会合并设备原有数据。歌曲按 BVID 展示，原始曲库保留分 P。歌单、喜欢、收藏夹订阅、历史、队列、封面、歌词、分析数据和偏好保存在 JSONB 中。下载的音视频、登录凭据和设备标识不入快照。

在 Neon SQL Editor 将示例 UID 换成账号页显示的数字即可查询。直接更新 `music_accounts.state` 时，触发器自动递增版本并更新时间。请保持字段名和类型不变。

```sql
SELECT bili_mid, revision, updated_at, state FROM music_accounts WHERE bili_mid = '123456';
SELECT * FROM music_account_songs WHERE bili_mid = '123456';
SELECT * FROM music_account_playlists WHERE bili_mid = '123456';
```

旧设备仍可通过 `/api/music/device-plays` 读写全局计数。该表缺少 UID，不自动并入个人账号。
