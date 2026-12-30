import SwiftUI
import UIKit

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

    var body: some View {
        let vm = app.foodMap
        Group {
            if vm.dataReady {
                OriginMapSurface(scope: scope, summary: vm.summary(for: scope), viewport: viewport) { place in
                    app.mapPath.append(scope.route(for: place))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle(scope.title)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { vm.onAppear() }
    }
}

private struct OriginMapSurface: UIViewRepresentable {
    let scope: OriginScope
    let summary: OriginSummary
    let viewport: FoodMapViewport
    let select: (String) -> Void

    func makeUIView(context: Context) -> FoodMapSurface {
        FoodMapSurface(scope: scope, viewport: viewport)
    }

    func updateUIView(_ view: FoodMapSurface, context: Context) {
        view.update(summary: summary, select: select)
    }
}

// 地图图层跟随滚动内容一起合成。滚动回调只记位置，不在主线程重新描画地图。
private final class FoodTileLayer: CATiledLayer {
    override class func fadeDuration() -> CFTimeInterval { 0 }
}

// CATiledLayer 可并发请求多个分块。渲染时仅读取不可变的几何和已解析的颜色。
private final class FoodTileRenderer: NSObject, CALayerDelegate, @unchecked Sendable {
    private let regions: [(path: CGPath, box: CGRect, color: CGColor)]
    private let points: [(box: CGRect, color: CGColor)]
    private let ocean: CGColor
    private let border: CGColor
    private let transform: CGAffineTransform
    private let size: CGSize
    private let screenScale: CGFloat

    #if DEBUG
    private let statsLock = NSLock()
    private var jobs = (tiles: 0, main: 0)

    func drawCounts() -> (tiles: Int, main: Int) {
        statsLock.lock()
        defer { statsLock.unlock() }
        return jobs
    }
    #endif

    @MainActor
    init(geometry: FoodMapGeometry, counts: [String: Int], size: CGSize, scale: CGFloat,
         transform: CGAffineTransform, ocean: CGColor, dark: Bool) {
        self.size = size
        self.screenScale = scale
        self.transform = transform
        self.ocean = ocean
        border = (dark ? UIColor(white: 0.1, alpha: 1) : .white).cgColor
        let land = dark ? UIColor(white: 0.22, alpha: 1) : UIColor(red: 0.90, green: 0.91, blue: 0.88, alpha: 1)
        let primary = UIColor(dark ? Color.mint : Theme.primary)
        let colors = counts.mapValues { n in
            primary.withAlphaComponent(n > 9 ? 1 : n > 4 ? 0.82 : n > 1 ? 0.62 : 0.42).cgColor
        }
        regions = geometry.paths.map { region in
            (region.path.cgPath, region.path.boundingRect, colors[region.name] ?? land.cgColor)
        }
        points = geometry.mainBounds.compactMap { name, box in
            guard let color = colors[name] else { return nil }
            return (box, color)
        }
        super.init()
    }

    func draw(_ layer: CALayer, in ctx: CGContext) {
        #if DEBUG
        statsLock.lock()
        jobs.tiles += 1
        if Thread.isMainThread { jobs.main += 1 }
        statsLock.unlock()
        #endif
        paint(ctx)
    }

    // 较小的常驻缩略图覆盖整个内容区域，避免高速滚动时出现空白格。
    func preview() -> CGImage? {
        let scale = min(screenScale * 1.5, 1600 / max(size.width, size.height))
        let width = Int(ceil(size.width * scale)), height = Int(ceil(size.height * scale))
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: CGFloat(width) / size.width, y: -CGFloat(height) / size.height)
        paint(ctx)
        return ctx.makeImage()
    }

    private func paint(_ ctx: CGContext) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.setFillColor(ocean)
        ctx.fill(ctx.boundingBoxOfClipPath)
        let zoom = hypot(ctx.ctm.a, ctx.ctm.b) / screenScale
        let scale = transform.a * zoom
        guard scale > 0 else { return }
        ctx.concatenate(transform)
        let visible = ctx.boundingBoxOfClipPath.insetBy(dx: -4 / scale, dy: -4 / scale)
        ctx.setStrokeColor(border)
        ctx.setLineWidth((size.width * zoom > 800 ? 1.1 : 0.55) / scale)
        ctx.setLineJoin(.round)
        for (path, box, color) in regions where box.intersects(visible) {
            ctx.setFillColor(color)
            ctx.addPath(path)
            ctx.drawPath(using: .eoFillStroke)
        }
        ctx.setLineWidth(0.7 / scale)
        for (box, color) in points where box.intersects(visible) && box.width * box.height * scale * scale < 30 {
            let r = 2.8 / scale
            ctx.setFillColor(color)
            ctx.addEllipse(in: CGRect(x: box.midX - r, y: box.midY - r, width: r * 2, height: r * 2))
            ctx.drawPath(using: .fillStroke)
        }
    }
}

#if DEBUG
private final class MapDisplayProbe: NSObject {
    private(set) var frames = 0
    private(set) var missed = 0
    private var lastTarget: CFTimeInterval?

    @objc func frame(_ link: CADisplayLink) {
        let interval = link.targetTimestamp - link.timestamp
        if let lastTarget, interval > 0 {
            missed += max(0, Int(((link.timestamp - lastTarget) / interval).rounded()))
        }
        lastTarget = link.targetTimestamp
        frames += 1
    }
}
#endif

final class FoodMapSurface: UIView, UIScrollViewDelegate {
    private let scroll = UIScrollView()
    private let content = UIView()
    private let geometry: FoodMapGeometry
    private let viewport: FoodMapViewport
    private let world: Bool
    private var counts: [String: Int] = [:]
    private var focus: String
    private var selectPlace: ((String) -> Void)?
    private var configuring = false
    private var lastSize: CGSize = .zero
    private var tiles: FoodTileLayer?
    private var renderer: FoodTileRenderer?
    private let overviewLayer = CALayer()

    #if DEBUG
    private(set) static weak var smokeWorld: FoodMapSurface?
    var renderedTiles: CATiledLayer? { tiles }

    // 在真实可见的地图上连续移动滚动视口，记录每轮回调耗时，供模拟器回归比较。
    func smokePan() async throws -> CGPoint {
        let start = scroll.contentOffset
        let destination = max(0, start.x - bounds.width * 0.95)
        guard let original = tiles, start.x > destination else { throw APIError(message: "地图未准备好平移") }
        let probe = MapDisplayProbe()
        let link = CADisplayLink(target: probe, selector: #selector(MapDisplayProbe.frame(_:)))
        link.add(to: .main, forMode: .common)
        defer { link.invalidate() }
        var durations: [Double] = []
        for frame in 1...60 {
            let x = start.x + (destination - start.x) * CGFloat(frame) / 60
            let begin = CACurrentMediaTime()
            scroll.setContentOffset(CGPoint(x: x, y: start.y), animated: false)
            durations.append((CACurrentMediaTime() - begin) * 1000)
            try await Task.sleep(for: .milliseconds(16))
        }
        guard original === tiles, abs(scroll.contentOffset.x - destination) < 1 else {
            throw APIError(message: "地图平移时图层被重置")
        }
        let jobs = renderer?.drawCounts() ?? (tiles: 0, main: 0)
        print("MAP_PAN callbacks=60 tile_replacements=0 callback_p95_ms=\(durations.sorted()[56]) tiles=\(jobs.tiles) main_thread_tiles=\(jobs.main) display_ticks=\(probe.frames) missed_ticks=\(probe.missed)")
        return start
    }

    func smokeRestore(_ point: CGPoint) { scroll.setContentOffset(point, animated: false) }
    #endif

    init(scope: OriginScope, viewport: FoodMapViewport) {
        let map = scope == .world ? FoodMapGeometry.world : FoodMapGeometry.china
        geometry = map
        world = scope == .world
        focus = scope == .world ? "中国" : "湖北"
        self.viewport = viewport
        super.init(frame: .zero)
        #if DEBUG
        if world && SmokeTour.enabled { Self.smokeWorld = self }
        #endif
        content.layer.addSublayer(overviewLayer)
        scroll.backgroundColor = .clear
        scroll.delegate = self
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.showsHorizontalScrollIndicator = false
        scroll.showsVerticalScrollIndicator = false
        scroll.scrollsToTop = false
        scroll.minimumZoomScale = 1
        scroll.maximumZoomScale = FoodMapViewport.maxZoom
        scroll.decelerationRate = .fast
        scroll.bounces = false
        scroll.bouncesZoom = false
        scroll.addSubview(content)
        addSubview(scroll)

        let tap = UITapGestureRecognizer(target: self, action: #selector(openPlace(_:)))
        let double = UITapGestureRecognizer(target: self, action: #selector(enlarge(_:)))
        double.numberOfTapsRequired = 2
        tap.require(toFail: double)
        let shrink = UITapGestureRecognizer(target: self, action: #selector(reduce(_:)))
        shrink.numberOfTouchesRequired = 2
        let overview = UITapGestureRecognizer(target: self, action: #selector(resetMap))
        overview.numberOfTouchesRequired = 2
        overview.numberOfTapsRequired = 2
        shrink.require(toFail: overview)
        // 移动或捏合优先，收指时不再额外触发点选、缩小或全图。
        for gesture in [tap, double, shrink, overview] {
            scroll.addGestureRecognizer(gesture)
            gesture.require(toFail: scroll.panGestureRecognizer)
            if let pinch = scroll.pinchGestureRecognizer { gesture.require(toFail: pinch) }
        }
        isAccessibilityElement = true
        accessibilityLabel = scope.title
        accessibilityTraits = .adjustable
        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitDisplayScale.self]) { (view: FoodMapSurface, _: UITraitCollection) in
            view.installTiles()
        }
    }

    required init?(coder: NSCoder) { fatalError("Use init(scope:viewport:)") }

    func update(summary: OriginSummary, select: @escaping (String) -> Void) {
        selectPlace = select
        let next = summary.records.mapValues { $0.count }
        if let name = summary.places.first(where: { geometry.anchors[$0] != nil }) { focus = name }
        guard counts != next || accessibilityCustomActions == nil else { return }
        counts = next
        var actions = [UIAccessibilityCustomAction(name: "显示全图") { [weak self] _ in
            self?.showAll(animated: false)
            return true
        }]
        for name in summary.places where geometry.anchors[name] != nil {
            actions.append(UIAccessibilityCustomAction(name: "\(name)，\(next[name] ?? 0) 条记录") { [weak self] _ in
                self?.selectPlace?(name)
                return true
            })
        }
        accessibilityCustomActions = actions
        installTiles()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, bounds.height > 0, bounds.size != lastSize else { return }
        configuring = true
        lastSize = bounds.size
        viewport.layout(size: bounds.size, geometry: geometry, focus: focus, world: world)
        scroll.frame = bounds
        scroll.setZoomScale(1, animated: false)
        content.frame = CGRect(origin: .zero, size: viewport.fitted)
        scroll.contentSize = viewport.fitted
        scroll.setZoomScale(viewport.zoom, animated: false)
        centerContent()
        let delta = viewport.panOffset
        scroll.contentOffset = CGPoint(x: max(0, content.center.x - bounds.midX - delta.width),
                                       y: max(0, content.center.y - bounds.midY - delta.height))
        configuring = false
        installTiles()
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { content }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        centerContent()
        scrollViewDidScroll(scrollView)
    }

    private func centerContent() {
        content.center = CGPoint(x: max(scroll.contentSize.width, bounds.width) / 2,
                                 y: max(scroll.contentSize.height, bounds.height) / 2)
    }

    private var offset: CGSize {
        CGSize(width: content.center.x - scroll.contentOffset.x - bounds.midX,
               height: content.center.y - scroll.contentOffset.y - bounds.midY)
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard !configuring, lastSize != .zero else { return }
        viewport.remember(zoom: scroll.zoomScale, offset: offset)
    }

    var mapTransform: CGAffineTransform? {
        geometry.viewTransform(size: bounds.size, zoom: scroll.zoomScale, pan: offset)
    }

    @objc private func openPlace(_ tap: UITapGestureRecognizer) {
        guard !scroll.isDecelerating, !scroll.isZooming, let transform = mapTransform else { return }
        if let name = geometry.place(at: tap.location(in: self), transform: transform, counts: counts) {
            selectPlace?(name)
        }
    }

    @objc private func enlarge(_ tap: UITapGestureRecognizer) {
        zoom(by: 2, at: tap.location(in: self), animated: true)
    }

    @objc private func reduce(_ tap: UITapGestureRecognizer) {
        zoom(by: 0.5, at: tap.location(in: self), animated: true)
    }

    @objc private func resetMap() { showAll(animated: true) }

    func showAll(animated: Bool) {
        scroll.setZoomScale(1, animated: animated && !UIAccessibility.isReduceMotionEnabled)
    }

    func zoom(by factor: CGFloat, at point: CGPoint, animated: Bool) {
        let level = min(scroll.maximumZoomScale, max(scroll.minimumZoomScale, scroll.zoomScale * factor))
        guard level != scroll.zoomScale else { return }
        let target = content.convert(point, from: self)
        let width = bounds.width / level
        let height = bounds.height / level
        let rect = CGRect(x: target.x - width / 2, y: target.y - height / 2, width: width, height: height)
        scroll.zoom(to: rect, animated: animated && !UIAccessibility.isReduceMotionEnabled)
    }

    override func accessibilityIncrement() {
        zoom(by: 2, at: CGPoint(x: bounds.midX, y: bounds.midY), animated: false)
    }

    override func accessibilityDecrement() {
        zoom(by: 0.5, at: CGPoint(x: bounds.midX, y: bounds.midY), animated: false)
    }

    // 只在尺寸、配色或产地计数变化时替换图层。平移和缩放沿用同一套瓦片。
    private func installTiles() {
        let size = content.bounds.size
        guard let fit = geometry.viewTransform(size: size, zoom: 1, pan: .zero) else { return }
        let dark = traitCollection.userInterfaceStyle == .dark
        let ocean = dark ? UIColor(red: 0.07, green: 0.14, blue: 0.18, alpha: 1)
                         : UIColor(red: 0.79, green: 0.89, blue: 0.94, alpha: 1)
        let scale = max(1, traitCollection.displayScale)
        let drawing = FoodTileRenderer(geometry: geometry, counts: counts, size: size, scale: scale,
                                       transform: fit, ocean: ocean.cgColor, dark: dark)
        let layer = FoodTileLayer()
        layer.frame = content.bounds
        layer.contentsScale = scale
        layer.tileSize = CGSize(width: 512, height: 512)
        let bias = Int(ceil(log2(FoodMapViewport.maxZoom)))
        layer.levelsOfDetail = bias + 1
        layer.levelsOfDetailBias = bias
        layer.isOpaque = true
        layer.delegate = drawing

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        backgroundColor = ocean
        overviewLayer.frame = content.bounds
        tiles?.removeFromSuperlayer()
        renderer = drawing
        tiles = layer
        content.layer.addSublayer(layer)
        layer.setNeedsDisplay()
        CATransaction.commit()

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let image = drawing.preview() else { return }
            DispatchQueue.main.async {
                guard let self, self.renderer === drawing else { return }
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                self.overviewLayer.contents = image
                CATransaction.commit()
            }
        }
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
        .onAppear { app.foodMap.onAppear() }
    }
}
