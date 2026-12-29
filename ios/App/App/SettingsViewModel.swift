import SwiftUI

@MainActor
@Observable
final class SettingsViewModel {
    let progress = SyncEngine.progress
    var syncing: Bool { progress.running }
    var syncStatus: String {
        if syncing { return progress.stage }
        if let failure = progress.failure { return failure }
        if !diff.conflicts.isEmpty { return "有 \(diff.conflicts.count) 条记录需要选择保留版本" }
        if diff.hasDiff { return "有修改待同步" }
        if let date = progress.lastSuccess {
            let time = date.formatted(date: .omitted, time: .shortened)
            if progress.downloaded == 0 && progress.uploaded == 0 {
                return progress.categoriesChanged ? "\(time) 已更新类别" : "\(time) 已检查 · 没有新变更"
            }
            return "\(time) 已同步 · 收到 \(progress.downloaded) 条变更，上传 \(progress.uploaded) 项"
        }
        return "同步本机和云端的美食记录"
    }
    // git 式差异状态：↑本地待推送 / ↓远端更新 / ⚠冲突
    var diff = SyncDiffState()
    var showResolver = false
    // 构建号 = CI run 号（CI 注入 CFBundleVersion）；远端号来自 worker /api/version（转发 GitHub latest release）
    let currentBuild: Int
    var remoteBuild: Int?
    var versionStatus = "检查中…"

    init() {
        let raw = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        currentBuild = Int(raw) ?? 0
    }

    // 最近修改及其到远端的状态（SyncLog）
    var logEntries: [SyncLogEntry] = []
    func refreshLog() { logEntries = SyncLog.entries(limit: 10) }

    func recompute() {
        diff = SyncDiff.compute()
        refreshLog()
    }

    func runManualSync() async {
        guard !showResolver else { return }
        await SyncEngine.synchronize(manual: true)
        recompute()
        if progress.failure == nil && !diff.conflicts.isEmpty { showResolver = true }
    }

    // 冲突解决（整条二选一）；全解完自动继续同步
    func resolve(_ conflict: FoodConflict, choice: SyncDiff.Resolution) {
        SyncDiff.resolve(conflict, choice: choice)
        recompute()
        if diff.conflicts.isEmpty, showResolver {
            showResolver = false
            Task { await runManualSync() }
        }
    }

    // 检查更新：测试会话跳过（fixture 拦截不到 GitHub 语义，且保持冒烟截图确定）
    func checkVersion() async {
        guard !SmokeTour.enabled, !AutoTest.enabled else {
            versionStatus = "测试构建 \(currentBuild)"
            return
        }
        do {
            let build = try await API.getLatestBuild()
            remoteBuild = build
            if currentBuild == 0 {
                versionStatus = "远端 ipa-\(build)（本地构建号缺失，建议更新）"
            } else if build > currentBuild {
                versionStatus = "远端有新版本 ipa-\(build)，建议更新"
            } else {
                versionStatus = "已是最新版本"
            }
        } catch {
            versionStatus = "远端版本获取失败"
        }
    }
}
