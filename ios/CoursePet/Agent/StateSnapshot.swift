// MARK: - 当前状态快照（注入 system prompt）
// 解决的问题：Agent 只有"现在几点、第几周"这样的空上下文，任何关于用户的问题都得先调工具。
// 结果就是——它永远像第一次见面，主动性无从谈起（不知道该不该提醒、不知道你现在有多忙）。
//
// 做法：每轮对话前把课表/作业/账本/快递/记忆压成一段 400~700 字的纯文本塞进 system prompt。
// 硬约束：
//   1. 只用真实数据，缺什么就整条省略（绝不写"暂无"占位，模型会把占位当成事实）
//   2. 有硬上限（MAX_CHARS），数据多时按"最要紧"排序截断，不能把 token 预算吃光
//   3. 纯计算、零网络、零 IO（DataManager 内存镜像），每轮调用开销可忽略
import Foundation

enum StateSnapshot {

    /// 快照字数上限。system prompt 加上记忆注入后整包要控制在 ~3k token 内，
    /// 否则免费档 TPM 一撞墙，工具轮次直接被掐断（表现为"它突然不说话了"）
    private static let maxChars = 900

    /// 生成快照文本；无任何数据时返回空串（调用方整段省略）
    static func text(dataManager dm: DataManager, now: Date = Date()) -> String {
        var lines: [String] = []

        // ── 时间与周次（已有，但从 prompt 挪进来统一口径，避免两处不一致）
        if let week = WeekMath.currentWeekNumber(startDateStr: dm.semesterStartDate) {
            let parity = WeekMath.weekParity(of: week) == .single ? "单周" : "双周"
            lines.append("· 学期第 \(week) 周（\(parity)）")
        }

        // ── 今天的课
        if let schedule = todayCoursesText(dm: dm, now: now) {
            lines.append("· \(schedule)")
        }

        // ── 未完成作业（按 DDL 升序，最多 5 条）
        let pending = dm.homeworks.filter { !$0.isDone }
            .sorted { ($0.dueDate ?? .distantFuture) < ($1.dueDate ?? .distantFuture) }
        if !pending.isEmpty {
            let items = pending.prefix(5).map { hw -> String in
                let due = hw.dueDate.map { "（\(shortDate($0)) 截止）" } ?? ""
                let course = hw.courseName.flatMap { $0.isEmpty ? nil : $0 } ?? ""
                return course.isEmpty ? "\(hw.title)\(due)" : "\(hw.title)/\(course)\(due)"
            }
            var line = "· 未完成作业 \(pending.count) 个：\(items.joined(separator: "；"))"
            if pending.count > 5 { line += " 等" }
            lines.append(line)
        }

        // ── 本月支出（只在有记录时出现）
        if let ledger = monthLedgerText(dm: dm, now: now) {
            lines.append("· \(ledger)")
        }

        // ── 未取快递（pickedAt == nil 才是待取；旧数据没有独立的 isPicked 字段）
        let parcels = dm.parcels.filter { $0.pickedAt == nil }
        if !parcels.isEmpty {
            let brief = parcels.prefix(3).map { "\($0.station) \($0.code)" }.joined(separator: "、")
            lines.append("· 待取快递 \(parcels.count) 个：\(brief)")
        }

        guard !lines.isEmpty else { return "" }

        var body = lines.joined(separator: "\n")
        if body.count > maxChars {
            // 按行截断而不是按字符硬切：半句话比没有更糟（模型会补全出不存在的课）
            var kept: [String] = []
            var total = 0
            for line in lines {
                if total + line.count > maxChars { break }
                kept.append(line)
                total += line.count + 1
            }
            body = kept.joined(separator: "\n")
        }

        return """

        ## 当前状态（App 里刚读到的真实数据，可以直接引用，不用再说"我去查一下"）
        \(body)
        以上只是概览，需要细节（某天的完整课表、某笔账、某个作业的要求）时再调工具查。

        """
    }

    // MARK: - 计算片段

    /// 今天剩余的课；全上完 / 没课返回 nil（不写"今天没课"占位，省 token 也避免模型拿它当结论）
    private static func todayCoursesText(dm: DataManager, now: Date) -> String? {
        guard let week = WeekMath.currentWeekNumber(startDateStr: dm.semesterStartDate) else { return nil }
        let cal = Calendar.current
        let dow = cal.component(.weekday, from: now)
        let dayOfWeek = dow == 1 ? 7 : dow - 1
        let todays = ScheduleHelpers.courses(forWeek: week, courses: dm.courses)
            .filter { $0.dayOfWeek == dayOfWeek }
            .sorted { (ScheduleHelpers.timeToMinutes($0.startTime) ?? 0) < (ScheduleHelpers.timeToMinutes($1.startTime) ?? 0) }
        guard !todays.isEmpty else { return nil }

        let minutesNow = cal.component(.hour, from: now) * 60 + cal.component(.minute, from: now)
        let upcoming = todays.filter { (ScheduleHelpers.timeToMinutes($0.startTime) ?? 0) >= minutesNow }
        if upcoming.isEmpty {
            return "今天的课都上完了（共 \(todays.count) 节）"
        }
        let brief = upcoming.prefix(3).map { c in
            let loc = c.location.isEmpty ? "" : "(\(c.location))"
            return "\(c.startTime)《\(c.name)》\(loc)"
        }.joined(separator: "、")
        return "今天还有 \(upcoming.count) 节课：\(brief)"
    }

    /// 本月支出汇总；本月无记录返回 nil
    private static func monthLedgerText(dm: DataManager, now: Date) -> String? {
        let cal = Calendar.current
        let month = cal.component(.month, from: now)
        let year = cal.component(.year, from: now)
        let thisMonth = dm.ledgerEntries.filter {
            let c = cal.dateComponents([.year, .month], from: $0.date)
            return c.year == year && c.month == month
        }
        guard !thisMonth.isEmpty else { return nil }
        let total = thisMonth.reduce(0) { $0 + $1.amount }
        // 只列前两类，避免分类多时把快照撑爆
        var byCat: [String: Double] = [:]
        for e in thisMonth { byCat[e.category, default: 0] += e.amount }
        let top = byCat.sorted { $0.value > $1.value }.prefix(2)
            .map { "\($0.key) \(yuan($0.value))" }.joined(separator: " / ")
        return "本月支出 \(yuan(total))（\(top)）"
    }

    // MARK: - 格式化

    private static func yuan(_ v: Double) -> String {
        v == v.rounded() ? "¥\(Int(v))" : String(format: "¥%.1f", v)
    }

    /// "周五 23:59" / "11-30 08:00"（7 天内用星期，远的用日期，省字又不歧义）
    private static func shortDate(_ d: Date) -> String {
        let cal = Calendar.current
        let days = cal.dateComponents([.day], from: cal.startOfDay(for: Date()), to: cal.startOfDay(for: d)).day ?? 999
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = (days >= 0 && days <= 6) ? "EEE HH:mm" : "M-d HH:mm"
        return f.string(from: d)
    }
}
