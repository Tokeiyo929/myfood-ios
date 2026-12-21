import SwiftUI

struct FoodMapView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var vm = app.foodMap
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                regionButton("中国地图", active: vm.region == "china") { vm.switchRegion("china") }
                regionButton("欧洲地图", active: vm.region == "europe") { vm.switchRegion("europe") }
                Spacer()
            }
            .padding(.horizontal, 12)

            ZStack(alignment: .topLeading) {
                if vm.dataReady {
                    mapCanvas
                } else if vm.needsRefresh && !vm.loading {
                    Button("重新加载地图") { Task { await vm.loadData() } }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                VStack(alignment: .leading, spacing: 0) {
                    Text(vm.statusText).font(.system(size: 12)).foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(8)
            }
            .background(Color(UIColor.systemBackground))
        }
        .navigationTitle("地图")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("刷新地图", systemImage: "arrow.clockwise") { Task { await vm.loadData() } }
                    .disabled(vm.loading)
            }
        }
        .toast($vm.toast)
        .onAppear { vm.onAppear() }
    }

    private func regionButton(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13))
                .padding(.horizontal, 12).padding(.vertical, 5)
                .background(active ? Theme.primary : Color(.secondarySystemBackground), in: Capsule())
                .foregroundStyle(active ? Color.white : Theme.primary)
        }
        .buttonStyle(.plain)
    }

    private var mapCanvas: some View {
        GeometryReader { geo in
            let vm = app.foodMap
            let geometry = vm.geometry
            let zoom = vm.zoom
            let transform = geometry.viewTransform(size: geo.size, zoom: zoom, pan: vm.panOffset)
            let visited = vm.visitedProvinces
            let isEurope = vm.region == "europe"
            ZStack(alignment: .bottomTrailing) {
                Canvas { ctx, _ in
                    guard let transform else { return }
                    ctx.concatenate(transform)
                    // 变换同时缩放描边，换算回原先的屏幕线宽。
                    let lineWidth = 0.5 / zoom / transform.a
                    for (name, path) in geometry.paths {
                        let province = isEurope ? name : FoodMapGeometry.toFullName(name)
                        ctx.fill(path, with: .color(visited.contains(province) ? Color(red: 0.702, green: 0.616, blue: 0.859) : Color(white: 0.941)))
                        ctx.stroke(path, with: .color(Color(white: 0.8)), lineWidth: lineWidth)
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture { location in
                    if let transform, let name = geometry.province(at: location, transform: transform) {
                        vm.selectProvince(name)
                    }
                }
                .gesture(panZoomGesture(size: geo.size))

                VStack(spacing: 8) {
                    if zoom > 1 {
                        zoomButton("↺") { vm.resetViewport() }
                    }
                    zoomButton("＋") { app.foodMap.zoom = min(10, app.foodMap.zoom * 1.4) }
                    zoomButton("－") {
                        vm.zoom = max(1, vm.zoom / 1.4)
                        vm.pan(.zero, size: geo.size)
                        vm.panBase = vm.panOffset
                    }
                }
                .padding(.trailing, 10)
                .padding(.bottom, 16)
            }
        }
        .sheet(item: Bindable(app.foodMap).selectedProvinceItem) { province in
            DishPanelView(province: province.name)
        }
    }

    private func zoomButton(_ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(.blue)
                .frame(width: 44, height: 44)
                .accessibilityLabel(label == "＋" ? "放大地图" : label == "－" ? "缩小地图" : "复位地图")
                .background(Color(.systemBackground), in: Circle())
                .overlay(Circle().stroke(Color(white: 0.85)))
        }
        .buttonStyle(.plain)
    }

    // 拖动平移 + 双指捏合缩放（移植 zoom/pan；范围 1~10；平移基准累计）
    private func panZoomGesture(size: CGSize) -> some Gesture {
        SimultaneousGesture(
            DragGesture()
                .onChanged { g in
                    app.foodMap.pan(g.translation, size: size)
                }
                .onEnded { g in
                    app.foodMap.panBase = app.foodMap.panOffset
                },
            MagnifyGesture()
                .onChanged { g in
                    app.foodMap.magnify(g.magnification)
                }
                .onEnded { _ in
                    app.foodMap.endMagnify()
                    app.foodMap.pan(.zero, size: size)
                    app.foodMap.panBase = app.foodMap.panOffset
                }
        )
    }
}

// 省份面板模型（sheet item）
extension FoodMapViewModel {
    var selectedProvinceItem: ProvinceItem? {
        get { selectedProvince.map { ProvinceItem(name: $0) } }
        set { selectedProvince = newValue?.name }
    }
    var rankPresented: Bool {
        get { rankCategory != nil }
        set { if !newValue { rankCategory = nil } }
    }
}

struct ProvinceItem: Identifiable {
    let name: String
    var id: String { name }
}

// 特色美食面板（选中省份后出现）
struct DishPanelView: View {
    let province: String
    @Environment(AppModel.self) private var app

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("\(province) 的特色美食").font(.headline)
                Spacer()
                Button("完成") { app.foodMap.selectedProvince = nil }
            }
            if app.foodMap.selectedDishes.isEmpty {
                ContentUnavailableView("暂无特色美食", systemImage: "fork.knife")
            }
            ScrollView {
                VStack(spacing: 6) {
                    ForEach(app.foodMap.selectedDishes, id: \.name) { dish in
                        Button { app.foodMap.openRank(category: dish.name) } label: {
                            HStack {
                                Text(dish.name).font(.system(size: 14))
                                    .foregroundStyle(dish.visited ? Color(UIColor.label) : Color.secondary)
                                Spacer()
                                if dish.visited {
                                    Text("✓").font(.system(size: 12)).foregroundStyle(Theme.excellent)
                                } else {
                                    Text("未解锁").font(.system(size: 12)).foregroundStyle(Color.secondary)
                                }
                            }
                            .padding(.horizontal, 12).padding(.vertical, 10)
                            .background(dish.visited ? Color(.systemBackground) : Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 8))
                        }
                        .buttonStyle(.plain)
                        .disabled(!dish.visited)
                    }
                }
            }
        }
        .padding(.horizontal, 12).padding(.top, 14).padding(.bottom, 8)
        .presentationDetents([.height(300), .large])
        .presentationDragIndicator(.visible)
        .sheet(isPresented: Bindable(app.foodMap).rankPresented) {
            if let category = app.foodMap.rankCategory { RankSheetView(category: category) }
        }
    }
}

// 排行榜弹窗（长按拖拽交换排名；移植 RankModalView 简化为整行拖动）
struct RankSheetView: View {
    let category: String
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var foods: [DecoratedRecord] = []
    @State private var statusText = "拖动右侧手柄调整排名，松手后自动保存"
    @State private var saving = false
    @State private var toast: String?

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(statusText).font(.system(size: 12)).foregroundStyle(.secondary)
                List {
                    ForEach(Array(foods.enumerated()), id: \.element.id) { idx, row in
                        let f = row.record
                        HStack(spacing: 12) {
                            Text("\(idx + 1)")
                                .font(.system(size: 16, weight: .medium))
                                .foregroundStyle(Theme.primary)
                                .frame(width: 24)
                            RemoteImage(path: f["image_path"] as? String)
                                .frame(width: 44, height: 44)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(row.name.isEmpty ? "未命名" : row.name).font(.system(size: 15, weight: .medium))
                                Text(f["brand_name"] as? String ?? "").font(.system(size: 12)).foregroundStyle(.secondary)
                            }
                            Spacer()
                        }
                        .padding(.vertical, 4)
                    }
                    .onMove { from, to in
                        guard !saving else { return }
                        saving = true
                        foods.move(fromOffsets: from, toOffset: to)
                        Task { await apply() }
                    }
                }
                .listStyle(.plain)
                .environment(\.editMode, .constant(.active))
                .disabled(saving)
            }
            .padding(.horizontal, 12)
            .navigationTitle("\(category) · 排行榜")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }.disabled(saving)
                }
            }
            .toast($toast)
        }
        .onAppear { foods = app.foodMap.rankFoods.map { DecoratedRecord(record: $0) } }
        .interactiveDismissDisabled(saving)
        .presentationDetents([.large])
    }

    private func apply() async {
        statusText = "保存中…"
        defer { saving = false }
        do {
            try await app.foodMap.applyRankOrder(list: foods.map(\.record), cat: category)
            statusText = "已保存，可继续拖动调整排名"
        } catch {
            app.foodMap.openRank(category: category)
            foods = app.foodMap.rankFoods.map { DecoratedRecord(record: $0) }
            statusText = "排名未全部保存，已恢复到最近保存的顺序"
            toast = error.localizedDescription
        }
    }
}
