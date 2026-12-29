import SwiftUI

// @main SwiftUI 生命周期（替代 AppDelegate/SceneDelegate/MainTabBarController）
// 地图 | 历史 | 时令 | 设置
@main
@MainActor
struct MyFoodApp: App {
    // 单例注入：SmokeTour/AutoTest 驱动 AppModel.shared，必须与 UI 用同一个实例
    @State private var app = AppModel.shared

    @State private var unlocked = AutoTest.enabled || (!SmokeTour.enabled && OwnerSession.read() != nil)

    init() {
        #if DEBUG
        if AutoTest.enabled || SmokeTour.enabled {
            TestFixture.install() // 测试会话：fixture 服务端，不走离线同步
        }
        // 清刷新标记必须在一切 SwiftUI task 之前：autoTest 进程里首帧列表/地图的
        // .task 与 RootView.task 竞争主 actor，若仍挂 needsRefresh 会随时乱入
        // /api/config、/api/foods，数坏 CoreRegression 的请求计数断言（放 init 无竞态）
        if AutoTest.enabled {
            AppModel.shared.history.needsRefresh = false
            AppModel.shared.foodMap.needsRefresh = false
        }
        #endif
        if !AutoTest.enabled && !SmokeTour.enabled { NetworkMonitor.shared.start() }
    }

    // 离线同步：启动/恢复联网时先静默拉取远端存暂存（git fetch，失败静默），
    // 再排空队列自动补传——冲突记录的队列项跳过，留给手动同步解决冲突后推送
    static func startSync() {
        NetworkMonitor.shared.onReconnect = { syncWhenOnline() }
        syncWhenOnline()
    }

    private static func syncWhenOnline() {
        Task { await SyncEngine.automatic() }
        Task { await SyncEngine.finishLegacyUpload() }
    }

    var body: some Scene {
        WindowGroup {
            Group {
                if unlocked || (SmokeTour.enabled && app.smokeUnlocked) {
                    RootView()
                        .environment(app)
                        .task {
                            if !AutoTest.enabled && !SmokeTour.enabled { Self.startSync() }
                            AutoTest.start()
                        }
                } else {
                    OwnerLoginView { unlocked = true }
                }
            }
            .task { SmokeTour.start() }
            .onReceive(NotificationCenter.default.publisher(for: OwnerSession.expired)) { _ in
                SyncEngine.cancel()
                NetworkMonitor.shared.onReconnect = nil
                unlocked = false
            }
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var app = app
        TabView(selection: $app.tab) {
            NavigationStack(path: $app.mapPath) { FoodMapView() }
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

    var smokeUnlocked = false
    var tab: AppTab = .history
    var mapPath: [FoodMapRoute] = [] {
        didSet {
            if case .food? = mapPath.last, mapPath.last != oldValue.last { detail = DetailViewModel() }
        }
    }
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

struct OwnerLoginView: View {
    let onLogin: () -> Void
    @State private var phone = ""
    @State private var code = ""
    @State private var sending = false
    @State private var retryAt = Date.distantPast
    @State private var message = ""
    @FocusState private var focus: Input?
    private enum Input { case phone, code }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("觅食记").font(.largeTitle.bold())
                Text("使用机主手机号登录，查看和同步你的记录。")
                    .foregroundStyle(.secondary)
                VStack(spacing: 0) {
                    HStack(spacing: 12) {
                        Text("+86").foregroundStyle(.secondary)
                        TextField("手机号", text: $phone)
                            .textContentType(.telephoneNumber)
                            .keyboardType(.phonePad)
                            .focused($focus, equals: .phone)
                            .onChange(of: phone) { _, _ in code = ""; message = "" }
                    }
                    .frame(minHeight: 56)
                    Divider()
                    HStack {
                        TextField("6 位验证码", text: $code)
                            .textContentType(.oneTimeCode)
                            .keyboardType(.numberPad)
                            .focused($focus, equals: .code)
                            .onChange(of: code) { _, text in
                                code = String(text.filter { $0.isASCII && $0.isNumber }.prefix(6))
                            }
                        TimelineView(.periodic(from: .now, by: 1)) { time in
                            let remaining = Int(ceil(retryAt.timeIntervalSince(time.date)))
                            Button(remaining > 0 ? "\(remaining) 秒后重发" : "获取验证码") {
                                submit(verify: false)
                            }
                            .font(.subheadline.weight(.medium))
                            .disabled(phone.isEmpty || remaining > 0)
                        }
                    }
                    .frame(minHeight: 56)
                }
                .padding(.horizontal, 16)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
                if !message.isEmpty { Text(message).font(.footnote).foregroundStyle(.secondary) }
                Button { submit(verify: true) } label: {
                    HStack {
                        if sending { ProgressView().tint(.white) }
                        Text("登录").fontWeight(.semibold)
                    }
                    .frame(maxWidth: .infinity, minHeight: 36)
                }
                .buttonStyle(.borderedProminent)
                .disabled(phone.isEmpty || code.count != 6)
            }
            .disabled(sending)
            .frame(maxWidth: 460)
            .padding(24)
            .padding(.top, 54)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Color(.systemGroupedBackground))
        .tint(Theme.primary)
    }

    private func submit(verify: Bool) {
        guard !sending else { return }
        sending = true
        message = ""
        Task { @MainActor in
            defer { sending = false }
            do {
                try await OwnerSession.login(phone: phone, code: verify ? code : nil)
                if verify {
                    focus = nil
                    onLogin()
                } else {
                    retryAt = Date().addingTimeInterval(60)
                    message = "验证码已发送，5 分钟内有效。"
                    focus = .code
                }
            } catch {
                message = error.localizedDescription
            }
        }
    }
}
