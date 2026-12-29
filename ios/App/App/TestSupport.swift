#if DEBUG
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// 所有测试请求由 URLProtocol 截获；未实现的端点报错，不回退正式服务。
final class FixtureProtocol: URLProtocol {
    static var handler: (URLRequest) throws -> (Int, Any) = { _ in throw APIError(message: "未配置测试响应") }
    static var responseDelay: (URLRequest) -> TimeInterval = { _ in 0 }
    private var delivery: DispatchWorkItem?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            let (status, object) = try Self.handler(request)
            let data = try (object as? Data) ?? JSONSerialization.data(withJSONObject: object)
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil,
                                           headerFields: ["Content-Type": "application/json"])!
            let deliver = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                self.client?.urlProtocol(self, didLoad: data)
                self.client?.urlProtocolDidFinishLoading(self)
            }
            delivery = deliver
            DispatchQueue.global().asyncAfter(deadline: .now() + Self.responseDelay(request), execute: deliver)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() { delivery?.cancel(); delivery = nil }

    static func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FixtureProtocol.self]
        return URLSession(configuration: config)
    }
}

enum TestFixture {
    private static let lock = NSLock()
    static let config: [String: Any] = [
        "flavor_scale": ["min_level": 0, "default_level": 50, "max_level": 100,
                         "low_threshold": 25, "mid_threshold": 50, "high_threshold": 75],
        "flavors": ["酸", "甜", "苦", "辣", "咸"],
        "preferences": [
            "excellent": ["value": "推荐吃", "label": "推荐吃", "level": 100, "face": "😄"],
            "good": ["value": "偏好吃", "label": "偏好吃", "level": 50, "face": "🙂"],
            "bad": ["value": "偏难吃", "label": "偏难吃", "level": 0, "face": "😞"],
        ],
        "pagination": ["page_size": 10, "max_page_size": 50],
        "image": ["max_dimension": 640, "quality": 0.5] as [String: Any],
        "freshness": ["日清", "短保", "冻转鲜", "长保"],
    ]
    static var foods: [[String: Any]] = []
    static var requests: [URLRequest] = []

    private static var epoch = UUID().uuidString
    private static var revision = 1
    private static var previous: [Int: [String: Any]] = [:]
    private static var versions = [0: 1]
    static var lastPatchKeys = Set<String>()
    static var receivedRows = 0
    private static func changes(_ url: URL) -> (Int, Any) {
        let args = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems ?? []
        let after = Int(args.first { $0.name == "after" }?.value ?? "0")!
        if after > 0 && args.first(where: { $0.name == "epoch" })?.value != epoch {
            return (409, ["error": "sync_reset"])
        }
        let current = Dictionary(uniqueKeysWithValues: foods.map { ($0["id"] as! Int, $0) })
        for id in Set(current.keys).union(previous.keys).sorted() {
            if let old = previous[id], let new = current[id], SyncDiff.recordEqual(old, new) { continue }
            revision += 1
            versions[id] = revision
        }
        previous = current
        let page = versions.filter { $0.value > after }.sorted { $0.value < $1.value }.prefix(50)
        let cursor = page.last?.value ?? after
        let items = page.compactMap { current[$0.key] }
        let deleted = page.map { $0.key }.filter { $0 > 0 && current[$0] == nil }
        receivedRows += items.count
        var response: [String: Any] = ["epoch": epoch, "cursor": cursor, "head": revision, "more": cursor < revision,
                                        "items": items, "deleted": deleted]
        if after == 0 { response["skippedDirectory"] = true }
        return (200, response)
    }

    static func install() {
        lock.lock()
        defer { lock.unlock() }
        // 拟真异构数据：长名/未命名/无图/长评论/多原料/混合偏好，让视觉测试能暴露真实数据下的布局问题
        foods = (1...80).map { id in
            let longName = id % 7 == 0
            let unnamed = id % 11 == 0
            let noImage = id % 5 == 0
            let richComment = id % 4 == 0
            let manyIngredients = id % 3 == 0
            let pref: String
            if id % 9 == 0 { pref = "推荐吃" } else if id % 9 == 5 { pref = "偏难吃" } else { pref = "偏好吃" }
            let name = unnamed ? "" : "测试记录 \(id)" + (longName ? "·进口黑巧克力夹心威化饼干超长名称家庭分享装" : "")
            let comments: [String] = richComment
                ? ["这家店排队半小时也值，奶油入口即化，甜度刚好不齁，下次带朋友一起来。", "包装很精致，送人也有面子，保质期新鲜。", "第二次回购了，孩子特别爱吃。"]
                : ["UTF-8 中文 🍰"]
            let ingredients: [[String: Any]] = manyIngredients
                ? [["name": "奶油", "amount": 20], ["name": "面粉", "amount": 35], ["name": "鸡蛋", "amount": 15], ["name": "白砂糖", "amount": 12], ["name": "可可粉", "amount": 8], ["name": "乳酪", "amount": 6], ["name": "海盐", "amount": 1]]
                : [["name": "奶油", "amount": 20]]
            let freshness = ["日清", "短保", "冻转鲜", "长保", ""][id % 5]
            return ["id": id, "name": name, "brand_name": id % 6 == 0 ? "" : "测试品牌",
                    "price": id % 8 == 0 ? NSNull() : ([12 + id % 40, id % 10 == 0 ? 9.9 : NSNull()] as [Any]),
                    "ingredients": ingredients, "flavors": [["name": "甜", "level": 75]],
                    "preference": pref, "comment": comments,
                    "worth_it": id % 2 == 0 ? "yes" : (id % 3 == 0 ? "no" : ""),
                    "freshness": freshness,
                    "image_path": noImage ? "" : "myfood/fixture-\(id).jpg",
                    "image_metadata": ["taken_at": "2026:11:03 12:00:00"], "modify_at": ["2026-11-03"]] as [String: Any]
        }
        if ProcessInfo.processInfo.arguments.contains("-autoSmoke") {
            let samples = [
                ("福建省福州市","茉莉花茶"), ("江西南昌","米粉"), ("浙江省杭州市","龙井茶"),
                ("法国","黄油曲奇"), ("意大利","榛子巧克力"), ("四川成都","花椒牛肉"),
                ("福建厦门","凤梨酥"), ("云南","普洱茶"), ("西班牙","橄榄油"),
                ("广东潮州","单丛茶"), ("浙江","山核桃"), ("福建","肉松饼"),
                ("瑞士","牛奶巧克力"), ("德国","黑麦面包"), ("青岛市","鲅鱼饺子"),
                ("日本","抹茶饼干"), ("江苏苏州","桂花糕"), ("英国","红茶"), ("新疆","葡萄干"),
                ("福州","鱼丸"), ("福建泉州","绿豆饼"), ("宁德市","白茶"), ("荷兰","奶酪"),
                ("江西","南酸枣糕"), ("广西","螺蛳粉"), ("四川","豆瓣酱"), ("意大利","咖啡豆"),
                ("Brazil","咖啡豆"), ("USA","扁桃仁"), ("加拿大","枫糖浆"), ("秘鲁","藜麦"),
                ("埃塞俄比亚","咖啡豆"), ("南非","西柚"), ("泰国","榴莲"), ("澳大利亚","牛奶"),
                ("新西兰","奇异果"), ("新加坡","肉干"), ("印度尼西亚","椰子糖"), ("中国","桂花米糕"),
                ("墨西哥","牛油果"), ("阿根廷","牛肉"), ("美国加州","开心果"), ("巴西","坚果")
            ]
            for i in foods.indices {
                let sample = samples[i % samples.count]
                foods[i]["origin_country"] = sample.0
                foods[i]["name"] = sample.1
            }
        }
        epoch = UUID().uuidString
        revision = 1
        versions = [0: 1]
        previous = [:]
        lastPatchKeys = []
        receivedRows = 0
        requests = []
        FixtureProtocol.responseDelay = { _ in 0 }
        FixtureProtocol.handler = respond
        API.session = FixtureProtocol.session()
        AppConfig.shared = nil
    }

    static func respond(_ request: URLRequest) throws -> (Int, Any) {
        lock.lock()
        defer { lock.unlock() }
        let url = request.url!
        let method = request.httpMethod ?? "GET"
        print("[fixture] \(method) \(url.path)") // 请求追踪（进 smoke-console.txt）
        if url.path.hasPrefix("/myfood/"), method == "GET" {
            return (200, Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAABAAAAAQCAIAAACQkWg2AAAAIklEQVR4nGPUz/ZnIAUwkaSaYVQDcYCJSHVwMKqBGECyBgD7zAEJ8UHNGgAAAABJRU5ErkJggg==")!)
        }
        requests.append(request)
        if url.path == "/auth/send" || url.path == "/auth/verify" {
            return (401, ["ok": false])
        }
        if url.path == "/api/config" { return (200, config) }
        if url.path == "/api/food-sync" && method == "GET" {
            guard request.value(forHTTPHeaderField: "X-Food-View") == "origin" else { return (400, ["error": "未请求原产地视图"]) }
            return changes(url)
        }
        if url.path == "/api/ingredients", method == "POST" { return (200, ["ok": true]) }
        // multipart 上传不做 JSON 解析，直接返回固定路径
        if url.path == "/api/upload", method == "POST" { return (200, ["path": "myfood/smoke-test.jpg", "metadata": [:]]) }
        if url.path == "/api/foods", method == "GET" {
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!
            let page = Int(query.first { $0.name == "page" }!.value!)!
            let limit = min(50, Int(query.first { $0.name == "limit" }!.value!)!)
            let search = query.first { $0.name == "search" }?.value ?? ""
            let matches = OfflineStore.searchRecords(search, in: foods)
            return (200, ["items": Array(matches.dropFirst((page - 1) * limit).prefix(limit)), "total": matches.count])
        }
        var body: [String: Any] = [:]
        if let data = request.httpBody { body = try JSONSerialization.jsonObject(with: data) as! [String: Any] }
        else if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 1024)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                data.append(contentsOf: buffer.prefix(count))
            }
            body = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        }
        if url.path == "/api/foods", method == "POST" {
            if let key = body["client_key"] as? String, !key.isEmpty,
               let existing = foods.first(where: { $0["client_key"] as? String == key }) {
                return (200, ["id": existing["id"] as! Int])
            }
            let id = (foods.compactMap { $0["id"] as? Int }.max() ?? 0) + 1
            body["id"] = id
            // 镜像服务端：INSERT 时写入当天 modify_at，新记录排在列表最前
            let fmt = DateFormatter()
            fmt.dateFormat = "yyyy-MM-dd"
            body["modify_at"] = [fmt.string(from: Date())]
            // 镜像服务端 INSERT 后加列默认值（'[]'/''）：真实服务端 GET 必带全列，fixture 同样补齐
            if body["nutrition_flags"] == nil { body["nutrition_flags"] = [] }
            if body["weight_g"] == nil { body["weight_g"] = "" }
            if body["companions"] == nil { body["companions"] = "" }
            foods.append(body)
            return (200, ["id": id])
        }
        if url.path.hasPrefix("/api/foods/"), let id = Int(url.lastPathComponent),
           let index = foods.firstIndex(where: { $0["id"] as? Int == id }) {
            switch method {
            case "GET": return (200, foods[index])
            case "PATCH":
                lastPatchKeys = Set((body["fields"] as? [String: Any] ?? [:]).keys)
                for (key, value) in body["fields"] as? [String: Any] ?? body {
                    if key == "worth_it" { foods[index][key] = (value as? Bool).map { $0 ? "yes" : "no" } ?? "" }
                    else { foods[index][key] = value }
                }
                return (200, ["ok": true])
            case "DELETE": foods.remove(at: index); return (200, ["ok": true])
            default: break
            }
        }
        throw APIError(message: "测试端点未实现：\(method) \(url.path)")
    }
}

enum CoreRegression {
    @MainActor
    static func run(report: (Bool, String) -> Void) async throws {
        let config = try AppConfig(raw: TestFixture.config)
        report(config.flavorScale["default"] == 50 && config.defaultPreference == "偏好吃", "配置使用服务端刻度和默认偏好")
        report(FoodFreshness.allCases.map(\.rawValue) == ["日清", "短保", "冻转鲜", "长保"], "新鲜度四选项与 worker 对齐")
        report(FoodFreshness.normalize("冻转鲜") == "冻转鲜" && FoodFreshness.normalize("长保") == "长保"
               && FoodFreshness.normalize(nil) == "" && FoodFreshness.normalize("隔夜") == "",
               "新鲜度只认四项，缺省/未知值归一为空")
        for key in ["flavor_scale", "preferences", "pagination", "image"] {
            var invalid = TestFixture.config
            invalid.removeValue(forKey: key)
            do { _ = try AppConfig(raw: invalid); report(false, "缺少 \(key) 必须失败") }
            catch { report(true, "缺少 \(key) 被拒绝") }
        }
        var invalid = TestFixture.config
        var scale = invalid["flavor_scale"] as! [String: Int]
        scale.removeValue(forKey: "default_level")
        invalid["flavor_scale"] = scale
        do { _ = try AppConfig(raw: invalid); report(false, "缺少刻度不应使用默认值") }
        catch { report(true, "缺少内部刻度被拒绝") }
        invalid = TestFixture.config
        invalid["image"] = ["max_dimension": 320, "quality": 80] as [String: Any]
        do { _ = try AppConfig(raw: invalid); report(false, "百分比质量不应静默兼容") }
        catch { report(true, "非法图片质量被拒绝") }
        var draft = CommentDraft(comments: ["A", "B"], editingIndex: 1)
        draft.remove(at: 0)
        report(try draft.applying("B编辑") == ["B编辑"], "编辑B、删除A后保存不越界")
        report(draft.comments == ["B"], "未保存草稿不修改原评论")
        draft.remove(at: 0)
        report(draft.editingIndex == nil, "删除正在编辑的评论清除编辑态")
        report(try draft.applying("新增") == ["新增"], "空列表追加评论")
        draft = CommentDraft(comments: ["A", "B", "C"], editingIndex: 0)
        draft.remove(at: 2)
        let removedComment = try draft.applying("")
        report(draft.editingIndex == 0 && removedComment == ["B"], "删除后面的评论保留编辑，空文本删除当前评论")

        let legacyCategoryFields = ["categories": ["旧类别"], "category_rank": ["旧类别": 2]] as [String: Any]
        report(SyncDiff.recordEqual(SyncDiff.normalizeFood(legacyCategoryFields), SyncDiff.normalizeFood([:])),
               "旧类别和排名不会引发同步冲突")

        TestFixture.install()
        async let config1 = AppConfig.load()
        async let config2 = AppConfig.load()
        let loaded1 = try await config1
        let loaded2 = try await config2
        report(loaded1 === loaded2 && TestFixture.requests.count == 1, "并发配置请求合并")
        TestFixture.install()
        let all = try await API.getAllFoods(limit: config.maxPageSize)
        report(all.count == 80 && TestFixture.requests.count == 2, "80条记录、服务端上限50完整分页")
        FixtureProtocol.responseDelay = { $0.url?.query?.contains("page=2&") == true ? 0.15 : 0 }
        var received: [Int] = []
        let ordered = try await API.getAllFoods(limit: 10) { count, _ in received.append(count) }
        report(ordered.compactMap { $0["id"] as? Int } == Array((1...80).reversed())
               && received == Array(stride(from: 10, through: 80, by: 10)), "乱序返回的分页按原顺序组装并汇报进度")
        FixtureProtocol.responseDelay = { _ in 0 }
        for duplicate in [false, true] {
            FixtureProtocol.handler = { request in
                let first = request.url?.query?.contains("page=1&") == true
                return (200, ["items": [["id": first || duplicate ? 1 : 2]], "total": first || duplicate ? 2 : 3] as [String: Any])
            }
            do { _ = try await API.getAllFoods(limit: 1); report(false, "分页不一致必须拒绝") }
            catch { report(true, duplicate ? "分页重复不覆盖快照" : "分页总数变化不覆盖快照") }
        }
        FixtureProtocol.handler = TestFixture.respond
        let query = "蛋糕&today=1+?#中文"
        _ = try await API.getFoods(page: 1, limit: 10, search: query)
        let queryItems = URLComponents(url: TestFixture.requests.last!.url!, resolvingAgainstBaseURL: false)!.queryItems!
        report(queryItems.first { $0.name == "search" }?.value == query && queryItems.count == 3
               && TestFixture.requests.last!.url!.absoluteString.contains("%2B"), "搜索特殊字符不注入查询参数，保留加号")

        for object in [Data("not json".utf8) as Any, ["items": []] as Any, ["items": "bad", "total": 1] as Any] {
            FixtureProtocol.handler = { _ in (200, object) }
            do { _ = try await API.getFoods(page: 1, limit: 10); report(false, "坏响应必须失败") }
            catch { report(true, "坏JSON或缺列表字段被拒绝") }
        }
        FixtureProtocol.handler = { _ in (500, ["error": "删除失败"]) }
        do { _ = try await API.deleteFood(1); report(false, "删除失败不能返回成功") }
        catch { report(error.localizedDescription == "删除失败", "HTTP删除失败保留具体错误") }
        FixtureProtocol.handler = { _ in (200, ["items": [], "total": 80]) }
        do { _ = try await API.getAllFoods(limit: 50); report(false, "空分页不应无限请求") }
        catch { report(true, "不完整分页报错") }
        AppConfig.shared = nil
        do { _ = try await AppConfig.load(); report(false, "坏配置不应缓存") }
        catch { report(true, "坏配置报告失败") }
        FixtureProtocol.handler = TestFixture.respond
        _ = try await AppConfig.load()
        report(AppConfig.shared != nil, "配置失败后可重试")
        TestFixture.install()
        let created = try await API.submitFood(["name": "中文🍰", "comment": ["奶油足"], "preference": config.defaultPreference, "freshness": "短保"])
        let id = created["id"] as! Int
        // submitFood 只返回 {id}，建档默认值走读回断言（服务端 INSERT 列默认 '[]'/''）
        let fresh = try await API.getFoodById(id)
        report((fresh["nutrition_flags"] as? [Any])?.isEmpty == true && fresh["weight_g"] as? String == ""
               && fresh["companions"] as? String == "", "建档默认：营养标记空数组/克重/同伴空串")
        _ = try await API.updateFoodDetails(id, fields: ["comment": ["修改后的中文🍰"], "worth_it": false, "freshness": "长保",
                                                         "nutrition_flags": ["高糖", "高蛋白"], "weight_g": "150", "companions": "老婆、老张"])
        var food = try await API.getFoodById(id)
        report(food["comment"] as? [String] == ["修改后的中文🍰"] && food["worth_it"] as? String == "no"
               && food["freshness"] as? String == "长保", "JSON中文/worth/新鲜度读写往返")
        report((food["nutrition_flags"] as? [String]) == ["高糖", "高蛋白"] && food["weight_g"] as? String == "150"
               && food["companions"] as? String == "老婆、老张", "营养标记/克重/同伴读写往返")
        _ = try await API.updateFoodDetails(id, fields: ["freshness": "", "nutrition_flags": [], "weight_g": "", "companions": ""])
        food = try await API.getFoodById(id)
        report(food["freshness"] as? String == "", "新鲜度可清空为非必填")
        report((food["nutrition_flags"] as? [Any])?.isEmpty == true && food["weight_g"] as? String == ""
               && food["companions"] as? String == "", "营养标记/克重/同伴可清空为非必填")
        _ = try await API.deleteFood(id)
        report(TestFixture.foods.count == 80, "隔离测试记录清理完成")

        // —— 离线能力 ——
        OfflineStore.wipeAll()
        report(!isNetworkError(URLError(.cancelled)), "取消请求不触发离线回退")
        report(isNetworkError(URLError(.notConnectedToInternet)), "断网错误归类为可离线")
        report(!isNetworkError(APIError(message: "服务器配置无效")), "业务错误不视为可离线")
        let older = ["id": 7, "name": "旧记录", "modify_at": ["2026-11-01"]] as [String: Any]
        let newer = ["id": 9, "name": "新记录", "modify_at": ["2026-11-03"]] as [String: Any]
        let localNew = ["id": -1, "name": "离线新档", "companions": "老婆、老张", "modify_at": [OfflineStore.todayString()]] as [String: Any]
        OfflineStore.mergeRecords([older, newer, localNew])
        report(OfflineStore.cachedRecords().map { $0["id"] as! Int } == [-1, 9, 7], "缓存排序：本地新档置顶再按修改日期倒序")
        report(OfflineStore.searchRecords("离线").map { $0["id"] as! Int } == [-1], "本地搜索命中名称")
        report(OfflineStore.searchRecords("老张").map { $0["id"] as! Int } == [-1], "本地搜索命中同伴")
        report(OfflineStore.searchRecords("  老张　 新档  离线 ").map { $0["id"] as! Int } == [-1], "本地多词搜索跨字段且不限顺序")
        report(OfflineStore.searchRecords("老张 旧记录").map { $0["id"] as! Int } == [-1, 7], "保留只命中一个词的记录")
        report(OfflineStore.searchRecords("旧 记录 老张 老张").map { $0["id"] as! Int } == [7, -1, 9], "多词命中优先，重复词不加分")
        let firstPage = OfflineStore.searchRecords("旧 记录 老张", in: [localNew, older], through: older)
        report(firstPage.map { $0["id"] as! Int } == [7], "低分待同步记录不抢在全匹配结果前面")
        report(OfflineStore.searchRecords(" 　").count == 3, "纯空格显示全部记录")
        report(OfflineStore.record(id: 7)?["name"] as? String == "旧记录", "按 id 读缓存")
        OfflineStore.removeRecord(id: 7)
        report(OfflineStore.record(id: 7) == nil, "删除缓存记录")
        OfflineStore.enqueue(.create(record: ["name": "x", "client_key": "k1"], clientKey: "k1", localId: -1, localImage: nil))
        OfflineStore.enqueue(.patchLocal(clientKey: "k1", fields: ["name": "y"]))
        OfflineStore.resolvePending(clientKey: "k1", serverId: 42)
        let resolved = OfflineStore.pendingMutations()
        report(resolved.count == 2 && resolved[1].serverId == 42 && resolved[1].clientKey == nil, "create 成功后本地 patch 改写为服务端 id")
        OfflineStore.cancelPendingCreate(clientKey: "k2") // 无关 key 无副作用
        report(OfflineStore.pendingMutations().count == 2, "撤销无关 create 无副作用")
        OfflineStore.cancelPendingCreate(clientKey: "k1") // 已改写的 patch 归属服务端记录，保留
        report(OfflineStore.pendingMutations().count == 1 && OfflineStore.pendingMutations()[0].serverId == 42, "撤销本地 create 只移除 create 本体")
        // 本地记录未同步即被删：create 与其后续 patch 一并撤销
        OfflineStore.enqueue(.create(record: ["name": "z", "client_key": "k3"], clientKey: "k3", localId: -2, localImage: nil))
        OfflineStore.enqueue(.patchLocal(clientKey: "k3", fields: ["name": "z2"]))
        OfflineStore.cancelPendingCreate(clientKey: "k3")
        // 队列里仅剩此前已改写为服务端 id 的 patch@42；k3 的 create 与 patch 均被连带撤销
        report(OfflineStore.pendingMutations().count == 1 && OfflineStore.pendingMutations()[0].serverId == 42, "本地记录离线删除连带撤销其 patch")

        OfflineStore.wipeAll()
        let base: [String: Any] = ["id": 7, "name": "原名", "freshness": "日清", "worth_it": "yes", "weight_g": "200"]
        SyncDiff.rebuildSnapshot(foods: [base])
        SyncDiff.snapshotPatchFood(id: 7, fields: ["name": "新名"])
        var renamed = base
        renamed["name"] = "新名"
        SyncDiff.stashRemote(foods: [renamed])
        report(!SyncDiff.compute().hasDiff, "局部更新保留其它字段的快照基线")
        OfflineStore.upsertRecord(renamed)
        OfflineStore.enqueue(.patch(serverId: 7, fields: ["name": "新名"]))
        OfflineStore.enqueue(.delete(serverId: 9))
        let page = OfflineStore.mergeRecords([base, newer])
        report(page.count == 1 && page.first?["name"] as? String == "新名", "远端分页不覆盖待传修改或复活删除")
        OfflineStore.rebuildRecords([base, newer])
        report(OfflineStore.record(id: 7)?["name"] as? String == "新名" && OfflineStore.record(id: 9) == nil,
               "同步重建保留本地写入")
        let pathToCancel = OfflineStore.saveLocalImage(Data([7]))
        OfflineStore.enqueue(.create(record: [:], clientKey: "cancel", localId: -3, localImage: pathToCancel))
        OfflineStore.cancelPendingCreate(clientKey: "cancel")
        report(OfflineStore.localImageData(pathToCancel) == nil, "撤销建档清理待传原图")
        let ingredients: [[String: Any]] = [
            ["id": 1, "ingredients": ["牛奶", ["name": "Cocoa"]]],
            ["id": 2, "name": "牛奶", "ingredients": ["牛奶"]],
        ]
        report(OfflineStore.searchRecords("牛奶 COCOA", in: ingredients).map { $0["id"] as! Int } == [1, 2],
               "两种格式原料跨词匹配，忽略大小写，同一个词跨字段不加分")
        OfflineStore.wipeAll()
        // AppConfig 断网兜底：先联网一次落盘缓存，再断网应命中缓存；无缓存必须失败
        AppConfig.shared = nil
        _ = try await AppConfig.load()
        OfflineStore.flushIO() // 配置落盘是后台 write-behind，读缓存前先落完
        AppConfig.shared = nil
        FixtureProtocol.handler = { _ in throw URLError(.notConnectedToInternet) }
        let offlineConfig = try await AppConfig.load()
        report(offlineConfig.flavorScale["default"] == 50, "断网时配置回退磁盘缓存")
        AppConfig.shared = nil
        OfflineStore.wipeAll()
        do { _ = try await AppConfig.load(); report(false, "无缓存断网必须失败") }
        catch { report(isNetworkError(error), "无缓存断网报网络错误") }

        // 升级后只补交旧版留下的点，未确认的批次继续保留。
        let legacyFile = "track-pending.json"
        OfflineStore.saveJSONSync(["points": [["lat": 1, "lng": 2, "ts": 3]]], name: legacyFile)
        FixtureProtocol.handler = { _ in (200, ["inserted": 0]) }
        await SyncEngine.finishLegacyUpload()
        let remaining = OfflineStore.loadJSON(name: legacyFile) as? [String: Any]
        report((remaining?["points"] as? [Any])?.count == 1, "未确认旧数据保留")
        FixtureProtocol.handler = { _ in (200, ["inserted": 1]) }
        await SyncEngine.finishLegacyUpload()
        let completed = OfflineStore.loadJSON(name: legacyFile) as? [String: Any]
        report((completed?["points"] as? [Any])?.isEmpty == true, "确认后清空旧版待传点")

        report(API.imageUrl("myfood/photo.jpg")?.absoluteString == BASE_URL + "/myfood/photo.jpg"
               && API.imageUrl("/myfood/photo.jpg") == API.imageUrl("myfood/photo.jpg"), "图片相对路径统一解析")
        for response in [[String: Any](), ["id": -1], ["id": "1"]] {
            FixtureProtocol.handler = { _ in (200, response) }
            do { _ = try await API.submitFood([:]); report(false, "坏建档响应必须失败") }
            catch { report(true, "坏建档 ID 在 API 边界拒绝") }
        }

        // 失败必须保留待传修改和原图；并发同步等待同一次排空完成。
        OfflineStore.wipeAll()
        let imagePath = OfflineStore.saveLocalImage(Data([1, 2, 3]))
        let patch = PendingMutation.patch(serverId: 80, fields: ["image_path": imagePath])
        var legacy = patch.dict
        legacy.removeValue(forKey: "localImage")
        report(PendingMutation.from(dict: legacy)?.localImage == imagePath, "旧换图队列仍恢复待上传原图")
        OfflineStore.enqueue(patch)
        FixtureProtocol.handler = { _ in (503, ["error": "稍后重试"]) }
        do { try await SyncEngine.drain(); report(false, "同步错误必须报告") }
        catch { report(error.localizedDescription == "稍后重试", "同步错误传给调用方") } // 服务端 error 字段透传，不再吞成笼统"上传失败"
        report(OfflineStore.pendingCount() == 1 && OfflineStore.localImageData(imagePath) != nil, "HTTP 失败保留队列与原图")
        FixtureProtocol.handler = { request in
            if request.url?.path == "/api/upload" { return (200, ["path": "/myfood/replaced.jpg"]) }
            return try TestFixture.respond(request)
        }
        async let drain1: Void = SyncEngine.drain()
        async let drain2: Void = SyncEngine.drain()
        try await drain1
        try await drain2
        let replaced = try await API.getFoodById(80)
        report(OfflineStore.pendingCount() == 0 && replaced["image_path"] as? String == "/myfood/replaced.jpg"
               && OfflineStore.localImageData(imagePath) == nil, "并发同步完成换图上传后才清理原图")

        // 创建成功却缺 ID 时，不能把本地新档当成同步成功清掉。
        OfflineStore.enqueue(.create(record: ["name": "保留"], clientKey: "missing-id", localId: -2, localImage: nil))
        FixtureProtocol.handler = { _ in (200, [:]) }
        do { try await SyncEngine.drain(); report(false, "缺 ID 的同步必须失败") }
        catch { report(OfflineStore.pendingCount() == 1, "缺 ID 的同步保留待传创建") }

        // —— git 式同步 Diff：快照/暂存/三方对比/冲突解决 ——
        let diffFoodsBackup = TestFixture.foods
        OfflineStore.wipeAll()
        FixtureProtocol.handler = TestFixture.respond
        let diffFoods = try await API.getAllFoods(limit: 50)
        OfflineStore.mergeRecords(diffFoods) // 应用内 records 缓存始终保有上次同步的数据
        // 升级兼容：旧 synced.json 没有后加列（freshness/origin_country/manufacturer/nutrition_flags/weight_g/companions），远端默认值不得被误报成"远端更新"
        var legacyFoods: [String: Any] = [:]
        for r in diffFoods {
            var normalized = SyncDiff.normalizeFood(r)
            for key in ["freshness", "origin_country", "manufacturer", "nutrition_flags", "weight_g", "companions"] { normalized.removeValue(forKey: key) }
            if let id = r["id"] as? Int { legacyFoods[String(id)] = normalized }
        }
        OfflineStore.saveJSONSync(["foods": legacyFoods], name: "synced.json")
        SyncDiff.stashRemote(foods: diffFoods)
        report(!SyncDiff.compute().hasDiff, "旧快照缺后加列不误报远端更新")
        SyncDiff.clearStash()
        SyncDiff.rebuildSnapshot(foods: diffFoods)
        SyncDiff.stashRemote(foods: diffFoods)
        report(!SyncDiff.compute().hasDiff, "快照初始化后本地与远端无差异")
        report(SyncDiff.fieldLabels["freshness"] == "新鲜度" && SyncDiff.fieldLabels["origin_country"] == "原产地"
               && SyncDiff.fieldLabels["manufacturer"] == "制造商" && SyncDiff.fieldLabels["nutrition_flags"] == "营养标记"
               && SyncDiff.fieldLabels["weight_g"] == "克重" && SyncDiff.fieldLabels["companions"] == "同伴", "冲突明细展示后加列中文名")
        if let idx = TestFixture.foods.firstIndex(where: { $0["id"] as? Int == 5 }) {
            TestFixture.foods[idx]["freshness"] = "长保"
        }
        SyncDiff.stashRemote(foods: try await API.getAllFoods(limit: 50))
        let freshnessState = SyncDiff.compute()
        report(freshnessState.remoteChangedIds == [5] && freshnessState.conflicts.isEmpty, "远端新鲜度变化计入 ↓")
        if let idx = TestFixture.foods.firstIndex(where: { $0["id"] as? Int == 5 }) {
            TestFixture.foods[idx]["freshness"] = "日清"
        }
        SyncDiff.rebuildSnapshot(foods: try await API.getAllFoods(limit: 50))
        SyncDiff.clearStash()
        report(!SyncDiff.compute().hasDiff, "暂存缺失只代表远端未知，不误报全量删除")
        SyncDiff.stashRemote(foods: diffFoods)

        // ↑ 本地待推送：patch 入队即计；远端未动不产生冲突
        OfflineStore.enqueue(.patch(serverId: 5, fields: ["comment": ["本地评论"]]))
        var state = SyncDiff.compute()
        report(state.pendingCount == 1 && state.conflicts.isEmpty, "本地待推送计入 ↑，远端未动不冲突")

        // 本地与远端同改一条 → 冲突并给出字段明细；用远端后队列清空、本地取远端内容
        if let i = TestFixture.foods.firstIndex(where: { $0["id"] as? Int == 5 }) {
            TestFixture.foods[i]["comment"] = ["远端评论"]
        }
        SyncDiff.stashRemote(foods: try await API.getAllFoods(limit: 50))
        state = SyncDiff.compute()
        report(state.remoteChangedIds == [5] && state.conflicts.count == 1
               && state.conflicts[0].fields.contains { $0.key == "comment" && $0.remote == "远端评论" },
               "本地与远端同改一条 → 冲突并给出字段明细")
        SyncDiff.resolve(state.conflicts[0], choice: .remote)
        report(OfflineStore.pendingMutations().isEmpty
               && (OfflineStore.record(id: 5)?["comment"] as? [String]) == ["远端评论"],
               "采用远端版本：队列清空且本地记录更新")
        SyncDiff.rebuildSnapshot(foods: try await API.getAllFoods(limit: 50))
        SyncDiff.clearStash()
        report(!SyncDiff.compute().hasDiff, "解决冲突并对齐快照后回到无差异")

        // 远端删除：快照有、拉取没有 → ↓；与无关本地改动互不干扰，应用后本地缓存同步删除
        OfflineStore.enqueue(.patch(serverId: 6, fields: ["comment": ["本地新评论"]]))
        TestFixture.foods.removeAll { $0["id"] as? Int == 7 || $0["id"] as? Int == 11 }
        SyncDiff.stashRemote(foods: try await API.getAllFoods(limit: 50))
        state = SyncDiff.compute()
        report(Set(state.remoteDeletedIds) == [7, 11]
               && state.conflicts.isEmpty && state.pendingCount == 1,
               "远端删除被检测且不与无关本地改动混淆")
        let applied = SyncDiff.applyRemoteChanges()
        OfflineStore.flushIO()
        let storedFoods = OfflineStore.loadJSON(name: "records.json") as? [String: [String: Any]]
        report(applied == 2 && storedFoods?["7"] == nil && storedFoods?["11"] == nil && storedFoods?["6"] != nil,
               "批量删除落盘并保留其他记录")

        // 本地修改 + 远端已删 → 冲突；用本地转为重建（create 换新 client_key，不带图）
        if var rec8 = OfflineStore.record(id: 8) { rec8["comment"] = ["本地保存的评论"]; OfflineStore.upsertRecord(rec8) }
        OfflineStore.enqueue(.patch(serverId: 8, fields: ["comment": ["本地保存的评论"]]))
        TestFixture.foods.removeAll { $0["id"] as? Int == 8 }
        SyncDiff.stashRemote(foods: try await API.getAllFoods(limit: 50))
        state = SyncDiff.compute()
        report(state.conflicts.count == 1 && state.conflicts[0].id == 8 && state.conflicts[0].remoteKind == "已删除",
               "本地修改遇远端删除产生冲突")
        SyncDiff.applyRemoteChanges()
        report(OfflineStore.record(id: 8) != nil, "批量应用远端删除时保留冲突记录")
        SyncDiff.resolve(state.conflicts[0], choice: .local)
        let diffQueue = OfflineStore.pendingMutations()
        report(diffQueue.contains { $0.kind == "create" && $0.localId == 8 }
               && !diffQueue.contains { $0.kind == "patch" && $0.serverId == 8 },
               "用本地版本：远端已删的修改转为重建队列项")
        try await SyncEngine.drain()
        report(OfflineStore.pendingCount() == 0 && OfflineStore.record(id: 8) == nil
               && OfflineStore.record(id: 81)?["comment"] as? [String] == ["本地保存的评论"],
               "重建记录同步后换新服务端 id 且队列排空")
        report(OfflineStore.record(id: 6)?["comment"] as? [String] == ["本地新评论"], "无关本地改动正常推送")

        // 本地删除 + 远端有修改 → 冲突；用远端恢复远端内容并清队列
        if let i = TestFixture.foods.firstIndex(where: { $0["id"] as? Int == 9 }) {
            TestFixture.foods[i]["comment"] = ["远端还在改"]
        }
        OfflineStore.enqueue(.delete(serverId: 9))
        OfflineStore.removeRecord(id: 9) // 镜像详情页：删除即移除本地
        SyncDiff.stashRemote(foods: try await API.getAllFoods(limit: 50))
        state = SyncDiff.compute()
        report(state.conflicts.count == 1 && state.conflicts[0].id == 9
               && state.conflicts[0].localKind == "已删除" && state.conflicts[0].remoteKind == "有修改",
               "本地删除遇远端修改产生冲突")
        SyncDiff.resolve(state.conflicts[0], choice: .remote)
        report(OfflineStore.pendingMutations().isEmpty
               && OfflineStore.record(id: 9)?["comment"] as? [String] == ["远端还在改"],
               "采用远端版本：恢复被本地删除的记录")

        // 本地与远端同改 → 用本地版本：远端变化并入快照基线，冲突清空、改动留在队列真实推送
        // （回归：曾因基线未并入远端，recompute 永远再报同一条冲突，"用本地版本"形同虚设）
        if var rec10 = OfflineStore.record(id: 10) { rec10["comment"] = ["本地优先"]; OfflineStore.upsertRecord(rec10) }
        OfflineStore.enqueue(.patch(serverId: 10, fields: ["comment": ["本地优先"]]))
        if let i = TestFixture.foods.firstIndex(where: { $0["id"] as? Int == 10 }) {
            TestFixture.foods[i]["comment"] = ["远端优先"]
        }
        SyncDiff.stashRemote(foods: try await API.getAllFoods(limit: 50))
        state = SyncDiff.compute()
        report(state.conflicts.count == 1 && state.conflicts[0].id == 10, "本地与远端同改再次产生冲突")
        SyncDiff.resolve(state.conflicts[0], choice: .local)
        state = SyncDiff.compute()
        report(state.conflicts.isEmpty && state.pendingCount == 1
               && (OfflineStore.record(id: 10)?["comment"] as? [String]) == ["本地优先"],
               "用本地版本：冲突清空、本地改动保留待推")
        try await SyncEngine.drain()
        let pushed10 = try await API.getFoodById(10)
        report((pushed10["comment"] as? [String]) == ["本地优先"] && OfflineStore.pendingCount() == 0,
               "用本地版本解决后改动真实推到远端")

        // 无待传项时只拉一次。远端不可用时不能盲推队列里的修改。
        TestFixture.foods = diffFoodsBackup
        OfflineStore.wipeAll()
        let beforeAuto = TestFixture.requests.count
        await SyncEngine.automatic()
        let autoReads = TestFixture.requests.dropFirst(beforeAuto).filter { $0.url?.path == "/api/food-sync" }
        report(autoReads.count == 2 && OfflineStore.cachedRecords().count == 80, "首次自动同步建立完整基线")
        OfflineStore.enqueue(.patch(serverId: 10, fields: ["name": "保留修改"]))
        FixtureProtocol.handler = { request in
            if request.httpMethod == "GET" { return (503, ["error": "读取失败"]) }
            return try TestFixture.respond(request)
        }
        await SyncEngine.automatic()
        report(OfflineStore.pendingCount() == 1, "无法取得新快照时不推送未比对的修改")

        try await checkSyncRecovery(report: report)

        // 恢复 fixture 与缓存基线
        TestFixture.foods = diffFoodsBackup
        OfflineStore.wipeAll()
        FixtureProtocol.handler = TestFixture.respond
        AppConfig.shared = nil
        _ = try await AppConfig.load()
    }

    @MainActor
    private static func checkSyncRecovery(report: (Bool, String) -> Void) async throws {
        TestFixture.install()
        OfflineStore.wipeAll()
        defer {
            SyncEngine.testTimeout = nil
            FixtureProtocol.responseDelay = { _ in 0 }
            FixtureProtocol.handler = TestFixture.respond
        }
        FixtureProtocol.responseDelay = { _ in 0.08 }
        async let manual: Void = SyncEngine.synchronize(manual: true)
        async let automatic: Void = SyncEngine.automatic()
        _ = await (manual, automatic)
        report(TestFixture.requests.filter { $0.url?.path == "/api/food-sync" }.count == 2
               && !SyncEngine.progress.running && SyncEngine.progress.failure == nil,
               "设置和启动同步重叠只拉一轮，不重复检查")
        let pending = PendingMutation.patch(serverId: 10, fields: ["name": "恢复后上传"])
        var edited = OfflineStore.record(id: 10)!
        edited["name"] = "恢复后上传"
        OfflineStore.upsertRecord(edited)
        OfflineStore.enqueue(pending)
        SyncLog.append(kind: "patch", target: "同步测试", status: "pending", linkUUID: pending.uuid)
        FixtureProtocol.responseDelay = { _ in 2 }
        SyncEngine.testTimeout = .milliseconds(100)
        await SyncEngine.synchronize(manual: true)
        report(!SyncEngine.progress.running && SyncEngine.progress.failure?.contains("超时") == true
               && OfflineStore.pendingCount() == 1 && OfflineStore.cachedRecords().count == 80,
               "网络停滞会结束同步，保留缓存和待上传修改")
        SyncEngine.testTimeout = nil
        FixtureProtocol.responseDelay = { $0.httpMethod == "PATCH" ? 5 : 0 }
        let uploading = Task { @MainActor in await SyncEngine.synchronize(manual: true) }
        for _ in 0..<400 {
            if SyncEngine.progress.running && SyncEngine.progress.stage.hasPrefix("上传修改") { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let didUpload = SyncEngine.progress.stage.hasPrefix("上传修改")
        SyncEngine.cancel()
        await uploading.value
        report(didUpload && SyncEngine.progress.failure?.contains("已停止") == true
               && !SyncEngine.progress.running && OfflineStore.pendingCount() == 1
               && SyncLog.entries().first?.status == "pending", "停止上传释放任务并保留待传状态")
        FixtureProtocol.responseDelay = { _ in 0 }
        await SyncEngine.synchronize(manual: true)
        report(SyncEngine.progress.failure == nil && OfflineStore.pendingCount() == 0
               && OfflineStore.record(id: 10)?["name"] as? String == "恢复后上传"
               && SyncLog.entries().first?.status == "synced", "停止后重试可以上传并确认本地和远端一致")
        let before = TestFixture.requests.count
        let rows = TestFixture.receivedRows
        await SyncEngine.synchronize(manual: true)
        let idle = TestFixture.requests.dropFirst(before)
        report(idle.count == 1 && idle.first?.url?.path == "/api/food-sync"
               && idle.first?.httpMethod == "GET" && TestFixture.receivedRows == rows
               && SyncEngine.progress.downloaded == 0 && SyncEngine.progress.uploaded == 0,
               "无变化只发一次游标请求，下载零条记录、上传零项、无需类别请求")
        TestFixture.foods[0]["name"] = "更新后"
        TestFixture.foods.removeAll { $0["id"] as? Int == 2 }
        await SyncEngine.synchronize(manual: true)
        report(OfflineStore.record(id: 1)?["name"] as? String == "更新后"
               && OfflineStore.record(id: 2) == nil && OfflineStore.cachedRecords().count == 79
               && TestFixture.receivedRows == rows + 1 && SyncEngine.progress.downloaded == 2,
               "只取一条修改和一个删除标记，其余记录保留")
        let beforePush = TestFixture.requests.count
        OfflineStore.enqueue(.patch(serverId: 3, fields: ["name": "只传这一条"]))
        await SyncEngine.synchronize(manual: true)
        let changes = Array(TestFixture.requests.dropFirst(beforePush))
        report(changes.map { $0.httpMethod ?? "" } == ["GET","PATCH","GET"]
               && changes[1].url?.path == "/api/foods/3"
               && TestFixture.receivedRows == rows + 2 && SyncEngine.progress.uploaded == 1
               && OfflineStore.record(id: 3)?["name"] as? String == "只传这一条",
               "单条离线修改只推一次，确认时只拉回一条")
        let checkpoint = FoodChanges.savedCursor()?.1
        for i in 0..<60 { TestFixture.foods[i]["brand_name"] = "批量更新" }
        var calls = 0
        FixtureProtocol.handler = { request in
            calls += 1
            if calls == 2 { return (503, ["error": "第二页失败"]) }
            return try TestFixture.respond(request)
        }
        await SyncEngine.automatic()
        report(SyncEngine.progress.failure != nil && FoodChanges.savedCursor()?.1 == checkpoint
               && OfflineStore.record(id: 3)?["brand_name"] as? String != "批量更新",
               "增量中途失败不提前写缓存或推进游标")
        FixtureProtocol.handler = TestFixture.respond
        await SyncEngine.automatic()
        report(SyncEngine.progress.downloaded == 60 && OfflineStore.record(id: 3)?["brand_name"] as? String == "批量更新",
               "中断后从原游标继续获得全部变更")
        var local = OfflineStore.record(id: 3)!
        local["name"] = "本地编辑"
        OfflineStore.upsertRecord(local)
        OfflineStore.enqueue(.patch(serverId: 3, fields: ["name": "本地编辑"]))
        TestFixture.foods[1]["name"] = "远端编辑"
        await SyncEngine.automatic()
        let beforeConflictCheck = TestFixture.receivedRows
        await SyncEngine.automatic()
        report(TestFixture.receivedRows == beforeConflictCheck, "未解决冲突保存在本机，无需反复下载")
        let conflicts = SyncDiff.compute().conflicts
        report(conflicts.map(\.id) == [3] && OfflineStore.pendingCount() == 1
               && OfflineStore.record(id: 3)?["name"] as? String == "本地编辑",
               "连续增量同步不能绕过双端冲突")
        if let conflict = conflicts.first { SyncDiff.resolve(conflict, choice: .remote) }
        await SyncEngine.automatic()
        report(SyncDiff.compute().conflicts.isEmpty && OfflineStore.pendingCount() == 0
               && OfflineStore.record(id: 3)?["name"] as? String == "远端编辑",
               "解决冲突后可继续推进游标")
        TestFixture.install()
        await SyncEngine.automatic()
        report(SyncEngine.progress.failure == nil && OfflineStore.cachedRecords().count == 80
               && TestFixture.requests.first?.url?.query?.contains("epoch=") == true
               && TestFixture.requests.count == 3, "服务端明确重置后自动重建基线")
    }
}
#endif
