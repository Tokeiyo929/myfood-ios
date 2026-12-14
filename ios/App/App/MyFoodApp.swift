import SwiftUI

// @main SwiftUI 生命周期（替代 AppDelegate/SceneDelegate/MainTabBarController）
// tab 布局：0 地图 | 1 轨迹 | 2 历史(中心) | 3 设置
@main
@MainActor
struct MyFoodApp: App {
    // 单例注入：SmokeTour/AutoTest 驱动 AppModel.shared，必须与 UI 用同一个实例
    @State private var app = AppModel.shared

    init() {
        #if DEBUG
        if AutoTest.enabled || SmokeTour.enabled {
            TestFixture.install() // 测试会话：fixture 服务端，不走离线同步
        } else {
            Self.startSync()
        }
        // 清刷新标记必须在一切 SwiftUI task 之前：autoTest 进程里首帧列表/地图的
        // .task 与 RootView.task 竞争主 actor，若仍挂 needsRefresh 会随时乱入
        // /api/config、/api/foods，数坏 CoreRegression 的请求计数断言（放 init 无竞态）
        if AutoTest.enabled {
            AppModel.shared.history.needsRefresh = false
            AppModel.shared.foodMap.needsRefresh = false
        }
        #else
        Self.startSync()
        #endif
        // 轨迹默认记录：启动即自动开始（测试模式跳过，避免首启弹窗干扰冒烟截图）
        if !SmokeTour.enabled, !AutoTest.enabled {
            TrackRecorder.shared.start()
        }
    }

    // 离线同步：启动/恢复联网时先静默拉取远端存暂存（git fetch，失败静默），
    // 再排空队列自动补传——冲突记录的队列项跳过，留给手动同步解决冲突后推送
    static func startSync() {
        NetworkMonitor.shared.start()
        let auto: () async throws -> Void = {
            await SyncDiff.fetchAndStash()
            try? await SyncEngine.drain(conflictIds: SyncDiff.compute().conflictIds)
            // 收尾对账（对齐手动同步）：推送后重拉远端、以真值重建快照并清暂存。
            // 否则 stash 停在推送前，自己刚推的内容会被误报为"远端更新/远端删除"
            if let fresh = await SyncDiff.fetchAndStash(force: true) {
                SyncDiff.rebuildSnapshot(foods: fresh)
                SyncDiff.clearStash()
                NotificationCenter.default.post(name: .myfoodDataSynced, object: nil)
            }
        }
        NetworkMonitor.shared.onReconnect = { Task { try? await auto() } }
        Task { try? await auto() }
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(app)
                .task {
                    SmokeTour.start() // CI 冒烟巡访（仅 -autoSmoke 时生效，内部有防重入）
                    AutoTest.start() // CI 自测（仅 -autoTest 时生效，内部有防重入）
                }
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var app = app
        TabView(selection: $app.tab) {
            NavigationStack { FoodMapView() }
                .tabItem { Label("地图", systemImage: "map") }
                .tag(AppTab.map)
            TrackRootView()
                .tabItem { Label("轨迹", systemImage: "calendar") }
                .tag(AppTab.tracks)
            HistoryView()
                .tabItem { Label("历史", systemImage: "clock") }
                .tag(AppTab.history)
            NavigationStack(path: $app.settingsPath) { SettingsView() }
                .tabItem { Label("设置", systemImage: "gearshape") }
                .tag(AppTab.settings)
        }
        .tint(Theme.primary)
    }
}

enum AppTab: Hashable {
    case map, tracks, history, settings
}

// 全局状态容器：页面 ViewModel 挂这里，冒烟巡访据此驱动与断言（替代原 UIViewController 层级遍历）
@MainActor
@Observable
final class AppModel {
    static let shared = AppModel()

    var tab: AppTab = .history
    var historyPath: [Int] = [] // 历史 tab 导航栈（详情页）
    var daysPath: [TrackDestination] = [] // 轨迹 tab 导航栈（每日记录/某天）
    var settingsPath: [String] = [] // 设置 tab 导航栈（时令蔬菜等二级页）

    let history = HistoryViewModel()
    let detail = DetailViewModel()
    let foodMap = FoodMapViewModel()
    let tracks = TrackViewModel()
    let dayVM = TrackViewModel()
    let days = TrackDaysViewModel()
}
