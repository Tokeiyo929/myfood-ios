import SwiftUI

struct FoodMapView: View {
    var body: some View {
        OriginOverview(scope: .world)
            .navigationDestination(for: FoodMapRoute.self) { route in
                switch route {
                case .china: OriginOverview(scope: .china)
                case .all: OriginOverview(scope: .all)
                case .place(let name): OriginFoodsView(place: name)
                case .food(let id): DetailView(recordId: id)
                }
            }
    }
}

private struct OriginOverview: View {
    let scope: OriginScope
    @State private var viewport = FoodMapViewport()
    @Environment(AppModel.self) private var app
    @Environment(\.colorScheme) private var scheme
    private var vm: FoodMapViewModel { app.foodMap }

    var body: some View {
        VStack(spacing: 0) {
            if vm.dataReady {
                if scope != .all {
                    mapCanvas
                        .aspectRatio(scope == .world ? 2.02 : 1.27, contentMode: .fit)
                        .frame(maxHeight: scope == .world ? 280 : 335)
                        .padding(.horizontal, 10)
                        .clipped()
                    mapControls
                }
                originList
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle(scope.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if scope == .world {
                ToolbarItem(placement: .topBarLeading) {
                    NavigationLink("全部产地", value: FoodMapRoute.all)
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                if vm.loading { ProgressView().controlSize(.small) }
                else { Button("刷新地图", systemImage: "arrow.clockwise") { Task { await vm.loadData() } } }
            }
        }
        .onAppear { vm.onAppear() }
    }

    private var originList: some View {
        let summary = vm.summary(for: scope)
        let total = summary.places.filter { $0 != FoodOrigin.missing }.count
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text(total == 0 ? "原产地" : "\(total) 个产地")
                    .font(.title3.bold())
                Spacer()
                Text("\(summary.count) 条记录").font(.subheadline).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            if !vm.statusText.isEmpty {
                Text(vm.statusText).font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 18)
            }
            Divider()
            if summary.places.isEmpty {
                VStack(spacing: 12) {
                    Text(scope == .all ? "还没有美食记录" : "还没有这个地区的记录").font(.headline)
                    Text("在食物详情填写原产地后，就能在这里看到。")
                        .font(.subheadline).foregroundStyle(.secondary)
                    if scope != .all, !vm.byOrigin.isEmpty {
                        NavigationLink("查看全部产地", value: FoodMapRoute.all)
                    }
                }
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(summary.places, id: \.self) { place in
                    let records = summary.records[place] ?? []
                    NavigationLink(value: scope.route(for: place)) {
                        HStack(spacing: 12) {
                            if scope != .all {
                                RoundedRectangle(cornerRadius: 2).fill(shade(records.count)).frame(width: 5, height: 34)
                            }
                            VStack(alignment: .leading, spacing: 4) {
                                Text(scope == .china && place == "中国" ? "未注明省份" : place).font(.body.weight(.medium)).lineLimit(1)
                                let names = previewNames(records)
                                Text(names.isEmpty ? "未命名" : names.joined(separator: "、"))
                                    .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer(minLength: 0)
                            Text("\(records.count)").monospacedDigit().foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 5)
                    }
                }
                .listStyle(.plain)
            }
        }
    }

    private func previewNames(_ records: [DecoratedRecord]) -> [String] {
        var names: [String] = []
        for food in records {
            let name = food.name.isEmpty ? food.brand : food.name
            if !name.isEmpty && !names.contains(name) { names.append(name) }
            if names.count == 3 { break }
        }
        return names
    }

    private func shade(_ count: Int) -> Color {
        if count == 0 { return Color(uiColor: .systemGray5) }
        let primary = scheme == .dark ? Color.mint : Theme.primary
        return primary.opacity(count > 9 ? 1 : count > 4 ? 0.82 : count > 1 ? 0.62 : 0.42)
    }

    private var mapCanvas: some View {
        GeometryReader { geo in
            let geometry = scope == .world ? FoodMapGeometry.world : FoodMapGeometry.china
            let transform = geometry.viewTransform(size: geo.size, zoom: viewport.zoom, pan: viewport.panOffset)
            let counts = vm.summary(for: scope).records.mapValues { $0.count }
            Canvas { ctx, _ in
                guard let transform else { return }
                ctx.concatenate(transform)
                let lineWidth = (scope == .world ? 0.48 : 0.85) / transform.a
                let border = Color(uiColor: .systemBackground)
                for (name, path) in geometry.paths {
                    ctx.fill(path, with: .color(shade(counts[name] ?? 0)), style: FillStyle(eoFill: true))
                    ctx.stroke(path, with: .color(border), lineWidth: lineWidth)
                }
                // 小岛和微型国家在全图上可能小于一个像素，放大后恢复轮廓。
                for (name, bounds) in geometry.mainBounds where counts[name] != nil {
                    guard bounds.width * bounds.height * transform.a * transform.a < 30 else { continue }
                    let r = 2.8 / transform.a
                    let dot = Path(ellipseIn: CGRect(x: bounds.midX - r, y: bounds.midY - r,
                                                     width: 2 * r, height: 2 * r))
                    ctx.fill(dot, with: .color(shade(counts[name] ?? 0)))
                    ctx.stroke(dot, with: .color(border), lineWidth: 0.7 / transform.a)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { location in
                if let transform, let name = geometry.place(at: location, transform: transform, counts: counts) {
                    app.mapPath.append(scope.route(for: name))
                }
            }
            .gesture(panZoomGesture(size: geo.size))
            .onGeometryChange(for: CGSize.self) { $0.size } action: { canvasSize = $0 }
        }
    }

    @State private var canvasSize: CGSize = .zero

    private var mapControls: some View {
        HStack(spacing: 0) {
            HStack(spacing: 4) {
                Text("少")
                ForEach([1, 2, 5, 10], id: \.self) { count in
                    RoundedRectangle(cornerRadius: 2).fill(shade(count)).frame(width: 17, height: 8)
                }
                Text("多")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("绿色越深，记录越多")
            Spacer()
            if viewport.zoom > 1 {
                zoomButton("arrow.counterclockwise", "复位地图") { viewport.resetViewport() }
            }
            zoomButton("minus", "缩小地图") {
                viewport.zoom = max(1, viewport.zoom / 1.5)
                viewport.pan(.zero, size: canvasSize)
                viewport.panBase = viewport.panOffset
            }
            .disabled(viewport.zoom <= 1)
            zoomButton("plus", "放大地图") { viewport.zoom = min(10, viewport.zoom * 1.5) }
                .disabled(viewport.zoom >= 10)
        }
        .padding(.leading, 18)
        .padding(.trailing, 6)
    }

    private func zoomButton(_ icon: String, _ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.body.weight(.medium)).frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(title)
    }

    // 拖动平移 + 双指捏合缩放（移植 zoom/pan；范围 1~10；平移基准累计）
    private func panZoomGesture(size: CGSize) -> some Gesture {
        SimultaneousGesture(
            DragGesture()
                .onChanged { g in
                    viewport.pan(g.translation, size: size)
                }
                .onEnded { g in
                    viewport.panBase = viewport.panOffset
                },
            MagnifyGesture()
                .onChanged { g in
                    viewport.magnify(g.magnification)
                }
                .onEnded { _ in
                    viewport.endMagnify()
                    viewport.pan(.zero, size: size)
                    viewport.panBase = viewport.panOffset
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
