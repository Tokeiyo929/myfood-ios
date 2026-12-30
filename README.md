# 觅食记 · MyFood

这个私有仓库同时维护 iOS 客户端和 Cloudflare Worker。两端共享提交历史，各自构建和发布。

- [ios/](ios/) 存放客户端和 Xcode 工程。[tests/](tests/) 包含客户端回归、模拟器巡访和跨端接口测试。
- [worker/](worker/README.md) 存放后端、数据库迁移及独立测试。请在该目录运行 npm 和 Wrangler。
- [docs/](docs/) 和 [worker/docs/](worker/docs/) 分别记录两端的历史设计决策。
- [.github/workflows/](.github/workflows/) 按路径分别执行 iOS 构建和 Worker 检查。仅修改后端不会发布新 IPA。

## iOS 客户端

原生 SwiftUI 应用，最低 iOS 17。支持美食记录、拍照/相册建档、详情编辑（含选填的新鲜度：日清/短保/冻转鲜/长保，四选一）、评论和语音输入、Vision OCR 划选、按原产地汇总的世界美食地图、时令水果。API 地址统一在 `ios/App/App/API.swift`。

## 开发与构建

用 Xcode 打开 `ios/App/App.xcodeproj`，选择 App scheme。真机运行需配置开发签名；现有工程使用 Swift 5 语言模式，保持与 CI 工具链一致。

```sh
cd ios/App
xcodebuild -project App.xcodeproj -scheme App -configuration Release -sdk iphoneos CODE_SIGNING_ALLOWED=NO
```

推送到 `master` 的改动涉及 `ios/`、`tests/` 或 `build-ios.yml` 时，Actions 构建设备版和模拟器版，运行隔离回归与进程内自测，巡访并上传 16 张模拟器截图。全部通过才发布未签名 IPA 并清理旧版。从 [Releases](https://github.com/Tokeiyo929/myfood-ios/releases/latest) 下载，再用 Sideloadly 重签安装。其他分支可通过 `workflow_dispatch` 验证，产物仅上传 artifact。

## 测试

核心回归需 macOS Swift 工具链，当前使用 CryptoKit、Network 和 Observation，不能直接照搬到 Linux：

```sh
swiftc -DDEBUG ios/App/App/API.swift ios/App/App/AppState.swift ios/App/App/OfflineStore.swift ios/App/App/SyncLog.swift ios/App/App/SyncDiff.swift ios/App/App/TestSupport.swift tests/CoreTests.swift -o /tmp/myfood-core-tests
/tmp/myfood-core-tests
python3 -m unittest discover -s tests -p 'test_*.py'
bash tests/test_simulator_runner.sh
```

Debug App 的 `-autoTest` 验证 API 编解码、配置、评论与原料合并保存、跨区校验、保存失败保留草稿、新鲜度单选/清空、离线重放和真实页面模型；`-autoSmoke` 打开历史、详情的三个分区与原产地选择页、OCR、快速建档、两张美食地图、地区记录和地图详情、设置、时令水果、新上市筛选和水果详情。runner 通过 marker/ack 握手截图。API 和远端图片共用可注入的 URLSession；fixture 未实现的请求直接失败，不访问正式服务。Release 不启用测试参数。首次授权、真实相机/语音、照片定位仍需设备验证。

`tests/backend_api_test.py` 为独立后端集成测试，会创建并删除临时记录，必须显式提供测试服务地址：

```sh
python3 tests/backend_api_test.py http://localhost:8787
```

可加 `--proxy URL`；`--proxy none` 直连，省略则遵循系统代理。临时记录在 finally 中清理；网络故障仍可能导致服务端删除未完成，脚本会报告失败及记录 ID。

## 结构与边界

- `MyFoodApp.swift`：SwiftUI 生命周期、tab 和导航路径；页面状态由 `@Observable` 模型维护。
- `AppState.swift`：共享配置校验、评论草稿。
- `tests/`：隔离回归、模拟器 runner、显式目标后端集成测试。
- 图片尺寸、JPEG 质量、分页和默认偏好来自已验证的 `/api/config`；配置失败允许重试。
- `OfflineStore.swift`：配置/记录/图片缓存，以及离线写队列和重放。
- `SyncDiff.swift`：git 式同步 Diff 引擎（见下）。
- 网络不可达或 HTTP 5xx 时回退缓存或入队，取消的请求不触发离线处理；业务错误原样提示。队列重放失败保留操作与原图，手动同步报告错误。队首错误修复后继续按序重试。
- 美食增量同步参考 [WatermelonDB 的后端协议](https://watermelondb.dev/docs/Sync/Backend)。首次同步建立基线，之后只传回游标后的新记录、修改和删除 ID。未改动时只检查一次游标，地图复用本机数据。编辑只提交改动字段，隔日无改动保存只记复购。启动、重连、下拉和「立即同步」共用同一轮任务。
- 记录比较只看内容字段：图片签名 URL 剥掉过期参数只比稳定 path，`modify_at`/`repurchase` 为服务端派生不参与。增量仅根据显式删除 ID 移除记录，旧类别与排名字段不参与冲突判断。
- 离线新档使用负数 ID 与稳定 `client_key`；同步创建后替换为服务端 ID，并改写后续编辑目标。删除本地新档直接撤销创建。
- 缓存写盘使用串行后台队列，待同步操作同步落盘。队列与缓存格式保持兼容。
- 照片建档和换图优先使用相册原图的 GPS，拍照或缺少 GPS 时只请求一次当前位置。经纬度保存在 `image_metadata`，拒绝定位仍可保存图片。
- 持续定位和轨迹浏览已迁至山河手帖（`travel-articles`）。这里不启动位置跟踪。升级后只补传旧版沙盒中尚未上传的点，每批经原接口确认后才移出队列。
- 历史搜索用空格分隔关键词，命中任意词即可展示，先按命中的不同词数降序，再按原有时间顺序排列。

## 时令水果

底部「时令」默认显示当月。点选柱状图或左右箭头切换月份，查看当季、刚上市、快下市及全年水果。深绿表示首月，橙色表示末月，白点标出选中月份。搜索覆盖全年，点一行可查上市月历、挑选及存放建议。

[水果数据](ios/App/App/seasonal-fruits.json) 随包分发。月份沿用原表中水果的集中上市期，单独编写的挑选和存放建议不属于市场统计。上市期按 12 个月循环，允许跨年、多段和全年上市。

## 美食地图

地图按美食记录的原产地字段 `origin_country` 分组，颜色越深记录越多。点中国可看各省，点其他国家、地区或省份可查看并编辑当地食物。未注明省份的国内记录计入中国总数。无法识别或未填写原产地的记录可以从「历史」打开并补填。照片定位单独存储。

世界和分省地图铺满页面，默认聚焦记录最多的可识别产地。单指拖动，双指捏合缩放。单指双击放大，双指轻点缩小，双指双击回到全图。地图随本机记录更新，手动同步入口在「设置」。

地图按分辨率在后台绘制可见分块，缩放时复用底图。实现参考 [Leaflet GridLayer 的分层缓存](https://github.com/Leaflet/Leaflet/blob/v1.9.4/src/layer/tile/GridLayer.js#L415-L455)、[vfr/Reader 的缩略图与分块叠加](https://github.com/vfr/Reader/blob/a47343baf2aa4983ea3133f52001f70044b04df6/Sources/ReaderContentView.m#L162-L176) 和 [MapLibre Native iOS 的手势优先级](https://github.com/maplibre/maplibre-native/blob/ddd6423ad61ea4410adc89d542357b522cfc1eb0/platform/ios/src/MLNMapView.mm#L932-L975)。模拟器巡检在世界地图上连续平移 60 次，控制台 MAP_PAN 输出滚动回调耗时、绘图线程与屏幕刷新回调统计。模拟器指标不能代表真机帧率。

世界地图使用 [Natural Earth 1:50m](https://www.naturalearthdata.com/) 的公有领域数据，采用 Equal Earth 等积投影，离线绘制。使用 `tools/build_world_map.py` 可根据脚本说明从 v5.1.2 原始文件重建简化的 GeoJSON。

## 交互和同步

历史、详情、地图和设置各自的 ViewModel 负责请求和页面状态。拍照封装在 PhotoCapture，文字识别在 OCRPanelView，地图投影和命中测试在 FoodMapGeometry。详情每次入栈新建表单，横条换图绑定长按的记录。OCR 用「填入所选」提交一次，「完成」关闭面板。

### 机主登录

首次使用输入中国大陆机主手机号和六位短信验证码，凭证只保存在本机钥匙串。验证码 5 分钟内有效，发送间隔至少 60 秒。会话失效后，应用会要求重新验证手机号。未登录时不启动同步，重新登录后继续处理离线队列。老版本没有登录功能，后端启用验证后需安装新版。

### 编辑一条记录

- 「基本信息」直接填写原产地和制造商。原产地支持手动输入或点地图图标选择。键盘上方的上下箭头按当前可见字段跳转。
- 「口味评论」用滑杆分别调整各项口味，点已有评论可编辑。长按话筒输入，取消编辑会恢复原评论。
- 「原料营养」可选新鲜度和多项营养标记。连续填写多种原料时点「添加下一项」，最后一项会随右上角的「保存」一并提交。
- 三个分区共用一份草稿。切换记录或返回前可以选择保存、放弃或继续编辑。校验不通过会定位到对应分区，服务端拒绝保存时保留草稿。更换照片仍单独生效。

记录和快照完整落盘后才推进 food-sync-v1.json 中的游标，中断后从上一次成功位置重试。synced.json 保留三方比较基线，remote.json 只暂存未解决的冲突。非冲突项自动补传，按顺序确认成功后才移出离线队列。点击「解决冲突」逐条选择本地或远端。只有首次使用、缓存缺失或服务端明确重置时重建基线。设计参考 [Joplin 的同步进度和取消机制](https://github.com/laurent22/joplin/blob/dev/packages/lib/Synchronizer.ts) 和 [WatermelonDB 的并发检查和上传确认](https://github.com/Nozbe/WatermelonDB/blob/master/src/sync/impl/synchronize.js)。手动同步不再清空全局图片缓存，新上传的图片按不同对象路径取图。

以下是实现时核对的开源代码，没有引入额外运行时依赖。

- Apple [Food Truck](https://github.com/apple/sample-food-truck/blob/3954a769e99f3cc53297d94f2b960ceb2665b3d6/App/Donut/DonutGallery.swift) 的筛选、搜索与详情入口
- Apple [Backyard Birds](https://github.com/apple/sample-backyard-birds/blob/1843d5655bf884b501e2889ad9862ec58978fdbe/Multiplatform/Navigation/AppTabView.swift) 的独立标签页导航
- Airbnb [HorizonCalendar](https://github.com/airbnb/HorizonCalendar/blob/6f8494b88c49cf82055a1d072a76a7f5e6fd5206/Example/HorizonCalendarExample/HorizonCalendarExample/DayRangeIndicatorView.swift) 的连续日期范围显示
- [TCA Search](https://github.com/pointfreeco/swift-composable-architecture/blob/499fef4d93b1e486b117c8648851bb5a27962b8a/Examples/Search/Search/SearchView.swift) 的搜索延迟与取消
- [Firestore LocalDocumentsView](https://github.com/firebase/firebase-ios-sdk/blob/18eaba40c389ec4780584ae9597519afb6d79a53/Firestore/core/src/local/local_documents_view.cc) 的远端数据和本地写入合并
- [Nuke ImagePipeline](https://github.com/kean/Nuke/blob/e548f7a430834410469ca4fb76d2b2bbb761f28d/Sources/Nuke/Pipeline/ImagePipeline.swift) 的相同图片请求合并

提交演进和保留机制的原因见 [历史审查](docs/history-review.md)。
