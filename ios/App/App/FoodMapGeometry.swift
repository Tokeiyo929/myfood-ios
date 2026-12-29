import SwiftUI

// 每个区域首次显示时构建居中、经度按纬度校正的路径，绘制与点选共用。
struct FoodMapGeometry {
    static let china = FoodMapGeometry(features: loadFeatures("china"))
    static let europe = FoodMapGeometry(features: loadFeatures("europe"))
    let aliases: [String: String]
    let paths: [(name: String, path: Path)]
    private let extent: CGSize

    init(features: [ProvinceFeature]) {
        var names: [String: String] = [:]
        for feature in features {
            if let alias = feature.alias { names[alias.lowercased()] = feature.name }
        }
        aliases = names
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
        var alias: String? = nil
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
            if !rings.isEmpty { out.append(ProvinceFeature(name: n, rings: rings, alias: props["id"] as? String)) }
        }
        return out
    }

    private static func toPoints(_ ring: [[Double]]) -> [CGPoint] {
        ring.compactMap { p in p.count >= 2 ? CGPoint(x: p[0], y: p[1]) : nil }
    }
}

// 原产地是自由文本。保留原文，只在显示地图时归并明确的省市、国家和常用别名。
enum FoodOrigin {
    static let china = FoodMapGeometry.china.paths.map(\.name).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    static let europe = FoodMapGeometry.europe.paths.map(\.name).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    static let missing = "未填写原产地"
    private static let cities: [String: String] = {
        let groups = [
            "河北": "石家庄 唐山 秦皇岛 邯郸 邢台 保定 张家口 承德 沧州 廊坊 衡水",
            "山西": "太原 大同 阳泉 长治 晋城 朔州 晋中 运城 忻州 临汾 吕梁",
            "内蒙古": "呼和浩特 包头 乌海 赤峰 通辽 鄂尔多斯 呼伦贝尔 巴彦淖尔 乌兰察布",
            "辽宁": "沈阳 大连 鞍山 抚顺 本溪 丹东 锦州 营口 阜新 辽阳 盘锦 铁岭 朝阳 葫芦岛",
            "吉林": "长春 四平 辽源 通化 白山 松原 白城 延吉",
            "黑龙江": "哈尔滨 齐齐哈尔 鸡西 鹤岗 双鸭山 大庆 伊春 佳木斯 七台河 牡丹江 黑河 绥化",
            "江苏": "南京 无锡 徐州 常州 苏州 南通 连云港 淮安 盐城 扬州 镇江 泰州 宿迁 昆山",
            "浙江": "杭州 宁波 温州 嘉兴 湖州 绍兴 金华 衢州 舟山 台州 丽水 义乌",
            "安徽": "合肥 芜湖 蚌埠 淮南 马鞍山 淮北 铜陵 安庆 黄山 滁州 阜阳 宿州 六安 亳州 池州 宣城",
            "福建": "福州 厦门 莆田 三明 泉州 漳州 南平 龙岩 宁德 晋江 武夷山",
            "江西": "南昌 景德镇 萍乡 九江 新余 鹰潭 赣州 吉安 宜春 抚州 上饶",
            "山东": "济南 青岛 淄博 枣庄 东营 烟台 潍坊 济宁 泰安 威海 日照 临沂 德州 聊城 滨州 菏泽",
            "河南": "郑州 开封 洛阳 平顶山 安阳 鹤壁 新乡 焦作 濮阳 许昌 漯河 三门峡 南阳 商丘 信阳 周口 驻马店",
            "湖北": "武汉 黄石 十堰 宜昌 襄阳 鄂州 荆门 孝感 荆州 黄冈 咸宁 随州 恩施",
            "湖南": "长沙 株洲 湘潭 衡阳 邵阳 岳阳 常德 张家界 益阳 郴州 永州 怀化 娄底",
            "广东": "广州 深圳 珠海 汕头 佛山 韶关 湛江 肇庆 江门 茂名 惠州 梅州 汕尾 河源 阳江 清远 东莞 中山 潮州 揭阳 云浮 顺德",
            "广西": "南宁 柳州 桂林 梧州 北海 防城港 钦州 贵港 玉林 百色 贺州 河池 来宾 崇左",
            "海南": "海口 三亚 三沙 儋州 文昌 万宁 琼海",
            "四川": "成都 自贡 攀枝花 泸州 德阳 绵阳 广元 遂宁 内江 乐山 南充 眉山 宜宾 广安 达州 雅安 巴中 资阳",
            "贵州": "贵阳 六盘水 遵义 安顺 毕节 铜仁 茅台镇",
            "云南": "昆明 曲靖 玉溪 保山 昭通 丽江 普洱 临沧 大理 西双版纳",
            "西藏": "拉萨 日喀则 昌都 林芝 山南 那曲",
            "陕西": "西安 铜川 宝鸡 咸阳 渭南 延安 汉中 榆林 安康 商洛",
            "甘肃": "兰州 嘉峪关 金昌 白银 天水 武威 张掖 平凉 酒泉 庆阳 定西 陇南",
            "青海": "西宁 海东", "宁夏": "银川 石嘴山 吴忠 固原 中卫",
            "新疆": "乌鲁木齐 克拉玛依 吐鲁番 哈密 喀什 阿克苏 和田 伊犁 库尔勒 石河子",
            "台湾": "台北 新北 台中 台南 高雄 桃园 花莲"
        ]
        var result: [String: String] = [:]
        for (province, cities) in groups {
            for city in cities.split(separator: " ") { result[String(city)] = province }
        }
        return result
    }()
    private static let alternatives = [
        "uk":"英国", "u.k.":"英国", "great britain":"英国", "england":"英国", "英格兰":"英国",
        "苏格兰":"英国", "北爱尔兰":"英国", "威尔士":"英国", "czechia":"捷克",
        "holland":"荷兰", "türkiye":"土耳其", "north macedonia":"北马其顿",
        "波斯尼亚和黑塞哥维那":"波黑", "俄罗斯联邦":"俄罗斯", "大不列颠及北爱尔兰联合王国":"英国",
        "hong kong":"香港", "macau":"澳门", "macao":"澳门", "taiwan":"台湾",
        "beijing":"北京", "shanghai":"上海", "guangdong":"广东", "sichuan":"四川",
        "fujian":"福建", "zhejiang":"浙江", "jiangxi":"江西", "yunnan":"云南"
    ]
    static func group(_ raw: String?) -> String {
        let text = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return missing }
        var value = text.lowercased()
        let separators = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "/、·，,－-—:：()（）"))
        for prefix in ["中华人民共和国", "中国大陆", "中国", "china ", "china,", "china-", "欧洲"] where value.hasPrefix(prefix) {
            value = String(value.dropFirst(prefix.count)).trimmingCharacters(in: separators)
            break
        }
        let tokens = value.components(separatedBy: separators).filter { !$0.isEmpty }
        if let alias = alternatives[value] ?? FoodMapGeometry.europe.aliases[value] { return alias }
        guard let first = tokens.first else { return text }
        // 前缀而非任意子串，避免把白俄罗斯点亮为俄罗斯，或将美国加州误判成中国城市。
        if let province = china.first(where: { first.hasPrefix($0) }) { return province }
        if let country = europe.first(where: { first.hasPrefix($0) }) { return country }
        if let alias = alternatives[first] ?? FoodMapGeometry.europe.aliases[first] { return alias }
        if let city = cities[first] { return city }
        if let end = first.firstIndex(of: "市"), let city = cities[String(first[..<end])] { return city }
        return text
    }
}
