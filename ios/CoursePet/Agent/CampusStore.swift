// MARK: - 校园账号存储 + 登录态（照 ChaoxingClient / JiaoWuStore 的 Keychain 策略）
//
// 为什么凭据要进 Keychain 而不是 UserDefaults：
// 本 App 用 Codemagic 构建未签名 IPA 再 SideStore 签名安装，证书轮换后必须删 App
// 重装 → 沙盒（UserDefaults / 文件）全部清空；Keychain 条目绑签名团队，删了重装仍在。
//
// 存的什么：
//   · 学号 + 密码 —— 只用于"token 过期后自动重新登录"，不上传任何服务器
//   · CampusSession —— accessToken + 过期时间 + 学籍信息（姓名/学院/班级）
//
// 解绑接口一律清空，并且要能真的清干净（Keychain 写 "-" 而不是删除条目——
// 有些环境下 SecItemDelete 会静默失败，写空值更可靠，这与 JiaoWuStore 的处理一致）。
//
// ★ 多用户隔离（2026-12 补）：CoursePet 是发给很多同学用的，不是单机工具。
//   本地数据集已经按 AuthStore.currentScope（u<id>@<host>）分家，校园凭据必须同步隔离，
//   否则 A 同学绑定后 B 同学登录会读到 A 的学号密码和电费数据。
//   做法：所有 Keychain account 都拼 scope 前缀；切账号/登出时用通知清内存状态。
//   未登录（scope=nil）时用 "legacy" 桶，与 DataManager 的未隔离路径语义一致。
import Foundation
import Combine

@MainActor
final class CampusStore: ObservableObject {

    static let shared = CampusStore()

    // MARK: - Keychain 账号（按用户 scope 隔离）

    /// 当前数据域。nil = 未登录（沿用旧路径，与 DataManager 一致）。
    /// 所有 Keychain 键都带这个前缀——换账号自动换桶，绝不串数据。
    private static var scope: String {
        AuthStore.currentScope ?? "legacy"
    }
    private static func scoped(_ base: String) -> String {
        "\(scope).\(base)"
    }
    private static var credentialAccount: String   { scoped("campusCredential") }
    private static var sessionAccount: String      { scoped("campusSession") }
    private static var jwCredentialAccount: String { scoped("campusJWCredential") }

    private var cancellables = Set<AnyCancellable>()

    // MARK: - 对外状态

    /// 当前会话（nil = 未绑定校园账号）
    @Published private(set) var session: CampusSession?
    /// 是否有可用的登录态（token 未过期）
    @Published private(set) var isLoggedIn: Bool = false
    /// 教材库存是否已查过（避免每次进页面都打图书馆）
    @Published private(set) var textbookStockLoaded = false

    // MARK: - 业务数据缓存

    @Published private(set) var electricity: CampusElectricity?
    @Published private(set) var card: CampusCard?
    @Published private(set) var exams: [CampusExam] = []
    @Published private(set) var grades: CampusGrades?
    @Published private(set) var textbooks: [CampusTextbook] = []
    @Published private(set) var classrooms: [CampusClassroom] = []

    /// 正在刷新哪个区块（UI 显示骨架/转圈）
    @Published private(set) var refreshing = false
    /// 最近一次错误（UI 顶部给个可重试的提示条）
    @Published private(set) var lastError: String?
    /// 空教室查询失败原因（空串 = 正常）
    @Published private(set) var lastClassroomError: String = ""

    /// 空教室查询的目标日期（默认今天）。切换日期时按需重查。
    @Published var classroomDate: Date = Date()
    /// 图书馆馆藏是否已加载
    private var stockTask: Task<Void, Never>?

    private let api = CampusAPI.shared
    /// 上次整体刷新的时间（60 秒内不重复刷，避免切 tab 就打接口）
    private var lastRefresh: Date = .distantPast
    /// 上次课表自动同步的时间
    @Published private(set) var lastScheduleSync: Date = .distantPast

    private init() {
        loadFromKeychain()

        // 主账号登出 / 切换 → 校园态必须跟着切，否则会显示上一个用户的电费数据。
        // 用通知而不是轮询：这两件事本来就有广播（见 CoursePetApp / AuthStore）。
        NotificationCenter.default.publisher(for: .coursepetForceLogout)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.switchToCurrentScope()
            }
            .store(in: &cancellables)
        NotificationCenter.default.publisher(for: .coursepetAccountChanged)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.switchToCurrentScope()
            }
            .store(in: &cancellables)
    }

    /// 账号切换后重新读当前 scope 对应的校园数据。
    /// 先清空内存再读——即便新 scope 没绑定，也不能残留上一个人的会话。
    private func switchToCurrentScope() {
        session = nil
        isLoggedIn = false
        electricity = nil
        card = nil
        exams = []
        grades = nil
        textbooks = []
        classrooms = []
        textbookStockLoaded = false
        lastError = nil
        lastRefresh = .distantPast
        loadFromKeychain()
        if isLoggedIn {
            Task { await refreshAll(force: true) }
        }
    }

    // MARK: - 登录态读取

    private func loadFromKeychain() {
        if let json = Self.keychainRead(account: Self.sessionAccount),
           let data = json.data(using: .utf8),
           let s = try? JSONDecoder().decode(CampusSession.self, from: data),
           s.isValid {
            session = s
            isLoggedIn = true
        } else {
            session = nil
            isLoggedIn = false
        }
    }

    /// 保存的学号密码（自动重登用）
    private func savedCredential() -> (sid: String, pwd: String)? {
        guard let blob = Self.keychainRead(account: Self.credentialAccount),
              let nl = blob.firstIndex(of: "\n") else { return nil }
        let sid = String(blob[..<nl])
        let pwd = String(blob[blob.index(after: nl)...])
        guard !sid.isEmpty, !pwd.isEmpty else { return nil }
        return (sid, pwd)
    }

    /// 教务凭据（空教室用）。与校园账号同源——xllite 登录成功即认为学号密码对教务有效，
    /// 所以这里在校园登录时顺手存一份，空教室就不用让用户再输一次。
    private func savedJWCredential() -> (sid: String, pwd: String)? {
        guard let blob = Self.keychainRead(account: Self.jwCredentialAccount),
              let nl = blob.firstIndex(of: "\n") else { return nil }
        let sid = String(blob[..<nl])
        let pwd = String(blob[blob.index(after: nl)...])
        guard !sid.isEmpty, !pwd.isEmpty else { return nil }
        return (sid, pwd)
    }

    // MARK: - 登录 / 登出

    /// 登录校园账号。成功即写入 Keychain 并拉一轮数据。
    func login(sid: String, pwd: String) async throws {
        let s = try await api.login(username: sid, password: pwd)
        // 补学籍信息（姓名/学院/班级），失败不影响登录本身
        var full = s
        if let profile = try? await api.fetchProfile(token: s.accessToken) {
            full.realName = profile.realName
            full.college = profile.college
            full.major = profile.major
            full.className = profile.className
            full.studentId = profile.studentId.isEmpty ? sid : profile.studentId
        }
        full.username = sid

        session = full
        isLoggedIn = true
        persist(session: full)
        _ = Self.keychainWrite("\(sid)\n\(pwd)", account: Self.credentialAccount)
        // 教务同源凭据：空教室直接用这套，不再问用户
        _ = Self.keychainWrite("\(sid)\n\(pwd)", account: Self.jwCredentialAccount)

        await refreshAll(force: true)
        // 登录成功即自动把课表并进本地——用户不必再走「设置 → 导入学校课表」手点 WebView。
        await syncSchedule()
    }

    // MARK: - 课表自动同步
    //
    // 用户诉求：既然已经登录进学校账号了，课表就该自己进来，而不是还得手动去
    // 设置里点「导入学校课表」。这里在登录成功后、以及每次 refreshAll 里顺手拉一次。
    //
    // 合并策略用 SchoolCatalog.mergeCourses 的语义简化版：
    //   · 同 名称+星期+开始时间 视为同一门课 → 覆盖（教务是最新事实源）
    //   · 其余全部追加
    // 不用整表替换：用户可能手动加过课/调过时间，那些不该被教务覆盖掉。
    @discardableResult
    func syncSchedule() async -> Int {
        guard isLoggedIn else { return 0 }
        guard let token = try? await ensureToken() else { return 0 }
        guard let result = try? await api.fetchScheduleWithCalendar(token: token) else {
            return 0
        }
        let remote = result.courses
        let dm = DataManager.shared
        // 写入教务给的开学日期（calendar.classesStartOn / firstMonday）。
        // 必须更新 @Published 属性 + 保存，否则 UI 周次停在"第 1 周"。
        if !result.semesterStart.isEmpty, dm.semesterStartDate != result.semesterStart {
            dm.semesterStartDate = result.semesterStart
            dm.savePublishedState()
        }
        guard !remote.isEmpty else { return 0 }
        // CampusStore 本身是 @MainActor，这里已在主线程，不需要再包 MainActor.run
        var existing = dm.courses
        var addedCount = 0
        var changed = false
        for c in remote {
            if let idx = existing.firstIndex(where: {
                $0.name == c.name
                    && $0.dayOfWeek == c.dayOfWeek
                    && $0.startTime == c.startTime
            }) {
                // 教务为准覆盖。判定"是否有变化"只比业务字段——
                // Course 的 Equatable 是合成的，含 id；而 id 每轮都是新 UUID，
                // 直接 != 会恒为 true，导致每次刷新都白写一次盘。
                let o = existing[idx]
                let same = o.teacher == c.teacher
                    && o.location == c.location
                    && o.startTime == c.startTime
                    && o.endTime == c.endTime
                    && o.startWeek == c.startWeek
                    && o.endWeek == c.endWeek
                    && o.weekParity == c.weekParity
                if !same {
                    // 保留原 id：id 变了会让 Live Activity / 提醒重建，没必要
                    var merged = c
                    merged.id = o.id
                    existing[idx] = merged
                    changed = true
                }
            } else {
                existing.append(c)
                addedCount += 1
                changed = true
            }
        }
        // 注意：不能只判 addedCount>0。如果这一轮纯粹是"覆盖已有课的字段"
        //（比如换教室、改周次），addedCount 是 0、数量也没变，但内容确实更新了，
        // 漏掉就会把教务的最新值丢掉。
        if changed {
            dm.replaceCourses(existing)
        }
        lastScheduleSync = Date()
        return addedCount
    }

    func logout() {
        session = nil
        isLoggedIn = false
        electricity = nil
        card = nil
        exams = []
        grades = nil
        textbooks = []
        classrooms = []
        textbookStockLoaded = false
        _ = Self.keychainWrite("-", account: Self.sessionAccount)
        _ = Self.keychainWrite("-", account: Self.credentialAccount)
        // 教务凭据保留：空教室是独立功能，登出校园账号不该连带失效
    }

    /// token 失效时用保存的凭据静默重登一次
    private func ensureToken() async throws -> String {
        if let s = session, s.isValid { return s.accessToken }
        guard let cred = savedCredential() else { throw CampusError.notLoggedIn }
        let s = try await api.login(username: cred.sid, password: cred.pwd)
        var full = s
        full.username = cred.sid
        if let old = session {
            full.realName = old.realName
            full.college = old.college
            full.major = old.major
            full.className = old.className
            full.studentId = old.studentId
        }
        session = full
        isLoggedIn = true
        persist(session: full)
        return full.accessToken
    }

    private func persist(session s: CampusSession) {
        guard let data = try? JSONEncoder().encode(s),
              let json = String(data: data, encoding: .utf8) else { return }
        _ = Self.keychainWrite(json, account: Self.sessionAccount)
    }

    // MARK: - 数据刷新

    /// 刷全部区块。60 秒内重复调用直接返回（除非 force）。
    func refreshAll(force: Bool = false) async {
        guard isLoggedIn else { return }
        if !force, Date().timeIntervalSince(lastRefresh) < 60 { return }
        refreshing = true
        lastError = nil
        defer { refreshing = false }

        do {
            let token = try await ensureToken()

            // 这些彼此独立，并发拉；单个失败不影响其它
            async let elec = api.fetchElectricity(token: token)
            async let cardData = api.fetchCard(token: token)
            async let examData = api.fetchExams(token: token)
            async let gradeData = api.fetchGrades(token: token)

            // 电费最关键，失败要报错；其它静默降级
            electricity = try await elec
            card = try? await cardData
            exams = (try? await examData) ?? []
            grades = try? await gradeData

            lastRefresh = Date()
            // 已登录用户每次刷新也顺手同步课表（登录成功的同步只在 login() 里调，
            // 更新安装后不重新登录就永远不会拉课表）。
            _ = await syncSchedule()
        } catch let e as CampusError {            lastError = e.errorDescription
            if e.needsLogin {
                // token 和保存的密码都失效了：清登录态，让 UI 回登录页
                isLoggedIn = false
                session = nil
                _ = Self.keychainWrite("-", account: Self.sessionAccount)
            }
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// 只刷电费（充值成功后调用，比 refreshAll 轻）
    func refreshElectricity() async {
        guard isLoggedIn else { return }
        guard let token = try? await ensureToken() else { return }
        if let e = try? await api.fetchElectricity(token: token) {
            electricity = e
        }
    }

    /// 只刷校园卡余额（充值成功后调用）
    func refreshCard() async {
        guard isLoggedIn else { return }
        guard let token = try? await ensureToken() else { return }
        if let c = try? await api.fetchCard(token: token) {
            card = c
        }
    }

    /// 拉教材清单，然后并发查图书馆馆藏。
    /// 单独一个方法是因为它慢（每本书一次 OPAC 查询），不该拖慢首屏。
    func loadTextbooksAndStock() {
        guard isLoggedIn, !textbookStockLoaded else { return }
        stockTask?.cancel()
        stockTask = Task { [weak self] in
            guard let self else { return }
            guard let token = try? await self.ensureToken() else { return }
            guard let list = try? await self.api.fetchTextbooks(token: token) else { return }
            await MainActor.run {
                self.textbooks = list
                self.textbookStockLoaded = true
            }
            // 逐本查馆藏（串行，避免一次打图书馆几十个请求）
            for i in list.indices {
                if Task.isCancelled { return }
                let tb = list[i]
                guard !tb.isbn.isEmpty || !tb.bookName.isEmpty else { continue }
                if let stock = await self.api.libraryStock(isbn: tb.isbn, keyword: tb.bookName) {
                    await MainActor.run {
                        self.textbooks[i].totalCount = stock.total
                        self.textbooks[i].availableCount = stock.available
                        self.textbooks[i].callNo = stock.callNo
                        self.textbooks[i].location = stock.location
                    }
                }
            }
        }
    }

    /// 查某天空教室。返回失败原因（空串 = 成功或本来就没课）。
    @discardableResult
    func loadClassrooms(week: Int, weekday: Int) async -> String {
        // 空教室靠教务 Cookie，与校园 token 无关
        guard let cred = savedJWCredential() else {
            lastClassroomError = "没有教务凭据，请重新绑定校园账号"
            return lastClassroomError
        }
        lastClassroomError = ""
        // 第一次：登录教务 → 查
        do {
            try await api.loginJiaoWu(username: cred.sid, password: cred.pwd)
        } catch {
            lastClassroomError = "教务登录失败：\(error.localizedDescription)"
            return lastClassroomError
        }
        do {
            classrooms = try await api.fetchClassrooms(week: week, weekday: weekday)
            if classrooms.isEmpty {
                lastClassroomError = "教务返回了空教室表（可能本周无课或节次未匹配）"
            }
            return lastClassroomError
        } catch {
            // 会话失效：重登一次再试
            do {
                try await api.loginJiaoWu(username: cred.sid, password: cred.pwd)
                classrooms = try await api.fetchClassrooms(week: week, weekday: weekday)
                return ""
            } catch {
                lastClassroomError = "查询空教室失败：\(error.localizedDescription)"
                return lastClassroomError
            }
        }
    }

    /// 当天各节的空闲教室名
    func freeClassrooms(slot: Int) -> [CampusClassroom] {
        guard slot >= 0, slot < 5 else { return [] }
        return classrooms.filter { $0.freeSlots[slot] }
    }

    /// 全部空闲（5 节都没课）
    var fullyFreeClassrooms: [CampusClassroom] {
        classrooms.filter { $0.freeSlots.allSatisfy { $0 } }
    }

    // MARK: - 上次学号（按用户隔离）

    /// 记住上次填的学号，只预填学号不预填密码。
    /// 键带 scope 前缀：换 CoursePet 账号不会看到别人的学号。
    static func saveLastStudentIDForCurrentUser(_ sid: String) {
        UserDefaults.standard.set(sid, forKey: scoped("campus.lastSid"))
    }

    static func lastStudentIDForCurrentUser() -> String? {
        UserDefaults.standard.string(forKey: scoped("campus.lastSid"))
    }

    // MARK: - Keychain 底座

    private static func keychainRead(account: String) -> String? {
        // 与 AgentConfigStore 共用同一个 service，键按 account 区分
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.coursepet.campus",
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var out: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &out)
        guard status == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    private static func keychainWrite(_ value: String, account: String) -> Bool {
        guard let data = value.data(using: .utf8) else { return false }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.coursepet.campus",
            kSecAttrAccount as String: account,
        ]
        let attrs: [String: Any] = [kSecValueData as String: data]
        let update = SecItemUpdate(query as CFDictionary, attrs as CFDictionary)
        if update == errSecSuccess { return true }
        var add = query
        add[kSecValueData as String] = data
        // 免签名重签包里 Keychain 常返回 -34018，这里降级到 UserDefaults 保命
        if SecItemAdd(add as CFDictionary, nil) == errSecSuccess { return true }
        UserDefaults.standard.set(value, forKey: "campus.fallback.\(account)")
        return false
    }
}
