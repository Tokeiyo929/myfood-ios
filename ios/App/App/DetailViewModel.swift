import SwiftUI
import PhotosUI

@MainActor
@Observable
final class DetailViewModel {
    var recordId = 0
    var loaded = false
    var toast: String?
    var saving = false
    var loadError: String?
    private var imageTarget: Int?
    private var loadGeneration = 0

    enum Page: String, CaseIterable {
        case basic = "基本信息", taste = "口味评论", ingredients = "原料营养"
    }

    enum Field: Hashable {
        case name, brand, original, discount, weight, origin, manufacturer, companions
        case preference, comment, ingredient, amount

        var page: Page {
            switch self {
            case .comment: return .taste
            case .ingredient, .amount: return .ingredients
            default: return .basic
            }
        }
    }

    var page: Page = .basic
    var showCategoryPicker = false

    // 表单态
    var name = ""
    var brandName = ""
    var originCountry = ""
    var manufacturer = ""
    var priceOrig = ""
    var priceDisc = ""
    var currentRepurchase = 0
    var prevRecordLabel = ""
    var worthIt = "" // "" / "yes" / "no"
    var freshness = "" // FoodFreshness.rawValue / ""（未选择）
    var nutritionFlags: Set<String> = [] // NutritionFlag.rawValue 集合（多选）
    var weightG = ""
    var companions = ""
    var selectedCategory = ""
    var ingredients: [[String: Any]] = []
    var ingredientSearch = ""
    var ingredientAmount = ""
    var comments: [String] { draft.comments }
    var editingCommentIndex: Int? { draft.editingIndex }
    var commentInput = ""
    var flavorLevels: [String: Int] = [:]
    var currentPref: (value: String, label: String, face: String, level: Int)?
    var recording = false

    // 横条
    var stripRecords: [[String: Any]] = []
    var allCategories: [String] = []

    // 相册/相机/OCR
    var showingPhotoPicker = false
    var showingCamera = false
    var pickedItem: PhotosPickerItem?
    var cameraMode: CameraMode = .replace
    var ocrVM: OCRViewModel?
    var ocrPresented: Bool {
        get { ocrVM != nil }
        set { if !newValue { ocrVM = nil } }
    }

    enum CameraMode { case replace, ocr }

    private var voiceBase = ""
    let voice = VoiceManager()
    private var draft = CommentDraft()
    private var savedForm: [String: Any] = [:]

    // 与最近一次保存的表单逐项比较，恢复原值后允许直接返回。
    private var formValues: [String: Any] {
        [
            "name": name, "brand": brandName, "origin": originCountry, "manufacturer": manufacturer,
            "price": [priceOrig, priceDisc], "worth": worthIt, "freshness": freshness,
            "flags": nutritionFlags.sorted(), "weight": weightG, "companions": companions,
            "category": selectedCategory, "ingredients": ingredients, "comments": comments,
            "flavors": flavorLevels, "preference": currentPref?.value ?? "",
        ]
    }

    var hasUnsavedChanges: Bool {
        guard loaded else { return false }
        return hasCommentChanges || !ingredientSearch.isEmpty || !ingredientAmount.isEmpty
            || !SyncDiff.recordEqual(savedForm, formValues)
    }

    func open(recordId: Int) {
        guard self.recordId != recordId || !loaded else { return }
        voice.cancel()
        self.recordId = recordId
        loaded = false
        loadError = nil
        stripRecords = []
    }

    init() {
        voice.onText = { [weak self] text in
            guard let self else { return }
            commentInput = voiceBase + text
        }
        voice.onFail = { [weak self] msg in
            guard let self else { return }
            recording = false
            toast = msg
        }
        voice.onRecordingChange = { [weak self] rec in self?.recording = rec }
    }

    // MARK: - 数据

    func loadAll() async {
        loadGeneration += 1
        let generation = loadGeneration
        loadError = nil
        let id = recordId
        var strip: [[String: Any]] = []
        var cats: [[String: Any]] = []
        do {
            let config = try await AppConfig.load()
            if id < 0 {
                strip = OfflineStore.cachedRecords().filter { OfflineStore.isToday($0) || $0["id"] as? Int == id }
                cats = OfflineStore.cachedCategories()
            } else {
                // 三路并行:原实现串行 3 个请求,冷启动下叠加成详情页"加载很久"
                async let stripTask = API.getAllFoods(limit: config.maxPageSize, today: true)
                async let currentTask = API.getFoodById(id)
                async let catsTask = API.getCategories()
                strip = try await stripTask
                let current = try await currentTask
                let result = try await catsTask
                guard generation == loadGeneration, id == recordId, !Task.isCancelled else { return }
                if let index = strip.firstIndex(where: { ($0["id"] as? Int) == id }) {
                    strip[index] = current
                } else {
                    strip.insert(current, at: 0)
                }
                strip = OfflineStore.mergeRecords(strip)
                cats = result["items"] as! [[String: Any]]
                OfflineStore.saveCategories(cats)
            }
        } catch {
            guard generation == loadGeneration, id == recordId, !Task.isCancelled else { return }
            guard isNetworkError(error) else { loadError = error.localizedDescription; return }
            strip = OfflineStore.cachedRecords().filter { OfflineStore.isToday($0) || $0["id"] as? Int == id }
            cats = OfflineStore.cachedCategories()
        }
        guard generation == loadGeneration, id == recordId, !Task.isCancelled else { return }
        guard let record = strip.first(where: { $0["id"] as? Int == id }) else { loadError = "未找到记录"; return }
        stripRecords = strip
        allCategories = cats.compactMap { $0["name"] as? String }
        fill(record)
        loaded = true
    }

    private func fill(_ f: [String: Any]) {
        name = f["name"] as? String ?? ""
        brandName = f["brand_name"] as? String ?? ""
        originCountry = f["origin_country"] as? String ?? ""
        manufacturer = f["manufacturer"] as? String ?? ""
        let price = f["price"] as? [Any?]
        priceOrig = (price?.count ?? 0) > 0 ? num(price?[0]) : ""
        priceDisc = (price?.count ?? 0) > 1 ? num(price?[1]) : ""
        currentRepurchase = f["repurchase"] as? Int ?? 0
        prevRecordLabel = Self.prevRecordLabel(f["modify_at"] as? [String])
        worthIt = Self.parseWorth(f["worth_it"])
        freshness = FoodFreshness.normalize(f["freshness"])
        nutritionFlags = Set(NutritionFlag.normalizeList(f["nutrition_flags"]))
        weightG = f["weight_g"] as? String ?? ""
        companions = f["companions"] as? String ?? ""
        selectedCategory = (f["categories"] as? [String])?.first ?? ""
        ingredients = DecoratedRecord.ingredients(from: f["ingredients"])
        draft = CommentDraft(comments: f["comment"] as? [String] ?? [])
        commentInput = ""
        ingredientSearch = ""
        ingredientAmount = ""
        if let c = AppConfig.shared {
            flavorLevels = [:]
            c.flavors.forEach { flavorLevels[$0] = c.flavorScale["default"]! }
            if let fl = f["flavors"] as? [[String: Any]] {
                fl.forEach { fv in
                    if let name = fv["name"] as? String, let lv = fv["level"] as? Int { flavorLevels[name] = lv }
                }
            }
            let prefVal = f["preference"] as? String
            currentPref = c.preferences.first { $0.value == prefVal }
            if currentPref == nil { toast = "偏好值无效，请重新选择" }
        }
        savedForm = formValues
    }

    private func num(_ v: Any?) -> String {
        if let value = v as? String { return value }
        guard let n = v as? NSNumber else { return "" }
        // 价格至多两位小数：抹掉二进制浮点长尾（9.79 可能显示成 9.7899999999999991）
        let rounded = (n.doubleValue * 100).rounded() / 100
        let s = String(format: "%.2f", rounded)
        if s.hasSuffix(".00") { return String(s.dropLast(3)) }
        if s.hasSuffix("0") { return String(s.dropLast(1)) }
        return s
    }

    // 可测：worker 存的是 "yes"/"no" 字符串，兼容历史 bool/NSNumber
    static func parseWorth(_ v: Any?) -> String {
        if let s = v as? String { return s == "yes" || s == "true" ? "yes" : s == "no" || s == "false" ? "no" : "" }
        if let b = v as? Bool { return b ? "yes" : "no" }
        if let n = v as? NSNumber { return n.boolValue ? "yes" : "no" }
        return ""
    }

    static func prevRecordLabel(_ modifyAt: [String]?) -> String {
        guard let m = modifyAt, m.count >= 2 else { return "" }
        let base = m[m.count - 2]
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        guard let d = f.date(from: base) else { return base }
        let cal = Calendar.current
        let diff = cal.dateComponents([.day], from: cal.startOfDay(for: d), to: cal.startOfDay(for: Date())).day ?? 0
        if diff == 1 { return "上次记录：\(base) (昨天)" }
        if diff == 2 { return "上次记录：\(base) (前天)" }
        return "上次记录：\(base)"
    }

    // MARK: - 横条切换 / 类别 / 原料

    func selectRecord(_ id: Int) {
        guard !saving, id != recordId, let record = stripRecords.first(where: { $0["id"] as? Int == id }) else { return }
        voice.cancel()
        recordId = id
        fill(record)
    }

    func matchingCategories(_ query: String) -> [String] {
        let key = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return key.isEmpty ? allCategories : allCategories.filter { $0.localizedCaseInsensitiveContains(key) }
    }

    var ingredientPreview: (name: String, amount: String)? {
        let n = ingredientSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty else { return nil }
        return (n, ingredientAmount)
    }

    private func numericText(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: ".")
            .replacingOccurrences(of: "，", with: ".")
    }

    typealias Issue = (field: Field, message: String)

    var ingredientIssue: Issue? {
        let raw = numericText(ingredientAmount)
        guard !raw.isEmpty else { return nil }
        guard ingredientPreview != nil else { return (.ingredient, "请填写原料名称") }
        guard let amount = Double(raw), amount.isFinite, (0...100).contains(amount) else {
            return (.amount, "原料含量应在 0% 到 100% 之间")
        }
        return nil
    }

    var validationIssue: Issue? {
        for (field, text, message) in [(Field.original, priceOrig, "原价无效"),
                                       (.discount, priceDisc, "折扣价无效"), (.weight, weightG, "克重无效")] {
            let raw = numericText(text)
            if raw.isEmpty { continue }
            guard let value = Double(raw), value.isFinite, value >= 0 else { return (field, message) }
        }
        guard currentPref != nil else { return (.preference, "请选择口味偏好") }
        return ingredientIssue
    }

    func confirmIngredient() {
        if let issue = ingredientIssue { toast = issue.message; return }
        guard let item = ingredientPreview else { return }
        let amount = Double(numericText(item.amount)).map { NSNumber(value: $0) }
        doConfirmIngredient(named: item.name, amount: amount)
        ingredientSearch = ""
        ingredientAmount = ""
    }

    func doConfirmIngredient(named n: String, amount: NSNumber?) {
        // 先同步更新当前草稿。词典请求返回时，用户可能已经保存或切到另一条记录。
        if let index = ingredients.firstIndex(where: { $0["name"] as? String == n }) {
            if let amount { ingredients[index]["amount"] = amount }
            else { toast = "已添加该原料" }
            return
        }
        var item: [String: Any] = ["name": n]
        if let amount { item["amount"] = amount }
        ingredients.append(item)
        let id = recordId
        Task {
            do {
                _ = try await API.addIngredient(n)
                SyncLog.append(kind: "ingredient", target: n, status: "synced")
            } catch {
                if isNetworkError(error) {
                    let uuid = OfflineStore.enqueue(.ingredient(n))
                    SyncLog.append(kind: "ingredient", target: n, status: "pending", linkUUID: uuid)
                } else {
                    SyncLog.append(kind: "ingredient", target: n, status: "failed", error: error.localizedDescription)
                    if id == recordId { toast = "原料词典更新失败：\(error.localizedDescription)" }
                }
            }
        }
    }

    // MARK: - 评论

    private var hasCommentChanges: Bool {
        guard let index = editingCommentIndex, comments.indices.contains(index) else { return !commentInput.isEmpty }
        return commentInput != comments[index]
    }

    func editComment(_ idx: Int) {
        guard comments.indices.contains(idx), editingCommentIndex != idx else { return }
        guard !hasCommentChanges else { toast = "请先保存当前评论"; return }
        voice.cancel()
        commentInput = comments[idx]
        draft.editingIndex = idx
    }

    func cancelCommentEdit() {
        voice.cancel()
        draft.editingIndex = nil
        commentInput = ""
    }

    func deleteComment(_ idx: Int) {
        guard comments.indices.contains(idx) else { return }
        let deletingEdited = editingCommentIndex == idx
        draft.remove(at: idx)
        if deletingEdited {
            voice.cancel()
            commentInput = ""
        }
    }

    // MARK: - 保存（镜像服务端 PATCH 语义；断网入队+乐观更新）

    func saveDetail(onSaved: (() -> Void)? = nil) {
        guard loaded, !saving else { return }
        if let issue = validationIssue { page = issue.field.page; toast = issue.message; return }
        guard let f = stripRecords.first(where: { ($0["id"] as? Int) == recordId }), let c = AppConfig.shared else { return }
        guard let preference = currentPref?.value else { toast = "请选择有效偏好"; return }
        let text = commentInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let newComments: [String]
        do { newComments = try draft.applying(text) }
        catch { toast = error.localizedDescription; return }

        let flavors: [[String: Any]] = c.flavors.map { ["name": $0, "level": flavorLevels[$0]!] }
        var price: Any = NSNull()
        let o = numericText(priceOrig)
        let dsc = numericText(priceDisc)
        if !o.isEmpty || !dsc.isEmpty {
            // 字符串上行，避免 JSON 数值出现浮点尾差。
            let orig: Any = o.isEmpty ? NSNull() : o
            let disc: Any = dsc.isEmpty ? NSNull() : dsc
            price = [orig, disc]
        }
        let wg = numericText(weightG)
        // 原料栏允许连续添加，最后一行即使没按加号也随表单提交。
        if ingredientPreview != nil { confirmIngredient() }
        // 营养标记按枚举声明序输出，保证快照 diff 与服务端存储顺序稳定
        let flags = NutritionFlag.allCases.map(\.rawValue).filter { nutritionFlags.contains($0) }
        var fields: [String: Any] = [
            "name": name.trimmingCharacters(in: .whitespaces),
            "brand_name": brandName.trimmingCharacters(in: .whitespaces),
            "origin_country": originCountry.trimmingCharacters(in: .whitespaces),
            "manufacturer": manufacturer.trimmingCharacters(in: .whitespaces),
            "price": price,
            "categories": selectedCategory.isEmpty ? [] : [selectedCategory],
            "ingredients": ingredients,
            "flavors": flavors,
            "preference": preference,
            "worth_it": worthIt == "" ? NSNull() : NSNumber(value: worthIt == "yes"),
            "freshness": freshness,
            "nutrition_flags": flags,
            "weight_g": wg,
            "companions": companions.trimmingCharacters(in: .whitespacesAndNewlines),
            "comment": newComments,
        ]
        // 用用户实际看见的初始表单做比较，避免把旧记录中未展示的类别、口味等覆盖成默认值。
        let keys = ["brand_name": "brand", "origin_country": "origin", "worth_it": "worth",
                    "nutrition_flags": "flags", "weight_g": "weight", "categories": "category",
                    "comment": "comments"]
        var values = formValues
        values["comments"] = newComments
        fields = fields.filter { key, _ in
            let field = keys[key] ?? key
            guard let before = savedForm[field], let after = values[field] else { return true }
            return !SyncDiff.jsonEqual(before, after)
        }
        if fields.isEmpty {
            // 隔日再次保存只记复购，不覆盖其他设备修改的表单字段。
            guard !OfflineStore.isToday(f) else {
                toast = "没有新修改"
                onSaved?()
                return
            }
        }
        let id = recordId
        voice.cancel()
        saving = true
        Task {
            var saved = false
            defer {
                saving = false
                if saved { onSaved?() }
            }
            // 本地未同步记录：不发网络请求，直接入队（create 同步成功后自动改写为服务端 id）
            if id < 0 || OfflineStore.hasPendingWrite(id: id) {
                guard let patch = OfflineStore.pendingPatch(for: f, fields: fields) else {
                    toast = "记录已变化，请重新打开"
                    return
                }
                let uuid = OfflineStore.enqueue(patch)
                SyncLog.append(kind: "patch", target: name, status: "pending", linkUUID: uuid)
                applyLocalSave(fields, base: f, newComments: newComments)
                saved = true
                toast = "已离线保存，联网后自动同步"
                return
            }
            do {
                _ = try await API.updateFoodDetails(id, fields: fields)
                SyncDiff.snapshotPatchFood(id: id, fields: fields) // 已推内容并入快照，防误报"远端更新"
                SyncLog.append(kind: "patch", target: name, status: "synced")
                applyLocalSave(fields, base: f, newComments: newComments)
                saved = true
                toast = "保存成功"
            } catch {
                guard isNetworkError(error) else {
                    SyncLog.append(kind: "patch", target: name, status: "failed", error: error.localizedDescription)
                    toast = error.localizedDescription
                    return
                }
                // 断网保存：入队 + 本地乐观更新（含 modify_at/复购，镜像服务端 PATCH 行为）
                let uuid = OfflineStore.enqueue(.patch(serverId: id, fields: fields))
                SyncLog.append(kind: "patch", target: name, status: "pending", linkUUID: uuid)
                applyLocalSave(fields, base: f, newComments: newComments)
                saved = true
                toast = "已离线保存，联网后自动同步"
            }
        }
    }

    // 保存后的本地应用（在线/离线共用）：刷新表单态 + 横条 + 磁盘缓存
    private func applyLocalSave(_ fields: [String: Any], base f: [String: Any], newComments: [String]) {
        priceOrig = numericText(priceOrig)
        priceDisc = numericText(priceDisc)
        weightG = numericText(weightG)
        ingredientSearch = ""
        ingredientAmount = ""
        draft = CommentDraft(comments: newComments)
        commentInput = ""
        savedForm = formValues
        var updated = f
        for (k, v) in fields { updated[k] = v }
        var dates = updated["modify_at"] as? [String] ?? []
        let today = OfflineStore.todayString()
        if dates.last != today { dates.append(today) }
        updated["modify_at"] = dates
        updated["repurchase"] = max(0, dates.count - 1)
        OfflineStore.upsertRecord(updated)
        currentRepurchase = updated["repurchase"] as? Int ?? 0
        prevRecordLabel = Self.prevRecordLabel(updated["modify_at"] as? [String])
        if let i = stripRecords.firstIndex(where: { ($0["id"] as? Int) == updated["id"] as? Int }) {
            stripRecords[i] = updated
        }
        refreshDependents()
    }

    func deleteCurrent() {
        guard loaded, !saving else { return }
        let id = recordId
        let label = targetName(id: id)
        if id < 0 {
            guard SyncEngine.creatingID != id else { toast = "正在同步新记录，完成后可删除"; return }
            guard let key = stripRecords.first(where: { $0["id"] as? Int == id })?["client_key"] as? String,
                  OfflineStore.hasPendingWrite(id: id) else { toast = "记录已同步，请刷新后再删除"; return }
            for uuid in OfflineStore.cancelPendingCreate(clientKey: key) {
                SyncLog.mark(uuid: uuid, status: "cancelled")
            }
            OfflineStore.removeRecord(id: id)
            toast = "已删除"
            markDeletedAndPop()
            return
        }
        saving = true
        Task {
            defer { saving = false }
            do {
                if OfflineStore.hasPendingWrite(id: id) {
                    enqueueDeletion(id: id, label: label)
                    return
                }
                _ = try await API.deleteFood(id)
                SyncDiff.snapshotRemoveFood(id: id) // 已删内容移出快照，防误报"远端已删除"
                SyncLog.append(kind: "delete", target: label, status: "synced")
                OfflineStore.removeRecord(id: id)
                toast = "已删除"
                markDeletedAndPop()
            } catch {
                guard isNetworkError(error) else {
                    SyncLog.append(kind: "delete", target: label, status: "failed", error: error.localizedDescription)
                    toast = error.localizedDescription
                    return
                }
                enqueueDeletion(id: id, label: label)
            }
        }
    }

    private func enqueueDeletion(id: Int, label: String) {
        let uuid = OfflineStore.enqueue(.delete(serverId: id))
        SyncLog.append(kind: "delete", target: label, status: "pending", linkUUID: uuid)
        OfflineStore.removeRecord(id: id)
        toast = "已离线删除，联网后同步"
        markDeletedAndPop()
    }

    private func markDeletedAndPop() {
        stripRecords.removeAll { ($0["id"] as? Int) == recordId }
        loaded = false
        recordId = 0
        refreshDependents()
        // 确认弹窗的收起事务和 navigation pop 不能同帧执行（撞车闪退）：弹窗走完，下一拍再 pop
        DispatchQueue.main.async { [weak self] in
            guard let self, AppModel.shared.detail === self else { return }
            AppModel.shared.historyPath.removeAll()
        }
    }

    private func refreshDependents() {
        AppModel.shared.history.needsRefresh = true
        AppModel.shared.foodMap.needsRefresh = true
    }

    // MARK: - 换图（横条长按）：在线上传 / 断网落盘入队

    func choosePhoto(for id: Int, camera: Bool, mode: CameraMode = .replace) {
        guard loaded, !saving else { return }
        if camera && !UIImagePickerController.isSourceTypeAvailable(.camera) {
            toast = "当前设备无法拍照，请从相册选择"
            return
        }
        cameraMode = mode
        imageTarget = id
        if camera { showingCamera = true } else { showingPhotoPicker = true }
    }

    func receivePhoto(_ image: UIImage, location: LocationOnce.Result? = nil) {
        guard let id = imageTarget, !saving else { return }
        imageTarget = nil
        if cameraMode == .ocr {
            if recordId == id { presentOcr(image: image) }
            return
        }
        guard let base = stripRecords.first(where: { $0["id"] as? Int == id }) else { return }
        saving = true
        Task {
            defer { saving = false }
            do {
                let config = try await AppConfig.load()
                guard let data = image.squareResized(maxDimension: CGFloat(config.imageMaxDimension))
                    .jpegData(compressionQuality: config.imageQuality) else { throw APIError(message: "图片编码失败") }
                var meta: [String: Any] = ["taken_at": nowTakenAt()]
                if let loc = await LocationOnce.fetch(preferred: location) {
                    meta["latitude"] = loc.lat
                    meta["longitude"] = loc.lng
                }
                if id < 0 || OfflineStore.hasPendingWrite(id: id) {
                    replaceOffline(data, meta: meta, base: base, id: id)
                    return
                }
                do {
                    let upload = try await API.uploadImage(jpegData: data)
                    if let exif = upload["metadata"] as? [String: Any] { meta.merge(exif) { local, _ in local } }
                    let path = upload["path"] as! String
                    let fields: [String: Any] = ["image_path": path, "image_metadata": meta]
                    _ = try await API.updateFoodDetails(id, fields: fields)
                    SyncDiff.snapshotPatchFood(id: id, fields: fields)
                    applyImagePath(path, meta: meta, id: id)
                    SyncLog.append(kind: "patch", target: targetName(id: id), detail: "换图", status: "synced")
                    toast = "已更换"
                } catch {
                    guard isNetworkError(error) else { throw error }
                    replaceOffline(data, meta: meta, base: base, id: id)
                }
            } catch {
                SyncLog.append(kind: "patch", target: targetName(id: id), detail: "换图", status: "failed", error: error.localizedDescription)
                toast = error.localizedDescription
            }
        }
    }

    // 记录名（SyncLog 展示用）：横条里查不到就退回表单名
    private func targetName(id: Int) -> String {
        let n = stripRecords.first(where: { ($0["id"] as? Int) == id })?["name"] as? String ?? ""
        return n.isEmpty ? name : n
    }

    private func replaceOffline(_ data: Data, meta: [String: Any], base: [String: Any], id: Int) {
        let path = OfflineStore.saveLocalImage(data)
        let fields: [String: Any] = ["image_path": path, "image_metadata": meta]
        guard let patch = OfflineStore.pendingPatch(for: base, fields: fields) else {
            OfflineStore.removeLocalImage(path)
            toast = "记录已变化，请重新打开"
            return
        }
        let uuid = OfflineStore.enqueue(patch)
        SyncLog.append(kind: "patch", target: targetName(id: id), detail: "换图", status: "pending", linkUUID: uuid)
        applyImagePath(path, meta: meta, id: id)
        toast = "已离线更换，联网后同步"
    }

    private func applyImagePath(_ path: String, meta: [String: Any], id: Int) {
        if var rec = OfflineStore.record(id: id) {
            rec["image_path"] = path
            rec["image_metadata"] = meta
            OfflineStore.upsertRecord(rec)
        }
        if let i = stripRecords.firstIndex(where: { ($0["id"] as? Int) == id }) {
            stripRecords[i]["image_path"] = path
            stripRecords[i]["image_metadata"] = meta
        }
        refreshDependents()
    }

    // MARK: - OCR 文本识别与选取

    func handlePickedItem(_ item: PhotosPickerItem?) {
        guard let item else { return }
        pickedItem = nil
        saving = true
        Task {
            let data = try? await item.loadTransferable(type: Data.self)
            saving = false
            if let data, let image = UIImage(data: data) {
                receivePhoto(image, location: LocationOnce.embedded(in: data))
            } else { toast = "照片读取失败，请重新选择" }
        }
    }

    func presentOcr(image: UIImage) {
        let vm = OCRViewModel(image: image)
        vm.onApplyName = { [weak self] t in self?.name = t }
        vm.onApplyBrand = { [weak self] t in self?.brandName = t }
        vm.onApplyIngredient = { [weak self] t in self?.doConfirmIngredient(named: t, amount: nil) }
        ocrVM = vm
    }

    // SmokeTour 用：合成一张大字白底图直接打开 OCR 面板（Vision zh-Hans 可稳定识别）
    func smokePresentOcr() {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 600, height: 300))
        let img = renderer.image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 600, height: 300))
            let attrs: [NSAttributedString.Key: Any] = [.font: UIFont.boldSystemFont(ofSize: 96), .foregroundColor: UIColor.black]
            ("美食日记" as NSString).draw(at: CGPoint(x: 90, y: 90), withAttributes: attrs)
        }
        presentOcr(image: img)
    }

    func closeOcr() {
        ocrVM = nil
    }

    // MARK: - 语音

    func startVoice() {
        voiceBase = commentInput
        voice.start()
    }

    func stopVoice() {
        voice.stop()
        recording = false
    }

    // MARK: - 偏好与口味

    func setPrefLevel(_ level: Int) {
        guard let c = AppConfig.shared, !c.preferences.isEmpty else { return }
        currentPref = c.preferences.min(by: { abs($0.level - level) < abs($1.level - level) })
    }

    func resetFlavors() {
        guard let c = AppConfig.shared else { return }
        c.flavors.forEach { flavorLevels[$0] = c.flavorScale["default"]! }
    }
}
