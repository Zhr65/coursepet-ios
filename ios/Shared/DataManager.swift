// MARK: - 数据持久化（App Group 共享 JSON + UserDefaults）
// 主 App 写，Widget 和 Live Activity 读；App Group ID: group.com.coursepet.app
import Foundation
import Combine

class DataManager: ObservableObject {
    static let shared = DataManager()

    /// 数据保存钩子（解耦设计）：主 App 启动时注入（用于重建本地课程提醒通知），
    /// Widget / Live Activity 扩展进程中保持 nil，不影响扩展运行。
    static var onStateSaved: (() -> Void)?

    // 必须与 Xcode 项目中设置的 App Group 名称一致
    static let appGroupID = "group.com.coursepet.app"

    // UserDefaults suite 名称
    private var userDefaults: UserDefaults?

    /// 数据集隔离键的落盘位置：主 App 登录后写、Widget/扩展进程读。
    /// Widget 没有登录流程，只能靠这个键找到"当前是谁的数据"，不能自己算 scope。
    static let scopeKey = "dataset.activeScope"

    /// 当前数据集键（nil = 未登录 / 升级前，继续读写老路径、不迁不删）
    private(set) var datasetScope: String?

    /// 当前生效的数据集键的静态镜像：让 `Keys.key` 这类静态上下文能读到，
    /// 同时避开"init 期间通过 shared 访问自身"造成的单例重入死锁
    /// （DataManager.shared 在 init 完成前仍是未初始化状态）。
    static var activeScope: String?

    /// App Group Documents 原始路径（各账号目录的父目录）
    private var baseDirectory: URL?

    /// 实际数据目录：未登录 = 原始路径；登录后 = <base>/users/<scope>/
    /// 原属性名保留（18 处调用点不动），只把存储属性换成计算属性。
    var containerDirectory: URL? {
        guard let base = baseDirectory else { return nil }
        guard let scope = datasetScope else { return base }
        return base.appendingPathComponent("users", isDirectory: true)
            .appendingPathComponent(scope, isDirectory: true)
    }

    /// UserDefaults 键按数据集加前缀（未登录不加，兼容旧数据）。
    /// 用 "/" 分隔而不是 "."：和原有 key 的点号风格区分开，肉眼一眼能看出是前缀。
    static func scopedKey(_ raw: String) -> String {
        guard let scope = activeScope else { return raw }
        return "\(scope)/\(raw)"
    }

    /// 允许"空课表覆盖磁盘"的开关：只有用户显式清空课程时才打开。
    /// 未打开时空覆盖会被 saveState 拦下——防解码失败的空内存状态抹掉磁盘上完好的课表。
    private var allowEmptyWrite = false

    // MARK: - 可观察状态（@Published 镜像属性）
    // 磁盘仍是唯一数据源（JSON + UserDefaults），这些属性在 saveState 时同步，
    // 赋值会自动触发 objectWillChange，让所有订阅的 SwiftUI 视图立即刷新。
    @Published var courses: [Course] = []
    @Published var semesterStartDate: String = ""
    @Published var petName: String = "小狼"
    @Published var petMood: Int = 70
    @Published var petAffection: Int = 0
    @Published var petFood: Int = 5
    @Published var petCurrentAction: String = "idle"
    @Published var petBubbleText: String = ""
    @Published var animSpeed: AppSettings.AnimSpeed = .mid
    @Published var charId: String = "char1"
    @Published var darkMode: Bool = false
    @Published var simLowBattery: Bool = false
    @Published var simCharging: Bool = false
    @Published var simMusic: Bool = false
    /// 背景主题名称（仅存 UserDefaults，见 getBackgroundColorName/setBackgroundColorName）
    @Published var backgroundColorName: String = "默认灰"
    /// 上课提醒开关（镜像 AppSettings.reminderEnabled）
    @Published var reminderEnabled: Bool = false
    /// 作业待办列表（独立持久化到 App Group 的 homeworks.json）
    @Published var homeworks: [HomeworkItem] = []
    /// 快递取件列表（独立持久化 parcels.json）
    @Published var parcels: [ParcelItem] = []
    /// 待处理的快递短信全文（URL scheme 快捷指令入口传入；ParcelSection 消费后置 nil，不持久化）
    @Published var pendingParcelSMS: String? = nil
    /// 记账流水（独立持久化 ledger.json）
    @Published var ledgerEntries: [LedgerEntry] = []
    /// 作业列表变化钩子（解耦设计）：主 App 注入，用于重建 DDL 分级提醒通知
    static var onHomeworksChanged: (() -> Void)?
    /// 快递列表变化钩子（解耦设计）：主 App 注入，用于重建取件提醒通知
    static var onParcelsChanged: (() -> Void)?
    /// 课程列表变化钩子（解耦设计）：主 App 注入，服务器模式开启时即时推送课表到后端
    static var onCoursesChanged: (() -> Void)?
    // 多课程表变更钩子：主 App 注入，触发本地通知按当前活动课表重建
    static var onTimetablesChanged: (() -> Void)?
    /// 账本增删钩子：added = 新增的那笔（nil 表示是删除）；deletedId = 被删的本地 id。
    /// 主 App 注入后把变更同步到服务器（多端统一账本）；扩展进程不注入，保持 nil。
    static var onLedgerChanged: ((_ added: LedgerEntry?, _ deletedId: String?) -> Void)?
    /// 宠物等级（UserDefaults 独立持久化，每 30 EXP 升一级）
    @Published var petLevel: Int = 1
    /// 宠物当前经验（0 ~ expPerLevel-1，UserDefaults 独立持久化）
    @Published var petExp: Int = 0
    /// 每升一级所需经验值
    static let expPerLevel = 30

    /// 课程表列表（2026-10-13 起支持多课程表）
    @Published var timetables: [Timetable] = []
    /// 当前激活课程表的 id；nil = 尚未创建任何课程表
    @Published var activeTimetableId: String? = nil
    /// 当前激活课程表的名称（缓存显示用，避免视图层频繁遍历 timetables）
    @Published private(set) var activeTimetableName: String = ""

    /// 初始化：解析存储位置（App Group 优先，不可用时自动降级本地沙盒，数据不丢失）
    private init() {
        if let container = StorageLocation.containerURL {
            baseDirectory = container.appendingPathComponent("Documents")
            userDefaults = UserDefaults(suiteName: DataManager.appGroupID)
            print("[DataManager] ✅ App Group 共享存储：\(container.path)")
        } else {
            // 免费签名等场景 App Group 权限无效：降级到本地沙盒，
            // 旧实现此时静默放弃持久化（杀后台数据全丢）
            baseDirectory = StorageLocation.documentsDirectory
            userDefaults = StorageLocation.defaults
            print("[DataManager] ⚠️ App Group 不可用，降级本地存储：\(baseDirectory?.path ?? "")")
        }
        // 恢复上次的数据集（Widget/扩展进程没有登录流程，只能靠这个键定位用户数据；
        // 必须在下面的读盘之前设置，否则会先按老路径读一遍再切，多一次无用 IO）
        if let saved = StorageLocation.defaults.string(forKey: Self.scopeKey), !saved.isEmpty {
            datasetScope = saved
            DataManager.activeScope = saved
            print("[DataManager] 数据集：\(saved)")
        }
        reloadAll()
    }

    /// 从磁盘重新加载全部 @Published 镜像属性（init / switchDataset / 备份恢复共用）。
    /// 抽出来是为了避免"切换数据集"时把这段逻辑复制一遍又走偏。
    /// 必须是唯一实现：曾经在文件尾部另有一份精简版（只重载 courses/homeworks），
    /// 两份同名直接 invalid redeclaration 编译失败；合并时保留这份全量的（含快递/账本）。
    func reloadAll() {
        syncPublished(from: loadState())
        homeworks = loadHomeworks()
        parcels = loadList("parcels.json", ParcelItem.self)
        // 快递超期自动清理：超过 15 天的快递无论取没取都删掉（避免列表越堆越长）
        let (cleaned, didExpire) = cleanupExpiredParcels(parcels)
        parcels = cleaned
        if didExpire {
            persistList(parcels, "parcels.json")
        }
        ledgerEntries = loadList("ledger.json", LedgerEntry.self)
        // 加载宠物等级与经验（UserDefaults 独立持久化；缺键时 integer 返回 0，需兜底）
        petLevel = (userDefaults?.object(forKey: Keys.petLevel.key) as? Int) ?? 1
        petExp = (userDefaults?.object(forKey: Keys.petExp.key) as? Int) ?? 0
    }

    // MARK: - 数据集切换（登录/登出时调用）

    /// 切到指定账号的数据集；scope = nil 表示未登录（回到老路径）。
    /// 只切指针、不删文件：同一台手机换回原账号，数据原样还在。
    /// 首次从"未登录"切到某账号时，把老路径的数据复制一份过去（升级迁移），
    /// 老路径保持不动——回滚旧版本仍然能读到数据。
    func switchDataset(scope: String?) {
        guard scope != datasetScope else { return }
        let previous = datasetScope
        datasetScope = scope
        DataManager.activeScope = scope
        if let scope, !scope.isEmpty {
            StorageLocation.defaults.set(scope, forKey: Self.scopeKey)
        } else {
            StorageLocation.defaults.removeObject(forKey: Self.scopeKey)
        }
        migrateLegacyDataIfNeeded(from: previous, to: scope)
        reloadAll()
        print("[DataManager] 切换数据集：\(previous ?? "未登录") → \(scope ?? "未登录")")
    }

    /// 升级迁移：老用户第一次登录时，老路径（未隔离）里的课表/作业/账本/快递
    /// 复制到新数据集目录（目标已存在则跳过，绝不覆盖）。
    /// 只在 previous == nil 时做一次，之后各账号互不影响。
    private func migrateLegacyDataIfNeeded(from previous: String?, to scope: String?) {
        guard previous == nil, let scope, !scope.isEmpty, let base = baseDirectory else { return }
        let fm = FileManager.default
        let target = base.appendingPathComponent("users", isDirectory: true)
            .appendingPathComponent(scope, isDirectory: true)
        try? fm.createDirectory(at: target, withIntermediateDirectories: true)
        let names = ["courses.json", "homeworks.json", "parcels.json", "ledger.json"]
        var copied = 0
        for name in names {
            let src = base.appendingPathComponent(name)
            let dst = target.appendingPathComponent(name)
            guard fm.fileExists(atPath: src.path), !fm.fileExists(atPath: dst.path) else { continue }
            if (try? fm.copyItem(at: src, to: dst)) != nil { copied += 1 }
        }
        if copied > 0 {
            print("[DataManager] 首次登录迁移 \(copied) 个本地数据文件到 \(scope)")
        }
    }

    // MARK: - 应用状态
    /// 加载完整 AppState
    /// 多候选解码：主目录 / 沙盒目录 / 各自的 .bak 轮着试，任意一份能解出来就用。
    /// 旧实现在唯一那份数据解码失败时直接返回空 fallback，而调用方（视图任意一次保存）
    /// 会把这个空状态写回磁盘 → 课表被永久清空（"隔一段时间课表就消失"的真实成因）。
    func loadState() -> AppState {
        for candidate in loadJSONCandidates() {
            if let state = try? JSONDecoder().decode(AppState.self, from: candidate.data) {
                if candidate.isBackup {
                    print("[DataManager] ⚠️ 主文件损坏，已从备份 \(candidate.url.lastPathComponent) 恢复")
                    // 把好数据写回主文件，下次启动直接命中（不轮转 .bak，那份是唯一好数据）
                    writePrimaryOnly(candidate.data)
                }
                return normalize(state)
            } else {
                print("[DataManager] 解码失败：\(candidate.url.path)（\(candidate.data.count) 字节）")
            }
        }

        // 磁盘读取或解码失败时回退到内存镜像，避免把已有数据清空。
        // 注意：必须把全部 @Published 镜像救回，不能只救 courses——
        // 旧实现只救课程，学期开始日期/宠物名/形象等会被静默打回默认值
        // （表现为：设置了开学日期但课表永远显示第 1 周，且设置活不过一次失败加载）。
        var fallback = AppState.default
        fallback.courses = courses
        fallback.semester.startDate = semesterStartDate
        fallback.pet.name = petName
        fallback.pet.mood = petMood
        fallback.pet.affection = petAffection
        fallback.pet.food = petFood
        fallback.pet.currentAction = petCurrentAction
        fallback.pet.bubbleText = petBubbleText
        fallback.settings.animSpeed = animSpeed
        fallback.settings.charId = charId
        fallback.settings.darkMode = darkMode
        fallback.settings.reminderEnabled = reminderEnabled
        // 多课程表也要救：旧 fallback 漏了这两项，一次解码失败就把表列表清空，
        // 接着 savePublishedState 写回空 timetables，课表从此消失。
        fallback.timetables = timetables
        fallback.activeTimetableId = activeTimetableId
        // 走一遍规范化：把救回的课程包成表 / 首次安装建空表，
        // 保证 UI 拿到的状态永远有活动课表（否则课表页显示"未命名"且无法导入）
        return normalize(fallback)
    }

    /// 迁移与一致性修正（原 loadState 里的全部规范化逻辑）
    private func normalize(_ state: AppState) -> AppState {
        var merged = mergeDefaults(state)
        // 多课程表迁移：老 JSON 缺 timetables 时，把已有 courses + semester.startDate
        // 包成一张默认课表，并设为活动课表。新建空 AppState 后做迁移，迁移后回填。
        if merged.timetables.isEmpty && !merged.courses.isEmpty {
            // 使用稳定的 id（基于开学日期字符串），避免每次冷启动迁移都建一张新表
            let stableId = stableIdFrom(startDate: merged.semester.startDate)
            let defaultTable = Timetable(
                id: stableId,
                name: "当前学期",
                startDate: merged.semester.startDate,
                courses: merged.courses,
                createdAt: Date()
            )
            merged.timetables = [defaultTable]
            merged.activeTimetableId = stableId
        } else if merged.timetables.isEmpty {
            // 完全没课表、没课程的首次安装：建一张空表，避免 UI 空指针
            let firstId = "first-\(UUID().uuidString.prefix(8))"
            let firstTable = Timetable(
                id: firstId,
                name: defaultTimetableName(),
                startDate: merged.semester.startDate.isEmpty ? todayString() : merged.semester.startDate,
                courses: [],
                createdAt: Date()
            )
            merged.timetables = [firstTable]
            merged.activeTimetableId = firstId
        } else if merged.activeTimetableId == nil || merged.timetables.first(where: { $0.id == merged.activeTimetableId }) == nil {
            // 有表但 activeId 失效（指向已删表）：回落到第一张
            merged.activeTimetableId = merged.timetables.first?.id
        }
        // 用活动课表内容回填顶层镜像；但**活动表为空而顶层有课**时不能反向覆盖——
        // 那是"顶层已有课、表还没跟上"的中间态，覆盖会把刚导入的课程抹掉。
        if let activeId = merged.activeTimetableId,
           let active = merged.timetables.first(where: { $0.id == activeId }) {
            if !active.courses.isEmpty || merged.courses.isEmpty {
                merged.courses = active.courses
            } else {
                // 顶层有课、活动表为空 → 以顶层为准，稍后由 savePublishedState 写回表
                print("[DataManager] 活动表为空但顶层有 \(merged.courses.count) 门课，保留顶层")
            }
            if !active.startDate.isEmpty { merged.semester.startDate = active.startDate }
        }
        // 双存储互备：JSON 里开学日期为空但 UserDefaults 有值时兜底恢复
        //（saveState 每次都同步写 UserDefaults，防 JSON 链路丢值导致课表永远第 1 周）
        if merged.semester.startDate.isEmpty {
            if let saved = userDefaults?.string(forKey: Keys.semesterStartDate.key), !saved.isEmpty {
                merged.semester.startDate = saved
            } else if let std = UserDefaults.standard.string(forKey: Keys.semesterStartDate.key),
                      !std.isEmpty {
                // suite 静默丢键时从 standard 双写兜底救回
                merged.semester.startDate = std
            }
        }
        return merged
    }

    /// 保存完整 AppState
    /// - Parameter triggerHook: 是否触发数据保存钩子（打字等高频保存场景可传 false，避免频繁重建通知）
    func saveState(_ state: AppState, triggerHook: Bool = true) {
        // 空覆盖护栏：内存里课表空了、磁盘上却有课，且本次不是用户显式清空 →
        // 拒绝写入。这条拦住的是"解码失败 → 空状态 → 任意一次保存 → 磁盘被清空"的连锁。
        if !allowEmptyWrite,
           state.courses.isEmpty,
           state.timetables.allSatisfy({ $0.courses.isEmpty }),
           diskHasNonEmptyCourses() {
            print("[DataManager] ⛔️ 拦住一次空课表覆盖（内存为空但磁盘有课），疑似异常状态，本次不写盘")
            return
        }
        do {
            let data = try JSONEncoder().encode(state)
            saveJSON(data)
            // 同步 UserDefaults 元数据（日期等）
            syncUserDefaults(from: state)
            // 同步 @Published 镜像属性，触发所有订阅视图刷新
            syncPublished(from: state)
            // 课表重新有内容 → 撤销"用户主动清空"标记（下次真丢数据仍会自动恢复）
            clearCoursesClearedMarkIfNeeded()
            // 数据已落盘：通知主 App 重建本地课程提醒（钩子由主 App 注入，扩展中为 nil）
            if triggerHook {
                Self.onStateSaved?()
            }
        } catch {
            print("[DataManager] 保存失败：\(error)")
        }
    }

    /// 把当前 @Published 镜像状态整体写回磁盘（视图层改设置/宠物状态后调用）。
    /// 课程等数据始终以内存为准写回，避免"从磁盘重读旧数据再覆盖内存"导致的数据丢失。
    func savePublishedState(triggerHook: Bool = true) {
        var s = loadState()
        s.courses = courses
        s.semester.startDate = semesterStartDate
        // 多课程表：把当前活动课表的内容写回 timetables 列表
        // （视图层改课程/学期日期时只更新了镜像，必须把镜像同步回活动表里）
        if let activeId = activeTimetableId,
           let idx = s.timetables.firstIndex(where: { $0.id == activeId }) {
            var t = s.timetables[idx]
            t.courses = courses
            t.startDate = semesterStartDate
            s.timetables[idx] = t
        }
        s.timetables = timetables
        s.activeTimetableId = activeTimetableId
        s.pet.name = petName
        s.pet.mood = petMood
        s.pet.affection = petAffection
        s.pet.food = petFood
        s.pet.currentAction = petCurrentAction
        s.pet.bubbleText = petBubbleText
        s.settings.animSpeed = animSpeed
        s.settings.charId = charId
        s.settings.darkMode = darkMode
        s.settings.simLowBattery = simLowBattery
        s.settings.simCharging = simCharging
        s.settings.simMusic = simMusic
        s.settings.reminderEnabled = reminderEnabled
        saveState(s, triggerHook: triggerHook)
    }

    // MARK: - 课程增删
    /// 新增一门课程：追加进内存课程列表后整体写回磁盘（保证旧课程不被覆盖）
    func addCourse(_ course: Course) {
        var newCourse = course
        // 保证 id 唯一：与现有课程撞 id 时重新生成
        if courses.contains(where: { $0.id == newCourse.id }) {
            newCourse.id = UUID().uuidString
        }
        courses.append(newCourse)
        savePublishedState()
        Self.onCoursesChanged?()
    }

    /// 批量导入课程（Excel 导入用）：全部追加进现有列表，不覆盖已有课程
    func appendCourses(_ newCourses: [Course]) {
        var list = newCourses
        let existingIds = Set(courses.map { $0.id })
        for index in list.indices where existingIds.contains(list[index].id) {
            list[index].id = UUID().uuidString
        }
        courses.append(contentsOf: list)
        savePublishedState()
        Self.onCoursesChanged?()
    }

    /// 导入课表用：按业务键合并（同名+同星期+同开始时间+同单双周+同起止周），
    /// 已存在则覆盖（教务/AI 识别为准），不存在则追加——避免重复导入后课表翻倍。
    func mergeImportedCourses(_ newCourses: [Course]) {
        var existing = courses
        for c in newCourses {
            if let idx = existing.firstIndex(where: {
                $0.name == c.name && $0.dayOfWeek == c.dayOfWeek
                    && $0.startTime == c.startTime
                    && $0.weekParity == c.weekParity
                    && $0.startWeek == c.startWeek && $0.endWeek == c.endWeek
            }) {
                var merged = c
                merged.id = existing[idx].id
                existing[idx] = merged
            } else {
                existing.append(c)
            }
        }
        replaceCourses(existing)
    }

    /// 更新课程（编辑保存）：按 id 原位替换，保持列表顺序
    func updateCourse(_ course: Course) {
        if let index = courses.firstIndex(where: { $0.id == course.id }) {
            courses[index] = course
            savePublishedState()
            Self.onCoursesChanged?()
        }
    }

    /// 删除单门课程（课表点击课程块 → 删除）
    func removeCourse(withId id: String) {
        courses.removeAll { $0.id == id }
        savePublishedState()
        Self.onCoursesChanged?()
    }

    /// 用一批课程整体替换（登录学校账号后自动同步课表用）。
    /// 与 clearCourses 的区别：这不是"用户主动清空"，不能打 clearedByUser 标记，
    /// 否则之后冷启动会跳过服务器恢复。
    func replaceCourses(_ newCourses: [Course]) {
        guard !newCourses.isEmpty else { return }
        // 先清 clearedByUser 标记：用户重新登录并同步了课表，说明他要课表
        userDefaults?.removeObject(forKey: Keys.coursesClearedAt.key)
        UserDefaults.standard.removeObject(forKey: Keys.coursesClearedAt.key)
        courses = newCourses
        allowEmptyWrite = true
        savePublishedState()
        allowEmptyWrite = false
        Self.onCoursesChanged?()
        Self.onStateSaved?()
    }

    /// 清空全部课程数据（保留宠物与设置），并通知界面刷新
    func clearCourses() {
        courses = []
        // 记录"用户主动清空"：冷启动自愈据此跳过服务器恢复，否则清了重启又回来
        markCoursesClearedByUser()
        // 用户显式清空：打开空覆盖开关，否则会被 saveState 的空覆盖护栏拦下
        allowEmptyWrite = true
        savePublishedState()
        allowEmptyWrite = false
        // 显式触发一次钩子，确保课程清空后本地提醒一定被重建（refreshAll 幂等，重复调用无害）
        Self.onStateSaved?()
    }

    private func markCoursesClearedByUser() {
        let ts = Date().timeIntervalSince1970
        userDefaults?.set(ts, forKey: Keys.coursesClearedAt.key)
        UserDefaults.standard.set(ts, forKey: Keys.coursesClearedAt.key)
    }

    /// 用户最近是否主动清空过课表（7 天窗口）：是则冷启动不要自动从服务器恢复。
    /// 窗口不宜长——清空过一周后若真丢数据，自动恢复应当生效。
    var userClearedCoursesRecently: Bool {
        let ts = userDefaults?.double(forKey: Keys.coursesClearedAt.key)
            ?? UserDefaults.standard.double(forKey: Keys.coursesClearedAt.key)
        guard ts > 0 else { return false }
        return Date().timeIntervalSince1970 - ts < 7 * 86400
    }

    /// 课表重新有数据了 → 撤销"主动清空"标记（下次丢数据仍能自动恢复）
    private func clearCoursesClearedMarkIfNeeded() {
        guard !courses.isEmpty else { return }
        userDefaults?.removeObject(forKey: Keys.coursesClearedAt.key)
        UserDefaults.standard.removeObject(forKey: Keys.coursesClearedAt.key)
    }

    /// 从服务器恢复课表：把服务器返回的课程合并回本地（按 名称+星期+开始时间 去重，避免重复），
    /// 同时写回当前活动课程表与开学日期。用于"本地数据丢失（重装/清缓存）后从服务器找回"。
    /// - Returns: 实际新增的课程数量（0 表示服务器也没有这门课，或本地已全有）
    @discardableResult
    func restoreCoursesFromServer(_ rawCourses: [[String: Any]], semesterStartDate: String) -> Int {
        var incoming: [Course] = []
        for c in rawCourses {
            guard let name = c["name"] as? String, !name.isEmpty,
                  let day = c["day_of_week"] as? Int, (1...7).contains(day),
                  let start = c["start_time"] as? String, !start.isEmpty,
                  let end = c["end_time"] as? String, !end.isEmpty else { continue }
            let teacher = c["teacher"] as? String ?? ""
            let location = c["location"] as? String ?? ""
            let parityRaw = c["week_parity"] as? String ?? "all"
            let parity: WeekParity = parityRaw == "all" ? .both : (WeekParity(rawValue: parityRaw) ?? .both)
            incoming.append(Course(name: name, teacher: teacher, location: location,
                                   dayOfWeek: day, startTime: start, endTime: end,
                                   weekParity: parity))
        }
        guard !incoming.isEmpty else { return 0 }
        // 合并：本地已有的不动，服务器有但本地没有的追加（去重键 = 名称+星期+开始时间）
        let existingKeys = Set(courses.map { "\($0.name)|\($0.dayOfWeek)|\($0.startTime)" })
        var merged = courses
        var added = 0
        for c in incoming where !existingKeys.contains("\(c.name)|\(c.dayOfWeek)|\(c.startTime)") {
            merged.append(c)
            added += 1
        }
        courses = merged
        if !semesterStartDate.isEmpty { self.semesterStartDate = semesterStartDate }
        savePublishedState()
        Self.onCoursesChanged?()
        return added
    }

    // MARK: - 多课程表 CRUD
    /// 当前激活课程表（只读视图层访问）
    var activeTimetable: Timetable? {
        guard let activeId = activeTimetableId else { return nil }
        return timetables.first(where: { $0.id == activeId })
    }

    /// 创建一张新课程表（不带课程，用于"先建表后导课"流程）。
    /// 默认按当前学期开学日期复制；返回新表的 id。
    @discardableResult
    func createTimetable(name: String, startDate: String? = nil, copyCoursesFromActive: Bool = false) -> String {
        let resolvedStart = (startDate?.isEmpty == false ? startDate! : semesterStartDate)
        let resolvedName = name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? defaultTimetableName()
            : name
        let seedCourses = copyCoursesFromActive ? (activeTimetable?.courses ?? []) : []
        let table = Timetable(
            name: resolvedName,
            startDate: resolvedStart.isEmpty ? todayString() : resolvedStart,
            courses: seedCourses
        )
        var list = timetables
        list.append(table)
        timetables = list
        activeTimetableId = table.id
        // 立刻同步当前活动表的内容到镜像（切表后页面立即刷新）
        if let t = timetables.first(where: { $0.id == table.id }) {
            courses = t.courses
            semesterStartDate = t.startDate
        }
        savePublishedState()
        Self.onTimetablesChanged?()
        return table.id
    }

    /// 切换到指定 id 的课程表（同步更新镜像、触发钩子）
    func switchTimetable(to id: String) {
        guard timetables.contains(where: { $0.id == id }) else { return }
        // 把当前内存镜像写回原活动表，避免切走时丢失未保存的修改
        if let prevId = activeTimetableId,
           let prevIdx = timetables.firstIndex(where: { $0.id == prevId }) {
            var prev = timetables[prevIdx]
            prev.courses = courses
            prev.startDate = semesterStartDate
            timetables[prevIdx] = prev
        }
        activeTimetableId = id
        if let t = timetables.first(where: { $0.id == id }) {
            courses = t.courses
            semesterStartDate = t.startDate
            activeTimetableName = t.name
        }
        savePublishedState()
        // 切表后课程列表变了，本地通知（基于课程数据）和多端同步都得重建
        Self.onCoursesChanged?()
        Self.onTimetablesChanged?()
        Self.onStateSaved?()
    }

    /// 重命名指定课程表（仅改名，不动课）
    func renameTimetable(id: String, name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let idx = timetables.firstIndex(where: { $0.id == id }) else { return }
        timetables[idx].name = trimmed
        if activeTimetableId == id { activeTimetableName = trimmed }
        savePublishedState()
        Self.onTimetablesChanged?()
    }

    /// 删除一张课程表；最后一张不能删（避免 activeId 落空导致页面空白）
    func deleteTimetable(id: String) {
        guard timetables.count > 1,
              timetables.firstIndex(where: { $0.id == id }) != nil else { return }
        timetables.removeAll { $0.id == id }
        // 删的是活动表：切到第一张；删的不是活动表：保持原 activeId
        if activeTimetableId == id || activeTimetableId == nil {
            activeTimetableId = timetables.first?.id
            if let newId = activeTimetableId,
               let t = timetables.first(where: { $0.id == newId }) {
                courses = t.courses
                semesterStartDate = t.startDate
                activeTimetableName = t.name
            }
        }
        savePublishedState()
        Self.onTimetablesChanged?()
        Self.onCoursesChanged?()
        Self.onStateSaved?()
    }

    /// 基于开学日期生成稳定的默认表 id（迁移时用）。
    /// 老 JSON 缺 timetables 时，把已有 courses 包成一张"当前学期"表，id 必须稳定，
    /// 否则每次冷启动都会重新建一张新表（重复迁移），用户会看到多张同名表。
    private func stableIdFrom(startDate: String) -> String {
        let digits = startDate.filter { $0.isNumber }.prefix(8)
        if digits.count == 8 {
            return "legacy-\(digits)"
        }
        // 开学日期为空（极端情况）：兜底用字面常量，避免每次启动换 id
        return "legacy-fallback"
    }

    /// 默认课程表名（首次建表 / 用户清空名称时用）
    private func defaultTimetableName() -> String {
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy 年 MM 月"
        fmt.locale = Locale(identifier: "zh_CN")
        return "\(fmt.string(from: Date()))学期"
    }

    /// 今日 "YYYY-MM-DD"（新建表时兜底日期用）
    private func todayString() -> String {
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd"
        return fmt.string(from: Date())
    }

    // MARK: - @Published 镜像同步
    /// 把 AppState 同步到 @Published 镜像属性（赋值自动触发 objectWillChange）
    private func syncPublished(from state: AppState) {
        courses = state.courses
        semesterStartDate = state.semester.startDate
        timetables = state.timetables
        activeTimetableId = state.activeTimetableId
        activeTimetableName = activeTimetable?.name ?? ""
        petName = state.pet.name
        petMood = state.pet.mood
        petAffection = state.pet.affection
        petFood = state.pet.food
        petCurrentAction = state.pet.currentAction
        petBubbleText = state.pet.bubbleText
        animSpeed = state.settings.animSpeed
        charId = state.settings.charId
        darkMode = state.settings.darkMode
        simLowBattery = state.settings.simLowBattery
        simCharging = state.settings.simCharging
        simMusic = state.settings.simMusic
        backgroundColorName = getBackgroundColorName()
        reminderEnabled = state.settings.reminderEnabled
    }

    // MARK: - UserDefaults 键
    enum Keys: String {
        case semesterStartDate = "semester.startDate"
        case petMood = "pet.mood"
        case petAffection = "pet.affection"
        case petFood = "pet.food"
        case petName = "pet.name"
        case animSpeed = "settings.animSpeed"
        case charId = "settings.charId"
        case darkMode = "settings.darkMode"
        case simLowBattery = "settings.simLowBattery"
        case simCharging = "settings.simCharging"
        case simMusic = "settings.simMusic"
        case currentAction = "pet.currentAction"
        case bubbleText = "pet.bubbleText"
        case lastCheckInTimestamp = "pet.lastCheckInTimestamp"
        case checkInStreak = "pet.checkInStreak"
        case petLevel = "pet.level"
        case petExp = "pet.exp"
        case lastFocusDate = "focus.lastCompletedDate"
        case backgroundColorName = "settings.backgroundColorName"
        case reminderEnabled = "settings.reminderEnabled"
        /// 用户最后一次"手动清空全部课程"的时间戳（秒）。
        /// 冷启动自愈靠它判断"本地空是用户主动清的"还是"数据被人为丢了"——
        /// 否则用户清了课表、重启 App 又被服务器自动恢复回来，等于清不掉。
        case coursesClearedAt = "courses.lastClearedAt"

        /// 实际落盘键：带数据集前缀（未登录时等于 rawValue）。
        /// 全文件统一走这个而不是 .rawValue——.rawValue 只是模板，直接用会让
        /// 换账号后读到上一个人的开学日期/宠物名/等级。
        var key: String { DataManager.scopedKey(rawValue) }
    }

    // MARK: - 便捷读写
    func getSemesterStartDate() -> String? {
        return userDefaults?.string(forKey: Keys.semesterStartDate.key)
    }
    func setSemesterStartDate(_ date: String?) {
        userDefaults?.set(date, forKey: Keys.semesterStartDate.key)
    }

    func getPetMood() -> Int {
        return userDefaults?.integer(forKey: Keys.petMood.key) ?? 70
    }
    func setPetMood(_ mood: Int) {
        userDefaults?.set(mood, forKey: Keys.petMood.key)
    }

    func getPetFood() -> Int {
        return userDefaults?.integer(forKey: Keys.petFood.key) ?? 5
    }
    func setPetFood(_ food: Int) {
        userDefaults?.set(food, forKey: Keys.petFood.key)
    }

    func getAnimSpeed() -> AppSettings.AnimSpeed {
        guard let raw = userDefaults?.string(forKey: Keys.animSpeed.key) else { return .mid }
        return AppSettings.AnimSpeed(rawValue: raw) ?? .mid
    }
    func setAnimSpeed(_ speed: AppSettings.AnimSpeed) {
        userDefaults?.set(speed.rawValue, forKey: Keys.animSpeed.key)
    }

    func getCharId() -> String {
        return userDefaults?.string(forKey: Keys.charId.key) ?? "char1"
    }
    func setCharId(_ id: String) {
        charId = id   // 同时更新 @Published 属性（触发 SwiftUI 刷新）
        userDefaults?.set(id, forKey: Keys.charId.key)
    }

    /// 是否深色模式（读取 @Published 属性，变化时自动刷新依赖它的视图）
    func isDarkMode() -> Bool {
        return darkMode
    }
    func setDarkMode(_ on: Bool) {
        darkMode = on
        userDefaults?.set(on, forKey: Keys.darkMode.key)
    }

    // MARK: - 每日签到（连续天数跨天判断由调用方用 Calendar.isDate 完成）
    /// 最近一次签到的日期；从未签到返回 nil
    func getLastCheckInDate() -> Date? {
        let timestamp = userDefaults?.double(forKey: Keys.lastCheckInTimestamp.key) ?? 0
        return timestamp > 0 ? Date(timeIntervalSince1970: timestamp) : nil
    }
    func setLastCheckInDate(_ date: Date) {
        userDefaults?.set(date.timeIntervalSince1970, forKey: Keys.lastCheckInTimestamp.key)
    }
    /// 已连续签到天数
    func getCheckInStreak() -> Int {
        return userDefaults?.integer(forKey: Keys.checkInStreak.key) ?? 0
    }
    func setCheckInStreak(_ days: Int) {
        userDefaults?.set(days, forKey: Keys.checkInStreak.key)
    }

    // MARK: - 等级 / 经验
    /// 增加经验值；跨过升级线时自动升级并返回 true（调用方可据此弹升级 toast）
    @discardableResult
    func addEXP(_ amount: Int) -> Bool {
        guard amount > 0 else { return false }
        petExp += amount
        var leveled = false
        while petExp >= DataManager.expPerLevel {
            petExp -= DataManager.expPerLevel
            petLevel += 1
            leveled = true
        }
        persistLevelExp()
        return leveled
    }

    /// 持久化等级与经验到 UserDefaults
    private func persistLevelExp() {
        userDefaults?.set(petLevel, forKey: Keys.petLevel.key)
        userDefaults?.set(petExp, forKey: Keys.petExp.key)
    }

    /// 重置宠物等级与经验（清空全部数据时用）
    func resetLevelExp() {
        petLevel = 1
        petExp = 0
        persistLevelExp()
    }

    // MARK: - 每日专注记录（FeedView 每日任务与 FocusView 联动）
    /// 最近一次完成专注的日期；从未完成返回 nil
    func getLastFocusDate() -> Date? {
        let timestamp = userDefaults?.double(forKey: Keys.lastFocusDate.key) ?? 0
        return timestamp > 0 ? Date(timeIntervalSince1970: timestamp) : nil
    }
    func setLastFocusDate(_ date: Date) {
        userDefaults?.set(date.timeIntervalSince1970, forKey: Keys.lastFocusDate.key)
    }

    // MARK: - 背景主题
    /// 当前背景主题名称（预设："默认灰"、"晨雾蓝"、"樱花粉"、"薄荷绿"、"暖阳橙"）
    func getBackgroundColorName() -> String {
        return userDefaults?.string(forKey: Keys.backgroundColorName.key) ?? "默认灰"
    }
    func setBackgroundColorName(_ name: String) {
        backgroundColorName = name
        userDefaults?.set(name, forKey: Keys.backgroundColorName.key)
    }

    /// 读取当前宠物动作（由状态机或手动操作更新，供 Widget/Activity 读取）
    func getCurrentAction() -> String {
        return userDefaults?.string(forKey: Keys.currentAction.key) ?? "idle"
    }
    func setCurrentAction(_ action: String) {
        userDefaults?.set(action, forKey: Keys.currentAction.key)
    }

    /// 读取当前宠物气泡
    func getBubbleText() -> String {
        return userDefaults?.string(forKey: Keys.bubbleText.key) ?? ""
    }
    func setBubbleText(_ text: String) {
        userDefaults?.set(text, forKey: Keys.bubbleText.key)
    }

    // MARK: - 作业待办
    /// 未完成作业数量（供 tab 角标等使用）
    var pendingCount: Int {
        homeworks.filter { !$0.isDone }.count
    }

    /// 新增一条作业
    func addHomework(_ item: HomeworkItem) {
        homeworks.append(item)
        persistHomeworks()
        Self.onHomeworksChanged?()
    }

    /// 切换作业完成状态
    func toggleHomework(id: String) {
        guard let index = homeworks.firstIndex(where: { $0.id == id }) else { return }
        homeworks[index].isDone.toggle()
        // 记录完成时间（每日任务"完成 1 个作业"联动判断用），取消完成时清空
        homeworks[index].completedAt = homeworks[index].isDone ? Date() : nil
        persistHomeworks()
        // 完成后撤销该作业的 DDL 提醒 / 未完成时恢复，统一走重建
        Self.onHomeworksChanged?()
    }

    /// 修改作业截止时间（Agent 管家用；nil = 清空截止）
    func updateHomeworkDue(id: String, due: Date?) {
        guard let index = homeworks.firstIndex(where: { $0.id == id }) else { return }
        homeworks[index].dueDate = due
        persistHomeworks()
        Self.onHomeworksChanged?()
    }

    /// 删除一条作业
    func deleteHomework(id: String) {
        homeworks.removeAll { $0.id == id }
        persistHomeworks()
        Self.onHomeworksChanged?()
    }

    /// 整体替换作业列表（平台同步合并专用）：与增删同一条持久化+通知链路
    func replaceAllHomeworks(_ items: [HomeworkItem]) {
        homeworks = items
        persistHomeworks()
        Self.onHomeworksChanged?()
    }

    // MARK: - 快递取件
    /// 超期天数（入库超过这个天数的快递自动删除，无论取没取）
    static let parcelExpireDays: Int = 15

    /// 清理超期快递：超过 15 天的无论取没取都删掉
    /// 返回：(清理后的列表, 是否删掉了条目)
    private func cleanupExpiredParcels(_ list: [ParcelItem]) -> ([ParcelItem], Bool) {
        let cutoff = Calendar.current.date(byAdding: .day, value: -Self.parcelExpireDays, to: Date()) ?? Date()
        let before = list.count
        let result = list.filter { $0.createdAt >= cutoff }
        let didExpire = result.count != before
        if didExpire {
            print("[DataManager] 清理超期快递：\(before)→\(result.count) 删了 \(before - result.count) 条（超过 \(Self.parcelExpireDays) 天）")
        }
        return (result, didExpire)
    }

    /// 新增一个快递
    func addParcel(_ item: ParcelItem) {
        parcels.insert(item, at: 0)
        persistList(parcels, "parcels.json")
        Self.onParcelsChanged?()
    }

    /// 标记取件 / 取消标记
    func toggleParcelPicked(id: String) {
        guard let index = parcels.firstIndex(where: { $0.id == id }) else { return }
        parcels[index].pickedAt = parcels[index].pickedAt == nil ? Date() : nil
        persistList(parcels, "parcels.json")
        Self.onParcelsChanged?()
    }

    /// 已取件的快递 24 小时后自动清理。
    ///
    /// 需求：取件后各购物平台都会同步显示"已取件"，CoursePet 也应该跟上，
    /// 而且不用用户手动删。保留 24 小时是为了给用户一个"忘了取/取错了"的回退窗口。
    /// 调用时机：App 启动 + 每次 parcels 变更 + 前后台切换。
    @discardableResult
    func cleanupPickedParcels(olderThan hours: Double = 24) -> Int {
        let cutoff = Date().addingTimeInterval(-hours * 3600)
        let keep = parcels.filter { parcel in
            // 未取件的永远保留；已取件且超过保留期的才删
            guard let picked = parcel.pickedAt else { return true }
            return picked > cutoff
        }
        guard keep.count != parcels.count else { return 0 }
        let removed = parcels.count - keep.count
        parcels = keep
        persistList(parcels, "parcels.json")
        Self.onParcelsChanged?()
        return removed
    }

    /// 删除一个快递
    func deleteParcel(id: String) {
        parcels.removeAll { $0.id == id }
        persistList(parcels, "parcels.json")
        Self.onParcelsChanged?()
    }

    // MARK: - 平台同步合并
    /// 批量合并从平台（菜鸟/丰巢等）同步下来的快递。
    ///
    /// 匹配键：取件码 > 运单号（两个都空就是垃圾数据，直接丢弃）。
    /// 覆盖规则（这几条是正确性，不是风格）：
    /// 1. **用户手动标记已取的件，状态永不回退** —— 平台数据滞后，同步回来还是"待取"，
    ///    若无脑覆盖，用户会看到刚取走的件又冒出来。
    /// 2. **驿站名只在本地为空时写入** —— 用户改过的驿站（比如"东门"改成"东门菜鸟"）不许被冲掉。
    /// 3. 公司/标题/状态/到站时间这些「平台才知道」的字段，以平台为准，每次同步都刷。
    /// 4. 短信来源的记录（source == "sms"）不因为平台同步而被删，只补字段。
    @discardableResult
    func mergeSyncedParcels(_ incoming: [ParcelItem]) -> (added: Int, updated: Int) {
        var added = 0
        var updated = 0
        let now = Date()
        // 全程操作局部副本，最后一次性赋值给 @Published 数组。
        // 直接改 self.parcels 的话，每改一条就发一次 objectWillChange，
        // 同步 100 条 = 100 次视图重算，列表会卡住好几秒。
        var list = parcels

        for var item in incoming {
            let code = item.code.trimmingCharacters(in: .whitespacesAndNewlines)
            let mail = (item.trackingNumber ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            // 取件码和单号都没有 → 这条数据没有任何识别价值，不入库
            guard !code.isEmpty || !mail.isEmpty else { continue }

            let hit = list.firstIndex { existing in
                if !code.isEmpty, !existing.code.isEmpty, existing.code == code { return true }
                if !mail.isEmpty, let m = existing.trackingNumber, !m.isEmpty, m == mail { return true }
                return false
            }

            if let i = hit {
                item.syncedAt = now
                // ① 已取的不回退状态
                if list[i].pickedAt != nil {
                    item.statusKind = "awaiting"
                    item.pickedAt = list[i].pickedAt
                }
                // ② 驿站只在本地空时写
                if !list[i].station.isEmpty, !item.station.isEmpty {
                    item.station = list[i].station
                }
                // ③ 用户手写的备注、手动来源标记不覆盖
                item.note = list[i].note
                if list[i].source == "manual" {
                    item.source = "manual"
                } else if let existing = list[i].source, !existing.isEmpty {
                    // 保留"这条最初是从哪来的"：短信记录被菜鸟同步命中后，
                    // 来源仍显示短信（用户才知道自己当初是收到短信记的）
                    item.source = existing
                }
                // ④ 本地已有的取件码不许被"空"冲掉（平台有时只回单号不回码）
                if list[i].code.isEmpty == false, item.code.isEmpty {
                    item.code = list[i].code
                }
                // 保留最初记录时间：列表排序按"我什么时候知道的"，不该因为同步而刷新
                item.createdAt = list[i].createdAt
                item.id = list[i].id
                list[i] = item
                updated += 1
            } else {
                item.syncedAt = now
                if item.source == nil { item.source = "cainiao" }
                // 新件：到站时间缺失就用同步时刻兜底，否则"今天到的"会算错
                if item.arrivedAt == nil { item.arrivedAt = now }
                list.insert(item, at: 0)
                added += 1
            }
        }

        guard added > 0 || updated > 0 else { return (0, 0) }
        // 上限保护：同步会持续灌数据，500 条以后的已取件自动淘汰（待取件永不淘汰）
        if list.count > 500 {
            let pickedOld = list.filter { $0.pickedAt != nil }
                .sorted { ($0.pickedAt ?? .distantPast) < ($1.pickedAt ?? .distantPast) }
            let dropCount = max(0, list.count - 500)
            let dropIDs = Set(pickedOld.prefix(dropCount).map { $0.id })
            if !dropIDs.isEmpty { list.removeAll { dropIDs.contains($0.id) } }
        }
        parcels = list
        persistList(list, "parcels.json")
        Self.onParcelsChanged?()
        return (added, updated)
    }

    // MARK: - 记账
    /// 新增一笔支出
    func addLedgerEntry(_ entry: LedgerEntry) {
        ledgerEntries.insert(entry, at: 0)
        persistList(ledgerEntries, "ledger.json")
        Self.onLedgerChanged?(entry, nil)
    }

    /// 删除一笔支出
    func deleteLedgerEntry(id: String) {
        ledgerEntries.removeAll { $0.id == id }
        persistList(ledgerEntries, "ledger.json")
        Self.onLedgerChanged?(nil, id)
    }

    /// 批量替换账本（服务器拉取后对齐本地用）；不触发 onLedgerChanged，避免回环同步
    func replaceLedgerEntries(_ entries: [LedgerEntry]) {
        ledgerEntries = entries
        persistList(ledgerEntries, "ledger.json")
    }

    /// 本月支出总额
    func monthTotal() -> Double {
        let cal = Calendar.current
        let now = Date()
        return ledgerEntries
            .filter { cal.isDate($0.date, equalTo: now, toGranularity: .month) }
            .reduce(0) { $0 + $1.amount }
    }

    /// 把作业列表写入存储目录的 homeworks.json
    private func persistHomeworks() {
        guard let dir = ensureContainerDirectory() else { return }
        guard let data = try? JSONEncoder().encode(homeworks) else { return }
        try? data.write(to: dir.appendingPathComponent("homeworks.json"))
    }

    /// 通用列表持久化：写入存储目录的指定 JSON 文件
    private func persistList<T: Encodable>(_ items: [T], _ filename: String) {
        guard let dir = ensureContainerDirectory() else { return }
        guard let data = try? JSONEncoder().encode(items) else { return }
        try? data.write(to: dir.appendingPathComponent(filename))
    }

    /// 通用列表读取：文件不存在或解码失败返回空数组
    private func loadList<T: Decodable>(_ filename: String, _ type: T.Type) -> [T] {
        guard let dir = containerDirectory else { return [] }
        let url = dir.appendingPathComponent(filename)
        guard let data = try? Data(contentsOf: url),
              let items = try? JSONDecoder().decode([T].self, from: data) else { return [] }
        return items
    }

    /// 从 App Group 容器读取作业列表（文件不存在或损坏时返回空数组）
    private func loadHomeworks() -> [HomeworkItem] {
        guard let dir = containerDirectory else { return [] }
        let url = dir.appendingPathComponent("homeworks.json")
        guard let data = try? Data(contentsOf: url),
              let items = try? JSONDecoder().decode([HomeworkItem].self, from: data) else { return [] }
        return items
    }

    // MARK: - 私有方法
    private func mergeDefaults(_ state: AppState) -> AppState {
        return AppState(
            version: state.version,
            semester: SemesterInfo(startDate: state.semester.startDate),
            courses: state.courses,
            pet: PetState(
                name: state.pet.name,
                mood: state.pet.mood,
                affection: state.pet.affection,
                food: state.pet.food,
                currentAction: state.pet.currentAction,
                bubbleText: state.pet.bubbleText
            ),
            // 注意：模拟开关等设置项必须原样带回，否则保存后重新读取会丢失
            settings: AppSettings(
                animSpeed: state.settings.animSpeed,
                charId: state.settings.charId,
                darkMode: state.settings.darkMode,
                simLowBattery: state.settings.simLowBattery,
                simCharging: state.settings.simCharging,
                simMusic: state.settings.simMusic,
                bg: state.settings.bg,
                reminderEnabled: state.settings.reminderEnabled
            ),
            timetables: state.timetables,
            activeTimetableId: state.activeTimetableId
        )
    }

    private func syncUserDefaults(from state: AppState) {
        userDefaults?.set(state.semester.startDate, forKey: Keys.semesterStartDate.key)
        userDefaults?.set(state.pet.mood, forKey: Keys.petMood.key)
        userDefaults?.set(state.pet.food, forKey: Keys.petFood.key)
        userDefaults?.set(state.pet.name, forKey: Keys.petName.key)
        userDefaults?.set(state.settings.animSpeed.rawValue, forKey: Keys.animSpeed.key)
        userDefaults?.set(state.settings.charId, forKey: Keys.charId.key)
        userDefaults?.set(state.settings.darkMode, forKey: Keys.darkMode.key)
        userDefaults?.set(state.settings.simLowBattery, forKey: Keys.simLowBattery.key)
        userDefaults?.set(state.settings.simCharging, forKey: Keys.simCharging.key)
        userDefaults?.set(state.settings.simMusic, forKey: Keys.simMusic.key)
        userDefaults?.set(state.pet.currentAction, forKey: Keys.currentAction.key)
        userDefaults?.set(state.pet.bubbleText, forKey: Keys.bubbleText.key)
        userDefaults?.set(state.settings.reminderEnabled, forKey: Keys.reminderEnabled.key)
        // standard 双写兜底：suite 对象即使 entitlement 无效也非 nil，写入可能被系统静默丢弃
        //（这正是"设置了开学日期但课表永远第 1 周"的头号嫌疑），焦点键双写保证可恢复
        UserDefaults.standard.set(state.semester.startDate, forKey: Keys.semesterStartDate.key)
        print("[DataManager] syncUserDefaults semester.startDate='\(state.semester.startDate)' suite=\(userDefaults?.string(forKey: Keys.semesterStartDate.key) ?? "nil") standard=\(UserDefaults.standard.string(forKey: Keys.semesterStartDate.key) ?? "nil")")
    }

    /// 数据目录列表：App Group Documents + 沙盒 Documents/AppData（去重）。
    /// App Group 不可用时 containerDirectory 本身就是沙盒目录，去重避免同一文件写两遍。
    private func storageDirectories() -> [URL] {
        let fm = FileManager.default
        var dirs: [URL] = []
        if let dir = containerDirectory { dirs.append(dir) }
        var sandboxBase = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("AppData", isDirectory: true)
        if let scope = datasetScope {
            sandboxBase = sandboxBase.appendingPathComponent("users", isDirectory: true)
                .appendingPathComponent(scope, isDirectory: true)
        }
        if !dirs.contains(where: { $0.standardizedFileURL.path == sandboxBase.standardizedFileURL.path }) {
            dirs.append(sandboxBase)
        }
        return dirs
    }

    /// 候选数据源（按"主文件优先、备份其次"排序，主文件内部按 mtime 新→旧）。
    /// 双目录 + 双备份 = 最多四份候选：一次写入被打断/文件被截断，仍有另一份可用，
    /// 不会出现"唯一那份坏了 → 空状态 → 覆盖写 → 课表彻底消失"。
    private func loadJSONCandidates() -> [(url: URL, data: Data, isBackup: Bool)] {
        let fm = FileManager.default
        var mains: [(url: URL, data: Data, mtime: Date)] = []
        var baks: [(url: URL, data: Data, mtime: Date)] = []
        for dir in storageDirectories() {
            for (name, isBak) in [("courses.json", false), ("courses.json.bak", true)] {
                let url = dir.appendingPathComponent(name)
                guard let data = try? Data(contentsOf: url) else { continue }
                let attr = try? fm.attributesOfItem(atPath: url.path)
                let mtime = (attr?[.modificationDate] as? Date) ?? .distantPast
                if isBak { baks.append((url, data, mtime)) } else { mains.append((url, data, mtime)) }
            }
        }
        mains.sort { $0.mtime > $1.mtime }
        baks.sort { $0.mtime > $1.mtime }
        let out = mains.map { (url: $0.url, data: $0.data, isBackup: false) }
            + baks.map { (url: $0.url, data: $0.data, isBackup: true) }

        let desc = out.map { "\($0.isBackup ? "bak:" : "")\($0.url.deletingLastPathComponent().lastPathComponent)(\($0.data.count)B)" }
            .joined(separator: " ")
        print("[DataManager] 数据候选 \(out.count) 份：\(desc.isEmpty ? "无" : desc)")
        return out
    }

    /// 从备份恢复时只写主文件（不轮转 .bak）：此刻 .bak 就是唯一的好数据，
    /// 若走正常保存路径会拿坏的主文件把它覆盖掉。
    private func writePrimaryOnly(_ data: Data) {
        for dir in storageDirectories() {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? data.write(to: dir.appendingPathComponent("courses.json"), options: .atomic)
        }
    }

    /// 磁盘上是否存在"带课程的"状态（空覆盖护栏用）。
    /// 只在内存状态为空时才调用，读盘开销可以接受。
    private func diskHasNonEmptyCourses() -> Bool {
        for candidate in loadJSONCandidates() where !candidate.isBackup {
            guard let state = try? JSONDecoder().decode(AppState.self, from: candidate.data) else { continue }
            if !state.courses.isEmpty { return true }
            if state.timetables.contains(where: { !$0.courses.isEmpty }) { return true }
        }
        return false
    }

    /// 确保 App Group 容器内 Documents 子目录存在。
    /// 首次写入时容器内可能还没有该目录，Data.write 不会自动创建中间目录，
    /// 缺目录会导致所有保存静默失败（真机上表现为"添加课程后旧课程消失"）。
    private func ensureContainerDirectory() -> URL? {
        guard let dir = containerDirectory else { return nil }
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: nil)
        }
        return dir
    }

    private func saveJSON(_ data: Data) {
        // 双写策略：主目录 + 本地降级目录都写（后者永远写）。
        // App Group 半失效时 Data.write 可能"报成功"但内容被系统吞——
        // 本地降级目录的那份是唯一可靠的最新数据源。
        // 每份都：先把旧文件滚动成 .bak（只留一代），再原子写主文件。
        // 原子写（.atomic）先落临时文件再 rename，进程被系统杀掉也不会留下半截 JSON。
        let fm = FileManager.default
        for dir in storageDirectories() {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let url = dir.appendingPathComponent("courses.json")
            let bak = dir.appendingPathComponent("courses.json.bak")
            if fm.fileExists(atPath: url.path) {
                // 轮转前先确认旧文件本身是好的：坏文件绝不能覆盖唯一可用的 .bak，
                // 否则"主文件损坏 → 一次保存 → 备份也被污染"，两份全废。
                let old = try? Data(contentsOf: url)
                let decodable = old.flatMap { try? JSONDecoder().decode(AppState.self, from: $0) } != nil
                if decodable {
                    try? fm.removeItem(at: bak)
                    try? fm.copyItem(at: url, to: bak)
                } else {
                    let corrupt = dir.appendingPathComponent("courses.json.corrupt")
                    try? fm.removeItem(at: corrupt)
                    try? fm.moveItem(at: url, to: corrupt)
                    print("[DataManager] 旧文件无法解码，已改名保留为 courses.json.corrupt（不覆盖 .bak）")
                }
            }
            do {
                try data.write(to: url, options: .atomic)
            } catch {
                print("[DataManager] 写入失败 \(url.path)：\(error)")
            }
        }
    }
}
