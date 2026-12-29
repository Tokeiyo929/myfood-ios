# MyFood Worker

Cloudflare Worker API，使用 Neon PostgreSQL 与腾讯 COS，为 MyFood iOS 提供美食记录、图片、原产地与原料、摘抄、统计和版本查询。山河手帖复用原有轨迹读写接口和数据表。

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

Cloudflare Workers Builds 关联仓库 `Tokeiyo929/myfood-ios`。生产分支为 `master`，构建目录为 `worker`，监听仓库根目录下的 `worker/**`。构建环境使用 `NODE_VERSION=24`，安装依赖后运行 `npm test`，通过后执行 `npx wrangler deploy`。其他分支使用 `npx wrangler preview`。仅改 iOS 时不会重新部署后端。

排查发布问题时，在 Cloudflare 的 `myfood-worker` 部署记录中核对提交 SHA，再检查 `/api/config` 和 `/api/version`。生产凭据保留在 Worker 运行时，构建测试无需数据库或 COS 凭据。

## 机主访问控制

在同一 Cloudflare 账号下，将 OWNER_LOGIN 绑定到已有短信服务导出的 OwnerLogin Durable Object。手机号、短信签名、云密钥均留在身份服务，由它限制发送次数、验证一次性验证码和管理会话。两个应用使用不同实例，互不挤掉登录状态。绑定缺失或校验服务故障时拒绝访问个人数据。

客户端向 /auth/send 和 /auth/verify 发送 JSON，字段为 phone（+86 前缀）和验证时的 code。成功后将 token 保存到钥匙串，访问时使用 Bearer 认证。退出时调用 /auth/logout。山河手帖使用 X-Owner-App 请求头指定 journal，仅能处理轨迹和手帖媒体。配置和版本号保持公开，曲库和维护操作沿用各自凭证。

山河手帖的足迹图通过 `GET /api/tracks/atlas?after=0` 按入库 ID 升序读取全部定位点。每页最多 10000 行，`points` 中的每行依次为 ID、UTC 毫秒时间戳、纬度、经度。`hasMore` 为真时，用末行 ID 继续拉取。补传按新增 ID 入库，客户端按时间重排。

## 美食增量同步

登录后请求 `GET /api/food-sync` 建立基线。保存返回的 `epoch` 和 `cursor`，下一页或下次同步请求 `GET /api/food-sync?epoch=...&after=...`。每页最多 50 项，`more` 为真时继续。仅在完整应用后持久化游标。409 表示版本世代失效，应从头重新获取。旧版分页接口继续可用。

`items` 为新增或修改后的记录，`deleted` 为已删除的 ID。首次同步仍保留 food_id 为 0 的空标记，原产地客户端收到 skippedDirectory，旧客户端收到空数组。此标记用于校验基线完整性，不读取类别表。同一条记录在变更索引中只占一行，翻页时再次修改的记录按后到版本覆盖。首次建索引只读现有业务表。触发器和写入处于同一事务，单行版本计数器按提交先后分配序号，涵盖同日编辑、调排名和删除。数据库维护应使用逐行写入或删除，直接 TRUNCATE 不会触发行级变更记录。

## 运行配置

`wrangler.jsonc` 维护域名、COS 区域/桶与每日 04:00 UTC 清理任务。通过 Worker secrets 或本地 `.dev.vars` 提供：

- `DATABASE_URL`：Neon 连接。
- `COS_SECRET_ID` / `COS_SECRET_KEY`：图片签名、上传、列表与删除。
- `JOURNAL_PUBLISH_TOKEN` 仅供手帖发布工具以 Bearer 请求 `POST /api/journal/media/<sha256>.<扩展名>`，获得短期 COS 上传和校验地址。手帖应用使用 journal 会话请求同一路径的 GET 获取下载地址。文件保存在独立的 `journal/` 前缀，美食照片清理不处理该目录。
- `GITHUB_TOKEN`：公开仓库可匿名读取最新 Release。细粒度令牌只需授予 `Tokeiyo929/myfood-ios` 的 Contents 读取权限。该令牌仅供后端检查版本。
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

### 下线旧类别目录

新库和旧库初始化均不创建 categories 表。部署新版 Worker 并验证独立备份后，使用 psql 在目标库显式执行 migrations/drop-categories.sql。该脚本按 RESTRICT 规则移除目录及其所属触发器和序列，不调整食物记录、历史字段或增量游标。旧目录接口返回 404，带非空 category 参数的筛选返回 410。地图按 origin_country 分组。

## 查询与校验

- 食物和原料按字面量搜索，处理方式参考 [Django prep_for_like_query](https://github.com/django/django/blob/75c356457b9c742933124e6dc2eb7422135c5c30/django/db/backends/base/operations.py)。两者共用分页查询，正常页面一次取列表和总数，越界空页才补查总数。
- 克重允许空串或非负有限十进制数文本。轨迹按天查询会校验日历日期。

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

## 音乐曲库与 Neon

客户端在系统钥匙串创建随机的 256 位曲库密钥。B 站登录只在客户端使用。服务端不接收登录会话，数据库仅保存曲库密钥摘要。
`GET /api/music/state` 和 `PUT /api/music/state` 使用 Bearer 密钥，读写相同密钥下的完整快照。首次写入使用版本 0，按 IP 限速。请求上限为 8 MiB。收到 409 时重新读取并合并。

在 pgAdmin 中按 `music_libraries.id` 查询。修改 state 会递增版本并更新修改时间。

```sql
SELECT id, revision, updated_at, state FROM music_libraries;
SELECT * FROM music_library_songs;
SELECT * FROM music_library_playlists;
```

旧设备仍可通过 `/api/music/device-plays` 读写全局计数。该表缺少 UID，不自动并入个人账号。
