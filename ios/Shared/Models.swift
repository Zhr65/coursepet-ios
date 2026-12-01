// MARK: - 数据模型（与 Web 原型保持一致）
// 对应 prototype/js/store.js 和 prototype/js/schedule.js 的结构

import Foundation

// MARK: - 课程模型
// Hashable：Timetable 声明了 Hashable，其 courses 数组要求元素可哈希（2026-10-14 补）
struct Course: Identifiable, Codable, Sendable, Hashable {
    var id: String
    var name: String
    var teacher: String
    var location: String
    var dayOfWeek: Int        // 1=周一 … 7=周日
    var startTime: String     // "HH:mm"
    var endTime: String
    var startWeek: Int
    var endWeek: Int
    var weekParity: WeekParity
    var color: String         // 十六进制颜色字符串，如 "#FFD1C4"

    // 显式声明：合成 CodingKeys 是 private 的，extension 里的自定义 init(from:) 取不到
    private enum CodingKeys: String, CodingKey {
        case id, name, teacher, location, dayOfWeek, startTime, endTime
        case startWeek, endWeek, weekParity, color
    }

    init(
        id: String = UUID().uuidString,
        name: String,
        teacher: String = "",
        location: String = "",
        dayOfWeek: Int,
        startTime: String,
        endTime: String,
        startWeek: Int = 1,
        endWeek: Int = 20,
        weekParity: WeekParity = .both,
        color: String? = nil
    ) {
        self.id = id
        self.name = name
        self.teacher = teacher
        self.location = location
        self.dayOfWeek = dayOfWeek
        self.startTime = startTime
        self.endTime = endTime
        self.startWeek = startWeek
        self.endWeek = endWeek
        self.weekParity = weekParity
        self.color = color ?? CourseColorPalette.color(forDay: dayOfWeek)
    }
}

enum WeekParity: String, Codable, CaseIterable {
    case single, double, both
}

extension Course {
    // 自定义解码：老版本 JSON 里可能缺 color / weekParity / startWeek 等后加字段，
    // 合成解码会 keyNotFound 抛错 → 整份课表解码失败 → 数据被清空。
    // 放 extension 里，避免抑制 memberwise init 合成。
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        teacher = try c.decodeIfPresent(String.self, forKey: .teacher) ?? ""
        location = try c.decodeIfPresent(String.self, forKey: .location) ?? ""
        dayOfWeek = try c.decodeIfPresent(Int.self, forKey: .dayOfWeek) ?? 1
        startTime = try c.decodeIfPresent(String.self, forKey: .startTime) ?? "08:00"
        endTime = try c.decodeIfPresent(String.self, forKey: .endTime) ?? "08:45"
        startWeek = try c.decodeIfPresent(Int.self, forKey: .startWeek) ?? 1
        endWeek = try c.decodeIfPresent(Int.self, forKey: .endWeek) ?? 20
        weekParity = try c.decodeIfPresent(WeekParity.self, forKey: .weekParity) ?? .both
        color = try c.decodeIfPresent(String.self, forKey: .color)
            ?? CourseColorPalette.color(forDay: dayOfWeek)
    }
}

struct CourseColorPalette {
    // 与 Web 原型 COURSE_COLORS 一致
    static let colors = [
        "#FFD1C4", "#C4E3FF", "#C9F2D0", "#FFF3BF",
        "#E5D4FF", "#FFE0B8", "#CBEFE7"
    ]
    static func color(forDay day: Int) -> String {
        return colors[(day - 1) % colors.count]
    }
}

// MARK: - 学期信息
struct SemesterInfo: Codable, Sendable {
    var startDate: String   // "YYYY-MM-DD"

    init(startDate: String = "") {
        self.startDate = startDate
    }
}

extension SemesterInfo {
    // 缺字段兜底：老 JSON 可能没有 startDate，合成解码会整份失败
    private enum CodingKeys: String, CodingKey { case startDate }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        startDate = try c.decodeIfPresent(String.self, forKey: .startDate) ?? ""
    }
}

// MARK: - Timetable（多课程表，2026-10-13 起）
// 一张 Timetable = 一个学期（一或多门课 + 该学期开学日期）。
// DataManager 用 `timetables` + `activeTimetableId` 持有全部表；
// `dm.courses` / `dm.semesterStartDate` 保持为活动课表的镜像，
// 这样全库 30+ 个课程消费点不用改一行代码。
// 旧 JSON 缺 `timetables` 字段时用已有 courses + semester.startDate
// 迁移成一张名为"当前学期"的默认课表，userVisible id 与启动日期挂钩。
struct Timetable: Codable, Identifiable, Hashable {
    var id: String                // UUID 字符串，新建时生成
    var name: String              // 学期名（如"2025 秋季"），可重命名
    var startDate: String         // 该学期开学日期 "YYYY-MM-DD"，决定 WeekMath 的第几周
    var courses: [Course] = []    // 该学期的全部课程块
    var createdAt: Date = Date()  // 建表时间，用于列表排序与显示

    // 显式声明：合成 CodingKeys 是 private 的，extension 里的自定义 init(from:) 取不到
    private enum CodingKeys: String, CodingKey {
        case id, name, startDate, courses, createdAt
    }

    init(id: String = UUID().uuidString,
         name: String,
         startDate: String,
         courses: [Course] = [],
         createdAt: Date = Date()) {
        self.id = id
        self.name = name
        self.startDate = startDate
        self.courses = courses
        self.createdAt = createdAt
    }
}

extension Timetable {
    // 自定义解码：缺 courses / createdAt 时用默认值兜底。
    // 合成解码遇到缺失 key 会直接抛错 → 上层整份 AppState 解码失败 → 课表被清空。
    // 放在 extension 里定义，不抑制 struct 的 memberwise init 合成。
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "课程表"
        startDate = try c.decodeIfPresent(String.self, forKey: .startDate) ?? ""
        courses = try c.decodeIfPresent([Course].self, forKey: .courses) ?? []
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
    }
}

// MARK: - 宠物状态
struct PetState: Codable, Sendable {
    var name: String = "小狼"
    var mood: Int = 70          // 0-100
    var affection: Int = 0      // 0-100
    var food: Int = 5
    var currentAction: String = "idle"   // 当前播放的动作（给 Widget 用）
    var bubbleText: String = ""
}

extension PetState {
    // 缺字段兜底：任一字段缺失不能让整份 AppState 解码失败（否则课表一起丢）
    private enum CodingKeys: String, CodingKey {
        case name, mood, affection, food, currentAction, bubbleText
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "小狼"
        mood = try c.decodeIfPresent(Int.self, forKey: .mood) ?? 70
        affection = try c.decodeIfPresent(Int.self, forKey: .affection) ?? 0
        food = try c.decodeIfPresent(Int.self, forKey: .food) ?? 5
        currentAction = try c.decodeIfPresent(String.self, forKey: .currentAction) ?? "idle"
        bubbleText = try c.decodeIfPresent(String.self, forKey: .bubbleText) ?? ""
    }
}

// MARK: - 背景设置
struct BackgroundSetting: Codable, Sendable {
    var mode: BGMode = .default
    var color: String = "#FFD9C9"
    var gradient: String = "sunset"
    var image: String = ""       // base64 图片数据（可选，体积大时慎用）
    var opacity: Double = 0.6

    enum BGMode: String, Codable, CaseIterable {
        case `default`, color, gradient, image
    }
}

// MARK: - 应用设置
struct AppSettings: Codable, Sendable {
    var animSpeed: AnimSpeed = .mid
    var charId: String = "char1"
    var darkMode: Bool = false
    var simLowBattery: Bool = false
    var simCharging: Bool = false
    var simMusic: Bool = false
    var bg: BackgroundSetting = BackgroundSetting()
    /// 上课提醒开关（提前 15 分钟本地通知，仅主 App 消费）
    var reminderEnabled: Bool = false

    enum AnimSpeed: String, Codable, CaseIterable {
        case slow, mid, fast
    }

    private enum CodingKeys: String, CodingKey {
        case animSpeed, charId, darkMode, simLowBattery, simCharging, simMusic, bg, reminderEnabled
    }
}

extension AppSettings {
    // 自定义解码：旧版本 JSON 中没有 reminderEnabled 字段时用默认值兜底，
    // 避免合成解码因 keyNotFound 整体失败导致课程等数据被重置丢失。
    // 注意：放在 extension 中定义，不抑制 struct 的 memberwise init 合成。
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        animSpeed = try c.decodeIfPresent(AnimSpeed.self, forKey: .animSpeed) ?? .mid
        charId = try c.decodeIfPresent(String.self, forKey: .charId) ?? "char1"
        darkMode = try c.decodeIfPresent(Bool.self, forKey: .darkMode) ?? false
        simLowBattery = try c.decodeIfPresent(Bool.self, forKey: .simLowBattery) ?? false
        simCharging = try c.decodeIfPresent(Bool.self, forKey: .simCharging) ?? false
        simMusic = try c.decodeIfPresent(Bool.self, forKey: .simMusic) ?? false
        bg = try c.decodeIfPresent(BackgroundSetting.self, forKey: .bg) ?? BackgroundSetting()
        reminderEnabled = try c.decodeIfPresent(Bool.self, forKey: .reminderEnabled) ?? false
    }
}

// MARK: - 作业待办
struct HomeworkItem: Codable, Identifiable {
    var id: String = UUID().uuidString
    var title: String
    /// 关联课程名（可选，nil 表示不关联）
    var courseName: String? = nil
    /// 到期日期（可选）
    var dueDate: Date? = nil
    var isDone: Bool = false
    /// 完成时间（每日任务"完成 1 个作业"联动判断用；旧数据无此字段，解码时兜底 nil）
    var completedAt: Date? = nil
    var createdAt: Date = Date()
    /// 同步来源（nil = 手动添加；"chaoxing" = 学习通平台同步）
    var source: String? = nil
    /// 平台侧唯一键（同步 upsert/删除的幂等键，如 "chaoxing:49156357"；手动添加为 nil）
    var sourceKey: String? = nil
}

// MARK: - 快递取件
struct ParcelItem: Codable, Identifiable {
    var id: String = UUID().uuidString
    /// 取件码（必填）
    var code: String
    /// 驿站名 / 位置
    var station: String
    /// 备注（如"顺丰，是书"）
    var note: String? = nil
    /// 快递单号（可空：短信里有才存，用于实时物流查询）
    var trackingNumber: String? = nil
    /// 入库时间
    var createdAt: Date = Date()
    /// 取件时间（nil = 未取）
    var pickedAt: Date? = nil

    // ────────────────────────────────────────────────────────────
    // 以下是「快递聚合」加的字段。全部 Optional，老 parcels.json 缺字段解不出 nil 也不报错。
    // 为什么不用合成解码：parcels.json 是用户唯一一份快递数据，解码失败 = 全部消失。
    // 合成解码对「非可选但有默认值」的字段仍会抛 keyNotFound（课表就这么丢过一次），
    // 这里虽然全是 Optional 本可以合成，但显式写死更保险，代价只有 20 行。
    // ────────────────────────────────────────────────────────────

    /// 快递公司原始名（"中通"/"圆通"）。存原始名不存 code，接口换名时不会对不上。
    var company: String? = nil
    /// 包裹标题 / 商品名（菜鸟接口给什么存什么，没有就是 nil）
    var title: String? = nil
    /// 归一化状态：transit 在途 / awaiting 待取 / done 已签收。
    /// 与 pickedAt 的关系：pickedAt 是「我取了」，done 是「快递公司说签收了」，两者独立。
    var statusKind: String? = nil
    /// 状态原始文案（接口/短信原文）。只用于展示，绝不拿来做逻辑判断——
    /// 各平台文案毫无规范（"待取件"/"已到站"/"请及时领取"），当判断依据必然翻车。
    var statusText: String? = nil
    /// 来源：sms 短信 / cainiao 菜鸟同步 / manual 手动。决定覆盖优先级：
    /// 平台同步不能覆盖手动记录，手动改过的驿站也不能被同步冲掉。
    var source: String? = nil
    /// 收件手机尾号（短信里常带，多号收件时用来区分是谁的件）
    var phoneTail: String? = nil
    /// 柜机格口号（丰巢类，"12"或"12号柜口"）
    var cabinet: String? = nil
    /// 到站时间（接口给的到达时刻）。与 createdAt 区分：createdAt 是「我记下来的时间」
    var arrivedAt: Date? = nil
    /// 最后一次从平台同步到的时间，用于显示"3 分钟前更新"，也用于节流
    var syncedAt: Date? = nil

    enum CodingKeys: String, CodingKey {
        case id, code, station, note, trackingNumber, createdAt, pickedAt
        case company, title, statusKind, statusText, source
        case phoneTail, cabinet, arrivedAt, syncedAt
    }

    init(code: String, station: String, note: String? = nil,
         trackingNumber: String? = nil, createdAt: Date = Date(), pickedAt: Date? = nil) {
        self.code = code
        self.station = station
        self.note = note
        self.trackingNumber = trackingNumber
        self.createdAt = createdAt
        self.pickedAt = pickedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // id 缺失时现场生成：老数据里不可能没有（一直是必填），但少一条崩溃不如多一条新 id
        id = (try? c.decodeIfPresent(String.self, forKey: .id)) ?? UUID().uuidString
        // code 是主键性质，实在解不出就给空串——由 UI 显示"未识别取件码"，
        // 也比整份数组解码抛错、所有快递一起消失强
        code = (try? c.decodeIfPresent(String.self, forKey: .code)) ?? ""
        station = (try? c.decodeIfPresent(String.self, forKey: .station)) ?? ""
        note = try? c.decodeIfPresent(String.self, forKey: .note)
        trackingNumber = try? c.decodeIfPresent(String.self, forKey: .trackingNumber)
        createdAt = (try? c.decodeIfPresent(Date.self, forKey: .createdAt)) ?? Date()
        pickedAt = try? c.decodeIfPresent(Date.self, forKey: .pickedAt)
        company = try? c.decodeIfPresent(String.self, forKey: .company)
        title = try? c.decodeIfPresent(String.self, forKey: .title)
        statusKind = try? c.decodeIfPresent(String.self, forKey: .statusKind)
        statusText = try? c.decodeIfPresent(String.self, forKey: .statusText)
        source = try? c.decodeIfPresent(String.self, forKey: .source)
        phoneTail = try? c.decodeIfPresent(String.self, forKey: .phoneTail)
        cabinet = try? c.decodeIfPresent(String.self, forKey: .cabinet)
        arrivedAt = try? c.decodeIfPresent(Date.self, forKey: .arrivedAt)
        syncedAt = try? c.decodeIfPresent(Date.self, forKey: .syncedAt)
    }

    /// 展示用状态：优先 pickedAt（用户手动确认过），其次接口状态，兜底"待取"
    var displayStatus: String {
        if pickedAt != nil { return "已取" }
        switch statusKind {
        case "transit":  return "在途"
        case "awaiting": return "待取"
        case "done":     return "已签收"
        default:         return "待取"
        }
    }

    /// 是否还在路上（同步时用来判断"该不该显示在待取列表"）
    var isTransit: Bool { pickedAt == nil && statusKind == "transit" }
}

// MARK: - 记账条目
struct LedgerEntry: Codable, Identifiable {
    var id: String = UUID().uuidString
    /// 金额（元，支出为正数记录）
    var amount: Double
    /// 分类（餐饮/学习/交通/日用/娱乐/其他）
    var category: String
    /// 备注（可选）
    var note: String? = nil
    /// 消费时间
    var date: Date = Date()
    /// 记录来源：nil = 手动/语音录入；"短信" = 银行/支付短信自动记；"截屏" = 截图识别
    /// （Optional 才能安全解码旧版本存下的 ledger.json —— 缺字段时自动为 nil）
    var source: String? = nil
}

/// 记账分类（固定 6 类，简单不纠结）
enum LedgerCategory {
    static let all = ["餐饮", "学习", "交通", "日用", "娱乐", "其他"]
    static let icons = ["餐饮": "fork.knife", "学习": "book", "交通": "bus", "日用": "cart", "娱乐": "gamecontroller", "其他": "ellipsis.circle"]
}

// MARK: - 完整应用状态
struct AppState: Codable, Sendable {
    var version: Int = 1
    var semester: SemesterInfo = SemesterInfo()
    var courses: [Course] = []
    var pet: PetState = PetState()
    var settings: AppSettings = AppSettings()

    // 多课程表（2026-10-13 起）—— 老 JSON 缺这两个字段时解码失败风险已用
    // 自定义 init(from:) 兜底（合成解码对"有默认值但 key 缺失"仍会抛 keyNotFound）。
    var timetables: [Timetable] = []
    var activeTimetableId: String? = nil

    // 显式声明：合成 CodingKeys 是 private 的，extension 里的自定义 init(from:) 取不到
    private enum CodingKeys: String, CodingKey {
        case version, semester, courses, pet, settings, timetables, activeTimetableId
    }
}

extension AppState {
    // 全字段 decodeIfPresent：任何一段缺失（版本升级加字段、写入被中断截断）都不能让
    // 整份状态解码失败。解码失败后的空 fallback + 随后任意一次保存 = 课表被永久清空。
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        semester = try c.decodeIfPresent(SemesterInfo.self, forKey: .semester) ?? SemesterInfo()
        courses = try c.decodeIfPresent([Course].self, forKey: .courses) ?? []
        pet = try c.decodeIfPresent(PetState.self, forKey: .pet) ?? PetState()
        settings = try c.decodeIfPresent(AppSettings.self, forKey: .settings) ?? AppSettings()
        timetables = try c.decodeIfPresent([Timetable].self, forKey: .timetables) ?? []
        activeTimetableId = try c.decodeIfPresent(String.self, forKey: .activeTimetableId)
    }
}

// MARK: - 默认值
extension AppState {
    static let `default` = AppState()
}
