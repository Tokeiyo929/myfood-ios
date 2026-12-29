import SwiftUI

enum FoodMapRoute: Hashable {
    case place(String)
    case food(Int)
}

@MainActor
@Observable
final class FoodMapViewModel {
    var region = "china"
    private(set) var byOrigin: [String: [DecoratedRecord]] = [:]
    private(set) var places: [String] = []
    private(set) var recordCount = 0
    var statusText = ""
    var dataReady = false
    var loading = false
    var needsRefresh = true
    var zoom: CGFloat = 1
    var panOffset: CGSize = .zero
    var panBase: CGSize = .zero
    private var pinchBase: CGFloat?
    var mapReady: Bool { dataReady }
    var geometry: FoodMapGeometry { region == "europe" ? .europe : .china }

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
        for record in records {
            let place = FoodOrigin.group(record["origin_country"] as? String)
            grouped[place, default: []].append(RecordDecorator.decorate(record))
        }
        byOrigin = grouped
        updatePlaces()
    }

    private func updatePlaces() {
        let scope = region == "europe" ? FoodOrigin.europe : FoodOrigin.china
        places = byOrigin.keys.filter { region == "all" || scope.contains($0) }.sorted { a, b in
            if a == FoodOrigin.missing || b == FoodOrigin.missing { return b == FoodOrigin.missing && a != b }
            let left = byOrigin[a]?.count ?? 0
            let right = byOrigin[b]?.count ?? 0
            return left == right ? a.localizedStandardCompare(b) == .orderedAscending : left > right
        }
        recordCount = places.reduce(0) { $0 + (byOrigin[$1]?.count ?? 0) }
    }

    func switchRegion(_ r: String) {
        guard r != region else { return }
        region = r
        resetViewport()
        updatePlaces()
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
}
