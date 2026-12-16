// MARK: - 校园数据模型（学校 tab 消费）
//
// 全部遵循本项目既有约定：Codable + 每个字段 decodeIfPresent 兜底。
// 理由见 Models.swift 里 Course 的注释——合成解码对「有默认值但 key 缺失」仍会抛
// keyNotFound，一次解码失败就等于整块数据消失。这些数据来自网络接口，
// 字段增删比本地模型更频繁，兜底尤其重要。

import Foundation

// MARK: - 电费

struct CampusElectricity: Codable, Sendable {
    /// 剩余度数
    var remaining: Double = 0
    var unit: String = "度"
    /// 单价（元/度）
    var price: Double = 0
    var building: String = ""
    var level: String = ""
    var room: String = ""
    /// 校园卡余额（元）——充值时要判断够不够扣
    var cardBalance: Double = 0
    /// 金额档位（元），来自 server amountOptions
    var amountOptions: [Double] = []
    /// 可用支付方式（code, name）：01=支付宝 02=微信。电费也支持第三方支付，
    /// 只有选"余额支付"才需要 6 位一卡通密码。
    var payMethods: [(code: String, name: String)] = []
    /// 是否需要支付密码（服务端 needPaymentPassword）
    var needPaymentPassword: Bool = true
    /// 是否开放了余额以外的支付渠道（服务端 canPayOther；本校实测为 false）
    var canPayOther: Bool = false

    private enum CodingKeys: String, CodingKey {
        case remaining, unit, price, building, level, room, cardBalance, amountOptions
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        remaining = (try? c.decodeIfPresent(Double.self, forKey: .remaining)) ?? 0
        unit = (try? c.decodeIfPresent(String.self, forKey: .unit)) ?? "度"
        price = (try? c.decodeIfPresent(Double.self, forKey: .price)) ?? 0
        building = (try? c.decodeIfPresent(String.self, forKey: .building)) ?? ""
        level = (try? c.decodeIfPresent(String.self, forKey: .level)) ?? ""
        room = (try? c.decodeIfPresent(String.self, forKey: .room)) ?? ""
        cardBalance = (try? c.decodeIfPresent(Double.self, forKey: .cardBalance)) ?? 0
        amountOptions = (try? c.decodeIfPresent([Double].self, forKey: .amountOptions)) ?? []
        payMethods = []
    }

    /// 房间显示名："5号宿舍楼 · 409房间"
    var roomLabel: String {
        let lv = level.isEmpty ? "" : "\(level) "
        return "\(building) · \(lv)\(room)"
    }

    /// 电量偏低阈值：10 度。低于此值 UI 变橙并提示充值。
    var isLow: Bool { remaining < 10 }
}

// MARK: - 校园卡

struct CampusCard: Codable, Sendable {
    struct Account: Codable, Sendable, Identifiable {
        var typeCode: String = ""
        var typeName: String = ""
        var balance: Double = 0
        var id: String { typeCode + typeName }

        private enum CodingKeys: String, CodingKey { case typeCode, typeName, balance }
        init() {}
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            typeCode = (try? c.decodeIfPresent(String.self, forKey: .typeCode)) ?? ""
            typeName = (try? c.decodeIfPresent(String.self, forKey: .typeName)) ?? ""
            balance = (try? c.decodeIfPresent(Double.self, forKey: .balance)) ?? 0
        }
    }

    var accounts: [Account] = []
    /// 持卡人姓名
    var username: String = ""
    var idSerial: String = ""
    /// 充值金额档位（元）
    var amountOptions: [Double] = []

    private enum CodingKeys: String, CodingKey {
        case accounts, username, idSerial, amountOptions
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        accounts = (try? c.decodeIfPresent([Account].self, forKey: .accounts)) ?? []
        username = (try? c.decodeIfPresent(String.self, forKey: .username)) ?? ""
        idSerial = (try? c.decodeIfPresent(String.self, forKey: .idSerial)) ?? ""
        amountOptions = (try? c.decodeIfPresent([Double].self, forKey: .amountOptions)) ?? []
    }

    /// 主账户余额（"主账户" 类型；找不到就取第一个）
    var mainBalance: Double {
        accounts.first { $0.typeName.contains("主") }?.balance
            ?? accounts.first?.balance ?? 0
    }
}

// MARK: - 校园卡交易记录

struct CampusCardTransaction: Codable, Sendable, Identifiable {
    /// "2026-12-16 19:38:16"
    var date: String = ""
    /// "POS扫码微信消费消费"
    var summary: String = ""
    /// "学苑1楼22档口"
    var merchantName: String = ""
    /// "-13.00"（字符串，负数=消费，正数=充值/退款）
    var amount: String = ""
    /// "0"/"1" 是否退款
    var isRefund: String = ""
    var journo: String = ""

    var id: String { journo.isEmpty ? date + summary + amount : journo }

    private enum CodingKeys: String, CodingKey {
        case date, summary, merchantName, amount, isRefund, journo
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        date = (try? c.decodeIfPresent(String.self, forKey: .date)) ?? ""
        summary = (try? c.decodeIfPresent(String.self, forKey: .summary)) ?? ""
        merchantName = (try? c.decodeIfPresent(String.self, forKey: .merchantName)) ?? ""
        amount = (try? c.decodeIfPresent(String.self, forKey: .amount)) ?? ""
        isRefund = (try? c.decodeIfPresent(String.self, forKey: .isRefund)) ?? ""
        journo = (try? c.decodeIfPresent(String.self, forKey: .journo)) ?? ""
    }

    var amountValue: Double { Double(amount) ?? 0 }
    var isIncome: Bool { amountValue > 0 }
}

// MARK: - 考试

struct CampusExam: Codable, Sendable, Identifiable {
    var courseName: String = ""
    /// 原始时间串 "2026-12-09 18:00~20:00"
    var examTime: String = ""
    var examPlace: String = ""
    /// 是否补考。由 makeupGrades 里出现的课程名匹配得出——
    /// 教务页面里这个信息要翻「补考记录」页才看得到，是 CoursePet 的增量价值
    var isMakeup: Bool = false

    var id: String { courseName + examTime }

    private enum CodingKeys: String, CodingKey {
        case courseName, examTime, examPlace, isMakeup
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        courseName = (try? c.decodeIfPresent(String.self, forKey: .courseName)) ?? ""
        examTime = (try? c.decodeIfPresent(String.self, forKey: .examTime)) ?? ""
        examPlace = (try? c.decodeIfPresent(String.self, forKey: .examPlace)) ?? ""
        isMakeup = (try? c.decodeIfPresent(Bool.self, forKey: .isMakeup)) ?? false
    }

    /// 解析出的开始时刻（用于按时间排序 + 算"还有几天"）。解析失败返回 nil。
    var startDate: Date? {
        // 格式 "2026-12-09 18:00~20:00"
        let head = examTime.components(separatedBy: "~").first ?? examTime
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.date(from: head.trimmingCharacters(in: .whitespaces))
    }

    /// 距离开始还有几天（向上取整；已过期为负数）
    var daysUntil: Int? {
        guard let d = startDate else { return nil }
        let cal = Calendar.current
        let from = cal.startOfDay(for: Date())
        let to = cal.startOfDay(for: d)
        return cal.dateComponents([.day], from: from, to: to).day
    }

    /// 地点去掉 "校本部_" 前缀，只留 "3号教学楼_3#101"
    var placeShort: String {
        examPlace.replacingOccurrences(of: "校本部_", with: "")
    }
}

// MARK: - 成绩

struct CampusGrades: Codable, Sendable {
    struct TermSummary: Codable, Sendable, Identifiable {
        var term: String = ""
        var courseCount: Int = 0
        var totalCredits: Double = 0
        var weightedGradePoint: Double = 0
        var failedCourseCount: Int = 0
        var id: String { term }

        private enum CodingKeys: String, CodingKey {
            case term, courseCount, totalCredits, weightedGradePoint, failedCourseCount
        }
        init() {}
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            term = (try? c.decodeIfPresent(String.self, forKey: .term)) ?? ""
            courseCount = (try? c.decodeIfPresent(Int.self, forKey: .courseCount)) ?? 0
            totalCredits = (try? c.decodeIfPresent(Double.self, forKey: .totalCredits)) ?? 0
            weightedGradePoint = (try? c.decodeIfPresent(Double.self, forKey: .weightedGradePoint)) ?? 0
            failedCourseCount = (try? c.decodeIfPresent(Int.self, forKey: .failedCourseCount)) ?? 0
        }
    }

    struct FailedCourse: Codable, Sendable, Identifiable {
        var term: String = ""
        var courseName: String = ""
        var score: String = ""
        var credit: String = ""
        var id: String { term + courseName }

        private enum CodingKeys: String, CodingKey { case term, courseName, score, credit }
        init() {}
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            term = (try? c.decodeIfPresent(String.self, forKey: .term)) ?? ""
            courseName = (try? c.decodeIfPresent(String.self, forKey: .courseName)) ?? ""
            score = (try? c.decodeIfPresent(String.self, forKey: .score)) ?? ""
            credit = (try? c.decodeIfPresent(String.self, forKey: .credit)) ?? ""
        }
    }

    /// 单门课程成绩（逐门明细：科目 / 分数 / 学分 / 绩点 / 学期 / 性质）
    struct CourseGrade: Codable, Sendable, Identifiable {
        var term: String = ""
        var courseName: String = ""
        var score: String = ""
        var credit: String = ""
        var gradePoint: String = ""
        var examNature: String = ""
        var id: String { term + courseName + score }

        private enum CodingKeys: String, CodingKey {
            case term, courseName, score, credit, gradePoint, examNature
        }
        init() {}
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            term = (try? c.decodeIfPresent(String.self, forKey: .term)) ?? ""
            courseName = (try? c.decodeIfPresent(String.self, forKey: .courseName)) ?? ""
            score = (try? c.decodeIfPresent(String.self, forKey: .score)) ?? ""
            credit = (try? c.decodeIfPresent(String.self, forKey: .credit)) ?? ""
            gradePoint = (try? c.decodeIfPresent(String.self, forKey: .gradePoint)) ?? ""
            examNature = (try? c.decodeIfPresent(String.self, forKey: .examNature)) ?? ""
        }
    }

    var courseCount: Int = 0
    var totalCredits: Double = 0
    var weightedGradePoint: Double = 0
    var failedCourseCount: Int = 0
    var terms: [TermSummary] = []
    var failedCourses: [FailedCourse] = []
    /// 逐门课程成绩（正常考试 + 补考）
    var courseGrades: [CourseGrade] = []

    private enum CodingKeys: String, CodingKey {
        case courseCount, totalCredits, weightedGradePoint
        case failedCourseCount, terms, failedCourses, courseGrades
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        courseCount = (try? c.decodeIfPresent(Int.self, forKey: .courseCount)) ?? 0
        totalCredits = (try? c.decodeIfPresent(Double.self, forKey: .totalCredits)) ?? 0
        weightedGradePoint = (try? c.decodeIfPresent(Double.self, forKey: .weightedGradePoint)) ?? 0
        failedCourseCount = (try? c.decodeIfPresent(Int.self, forKey: .failedCourseCount)) ?? 0
        terms = (try? c.decodeIfPresent([TermSummary].self, forKey: .terms)) ?? []
        failedCourses = (try? c.decodeIfPresent([FailedCourse].self, forKey: .failedCourses)) ?? []
        courseGrades = (try? c.decodeIfPresent([CourseGrade].self, forKey: .courseGrades)) ?? []
    }
}

// MARK: - 教材库存（xllite 的教材清单 + 图书馆馆藏合并）

struct CampusTextbook: Codable, Sendable, Identifiable {
    var courseName: String = ""
    var bookName: String = ""
    var isbn: String = ""
    var price: String = ""
    var publisher: String = ""
    /// 图书馆总馆藏数（-1 = 还没查）
    var totalCount: Int = -1
    /// 可借数（-1 = 还没查，0 = 全借出）
    var availableCount: Int = -1
    /// 索书号（图书馆找书必需）
    var callNo: String = ""
    var location: String = ""

    var id: String { isbn.isEmpty ? bookName : isbn }

    private enum CodingKeys: String, CodingKey {
        case courseName, bookName, isbn, price, publisher
        case totalCount, availableCount, callNo, location
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        courseName = (try? c.decodeIfPresent(String.self, forKey: .courseName)) ?? ""
        bookName = (try? c.decodeIfPresent(String.self, forKey: .bookName)) ?? ""
        isbn = (try? c.decodeIfPresent(String.self, forKey: .isbn)) ?? ""
        price = (try? c.decodeIfPresent(String.self, forKey: .price)) ?? ""
        publisher = (try? c.decodeIfPresent(String.self, forKey: .publisher)) ?? ""
        totalCount = (try? c.decodeIfPresent(Int.self, forKey: .totalCount)) ?? -1
        availableCount = (try? c.decodeIfPresent(Int.self, forKey: .availableCount)) ?? -1
        callNo = (try? c.decodeIfPresent(String.self, forKey: .callNo)) ?? ""
        location = (try? c.decodeIfPresent(String.self, forKey: .location)) ?? ""
    }

    /// 是否已经查过馆藏
    var stockChecked: Bool { totalCount >= 0 }
}

// MARK: - 空教室（一天各节的空闲教室）

struct CampusClassroom: Codable, Sendable, Identifiable {
    var name: String = ""
    /// 该教室今天各节是否空闲（index 0..4 对应 1-2/3-4/5-6/7-8/9-10 节）
    var freeSlots: [Bool] = [false, false, false, false, false]

    var id: String { name }

    private enum CodingKeys: String, CodingKey { case name, freeSlots }

    /// 显式声明 memberwise init：一旦写了 init(from:)，Swift 就不再自动合成它，
    /// 而解析代码要用 CampusClassroom(name:freeSlots:) 构造
    init() {}

    init(name: String, freeSlots: [Bool]) {
        self.name = name
        self.freeSlots = freeSlots
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? ""
        freeSlots = (try? c.decodeIfPresent([Bool].self, forKey: .freeSlots))
            ?? [false, false, false, false, false]
    }

    /// 楼栋前缀，用于分组。规则与解析脚本一致：
    /// "7#4-111" → "7#"；"JT1106" → "JT"；"产教融合楼-414" → "产教融合楼"
    var buildingKey: String {
        if let hash = name.firstIndex(of: "#") {
            return String(name[..<name.index(after: hash)])
        }
        if name.hasPrefix("JT") { return "JT" }
        if let dash = name.firstIndex(of: "-") {
            return String(name[..<dash])
        }
        return name
    }
}

// MARK: - 校园会话（token + 过期）

struct CampusSession: Codable, Sendable {
    var accessToken: String = ""
    /// unix 秒；接口给的是 expiresAt
    var expiresAt: Int = 0
    var username: String = ""
    var realName: String = ""
    var college: String = ""
    var major: String = ""
    var className: String = ""
    var studentId: String = ""

    private enum CodingKeys: String, CodingKey {
        case accessToken, expiresAt, username, realName
        case college, major, className, studentId
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        accessToken = (try? c.decodeIfPresent(String.self, forKey: .accessToken)) ?? ""
        expiresAt = (try? c.decodeIfPresent(Int.self, forKey: .expiresAt)) ?? 0
        username = (try? c.decodeIfPresent(String.self, forKey: .username)) ?? ""
        realName = (try? c.decodeIfPresent(String.self, forKey: .realName)) ?? ""
        college = (try? c.decodeIfPresent(String.self, forKey: .college)) ?? ""
        major = (try? c.decodeIfPresent(String.self, forKey: .major)) ?? ""
        className = (try? c.decodeIfPresent(String.self, forKey: .className)) ?? ""
        studentId = (try? c.decodeIfPresent(String.self, forKey: .studentId)) ?? ""
    }

    var isValid: Bool {
        guard !accessToken.isEmpty, expiresAt > 0 else { return false }
        return Date().timeIntervalSince1970 < Double(expiresAt - 300)  // 提前 5 分钟算过期
    }

    /// 头部显示的学籍信息行："信息工程学院 · 软件工程 · 软件24-2"
    var profileLine: String {
        [college, major, className].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}
