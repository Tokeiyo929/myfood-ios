import SwiftUI
import MapKit

// 轨迹 tab（原 UIKit MapViewController + TrackDaysViewController 移植）：
// iOS17 SwiftUI Map + 折线；首屏展示完整轨迹，拖动后保留视角
@MainActor
@Observable
final class TrackViewModel {
    var viewDay: String? // nil = 今天
    private var generation = 0
    private var loadedDay: String?
    var coords: [CLLocationCoordinate2D] = []
    var statusText = "加载中…"
    var loaded = false

    func load(day: String?) async {
        generation += 1
        let request = generation
        let dayString = day ?? OfflineStore.todayString()
        if loadedDay != dayString || viewDay != day {
            coords = []
            loaded = false
            statusText = "加载中…"
        }
        viewDay = day
        loadedDay = dayString
        do {
            let pts = try await API.getTrackPoints(day: dayString)
            guard generation == request, !Task.isCancelled else { return }
            OfflineStore.saveTrackPoints(pts, day: dayString)
            apply(pts, day: dayString, offline: false)
        } catch {
            guard generation == request, !Task.isCancelled else { return }
            if isNetworkError(error) {
                apply(OfflineStore.cachedTrackPoints(day: dayString), day: dayString, offline: true)
            } else {
                statusText = error.localizedDescription
                loaded = true
            }
        }
    }

    private func apply(_ points: [[String: Any]], day: String, offline: Bool) {
        let pending = TrackRecorder.shared.pendingPoints(day: day)
        let merged = pending.isEmpty ? points : Self.merge(points, pending: pending)
        coords = merged.compactMap { p in
            guard let lat = p["lat"] as? Double, let lng = p["lng"] as? Double else { return nil }
            return Self.coordinate(lat: lat, lng: lng)
        }
        let prefix = offline ? "离线轨迹 · " : ""
        statusText = prefix + (coords.isEmpty ? "暂无轨迹" : "\(coords.count) 个定位点")
        loaded = true
    }

    static func merge(_ points: [[String: Any]], pending: [[String: Any]]) -> [[String: Any]] {
        func timestamp(_ point: [String: Any]) -> Double {
            if let value = point["ts"] as? Double { return value }
            return Double(point["ts"] as? String ?? "") ?? 0
        }
        var seen = Set(points.map(timestamp))
        let extra = pending.filter { seen.insert(timestamp($0)).inserted }
        return (points + extra).sorted { timestamp($0) < timestamp($1) }
    }

    static func coordinate(lat: Double, lng: Double) -> CLLocationCoordinate2D {
        let gcj = GCJConverter.wgs84ToGcj02(lat: lat, lng: lng)
        return CLLocationCoordinate2D(latitude: gcj.lat, longitude: gcj.lng)
    }

    func appendLivePoint() {
        guard loaded, viewDay == nil, let point = TrackRecorder.shared.latestPoint else { return }
        if loadedDay != OfflineStore.todayString() {
            Task { await load(day: nil) }
            return
        }
        let next = Self.coordinate(lat: point.lat, lng: point.lng)
        if let last = coords.last, last.latitude == next.latitude && last.longitude == next.longitude { return }
        coords.append(next)
        statusText = "\(coords.count) 个定位点"
    }

    // 录制中状态（今天页）
    var recorderStatus: String {
        if let error = TrackRecorder.shared.lastError { return error }
        let offlineMark = NetworkMonitor.shared.isOnline ? "" : " · 离线(底图可能空白)"
        if TrackRecorder.shared.isTracking {
            return "记录中\(offlineMark)"
        }
        return "未记录\(offlineMark)"
    }
}

@MainActor
@Observable
final class TrackDaysViewModel {
    var days: [[String: Any]] = []
    private var generation = 0
    var loaded = false
    var toast: String?

    func load() async {
        generation += 1
        let request = generation
        do {
            let fetched = try await API.getTrackDays()
            guard request == generation, !Task.isCancelled else { return }
            OfflineStore.saveTrackDays(fetched)
            days = Self.mergingPending(server: fetched)
            loaded = true
        } catch {
            guard request == generation, !Task.isCancelled else { return }
            guard isNetworkError(error) else { toast = error.localizedDescription; loaded = true; return }
            // 断网兜底：历史日期缓存 + 未上传点聚合出的天
            let cached = Self.mergingPending(server: OfflineStore.cachedTrackDays())
            loaded = true
            if !cached.isEmpty {
                days = cached
                toast = "离线数据（可能不是最新）"
            } else {
                toast = error.localizedDescription
            }
        }
    }

    // 服务端按天统计合并本机未上传点（主要是今天），断网也能看到当天轨迹
    static func mergingPending(server: [[String: Any]]) -> [[String: Any]] {
        var result = server
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        var pendingByDay: [String: Int] = [:]
        for p in TrackRecorder.shared.allPendingPoints() {
            guard let ts = p["ts"] as? Double else { continue }
            let day = f.string(from: Date(timeIntervalSince1970: ts / 1000))
            pendingByDay[day, default: 0] += 1
        }
        guard !pendingByDay.isEmpty else { return result }
        for i in result.indices {
            let day = result[i]["day"] as? String ?? ""
            let base = result[i]["points"] as? Int ?? 0
            if let extra = pendingByDay.removeValue(forKey: day) {
                result[i]["points"] = base + extra
            }
        }
        for (day, count) in pendingByDay {
            result.append(["day": day, "points": count])
        }
        return result.sorted { ($0["day"] as? String ?? "") > ($1["day"] as? String ?? "") }
    }
}

struct TrackRootView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var app = app
        NavigationStack(path: $app.daysPath) {
            TrackView()
                .navigationDestination(for: TrackDestination.self) { dest in
                    switch dest {
                    case .days: TrackDaysView()
                    case .day(let day): TrackView(day: day)
                    }
                }
        }
    }
}

enum TrackDestination: Hashable {
    case days
    case day(String)
}

// 轨迹 tab 根页（今天）：地图为主 + 每日记录入口（二级页）
struct TrackView: View {
    @Environment(AppModel.self) private var app
    var day: String?
    // 相机位置交给 Map 双向绑定（用户拖动不再被每次刷新拉回）；初始机位只设一次
    @State private var camera: MapCameraPosition = .automatic
    @State private var didCenter = false

    private var vm: TrackViewModel { day == nil ? app.tracks : app.dayVM }

    var body: some View {
        ZStack(alignment: .topLeading) {
            if vm.loaded && day == vm.viewDay {
                mapSection
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Text(day == nil ? "\(vm.recorderStatus) · \(vm.statusText)" : vm.statusText)
                .font(.system(size: 12))
                .padding(6)
                .background(Color(.systemBackground).opacity(0.9), in: RoundedRectangle(cornerRadius: 6))
                .padding(8)
        }
        .navigationTitle(day.map { "轨迹 · \($0)" } ?? "轨迹")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("刷新轨迹", systemImage: "arrow.clockwise") {
                    Task { await vm.load(day: day); centerOnInitial() }
                }
            }
            if day == nil {
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink(value: TrackDestination.days) {
                        Text("每日记录").font(.system(size: 15))
                    }
                }
            }
        }
        .task(id: day) {
            await vm.load(day: day)
            guard !Task.isCancelled else { return }
            centerOnInitial()
        }
        .onChange(of: TrackRecorder.shared.latestPoint?.ts) { _, _ in
            if day == nil { vm.appendLivePoint(); centerOnInitial() }
        }
    }

    private func centerOnInitial() {
        guard !didCenter, !camera.positionedByUser else { return }
        if vm.coords.count > 1 {
            let bounds = MKPolyline(coordinates: vm.coords, count: vm.coords.count).boundingMapRect
            camera = .rect(bounds.insetBy(dx: -max(bounds.width * 0.15, 300), dy: -max(bounds.height * 0.15, 300)))
            didCenter = true
        } else if let center = vm.coords.first ?? (day == nil ? TrackRecorder.shared.lastKnownCoordinate : nil) {
            camera = .region(MKCoordinateRegion(center: center, latitudinalMeters: 800, longitudinalMeters: 800))
            didCenter = true
        }
    }

    private var mapSection: some View {
        Map(position: $camera) {
            if vm.coords.count == 1, let point = vm.coords.first {
                Marker("定位点", coordinate: point)
            } else if !vm.coords.isEmpty {
                MapPolyline(coordinates: vm.coords)
                    .stroke(Theme.primary, style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
            }
            UserAnnotation()
        }
        .mapControls {
            MapUserLocationButton() // 右下角「回到自身位置」，点击后还会跟随移动
        }
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .padding(8)
    }
}

// 每日记录列表（二级页）
private struct TrackDayRow {
    let day: String
    let points: Int
    init(_ row: [String: Any]) {
        day = row["day"] as? String ?? ""
        points = row["points"] as? Int ?? 0
    }
}

struct TrackDaysView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var days = app.days
        List {
            if app.days.days.isEmpty {
                Text(app.days.loaded ? "还没有轨迹记录\n轨迹在 App 启动后自动记录" : "加载中…")
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)
            }
            ForEach(app.days.days.map { TrackDayRow($0) }, id: \.day) { row in
                let day = row.day
                NavigationLink(value: TrackDestination.day(day)) {
                    HStack {
                        Text(day)
                        Spacer()
                        Text("\(row.points) 个定位点").foregroundStyle(.secondary)
                    }
                }
            }
        }
        .navigationTitle("每日记录")
        .navigationBarTitleDisplayMode(.inline)
        .toast($days.toast)
        .task { await app.days.load() }
        .refreshable { await app.days.load() }
    }
}
