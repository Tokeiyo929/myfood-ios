# Worker 历史审查与清理

日期：2026-11-09。基线：`dbdcab7`。完整非 shallow 历史共 72 次提交；核对提交范围、业务演进与逻辑 diff，并逐段审查当前 Worker、种子脚本和 iOS API 调用/数据解析。未恢复已删除的临时调试脚本。

## 为什么会长成这样

1. **独立后端与图片可用性**（4ecaac0、c2a97ee、2438ae1）：将 Neon/COS 封装到 Cloudflare，修复签名 403、上传签名及跨域。67fcc63 把图片签名从 15 分钟改为 7 天，解决历史缓存图片变白。签名规范、时钟偏移、超时与失败检查必须保留。
2. **详情完整编辑**（a19de9e 至 f8f05e2）：从偏好/理由发展到品牌、原料、味道、评论；reason 被 comment 替代。换图曾因缺 preference/列表/价格而失败，或覆盖未提交字段。最终的白名单动态 PATCH 是有效业务语义，不能退回整行默认值覆盖。
3. **记录日期与复购**（577037e 至 6ca9046）：created_at/repurchase_count 改为 modify_at 日期列表，每天保存只记一次，复购扣掉首次记录。重复“删除 created_at”提交中，349080d 实际修的是源码里的字面量换行，b5d0d14 修已删列后重复启动失败。不能照提交标题把这些当成功能重复。
4. **图片元数据**（87aac3a 至 e35813c）：迁移后丢失 PIL 解析，补 JPEG 日期、GPS 和 iPhone HEIC。早期存在 GPS tag 反写、inline ASCII 误当指针、未声明变量及异常循环。最终 TIFF 边界、循环上限、零分母处理有真实故障依据；无元数据允许上传也有产品意义。
5. **价格与值不值**（f47190b 至 bad44ea）：worth_it 写 Bool/null、读字符串；单价格发展为原价/折扣价，支持仅折扣。价格在 API 边界校验后存 JSONB；旧 NUMERIC 升级不应永远留在读路径里。
6. **统计与维护**（9993afb 至 76ee6bf）：数据库照片引用数不能代表 COS 对象数，孤儿也不能仅凭两者数量差判断；改为集合对比、分页列桶和逐对象删除。腾讯 TC3 监控替代旧接口；GitHub issue 报告在 5189b82 已被数据库 cleanup_log 替代。保留授权、目录限制、分页停滞检测及失败 key，不恢复旧报告机制。
7. **轨迹、欧洲地图和排名**（171b148 至 545c80b）：增加轨迹批次/日期查询；类别按省或国家分组，欧洲甜品扩充至 129 道、37 国并修订归属。直连 Neon 脚本针对本地 API 链路不稳，并非无效重复。category_rank 单独保存不能被算作复购。
8. **国内访问和图片清晰度**（d2752ce、a8a1e21、266759f）：自定义域名解决访问链路；客户端压缩提高到 1600/0.8，列表按最后修改日排序。配置仍有客户端用途，本次保留公开配置结构。
9. **摘抄、冷启动和更新检查**（c9c4309 至 dbdcab7）：摘抄沿用 client_key；17 次 DDL 往返合成一次 DO，窗口 COUNT 减少列表查询；版本缓存/鉴权应对 GitHub 共享出口限流。保留减少往返的目的，修复窗口 COUNT 在越界分页丢 total 的边界。

多次名为“去除防御性编程和硬编码”的提交实际增加了校验、并发合并和错误保留。判断依据应是现存调用和失败语义，不能机械删除 guard/catch。

## 本次取舍

- 删除当前 iOS 无调用的微信选图桥 `/h5pick`、公开省份迁移 `/api/migrate-regions`；保留现有美食/原料/类别/排名/图片/轨迹/摘抄/统计/版本接口。
- 将旧列转换、删除及 client_key 去重更新移入显式迁移文件；新库直接创建完整当前结构。轨迹和业务表共用一个初始化任务，保留失败重试。
- COS GET/PUT/DELETE/列表共用签名实现，保持算法、权限范围、有效期与上传超时；去掉只剩单一调用方式的 useCache 开关。
- 评论旧请求归并到 fields 更新；删除重复 SQL。读取当前数据库价格直接解构数组，同时保留旧空数组/null-null 的 null 返回语义。
- 去掉 HEIC 扫描和图片类型分派的重复 catch，保留 JPEG/TIFF/GPS 的二进制解析边界。删去从未使用的 parseTiff 实参。
- 修复实际回归：越界页 total、DELETE/清理预检、缺省价格、布尔价格误转数字、超长价格数组静默截断、null 类别/轨迹请求和 null 点导致的 500。类别先校验整批，避免类型错误前已经写入部分条目。
- 修复种子 dry-run 全量国家数错误，更新已经失效的小程序地图文件注释。保留真实种子数据与两种维护链路。
- 增加开发测试依赖 PGlite，业务依赖不变；Wrangler 4.144.0 升至兼容范围内的 4.158.0，修复现有依赖审计告警。

## 验证证据与边界

旧代码先跑新回归：30 项中 21 通过、9 失败，其中包括预期删除的旧入口。修改后最终 39 项全部通过：

- 真实 PostgreSQL SQL：建档/读取/删除、重复 client_key、部分更新、旧评论接口、worth_it 三态、同日去重/复购、仅排名保存、搜索原料两种格式、类别筛选、今日筛选、排序、空页 total、类别/原料 upsert、轨迹批量与日查询、摘抄增删查。
- 新库并发初始化只执行一次，初始化失败可以重试，新 isolate 可访问现有库；旧库升级及重复升级保留价格、日期、记录和摘抄，重复 key 保留最早映射；旧空价格数组返回 null。
- JPEG/HEIC、TIFF 两种字节序、非零 GPS/南西半球/零坐标、截断数据与零分母；COS 签名使用 Node 独立 HMAC 重算校验，覆盖 GET/PUT/DELETE/列表，含 7 天/1 小时有效期、上传拒绝和大小限制。
- 外部响应与缓存：GitHub 鉴权/缓存过期/刷新失败、监控失败不影响基础统计、COS 分页与计数缓存、清理授权/引用保留/逐项失败记录/分页停滞时不删除。
- 种子数据唯一性、129 道/37 国、全量及选国家 dry-run 不写入。工作区另核对 37 国均存在于 iOS europe.geojson.json。

本地 Node.js 24.18.0 / Windows：`npm test` 39/39；`npm audit` 0 告警；Wrangler 4.158.0 dry-run 打包通过。iOS 现有 Python 工具测试 3/3、Git Bash runner 测试 7/7、git diff --check 通过。

测试执行生产 handler 与真实 PostgreSQL 引擎；Neon HTTP 传输、COS、腾讯监控、GitHub 上游用受控响应。未对正式数据库/存储执行迁移、写入或清理，也未部署。新增 Actions 工作流尚未在 GitHub 执行。本次无 Swift/页面改动，未重新构建 iOS、运行模拟器截图或真机权限/相机/语音/后台定位测试；原有 SwiftUI 清理验证见 iOS 仓库的 docs/history-review.md。

ios-dev-testing 当前已明确工具链、真实导航、fixture 边界和权限验证，未发现本次必须修订的条款，因此未改 skill。

## 完整提交索引

- `4ecaac0` MyFood Cloudflare Worker API：完整后端(Neon+COS签名+upload)，作为独立仓库供Cloudflare连接部署
- `af3d4be` Update wrangler.jsonc
- `caa3b94` chore: 清理wrangler临时目录，加入.gitignore
- `c2a97ee` fix: 修正COS图片签名算法(S3 Auth)，修复图片403无法显示
- `749ce89` fix: 修复category过滤SQL参数占位符(->)，修复类别页面500错误
- `a19de9e` feat: PATCH支持更新完整字段(详情面板编辑保存)
- `f079448` 去除防御性编程和硬编码
- `2438ae1` 修复上传图片bug
- `70f81ae` feat: foods表加comment(数组)+created_at字段、支持today过滤、PATCH comment更新
- `326235a` feat: page_size改为10、created_at从taken_at迁移(217条)
- `774dbc7` feat: reason数据迁移到comment、POST/PATCH/SELECT去掉reason、comment为评价字段
- `c9bda17` feat: 彻底删除reason字段(数据库DROP COLUMN + 代码清理)
- `6607021` fix: PATCH支持手动设置repurchase_count
- `58fb412` feat: 新增GET /api/foods/:id单条查询
- `eff3456` 去除防御性编程和硬编
- `67fcc63` fix: 图片签名有效期900秒->7天(避免历史页缓存的图片URL过期变白)
- `774d717` feat: categories菜系->省名迁移(243条,含跨省拆分特例)
- `9993afb` feat: 新增/api/stats返回foods/photos数量
- `3e73ed0` feat: /api/stats加start_date(最早记录时间,用于服务天数)
- `e1b164c` feat: /api/stats尝试腾讯云监控查询存储/流量(需monitor权限密钥,失败返回monitor_error)
- `6a31448` feat: /api/stats用TC3查今日外网流量(InternetTraffic,主账号密钥)
- `f279c7d` 去除防御性编程和硬编码
- `14ccb78` feat: 新增DELETE /api/foods/:id端点(删除记录)
- `87aac3a` fix: upload解析JPEG EXIF生成image_metadata.taken_at(迁worker后丢失PIL解析)
- `f4d47f3` fix: upload限制调大(max_upload_bytes 20MB/upload_timeout 90s,原图上传防超时)
- `257c38d` feat: upload解析图片EXIF的taken_at+GPS经纬度(calcGps读GPSInfo)
- `510f0d4` fix: EXIF/GPS解析加循环上限+gpsPtr声明,修复大图解析死循环超时
- `6c9d14c` fix: calcGps修正EXIF GPS tag映射(1=latRef,2=lat,3=lngRef,4=lng)健壮读取
- `0b7e8b9` fix: calcGps修正EXIF GPS tag映射(1=latRef,2=lat,3=lngRef,4=lng),真实图验证taken_at+经纬度正确
- `ab84d91` feat: /api/upload解析EXIF taken_at+GPS经纬度(calcGps standard tag),config正常(修复1101)
- `c02ff5b` feat: /api/upload检测HEIC(mif1/heic/avif)解析EXIF taken_at+GPS,off=0修正
- `3b6c5a9` feat: HEIC解析改为搜索Exif+TIFF,d熟悉taken_at+GPS成功(验证iPhone HEIC: 2024:05:14 23:43:51 + 21.03/105.85)
- `e35813c` 去除防御性编程和硬编码
- `d7b1d8e` cos cleanup done, remove temp endpoint
- `577037e` replace created_at/repurchase_count with modify_at date list; repurchase = modify count
- `eabc7ac` drop created_at column entirely
- `349080d` drop created_at column entirely
- `b5d0d14` guard migration when created_at already dropped
- `234a466` 去除防御性编程和硬编码
- `6ca9046` repurchase equals modify_at length minus one
- `eb6dd27` allow PATCH without preference field for image replace
- `a8c516e` PATCH list fields optional when absent
- `7d0e6be` remove stray script
- `8b3c6fe` PATCH price optional when absent
- `410629a` remove stray scripts
- `e1b0f55` dynamic PATCH fields update via sql.query
- `f8f05e2` 去除防御性编程和硬编码
- `3567dae` stats: fix start_date to git epoch 2026-09-29
- `f47190b` worker: add worth_it column (empty/yes/no) with PATCH support
- `08198a8` worker: 500 detail field
- `7bd64b1` worker: include worth_it in list SELECT
- `e3112ab` price: JSONB array [orig, discount] with numeric migration
- `9717e1e` 去除防御性编程和硬编码
- `bad44ea` price: allow discount-only (null orig) in normalizePrice and readback
- `9c1b135` stats: photos from COS bucket count + orphan (invalid) count
- `11178b4` cron: daily COS orphan cleanup at 04:00 UTC + GitHub issue report
- `5189b82` cron cleanup: extract runCosCleanup, /api/cos-clean endpoint with CLEANUP_TOKEN, working COS delete signature, log to cleanup_log
- `825cc7e` remove temp script
- `171b148` add track_points API: batch insert + day query + days list
- `86d7d0a` Update worker.js
- `76ee6bf` 去除防御性编程和硬编码
- `591a241` feat(api): POST /api/categories batch upsert + europe desserts seed
- `44464cb` feat(seed): direct-neon seeding script for flaky networks
- `545c80b` feat(api): category_rank per-food ranking for map leaderboard
- `48b438c` chore(seed): align dessert attribution with Larousse Gastronomique
- `3eeec37` feat(seed): expand to 129 Larousse-referenced desserts across 37 countries
- `d2752ce` feat(config): bind custom domain myfood.tuqingyu.xyz
- `a8a1e21` chore(seed): switch API base to custom domain
- `266759f` feat(api): 列表按最后修改日期倒序；图片压缩参数提至1600/0.8
- `c9c4309` feat(api): 好词好句摘抄 /api/quotes 增删查（client_key 幂等）
- `df9c641` perf: initSchema 17 条 DDL 合并单 DO 块冷启动 1 次 RTT;foods COUNT 并入窗口函数——免费版 isolate 频繁回收导致单请求 5s+
- `dbdcab7` feat(api): /api/version 查询最新发版(转发 GitHub latest release,10min 缓存);匿名 GitHub API 限额按 IP 计在 CF 出口必 403,加 GITHUB_TOKEN secret + 失败回退旧缓存

