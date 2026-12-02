import SwiftUI

// 时令蔬菜参考：香港渔农自然护理署·本地有机农场收成表（静态 JSON 随包分发，离线可用）。
// 数据特点：香港气候温和，62/64 品种全年当季，仅四季豆缺 10 月、南瓜缺 3 月；
// 页面重点是按月浏览 + 默认定位当前月，非当季品种置灰标注而非隐藏（全年表本身就是信息）。
struct SeasonalData: Codable {
    struct Crop: Codable { let name: String; let months: [Int] }
    struct Group: Codable { let category: String; let items: [Crop] }
    let source: String
    let updated: String
    let groups: [Group]

    static func load() -> SeasonalData? {
        guard let url = Bundle.main.url(forResource: "seasonal-crops", withExtension: "json"),
              let raw = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(SeasonalData.self, from: raw)
    }
}

struct SeasonalView: View {
    private let data = SeasonalData.load()
    @State private var month = Calendar.current.component(.month, from: Date())
    private let monthNames = ["一", "二", "三", "四", "五", "六", "七", "八", "九", "十", "十一", "十二"]

    var body: some View {
        VStack(spacing: 0) {
            monthBar
            if let data {
                List {
                    ForEach(data.groups, id: \.category) { group in
                        Section("\(group.category)（\(group.items.count)）") {
                            ForEach(group.items, id: \.name) { crop in
                                cropRow(crop)
                            }
                        }
                    }
                    Section {
                        Text("来源：\(data.source)（更新于 \(data.updated)）\n当季 = 本月本地有机农场有收成")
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
        .navigationTitle("时令蔬菜")
        .navigationBarTitleDisplayMode(.inline)
    }

    // 月份横滑胶囊：默认当前月，选中实心主色（HIG：选中态用 accent 填充，未选中 outline）
    private var monthBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(1...12, id: \.self) { m in
                    let selected = m == month
                    Button {
                        month = m
                    } label: {
                        Text("\(monthNames[m - 1])月")
                            .font(.system(size: 13, weight: selected ? .semibold : .regular))
                            .foregroundStyle(selected ? Color.white : Theme.primary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(selected ? Theme.primary : Theme.primary.opacity(0.1), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(monthNames[m - 1])月")
                    .accessibilityAddTraits(selected ? [.isSelected] : [])
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
        .background(Color(UIColor.systemBackground))
    }

    private func cropRow(_ crop: SeasonalData.Crop) -> some View {
        let inSeason = crop.months.contains(month)
        return HStack {
            Text(crop.name)
                .font(.system(size: 15))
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
