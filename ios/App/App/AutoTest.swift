import UIKit
import ImageIO

enum AutoTest {
    #if DEBUG
    static let enabled = ProcessInfo.processInfo.arguments.contains("-autoTest")
    #else
    static let enabled = false
    #endif
    private static var started = false

    @MainActor
    static func start() {
        guard enabled, !started else { return }
        started = true
        #if DEBUG
        Task {
            let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("autotest")
            var lines: [String] = []
            var failures = 0
            func check(_ ok: Bool, _ name: String) {
                lines.append("\(ok ? "PASS" : "FAIL") \(name)")
                if !ok { failures += 1 }
            }
            do {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                try await CoreRegression.run(report: check)
                try await uiRegression(check: check)
                check(DetailViewModel.parseWorth("yes") == "yes", "worth yes")
                check(DetailViewModel.parseWorth(false) == "no", "worth Bool")
                check(DetailViewModel.parseWorth(NSNull()) == "", "worth null")
                checkMapGeometry(check)
                checkFruitCalendar(check)
            } catch { check(false, "自测异常：\(error)") }
            lines.append(failures == 0 ? "RESULT: ALL PASS" : "RESULT: FAIL")
            do {
                try lines.joined(separator: "\n").appending("\n").write(to: dir.appendingPathComponent("result.txt"), atomically: true, encoding: .utf8)
                try (failures == 0 ? "PASS" : "FAIL").write(to: dir.appendingPathComponent("done.txt"), atomically: true, encoding: .utf8)
            } catch { print("FAIL 无法写入测试结果：\(error)"); exit(1) }
            exit(failures == 0 ? 0 : 1)
        }
        #endif
    }

    #if DEBUG
    @MainActor
    private static func checkFruitCalendar(_ check: (Bool, String) -> Void) {
        let calendar = FruitCalendar()
        let fruits = calendar.fruits(for: .year)
        check(fruits.count == 39 && Set(fruits.map(\.name)).count == 39, "全年水果数量与名称唯一")
        check(calendar.month == Calendar(identifier: .gregorian).component(.month, from: Date()), "默认选择本月")
        check(calendar.counts == [9, 9, 6, 6, 12, 13, 14, 9, 11, 13, 13, 13], "各月柱状图与上市数量一致")
        calendar.choose(13)
        check(calendar.month == 1 && !calendar.fruits(for: .new).contains { $0.name == "樱桃" }, "一月不重复计算跨年上市")
        calendar.choose(0)
        check(calendar.month == 12 && calendar.fruits(for: .ending).contains { $0.name == "柿子" }, "十二月末季筛选")
        check(fruits.first { $0.name == "樱桃" }?.period == "5–7月、12–2月", "两段上市期与跨年月份")
        check(fruits.first { $0.name == "蓝莓" }?.period == "11–7月", "长跨年上市期")
        calendar.scope = .new
        calendar.choose(7)
        check(Set(calendar.results.map(\.name)) == ["哈密瓜", "龙眼", "李子"], "七月新上市水果")
        calendar.searching = true
        calendar.search = "  草莓 "
        check(calendar.results.map(\.name) == ["红颜草莓"], "搜索全年水果不受月份和筛选限制")
    }

    private static func checkMapGeometry(_ check: (Bool, String) -> Void) {
        let rings = [[CGPoint(x: 73, y: 53), CGPoint(x: 94, y: 18), CGPoint(x: 73, y: 18)],
                     [CGPoint(x: 114, y: 53), CGPoint(x: 135, y: 18), CGPoint(x: 114, y: 18)]]
        let map = FoodMapGeometry(features: [.init(name: "岛", rings: rings)])
        let square = CGSize(width: 400, height: 400)
        let wide = CGSize(width: 600, height: 300)
        let pan = CGSize(width: -150, height: -50)
        guard let path = map.paths.first?.path,
              let fit = map.viewTransform(size: square, zoom: 1, pan: .zero),
              let moved = map.viewTransform(size: wide, zoom: 2, pan: pan) else {
            check(false, "地图可计算有效视口")
            return
        }
        var starts = 0
        path.forEach { if case .move = $0 { starts += 1 } }
        check(starts == 2, "多岛地图每个环独立起笔，不连接离岛")
        let bounds = path.applying(fit).boundingRect
        let aspect: CGFloat = 62 * cos(35.5 * .pi / 180) / 35
        check(abs(bounds.width - square.width) < 0.001 && abs(bounds.height - square.width / aspect) < 0.001,
              "地图按中纬度校正经度并适配视口")
        check(abs(bounds.midX - 200) < 0.001 && abs(bounds.midY - 200) < 0.001, "地图双向居中")
        // 横屏时以高度适配。经度 115、纬度 25 在东岛，中央经线在两岛之间。
        let scaledWidth = wide.height * aspect * 2
        let east = CGPoint(x: 150 + (115.0 - 104) / 62 * scaledWidth, y: 280)
        check(map.place(at: east, transform: moved, counts: [:]) == "岛", "视口改变、缩放与平移后仍可点中岛")
        check(map.place(at: CGPoint(x: 150, y: 280), transform: moved, counts: [:]) == nil, "两岛间空白不会误选")
    }

    @MainActor
    private static func uiRegression(check: (Bool, String) -> Void) async throws {
        TestFixture.install()
        var oldRequestStarted = false
        FixtureProtocol.responseDelay = { request in
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?
                .first { $0.name == "search" }?.value
            if request.url?.path == "/api/foods", query == nil {
                Task { @MainActor in oldRequestStarted = true }
                return 1
            }
            return 0
        }
        // SwiftUI 迁移后 UI 回归走 ViewModel：慢旧搜索不阻挡、不覆盖最新搜索
        func mark(_ m: String) { print("MARK \(m)") } // 进 autotest-console.txt
        let app = AppModel.shared
        app.history.needsRefresh = false
        OfflineStore.wipeAll()
        mark("启动慢请求前")
        Task { await app.history.loadRecords(reset: true) }
        try await waitUntil { oldRequestStarted }
        mark("慢请求已开始")
        app.history.search = "80"
        var lastState = ""
        try await waitUntil {
            let state = "loaded=\(app.history.loaded) count=\(app.history.recordIDs.count) loading=\(app.history.loading) search=\(app.history.search)"
            if state != lastState { print("MARK poll \(state)"); lastState = state }
            return app.history.loaded && app.history.recordIDs == [80]
        }
        check(app.history.recordIDs == [80] && !app.history.loading, "慢旧搜索不阻挡、不覆盖最新搜索")
        FixtureProtocol.responseDelay = { _ in 0 }
        let submitted = HistoryViewModel()
        let start = TestFixture.requests.count
        submitted.search = "测试记录 79"
        submitted.submitSearch()
        try await waitUntil { submitted.loaded && !submitted.loading }
        try await Task.sleep(for: .milliseconds(550))
        let searches = TestFixture.requests.dropFirst(start).filter { $0.url?.path == "/api/foods" }
        check(searches.count == 1 && submitted.recordIDs.starts(with: [79, 80]), "回车只发一次请求，全匹配排在部分匹配前")
        submitted.search += " 　"
        check(!submitted.loading && submitted.recordIDs.starts(with: [79, 80]), "输入分隔空格保留当前结果")
        submitted.search = "鸡蛋　 记录  78"
        submitted.submitSearch()
        try await waitUntil { !submitted.loading }
        check(submitted.recordIDs.starts(with: [78, 75]), "跨原料与名称命中三个词的记录排在命中两个词的记录前")
        submitted.search = ""
        try await waitUntil { !submitted.loading }
        check(submitted.recordIDs.count == 10 && submitted.page == 1, "清空搜索恢复第一页")
        await submitted.loadRecords(reset: false)
        check(Set(submitted.recordIDs).count == 20 && submitted.page == 2, "下一页追加且身份唯一")
        mark("搜索断言后")
        // 图片加载：无图路径返回 nil
        let img = await RemoteImageModel.shared.load(nil)
        check(img == nil, "无图路径不产出图片")
        mark("图片断言后")
        // 详情 VM：填充与表单往返
        app.detail.open(recordId: 80)
        OfflineStore.flushIO()
        await app.detail.loadAll()
        check(app.detail.loaded && app.detail.name == "测试记录 80", "详情按 id 加载记录")
        check(app.detail.freshness == "日清", "详情加载新鲜度选项")
        check(DetailViewModel.prevRecordLabel(["2026-11-01", "2026-11-03"]) == "上次记录：2026-11-01", "上次记录标签")
        mark("详情断言后")
        try await modelRegression(check: check)
        TestFixture.install()
    }

    @MainActor
    private static func modelRegression(check: (Bool, String) -> Void) async throws {
        TestFixture.install()
        OfflineStore.wipeAll()
        _ = try await API.updateFoodDetails(80, fields: ["comment": ["A", "B", "C"]])
        let detail = DetailViewModel()
        detail.open(recordId: 80)
        await detail.loadAll()
        let requestsBefore = TestFixture.requests.count
        do {
            try await OwnerSession.login(phone: "123", code: nil)
            check(false, "无效手机号不应发送")
        } catch { check(TestFixture.requests.count == requestsBefore, "无效手机号不调用短信服务") }
        do {
            try await OwnerSession.login(phone: "13900000000", code: "000000")
            check(false, "过期验证码不能解锁")
        } catch {
            check((error as? APIError)?.statusCode == 401 && TestFixture.requests.last?.url?.path == "/auth/verify",
                  "模拟机主验证码失效不会进入已登录态")
        }
        check(detail.comments == ["A", "B", "C"], "详情加载评论与草稿一致")
        check(!detail.hasUnsavedChanges, "刚加载的详情没有未保存修改")
        detail.editComment(1)
        detail.deleteComment(0)
        check(detail.editingCommentIndex == 0, "删除前一条评论后编辑索引同步")
        detail.commentInput = "B编辑"
        check(detail.hasUnsavedChanges, "编辑中的评论触发切换提醒")
        detail.editComment(1)
        check(detail.commentInput == "B编辑", "切换编辑目标不能覆盖未保存评论")
        detail.saveDetail()
        try await waitUntil { !detail.saving }
        check(!detail.hasUnsavedChanges, "保存后重置切换提醒")
        check(TestFixture.lastPatchKeys == ["comment"], "只编辑评论时仅上传评论字段")
        let requestCount = TestFixture.requests.count
        detail.saveDetail()
        try await waitUntil { !detail.saving }
        check(TestFixture.requests.count == requestCount, "当天无变化再次保存不上传")
        var saved = try await API.getFoodById(80)
        check(saved["comment"] as? [String] == ["B编辑", "C"], "编辑评论保存覆盖原条目")
        detail.commentInput = "追加"
        detail.saveDetail()
        try await waitUntil { !detail.saving }
        saved = try await API.getFoodById(80)
        check(saved["comment"] as? [String] == ["B编辑", "C", "追加"], "连续保存不恢复旧草稿")
        detail.editComment(0)
        detail.deleteComment(0)
        check(detail.editingCommentIndex == nil && detail.commentInput.isEmpty, "删除正在编辑的评论清空输入态")
        detail.freshness = "长保"
        detail.saveDetail()
        try await waitUntil { !detail.saving }
        saved = try await API.getFoodById(80)
        check(saved["freshness"] as? String == "长保", "表单保存新鲜度")
        detail.freshness = ""
        detail.saveDetail()
        try await waitUntil { !detail.saving }
        saved = try await API.getFoodById(80)
        check(saved["freshness"] as? String == "", "再次保存可清空非必填新鲜度")
        // 新字段往返：营养标记多选/克重/同伴
        detail.nutritionFlags = ["高糖", "高蛋白"]
        detail.weightG = "150"
        detail.companions = "老婆、老张"
        detail.saveDetail()
        try await waitUntil { !detail.saving }
        saved = try await API.getFoodById(80)
        check((saved["nutrition_flags"] as? [String]) == ["高糖", "高蛋白"], "表单保存营养标记（按枚举序）")
        check(saved["weight_g"] as? String == "150", "表单保存克重")
        check(saved["companions"] as? String == "老婆、老张", "表单保存同伴")
        detail.weightG = "abc"
        detail.saveDetail()
        check(detail.toast == "克重无效" && !detail.saving, "克重非数字拦截不发起保存")
        detail.nutritionFlags = []
        detail.weightG = ""
        detail.companions = ""
        detail.saveDetail()
        try await waitUntil { !detail.saving }
        saved = try await API.getFoodById(80)
        check((saved["nutrition_flags"] as? [Any])?.isEmpty == true && saved["weight_g"] as? String == ""
              && saved["companions"] as? String == "", "再次保存可清空非必填新字段")

        detail.weightG = "NaN"
        detail.saveDetail()
        check(detail.toast == "克重无效" && !detail.saving, "拒绝非有限克重")
        detail.weightG = ""
        detail.ingredientSearch = "盐"
        detail.ingredientAmount = "101"
        let ingredientCount = detail.ingredients.count
        detail.confirmIngredient()
        check(detail.ingredients.count == ingredientCount, "拒绝超出百分比的原料含量")
        var didLeave = false
        detail.saveDetail { didLeave = true }
        check(!didLeave && !detail.saving && detail.page == .ingredients && detail.validationIssue?.field == .amount,
              "保存并切换先定位原料含量错误")
        detail.ingredientSearch = ""
        check(detail.validationIssue?.field == .ingredient, "只填百分比时提醒填写原料名称")
        detail.ingredientSearch = "海盐"
        detail.ingredientAmount = "0.5"
        detail.priceDisc = "-3"
        detail.saveDetail { didLeave = true }
        check(!didLeave && detail.page == .basic && detail.validationIssue?.field == .discount,
              "跨区校验定位折扣价，保留原料")
        detail.priceDisc = "9,8"
        detail.commentInput = "新评论"
        detail.saveDetail { didLeave = !detail.saving && !detail.hasUnsavedChanges }
        try await waitUntil { !detail.saving }
        let combined = try await API.getFoodById(80)
        let lastIngredient = (combined["ingredients"] as? [[String: Any]])?.last
        check(didLeave && lastIngredient?["name"] as? String == "海盐" && lastIngredient?["amount"] as? Double == 0.5
              && (combined["comment"] as? [String])?.last == "新评论" && detail.priceDisc == "9.8",
              "保存并切换提交未点加号的原料和评论，兼容逗号小数")
        detail.ingredientSearch = "海盐"
        detail.ingredientAmount = "2"
        detail.confirmIngredient()
        check(detail.ingredients.count == ingredientCount + 1 && detail.ingredientSearch.isEmpty
              && detail.ingredientAmount.isEmpty, "重复原料仅更新含量并清空输入")
        check(!TestFixture.requests.contains { $0.url?.path == "/api/categories" }, "打开详情不请求旧类别目录")
        didLeave = false
        FixtureProtocol.handler = { _ in (400, ["error": "保存失败"]) }
        detail.saveDetail { didLeave = true }
        try await waitUntil { !detail.saving }
        check(!didLeave && detail.hasUnsavedChanges && detail.toast == "保存失败", "保存失败留下草稿并阻止离开")
        FixtureProtocol.handler = TestFixture.respond
        let image = await RemoteImageModel.shared.load(API.imageUrl("myfood/regression.png"))
        check(image != nil, "图片通过 fixture 会话加载和解码")
        let ocr = OCRViewModel(image: UIImage())
        await ocr.recognize()
        check(!ocr.recognized && ocr.text.isEmpty, "OCR 空图可正常结束")
        let size = CGSize(width: 600, height: 200)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let mirrored = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            context.cgContext.translateBy(x: size.width, y: 0)
            context.cgContext.scaleBy(x: -1, y: 1)
            ("美食日记" as NSString).draw(at: CGPoint(x: 30, y: 30), withAttributes: [
                .font: UIFont.boldSystemFont(ofSize: 96), .foregroundColor: UIColor.black
            ])
        }
        if let pixels = mirrored.cgImage {
            let photo = UIImage(cgImage: pixels, scale: 1, orientation: .upMirrored)
            let mirroredOCR = OCRViewModel(image: photo)
            await mirroredOCR.recognize()
            check(mirroredOCR.text.contains("美食"), "OCR 按镜像照片的方向识别文字")
        } else {
            check(false, "OCR 镜像测试图可读取")
        }
        ocr.text = "美食日记\n泡芙"
        ocr.selectionText = "泡芙"
        check(ocr.text == "美食日记\n泡芙", "OCR 全文按行保存供文本块展示")

        var appliedName = "", appliedBrand = "", appliedIngredient = ""
        ocr.onApplyName = { appliedName = $0 }
        ocr.onApplyBrand = { appliedBrand = $0 }
        ocr.onApplyIngredient = { appliedIngredient = $0 }
        ocr.target = 0
        ocr.applySelection(ocr.selectionText)
        check(appliedName == "泡芙" && appliedBrand.isEmpty && appliedIngredient.isEmpty, "选区填入产品名")
        ocr.target = 1
        ocr.applySelection("  某某牌  ")
        check(appliedBrand == "某某牌", "选区填入品牌（去空白）")
        ocr.target = 2
        ocr.selectionText = "奶油"
        ocr.applySelection(ocr.selectionText)
        check(ocr.selectionText.isEmpty, "OCR 填入后消费选区，不重复追加")
        check(appliedIngredient == "奶油", "选区填入原料")
        ocr.applySelection("   ")
        check(appliedIngredient == "奶油", "空选区不触发回调")
        ocr.clearSelection()
        check(ocr.selectionText.isEmpty, "清空选区")

        let decorated = RecordDecorator.decorate(["flavors": [["name": "酸", "level": 40], ["name": "辣", "level": 97], ["name": "甜", "level": 50]]])
        check(decorated.flavorLabels == ["太辣", "微酸"], "味道标签按分数降序（97 太辣在 40 微酸前），50 默认不显示")

        let legacy: [Any] = ["鲜奶", ["name": "糖", "amount": 0.5] as [String: Any]]
        _ = try await API.updateFoodDetails(79, fields: ["ingredients": legacy, "categories": ["面点", "甜品"]])
        let olderRecord = DetailViewModel()
        olderRecord.open(recordId: 79)
        await olderRecord.loadAll()
        olderRecord.commentInput = "只改评论"
        olderRecord.saveDetail()
        try await waitUntil { !olderRecord.saving }
        let readBack = try await API.getFoodById(79)
        check(SyncDiff.jsonEqual(readBack["ingredients"] ?? NSNull(), legacy)
              && readBack["categories"] as? [String] == ["面点", "甜品"], "只改评论保留旧原料和多类别")
        let legacyCard = RecordDecorator.decorate(["ingredients": legacy])
        check(legacyCard.ingredientLabels == ["鲜奶", "糖(0.5%)"], "混合格式原料与小数含量不丢失")
        check(FoodOrigin.china.count == 34 && FoodOrigin.world.count == 234 && FoodOrigin.world.contains("法国"), "省份与国家来自实际地图")
        check(FoodOrigin.group(" 中国 · 福建省泉州市 ") == "福建" && FoodOrigin.group("福州") == "福建"
              && FoodOrigin.group("厦门市思明区") == "福建", "省名、全称和城市归并到同一省")
        check(FoodOrigin.group("内蒙古自治区呼和浩特市") == "内蒙古" && FoodOrigin.group("中国香港") == "香港"
              && FoodOrigin.group("北京市") == "北京", "直辖市、自治区和特别行政区可识别")
        check(FoodOrigin.group("白俄罗斯") == "白俄罗斯" && FoodOrigin.group("France") == "法国"
              && FoodOrigin.group("United Kingdom") == "英国", "欧洲中英文产地与相近国名匹配")
        check(FoodOrigin.group("印度尼西亚巴厘岛") == "印度尼西亚" && FoodOrigin.group("尼日利亚拉各斯") == "尼日利亚"
              && FoodOrigin.group("新加坡") == "新加坡", "相似国名前缀按最长匹配")
        check(FoodOrigin.group("United States, California") == "美国" && FoodOrigin.group("USA") == "美国"
              && FoodOrigin.group("New Zealand") == "新西兰" && FoodOrigin.group("BR") == "巴西"
              && FoodOrigin.group("韩国首尔") == "韩国" && FoodOrigin.group("南非") == "南非", "跨洲原产地别名和代码")
        check(FoodOrigin.world.allSatisfy { FoodOrigin.group($0) == $0 }, "世界地图选择器与识别结果一致")
        let origins = FoodMapViewModel()
        origins.group([
            ["id": 4, "origin_country": "福建省", "name": "茉莉花茶", "categories": ["四川火锅"]],
            ["id": 3, "origin_country": "厦门", "name": "凤梨酥"],
            ["id": 2, "origin_country": "法国"],
            ["id": 1, "origin_country": "日本"],
            ["id": -1, "categories": ["北京烤鸭"], "image_metadata": ["latitude": 31.2]]
        ])
        check(origins.china.places == ["福建"] && origins.byOrigin["福建"]?.map(\.id) == [4,3],
              "省份只显示实际记录，忽略历史类别和照片定位")
        check(Set(origins.world.places) == ["中国", "法国", "日本"] && origins.world.count == 4
              && origins.world.records["中国"]?.map(\.id) == [4,3], "世界地图按国家汇总省市，不重复计数")
        check(origins.byOrigin["日本"]?.count == 1 && origins.byOrigin[FoodOrigin.missing]?.first?.id == -1,
              "未填产地记录仍然保留")
        origins.group([["id": 4, "origin_country": "中国"], ["id": 3, "origin_country": "台湾"],
                       ["id": 2, "origin_country": "未知产地"], ["id": 1, "origin_country": "中国香港"]])
        check(origins.world.places == ["中国"] && origins.world.count == 3 && origins.china.count == 3
              && origins.china.records["中国"]?.count == 1 && origins.byOrigin["未知产地"]?.first?.id == 2, "保留未分省和无法识别的产地")
        check(OriginScope.world.route(for: "中国") == .china && OriginScope.world.route(for: "巴西") == .place("巴西")
              && OriginScope.china.route(for: "中国") == .place("中国"), "从世界地图进入中国或直接查看各地食物")
        let earth = FoodMapGeometry.world
        if let matrix = earth.viewTransform(size: CGSize(width: 375, height: 195), zoom: 2, pan: CGSize(width: 8, height: -9)),
           let singapore = earth.mainBounds.first(where: { $0.name == "新加坡" })?.bounds {
            let marker = CGPoint(x: singapore.midX, y: singapore.midY).applying(matrix)
            check(earth.place(at: marker, transform: matrix, counts: ["新加坡": 2]) == "新加坡", "缩放平移后仍可点选微型产地")
        } else { check(false, "世界地图几何数据可用") }
        origins.group([["id": 4, "origin_country": "杭州"]])
        check(origins.byOrigin["福建"] == nil && origins.byOrigin["浙江"]?.first?.id == 4, "编辑产地后移出旧地区")
        let geometry = FoodMapViewport()
        let phoneMapSize = CGSize(width: 390, height: 660)
        geometry.layout(size: phoneMapSize, geometry: earth, focus: "中国", world: true)
        let focusedZoom = geometry.zoom
        let focusedOffset = geometry.panOffset
        if let fillTransform = earth.viewTransform(size: phoneMapSize, zoom: focusedZoom, pan: focusedOffset),
           let chinaCenter = earth.anchors["中国"] {
            let center = chinaCenter.applying(fillTransform)
            check(earth.extent.height * fillTransform.d >= phoneMapSize.height &&
                  CGRect(origin: .zero, size: phoneMapSize).contains(center), "竖屏初始地图铺满并显示主要产地")
            check(earth.place(at: center, transform: fillTransform, counts: [:]) == "中国", "放大后点选聚焦位置命中中国")
        } else { check(false, "世界地图可聚焦") }
        let mapSurface = FoodMapSurface(scope: .world, viewport: geometry)
        mapSurface.frame = CGRect(origin: .zero, size: phoneMapSize)
        mapSurface.setNeedsLayout()
        mapSurface.layoutIfNeeded()
        let mapCenter = CGPoint(x: 195, y: 330)
        if let nativeScroll = mapSurface.subviews.compactMap({ $0 as? UIScrollView }).first,
           let initialMapTransform = mapSurface.mapTransform {
            check(nativeScroll.pinchGestureRecognizer != nil && nativeScroll.maximumZoomScale > nativeScroll.zoomScale,
                  "地图启用原生捏合、拖动和惯性滚动")
            check(abs(initialMapTransform.ty - (330 + focusedOffset.height)) < 2,
                  "原生地图保留初始聚焦位置")
            let features = nativeScroll.gestureRecognizers?.compactMap { $0 as? UITapGestureRecognizer } ?? []
            check(features.contains { $0.numberOfTouchesRequired == 1 && $0.numberOfTapsRequired == 2 } &&
                  features.contains { $0.numberOfTouchesRequired == 2 && $0.numberOfTapsRequired == 1 },
                  "单指双击和双指轻点可代替缩放按钮")
            #if DEBUG
            let mountedTiles = mapSurface.renderedTiles
            check(mountedTiles != nil && mountedTiles?.superlayer?.superlayer === nativeScroll.layer,
                  "地图高清瓦片随原生滚动内容移动")
            #endif
            let oldX = nativeScroll.contentOffset.x
            nativeScroll.setContentOffset(CGPoint(x: oldX - 40, y: nativeScroll.contentOffset.y), animated: false)
            check(abs((mapSurface.mapTransform?.tx ?? 0) - initialMapTransform.tx - 40) < 1,
                  "地图拖动后绘制与点选共用滚动坐标")
            let tapPoint = CGPoint(x: 155, y: 315)
            if let beforeZoom = mapSurface.mapTransform {
                let clicked = tapPoint.applying(beforeZoom.inverted())
                mapSurface.zoom(by: 2, at: tapPoint, animated: false)
                if let zoomed = mapSurface.mapTransform {
                    let afterZoom = clicked.applying(zoomed)
                    check(abs(zoomed.a / beforeZoom.a - 2) < 0.02 && abs(afterZoom.x - mapCenter.x) < 2,
                          "地图双击以触点放大")
                } else { check(false, "放大后地图视口可用") }
            }
            #if DEBUG
            check(mountedTiles === mapSurface.renderedTiles, "平移与缩放复用地图瓦片层")
            let sampleCounts = OriginSummary(["中国": [DecoratedRecord(record: ["id": 1])]])
            mapSurface.update(summary: sampleCounts) { _ in }
            let updatedTiles = mapSurface.renderedTiles
            mapSurface.update(summary: sampleCounts) { _ in }
            check(updatedTiles !== mountedTiles && updatedTiles === mapSurface.renderedTiles,
                  "产地数量改变才更新瓦片，相同统计复用缓存")
            #endif
            mapSurface.showAll(animated: false)
            check(abs(nativeScroll.zoomScale - 1) < 0.01 && abs((mapSurface.mapTransform?.ty ?? 0) - 330) < 2,
                  "地图缩回全图后居中")
        } else { check(false, "地图原生滚动容器可用") }
        geometry.remember(zoom: 2.4, offset: CGSize(width: 10000, height: 10000))
        check(geometry.panOffset.width < 300 && geometry.panOffset.height == 0, "地图返回时不保留越界回弹偏移")
        geometry.remember(zoom: 1, offset: .zero)
        let domesticCamera = FoodMapViewport()
        domesticCamera.layout(size: phoneMapSize, geometry: .china, focus: "福建", world: false)
        check(domesticCamera.zoom > 2 && geometry.zoom == 1, "分省地图独立放大，不改变世界地图视口")
        FixtureProtocol.handler = { _ in (400, ["error": "详情不可用"]) }
        let unavailable = DetailViewModel()
        unavailable.open(recordId: 80)
        await unavailable.loadAll()
        check(!unavailable.loaded && unavailable.loadError == "详情不可用", "详情错误提供重试状态")
        FixtureProtocol.handler = TestFixture.respond
        await unavailable.loadAll()
        check(unavailable.loaded && unavailable.loadError == nil, "详情重试可以恢复")
        var local = saved
        local["id"] = -1
        local["client_key"] = "local-detail"
        OfflineStore.upsertRecord(local)
        OfflineStore.enqueue(.create(record: local, clientKey: "local-detail", localId: -1, localImage: nil))
        detail.open(recordId: -1)
        let before = TestFixture.requests.count
        await detail.loadAll()
        check(detail.loaded && detail.recordId == -1 && TestFixture.requests.count == before, "本地新档不请求负数服务端 ID")
        detail.originCountry = "福建省福州市"
        detail.saveDetail()
        try await waitUntil { !detail.saving }
        let localMap = FoodMapViewModel()
        await localMap.rebuild()
        check(TestFixture.requests.count == before && OfflineStore.pendingMutations().last?.clientKey == "local-detail"
              && localMap.byOrigin["福建"]?.first?.id == -1, "离线原产地立即上图并绑定创建键")
        detail.deleteCurrent()
        check(OfflineStore.record(id: -1) == nil && OfflineStore.pendingCount() == 0, "本地新档直接撤销创建并删除")

        if let image {
            FixtureProtocol.handler = { request in
                let response = try TestFixture.respond(request)
                if request.url?.path == "/api/foods", request.httpMethod == "POST" {
                    throw URLError(.networkConnectionLost)
                }
                return response
            }
            let history = HistoryViewModel()
            let raw = NSMutableData()
            guard let source = image.cgImage,
                  let destination = CGImageDestinationCreateWithData(raw, "public.jpeg" as CFString, 1, nil) else {
                throw APIError(message: "无法创建定位测试图片")
            }
            let gps: [String: Any] = [
                kCGImagePropertyGPSLatitude as String: 31.25, kCGImagePropertyGPSLatitudeRef as String: "S",
                kCGImagePropertyGPSLongitude as String: 121.5, kCGImagePropertyGPSLongitudeRef as String: "E"
            ]
            let properties = [kCGImagePropertyGPSDictionary as String: gps]
            CGImageDestinationAddImage(destination, source, properties as CFDictionary)
            guard CGImageDestinationFinalize(destination), let photoLocation = LocationOnce.embedded(in: raw as Data) else {
                throw APIError(message: "未读取相册原图的 GPS 信息")
            }
            history.quickAdd(image: image, location: photoLocation)
            try await waitUntil(timeout: 20) { history.smokeAddState != "running" }
            let photoMeta = TestFixture.foods.last?["image_metadata"] as? [String: Any]
            check(photoMeta?["latitude"] as? Double == -31.25 && photoMeta?["longitude"] as? Double == 121.5,
                  "图片建档保留单张照片的坐标")
            let pending = OfflineStore.pendingMutations().first
            check(history.smokeAddState == "offline-saved"
                  && pending?.clientKey == (TestFixture.foods.last?["client_key"] as? String),
                  "建档响应丢失后离线补传保留原 client_key")
            FixtureProtocol.handler = TestFixture.respond
            try await SyncEngine.drain()
            check(TestFixture.foods.count == 81 && OfflineStore.pendingCount() == 0, "补传幂等创建不生成重复记录")
        }

        // 5xx：服务端故障与断网同策略——读回落缓存、写入队待重试（手动同步仍原样报告）
        FixtureProtocol.handler = { _ in (500, ["error": "服务端拒绝"]) }
        let settings = SettingsViewModel()
        await settings.runManualSync()
        check(settings.syncStatus == "同步失败：服务端拒绝" && !settings.syncing, "手动同步失败保留错误状态")
        let history = HistoryViewModel()
        await history.loadRecords(reset: true)
        check(!history.records.isEmpty && history.toast == "离线数据（可能不是最新）", "5xx 读取回落本地缓存")
        unavailable.originCountry = "江西"
        unavailable.saveDetail()
        try await waitUntil { !unavailable.saving }
        check(OfflineStore.pendingCount() == 1, "原产地保存遇到 5xx 入队待重试")
        FixtureProtocol.handler = TestFixture.respond
        try await SyncEngine.drain()
        check(OfflineStore.pendingCount() == 0 && TestFixture.lastPatchKeys == ["origin_country"], "只补传原产地字段")
        // 4xx：业务错误必须原样报告，不得伪装成离线成功
        FixtureProtocol.handler = { _ in (400, ["error": "参数有误"]) }
        let history2 = HistoryViewModel()
        await history2.loadRecords(reset: true)
        check(history2.records.isEmpty && history2.toast == "参数有误", "业务失败不伪装为历史离线成功")
        unavailable.originCountry = "广东"
        unavailable.saveDetail()
        try await waitUntil { !unavailable.saving }
        check(OfflineStore.pendingCount() == 0 && unavailable.toast == "参数有误", "产地业务失败不进入离线队列")
        FixtureProtocol.handler = TestFixture.respond
    }

    @MainActor
    private static func waitUntil(timeout: TimeInterval = 10, _ condition: @escaping () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else { throw APIError(message: "UI回归等待超时") }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
    #endif
}
