import SwiftUI

// 每个区域首次显示时构建居中、经度按纬度校正的路径，绘制与点选共用。
struct FoodMapGeometry {
    static let china = FoodMapGeometry(features: loadFeatures("china"))
    static let europe = FoodMapGeometry(features: loadFeatures("europe"))
    static let provinceMap: [String: String] = [
        "北京": "北京市", "天津": "天津市", "上海": "上海市", "重庆": "重庆市",
        "内蒙古": "内蒙古自治区", "广西": "广西壮族自治区", "西藏": "西藏自治区", "宁夏": "宁夏回族自治区", "新疆": "新疆维吾尔自治区",
        "香港": "香港特别行政区", "澳门": "澳门特别行政区",
    ]
    static func toFullName(_ name: String) -> String { provinceMap[name] ?? (name + "省") }

    let paths: [(name: String, path: Path)]
    private let extent: CGSize

    init(features: [ProvinceFeature]) {
        var bounds = CGRect.null
        let outlines = features.map { feature in
            var outline = Path()
            for ring in feature.rings {
                guard let first = ring.first else { continue }
                outline.move(to: first)
                for point in ring.dropFirst() { outline.addLine(to: point) }
                outline.closeSubpath()
            }
            if !outline.isEmpty { bounds = bounds.union(outline.boundingRect) }
            return (name: feature.name, path: outline)
        }
        guard !bounds.isNull else { paths = []; extent = .zero; return }
        let cosLat = cos(bounds.midY * .pi / 180)
        let projection = CGAffineTransform(a: cosLat, b: 0, c: 0, d: -1,
                                           tx: -bounds.midX * cosLat, ty: bounds.midY)
        extent = CGSize(width: bounds.width * cosLat, height: bounds.height)
        paths = outlines.map { ($0.name, $0.path.applying(projection)) }
    }

    func viewTransform(size: CGSize, zoom: CGFloat, pan: CGSize) -> CGAffineTransform? {
        guard extent.width > 0, extent.height > 0, size.width > 0, size.height > 0 else { return nil }
        let scale = min(size.width / extent.width, size.height / extent.height) * zoom
        return CGAffineTransform(a: scale, b: 0, c: 0, d: scale,
                                 tx: size.width / 2 + pan.width, ty: size.height / 2 + pan.height)
    }

    func province(at location: CGPoint, transform: CGAffineTransform) -> String? {
        let point = location.applying(transform.inverted())
        return paths.reversed().first(where: { $0.path.contains(point) })?.name
    }

    struct ProvinceFeature {
        let name: String
        let rings: [[CGPoint]] // 经纬度点
    }

    private static func loadFeatures(_ name: String) -> [ProvinceFeature] {
        guard let url = Bundle.main.url(forResource: "\(name).geojson", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let features = obj["features"] as? [[String: Any]] else { return [] }
        var out: [ProvinceFeature] = []
        for f in features {
            guard let props = f["properties"] as? [String: Any],
                  let n = props["name"] as? String,
                  let geo = f["geometry"] as? [String: Any] else { continue }
            var rings: [[CGPoint]] = []
            switch geo["type"] as? String {
            case "Polygon":
                if let rr = geo["coordinates"] as? [[[Double]]] { rings += rr.map { toPoints($0) } }
            case "MultiPolygon":
                if let polys = geo["coordinates"] as? [[[[Double]]]] {
                    for poly in polys { rings += poly.map { toPoints($0) } }
                }
            default: break
            }
            if !rings.isEmpty { out.append(ProvinceFeature(name: n, rings: rings)) }
        }
        return out
    }

    private static func toPoints(_ ring: [[Double]]) -> [CGPoint] {
        ring.compactMap { p in p.count >= 2 ? CGPoint(x: p[0], y: p[1]) : nil }
    }
}
