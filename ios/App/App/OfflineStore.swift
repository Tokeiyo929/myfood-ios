import Foundation
import CryptoKit
import Network
import Observation

// ============ 离线能力中枢 ============
// 磁盘缓存（配置/记录/类别/图片）+ 离线写操作队列 + 联网自动同步。
// 目标：断网时浏览、搜索、建档、编辑、删除、换图、排名照常可用；
// 写操作先乐观落本地，恢复联网后由 SyncEngine 按序重放（create 用 client_key 幂等）。
// 所有落盘 JSON 走 JSONSerialization；记录键为主键 id，本地离线新建用负数 id。

struct PendingMutation {
    var uuid = UUID().uuidString
    var kind: String            // create | patch | delete | ingredient
    var serverId: Int?          // patch/delete 目标（服务端 id）
    var clientKey: String?      // create 幂等键；本地记录的 patch 目标，同步 create 成功后被改写为 serverId
    var localId: Int?           // create 对应的本地负数 id
    var name: String?           // ingredient 名称
    var fields: [String: Any]?  // patch 内容
    var record: [String: Any]?  // create 内容（不含 id）
    var localImage: String?     // 待上传本地图（offline:<name>）

    static func create(record: [String: Any], clientKey: String, localId: Int, localImage: String?) -> PendingMutation {
        var m = PendingMutation(kind: "create")
        m.record = record
        m.clientKey = clientKey
        m.localId = localId
        m.localImage = localImage
        return m
    }
    static func patch(serverId: Int, fields: [String: Any]) -> PendingMutation {
        var m = PendingMutation(kind: "patch")
        m.serverId = serverId
        m.fields = fields
        if let path = fields["image_path"] as? String, path.hasPrefix("offline:") { m.localImage = path }
        return m
    }
    static func patchLocal(clientKey: String, fields: [String: Any]) -> PendingMutation {
        var m = PendingMutation(kind: "patch")
        m.clientKey = clientKey
        m.fields = fields
        if let path = fields["image_path"] as? String, path.hasPrefix("offline:") { m.localImage = path }
        return m
    }
    static func delete(serverId: Int) -> PendingMutation {
        var m = PendingMutation(kind: "delete")
        m.serverId = serverId
        return m
    }
    static func ingredient(_ name: String) -> PendingMutation {
        var m = PendingMutation(kind: "ingredient")
        m.name = name
        return m
    }

    var dict: [String: Any] {
        var d: [String: Any] = ["uuid": uuid, "kind": kind]
        if let serverId { d["serverId"] = serverId }
        if let clientKey { d["clientKey"] = clientKey }
        if let localId { d["localId"] = localId }
        if let name { d["name"] = name }
        if let fields { d["fields"] = fields }
        if let record { d["record"] = record }
        if let localImage { d["localImage"] = localImage }
        return d
    }

    static func from(dict: [String: Any]) -> PendingMutation? {
        guard let uuid = dict["uuid"] as? String, let kind = dict["kind"] as? String else { return nil }
        var m = PendingMutation(uuid: uuid, kind: kind)
        m.serverId = dict["serverId"] as? Int
        m.clientKey = dict["clientKey"] as? String
        m.localId = dict["localId"] as? Int
        m.name = dict["name"] as? String
        m.fields = dict["fields"] as? [String: Any]
        m.record = dict["record"] as? [String: Any]
        m.localImage = dict["localImage"] as? String
        if m.localImage == nil, let path = m.fields?["image_path"] as? String, path.hasPrefix("offline:") {
            m.localImage = path
        }
        return m
    }
}

enum OfflineStore {
    private static let lock = NSLock()
    private static var dirCache: URL?
    private static var recordsCache: [Int: [String: Any]]?

    // MARK: 目录与 JSON 读写
    // NSLock 不可重入：持锁内部一律走 *Unlocked 版本，公开方法仅做薄封装

    private static func dirUnlocked() -> URL {
        if let dirCache { return dirCache }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("MyFood", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        dirCache = base
        return base
    }

    // 缓存写盘走后台串行队列（write-behind），读取和待同步操作仍同步执行。
    // 例外：pending.json 必须同步写（同步引擎自身依赖它，见 savePendingUnlocked）；
    // 同步 stash/快照也必须同步写——写完立即被 compute() 同步读，write-behind 会读到旧文件，冲突判定基于陈旧数据。
    private static let ioQueue = DispatchQueue(label: "myfood.offline.io", qos: .utility)

    // 测试与 wipeAll 前调用：等挂起的写盘全部落完
    static func flushIO() { ioQueue.sync {} }

    static var dir: URL {
        lock.lock(); defer { lock.unlock() }
        return dirUnlocked()
    }

    static func saveJSON(_ obj: Any, name: String) {
        lock.lock(); defer { lock.unlock() }
        saveJSONUnlocked(obj, name: name)
    }

    static func loadJSON(name: String) -> Any? {
        lock.lock(); defer { lock.unlock() }
        return loadJSONUnlocked(name: name)
    }

    // stash/快照这类"写完即读"的文件走同步写，语义同 pending.json 的同步写先例
    @discardableResult
    static func saveJSONSync(_ obj: Any, name: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard JSONSerialization.isValidJSONObject(obj),
              let data = try? JSONSerialization.data(withJSONObject: obj) else { return false }
        do {
            try data.write(to: dirUnlocked().appendingPathComponent(name), options: .atomic)
            return true
        } catch { return false }
    }

    private static func saveJSONUnlocked(_ obj: Any, name: String) {
        guard JSONSerialization.isValidJSONObject(obj),
              let data = try? JSONSerialization.data(withJSONObject: obj) else { return }
        let url = dirUnlocked().appendingPathComponent(name)
        ioQueue.async { try? data.write(to: url, options: .atomic) }
    }

    private static func loadJSONUnlocked(name: String) -> Any? {
        guard let data = try? Data(contentsOf: dirUnlocked().appendingPathComponent(name)) else { return nil }
        return try? JSONSerialization.jsonObject(with: data)
    }

    // MARK: 配置 / 类别缓存

    static func saveConfig(_ raw: [String: Any]) { saveJSON(raw, name: "config.json") }
    static func cachedConfig() -> [String: Any]? { loadJSON(name: "config.json") as? [String: Any] }

    static func saveCategories(_ items: [[String: Any]]) { saveJSON(["items": items], name: "categories.json") }
    static func cachedCategories() -> [[String: Any]] {
        (loadJSON(name: "categories.json") as? [String: Any])?["items"] as? [[String: Any]] ?? []
    }

    // MARK: 记录缓存

    private static func records() -> [Int: [String: Any]] {
        if let recordsCache { return recordsCache }
        let raw = loadJSONUnlocked(name: "records.json") as? [String: [String: Any]] ?? [:]
        var out: [Int: [String: Any]] = [:]
        for (key, value) in raw {
            guard let id = Int(key) else { continue }
            out[id] = value
        }
        recordsCache = out
        return out
    }

    private static func persistRecords(_ recs: [Int: [String: Any]]) {
        recordsCache = recs
        var raw: [String: Any] = [:]
        for (id, value) in recs { raw[String(id)] = value }
        saveJSONUnlocked(raw, name: "records.json")
    }

    // 远端读取永远不能撤销正在等待同步的编辑或删除。分页只返回这一页的可见记录。
    @discardableResult
    static func mergeRecords(_ items: [[String: Any]], replacingAll: Bool = false,
                             removing: Set<Int> = [], persist: Bool = true) -> [[String: Any]] {
        lock.lock(); defer { lock.unlock() }
        let pending = pendingList()
        let deleted = Set(pending.filter { $0.kind == "delete" }.compactMap(\.serverId))
        let edited = Set(pending.compactMap { $0.serverId ?? $0.localId })
        let local = records()
        var merged = replacingAll ? local.filter { $0.key < 0 || edited.contains($0.key) } : local
        for id in deleted.union(removing.subtracting(edited)) { merged.removeValue(forKey: id) }
        var visible: [[String: Any]] = []
        for item in items {
            guard let id = item["id"] as? Int, !deleted.contains(id) else { continue }
            let value = edited.contains(id) ? local[id] ?? item : item
            merged[id] = value
            visible.append(value)
        }
        if !persist { recordsCache = merged }
        else if replacingAll || !items.isEmpty { persistRecords(merged) }
        return visible
    }

    static func upsertRecord(_ record: [String: Any]) {
        guard let id = record["id"] as? Int else { return }
        lock.lock(); defer { lock.unlock() }
        var local = records()
        local[id] = record
        persistRecords(local)
    }

    static func rebuildRecords(_ items: [[String: Any]]) {
        mergeRecords(items, replacingAll: true)
    }

    // 完整批次只写一次。增量中未出现的记录保持原状，待上传的本机改动优先。
    static func applySync(_ batch: FoodChanges) throws {
        flushIO()
        if batch.full || !batch.items.isEmpty || !batch.deleted.isEmpty {
            mergeRecords(batch.items, replacingAll: batch.full, removing: batch.deleted, persist: false)
            var raw: [String: Any] = [:]
            for item in cachedRecords(sorted: false) {
                if let id = item["id"] as? Int { raw[String(id)] = item }
            }
            guard saveJSONSync(raw, name: "records.json") else { throw FoodChanges.storageError }
        }
        if let categories = batch.categories {
            guard saveJSONSync(["items": categories], name: "categories.json") else { throw FoodChanges.storageError }
        }
    }

    static func record(id: Int) -> [String: Any]? {
        lock.lock(); defer { lock.unlock() }
        return records()[id]
    }

    static func removeRecord(id: Int) { removeRecords(ids: [id]) }

    static func removeRecords(ids: Set<Int>) {
        guard !ids.isEmpty else { return }
        lock.lock(); defer { lock.unlock() }
        var recs = records()
        let originalCount = recs.count
        for id in ids { recs.removeValue(forKey: id) }
        guard recs.count != originalCount else { return }
        persistRecords(recs)
    }

    static func allocateLocalId() -> Int {
        lock.lock(); defer { lock.unlock() }
        let minId = records().keys.min() ?? 0
        return min(minId, 0) - 1
    }

    // 排序镜像服务端：最后修改日期倒序、id 倒序；本地负数 id（未同步新建）视为最新置顶
    static func sortRecords(_ a: [String: Any], _ b: [String: Any]) -> Bool {
        let ia = a["id"] as? Int ?? 0
        let ib = b["id"] as? Int ?? 0
        if (ia < 0) != (ib < 0) { return ia < 0 }
        let ma = (a["modify_at"] as? [String])?.last ?? ""
        let mb = (b["modify_at"] as? [String])?.last ?? ""
        if ma != mb { return ma > mb }
        return ia > ib
    }

    static func cachedRecords(sorted: Bool = true) -> [[String: Any]] {
        lock.lock()
        let snapshot = records()
        lock.unlock()
        let values = Array(snapshot.values)
        return sorted ? values.sorted(by: sortRecords) : values
    }

    // 每个词最多计一次。命中词数相同时沿用日期、id 排序。
    static func searchRecords(_ query: String, in candidates: [[String: Any]]? = nil,
                              through pageEnd: [String: Any]? = nil) -> [[String: Any]] {
        let records = candidates ?? cachedRecords(sorted: false)
        let terms = Set(query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init))
        if terms.isEmpty { return records.sorted(by: sortRecords) }
        let keys = ["name", "brand_name", "origin_country", "manufacturer", "companions"]
        func score(_ record: [String: Any]) -> Int {
            var values = keys.compactMap { (record[$0] as? String)?.lowercased() }
            for item in record["ingredients"] as? [Any] ?? [] {
                let name = item as? String ?? (item as? [String: Any])?["name"] as? String
                if let name { values.append(name.lowercased()) }
            }
            return terms.filter { term in values.contains { $0.contains(term) } }.count
        }
        // 远端还有下一页时，排在本页末项之后的本地记录留待后续页合并。
        let cutoff = pageEnd.map(score) ?? 0
        var matches: [(record: [String: Any], hits: Int)] = []
        for record in records {
            let hits = score(record)
            guard hits > 0, hits >= cutoff else { continue }
            if hits == cutoff, let pageEnd, sortRecords(pageEnd, record) { continue }
            matches.append((record, hits))
        }
        matches.sort { a, b in
            a.hits == b.hits ? sortRecords(a.record, b.record) : a.hits > b.hits
        }
        return matches.map { $0.record }
    }

    static func todayString() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: Date())
    }

    static func isToday(_ record: [String: Any]) -> Bool {
        (record["modify_at"] as? [String])?.last == todayString()
    }

    // MARK: 图片（远端磁盘缓存 + 离线待传原图）

    private static func imagesDir() -> URL {
        let base = dir.appendingPathComponent("images", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }

    private static func sha256Hex(_ s: String) -> String {
        SHA256.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    // 离线建档/换图：原图落盘，记录里存 "offline:<文件名>" 占位路径
    static func saveLocalImage(_ data: Data) -> String {
        let name = "local-" + UUID().uuidString + ".jpg"
        try? data.write(to: imagesDir().appendingPathComponent(name), options: .atomic)
        return "offline:" + name
    }

    static func localImageURL(_ path: String) -> URL? {
        guard path.hasPrefix("offline:") else { return nil }
        return imagesDir().appendingPathComponent(String(path.dropFirst("offline:".count)))
    }

    static func localImageData(_ path: String) -> Data? {
        guard let url = localImageURL(path) else { return nil }
        return try? Data(contentsOf: url)
    }

    static func removeLocalImage(_ path: String) {
        guard let url = localImageURL(path) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    // 远端图片磁盘缓存：签名 URL 参数会过期，缓存键用稳定 path
    static func cacheImage(_ data: Data, for url: URL) {
        guard !url.isFileURL else { return }
        try? data.write(to: imagesDir().appendingPathComponent("c-" + sha256Hex(url.path)), options: .atomic)
    }

    static func cachedImageData(for url: URL) -> Data? {
        guard !url.isFileURL else { return nil }
        return try? Data(contentsOf: imagesDir().appendingPathComponent("c-" + sha256Hex(url.path)))
    }

    // MARK: 待同步队列

    private static func pendingList() -> [PendingMutation] {
        let raw = loadJSONUnlocked(name: "pending.json") as? [[String: Any]] ?? []
        return raw.compactMap { PendingMutation.from(dict: $0) }
    }

    // pending.json 同步写：SyncEngine 逐条处理依赖落盘即时可见，且文件很小
    private static func savePendingUnlocked(_ list: [PendingMutation]) {
        let raw = list.map { $0.dict }
        guard JSONSerialization.isValidJSONObject(raw),
              let data = try? JSONSerialization.data(withJSONObject: raw) else { return }
        try? data.write(to: dirUnlocked().appendingPathComponent("pending.json"), options: .atomic)
    }

    static func hasPendingWrite(id: Int) -> Bool {
        pendingMutations().contains { $0.serverId == id || $0.localId == id }
    }

    static func pendingPatch(for record: [String: Any], fields: [String: Any]) -> PendingMutation? {
        guard let id = record["id"] as? Int else { return nil }
        if id > 0 { return .patch(serverId: id, fields: fields) }
        guard let key = record["client_key"] as? String,
              pendingMutations().contains(where: { $0.kind == "create" && $0.clientKey == key }) else { return nil }
        return .patchLocal(clientKey: key, fields: fields)
    }

    static func pendingMutations() -> [PendingMutation] {
        lock.lock(); defer { lock.unlock() }
        return pendingList()
    }

    // 返回 uuid 供 SyncLog 关联（待上传 → 同步引擎重放后翻状态）
    @discardableResult
    static func enqueue(_ mutation: PendingMutation) -> String {
        lock.lock(); defer { lock.unlock() }
        var list = pendingList()
        list.append(mutation)
        savePendingUnlocked(list)
        return mutation.uuid
    }

    static func removeMutation(uuid: String) {
        lock.lock(); defer { lock.unlock() }
        var list = pendingList()
        list.removeAll { $0.uuid == uuid }
        savePendingUnlocked(list)
    }

    // create 成功后：把后续指向该本地记录的 patch 改写为服务端 id
    static func resolvePending(clientKey: String, serverId: Int) {
        lock.lock(); defer { lock.unlock() }
        var list = pendingList()
        for i in list.indices where list[i].clientKey == clientKey && list[i].kind == "patch" {
            list[i].serverId = serverId
            list[i].clientKey = nil
        }
        savePendingUnlocked(list)
    }

    // 本地未同步记录被离线删除：连同 create 队列项与其后续 patch 一起撤销
    // （已改写为服务端 id 的 patch 不受影响——那条记录服务端已存在）
    // 返回被撤销项的 uuid，调用方据此把 SyncLog 对应条目标记为已撤销
    @discardableResult
    static func cancelPendingCreate(clientKey: String) -> [String] {
        lock.lock()
        var list = pendingList()
        let removed = list.filter { $0.clientKey == clientKey && ["create", "patch"].contains($0.kind) }
        let ids = Set(removed.map(\.uuid))
        list.removeAll { ids.contains($0.uuid) }
        savePendingUnlocked(list)
        lock.unlock()
        let retained = Set(list.compactMap(\.localImage))
        for path in Set(removed.compactMap(\.localImage)).subtracting(retained) { removeLocalImage(path) }
        return removed.map(\.uuid)
    }

    static func pendingCount() -> Int {
        lock.lock(); defer { lock.unlock() }
        return pendingList().count
    }

    // MARK: 测试辅助

    static func wipeAll() {
        flushIO() // 先把挂起的写盘落完，防止后台写入在清库后重新生成文件
        lock.lock(); defer { lock.unlock() }
        recordsCache = nil
        try? FileManager.default.removeItem(at: dirUnlocked())
        try? FileManager.default.createDirectory(at: dirUnlocked(), withIntermediateDirectories: true)
    }
}

// 网络不可达（可离线兜底/入队）还是业务错误（不该被缓存/队列掩盖）
func isNetworkError(_ error: Error) -> Bool {
    if let api = error as? APIError, let code = api.statusCode, code >= 500 { return true } // 服务端故障可重试，入队离线补传
    let ns = error as NSError
    return ns.domain == NSURLErrorDomain && ns.code != NSURLErrorCancelled
}

// ============ 联网状态监听 ============

@MainActor
@Observable
final class NetworkMonitor {
    static let shared = NetworkMonitor()
    private let monitor = NWPathMonitor()
    private(set) var isOnline = true
    var onReconnect: (() -> Void)?

    func start() {
        monitor.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied
            Task { @MainActor in
                guard let self, self.isOnline != online else { return }
                self.isOnline = online
                if online { self.onReconnect?() }
            }
        }
        monitor.start(queue: DispatchQueue(label: "myfood.network-monitor"))
    }
}

// ============ 同步引擎：恢复联网后按序重放离线队列 ============

extension Notification.Name {
    static let myfoodDataSynced = Notification.Name("myfood.dataSynced")
}

@MainActor
@Observable
final class SyncProgress {
    var running = false
    var stage = ""
    var fraction: Double?
    var failure: String?
    var lastSuccess: Date?
    var downloaded = 0
    var uploaded = 0
    var categoriesChanged = false
}

@MainActor
enum SyncEngine {
    static let progress = SyncProgress()
    private static var current: Task<Void, Never>?
    private static var watchdog: Task<Void, Never>?
    private static var syncing: Task<Int, Error>?
    private static var timedOut = false
    #if DEBUG
    static var testTimeout: Duration?
    #endif

    private(set) static var creatingID: Int?

    // 旧版沙盒仅本应用可读。只补传升级前留下的待传文件，不采集新点。
    private static var finishingLegacyUpload = false
    static func finishLegacyUpload() async {
        let name = "track-pending.json"
        guard !finishingLegacyUpload,
              let file = OfflineStore.loadJSON(name: name) as? [String: Any],
              var points = file["points"] as? [[String: Any]], !points.isEmpty else { return }
        finishingLegacyUpload = true
        defer { finishingLegacyUpload = false }
        while !points.isEmpty {
            let batch = Array(points.prefix(10))
            guard let reply = try? await API.request("/api/tracks", method: "POST", body: ["points": batch]),
                  reply["inserted"] as? Int == batch.count else { return }
            points.removeFirst(batch.count)
            OfflineStore.saveJSONSync(["points": points], name: name)
        }
    }

    // 启动、恢复联网、设置页共用一轮同步。调用者只观察进度，切换标签不重启任务。
    static func automatic() async { await synchronize(manual: false) }

    static func synchronize(manual: Bool) async {
        if let current { return await current.value }
        timedOut = false
        progress.running = true
        progress.failure = nil
        let task = Task { @MainActor in
            defer {
                watchdog?.cancel()
                watchdog = nil
                current = nil
                progress.fraction = nil
                progress.running = false
            }
            do {
                try Task.checkCancellation()
                try await synchronizeOnce(manual: manual)
            } catch {
                if timedOut || (error as? URLError)?.code == .timedOut {
                    progress.failure = "\(progress.stage)超时，请检查网络后重试"
                } else if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled {
                    progress.failure = "已停止同步，未完成的修改已保留"
                } else {
                    progress.failure = "同步失败：\(error.localizedDescription)"
                }
            }
        }
        current = task
        await task.value
    }

    static func cancel() {
        watchdog?.cancel()
        current?.cancel()
        syncing?.cancel()
    }

    // 每次收到一页、开始一条上传时重新计时。慢但持续有进展的大批量同步不受总时长限制。
    private static func advance(_ stage: String, completed: Int = 0, total: Int = 0,
                                timeout: Duration = .seconds(25)) {
        guard current != nil, !Task.isCancelled else { return }
        progress.stage = stage
        progress.fraction = total > 0 ? Double(completed) / Double(total) : nil
        watchdog?.cancel()
        var delay = timeout
        #if DEBUG
        delay = testTimeout ?? delay
        #endif
        watchdog = Task { @MainActor in
            do { try await Task.sleep(for: delay) } catch { return }
            guard !Task.isCancelled else { return }
            timedOut = true
            cancel()
        }
    }

    private static func pull(_ stage: String) async throws -> SyncDiffState {
        for _ in 0..<2 {
            advance(stage)
            let generation = SyncDiff.generation
            let batch = try await FoodChanges.pull { completed, total in
                advance(total > 0 && stage == "检查云端变更" ? "下载增量记录" : stage, completed: completed, total: total)
            }
            try Task.checkCancellation()
            guard generation == SyncDiff.generation else { continue }
            if batch.hasChanges { advance("保存变更") }
            let diff = try SyncDiff.apply(batch)
            progress.downloaded += batch.count
            progress.categoriesChanged = progress.categoriesChanged || batch.categories != nil
            return diff
        }
        throw APIError(message: "下载期间有新修改，请重试")
    }

    private static func synchronizeOnce(manual: Bool) async throws {
        progress.downloaded = 0
        progress.uploaded = 0
        progress.categoriesChanged = false
        defer {
            if progress.downloaded > 0 || progress.categoriesChanged || progress.uploaded > 0 {
                NotificationCenter.default.post(name: .myfoodDataSynced, object: nil)
            }
        }
        let diff = try await pull(FoodChanges.savedCursor() == nil ? "首次同步记录" : "检查云端变更")
        if diff.pendingCount > 0 && !(manual && !diff.conflicts.isEmpty) {
            try Task.checkCancellation()
            progress.uploaded = try await replay(conflictIds: diff.conflictIds)
            try Task.checkCancellation()
            // 只取刚才写入和期间并发修改的增量。
            if progress.uploaded > 0 { _ = try await pull("核对上传结果") }
        }
        if OfflineStore.pendingCount() == 0 {
            progress.lastSuccess = Date()
        }
    }

    // 重放离线队列；conflictIds 中记录对应的队列项跳过（留在队列，等冲突解决后由手动同步推送）
    static func drain(conflictIds: Set<Int> = []) async throws {
        _ = try await replay(conflictIds: conflictIds)
    }

    private static func replay(conflictIds: Set<Int>) async throws -> Int {
        if let syncing { return try await syncing.value }
        try Task.checkCancellation()
        let task = Task { @MainActor in
            var uploadedCount = 0
            // 新增写入留给下一轮，避免在未经三方比对时把新操作一并推送。
            let batch = OfflineStore.pendingMutations().filter { !$0.isConflicted(conflictIds) }.map(\.uuid)
            for (index, uuid) in batch.enumerated() {
                try Task.checkCancellation()
                guard let first = OfflineStore.pendingMutations().first(where: { $0.uuid == uuid }) else { continue }
                let stage = first.localImage == nil ? "上传修改" : "上传照片"
                advance("\(stage) \(index + 1)/\(batch.count)", completed: index, total: batch.count,
                        timeout: first.localImage == nil ? .seconds(30) : .seconds(95))
                // 失败保留队列和原图，手动同步显示错误；下次重试仍用同一幂等键。
                do {
                    try await apply(first)
                    OfflineStore.removeMutation(uuid: first.uuid)
                    uploadedCount += 1
                    SyncLog.mark(uuid: first.uuid, status: "synced")
                } catch {
                    if !Task.isCancelled {
                        SyncLog.mark(uuid: first.uuid, status: "failed", error: error.localizedDescription)
                    }
                    throw error
                }
            }
            return uploadedCount
        }
        syncing = task
        defer { syncing = nil }
        return try await task.value
    }

    @MainActor
    private static func apply(_ m: PendingMutation) async throws {
        switch m.kind {
        case "create":
            creatingID = m.localId
            defer { creatingID = nil }
            var rec = m.record ?? [:]
            var imagePath = rec["image_path"] as? String ?? ""
            var meta = rec["image_metadata"] as? [String: Any] ?? [:]
            if let localPath = m.localImage {
                guard let data = OfflineStore.localImageData(localPath) else { throw APIError(message: "离线图片不存在，请重新选择图片") }
                let upload = try await API.uploadImage(jpegData: data)
                imagePath = upload["path"] as! String
                // 服务端 EXIF 元数据在前，本地补充（拍摄时间/定位）覆盖
                if let exif = upload["metadata"] as? [String: Any] {
                    for (k, v) in exif where meta[k] == nil { meta[k] = v }
                }
            }
            rec["image_path"] = imagePath
            rec["image_metadata"] = meta
            let res = try await API.submitFood(rec)
            let sid = res["id"] as! Int
            if let localId = m.localId {
                var updated = rec
                updated["id"] = sid
                let local = OfflineStore.record(id: localId)
                OfflineStore.removeRecord(id: localId)
                var visible = local ?? updated
                visible["id"] = sid
                if visible["image_path"] as? String == m.localImage {
                    visible["image_path"] = imagePath
                    visible["image_metadata"] = meta
                }
                OfflineStore.upsertRecord(visible)
                OfflineStore.resolvePending(clientKey: m.clientKey ?? "", serverId: sid)
                SyncDiff.snapshotUpsertFood(updated) // 已推内容并入快照，避免自己推的更新被误报为远端变化
            }
            if let localPath = m.localImage { OfflineStore.removeLocalImage(localPath) }
        case "patch":
            var fields = m.fields ?? [:]
            if let localPath = m.localImage {
                guard let data = OfflineStore.localImageData(localPath) else { throw APIError(message: "离线图片不存在，请重新选择图片") }
                let upload = try await API.uploadImage(jpegData: data)
                var meta = fields["image_metadata"] as? [String: Any] ?? [:]
                if let exif = upload["metadata"] as? [String: Any] {
                    for (k, v) in exif where meta[k] == nil { meta[k] = v }
                }
                fields["image_metadata"] = meta
                fields["image_path"] = upload["path"] as! String
            }
            guard let id = m.serverId else { throw APIError(message: "离线队列目标缺失") }
            _ = try await API.updateFoodDetails(id, fields: fields)
            if var rec = OfflineStore.record(id: id) {
                let newer = OfflineStore.pendingMutations().filter { $0.serverId == id && $0.uuid != m.uuid }
                for (k, v) in fields where !newer.contains(where: { $0.fields?[k] != nil }) {
                    rec[k] = v
                }
                OfflineStore.upsertRecord(rec)
            }
            SyncDiff.snapshotPatchFood(id: id, fields: fields)
            if let localPath = m.localImage { OfflineStore.removeLocalImage(localPath) }
        case "delete":
            guard let id = m.serverId else { throw APIError(message: "离线队列目标缺失") }
            do { _ = try await API.deleteFood(id) }
            catch let error as APIError where error.statusCode == 404 { /* 远端已删除 */ }
            OfflineStore.removeRecord(id: id)
            SyncDiff.snapshotRemoveFood(id: id)
        case "ingredient":
            _ = try await API.addIngredient(m.name ?? "")
        default:
            throw APIError(message: "未知离线操作：\(m.kind)")
        }
    }
}
