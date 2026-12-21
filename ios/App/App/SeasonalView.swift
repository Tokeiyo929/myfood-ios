import SwiftUI

// 时令果蔬参考：大陆市场口径静态 JSON 随包分发，离线可用。
// 口径：months = 本月市场大量上市期（露地 + 大棚设施综合），含水果与蔬菜；
// 页面重点是按月浏览 + 默认定位当前月，非当季品种置灰标注而非隐藏。
struct SeasonalData: Codable {
    struct Crop: Codable { let name: String; let months: [Int] }
    struct Group: Codable { let category: String; let items: [Crop] }
    let source: String
    let updated: String
    let groups: [Group]

    static let bundled: SeasonalData? = {
        guard let url = Bundle.main.url(forResource: "seasonal-crops", withExtension: "json"),
              let raw = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(SeasonalData.self, from: raw)
    }()
}

struct SeasonalView: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var month = Calendar.current.component(.month, from: Date())
    private let monthNames = ["一", "二", "三", "四", "五", "六", "七", "八", "九", "十", "十一", "十二"]

    var body: some View {
        VStack(spacing: 0) {
            monthBar
            if let data = SeasonalData.bundled {
                List {
                    ForEach(data.groups, id: \.category) { group in
                        Section("\(group.category)（\(group.items.count)）") {
                            ForEach(group.items, id: \.name) { crop in
                                cropRow(crop)
                            }
                        }
                    }
                    Section {
                        Text("来源：\(data.source)（更新于 \(data.updated)）\n当季 = 本月市场大量上市（露地 + 设施综合）")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                }
                .listStyle(.insetGrouped)
            } else {
                ContentUnavailableView("数据缺失", systemImage: "leaf", description: Text("未找到时令数据文件"))
            }
        }
        .background(Color(UIColor.systemBackground))
        .navigationTitle("时令果蔬")
        .navigationBarTitleDisplayMode(.inline)
    }

    // 月份胶囊固定两行（6 列）：12 个月全可见，默认当前月实心主色，
    // 避免横滑条初始定位不到选中项（截图验收发现的瑕疵）
    private var monthBar: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: typeSize.isAccessibilitySize ? 4 : 6), spacing: 8) {
            ForEach(1...12, id: \.self) { m in
                let selected = m == month
                Button {
                    month = m
                } label: {
                    Text("\(m)月")
                        .font(.subheadline.weight(selected ? .semibold : .regular))
                        .lineLimit(1).minimumScaleFactor(0.7)
                        .foregroundStyle(selected ? Color.white : Theme.primary)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(selected ? Theme.primary : Theme.primary.opacity(0.1), in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(monthNames[m - 1])月")
                .accessibilityAddTraits(selected ? [.isSelected] : [])
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color(UIColor.systemBackground))
    }

    private func cropRow(_ crop: SeasonalData.Crop) -> some View {
        let inSeason = crop.months.contains(month)
        return HStack {
            Text(crop.name)
                .font(.body)
                .foregroundStyle(inSeason ? Color(UIColor.label) : Color.secondary)
            Spacer()
            if inSeason {
                Image(systemName: "leaf.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.excellent)
                    .accessibilityLabel("当季")
            } else {
                Text("非当季")
                    .font(.system(size: 11))
                    .foregroundStyle(Color.secondary)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(crop.name)，\(inSeason ? "当季" : "非当季")")
    }
}
