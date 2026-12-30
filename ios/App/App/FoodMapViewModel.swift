import SwiftUI

enum FoodMapRoute: Hashable {
    case china
    case place(String)
    case food(Int)
}

enum OriginScope: Hashable {
    case world, china

    func route(for place: String) -> FoodMapRoute {
        self == .world && place == "中国" ? .china : .place(place)
    }

    var title: String {
        switch self {
        case .world: "美食地图"
        case .china: "中国"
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
    private var index: OriginIndex?
    var china: OriginSummary { index?.china ?? OriginSummary() }
    var world: OriginSummary { index?.world ?? OriginSummary() }
    var byOrigin: [String: [DecoratedRecord]] { index?.byOrigin ?? [:] }

    func summary(for scope: OriginScope) -> OriginSummary {
        switch scope {
        case .world: world
        case .china: china
        }
    }

    var dataReady: Bool { index != nil }
    private var loading = false
    var needsRefresh = true
    var mapReady: Bool { dataReady }

    func onAppear() {
        guard needsRefresh, !loading else { return }
        Task { await loadData() }
    }

    private func loadData() async {
        guard needsRefresh, !loading else { return }
        loading = true
        defer { loading = false }
        if FoodChanges.savedCursor() == nil { await SyncEngine.automatic() }
        await rebuild()
    }

    func rebuild() async {
        // 如果分组期间又收到本地编辑或同步通知，直接采用最新的记录快照。
        repeat {
            needsRefresh = false
            let snapshot = await Task.detached(priority: .userInitiated) {
                OriginIndex(OfflineStore.cachedRecords())
            }.value
            if !needsRefresh { index = snapshot }
        } while needsRefresh
    }

    func group(_ records: [[String: Any]]) {
        index = OriginIndex(records)
    }
}

private struct OriginIndex {
    let china: OriginSummary
    let world: OriginSummary
    let byOrigin: [String: [DecoratedRecord]]

    init(_ records: [[String: Any]]) {
        var grouped: [String: [DecoratedRecord]] = [:]
        var countries: [String: [DecoratedRecord]] = [:]
        var domestic: [String: [DecoratedRecord]] = [:]
        let provinces = Set(FoodOrigin.china)
        let regions = Set(FoodOrigin.world)
        var places: [String: String] = [:]
        for record in records {
            let raw = record["origin_country"] as? String ?? ""
            let place = places[raw] ?? FoodOrigin.group(raw)
            places[raw] = place
            // 地图只需要原始记录和标题，跳过历史卡片的口味和配料排版。
            let food = DecoratedRecord(record: record)
            grouped[place, default: []].append(food)
            if provinces.contains(place) || place == "中国" {
                domestic[place, default: []].append(food)
                countries["中国", default: []].append(food)
            } else if regions.contains(place) {
                countries[place, default: []].append(food)
            }
        }
        byOrigin = grouped
        china = OriginSummary(domestic)
        world = OriginSummary(countries)
    }
}

// 每一层地图独立保存视口，返回世界地图时保留原先的缩放与位置。
final class FoodMapViewport {
    static let maxZoom: CGFloat = 24
    private(set) var zoom: CGFloat = 1
    private(set) var panOffset: CGSize = .zero
    private var size: CGSize = .zero
    private(set) var fitted: CGSize = .zero
    private var homeZoom: CGFloat = 1
    private var homeOffset: CGSize = .zero

    // 全图是最小倍率。初次打开按实际画布铺满，保留全图和放大视图之间的切换。
    func layout(size newSize: CGSize, geometry: FoodMapGeometry, focus: String, world: Bool) {
        guard let fit = geometry.viewTransform(size: newSize, zoom: 1, pan: .zero) else { return }
        let old = fitted
        let atHome = zoom == homeZoom && panOffset == bounded(homeOffset)
        size = newSize
        fitted = CGSize(width: geometry.extent.width * fit.a, height: geometry.extent.height * fit.d)
        let fill = max(size.width / fitted.width, size.height / fitted.height)
        homeZoom = min(Self.maxZoom, fill * (world ? 1.33 : 1.25))
        let center = geometry.anchors[focus] ?? .zero
        let scale = fit.a * homeZoom
        homeOffset = CGSize(width: -center.x * scale, height: -center.y * scale)
        // 省份靠海或位于边境时，保留更多内陆相邻产地。
        if !world {
            let inset = size.width * 0.25
            homeOffset.width -= min(inset, max(-inset, homeOffset.width))
        }
        if old.width == 0 || atHome {
            set(homeZoom, offset: homeOffset)
        } else {
            let ratio = fitted.width / old.width
            set(zoom, offset: CGSize(width: panOffset.width * ratio, height: panOffset.height * ratio))
        }
    }

    private func set(_ level: CGFloat, offset: CGSize) {
        zoom = level
        panOffset = bounded(offset)
    }

    private func bounded(_ offset: CGSize) -> CGSize {
        let dx = max(0, (fitted.width * zoom - size.width) / 2)
        let dy = max(0, (fitted.height * zoom - size.height) / 2)
        return CGSize(width: min(dx, max(-dx, offset.width)), height: min(dy, max(-dy, offset.height)))
    }

    // 保留稳定视口，页面重建时不带入边缘回弹的临时偏移。
    func remember(zoom: CGFloat, offset: CGSize) {
        set(min(Self.maxZoom, max(1, zoom)), offset: offset)
    }
}
