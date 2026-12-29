import SwiftUI

struct FoodMapView: View {
    var body: some View {
        OriginOverview(scope: .world)
            .navigationDestination(for: FoodMapRoute.self) { route in
                switch route {
                case .china: OriginOverview(scope: .china)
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

    @State private var pendingRoute: FoodMapRoute?

    private var showingList: Binding<Bool> {
        Binding(get: {
            vm.listScope == scope || (scope == .world && vm.listScope == .all)
        }, set: { visible in
            if !visible { vm.listScope = nil }
        })
    }

    var body: some View {
        Group {
            if vm.dataReady {
                mapCanvas
                    .overlay(alignment: .bottomTrailing) { mapControls.padding(14) }
                    .overlay(alignment: .bottomLeading) { listButton.padding(14) }
                    .overlay(alignment: .top) {
                        if !vm.statusText.isEmpty {
                            Text(vm.statusText).font(.footnote).padding(10)
                                .background(.regularMaterial, in: Capsule()).padding(.top, 8)
                        }
                    }
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle(scope.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if vm.loading { ProgressView().controlSize(.small) }
                else { Button("刷新地图", systemImage: "arrow.clockwise") { Task { await vm.loadData() } } }
            }
        }
        .sheet(isPresented: showingList, onDismiss: {
            if let route = pendingRoute {
                pendingRoute = nil
                app.mapPath.append(route)
            }
        }) {
            NavigationStack {
                VStack(spacing: 0) {
                    if scope == .world {
                        Picker("列表范围", selection: Binding(get: { vm.listScope ?? .world }, set: { vm.listScope = $0 })) {
                            Text("国家和地区").tag(OriginScope.world)
                            Text("全部产地").tag(OriginScope.all)
                        }
                        .pickerStyle(.segmented)
                        .padding(.horizontal, 16)
                    }
                    originList(scope: vm.listScope ?? scope)
                }
                .navigationTitle(scope == .china ? "国内产地" : "产地列表")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") { vm.listScope = nil }
                    }
                }
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .onAppear { vm.onAppear() }
    }

    private var listButton: some View {
        let summary = vm.summary(for: scope)
        return Button {
            vm.listScope = summary.count == 0 && scope == .world ? .all : scope
        } label: {
            HStack(spacing: 9) {
                Image(systemName: "list.bullet").font(.body.weight(.semibold))
                if summary.count > 0 {
                    Text("\(summary.places.count) 个产地").font(.subheadline.weight(.semibold))
                    Text("\(summary.count) 条记录").font(.subheadline).foregroundStyle(.secondary)
                } else {
                    Text("产地列表").font(.subheadline.weight(.semibold))
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .padding(.horizontal, 16)
            .frame(minHeight: 46)
            .background(.regularMaterial, in: Capsule())
            .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
        }
        .buttonStyle(.plain)
        .accessibilityHint("打开产地列表")
        .padding(.trailing, 58)
    }

    private func originList(scope: OriginScope) -> some View {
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
            Divider()
            if summary.places.isEmpty {
                VStack(spacing: 12) {
                    Text(scope == .all ? "还没有美食记录" : "还没有这个地区的记录").font(.headline)
                    Text("在食物详情填写原产地后，就能在这里看到。")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(summary.places, id: \.self) { place in
                    let records = summary.records[place] ?? []
                    Button {
                        pendingRoute = scope.route(for: place)
                        vm.listScope = nil
                    } label: {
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
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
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
        if count == 0 { return scheme == .dark ? Color(white: 0.22) : Color(red: 0.95, green: 0.95, blue: 0.92) }
        let primary = scheme == .dark ? Color.mint : Theme.primary
        return primary.opacity(count > 9 ? 1 : count > 4 ? 0.82 : count > 1 ? 0.62 : 0.42)
    }

    private struct MapLabel: Identifiable {
        let id: String
        let count: Int
        let frame: CGRect
    }

    // 数量多的产地优先。缩放、平移后按屏幕坐标重新避让，相邻标签不重叠。
    private func labels(geometry: FoodMapGeometry, summary: OriginSummary, size: CGSize,
                        transform: CGAffineTransform?) -> [MapLabel] {
        guard let transform, viewport.zoom > 1.4 else { return [] }
        let visible = CGRect(origin: .zero, size: size).insetBy(dx: 6, dy: 8)
        let controls = CGRect(x: size.width - 70, y: size.height - 173, width: 70, height: 173)
        let list = CGRect(x: 0, y: size.height - 70, width: 255, height: 70)
        var result: [MapLabel] = []
        let largeRegions = geometry.mainBounds.compactMap { name, bounds -> String? in
            guard summary.records[name] == nil,
                  bounds.width * transform.a > CGFloat(max(78, name.count * 22)),
                  bounds.height * transform.a > 55 else { return nil }
            return name
        }
        for name in summary.places + largeRegions {
            guard let anchor = geometry.anchors[name] else { continue }
            let count = summary.records[name]?.count ?? 0
            let point = anchor.applying(transform)
            let width = CGFloat(count == 0 ? name.count * 13 : 23 + name.count * 13 + String(count).count * 8)
            let rect = CGRect(x: point.x - width / 2, y: point.y - 14, width: width, height: 28)
            guard visible.contains(rect), !controls.intersects(rect), !list.intersects(rect),
                  !result.contains(where: { $0.frame.insetBy(dx: -5, dy: -5).intersects(rect) }) else { continue }
            result.append(MapLabel(id: name, count: count, frame: rect))
        }
        return result
    }

    private var mapCanvas: some View {
        GeometryReader { geo in
            let geometry = scope == .world ? FoodMapGeometry.world : FoodMapGeometry.china
            let summary = vm.summary(for: scope)
            let transform = geometry.viewTransform(size: geo.size, zoom: viewport.zoom, pan: viewport.panOffset)
            let counts = summary.records.mapValues { $0.count }
            let markers = labels(geometry: geometry, summary: summary, size: geo.size, transform: transform)
            ZStack(alignment: .topLeading) {
                Canvas { ctx, size in
                    guard let transform else { return }
                    drawMap(context: ctx, size: size, geometry: geometry, transform: transform, counts: counts)
                }
                ForEach(markers) { marker in
                    Group {
                        if marker.count == 0 {
                            Text(marker.id)
                                .foregroundStyle(.secondary)
                        } else {
                            HStack(spacing: 5) {
                                Text(marker.id)
                                Text("\(marker.count)").monospacedDigit().foregroundStyle(scheme == .dark ? Color.mint : Theme.primary)
                            }
                            .frame(width: marker.frame.width, height: marker.frame.height)
                            .background(Color(uiColor: .systemBackground).opacity(0.95), in: Capsule())
                            .shadow(color: .black.opacity(0.16), radius: 3, y: 1)
                        }
                    }
                    .font(.system(size: 12, weight: marker.count == 0 ? .medium : .semibold))
                    .lineLimit(1)
                    .position(x: marker.frame.midX, y: marker.frame.midY)
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { app.mapPath.append(scope.route(for: marker.id)) }
                }
            }
            .background(scheme == .dark ? Color(red: 0.07, green: 0.14, blue: 0.18) : Color(red: 0.83, green: 0.91, blue: 0.94))
            .clipped()
            .contentShape(Rectangle())
            .onTapGesture { location in
                guard let transform else { return }
                let label = markers.first { $0.frame.contains(location) }
                if let name = label?.id ?? geometry.place(at: location, transform: transform, counts: counts) {
                    app.mapPath.append(scope.route(for: name))
                }
            }
            .gesture(panZoomGesture(size: geo.size))
            .onChange(of: geo.size, initial: true) { _, size in
                let focus = summary.places.first(where: { geometry.anchors[$0] != nil })
                viewport.layout(size: size, geometry: geometry, focus: focus ?? (scope == .world ? "中国" : "湖北"),
                                world: scope == .world)
            }
        }
    }

    private func drawMap(context: GraphicsContext, size: CGSize, geometry: FoodMapGeometry,
                         transform: CGAffineTransform, counts: [String: Int]) {
        var ctx = context
        ctx.concatenate(transform)
        let visible = CGRect(origin: .zero, size: size).applying(transform.inverted())
        let border = scheme == .dark ? Color(white: 0.1) : Color.white
        let lineWidth = (transform.a * geometry.extent.width > 800 ? 1.1 : 0.55) / transform.a
        for (name, path) in geometry.paths where path.boundingRect.intersects(visible) {
            ctx.fill(path, with: .color(shade(counts[name] ?? 0)), style: FillStyle(eoFill: true))
            ctx.stroke(path, with: .color(border), lineWidth: lineWidth)
        }
        for (name, bounds) in geometry.mainBounds where counts[name] != nil {
            guard bounds.width * bounds.height * transform.a * transform.a < 30 else { continue }
            let r = 2.8 / transform.a
            let dot = Path(ellipseIn: CGRect(x: bounds.midX - r, y: bounds.midY - r, width: 2 * r, height: 2 * r))
            ctx.fill(dot, with: .color(shade(counts[name] ?? 0)))
            ctx.stroke(dot, with: .color(border), lineWidth: 0.7 / transform.a)
        }
    }

    private var mapControls: some View {
        VStack(spacing: 10) {
            Button {
                if viewport.zoom > 1 { viewport.showAll() } else { viewport.focusMap() }
            } label: {
                Text(viewport.zoom > 1 ? "全图" : "聚焦")
                    .font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.65)
                    .frame(width: 46, height: 46).contentShape(Circle())
            }
            .background(.regularMaterial, in: Circle())
            VStack(spacing: 0) {
                zoomButton("plus", "放大地图") { viewport.step(1.5) }
                    .disabled(viewport.zoom >= FoodMapViewport.maxZoom)
                Divider().frame(width: 32)
                zoomButton("minus", "缩小地图") { viewport.step(1 / 1.5) }
                    .disabled(viewport.zoom <= 1)
            }
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
        }
        .tint(scheme == .dark ? Color.mint : Theme.primary)
        .shadow(color: .black.opacity(0.12), radius: 5, y: 2)
    }

    private func zoomButton(_ icon: String, _ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.body.weight(.semibold)).frame(width: 46, height: 46)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(title)
    }

    private func panZoomGesture(size: CGSize) -> some Gesture {
        SimultaneousGesture(
            DragGesture()
                .onChanged { viewport.pan($0.translation) }
                .onEnded { _ in viewport.endPan() },
            MagnifyGesture()
                .onChanged { gesture in
                    let anchor = CGPoint(x: gesture.startAnchor.x * size.width, y: gesture.startAnchor.y * size.height)
                    viewport.magnify(gesture.magnification, anchor: anchor)
                }
                .onEnded { _ in viewport.endMagnify() }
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
