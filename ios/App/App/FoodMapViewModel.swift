import SwiftUI

enum FoodMapRoute: Hashable {
    case china
    case all
    case place(String)
    case food(Int)
}

enum OriginScope {
    case world, china, all

    func route(for place: String) -> FoodMapRoute {
        self == .world && place == "中国" ? .china : .place(place)
    }

    var title: String {
        switch self {
        case .world: "美食地图"
        case .china: "中国"
        case .all: "全部产地"
        }
    }
}

struct OriginSummary {
    let records: [String: [DecoratedRecord]]
    let places: [String]
    let count: Int

    init(_ records: [String: [DecoratedRecord]] = [:]) {
        self.records = records
        places = records.keys.sorted { a, b in
            if a == FoodOrigin.missing || b == FoodOrigin.missing { return b == FoodOrigin.missing && a != b }
            let left = records[a]?.count ?? 0
            let right = records[b]?.count ?? 0
            return left == right ? a.localizedStandardCompare(b) == .orderedAscending : left > right
        }
        count = records.values.reduce(0) { $0 + $1.count }
    }
}

@MainActor
@Observable
final class FoodMapViewModel {
    private(set) var all = OriginSummary()
    private(set) var china = OriginSummary()
    private(set) var world = OriginSummary()
    var byOrigin: [String: [DecoratedRecord]] { all.records }

    func summary(for scope: OriginScope) -> OriginSummary {
        switch scope {
        case .world: world
        case .china: china
        case .all: all
        }
    }

    var statusText = ""
    var dataReady = false
    var loading = false
    var needsRefresh = true
    var mapReady: Bool { dataReady }

    func onAppear() {
        guard needsRefresh, !loading else { return }
        Task { await loadData(refresh: false) }
    }

    func loadData(refresh: Bool = true) async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        if refresh || FoodChanges.savedCursor() == nil { await SyncEngine.automatic() }
        guard !Task.isCancelled else { return }
        rebuild()
    }

    func rebuild() {
        group(OfflineStore.cachedRecords())
        needsRefresh = false
        statusText = SyncEngine.progress.failure == nil ? "" : "同步未完成，当前显示本机记录"
        dataReady = true
    }

    func group(_ records: [[String: Any]]) {
        var grouped: [String: [DecoratedRecord]] = [:]
        var countries: [String: [DecoratedRecord]] = [:]
        var domestic: [String: [DecoratedRecord]] = [:]
        let provinces = Set(FoodOrigin.china)
        let regions = Set(FoodOrigin.world)
        for record in records {
            let place = FoodOrigin.group(record["origin_country"] as? String)
            let food = RecordDecorator.decorate(record)
            grouped[place, default: []].append(food)
            if provinces.contains(place) || place == "中国" {
                domestic[place, default: []].append(food)
                countries["中国", default: []].append(food)
            } else if regions.contains(place) {
                countries[place, default: []].append(food)
            }
        }
        all = OriginSummary(grouped)
        china = OriginSummary(domestic)
        world = OriginSummary(countries)
    }
}

// 每一层地图独立保存视口，返回世界地图时保留原先的缩放与位置。
@Observable
final class FoodMapViewport {
    var zoom: CGFloat = 1
    var panOffset: CGSize = .zero
    var panBase: CGSize = .zero
    private var pinchBase: CGFloat?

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
}
