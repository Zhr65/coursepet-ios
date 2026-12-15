// MARK: - CoursePet 主 App（含 Live Activity 启动检查）
import SwiftUI
import ActivityKit
import UserNotifications

// 登出广播：设置页退出登录 → ContentView 强制重建回到登录页
extension Notification.Name {
    static let coursepetForceLogout = Notification.Name("coursepet.forceLogout")
    /// 数据集 scope 变化（换账号登录 / 冷启动对齐到新 id）→ 各缓存层清旧数据重读。
    /// 校园凭据、作业/快递等按 scope 分家的数据都监听这个，避免串号。
    static let coursepetAccountChanged = Notification.Name("coursepet.accountChanged")
    static let coursepetIntelligentModeChanged = Notification.Name("coursepet.intelligentModeChanged")
    // 登录页"未配置服务器 / 已配置服务器"点击 → ContentView 切到设置 tab
    static let coursepetOpenSettings = Notification.Name("coursepet.openSettings")
    /// 切到「学校」tab 时发出：学校页收到后静默刷新（电费数字会变）
    static let coursepetSchoolTabAppeared = Notification.Name("coursepet.schoolTabAppeared")
}

@main
struct CoursePetApp: App {
    @StateObject private var dataManager = DataManager.shared
    @Environment(\.scenePhase) private var scenePhase
    /// 本进程是否真正到过前台。兼作两用：
    /// ① 首次为 true 的那一刻才跑冷启动任务；② 区分两种 .background——
    /// 用户从界面退到后台（要打结算终点）vs 系统为执行灵动岛/锁屏按钮 Intent
    /// 在后台拉起进程（首帧即 .background、从未到过前台，绝不能打点，
    /// 否则会把 App 已死的那段时间也算进专注）
    @State private var didBecomeActive = false

    init() {
        // 启动时把 Bundle 内置的宠物 PNG 帧安装到 App Group 容器（已装过则跳过），
        // 这样主 App / Widget / 灵动岛都会优先显示真实形象图而不是程序化兜底宠物
        PetAssetInstaller.installIfNeeded()
        // 建好 Documents/Pet3D/ 目录，让 3D 宠物模型（.usdz）能从「文件」App 直接投放
        Pet3DModelLocator.prepareImportFolder()
        // ⚠️ 自动结算/清孤儿岛**不能放这里**：灵动岛/锁屏的暂停·继续·结束按钮是主 App
        // 里的 App Intent，系统为执行它会在**后台拉起 App 进程**（不打开界面）。此时
        // init() 若跑清理会把正在进行的专注岛 end 掉、把专注会话提前结算。
        // 故挪到「App 真正回到前台可见」的 .active 时序点（后台被 Intent 拉起不触发）。
        // 通知点击路由 + 前台横幅：center 对 delegate 是弱引用，必须保活（shared 单例持有）
        UNUserNotificationCenter.current().delegate = NotificationRouter.shared
        // 主 App 启动时注入数据保存钩子：每次保存/清空数据后重建本地课程提醒通知。
        // DataManager 在 Shared 中不能引用主 App 类型，故用静态钩子解耦；
        // Widget / Live Activity 扩展进程中该钩子保持 nil，不影响扩展。
        DataManager.onStateSaved = {
            NotificationManager.refreshAll()
            // 数据变化（加/删课程等）后立即检查：若新课程已在课前 15 分钟窗口内，马上上灵动岛
            LiveActivityManager.checkAndStartIfNeeded()
        }
        // 快递增删/取件后重建取件提醒通知（独立于 onStateSaved，扩展进程不注入）
        DataManager.onParcelsChanged = {
            NotificationManager.refreshAll()
        }
        // 作业增删/勾选后也重建通知：让 DDL 三级轰炸始终与最新作业数据一致
        DataManager.onHomeworksChanged = {
            NotificationManager.refreshAll()
        }
        // 课表导入/删改后即时同步到服务器（原则 7 数据同源）：
        // 服务器模式开启时，后端 Agent 查的课表永远与手机一致；指纹节流，无变化零开销
        DataManager.onCoursesChanged = {
            let server = AgentConfigStore.loadServerConfig()
            guard server.isConfigured else { return }
            Task {
                await AgentRemoteClient.syncCoursesIfNeeded(baseURL: server.baseURL,
                                                            username: server.username,
                                                            password: server.password)
            }
        }
        // 多课程表切换/新建/删除后重建本地通知（按当前活动课表的课程集合重新调度）
        DataManager.onTimetablesChanged = {
            NotificationManager.refreshAll()
            LiveActivityManager.checkAndStartIfNeeded()
        }
        // 账本增删后同步服务器（多端统一账本）：新增上传、删除远端删除，失败静默不挡本地
        DataManager.onLedgerChanged = { added, deletedId in
            let server = AgentConfigStore.loadServerConfig()
            guard server.isConfigured else { return }
            Task {
                if let added {
                    await AgentRemoteClient.pushLedgerEntry(baseURL: server.baseURL,
                                                            username: server.username,
                                                            password: server.password,
                                                            entry: added)
                } else if let deletedId {
                    await AgentRemoteClient.deleteLedgerEntryRemote(baseURL: server.baseURL,
                                                                    username: server.username,
                                                                    password: server.password,
                                                                    entryId: deletedId)
                }
            }
        }
        // 位置提醒：冷启动重建地理围栏（幂等，可重复调用）
        LocationReminderManager.shared.bootstrap()
        // 短信助手：开关开着就装私有 API 监听（轻量无副作用，后台被 Intent 拉起也无害；
        // 不碰专注岛/结算，不存在 cleanupOrphansOnLaunch 那种 init 禁区问题）
        SMSSyncManager.bootstrap()
        // 全局导航/标签栏液态玻璃化（见 GlassTheme.swift）
        GlassChrome.install()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(dataManager)
                // darkMode 是 DataManager 的 @Published 属性，切换设置后立即生效
                .preferredColorScheme(dataManager.darkMode ? .dark : .light)
        }
        .onChange(of: scenePhase) { phase in
            switch phase {
            case .active:
                // 首次真正回到前台才跑冷启动任务（挪出 init() 的原因见 init() 说明：
                // 后台被岛按钮 Intent 拉起时 init() 会误清专注岛/误结算正在进行的专注）
                let firstActivation = !didBecomeActive
                didBecomeActive = true
                if firstActivation {
                    // 杀掉 App / 岛按钮结束时没走正常结束流程的专注：补最后一段 + 补奖励
                    FocusAutoSettle.settleOnLaunch()
                    // 杀后台后系统里的专注岛 Activity 不会自动移除（会继续计时），
                    // 而专注状态只存内存、重开必然丢失 —— 清掉这种孤儿活动
                    FocusActivityManager.cleanupOrphansOnLaunch()
                }
                // App 回到前台时检查是否需要启动 Live Activity
                LiveActivityManager.checkAndStartIfNeeded()
                // App 回到前台：按最新课表重建未来 7 天的课程提醒通知
                NotificationManager.refreshAll()
                // 定时任务结果拉取（Muse 式异步任务；60s 内部节流，严禁挂 refreshAll 链）
                NotificationManager.refreshAgentTasks()
                // 作业平台同步拉取（服务器 30 分钟轮询学习通；端侧 3 分钟节流，静默失败）
                Task { await AgentRemoteClient.syncAssignmentsIfNeeded() }
                // 主动性检查：看一眼现在什么处境，有该说的话就自己开口
                //（夜间静音、每信号每天一次、每天 2 条上限都在内部拦掉了）
                Task { await ProactiveEngine.check(dataManager: dataManager) }
                // 位置提醒：回前台重建围栏（手动杀掉 App 导致围栏失效后自愈）
                LocationReminderManager.shared.bootstrap()
                // 已取件 24 小时后自动清理（用户不用手动删）
                dataManager.cleanupPickedParcels()
                // 彩蛋成就：早上 8 点前打开 App 解锁「早起鸟」（静默解锁，成就墙可见）
                if Calendar.current.component(.hour, from: Date()) < 8 {
                    AchievementManager.unlockIfNeeded("early_bird")
                }
            case .inactive:
                // 控制中心 / 下拉通知触发 inactive：只检查课程岛，别动专注岛
                //（用户可能只是拉一下控制中心，不想专注计时停）
                LiveActivityManager.checkAndStartIfNeeded()
            case .background:
                // 只打退后台时刻（冷启动结算的终点），不 end 岛。
                // iOS 不给区分"按 Home 退后台"和"杀 App"的 API——两个都是 .background。
                // 退后台不动岛，杀 App 时冷启动 FocusAutoSettle 自动结算。
                // 条件 didBecomeActive：排除"系统为跑岛按钮 Intent 在后台拉起进程"
                // 这种情况（首帧就是 .background，从未到过前台，不能打点）
                if didBecomeActive, FocusActiveSegment.get() != nil {
                    FocusActiveSegment.markBackground()
                }
            @unknown default:
                break
            }
        }
    }
}

// MARK: - 主界面 TabView
struct ContentView: View {
    @EnvironmentObject var dataManager: DataManager
    @State private var selectedTab = 0
    /// 登录态（读 AuthKeychain 的 refresh_token；有就认为已登录，access_token 过期由网络层自动续）
    @State private var isLoggedIn = AuthStore.isLoggedIn
    /// 用户在登录页点过"先跳过"：不再拦登录墙，直到真正登录或登出
    @AppStorage("auth.skipped") private var skippedLogin = false
    /// 正在尝试自动续 Token（防止闪一下登录页再闪回主页）
    @State private var autoRefreshing = true
    /// 智能模式总开关（极简模式=关=移除聊聊 tab + 停 AI 功能）
    /// 注意：必须读 App Group suite（StorageLocation.defaults），因为设置页写入 App Group。
    /// 用 @Published 状态 + onChange 监听实现 App Group UserDefaults 观察。
    @State private var intelligentMode: Bool = StorageLocation.defaults.object(forKey: "intelligent.mode") as? Bool ?? true
    /// 扫一扫全屏页（coursepet://scan 深链触发：事务页按钮/锁屏小组件/Siri 快捷指令都汇到这里）
    @State private var showScanner = false
    /// 校园扫码路由（锁屏的洗浴/洗衣/吹风小组件、学校页按钮都汇到这里）
    @ObservedObject private var campusRouter = CampusQRRouter.shared
    /// 学校教务课表导入全屏页（登录成功后若已绑定学校且本地无课，自动弹出）
    @State private var showJiaoWuImport = false
    /// 设置全屏页（「我的」页点设置进来；不再占 tab 位，但仍是全屏可读的一页）
    @State private var showSettingsFull = false

    var body: some View {
        Group {
            if autoRefreshing {
                ProgressView("登录中…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if !isLoggedIn && !skippedLogin {
                LoginView(onLoggedIn: {
                    // 登录成功 = 本地数据换主人：先把数据集切到这个账号，再让他进主页。
                    // 顺序不能反——先进主页的话，首帧渲染的是上一个人的课表
                    alignDatasetScope()
                    isLoggedIn = true
                }, onSkipped: {
                    withAnimation { skippedLogin = true }
                })
            } else {
                mainTabs
            }
        }
        // 监听设置页智能模式开关变化（设置页 Toggle 发通知，因为它写 App Group suite，
        // @AppStorage 读不到；这里用 @State + 通知刷新）
        .onReceive(NotificationCenter.default.publisher(for: .coursepetIntelligentModeChanged)) { _ in
            intelligentMode = StorageLocation.defaults.object(forKey: "intelligent.mode") as? Bool ?? true
        }
        .task { await tryAutoRefresh() }
        .onReceive(NotificationCenter.default.publisher(for: .coursepetForceLogout)) { _ in
            withAnimation {
                isLoggedIn = false
                skippedLogin = false   // 登出后回到登录页（而不是又跳过）
            }
        }
        // 登录页点"未配置服务器" / "已配置服务器" → 打开设置全屏页
        // 仅当用户已登录或游客模式进到主界面时才会触发（登录页本身就是登录态的反面）
        .onReceive(NotificationCenter.default.publisher(for: .coursepetOpenSettings)) { _ in
            if isLoggedIn || skippedLogin {
                // 设置已从 tab 挪成全屏页（底部只剩课表/事务/专注/我的四个），
                // 所以这里不再改 selectedTab，直接弹页
                selectedTab = 3
                showSettingsFull = true
            }
        }
        // 扫一扫全屏页。两个入口共用一个 cover：
        //   · showScanner —— 通用扫一扫（事务页按钮 / 锁屏扫码小组件 / Siri）
        //   · campusRouter.shouldPresentScanner —— 校园扫码（锁屏洗浴/洗衣/吹风小组件、
        //     学校页三个入口），扫完把内容交回路由再进流程页
        // 曾经是两个独立的 fullScreenCover，同时触发时只有前一个生效、后一个被静默吞掉；
        // 合成一个后用 isPresented 的组合值决定行为，不再有覆盖顺序问题。
        .fullScreenCover(isPresented: Binding(
            get: { showScanner || campusRouter.shouldPresentScanner },
            set: { newValue in
                if !newValue {
                    showScanner = false
                    campusRouter.cancel()
                }
            }
        )) {
            if campusRouter.shouldPresentScanner {
                ScanCodeView(onScanned: { content in
                    campusRouter.handleScanned(content)
                }, onCancel: {
                    campusRouter.cancel()
                })
            } else {
                ScanCodeView()
            }
        }
        // 扫码完成后的流程页
        .sheet(item: $campusRouter.activeFlow) { flow in
            CampusFlowView(flow: flow, content: campusRouter.scannedContent ?? "")
        }
        // 设置全屏页：「我的」点设置 / 登录页点服务器入口都汇到这里
        .fullScreenCover(isPresented: $showSettingsFull) {
            SettingsView()
        }
        // 学校教务课表导入全屏页（登录后自动跳 / 设置页手动进）
        .fullScreenCover(isPresented: $showJiaoWuImport) {
            if let school = SchoolCatalog.schools.first {
                JiaoWuLoginView(school: school)
            }
        }
        // 登录态变为已登录（登录页登录成功）→ 先推本地课表上云、再从云拉回合并，
        // 自愈「重签清本地」导致的数据丢失（见 syncAfterLogin）
        .onChange(of: isLoggedIn) { newValue in
            if newValue {
                alignDatasetScope()
                syncAfterLogin()
                // 自动跳学校课表导入：已绑定学校 + 记住了学号 + 本地还没课 → 弹 WebView 让用户登教务拉课表
                let bound = UserDefaults.standard.integer(forKey: "school.boundId")
                if bound > 0, JiaoWuStore.hasStudent(), DataManager.shared.courses.isEmpty,
                   let school = SchoolCatalog.school(byId: bound) {
                    showJiaoWuImport = true
                }
            }
        }
    }

    /// App 启动时：如果 Keychain 里有 refresh_token，先静默换新 access_token。
    /// 成功 → 进主页；连不上（offline）→ 保留登录态照样进主页（业务层 401 时网络层会再兜底续）；
    /// 只有服务器明确拒绝（invalid，token 真失效已清 Keychain）→ 显示登录页。
    private func tryAutoRefresh() async {
        defer { autoRefreshing = false }
        // 0) 本地数据集先对齐 Keychain 里的账号：老版本升级上来时 Keychain 有登录态
        //    但没有 dataset.activeScope，不对齐就会一直读写未隔离的老路径，
        //    换账号后看到的还是上一个人的数据
        alignDatasetScope()
        guard isLoggedIn else { return }
        let server = AgentConfigStore.loadServerConfig()
        guard server.isConfigured else {
            // 没配服务器地址——没服务器可连，保持登录状态（端侧模式）
            return
        }
        if await AuthStore.refreshAccessToken(baseURL: server.baseURL) == .invalid {
            // refresh_token 已被服务器拒绝且清掉了——回登录页
            isLoggedIn = false
            return
        }
        // 刷新生效：老 Keychain 里没有 user_id，这一次刷新把它补齐了 → 再对齐一次
        alignDatasetScope()
        // 冷启动自愈：本地课表为空（重签清容器 / 写盘被打断 / 解码失败）时，
        // 静默从服务器拉回一份。以前只有"登录那一刻"才合并，冷启动不复原，
        // 表现为"隔一段时间课表就没了，得去设置页手动点恢复"。
        if isLoggedIn, DataManager.shared.courses.isEmpty {
            await autoRestoreCoursesIfEmpty(server: server)
        }
    }

    /// 把本地数据集对齐到 Keychain 里的当前账号（scope 真的变了才切）。
    /// 未登录、或老 Keychain 里没有 user_id 时 scope = nil —— 保持未隔离的老路径不动，
    /// 绝不因为拿不到标识就把用户数据清空。
    private func alignDatasetScope() {
        let scope = AuthStore.currentScope
        guard DataManager.shared.datasetScope != scope else { return }
        DataManager.shared.switchDataset(scope: scope)
        // 同步指纹也跟着换人：否则新账号的课表指纹可能恰好等于上一个人的，被"没变化"跳过
        AgentRemoteClient.invalidateSyncState()
        // 通知按 scope 分家的缓存层（校园凭据等）清旧数据、重读当前账号的。
        // 放在 switchDataset 之后，保证监听方读到的已经是新 scope。
        NotificationCenter.default.post(name: .coursepetAccountChanged, object: nil)
    }

    /// 启动时本地课表为空 → 静默从服务器拉回（不弹窗、不打扰；失败就保持空，用户仍可手动恢复）
    private func autoRestoreCoursesIfEmpty(server: AgentConfigStore.ServerConfig) async {
        // 用户刚在设置里主动清空过课表：别自作聪明恢复回来（否则"清空"清不掉）
        guard !DataManager.shared.userClearedCoursesRecently else { return }
        do {
            let (courses, semester) = try await AgentRemoteClient.fetchCourses(
                baseURL: server.baseURL, username: server.username, password: server.password)
            guard !courses.isEmpty else { return }
            let added = DataManager.shared.restoreCoursesFromServer(courses, semesterStartDate: semester)
            print("[CoursePetApp] 启动自愈：本地为空，从服务器恢复 \(added) 门课程")
        } catch {
            // 离线/服务器不可达：保持现状，下次启动再试
        }
    }

    /// 登录成功后触发：先把本地现有课表推到服务器（防本地有、服务器没有时丢失），
    /// 再从服务器拉回合并（服务器有、本地没有时救回）。重签清本地后下次登录即自愈。
    private func syncAfterLogin() {
        let server = AgentConfigStore.loadServerConfig()
        guard server.isConfigured else { return }
        Task {
            // 1) 本地有课就先上传，确保云端始终有最新一份（重签清本地前的最后一次保险）
            await AgentRemoteClient.syncCoursesIfNeeded(baseURL: server.baseURL,
                                                        username: server.username,
                                                        password: server.password)
            // 2) 再从云端拉回合并：云端有、本地没有的课程补回（去重键 名称+星期+开始时间）
            do {
                let (courses, semester) = try await AgentRemoteClient.fetchCourses(
                    baseURL: server.baseURL, username: server.username, password: server.password)
                if !courses.isEmpty {
                    let added = DataManager.shared.restoreCoursesFromServer(
                        courses, semesterStartDate: semester)
                    print("[CoursePetApp] 登录后从服务器合并课表 \(added) 门")
                }
            } catch {
                // 静默：网络失败时登录体验不受影响
            }
        }
    }

    // MARK: - 主 Tab

    @ViewBuilder
    private var mainTabs: some View {
        ZStack(alignment: .bottom) {
            TabView(selection: $selectedTab) {
                NavigationStack {
                    ScheduleMainView()
                }
                .tabItem {
                    Label("课表", systemImage: "calendar")
                }
                .tag(0)

                // 「生活」：作业 / 快递 / 专注 三分段。
                // 记账删掉了（2026-12）：手动记账是低频伪需求，短信/银行短信自动记账
                // 仍在后台跑（DataManager.ledgerEntries 与服务器同步逻辑一并保留），
                // 只是不再给手动录入的 UI 入口。腾出的分段位给了专注——
                // 专注原来是独立 tab，测试它的使用频率没有高到值得独占一格。
                LifeView()
                    .badge(dataManager.pendingCount > 0 ? Text("\(dataManager.pendingCount)") : nil)
                    .tabItem {
                        Label("生活", systemImage: "checklist")
                    }
                    .tag(1)

                // 「学校」：校园数据。电费 / 校园卡 / 空教室 / 考试 / 成绩 / 教材 / 洗浴洗衣吹风
                SchoolView()
                    .tabItem {
                        Label("学校", systemImage: "building.columns")
                    }
                    .tag(2)

                // 「我的」：AI 对话 + 设置入口 + 专注统计入口
                MineView(
                    intelligentMode: intelligentMode,
                    onOpenSettings: { showSettingsFull = true }
                )
                .tabItem {
                    Label("我的", systemImage: "person.crop.circle")
                }
                .tag(3)
            }
            .tint(Color(.systemIndigo))
            // 切到「学校」tab 时发通知 → 学校页静默刷电量/数据
            .onChange(of: selectedTab) { tab in
                if tab == 2 {
                    NotificationCenter.default.post(name: .coursepetSchoolTabAppeared, object: nil)
                }
            }

            // 全局下节课悬浮条：正在上课 / 课前 15 分钟内出现，点击跳课表 tab
            // 只在「事务」「我的」tab 显示——专注页有计时环、课表页自己有下节课视图，
            // 这些 tab 底部都有常驻 UI，悬浮条会挡住
            if selectedTab == 1 || selectedTab == 3 {
                NextCourseBanner(onTap: { selectedTab = 0 })
                    .padding(.bottom, 58)
            }
        }
        // 前台驻留期间每分钟检查一次：进入"课前 15 分钟"窗口或正在上课的课程
        // 自动上灵动岛（checkAndStartIfNeeded 幂等，已有同课程 Activity 时只会更新）
        .onReceive(Timer.publish(every: 60, on: .main, in: .common).autoconnect()) { _ in
            LiveActivityManager.checkAndStartIfNeeded()
        }
        // 小组件 / 灵动岛点击直达：coursepet://schedule|todo|feed|focus|settings
        // 快捷指令入口：coursepet://parcel?text=<URL编码的取件短信全文>（Shortcuts "收到短信"自动化调用）
        // 通知点击路由也汇入 handleDeepLink（NotificationRouter post 同名事件）
        .onOpenURL { url in
            handleDeepLink(url)
        }
        .onReceive(NotificationCenter.default.publisher(for: .coursepetOpenNotificationRoute)) { note in
            if let url = note.userInfo?["url"] as? URL {
                handleDeepLink(url)
            }
        }
    }

    /// 深链统一入口：小组件/灵动岛/聊天卡片/通知点击，都走这里切 tab
    private func handleDeepLink(_ url: URL) {
        // tab 固定 0..3（课表/生活/学校/我的）
        switch url.host {
        case "schedule": selectedTab = 0
        case "todo":     selectedTab = 1     // 兼容旧链接：作业仍在「生活」页
        case "life":     selectedTab = 1
        case "school":   selectedTab = 2
        // 专注不再是独立 tab，深链进「生活」页（专注是其中一段）
        case "focus":    selectedTab = 1
        // feed（养成）页已并入「我的」，深链沿用到该 tab
        case "feed":     selectedTab = 3
        case "settings":
            selectedTab = 3
            showSettingsFull = true
        case "scan":
            // 带 target 参数时先记下意图（锁屏的洗浴/洗衣/吹风小组件用这条）
            let target = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "target" })?.value
            if let t = target, let flow = CampusFlow(rawValue: t) {
                CampusQRRouter.shared.begin(target: flow)
            } else {
                showScanner = true
            }
        case "pay":
            // 锁屏付款码小组件的中转落点：小组件扩展进程里 openURL 会丢掉 path
            // （只把目标 App 拉到前台，落首页而不是付款码页），所以小组件只发
            // coursepet://pay?app=wechat|alipay 回到主 App，由这里用 UIApplication.open
            // 去唤起 —— 主 App 进程没有扩展进程的那层限制。
            QuickPayLauncher.open(target: payTarget(from: url))
        case "parcel":
            selectedTab = 1
            dataManager.pendingParcelSMS = Self.parcelPayload(from: url)
        default: break
        }
    }

    /// 从 coursepet://pay?app=wechat 取目标；不认识一律当微信（小组件只有两种）
    private func payTarget(from url: URL) -> QuickPayLauncher.Target {
        let app = (URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "app" })?.value ?? "").lowercased()
        return app == "alipay" ? .alipay : .wechat
    }

    /// 从 coursepet://parcel?text=… 里抠出短信全文。
    /// 快捷指令拼 URL 时有三类常见坑，这里全部兜住：
    /// ① 参数名被换行/空白污染（"?\ntext=…"）→ 标准解析取不到，但 host 仍是 parcel，
    ///    表现为"能跳到快递但什么都不识别"；直接在原始串里找 text=
    /// ② 变量里的 % 被 Shortcuts 二次编码（%E3%80%90 变成 %25E3%25%80）→ 只解一次会得到
    ///    字面百分号，中文匹配不上；循环解码两层
    /// ③ 变量被插到了前缀之前，短信跑到 scheme 前面 → 取 coursepet:// 左侧那段
    private static func parcelPayload(from url: URL) -> String {
        if let value = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?
            .first(where: { $0.name.trimmingCharacters(in: .whitespacesAndNewlines) == "text" })?
            .value,
           !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return decodeRepeatedly(value)
        }
        let raw = url.absoluteString
        if let range = raw.range(of: "text=") {
            let decoded = decodeRepeatedly(String(raw[range.upperBound...]))
            if !decoded.isEmpty { return decoded }
        }
        if let schemeRange = raw.range(of: "coursepet://") {
            let head = String(raw[..<schemeRange.lowerBound])
            if !head.isEmpty { return decodeRepeatedly(head) }
        }
        return ""
    }

    /// 循环 percent-decode（最多两层）：单层编码解一次即稳定，
    /// 双层编码也能还原成中文，且不会破坏本来就正常的文本
    private static func decodeRepeatedly(_ text: String) -> String {
        var out = text
        for _ in 0..<2 {
            guard let decoded = out.removingPercentEncoding, decoded != out else { break }
            out = decoded
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
