import SwiftUI

enum FoodMapRoute: Hashable {
    case china
    case place(String)
    case food(Int)
}

enum OriginScope: Hashable {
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

    var listScope: OriginScope?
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
    static let maxZoom: CGFloat = 24
    private(set) var zoom: CGFloat = 1
    private(set) var panOffset: CGSize = .zero
    private var panBase: CGSize = .zero
    private var pinchBase: CGFloat?
    private var size: CGSize = .zero
    private var fitted: CGSize = .zero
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
            focusMap()
        } else {
            let ratio = fitted.width / old.width
            set(zoom, offset: CGSize(width: panOffset.width * ratio, height: panOffset.height * ratio))
        }
    }

    func focusMap() { set(homeZoom, offset: homeOffset) }
    func showAll() { set(1, offset: .zero) }

    private func set(_ level: CGFloat, offset: CGSize) {
        pinchBase = nil
        zoom = level
        panOffset = bounded(offset)
        panBase = panOffset
    }

    private func bounded(_ offset: CGSize) -> CGSize {
        let dx = max(0, (fitted.width * zoom - size.width) / 2)
        let dy = max(0, (fitted.height * zoom - size.height) / 2)
        return CGSize(width: min(dx, max(-dx, offset.width)), height: min(dy, max(-dy, offset.height)))
    }

    func pan(_ translation: CGSize) {
        guard pinchBase == nil else { return }
        panOffset = bounded(CGSize(width: panBase.width + translation.width,
                                   height: panBase.height + translation.height))
    }

    func endPan() {
        if pinchBase == nil { panBase = panOffset }
    }

    func magnify(_ amount: CGFloat, anchor: CGPoint? = nil) {
        if pinchBase == nil { pinchBase = zoom; panBase = panOffset }
        let base = pinchBase ?? zoom
        zoom = min(Self.maxZoom, max(1, base * amount))
        let ratio = zoom / base
        let x = (anchor?.x ?? size.width / 2) - size.width / 2
        let y = (anchor?.y ?? size.height / 2) - size.height / 2
        panOffset = bounded(CGSize(width: x + (panBase.width - x) * ratio,
                                   height: y + (panBase.height - y) * ratio))
    }

    func endMagnify() { set(zoom, offset: panOffset) }

    func step(_ factor: CGFloat) {
        magnify(factor)
        endMagnify()
    }
}
