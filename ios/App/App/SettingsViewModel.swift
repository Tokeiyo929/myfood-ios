import SwiftUI

@MainActor
@Observable
final class SettingsViewModel {
    var syncing = false
    var syncStatus = "检查本地与远端的差异…"
    // git 式差异状态：↑本地待推送 / ↓远端更新 / ⚠冲突；无差异时同步按钮置灰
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

    var checkFailed = false
    var checking = false

    // 最近修改及其到远端的状态（SyncLog）
    var logEntries: [SyncLogEntry] = []
    func refreshLog() { logEntries = SyncLog.entries(limit: 10) }

    func refreshDiff(force: Bool = false) async {
        guard !syncing, !checking, !showResolver else { return }
        checking = true
        defer { checking = false }
        await SyncEngine.automaticTask?.value
        guard !Task.isCancelled else { return }
        if force || checkFailed || SyncDiff.needsFetch {
            do {
                _ = try await SyncDiff.fetchRemote()
                checkFailed = false
            } catch {
                guard !Task.isCancelled else { return }
                checkFailed = true
            }
        }
        recompute()
    }

    func recompute() {
        diff = SyncDiff.compute()
        guard !syncing else { return }
        if checkFailed {
            syncStatus = "无法检查远端，请重试"
        } else if !diff.conflicts.isEmpty {
            syncStatus = "有 \(diff.conflicts.count) 条记录两边都有修改，需要解决冲突"
        } else if diff.hasDiff {
            syncStatus = "本地与远端存在差异"
        } else {
            syncStatus = "本地与远端一致，无需同步"
        }
    }

    // 手动同步（git pull --rebase && git push）：先拉取远端合并非冲突变化，再排空离线队列推送；
    // 有冲突则停下来等用户逐条解决，完成后以服务端真值重建快照并广播各页刷新
    func runManualSync() async {
        guard !syncing, !checking else { return }
        syncing = true
        SyncEngine.manualInProgress = true
        defer { syncing = false; SyncEngine.manualInProgress = false }
        await SyncEngine.automaticTask?.value
        do {
            syncStatus = "正在拉取远端数据…"
            _ = try await SyncDiff.fetchRemote()
            checkFailed = false
            let applied = SyncDiff.applyRemoteChanges()
            recompute()
            if !diff.conflicts.isEmpty {
                syncStatus = "有 \(diff.conflicts.count) 条记录两边都有修改，需要解决冲突"
                showResolver = true
                return
            }
            syncStatus = applied > 0 ? "已合并远端 \(applied) 条变化，正在上传本地修改…" : "正在上传本地修改…"
            try await pushAndFinalize()
        } catch {
            syncStatus = "同步失败：\(error.localizedDescription)"
        }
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

    // 推送离线队列，再以服务端真值收尾；推送失败也尽力拉取（失败项留队列，状态显示部分失败）
    private func pushAndFinalize() async throws {
        var drainError: Error?
        do { try await SyncEngine.drain() } catch { drainError = error }
        let foods = try await SyncDiff.fetchRemote()
        let cats = try await API.getCategories()
        OfflineStore.rebuildRecords(foods)
        OfflineStore.saveCategories(cats["items"] as? [[String: Any]] ?? [])
        SyncDiff.rebuildSnapshot(foods: foods)
        if OfflineStore.pendingCount() == 0 { SyncDiff.clearStash() }
        NotificationCenter.default.post(name: .myfoodDataSynced, object: nil)
        recompute()
        refreshLog() // 重放后待上传项已翻成已到远端/失败
        if let e = drainError {
            syncStatus = "部分上传失败：\(e.localizedDescription)"
        } else if diff.hasDiff {
            syncStatus = "仍有待同步的修改"
        } else {
            syncStatus = "同步完成，本地与远端一致"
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
