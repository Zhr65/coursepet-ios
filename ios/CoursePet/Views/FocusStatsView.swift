// MARK: - 专注统计：折叠卡 + 径向展开详情
//
// 设计动机（用户反馈）：原来「累计专注 / 今日专注 / 专注时长分布」是三张独立卡片
// 纵向平铺，占满半屏却只给三个数字，看不到「什么时候专注了什么」。
// 现在收成一张卡：常态只露今日时长与两个摘要，点击后以「径向展开」的方式
// 铺成一张详情页——中心是总时长，四周是今天每段的起止时刻与时长。
//
// 为什么用 matchedGeometryEffect 而不是普通 sheet：
// 详情要看起来是「从这张卡里长出来的」，而不是「另开一页」。两侧共用一个
// namespace + 同一个 id，SwiftUI 会把卡片的圆角矩形连续插值到详情页的外框，
// 形成一次形变过渡；再叠加 scale/opacity 的分层动画，弱化「页面跳转」感。
import SwiftUI

// MARK: - 入口卡（折叠态）

/// 专注统计入口。常态显示今日总时长；点一下展开成详情。
struct FocusStatsCard: View {
    /// 与详情页共享的形变命名空间（由父视图持有，两侧传入同一个）
    let namespace: Namespace.ID
    let todayMinutes: Int
    let totalMinutes: Int
    let totalCount: Int
    /// 今日各段（用于详情的时间轴）
    let todaySessions: [FocusSession]
    let onExpand: () -> Void

    var body: some View {
        Button(action: onExpand) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("今日专注")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.secondary)
                    Spacer()
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Text(formatHM(todayMinutes))
                    .font(.system(size: 38, weight: .bold, design: .rounded))
                    .foregroundColor(.primary)
                HStack(spacing: 14) {
                    Label("\(todaySessions.count) 段", systemImage: "circle.grid.2x2")
                    Label("累计 \(formatHM(totalMinutes))", systemImage: "clock.arrow.circlepath")
                }
                .font(.caption)
                .foregroundColor(.secondary)
                Label("点开看时间轴", systemImage: "hand.tap")
                    .font(.caption2)
                    .foregroundColor(.indigo.opacity(0.75))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(
                // GlassSurface 是 View 不是 ShapeStyle，不能当 .fill() 的参数；
                // 它自己就按 cornerRadius 画圆角矩形，直接进 background 即可。
                GlassSurface(cornerRadius: 20, cheap: true)
                    .matchedGeometryEffect(id: "focusStatsCard", in: namespace)
            )
        }
        .buttonStyle(.plain)
    }

    private func formatHM(_ minutes: Int) -> String {
        let h = minutes / 60, m = minutes % 60
        if h > 0 && m > 0 { return "\(h)h\(m)m" }
        if h > 0 { return "\(h)h" }
        return "\(m)m"
    }
}

// MARK: - 详情页（展开态）——番茄ToDo 风格数据统计

/// 专注统计详情：区间切换 + 趋势图 + 任务/时段分布 + 明细。
/// 参考番茄ToDo 的数据页：顶部大数字 + 日/周/月/年切换，
/// 中间按日期的柱状趋势图，下面任务分布与时段热力，最后时间轴明细。
struct FocusStatsDetailView: View {
    let namespace: Namespace.ID
    /// 全部专注记录（跨区间统计用）
    let allSessions: [FocusSession]
    /// 今日记录（兼容旧字段）
    let todaySessions: [FocusSession]
    let totalMinutes: Int
    let onCollapse: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var appeared = false
    @State private var range: FocusStatsRange = .week

    private var todayMinutes: Int {
        todaySessions.reduce(0) { $0 + $1.durationSeconds } / 60
    }

    var body: some View {
        ZStack {
            GlassBackdrop().ignoresSafeArea()

            ScrollView {
                VStack(spacing: 18) {
                    heroCard
                    rangePicker
                    trendCard
                    taskDistributionCard
                    timeOfDayCard
                    timelineCard
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 40)
            }
        }
        .navigationTitle("专注统计")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button("收起") { onCollapse() }
            }
        }
        .onAppear {
            withAnimation(.spring(response: 0.55, dampingFraction: 0.78)) { appeared = true }
        }
    }

    // MARK: 顶部大数字

    private var heroCard: some View {
        let (minutes, count, avg) = rangeSummary
        return VStack(spacing: 8) {
            HStack {
                Text(rangeLabel(range) + "专注")
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.secondary)
                Spacer()
                Image(systemName: "chart.bar.xaxis")
                    .foregroundColor(.indigo.opacity(0.7))
            }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(formatHM(minutes))
                    .font(.system(size: 40, weight: .bold, design: .rounded))
                    .foregroundColor(.primary)
                    .matchedGeometryEffect(id: "focusStatsCard", in: namespace)
                Text("· \(count) 段")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text("日均 \(formatHM(avg))")
                .font(.caption2)
                .foregroundColor(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(16)
        .background(GlassSurface(cornerRadius: 18, cheap: true))
        .opacity(appeared ? 1 : 0)
        .offset(y: appeared ? 0 : -12)
    }

    // MARK: 区间切换

    private var rangePicker: some View {
        HStack(spacing: 0) {
            ForEach(FocusStatsRange.allCases, id: \.self) { r in
                Button {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { range = r }
                } label: {
                    Text(r.rawValue)
                        .font(.subheadline.weight(range == r ? .bold : .medium))
                        .foregroundColor(range == r ? .white : .secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(range == r ? Color.indigo : Color.clear)
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .background(GlassSurface(cornerRadius: 14, cheap: true))
    }

    // MARK: 趋势柱状图

    private var trendCard: some View {
        let bars = trendBars
        let peak = bars.map { $0.minutes }.max() ?? 1
        return VStack(alignment: .leading, spacing: 12) {
            Text("专注趋势")
                .font(.subheadline.weight(.semibold))
                .foregroundColor(.secondary)
            if bars.isEmpty {
                Text("该区间还没有专注记录")
                    .font(.caption).foregroundColor(.secondary)
                    .frame(maxWidth: .infinity).padding(.vertical, 20)
            } else {
                HStack(alignment: .bottom, spacing: 4) {
                    ForEach(bars) { bar in
                        VStack(spacing: 4) {
                            ZStack(alignment: .bottom) {
                                RoundedRectangle(cornerRadius: 4)
                                    .fill(Color.secondary.opacity(0.12))
                                    .frame(height: 90)
                                RoundedRectangle(cornerRadius: 4)
                                    .fill(LinearGradient(colors: [.indigo, .purple],
                                                         startPoint: .bottom, endPoint: .top))
                                    .frame(height: peak > 0 ? max(3, 90 * CGFloat(bar.minutes) / CGFloat(peak)) : 3)
                            }
                            Text(bar.label)
                                .font(.system(size: 8))
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
                .frame(height: 120)
            }
        }
        .padding(16)
        .background(GlassSurface(cornerRadius: 18, cheap: true))
    }

    // MARK: 任务分布

    private var taskDistributionCard: some View {
        let grouped = groupByTask(in: rangeSessions)
        let total = grouped.reduce(0) { $0 + $1.minutes }
        return VStack(alignment: .leading, spacing: 12) {
            Text("任务分布")
                .font(.subheadline.weight(.semibold))
                .foregroundColor(.secondary)
            if grouped.isEmpty {
                Text("暂无数据")
                    .font(.caption).foregroundColor(.secondary)
                    .frame(maxWidth: .infinity).padding(.vertical, 16)
            } else {
                // 堆叠条
                GeometryReader { geo in
                    HStack(spacing: 2) {
                        ForEach(grouped, id: \.name) { item in
                            if total > 0 {
                                FocusPalette.colors(item.colorIndex).0
                                    .frame(width: max(2, geo.size.width * CGFloat(item.minutes) / CGFloat(total)))
                            }
                        }
                    }
                    .frame(height: 12)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                }
                .frame(height: 12)
                ForEach(grouped, id: \.name) { item in
                    HStack(spacing: 8) {
                        Circle().fill(FocusPalette.colors(item.colorIndex).0).frame(width: 9, height: 9)
                        Text(item.name).font(.caption)
                        Spacer()
                        Text("\(item.count) 段")
                            .font(.caption2).foregroundColor(.secondary)
                        Text(formatHM(item.minutes))
                            .font(.caption.weight(.medium))
                            .frame(width: 56, alignment: .trailing)
                    }
                }
            }
        }
        .padding(16)
        .background(GlassSurface(cornerRadius: 18, cheap: true))
    }

    // MARK: 时段分布（热力）

    private var timeOfDayCard: some View {
        let slots = timeOfDaySlots
        let peak = slots.map { $0.minutes }.max() ?? 1
        return VStack(alignment: .leading, spacing: 10) {
            Text("专注时段")
                .font(.subheadline.weight(.semibold))
                .foregroundColor(.secondary)
            HStack(alignment: .bottom, spacing: 3) {
                ForEach(slots) { slot in
                    VStack(spacing: 3) {
                        RoundedRectangle(cornerRadius: 3)
                            .fill(Color.indigo.opacity(peak > 0 ? 0.25 + 0.75 * Double(slot.minutes) / Double(peak) : 0.15))
                            .frame(height: 44)
                        Text(slot.label)
                            .font(.system(size: 7))
                            .foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            Text("按开始时间统计（0 点 / 6 点 / 12 点 / 18 点 …）")
                .font(.caption2).foregroundColor(.secondary)
        }
        .padding(16)
        .background(GlassSurface(cornerRadius: 18, cheap: true))
    }

    // MARK: 时间轴明细

    private var timelineCard: some View {
        let items = Array(rangeSessions.sorted { $0.start > $1.start }.prefix(20))
        return VStack(alignment: .leading, spacing: 12) {
            Text("最近专注")
                .font(.subheadline.weight(.semibold))
                .foregroundColor(.secondary)
            if items.isEmpty {
                Text("暂无记录")
                    .font(.caption).foregroundColor(.secondary)
                    .frame(maxWidth: .infinity).padding(.vertical, 16)
            } else {
                ForEach(items, id: \.id) { session in
                    HStack(alignment: .top, spacing: 10) {
                        VStack(alignment: .trailing, spacing: 1) {
                            Text(timeText(session.start)).font(.system(size: 12, weight: .medium, design: .rounded))
                            Text(timeText(endDate(session))).font(.system(size: 10, design: .rounded)).foregroundColor(.secondary)
                        }.frame(width: 42, alignment: .trailing)
                        Circle().fill(FocusPalette.colors(session.colorIndex).0).frame(width: 8, height: 8).padding(.top, 4)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(session.taskName).font(.subheadline)
                            Text("专注 \(formatHM(session.durationSeconds / 60))\(session.completed ? "" : " · 中途结束")")
                                .font(.caption2).foregroundColor(session.completed ? .secondary : .orange)
                        }
                        Spacer()
                    }
                }
            }
        }
        .padding(16)
        .background(GlassSurface(cornerRadius: 18, cheap: true))
    }

    // MARK: - 统计口径

    private var rangeSessions: [FocusSession] {
        let cal = Calendar.current
        let now = Date()
        switch range {
        case .day:
            return allSessions.filter { cal.isDate($0.start, inSameDayAs: now) }
        case .week:
            guard let start = cal.dateInterval(of: .weekOfYear, for: now)?.start else { return allSessions }
            return allSessions.filter { $0.start >= start }
        case .month:
            guard let start = cal.dateInterval(of: .month, for: now)?.start else { return allSessions }
            return allSessions.filter { $0.start >= start }
        case .year:
            guard let start = cal.dateInterval(of: .year, for: now)?.start else { return allSessions }
            return allSessions.filter { $0.start >= start }
        }
    }

    private var rangeSummary: (minutes: Int, count: Int, avg: Int) {
        let sessions = rangeSessions
        guard !sessions.isEmpty else { return (0, 0, 0) }
        let secs = sessions.reduce(0) { $0 + $1.durationSeconds }
        let minutes = secs / 60
        let cal = Calendar.current
        let days: Int
        switch range {
        case .day: days = 1
        case .week: days = 7
        case .month: days = 30
        case .year: days = 365
        }
        return (minutes, sessions.count, minutes / max(1, days))
    }

    private struct TrendBar: Identifiable { let id = UUID(); let label: String; let minutes: Int }

    private var trendBars: [TrendBar] {
        let cal = Calendar.current
        let sessions = rangeSessions
        switch range {
        case .day:
            // 今天按小时（每 2 小时一格）
            var buckets = Array(repeating: 0, count: 12)
            for s in sessions {
                let h = cal.component(.hour, from: s.start)
                buckets[h / 2] += s.durationSeconds / 60
            }
            return buckets.enumerated().map { TrendBar(label: "\($0.offset*2)", minutes: $0.element) }
        case .week:
            var buckets = Array(repeating: 0, count: 7)
            let weekdays = ["一","二","三","四","五","六","日"]
            for s in sessions {
                let w = cal.component(.weekday, from: s.start) // 1=周日
                let idx = (w + 5) % 7 // 周一=0
                buckets[idx] += s.durationSeconds / 60
            }
            return buckets.enumerated().map { TrendBar(label: weekdays[$0.offset], minutes: $0.element) }
        case .month:
            var buckets: [Int: Int] = [:]
            for s in sessions {
                let d = cal.component(.day, from: s.start)
                buckets[d, default: 0] += s.durationSeconds / 60
            }
            return buckets.keys.sorted().map { TrendBar(label: "\($0)", minutes: buckets[$0] ?? 0) }
        case .year:
            var buckets = Array(repeating: 0, count: 12)
            for s in sessions {
                let m = cal.component(.month, from: s.start)
                buckets[m - 1] += s.durationSeconds / 60
            }
            return buckets.enumerated().map { TrendBar(label: "\($0.offset+1)月", minutes: $0.element) }
        }
    }

    private struct Slot: Identifiable { let id = UUID(); let label: String; let minutes: Int }

    private var timeOfDaySlots: [Slot] {
        let cal = Calendar.current
        var buckets = Array(repeating: 0, count: 12) // 每 2 小时
        for s in rangeSessions {
            let h = cal.component(.hour, from: s.start)
            buckets[h / 2] += s.durationSeconds / 60
        }
        return buckets.enumerated().map { Slot(label: "\($0.offset*2)", minutes: $0.element) }
    }

    private func groupByTask(in sessions: [FocusSession]) -> [(name: String, colorIndex: Int, minutes: Int, count: Int)] {
        var map: [String: (colorIndex: Int, seconds: Int, count: Int)] = [:]
        for s in sessions {
            var cur = map[s.taskName] ?? (s.colorIndex, 0, 0)
            cur.seconds += s.durationSeconds
            cur.count += 1
            map[s.taskName] = cur
        }
        return map.map { (name: $0.key, colorIndex: $0.value.colorIndex,
                          minutes: $0.value.seconds / 60, count: $0.value.count) }
            .sorted { $0.minutes > $1.minutes }
    }

    private func rangeLabel(_ r: FocusStatsRange) -> String {
        switch r {
        case .day: return "今日"
        case .week: return "本周"
        case .month: return "本月"
        case .year: return "今年"
        }
    }

    private func endDate(_ session: FocusSession) -> Date {
        session.start.addingTimeInterval(Double(session.durationSeconds))
    }
    private func timeText(_ date: Date) -> String {
        let f = DateFormatter(); f.dateFormat = "HH:mm"; return f.string(from: date)
    }
    private func formatHM(_ minutes: Int) -> String {
        let h = minutes / 60, m = minutes % 60
        if h > 0 && m > 0 { return "\(h)h\(m)m" }
        if h > 0 { return "\(h)h" }
        return "\(m)m"
    }
}
