import SwiftUI

// MARK: - 语音按钮（原 VoiceButton 移植）

struct VoiceButtonView: View {
    let recording: Bool
    var onStart: () -> Void
    var onEnd: () -> Void
    @State private var pressed = false

    var body: some View {
        Text("🎤")
            .font(.system(size: 20))
            .frame(width: 44, height: 44)
            .background(recording ? Color.red.opacity(0.5) : Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16))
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

// MARK: - 味道轮盘（Canvas 移植 FlavorWheelView 绘制与拖动数学）

struct FlavorWheelView: View {
    @Binding var levels: [String: Int]
    // 一次拖动只作用一个轴：按住生效时锁定，松手才解除
    @State private var activeAxis: Int?
    // 防误触（详情页在 ScrollView 里，零距离拖动会吃掉滚动并误改数值）：
    // 轻点=直接设值；按住 0.2s 进入连续拖动（轻震确认）；划过=正常滚动页面
    @State private var dragLive = false

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            Canvas { ctx, _ in
                guard let c = AppConfig.shared, !c.flavors.isEmpty else { return }
                let scale = c.flavorScale
                let cx = size.width / 2, cy = size.height / 2
                let r = min(size.width, size.height) * 0.34
                let n = c.flavors.count
                var pts: [(name: String, level: Int, x: CGFloat, y: CGFloat, angle: CGFloat)] = []
                for (i, v) in c.flavors.enumerated() {
                    let a = -CGFloat.pi / 2 + CGFloat(i) * CGFloat.pi * 2 / CGFloat(n)
                    pts.append((v, levels[v] ?? 0, cx + cos(a) * r, cy + sin(a) * r, a))
                }
                var frame = Path()
                frame.move(to: CGPoint(x: pts[0].x, y: pts[0].y))
                for p in pts.dropFirst() { frame.addLine(to: CGPoint(x: p.x, y: p.y)) }
                frame.closeSubpath()
                ctx.stroke(frame, with: .color(Color(red: 0.85, green: 0.78, blue: 1.0)), lineWidth: 1)
                for p in pts {
                    var spoke = Path()
                    spoke.move(to: CGPoint(x: cx, y: cy))
                    spoke.addLine(to: CGPoint(x: p.x, y: p.y))
                    ctx.stroke(spoke, with: .color(Color(red: 0.90, green: 0.87, blue: 0.94)), lineWidth: 1)
                }
                let maxLv = CGFloat(scale["max"]!), minLv = CGFloat(scale["min"]!)
                var data = Path()
                for (i, p) in pts.enumerated() {
                    let dist = r * (CGFloat(p.level) - minLv) / (maxLv - minLv)
                    let pt = CGPoint(x: cx + cos(p.angle) * dist, y: cy + sin(p.angle) * dist)
                    if i == 0 { data.move(to: pt) } else { data.addLine(to: pt) }
                }
                data.closeSubpath()
                ctx.fill(data, with: .color(Theme.primary.opacity(0.25)))
                ctx.stroke(data, with: .color(Theme.primary), lineWidth: 1.5)
                for p in pts {
                    let dist = r * (CGFloat(p.level) - minLv) / (maxLv - minLv)
                    let hp = CGPoint(x: cx + cos(p.angle) * dist, y: cy + sin(p.angle) * dist)
                    ctx.fill(Path(ellipseIn: CGRect(x: hp.x - 5, y: hp.y - 5, width: 10, height: 10)), with: .color(Theme.primary))
                    let lr = r * 1.35
                    let lp = CGPoint(x: cx + cos(p.angle) * lr, y: cy + sin(p.angle) * lr)
                    let text = c.flavorLabel(p.name, level: p.level)
                    ctx.draw(Text(text).font(.system(size: 11)).foregroundStyle(.gray), at: lp)
                }
            }
            .contentShape(Rectangle())
            .gesture(
                SpatialTapGesture()
                    .onEnded { g in
                        // 轻点：直接把最近轴设为点按位置的值
                        if let axis = nearestAxis(at: g.location, size: size) {
                            setLevel(at: g.location, size: size, axis: axis)
                        }
                    }
            )
            .highPriorityGesture(
                LongPressGesture(minimumDuration: 0.2)
                    .sequenced(before: DragGesture(minimumDistance: 0))
                    .onChanged { value in
                        guard case let .second(_, drag?) = value else { return }
                        if !dragLive {
                            dragLive = true
                            // 生效时视觉反馈弱：轻震一次让用户确认进入调整
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            // 命中最近轴；拖动中锁定首触轴，避免滑过中心时跳轴
                            activeAxis = nearestAxis(at: drag.location, size: size)
                        }
                        if let axis = activeAxis {
                            setLevel(at: drag.location, size: size, axis: axis)
                        }
                    }
                    .onEnded { _ in
                        dragLive = false
                        activeAxis = nil
                    }
            )
        }
    }

    // 命中最近轴（移植 nearestAxis）
    private func nearestAxis(at p: CGPoint, size: CGSize) -> Int? {
        guard let c = AppConfig.shared, !c.flavors.isEmpty else { return nil }
        let cx = size.width / 2, cy = size.height / 2
        let touchAngle = atan2(p.y - cy, p.x - cx)
        var hit = 0
        var bestDiff = CGFloat.greatestFiniteMagnitude
        for i in c.flavors.indices {
            let a = -CGFloat.pi / 2 + CGFloat(i) * CGFloat.pi * 2 / CGFloat(c.flavors.count)
            var diff = touchAngle - a
            while diff > .pi { diff -= 2 * .pi }
            while diff < -.pi { diff += 2 * .pi }
            if abs(diff) < bestDiff { bestDiff = abs(diff); hit = i }
        }
        return hit
    }

    // 投影长度映射回 level（移植 updateLevel）
    private func setLevel(at p: CGPoint, size: CGSize, axis: Int) {
        guard let c = AppConfig.shared, !c.flavors.isEmpty, c.flavors.indices.contains(axis) else { return }
        let scale = c.flavorScale
        let cx = size.width / 2, cy = size.height / 2
        let r = min(size.width, size.height) * 0.34
        guard r > 0 else { return }
        let a = -CGFloat.pi / 2 + CGFloat(axis) * CGFloat.pi * 2 / CGFloat(c.flavors.count)
        let proj = (p.x - cx) * cos(a) + (p.y - cy) * sin(a)
        let maxLv = CGFloat(scale["max"]!), minLv = CGFloat(scale["min"]!)
        let lv = Int(round(proj / r * (maxLv - minLv))) + scale["min"]!
        levels[c.flavors[axis]] = max(scale["min"]!, min(scale["max"]!, lv))
    }
}

// MARK: - 偏好竖条（拖动选偏好；移植 PreferenceTrack 交互）
// 防误触与 FlavorWheelView 同一套：轻点选值，按住 0.2s 才连续拖动，划过不误改

struct PreferenceTrackView: View {
    let selectedLevel: Int?
    var onLevel: (Int) -> Void
    @State private var dragLive = false

    var body: some View {
        GeometryReader { geo in
            let options = AppConfig.shared?.preferences ?? []
            let minL = options.first?.level ?? 0
            let maxL = options.last?.level ?? 100
            let sel = options.first { $0.level == selectedLevel }
            ZStack(alignment: .bottom) {
                RoundedRectangle(cornerRadius: 8).fill(Color(.secondarySystemBackground))
                if let sel {
                    let pct = CGFloat(sel.level - minL) / CGFloat(maxL - minL)
                    Rectangle()
                        .fill(Theme.primary.opacity(0.25))
                        .frame(height: max(0, min(1, pct)) * geo.size.height)
                        .frame(maxHeight: .infinity, alignment: .bottom)
                    VStack {
                        Text(sel.face).font(.system(size: 24))
                        Spacer()
                        Text(sel.label).font(.system(size: 13, weight: .bold)).foregroundStyle(Theme.primary)
                    }
                    .padding(.vertical, 4)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
            .gesture(
                SpatialTapGesture()
                    .onEnded { g in
                        guard options.count >= 2 else { return }
                        setLevel(y: g.location.y, height: geo.size.height, minL: minL, maxL: maxL)
                    }
            )
            .highPriorityGesture(
                LongPressGesture(minimumDuration: 0.2)
                    .sequenced(before: DragGesture(minimumDistance: 0))
                    .onChanged { value in
                        guard options.count >= 2, case let .second(_, drag?) = value else { return }
                        if !dragLive {
                            dragLive = true
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        }
                        setLevel(y: drag.location.y, height: geo.size.height, minL: minL, maxL: maxL)
                    }
                    .onEnded { _ in dragLive = false }
            )
        }
        .overlay {
            if selectedLevel == nil {
                Text("请选择").font(.system(size: 13, weight: .bold)).foregroundStyle(Theme.primary)
            }
        }
    }

    private func setLevel(y: CGFloat, height: CGFloat, minL: Int, maxL: Int) {
        guard height > 0, maxL > minL else { return }
        let ratio = max(0, min(1, 1 - y / height))
        onLevel(Int(round(CGFloat(minL) + ratio * CGFloat(maxL - minL))))
    }
}
