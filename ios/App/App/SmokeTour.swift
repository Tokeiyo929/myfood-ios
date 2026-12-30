import UIKit

// runner 截图并回写 ack，页面就绪与截图确认均有超时断言。
// 通过 AppModel 的真实导航检查各个页面，等待其模型就绪。
enum SmokeTour {
    #if DEBUG
    static let enabled = ProcessInfo.processInfo.arguments.contains("-autoSmoke")
    #else
    static let enabled = false
    #endif
    private static var started = false
    private static let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("smoke")

    @MainActor
    static func start() {
        guard enabled, !started else { return }
        started = true
        Task {
            do {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                try await tour()
                try "RESULT: ALL PASS\n".write(to: dir.appendingPathComponent("result.txt"), atomically: true, encoding: .utf8)
                try "PASS".write(to: dir.appendingPathComponent("done.txt"), atomically: true, encoding: .utf8)
                exit(0)
            } catch {
                try? "FAIL \(error)\n".write(to: dir.appendingPathComponent("result.txt"), atomically: true, encoding: .utf8)
                try? "FAIL".write(to: dir.appendingPathComponent("done.txt"), atomically: true, encoding: .utf8)
                exit(1)
            }
        }
    }

    @MainActor
    private static func tour() async throws {
        let app = AppModel.shared
        try await Task.sleep(for: .milliseconds(700))
        try await shot("00-login")
        app.smokeUnlocked = true
        // 01 历史
        app.tab = .history
        try await waitUntil("历史加载") { app.history.loaded }
        try await shot("01-history")

        // 02 详情（二级）+ 03 OCR 面板（三级）
        guard let first = app.history.records.first else { throw APIError(message: "历史列表为空") }
        app.detail.open(recordId: first.id)
        app.historyPath = [first.id]
        try await waitUntil("详情加载") { app.detail.loaded }
        try await Task.sleep(for: .milliseconds(600))
        try await shot("02-detail")
        app.detail.showOriginPicker = true
        try await Task.sleep(for: .milliseconds(800))
        try await shot("02a-origin")
        app.detail.showOriginPicker = false
        try await Task.sleep(for: .milliseconds(600))
        app.detail.page = .taste
        app.detail.commentInput = "口感松软，甜度刚好。"
        try await Task.sleep(for: .milliseconds(400))
        try await shot("02b-taste")
        app.detail.page = .ingredients
        app.detail.nutritionFlags = ["高糖", "高蛋白"]
        app.detail.ingredientSearch = "可可粉"
        app.detail.ingredientAmount = "8.5"
        try await Task.sleep(for: .milliseconds(400))
        try await shot("02c-ingredients")
        app.detail.page = .basic
        try await Task.sleep(for: .milliseconds(400))
        app.detail.smokePresentOcr()
        try await waitUntil("OCR识别") { app.detail.ocrVM?.recognized == true }
        try await shot("03-ocr")
        app.detail.closeOcr()
        app.historyPath = []

        // 04 快速建档全流程（上传+定位兜底+提交），新记录应出现在列表最前
        app.history.smokeQuickAdd()
        try await waitUntil("记录保存") { app.history.smokeAddState == "saved" }
        try await shot("04-record")

        // 世界地图、中国省份和当地记录，验证地图可进入同一套详情编辑页面。
        app.tab = .map
        try await waitUntil("地图加载") { app.foodMap.mapReady }
        try await Task.sleep(for: .milliseconds(500))
        try await shot("05-map-world")
        #if DEBUG
        guard let surface = FoodMapSurface.smokeWorld else { throw APIError(message: "未找到已显示的世界地图") }
        let startOffset = try await surface.smokePan()
        try await Task.sleep(for: .milliseconds(500))
        try await shot("05a-map-pan")
        surface.smokeRestore(startOffset)
        #endif
        guard app.foodMap.world.records["中国"]?.count == app.foodMap.china.count,
              app.foodMap.world.records["巴西"] != nil else { throw APIError(message: "世界地图统计错误") }
        app.mapPath = [OriginScope.world.route(for: "中国")]
        try await Task.sleep(for: .milliseconds(850))
        try await shot("06-map-china")
        guard let food = app.foodMap.byOrigin["福建"]?.first else { throw APIError(message: "原产地未归并") }
        app.mapPath.append(OriginScope.china.route(for: "福建"))
        try await Task.sleep(for: .milliseconds(800))
        try await shot("07-place")
        app.mapPath.append(.food(food.id))
        try await waitUntil("地图记录详情") { app.detail.loaded && app.detail.recordId == food.id }
        guard FoodOrigin.group(app.detail.originCountry) == "福建" else { throw APIError(message: "地图详情产地不符") }
        try await Task.sleep(for: .milliseconds(600))
        try await shot("07a-map-detail")
        app.mapPath = []
        try await Task.sleep(for: .milliseconds(500))

        // 08 设置
        app.tab = .settings
        #if DEBUG
        // 故意延迟第二页，在模拟器中验证进度、停止和再次同步。
        for i in 0..<55 { TestFixture.foods[i]["brand_name"] = "同步测试" }
        guard let baseline = FoodChanges.savedCursor()?.1 else { throw APIError(message: "地图未建立同步基线") }
        FixtureProtocol.responseDelay = { request in
            guard request.url?.path == "/api/food-sync" else { return 0 }
            return request.url?.query?.hasPrefix("after=\(baseline)&") == true ? 0 : 160
        }
        SyncEngine.testTimeout = .seconds(140)
        let stalled = Task { @MainActor in await SyncEngine.synchronize(manual: true) }
        try await waitUntil("显示分页进度") { SyncEngine.progress.running && SyncEngine.progress.fraction != nil }
        try await Task.sleep(for: .milliseconds(500))
        try await shot("08a-syncing")
        SyncEngine.cancel()
        await stalled.value
        FixtureProtocol.responseDelay = { _ in 0 }
        SyncEngine.testTimeout = nil
        guard SyncEngine.progress.failure?.contains("已停止") == true else {
            throw APIError(message: "同步未停止")
        }
        try await Task.sleep(for: .milliseconds(500))
        try await shot("08b-stopped")
        #endif
        await SyncEngine.synchronize(manual: true)
        guard SyncEngine.progress.failure == nil, SyncEngine.progress.lastSuccess != nil else {
            throw APIError(message: "设置页同步未完成")
        }
        try await Task.sleep(for: .milliseconds(500))
        try await shot("08-settings")
        await SyncEngine.synchronize(manual: true)
        guard SyncEngine.progress.failure == nil, SyncEngine.progress.downloaded == 0,
              SyncEngine.progress.uploaded == 0 else { throw APIError(message: "空同步不应重复传输记录") }
        try await Task.sleep(for: .milliseconds(500))
        try await shot("08c-unchanged")

        // 09 从底部时令页查看当月，再切换七月，打开水果详情。
        app.tab = .seasonal
        try await Task.sleep(for: .milliseconds(500))
        try await shot("09-seasonal")
        app.season.choose(7)
        app.season.scope = .new
        try await Task.sleep(for: .milliseconds(400))
        try await shot("10-seasonal-starts")
        guard let fruit = app.season.results.first else { throw APIError(message: "未找到七月新上市水果") }
        app.season.selected = fruit
        try await Task.sleep(for: .milliseconds(700))
        try await shot("11-fruit-detail")
        app.season.selected = nil
    }

    @MainActor
    private static func waitUntil(_ name: String, timeout: TimeInterval = 40, condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else { throw APIError(message: "\(name)超时") }
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    @MainActor
    private static func shot(_ name: String) async throws {
        // 等布局提交后再通知外部截屏。
        await Task.yield()
        try "1".write(to: dir.appendingPathComponent("now-\(name)"), atomically: true, encoding: .utf8)
        do {
            // 冷启动的模拟器执行 simctl io 可能超过 40 秒，页面加载仍使用原超时。
            try await waitUntil("截图\(name)", timeout: 120) { FileManager.default.fileExists(atPath: dir.appendingPathComponent("ack-\(name)").path) }
        } catch {
            // 现场证据：ack 未出现时转储目录内容与探测结果
            let ackExists = FileManager.default.fileExists(atPath: dir.appendingPathComponent("ack-\(name)").path)
            let contents = (try? FileManager.default.contentsOfDirectory(atPath: dir.path))?.sorted().joined(separator: ",") ?? "unreadable"
            print("[smoke] ack 超时 \(name) ackExists=\(ackExists) dir=[\(contents)]")
            throw error
        }
    }
}
