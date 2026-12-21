import SwiftUI

@MainActor
@Observable
final class FoodMapViewModel {
    var region = "china" // china | europe
    var allFoods: [[String: Any]] = []
    var visitedDishes: Set<String> = []
    var byProvince: [String: [String]] = [:]
    private(set) var visitedProvinces: Set<String> = []
    var statusText = "加载中…"
    var dataReady = false
    var loading = false
    var needsRefresh = true
    var zoom: CGFloat = 1
    var panOffset: CGSize = .zero
    var selectedProvince: String?
    var selectedDishes: [(name: String, visited: Bool)] = []
    var rankCategory: String?
    var rankFoods: [[String: Any]] = []
    var toast: String?
    var panBase: CGSize = .zero
    private var pinchBase: CGFloat?

    var mapReady: Bool { dataReady }

    var geometry: FoodMapGeometry { region == "europe" ? .europe : .china }

    func onAppear() {
        guard needsRefresh else { return }
        needsRefresh = false
        Task { await loadData() }
    }

    func loadData() async {
        guard !loading else { return }
        loading = true
        needsRefresh = false
        defer { loading = false }
        var foods: [[String: Any]] = []
        var catItems: [[String: Any]] = []
        var offline = false
        do {
            let config = try await AppConfig.load()
            async let categories = API.getCategories()
            let remote = try await API.getAllFoods(limit: config.maxPageSize)
            let catResult = try await categories
            guard !Task.isCancelled else { return }
            OfflineStore.rebuildRecords(remote)
            foods = OfflineStore.cachedRecords(sorted: false)
            catItems = catResult["items"] as? [[String: Any]] ?? []
            OfflineStore.saveCategories(catItems)
        } catch {
            guard isNetworkError(error) else {
                statusText = error.localizedDescription
                needsRefresh = true
                return
            }
            // 断网兜底：本地缓存继续可用
            let cachedFoods = OfflineStore.cachedRecords()
            let cachedCats = OfflineStore.cachedCategories()
            guard !cachedFoods.isEmpty || !cachedCats.isEmpty else {
                statusText = "地图数据加载失败"
                needsRefresh = true
                return
            }
            foods = cachedFoods
            catItems = cachedCats
            offline = true
        }
        var visited: Set<String> = []
        for f in foods {
            for c in (f["categories"] as? [String] ?? []) where !c.isEmpty { visited.insert(c) }
        }
        var byProv: [String: [String]] = [:]
        var visitedProvs: Set<String> = []
        for item in catItems {
            guard let name = item["name"] as? String else { continue }
            let prov = (item["parentcategories"] as? String ?? "").trimmingCharacters(in: .whitespaces)
            guard !prov.isEmpty else { continue }
            byProv[prov, default: []].append(name)
            if visited.contains(name) { visitedProvs.insert(prov) }
        }
        allFoods = foods
        visitedDishes = visited
        byProvince = byProv
        visitedProvinces = visitedProvs
        statusText = offline ? "离线数据（可能不是最新）" : ""
        dataReady = true
    }

    func switchRegion(_ r: String) {
        guard r != region else { return }
        region = r
        resetViewport()
        selectedProvince = nil
        selectedDishes = []
        rankCategory = nil
        rankFoods = []
    }

    func magnify(_ amount: CGFloat) {
        let base = pinchBase ?? zoom
        pinchBase = base
        zoom = min(10, max(1, base * amount))
    }

    func endMagnify() {
        pinchBase = nil
        if zoom <= 1 { resetViewport() }
    }

    func resetViewport() {
        zoom = 1
        pinchBase = nil
        panBase = .zero
        panOffset = .zero
    }

    func pan(_ translation: CGSize, size: CGSize) {
        let dx = max(0, (zoom - 1) * size.width / 2)
        let dy = max(0, (zoom - 1) * size.height / 2)
        panOffset = CGSize(width: max(-dx, min(dx, panBase.width + translation.width)),
                           height: max(-dy, min(dy, panBase.height + translation.height)))
    }

    // 点选省份 → 特色美食列表（visited 置顶，移植 mapTapped）
    func selectProvince(_ name: String) {
        let province = region == "europe" || byProvince[name] != nil ? name : FoodMapGeometry.toFullName(name)
        var dishes = (byProvince[province] ?? []).map { (name: $0, visited: visitedDishes.contains($0)) }
        dishes.sort { ($0.visited ? 1 : 0) > ($1.visited ? 1 : 0) }
        selectedProvince = province
        selectedDishes = dishes
    }

    func openRank(category: String) {
        guard visitedDishes.contains(category) else { return } // 未解锁不可点
        rankCategory = category
        rankFoods = Self.sortByRank(allFoods.filter { ($0["categories"] as? [String] ?? []).contains(category) }, category)
    }

    // 精准匹配：有排名按名次升序，无排名按时间倒序跟在后面
    static func sortByRank(_ foods: [[String: Any]], _ cat: String) -> [[String: Any]] {
        let ranked = foods.filter { ($0["category_rank"] as? [String: Any])?[cat] != nil }
            .sorted { ($0["category_rank"] as? [String: Any])?[cat] as? Int ?? 0 < ($1["category_rank"] as? [String: Any])?[cat] as? Int ?? 0 }
        let rest = foods.filter { (($0["category_rank"] as? [String: Any])?[cat]) == nil }
            .sorted { ($0["id"] as? Int ?? 0) > ($1["id"] as? Int ?? 0) }
        return ranked + rest
    }

    // 只提交名次变化的记录。离线新档通过 client_key 绑定，不能请求负数 ID。
    func applyRankOrder(list: [[String: Any]], cat: String) async throws {
        var indexByID: [Int: Int] = [:]
        for (index, food) in allFoods.enumerated() {
            if let id = food["id"] as? Int { indexByID[id] = index }
        }
        let pending = Set(OfflineStore.pendingMutations().compactMap(\.serverId))
        for change in RankOrder.changes(list, current: allFoods, category: cat) {
            guard let index = indexByID[change.id] else { continue }
            let fields: [String: Any] = ["category_rank": change.rank]
            var enqueue = change.id < 0 || pending.contains(change.id)
            if !enqueue {
                do {
                    _ = try await API.updateFoodDetails(change.id, fields: fields)
                    SyncDiff.snapshotPatchFood(id: change.id, fields: fields)
                } catch {
                    guard isNetworkError(error) else { throw error }
                    enqueue = true
                }
            }
            guard allFoods.indices.contains(index), allFoods[index]["id"] as? Int == change.id else {
                throw APIError(message: "记录已刷新，请重新排序")
            }
            if enqueue {
                guard let patch = OfflineStore.pendingPatch(for: allFoods[index], fields: fields) else {
                    throw APIError(message: "记录已同步，请刷新后重新排序")
                }
                OfflineStore.enqueue(patch)
            }
            allFoods[index]["category_rank"] = change.rank
            var cached = OfflineStore.record(id: change.id) ?? allFoods[index]
            cached["category_rank"] = change.rank
            OfflineStore.upsertRecord(cached)
        }
    }

    // SmokeTour 用：切到欧洲 / 打开一个已解锁类目的排行榜
    func smokeSwitchEurope() { switchRegion("europe") }
    func smokeOpenRank() {
        guard let first = visitedDishes.sorted().first else { return }
        openRank(category: first)
    }

    func smokeOpenProvince() {
        switchRegion("china")
        guard let category = visitedDishes.sorted().first,
              let province = byProvince.first(where: { $0.value.contains(category) })?.key else { return }
        selectProvince(province)
    }
}
