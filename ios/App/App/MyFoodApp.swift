import SwiftUI

// @main SwiftUI 生命周期（替代 AppDelegate/SceneDelegate/MainTabBarController）
// 地图 | 历史 | 时令 | 设置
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
    }

    // 离线同步：启动/恢复联网时先静默拉取远端存暂存（git fetch，失败静默），
    // 再排空队列自动补传——冲突记录的队列项跳过，留给手动同步解决冲突后推送
    static func startSync() {
        NetworkMonitor.shared.start()
        NetworkMonitor.shared.onReconnect = { syncWhenOnline() }
        syncWhenOnline()
    }

    private static func syncWhenOnline() {
        Task { await SyncEngine.automatic() }
        Task { await SyncEngine.finishLegacyUpload() }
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
            HistoryView()
                .tabItem { Label("历史", systemImage: "clock") }
                .tag(AppTab.history)
            NavigationStack { SeasonalView() }
                .tabItem { Label("时令", systemImage: "leaf") }
                .tag(AppTab.seasonal)
            NavigationStack { SettingsView() }
                .tabItem { Label("设置", systemImage: "gearshape") }
                .tag(AppTab.settings)
        }
        .tint(Theme.primary)
        .onReceive(NotificationCenter.default.publisher(for: .myfoodDataSynced)) { _ in
            app.history.needsRefresh = true
            app.foodMap.needsRefresh = true
            if app.tab == .map { app.foodMap.onAppear() }
        }
    }
}

enum AppTab: Hashable {
    case map, history, seasonal, settings
}

// 全局状态容器：页面 ViewModel 挂这里，冒烟巡访据此驱动与断言（替代原 UIViewController 层级遍历）
@MainActor
@Observable
final class AppModel {
    static let shared = AppModel()

    var tab: AppTab = .history
    var historyPath: [Int] = [] {
        didSet {
            if historyPath.last != nil && historyPath.last != oldValue.last {
                detail = DetailViewModel()
            }
        }
    }
    let season = FruitCalendar()

    let history = HistoryViewModel()
    private(set) var detail = DetailViewModel()
    let foodMap = FoodMapViewModel()
}
