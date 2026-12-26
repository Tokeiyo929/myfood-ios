import SwiftUI

// 上市期按月份循环计算。12 月和 1 月相邻，一年可有多个上市期。
struct SeasonalData: Decodable {
    struct Fruit: Decodable, Identifiable {
        let name: String
        let months: [Int]
        let pick: String
        let storage: String
        var id: String { name }

        func starts(in month: Int) -> Bool {
            months.contains(month) && !months.contains(month == 1 ? 12 : month - 1)
        }

        func ends(in month: Int) -> Bool {
            months.contains(month) && !months.contains(month == 12 ? 1 : month + 1)
        }

        var period: String {
            if months.count == 12 { return "全年" }
            return months.filter { starts(in: $0) }.sorted().map { start in
                var end = start
                while months.contains(end % 12 + 1) { end = end % 12 + 1 }
                return start == end ? "\(start)月" : "\(start)–\(end)月"
            }.joined(separator: "、")
        }
    }

    let source: String
    let updated: String
    let fruits: [Fruit]

    static let bundled: SeasonalData? = {
        guard let url = Bundle.main.url(forResource: "seasonal-fruits", withExtension: "json"),
              let raw = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(SeasonalData.self, from: raw)
    }()
}

@MainActor @Observable
final class FruitCalendar {
    enum Scope: String, CaseIterable {
        case inSeason = "当季", new = "刚上市", ending = "快下市", year = "全年"
    }

    let data = SeasonalData.bundled
    let counts: [Int]
    var month: Int
    var scope = Scope.inSeason
    var selected: SeasonalData.Fruit?
    var current: Int
    var search = ""
    var searching = false

    init() {
        let now = Calendar(identifier: .gregorian).component(.month, from: Date())
        current = now
        month = now
        let fruits = SeasonalData.bundled?.fruits ?? []
        counts = (1...12).map { m in fruits.filter { $0.months.contains(m) }.count }
    }

    func refreshMonth() {
        let now = Calendar(identifier: .gregorian).component(.month, from: Date())
        if month == current { month = now }
        current = now
    }

    func choose(_ value: Int) {
        month = (value + 11) % 12 + 1
        if scope == .year { scope = .inSeason }
    }

    func fruits(for scope: Scope) -> [SeasonalData.Fruit] {
        guard let data else { return [] }
        return data.fruits.filter { fruit in
            switch scope {
            case .inSeason: fruit.months.contains(month)
            case .new: fruit.starts(in: month)
            case .ending: fruit.ends(in: month)
            case .year: true
            }
        }
    }

    var results: [SeasonalData.Fruit] {
        guard searching else { return fruits(for: scope) }
        let term = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return fruits(for: .year).filter { term.isEmpty || $0.name.localizedStandardContains(term) }
    }
}

struct SeasonalView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.scenePhase) private var phase
    @Environment(\.dynamicTypeSize) private var typeSize
    @FocusState private var focusing: Bool
    @State private var showingSource = false
    private var calendar: FruitCalendar { app.season }

    var body: some View {
        @Bindable var calendar = self.calendar
        VStack(spacing: 0) {
            heading
            if let data = calendar.data {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0, pinnedViews: [.sectionHeaders]) {
                            Color.clear.frame(height: 1).id("top")
                            if !calendar.searching {
                                MonthChart(calendar: calendar)
                                    .padding(.bottom, 10)
                            }
                            Section {
                                let fruits = calendar.results
                                if fruits.isEmpty {
                                    if calendar.searching {
                                        ContentUnavailableView.search(text: calendar.search)
                                    } else {
                                        ContentUnavailableView("这个月没有\(calendar.scope.rawValue)的水果",
                                                               systemImage: "calendar")
                                    }
                                }
                                ForEach(fruits) { fruit in
                                    Button { calendar.selected = fruit } label: {
                                        FruitLine(fruit: fruit, month: calendar.month)
                                    }
                                    .buttonStyle(.plain)
                                    Divider().opacity(0.65)
                                }
                                Button { showingSource = true } label: {
                                    Label("上市期说明与数据来源", systemImage: "info.circle")
                                        .font(.footnote).foregroundStyle(.secondary)
                                        .padding(.vertical, 24)
                                }
                            } header: {
                                VStack(spacing: 0) {
                                    if !calendar.searching { filters }
                                    if !typeSize.isAccessibilitySize { axis }
                                }
                                .background(Color(uiColor: .systemBackground))
                            }
                        }
                        .padding(.horizontal, 18)
                        .frame(maxWidth: 760)
                        .frame(maxWidth: .infinity)
                    }
                    .scrollDismissesKeyboard(.interactively)
                    .onChange(of: calendar.searching) { proxy.scrollTo("top", anchor: .top) }
                    .onChange(of: calendar.search) { proxy.scrollTo("top", anchor: .top) }
                    .onChange(of: calendar.scope) { proxy.scrollTo("top", anchor: .top) }
                }
                .alert("上市期说明", isPresented: $showingSource) {
                    Button("知道了", role: .cancel) {}
                } message: {
                    Text("色带表示水果集中上市的月份，包含露地和设施栽培。刚上市、快下市分别指每段上市期的首月和末月。各地实际供应会有差异。\n\n月份来源：\(data.source)\n更新日期：\(data.updated)")
                }
            } else {
                ContentUnavailableView("无法读取水果月历", systemImage: "calendar")
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .sheet(item: $calendar.selected) { fruit in
            FruitDetails(fruit: fruit, month: calendar.month)
        }
        .onAppear { calendar.refreshMonth() }
        .onChange(of: phase) { if phase == .active { calendar.refreshMonth() } }
    }

    private var heading: some View {
        @Bindable var calendar = self.calendar
        return HStack(spacing: 10) {
            if calendar.searching {
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("搜索全年水果", text: $calendar.search)
                        .focused($focusing).submitLabel(.search)
                        .autocorrectionDisabled()
                    if !calendar.search.isEmpty {
                        Button("清空", systemImage: "xmark.circle.fill") { calendar.search = "" }
                            .labelStyle(.iconOnly).foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 12)
                .frame(minHeight: 44)
                .background(Color(uiColor: .secondarySystemBackground), in: .rect(cornerRadius: 13))
                .onAppear { focusing = true }
                Button("取消") {
                    calendar.search = ""
                    calendar.searching = false
                }
            } else {
                Text("时令水果").font(.title.bold()).accessibilityAddTraits(.isHeader)
                Spacer()
                if calendar.month != calendar.current {
                    Button("回本月") { calendar.choose(calendar.current) }
                        .font(.subheadline.weight(.medium)).frame(minHeight: 44)
                }
                Button("搜索全年水果", systemImage: "magnifyingglass") {
                    calendar.searching = true
                }
                .labelStyle(.iconOnly)
                .font(.title3.weight(.medium))
                .frame(width: 44, height: 44)
                .background(Color(uiColor: .secondarySystemBackground), in: Circle())
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .frame(maxWidth: 760)
    }

    private var filters: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                ForEach(FruitCalendar.Scope.allCases, id: \.self) { scope in
                    if scope != .inSeason { Spacer(minLength: 0) }
                    filterButton(scope)
                }
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 18) {
                    ForEach(FruitCalendar.Scope.allCases, id: \.self) { filterButton($0) }
                }
            }
        }
    }

    private func filterButton(_ scope: FruitCalendar.Scope) -> some View {
        let active = calendar.scope == scope
        let count = calendar.fruits(for: scope).count
        return Button { calendar.scope = scope } label: {
            HStack(spacing: 4) {
                if scope == .new || scope == .ending {
                    Circle().fill(scope == .new ? Theme.primary : FruitLine.endingColor)
                        .frame(width: 7, height: 7)
                }
                Text(scope.rawValue).font(.subheadline.weight(active ? .bold : .medium))
                Text("\(count)").font(.system(.footnote, design: .rounded, weight: .semibold))
            }
            .fixedSize()
            .foregroundStyle(active ? Color.primary : Color.secondary)
            .frame(minHeight: 46)
            .overlay(alignment: .bottom) {
                if active { Capsule().fill(Theme.excellent).frame(height: 3) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(scope.rawValue)，\(count)种")
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private var axis: some View {
        HStack(spacing: 12) {
            Text("上市月份")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .frame(width: FruitLine.titleWidth, alignment: .leading)
            HStack(spacing: 0) {
                ForEach(1...12, id: \.self) { number in
                    Text("\(number)")
                        .font(.system(size: 11, weight: calendar.month == number ? .bold : .medium, design: .rounded))
                        .foregroundStyle(calendar.month == number ? Color.primary : Color.secondary)
                        .frame(maxWidth: .infinity)
                }
            }
        }
        .padding(.vertical, 12)
        .overlay(alignment: .top) { Divider() }
        .accessibilityHidden(true)
    }
}

private struct MonthChart: View {
    let calendar: FruitCalendar
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let gold = Color(red: 1, green: 0.84, blue: 0.47)

    var body: some View {
        VStack(spacing: 14) {
            HStack(spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text("\(calendar.month)")
                        .font(.system(size: 39, weight: .bold, design: .rounded))
                        .contentTransition(.numericText())
                    Text("月").font(.headline)
                    Text("\(calendar.counts[calendar.month - 1]) 种当季")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.white.opacity(0.88))
                        .padding(.leading, 6)
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: 0)
                arrow("上个月", icon: "chevron.left", delta: -1)
                arrow("下个月", icon: "chevron.right", delta: 1)
            }
            .padding(.leading, 6)
            HStack(alignment: .bottom, spacing: 0) {
                ForEach(1...12, id: \.self) { m in
                    let selected = m == calendar.month
                    let count = calendar.counts[m - 1]
                    Button { calendar.choose(m) } label: {
                        VStack(spacing: 7) {
                            Capsule()
                                .fill(selected ? gold : Color(red: 0.53, green: 0.79, blue: 0.66))
                                .frame(width: 13, height: 68 * CGFloat(count) / CGFloat(max(1, calendar.counts.max() ?? 1)))
                            Text("\(m)")
                                .font(.system(size: 13, weight: selected ? .bold : .medium, design: .rounded))
                                .foregroundStyle(selected ? gold : Color.white.opacity(0.88))
                        }
                        .frame(maxWidth: .infinity, minHeight: 92, alignment: .bottom)
                        .contentShape(Rectangle())
                    }
                    .accessibilityLabel("\(m)月，\(count)种水果当季")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("每月上市水果数量")
        }
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .buttonStyle(.plain)
        .foregroundStyle(.white)
        .padding(.horizontal, 13)
        .padding(.top, 14)
        .padding(.bottom, 17)
        .background(
            LinearGradient(colors: [Color(red: 0.12, green: 0.39, blue: 0.29),
                                    Color(red: 0.055, green: 0.25, blue: 0.21)],
                           startPoint: .topLeading, endPoint: .bottomTrailing),
            in: .rect(cornerRadius: 24)
        )
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: calendar.month)
    }

    private func arrow(_ title: String, icon: String, delta: Int) -> some View {
        Button { calendar.choose(calendar.month + delta) } label: {
            Image(systemName: icon)
                .font(.subheadline.weight(.semibold))
                .frame(width: 34, height: 34)
                .background(.white.opacity(0.13), in: Circle())
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(title)
    }
}

private struct FruitLine: View {
    static let titleWidth: CGFloat = 110
    static let endingColor = Color(red: 0.89, green: 0.54, blue: 0.19)
    let fruit: SeasonalData.Fruit
    let month: Int
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let large = typeSize.isAccessibilitySize
        let layout = large ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
                           : AnyLayout(HStackLayout(spacing: 12))
        layout {
            VStack(alignment: .leading, spacing: 4) {
                Text(fruit.name).font(.body.weight(.semibold))
                Text(fruit.period).font(.caption).foregroundStyle(.secondary)
            }
            .frame(width: large ? nil : Self.titleWidth, alignment: .leading)

            // 每个月占等宽一格；连接相邻月份，保留两段上市期之间的空隙。
            HStack(spacing: 0) {
                ForEach(1...12, id: \.self) { number in
                    if fruit.months.contains(number) {
                        let left = number == 1 || fruit.starts(in: number)
                        let right = number == 12 || fruit.ends(in: number)
                        UnevenRoundedRectangle(topLeadingRadius: left ? 6 : 0,
                                               bottomLeadingRadius: left ? 6 : 0,
                                               bottomTrailingRadius: right ? 6 : 0,
                                               topTrailingRadius: right ? 6 : 0)
                            .fill(bandColor)
                            .overlay {
                                if number == month {
                                    Circle().fill(.white).frame(width: 5, height: 5)
                                }
                            }
                            .frame(maxWidth: .infinity)
                    } else {
                        Circle().fill(Color.secondary.opacity(0.24))
                            .frame(width: 4, height: 4).frame(maxWidth: .infinity)
                    }
                }
            }
            .frame(height: 11)
            .accessibilityHidden(true)
        }
        .padding(.vertical, 13)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(fruit.name)，\(fruit.period)，\(fruit.months.contains(month) ? "当季" : "非当季")")
        .accessibilityHint("查看挑选和存放建议")
    }

    private var bandColor: Color {
        if fruit.ends(in: month) { return Self.endingColor }
        if fruit.starts(in: month) { return scheme == .dark ? .mint : Theme.primary }
        if !fruit.months.contains(month) { return .secondary.opacity(0.50) }
        return Color(red: 0.24, green: 0.66, blue: 0.49)
    }
}

private struct FruitDetails: View {
    let fruit: SeasonalData.Fruit
    let month: Int
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    VStack(alignment: .leading, spacing: 7) {
                        Text(fruit.name).font(.largeTitle.bold())
                        Text("集中上市期  \(fruit.period)").foregroundStyle(.secondary)
                    }
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible()),
                                            count: typeSize.isAccessibilitySize ? 3 : 6), spacing: 8) {
                        ForEach(1...12, id: \.self) { m in
                            let active = fruit.months.contains(m)
                            Text("\(m)月")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(active ? Color.white : .secondary)
                                .frame(maxWidth: .infinity, minHeight: 38)
                                .background(active ? Theme.primary : Color.secondary.opacity(0.08),
                                            in: .rect(cornerRadius: 10))
                                .overlay(alignment: .bottom) {
                                    if m == month {
                                        Circle().fill(active ? Color.white : .secondary)
                                            .frame(width: 4, height: 4).padding(.bottom, 3)
                                    }
                                }
                        }
                    }
                    .accessibilityHidden(true)
                    Divider()
                    advice("怎么挑", fruit.pick)
                    advice("怎么存", fruit.storage)
                }
                .padding(.horizontal, 22)
                .padding(.bottom, 24)
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
        }
        .presentationDetents([.fraction(0.68), .large])
        .presentationDragIndicator(.visible)
    }

    private func advice(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline)
            Text(value).font(.body).lineSpacing(4).foregroundStyle(.secondary)
        }
    }
}
