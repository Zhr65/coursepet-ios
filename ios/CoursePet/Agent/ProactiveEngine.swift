// MARK: - 主动性引擎（"它自己会想事"的第一层）
// 与 PetEventNudger 的分工：
//   PetEventNudger = 事件驱动（数据刚变了 → 立刻说一句）
//   ProactiveEngine = 状态驱动（打开 App 时看一眼你现在什么处境 → 挑一件最该说的）
//
// 旧实现的问题：所有主动消息的触发条件都是"用户当初说过一句'每周一提醒我'"。
// 系统自己不发起，所以用起来像"我说什么它干什么"的工具，不像有个室友。
//
// 四个硬约束（缺一个就会变成骚扰软件）：
//   1. 夜间静音（23:00–07:00 一句话都不说）
//   2. 同一信号每天只提一次（不然每次回前台都念一遍）
//   3. 每天最多 2 条（事件型另有 6 条预算，两者独立计）
//   4. 算不出具体内容就不说 —— "为了显主动而硬找话说"是最招人烦的实现
import Foundation

@MainActor
enum ProactiveEngine {

    /// 决策信号：每个 case 都必须带出**具体内容**（作业名、小时数、条数），
    /// 只有"有 3 个作业"这种能落到实处的才配开口
    enum Signal {
        case ddlDueSoon(titles: [String], hoursLeft: Int)
        case homeworkPile(count: Int, oldestDays: Int)
        case freeDayWithBacklog(pending: Int)

        var key: String {
            switch self {
            case .ddlDueSoon:        return "ddlSoon"
            case .homeworkPile:      return "pile"
            case .freeDayWithBacklog: return "freeDay"
            }
        }
    }

    /// 每天最多主动说几句
    private static let dailyLimit = 2
    /// 静音时段：这个点弹通知只会被划掉，还伤信任
    private static let quietStart = 23
    private static let quietEnd = 7

    // MARK: - 入口（App 进入前台时调用；纯本地计算，零网络开销）

    static func check(dataManager dm: DataManager) async {
        guard PetEventNudger.isEnabled else { return }
        let now = Date()
        let hour = Calendar.current.component(.hour, from: now)
        if hour >= quietStart || hour < quietEnd { return }

        let ud = StorageLocation.defaults
        let day = dayId(now)
        guard ud.integer(forKey: "proactive.count.\(day)") < dailyLimit else { return }
        guard let signal = pickSignal(dm: dm, now: now) else { return }

        // 同一信号每天只提一次
        let seenKey = "proactive.seen.\(signal.key).\(day)"
        guard !ud.bool(forKey: seenKey) else { return }
        ud.set(true, forKey: seenKey)
        ud.set(ud.integer(forKey: "proactive.count.\(day)") + 1, forKey: "proactive.count.\(day)")

        // 模板永远先备好：没配 Key / LLM 挂了也得有话说
        let fallback = template(signal)
        let spoken = await AgentQuickLLM.ask(system: systemPrompt, user: contextText(signal, dm: dm)) ?? fallback
        PetEventNudger.announce(title: "🐺 \(dm.petName)", body: spoken)
    }

    // MARK: - 信号抽取（优先级从高到低，命中第一个就走）

    private static func pickSignal(dm: DataManager, now: Date) -> Signal? {
        let pending = dm.homeworks.filter { !$0.isDone }

        // 1) 24 小时内截止：最要紧，先说这个
        let soon = pending.compactMap { hw -> (title: String, due: Date)? in
            guard let due = hw.dueDate, due > now, due.timeIntervalSince(now) <= 24 * 3600 else { return nil }
            return (hw.title, due)
        }.sorted { $0.due < $1.due }
        if let first = soon.first {
            let hours = max(1, Int(first.due.timeIntervalSince(now) / 3600))
            return .ddlDueSoon(titles: soon.prefix(3).map { $0.title }, hoursLeft: hours)
        }

        // 2) 积压：5 个以上且最老的放了 7 天以上（说明不是在忙，是在拖）
        if pending.count >= 5 {
            let oldest = pending.map { $0.createdAt }.min() ?? now
            let days = Int(now.timeIntervalSince(oldest) / 86_400)
            if days >= 7 { return .homeworkPile(count: pending.count, oldestDays: days) }
        }

        // 3) 今天没课 + 有作业：给个"今天可以清两件"的建议
        if !pending.isEmpty, isFreeDay(dm: dm, now: now) {
            return .freeDayWithBacklog(pending: pending.count)
        }

        return nil
    }

    /// 今天有没有课（周次算不出来时保守返回 false，宁可不说）
    private static func isFreeDay(dm: DataManager, now: Date) -> Bool {
        guard let week = WeekMath.currentWeekNumber(startDateStr: dm.semesterStartDate) else { return false }
        let dow = Calendar.current.component(.weekday, from: now)
        let dayOfWeek = dow == 1 ? 7 : dow - 1
        return !ScheduleHelpers.courses(forWeek: week, courses: dm.courses)
            .contains { $0.dayOfWeek == dayOfWeek }
    }

    // MARK: - 文案

    /// LLM 不可用时的保底（信息量优先，不寒暄）
    private static func template(_ s: Signal) -> String {
        switch s {
        case let .ddlDueSoon(titles, hours):
            let first = titles.first ?? "作业"
            var text = "《\(first)》还有 \(hours) 小时到点"
            if titles.count > 1 { text += "，另外 \(titles.count - 1) 个也快了" }
            return text + "。"
        case let .homeworkPile(count, days):
            return "手里压着 \(count) 个作业，最老的那个放了 \(days) 天，今天挑一个先清掉？"
        case let .freeDayWithBacklog(pending):
            return "今天没课，趁空把剩下的 \(pending) 个作业挪一挪？"
        }
    }

    /// 交给 LLM 的上下文：信号本身 + 环境（时间/课/记忆摘要），让它说得像个知道你近况的人
    private static func contextText(_ s: Signal, dm: DataManager) -> String {
        var parts: [String] = []
        switch s {
        case let .ddlDueSoon(titles, hours):
            parts.append("事件：\(hours) 小时内要截止的作业有 \(titles.count) 个，最近的是《\(titles.first ?? "")》")
        case let .homeworkPile(count, days):
            parts.append("事件：未完成作业 \(count) 个，最老的已经放了 \(days) 天")
        case let .freeDayWithBacklog(pending):
            parts.append("事件：今天没课，手里还有 \(pending) 个作业没做")
        }
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "EEEE HH:mm"
        parts.append("现在：\(f.string(from: Date()))")
        if let week = WeekMath.currentWeekNumber(startDateStr: dm.semesterStartDate) {
            parts.append("学期第 \(week) 周")
        }
        let summary = AgentMemoryStore.lastConversationSummary
        if !summary.isEmpty { parts.append("上次聊到：\(summary)") }
        return parts.joined(separator: "\n")
    }

    private static let systemPrompt = """
    你是用户的宠物管家，现在主动找他说一句话（他刚打开 App）。
    要求：一句话，不超过 40 字，口语，像朋友发微信；必须说到具体的事（作业名/小时数/条数）；
    可以有一点调侃，但别贫、别教育人、别用"建议你""要加油"这种话。禁止 markdown、禁止列表、禁止换行。
    """

    private static func dayId(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd"
        return f.string(from: date)
    }
}
