import SwiftUI
import PhotosUI

@MainActor
@Observable
final class HistoryViewModel {
    var records: [DecoratedRecord] = []
    var search = "" {
        didSet {
            // 保留输入框里的空格，等用户输入下一个词再刷新。
            let query = search.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            if query != searchQuery {
                searchQuery = query
                scheduleSearch()
            }
        }
    }
    private(set) var searchQuery = ""
    private var waitingForSearch = false
    private var displayedQuery: String?
    var loadError: String?
    var adding = false
    var page = 1
    var hasMore = true
    var loading = false
    var loaded = false
    var needsRefresh = true
    var toast: String?
    var showingCamera = false
    var showingPhotoPicker = false
    var pickedItem: PhotosPickerItem?
    var smokeAddState = "idle"
    var recordIDs: [Int] { records.map { $0.id } }
    private var searchTask: Task<Void, Never>?
    private var generation = 0

    private func scheduleSearch() {
        searchTask?.cancel()
        generation += 1
        waitingForSearch = true
        loading = true
        loadError = nil
        hasMore = false
        records.removeAll()
        searchTask = Task {
            if !searchQuery.isEmpty { try? await Task.sleep(for: .milliseconds(350)) }
            guard !Task.isCancelled else { return }
            waitingForSearch = false
            await fetch(reset: true)
        }
    }

    func submitSearch() {
        guard waitingForSearch || !loading else { return }
        searchTask?.cancel()
        waitingForSearch = false
        searchTask = Task { await fetch(reset: true) }
    }

    func onAppear() {
        guard needsRefresh else { return }
        needsRefresh = false
        Task { await loadRecords(reset: true) }
    }

    func loadRecords(reset: Bool) async {
        if reset {
            searchTask?.cancel()
            waitingForSearch = false
        } else if loading || !hasMore || displayedQuery != searchQuery { return }
        await fetch(reset: reset)
    }

    private func fetch(reset: Bool) async {
        guard !Task.isCancelled else { return }
        loadError = nil
        generation += 1
        let requestGeneration = generation
        let query = searchQuery
        loading = true
        let reqPage = reset ? 1 : page + 1
        defer {
            if requestGeneration == generation { loading = false }
        }
        var limit = 10
        do {
            let config = try await AppConfig.load()
            guard requestGeneration == generation, !Task.isCancelled else { return }
            limit = config.pageSize
            let r = try await API.getFoods(page: reqPage, limit: limit, search: query)
            guard requestGeneration == generation, !Task.isCancelled else { return }
            let items = r["items"] as! [[String: Any]]
            let total = r["total"] as! Int
            let visible = OfflineStore.mergeRecords(items)
            let pending = OfflineStore.pendingMutations()
            let localIDs = Set(pending.filter { $0.kind != "delete" }.compactMap { $0.localId ?? $0.serverId })
            let more = !items.isEmpty && reqPage * limit < total
            let pageItems = visible.filter { !localIDs.contains($0["id"] as? Int ?? 0) }
            let locals = localIDs.compactMap { OfflineStore.record(id: $0) }
            let results: [[String: Any]]
            if !locals.isEmpty && query.contains(" ") {
                // 每页按相同排序合并待同步记录，apply 会跳过前面已展示的 id。
                results = OfflineStore.searchRecords(query, in: locals + pageItems, through: more ? items.last : nil)
            } else {
                let pinned = reset ? OfflineStore.searchRecords(query, in: locals) : []
                results = pinned + pageItems
            }
            apply(items: results, reset: reset, reqPage: reqPage, more: more)
            loaded = true
        } catch {
            guard requestGeneration == generation, !Task.isCancelled else { return }
            guard isNetworkError(error), !OfflineStore.cachedRecords(sorted: false).isEmpty else { fail(error); return }
            // 断网兜底：本地缓存过滤 + 本地分页
            let cached = OfflineStore.searchRecords(query)
            let slice = Array(cached.dropFirst((reqPage - 1) * limit).prefix(limit))
            apply(items: slice, reset: reset, reqPage: reqPage, more: reqPage * limit < cached.count)
            loaded = true
            toast = "离线数据（可能不是最新）"
        }
    }

    private func fail(_ error: Error) {
        loadError = error.localizedDescription
        toast = error.localizedDescription
    }

    private func apply(items: [[String: Any]], reset: Bool, reqPage: Int, more: Bool) {
        var seen = reset ? Set<Int>() : Set(recordIDs)
        let fresh = items.compactMap { item -> DecoratedRecord? in
            guard let id = item["id"] as? Int, seen.insert(id).inserted else { return nil }
            return RecordDecorator.decorate(item)
        }
        if reset { records = fresh } else { records.append(contentsOf: fresh) }
        displayedQuery = searchQuery
        page = reqPage
        hasMore = more
    }

    // MARK: 快速建档（拍照/相册）：上传与定位并行；断网走本地建档队列

    func handlePickedItem(_ item: PhotosPickerItem?) {
        guard let item else { return }
        pickedItem = nil
        Task {
            if let data = try? await item.loadTransferable(type: Data.self),
               let image = UIImage(data: data) {
                quickAdd(image: image, location: LocationOnce.embedded(in: data))
            } else { toast = "照片读取失败，请重新选择" }
        }
    }

    func quickAdd(image: UIImage, location: LocationOnce.Result? = nil) {
        guard !adding else { return }
        adding = true
        toast = "上传中…"
        smokeAddState = "running"
        Task {
            defer { adding = false }
            do {
                let config = try await AppConfig.load()
                guard let jpeg = image.squareResized(maxDimension: CGFloat(config.imageMaxDimension))
                    .jpegData(compressionQuality: config.imageQuality) else { throw APIError(message: "图片编码失败") }
                async let uploadTask = API.uploadImage(jpegData: jpeg)
                let loc = await LocationOnce.fetch(preferred: location)
                var meta: [String: Any] = ["taken_at": nowTakenAt()]
                if let loc {
                    meta["latitude"] = loc.lat
                    meta["longitude"] = loc.lng
                }
                var record: [String: Any] = [
                    "name": "", "brand_name": "", "price": NSNull(), "categories": [], "ingredients": [], "flavors": [],
                    "preference": config.defaultPreference, "comment": [], "freshness": "",
                    "image_metadata": meta,
                    "client_key": UUID().uuidString,
                ]
                do {
                    let upload = try await uploadTask
                    if let exif = upload["metadata"] as? [String: Any] {
                        meta.merge(exif) { local, _ in local }
                    }
                    record["image_path"] = upload["path"] as! String
                    record["image_metadata"] = meta
                    let res = try await API.submitFood(record)
                    var pushed = record
                    pushed["id"] = res["id"] as! Int
                    SyncDiff.snapshotUpsertFood(pushed) // 已推内容并入快照，防误报"远端新增"
                    SyncLog.append(kind: "create", target: recordName(record), status: "synced")
                } catch {
                    guard isNetworkError(error) else { throw error }
                    offlineAdd(jpeg: jpeg, record: record)
                    return
                }
                AppModel.shared.foodMap.needsRefresh = true
                search = ""
                toast = "已保存"
                await loadRecords(reset: true)
                smokeAddState = "saved"
            } catch {
                SyncLog.append(kind: "create", target: "新记录", status: "failed", error: error.localizedDescription)
                smokeAddState = "failed: \(error.localizedDescription)"
                toast = error.localizedDescription
            }
        }
    }

    // 建档日志用名：OCR 可能已带名字，空则显示「新记录」
    private func recordName(_ record: [String: Any]) -> String {
        let n = record["name"] as? String ?? ""
        return n.isEmpty ? "新记录" : n
    }

    // 断网建档：原图落盘 + 本地负数 id 记录（置顶展示）+ 入队；上传用 client_key 幂等
    private func offlineAdd(jpeg: Data, record: [String: Any]) {
        let imagePath = OfflineStore.saveLocalImage(jpeg)
        let clientKey = record["client_key"] as! String
        let localId = OfflineStore.allocateLocalId()
        var payload = record
        payload["image_path"] = imagePath
        let uuid = OfflineStore.enqueue(.create(record: payload, clientKey: clientKey, localId: localId, localImage: imagePath))
        SyncLog.append(kind: "create", target: recordName(record), status: "pending", linkUUID: uuid)
        var localRecord = payload
        localRecord["id"] = localId
        localRecord["modify_at"] = [OfflineStore.todayString()]
        OfflineStore.upsertRecord(localRecord)
        AppModel.shared.foodMap.needsRefresh = true
        smokeAddState = "offline-saved"
        toast = "已离线保存，联网后自动同步"
        search = ""
        reloadFromCache()
    }

    private func reloadFromCache() {
        let cached = OfflineStore.searchRecords(searchQuery)
        let limit = AppConfig.shared?.pageSize ?? 10
        generation += 1
        searchTask?.cancel()
        waitingForSearch = false
        loading = false
        loadError = nil
        apply(items: Array(cached.prefix(limit)), reset: true, reqPage: 1, more: cached.count > limit)
        loaded = true
    }

    // 冒烟巡访用：不经过相册 UI，直接走 quickAdd 全流程（fixture 服务端）
    func smokeQuickAdd() {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 40))
        quickAdd(image: renderer.image { UIColor.systemRed.setFill(); $0.fill(CGRect(x: 0, y: 0, width: 40, height: 40)) })
    }
}
