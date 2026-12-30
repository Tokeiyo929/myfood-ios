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

// UIScrollView 负责惯性、边界回弹和手势协调。底图按当前视口绘制，放大时无需生成整张大位图。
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
    private let outlines: [(name: String, path: CGPath, bounds: CGRect)]

    init(scope: OriginScope, viewport: FoodMapViewport) {
        let map = scope == .world ? FoodMapGeometry.world : FoodMapGeometry.china
        geometry = map
        world = scope == .world
        focus = scope == .world ? "中国" : "湖北"
        self.viewport = viewport
        outlines = map.paths.map { ($0.name, $0.path.cgPath, $0.path.boundingRect) }
        super.init(frame: .zero)
        contentMode = .redraw
        scroll.backgroundColor = .clear
        scroll.delegate = self
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.showsHorizontalScrollIndicator = false
        scroll.showsVerticalScrollIndicator = false
        scroll.scrollsToTop = false
        scroll.minimumZoomScale = 1
        scroll.maximumZoomScale = FoodMapViewport.maxZoom
        scroll.decelerationRate = .normal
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
        for gesture in [tap, double, shrink, overview] { scroll.addGestureRecognizer(gesture) }
        isAccessibilityElement = true
        accessibilityLabel = scope.title
        accessibilityTraits = .adjustable
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: FoodMapSurface, _: UITraitCollection) in
            view.setNeedsDisplay()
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
        setNeedsDisplay()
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
        setNeedsDisplay()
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
        setNeedsDisplay()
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

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let dark = traitCollection.userInterfaceStyle == .dark
        let ocean = dark ? UIColor(red: 0.07, green: 0.14, blue: 0.18, alpha: 1)
                         : UIColor(red: 0.79, green: 0.89, blue: 0.94, alpha: 1)
        ctx.setFillColor(ocean.cgColor)
        ctx.fill(rect)
        guard let transform = mapTransform else { return }
        let land = dark ? UIColor(white: 0.22, alpha: 1) : UIColor(red: 0.90, green: 0.91, blue: 0.88, alpha: 1)
        let primary = UIColor(dark ? Color.mint : Theme.primary)
        func shade(_ name: String) -> CGColor {
            guard let n = counts[name] else { return land.cgColor }
            return primary.withAlphaComponent(n > 9 ? 1 : n > 4 ? 0.82 : n > 1 ? 0.62 : 0.42).cgColor
        }
        ctx.concatenate(transform)
        let visible = rect.applying(transform.inverted())
        ctx.setStrokeColor((dark ? UIColor(white: 0.1, alpha: 1) : .white).cgColor)
        ctx.setLineWidth((transform.a * geometry.extent.width > 800 ? 1.1 : 0.55) / transform.a)
        ctx.setLineJoin(.round)
        for (name, path, box) in outlines where box.intersects(visible) {
            ctx.setFillColor(shade(name))
            ctx.addPath(path)
            ctx.drawPath(using: .eoFillStroke)
        }
        ctx.setLineWidth(0.7 / transform.a)
        for (name, box) in geometry.mainBounds where counts[name] != nil {
            guard box.width * box.height * transform.a * transform.a < 30 else { continue }
            let r = 2.8 / transform.a
            ctx.setFillColor(shade(name))
            ctx.addEllipse(in: CGRect(x: box.midX - r, y: box.midY - r, width: 2 * r, height: 2 * r))
            ctx.drawPath(using: .fillStroke)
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
        .onAppear { if app.foodMap.needsRefresh { app.foodMap.rebuild() } }
    }
}
