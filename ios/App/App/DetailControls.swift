import SwiftUI

// MARK: - 语音按钮（原 VoiceButton 移植）

struct VoiceButtonView: View {
    let recording: Bool
    var onStart: () -> Void
    var onEnd: () -> Void
    @State private var pressed = false

    var body: some View {
        Image(systemName: recording ? "waveform" : "mic.fill")
            .foregroundStyle(recording ? Color.red : Color.accentColor)
            .font(.system(size: 20))
            .frame(width: 44, height: 44)
            .background(recording ? Color.red.opacity(0.12) : Color(.tertiarySystemFill), in: Circle())
            .contentShape(Rectangle())
            .accessibilityLabel(recording ? "停止语音输入" : "开始语音输入")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { if recording { onEnd() } else { onStart() } }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        guard !pressed else { return }
                        pressed = true
                        // 按钮小、按下视觉反馈弱：开始/结束各震一次让用户确认按到了
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        onStart()
                    }
                    .onEnded { _ in
                        pressed = false
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        onEnd()
                    }
            )
    }
}

// MARK: - 记录切换

struct DetailRecordStrip: View {
    let vm: DetailViewModel
    let onSelect: (Int) -> Void

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 10) {
                    ForEach(vm.stripRecords.map { DecoratedRecord(record: $0) }, id: \.id) { row in
                        let selected = row.id == vm.recordId
                        Button { onSelect(row.id) } label: {
                            VStack(spacing: 5) {
                                RemoteImage(path: row.imagePath)
                                    .frame(width: 52, height: 52)
                                    .padding(3)
                                    .overlay {
                                        if selected {
                                            RoundedRectangle(cornerRadius: 13)
                                                .strokeBorder(.tint, lineWidth: 2)
                                        }
                                    }
                                Text(row.name.isEmpty ? "未命名" : row.name)
                                    .font(.caption2.weight(selected ? .semibold : .regular))
                                    .lineLimit(1)
                                    .foregroundStyle(selected ? Color.primary : .secondary)
                            }
                            .frame(width: 66)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .id(row.id)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .contextMenu {
                            Button("从相册换图", systemImage: "photo") { vm.choosePhoto(for: row.id, camera: false) }
                            Button("拍照换图", systemImage: "camera") { vm.choosePhoto(for: row.id, camera: true) }
                        }
                    }
                }
                .padding(.horizontal, 14)
            }
            .fixedSize(horizontal: false, vertical: true)
            .onChange(of: vm.recordId, initial: true) { _, id in
                proxy.scrollTo(id, anchor: .center)
            }
        }
    }
}

struct DetailOriginPicker: View {
    let vm: DetailViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    var body: some View {
        let key = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let group = FoodOrigin.group(key)
        let china = FoodOrigin.china.filter { key.isEmpty || $0.contains(key) || group == $0 }
        let europe = FoodOrigin.europe.filter { key.isEmpty || $0.contains(key) || group == $0 }
        let current = FoodOrigin.group(vm.originCountry)
        NavigationStack {
            List {
                if !key.isEmpty && !china.contains(key) && !europe.contains(key) {
                    Button("使用“\(key)”") { select(key) }
                } else if !vm.originCountry.isEmpty && key.isEmpty {
                    Button("清除原产地", role: .destructive) { select("") }
                }
                if !china.isEmpty { Section("中国") { choices(china, current: current) } }
                if !europe.isEmpty { Section("欧洲") { choices(europe, current: current) } }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索或输入其他产地")
            .navigationTitle("选择原产地")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
        }
    }

    private func choices(_ names: [String], current: String) -> some View {
        ForEach(names, id: \.self) { name in
            Button { select(name) } label: {
                HStack {
                    Text(name).foregroundStyle(Color(uiColor: .label))
                    Spacer()
                    if current == name { Image(systemName: "checkmark") }
                }
                .contentShape(Rectangle())
            }
        }
    }

    private func select(_ name: String) {
        vm.originCountry = name
        dismiss()
    }
}

// 每个选项独立响应点按，允许多选或再次点按取消。
struct DetailChoice: View {
    let label: String
    let selected: Bool
    var color: Color = Theme.primary
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(label)
                .font(.subheadline.weight(selected ? .semibold : .regular))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .foregroundStyle(selected ? Color.white : .primary)
                .padding(.horizontal, 5)
                .frame(minWidth: 0, maxWidth: .infinity, minHeight: 36)
                .background(selected ? color : Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 9))
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct DetailFlavorEditor: View {
    let vm: DetailViewModel

    var body: some View {
        if let config = AppConfig.shared,
           let min = config.flavorScale["min"], let max = config.flavorScale["max"] {
            ForEach(config.flavors, id: \.self) { flavor in
                let level = vm.flavorLevels[flavor] ?? min
                HStack(spacing: 16) {
                    Text(flavor).font(.body.weight(.medium))
                    Slider(value: Binding(
                        get: { Double(vm.flavorLevels[flavor] ?? min) },
                        set: { vm.flavorLevels[flavor] = Int($0.rounded()) }
                    ), in: Double(min)...Double(max), step: 1)
                    .accessibilityLabel(flavor)
                    .accessibilityValue(config.flavorLabel(flavor, level: level) + " \(level)")
                    Text(config.flavorLabel(flavor, level: level))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 40, alignment: .trailing)
                }
                .frame(minHeight: 44)
            }
        }
    }
}
