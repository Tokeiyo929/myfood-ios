import SwiftUI

struct FoodMapView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.colorScheme) private var scheme
    private var vm: FoodMapViewModel { app.foodMap }

    var body: some View {
        VStack(spacing: 0) {
            Picker("地图范围", selection: Binding(get: { vm.region }, set: { vm.switchRegion($0) })) {
                Text("中国").tag("china")
                Text("欧洲").tag("europe")
                Text("全部产地").tag("all")
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            if vm.dataReady {
                if vm.region != "all" {
                    mapCanvas
                        .containerRelativeFrame(.vertical) { height, _ in min(height * 0.44, 355) }
                        .padding(.horizontal, 10)
                        .clipped()
                }
                originList
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle("美食地图")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if vm.loading { ProgressView().controlSize(.small) }
                else { Button("刷新地图", systemImage: "arrow.clockwise") { Task { await vm.loadData() } } }
            }
        }
        .navigationDestination(for: FoodMapRoute.self) { route in
            switch route {
            case .place(let name): OriginFoodsView(place: name)
            case .food(let id): DetailView(recordId: id)
            }
        }
        .onAppear { vm.onAppear() }
    }

    private var originList: some View {
        let total = vm.places.filter { $0 != FoodOrigin.missing }.count
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text(total == 0 ? "原产地" : "\(total) 个产地")
                    .font(.title3.bold())
                Spacer()
                Text("\(vm.recordCount) 条记录").font(.subheadline).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            if !vm.statusText.isEmpty {
                Text(vm.statusText).font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 18)
            }
            Divider()
            if vm.places.isEmpty {
                VStack(spacing: 12) {
                    Text(vm.region == "all" ? "还没有美食记录" : "还没有这个地区的记录").font(.headline)
                    Text("在食物详情填写原产地后，就能在这里看到。")
                        .font(.subheadline).foregroundStyle(.secondary)
                    if vm.region != "all", !vm.byOrigin.isEmpty {
                        Button("查看全部产地") { vm.switchRegion("all") }
                    }
                }
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(vm.places, id: \.self) { place in
                    let records = vm.byOrigin[place] ?? []
                    NavigationLink(value: FoodMapRoute.place(place)) {
                        HStack(spacing: 12) {
                            if vm.region != "all" {
                                RoundedRectangle(cornerRadius: 2).fill(shade(records.count)).frame(width: 5, height: 34)
                            }
                            VStack(alignment: .leading, spacing: 4) {
                                Text(place).font(.body.weight(.medium)).lineLimit(1)
                                let names = records.lazy.map { $0.name.isEmpty ? $0.brand : $0.name }.filter { !$0.isEmpty }.prefix(3)
                                Text(names.isEmpty ? "未命名" : names.joined(separator: "、"))
                                    .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer(minLength: 0)
                            Text("\(records.count)").monospacedDigit().foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 5)
                    }
                }
                .id(vm.region)
                .listStyle(.plain)
            }
        }
    }

    private func shade(_ count: Int) -> Color {
        if count == 0 { return Color(uiColor: .systemGray5) }
        let primary = scheme == .dark ? Color.mint : Theme.primary
        return primary.opacity(count > 9 ? 1 : count > 4 ? 0.82 : count > 1 ? 0.62 : 0.42)
    }

    private var mapCanvas: some View {
        GeometryReader { geo in
            let vm = app.foodMap
            let geometry = vm.geometry
            let zoom = vm.zoom
            let transform = geometry.viewTransform(size: geo.size, zoom: zoom, pan: vm.panOffset)
            let counts = vm.byOrigin.mapValues { $0.count }
            ZStack(alignment: .bottomTrailing) {
                Canvas { ctx, _ in
                    guard let transform else { return }
                    ctx.concatenate(transform)
                    // 变换同时缩放描边，换算回原先的屏幕线宽。
                    let lineWidth = 0.85 / transform.a
                    for (name, path) in geometry.paths {
                        ctx.fill(path, with: .color(shade(counts[name] ?? 0)))
                        ctx.stroke(path, with: .color(Color(uiColor: .systemBackground)), lineWidth: lineWidth)
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture { location in
                    if let transform, let name = geometry.province(at: location, transform: transform) {
                        app.mapPath.append(.place(name))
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
                .padding(.trailing, 4)
                .padding(.bottom, 6)
            }
        }
    }

    private func zoomButton(_ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(Theme.primary)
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

private struct OriginFoodsView: View {
    let place: String
    @Environment(AppModel.self) private var app

    var body: some View {
        let records = app.foodMap.byOrigin[place] ?? []
        Group {
            if records.isEmpty {
                ContentUnavailableView("还没有记录", systemImage: "mappin",
                                       description: Text("填写原产地后，相应的食物会出现在这里。"))
            } else {
                List(records, id: \.id) { food in
                    NavigationLink(value: FoodMapRoute.food(food.id)) {
                        HStack(spacing: 12) {
                            RemoteImage(path: food.imagePath).frame(width: 60, height: 60)
                            VStack(alignment: .leading, spacing: 5) {
                                Text(food.displayTitle).lineLimit(2)
                                let origin = food.record["origin_country"] as? String ?? ""
                                let date = (food.record["modify_at"] as? [String])?.last ?? ""
                                Text([origin, date].filter { !$0.isEmpty }.joined(separator: " · "))
                                    .font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                            }
                        }
                        .padding(.vertical, 3)
                    }
                }
                .listStyle(.plain)
            }
        }
        .navigationTitle(place)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { if app.foodMap.needsRefresh { app.foodMap.rebuild() } }
    }
}
