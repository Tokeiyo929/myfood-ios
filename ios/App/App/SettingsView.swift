import SwiftUI

struct SettingsView: View {
    @State private var model = SettingsViewModel()
    @State private var confirmLogout = false

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                syncCard
                logCard
                versionCard
                Button("退出登录", role: .destructive) { confirmLogout = true }
                    .confirmationDialog("退出后需重新验证手机号。本机待同步记录会保留。", isPresented: $confirmLogout, titleVisibility: .visible) {
                        Button("退出登录", role: .destructive) {
                            Task {
                                _ = try? await API.request("/auth/logout", method: "POST", body: [:])
                                OwnerSession.clear()
                            }
                        }
                    }
                Spacer()
            }
            .padding(20)
        }
        .background(Color(UIColor.systemBackground))
        .navigationTitle("设置")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { model.recompute() }
        .refreshable { await model.runManualSync() }
        .onChange(of: model.syncing) { _, running in
            if !running && !model.showResolver { model.recompute() }
        }
    }

    private var syncCard: some View {
        @Bindable var model = model
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("手动同步").font(.headline)
                    Text(model.syncStatus)
                        .font(.subheadline)
                        .foregroundStyle(model.progress.failure == nil ? Color.secondary : Color.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                if model.syncing {
                    Button("停止") { SyncEngine.cancel() }
                        .buttonStyle(.bordered)
                        .fixedSize()
                } else {
                    Button(syncAction) { Task { await model.runManualSync() } }
                        .buttonStyle(.borderedProminent)
                        .fixedSize()
                }
            }
            if model.syncing {
                if let fraction = model.progress.fraction {
                    ProgressView(value: fraction)
                } else {
                    ProgressView().controlSize(.small).accessibilityLabel(model.syncStatus)
                }
            } else if model.diff.hasDiff {
                Text(diffSummary).font(.footnote.weight(.medium)).foregroundStyle(Theme.primary)
            }
        }
        .padding(16)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
        .sheet(isPresented: $model.showResolver) {
            ConflictResolverSheet(model: model)
        }
    }

    private var syncAction: String {
        if model.progress.failure != nil { return "重试" }
        if !model.diff.conflicts.isEmpty { return "解决冲突" }
        return "立即同步"
    }

    private var diffSummary: String {
        var parts: [String] = []
        if model.diff.pendingCount > 0 { parts.append("↑\(model.diff.pendingCount) 待推送") }
        if model.diff.remoteChangeCount > 0 { parts.append("↓\(model.diff.remoteChangeCount) 远端更新") }
        if !model.diff.conflicts.isEmpty { parts.append("⚠\(model.diff.conflicts.count) 冲突") }
        return parts.joined(separator: " · ")
    }

    // 修改记录：每次写操作一行，标明是否已到远端数据库
    private var logCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("修改记录").font(.system(size: 15, weight: .bold))
            if model.logEntries.isEmpty {
                Text("暂无修改记录").font(.system(size: 13)).foregroundStyle(.secondary)
            } else {
                ForEach(model.logEntries) { e in logRow(e) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
    }

    private func logRow(_ e: SyncLogEntry) -> some View {
        var icon: String; var color: Color; var status: String
        switch e.status {
        case "synced": (icon, color, status) = ("checkmark.circle.fill", .green, "已到远端")
        case "pending": (icon, color, status) = ("clock", .orange, "待上传")
        case "failed": (icon, color, status) = ("exclamationmark.circle.fill", .red, "失败")
        default: (icon, color, status) = ("minus.circle", .gray, "已撤销")
        }
        var main = "\(timeText(e.time))  \(e.kindLabel)「\(e.target)」"
        if !e.detail.isEmpty { main += " · \(e.detail)" }
        return HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon).font(.system(size: 12)).foregroundStyle(color).padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                Text(main).font(.system(size: 13)).foregroundStyle(.primary)
                if let err = e.error {
                    Text(err).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            Spacer()
            Text(status).font(.system(size: 11, weight: .bold)).foregroundStyle(color)
        }
    }

    private func timeText(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = Calendar.current.isDateInToday(d) ? "HH:mm" : "M/d HH:mm"
        return f.string(from: d)
    }

    private var versionCard: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("版本").font(.system(size: 15, weight: .bold))
            Text(versionLine).font(.system(size: 13)).foregroundStyle(.secondary)
            Text(model.versionStatus).font(.system(size: 13)).foregroundStyle(Theme.primary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
        .task { await model.checkVersion() }
    }

    private var versionLine: String {
        var parts = ["当前构建 \(model.currentBuild)"]
        if let remote = model.remoteBuild { parts.append("远端 ipa-\(remote)") }
        return parts.joined(separator: " · ")
    }
}

// 冲突解决：逐条整选本地/远端版本，可展开字段差异明细；取消则保留冲突状态稍后再处理
struct ConflictResolverSheet: View {
    let model: SettingsViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("请逐条选择保留哪个版本。每次选择立即生效，全部处理后自动同步。")
                        .font(.system(size: 13)).foregroundStyle(.secondary)
                    ForEach(model.diff.conflicts) { conflict in
                        ConflictRow(conflict: conflict) { c, choice in
                            model.resolve(c, choice: choice)
                        }
                    }
                }
                .padding(16)
            }
            .navigationTitle("解决冲突")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("稍后继续") { dismiss() }
                }
            }
        }
    }
}

struct ConflictRow: View {
    let conflict: FoodConflict
    let onResolve: (FoodConflict, SyncDiff.Resolution) -> Void
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { expanded.toggle() } label: {
                HStack(spacing: 6) {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 11, weight: .bold)).foregroundStyle(.secondary)
                    Text(conflict.name).font(.system(size: 14, weight: .bold)).foregroundStyle(.primary)
                    Spacer()
                    Text("本地\(conflict.localKind) · 远端\(conflict.remoteKind)")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.plain)
            if expanded, !conflict.fields.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(conflict.fields) { f in
                        VStack(alignment: .leading, spacing: 1) {
                            Text(SyncDiff.fieldLabels[f.key] ?? f.key)
                                .font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                            Text("本地：\(f.local)").font(.system(size: 12))
                            Text("远端：\(f.remote)").font(.system(size: 12)).foregroundStyle(Theme.primary)
                        }
                    }
                }
                .padding(8)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 8))
            }
            HStack(spacing: 10) {
                Button { onResolve(conflict, .local) } label: {
                    Text("用本地版本")
                        .font(.system(size: 12, weight: .bold)).foregroundStyle(.white)
                        .padding(.horizontal, 12).frame(minHeight: 44)
                        .background(Theme.primary, in: RoundedRectangle(cornerRadius: 7))
                }
                .buttonStyle(.plain)
                Button { onResolve(conflict, .remote) } label: {
                    Text("用远端版本")
                        .font(.system(size: 12, weight: .bold)).foregroundStyle(Theme.primary)
                        .padding(.horizontal, 12).frame(minHeight: 44)
                        .background(Theme.primary.opacity(0.12), in: RoundedRectangle(cornerRadius: 7))
                }
                .buttonStyle(.plain)
                Spacer()
            }
        }
        .padding(12)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10))
    }
}
