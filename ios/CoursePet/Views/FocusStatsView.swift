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
                    .contentTransition(.numericText())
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
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(GlassSurface(cornerRadius: 20, cheap: true))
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

// MARK: - 详情页（展开态）

/// 专注统计详情：径向展开的时间轴。
///
/// 视觉结构（由内向外）：
///   ① 中心圆 —— 今日总时长，配一圈进度环（相对 8 小时目标，纯粹是视觉锚点）
///   ② 放射线 —— 每段专注一条，角度按当日时间分布（0:00 在正上，顺时针）
///   ③ 时间轴列表 —— 每段：开始时刻 · 时长 · 任务名
struct FocusStatsDetailView: View {
    let namespace: Namespace.ID
    let todaySessions: [FocusSession]
    let totalMinutes: Int
    let onCollapse: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var appeared = false

    private var todayMinutes: Int {
        todaySessions.reduce(0) { $0 + $1.durationSeconds } / 60
    }

    var body: some View {
        ZStack {
            GlassBackdrop().ignoresSafeArea()

            ScrollView {
                VStack(spacing: 22) {
                    radialHero
                    breakdownSection
                    todayTimeline
                }
                .padding(.horizontal, 20)
                .padding(.top, 12)
                .padding(.bottom, 40)
            }
        }
        .navigationTitle("专注统计")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button("收起") {
                    onCollapse()
                }
            }
        }
        .onAppear {
            withAnimation(.spring(response: 0.55, dampingFraction: 0.78)) {
                appeared = true
            }
        }
    }

    // MARK: ① 中心圆 + ② 放射线

    /// 径向英雄区：中心写总时长，外圈画每段的放射线。
    /// 放射线是本页唯一的「会动的装饰」——展开时从 0 扫到全长，
    /// 长短对应时长、颜色对应任务，一眼看出「今天几段、哪几段最长」。
    private var radialHero: some View {
        ZStack {
            // 背景环：8 小时目标刻度，纯视觉参照
            Circle()
                .stroke(Color.secondary.opacity(0.12), lineWidth: 1)
                .frame(width: 250, height: 250)

            Circle()
                .stroke(Color.secondary.opacity(0.08), lineWidth: 1)
                .frame(width: 170, height: 170)

            // 放射线
            ForEach(Array(todaySessions.enumerated()), id: \.element.id) { index, session in
                radialSpoke(session: session, index: index, total: todaySessions.count)
            }

            // 中心卡片（与折叠卡共用 namespace，形成形变过渡）
            VStack(spacing: 4) {
                Text("今日")
                    .font(.caption)
                    .foregroundColor(.secondary)
                Text(formatHM(todayMinutes))
                    .font(.system(size: 30, weight: .bold, design: .rounded))
                    .foregroundColor(.primary)
                Text("\(todaySessions.count) 段")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
            .frame(width: 120, height: 120)
            .background(
                Circle()
                    .fill(.ultraThinMaterial)
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.28), lineWidth: 1))
                    .matchedGeometryEffect(id: "focusStatsCard", in: namespace)
            )
        }
        .frame(height: 280)
    }

    /// 单条放射线：角度按「当天时间轴」分布，长度按时长。
    ///
    /// 角度取 start 在 6:00–24:00 之间的比例 × 360°，这样一天的专注在圆环上
    /// 就是一条从早到晚的弧，而不是按序号均分（均分会丢掉「几点开始」的信息）。
    private func radialSpoke(session: FocusSession, index: Int, total: Int) -> some View {
        let calendar = Calendar.current
        let hour = calendar.component(.hour, from: session.start)
        let minute = calendar.component(.minute, from: session.start)
        // 0 点对齐正上方，一天 24 小时铺满 360°
        let dayFraction = (Double(hour) + Double(minute) / 60) / 24.0
        let angle = Angle.degrees(dayFraction * 360 - 90)

        // 时长映射到长度：15 分钟 → 20pt，4 小时 → 95pt（封顶）
        let minutes = Double(session.durationSeconds) / 60
        let length = min(95, 20 + minutes * 0.45)
        let color = FocusPalette.colors(session.colorIndex).0

        return Capsule()
            .fill(
                LinearGradient(colors: [color.opacity(0.95), color.opacity(0.35)],
                               startPoint: .top, endPoint: .bottom)
            )
            .frame(width: 5, height: appeared ? length : 0)
            .offset(y: -(62 + length / 2))
            .rotationEffect(angle)
            .animation(
                .spring(response: 0.6, dampingFraction: 0.72)
                    .delay(Double(index) * 0.06),
                value: appeared
            )
    }

    // MARK: ③ 分段明细

    private var breakdownSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("按任务")
                .font(.subheadline.weight(.semibold))
                .foregroundColor(.secondary)

            let grouped = groupByTask()
            if grouped.isEmpty {
                Text("今天还没有专注记录")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
            } else {
                ForEach(grouped, id: \.name) { item in
                    HStack(spacing: 10) {
                        Circle()
                            .fill(FocusPalette.colors(item.colorIndex).0)
                            .frame(width: 10, height: 10)
                        Text(item.name).font(.subheadline)
                        Spacer()
                        Text("\(item.count) 段")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                        Text(formatHM(item.minutes))
                            .font(.subheadline.weight(.medium))
                            .foregroundColor(.primary)
                            .frame(width: 68, alignment: .trailing)
                    }
                    // 占比条
                    GeometryReader { geo in
                        let ratio = todayMinutes > 0 ? Double(item.minutes) / Double(todayMinutes) : 0
                        RoundedRectangle(cornerRadius: 3)
                            .fill(FocusPalette.colors(item.colorIndex).0.opacity(0.75))
                            .frame(width: max(2, geo.size.width * ratio), height: 4)
                    }
                    .frame(height: 4)
                }
            }
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous)
            .fill(GlassSurface(cornerRadius: 18, cheap: true)))
    }

    private var todayTimeline: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("今天的时间轴")
                .font(.subheadline.weight(.semibold))
                .foregroundColor(.secondary)

            if todaySessions.isEmpty {
                Text("今天还没有专注记录")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
            } else {
                ForEach(sortedSessions, id: \.id) { session in
                    HStack(alignment: .top, spacing: 12) {
                        // 时间列
                        VStack(alignment: .trailing, spacing: 1) {
                            Text(timeText(session.start))
                                .font(.system(size: 13, weight: .medium, design: .rounded))
                            Text(timeText(endDate(session)))
                                .font(.system(size: 11, design: .rounded))
                                .foregroundColor(.secondary)
                        }
                        .frame(width: 48, alignment: .trailing)

                        // 竖线 + 圆点
                        VStack(spacing: 0) {
                            Circle()
                                .fill(FocusPalette.colors(session.colorIndex).0)
                                .frame(width: 8, height: 8)
                                .padding(.top, 5)
                            Rectangle()
                                .fill(Color.secondary.opacity(0.18))
                                .frame(width: 1)
                        }
                        .frame(width: 8)

                        // 内容
                        VStack(alignment: .leading, spacing: 2) {
                            Text(session.taskName)
                                .font(.subheadline)
                            HStack(spacing: 6) {
                                Text("专注 \(formatHM(session.durationSeconds / 60))")
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                                if !session.completed {
                                    Text("中途结束")
                                        .font(.caption2)
                                        .foregroundColor(.orange)
                                }
                            }
                        }
                        Spacer()
                    }
                    .padding(.bottom, 4)
                }
            }
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous)
            .fill(GlassSurface(cornerRadius: 18, cheap: true)))
    }

    // MARK: 工具

    private var sortedSessions: [FocusSession] {
        todaySessions.sorted { $0.start < $1.start }
    }

    private func endDate(_ session: FocusSession) -> Date {
        session.start.addingTimeInterval(Double(session.durationSeconds))
    }

    private func timeText(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f.string(from: date)
    }

    private func groupByTask() -> [(name: String, colorIndex: Int, minutes: Int, count: Int)] {
        var map: [String: (colorIndex: Int, seconds: Int, count: Int)] = [:]
        for s in todaySessions {
            var cur = map[s.taskName] ?? (s.colorIndex, 0, 0)
            cur.seconds += s.durationSeconds
            cur.count += 1
            map[s.taskName] = cur
        }
        return map.map { (name: $0.key, colorIndex: $0.value.colorIndex,
                          minutes: $0.value.seconds / 60, count: $0.value.count) }
            .sorted { $0.minutes > $1.minutes }
    }

    private func formatHM(_ minutes: Int) -> String {
        let h = minutes / 60, m = minutes % 60
        if h > 0 && m > 0 { return "\(h)h\(m)m" }
        if h > 0 { return "\(h)h" }
        return "\(m)m"
    }
}
