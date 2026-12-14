// MARK: - 空教室查询
//
// 数据来自教务 jw.xjit.edu.cn 的 kbxx_classroom_ifr。
// 两个容易踩的坑，都写在这里避免后人重犯：
//
//  1. 返回的是「教室 × 7天×5节」的矩阵，但**只填充你查的那一天**的列，
//     其它列全空。早期脚本查周四却按周二读，得出"221 间全空"的荒谬结论。
//     所以这里严格按天查、按天解析。
//
//  2. 会话失效时页面 URL 不变、内容变成登录页。必须检测内容里有没有
//     表单字段（xnxqh/kbxx_classroom），不能只看状态码。
import SwiftUI

struct ClassroomSearchView: View {
    @ObservedObject private var store = CampusStore.shared
    @Environment(\.dismiss) private var dismiss

    /// 选中节次 0..4 = 1-2/3-4/5-6/7-8/9-10
    @State private var slot: Int = 0
    /// 选中的楼栋过滤（空 = 全部）
    @State private var building: String = ""
    @State private var loading = false
    @State private var queryDate = Date()

    private static let slotLabels = ["1-2节", "3-4节", "5-6节", "7-8节", "9-10节"]

    var body: some View {
        NavigationStack {
            ZStack {
                GlassBackdrop().ignoresSafeArea()

                VStack(spacing: 0) {
                    header
                    if loading {
                        Spacer()
                        ProgressView("正在查教务…")
                            .font(.caption)
                        Spacer()
                    } else if store.classrooms.isEmpty {
                        emptyView
                    } else {
                        listView
                    }
                }
            }
            .navigationTitle("空教室")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        Task { await reload() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(loading)
                }
            }
            .task { await reload() }
        }
    }

    // MARK: 顶部筛选

    private var header: some View {
        VStack(spacing: 10) {
            // 节次分段
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(0..<5, id: \.self) { i in
                        let count = store.freeClassrooms(slot: i).count
                        Button {
                            slot = i
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        } label: {
                            VStack(spacing: 2) {
                                Text(Self.slotLabels[i])
                                    .font(.caption.weight(.medium))
                                Text("\(count)")
                                    .font(.system(size: 15, weight: .bold, design: .rounded))
                            }
                            .frame(width: 62)
                            .padding(.vertical, 8)
                            .background(
                                // 选中态是纯色、未选中是玻璃板：两者类型不同（Color vs View），
                                // 三元表达式拼不起来，改成 ZStack 叠放 + 不透明度切换。
                                ZStack {
                                    GlassSurface(cornerRadius: 12, cheap: true)
                                        .opacity(slot == i ? 0 : 1)
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .fill(Color.indigo.opacity(0.14))
                                        .opacity(slot == i ? 1 : 0)
                                }
                            )
                            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(slot == i ? Color.indigo : Color.clear, lineWidth: 1.5))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 14)
            }

            // 楼栋过滤
            if !buildings.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        filterChip("全部", active: building.isEmpty) { building = "" }
                        ForEach(buildings, id: \.self) { b in
                            filterChip(b, active: building == b) { building = b }
                        }
                    }
                    .padding(.horizontal, 14)
                }
            }
        }
        .padding(.vertical, 8)
    }

    private func filterChip(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption2.weight(.medium))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Capsule().fill(active ? Color.indigo.opacity(0.16)
                                             : Color.secondary.opacity(0.10)))
                .foregroundColor(active ? .indigo : .secondary)
        }
        .buttonStyle(.plain)
    }

    // MARK: 列表

    private var listView: some View {
        let free = filteredFree
        return ScrollView {
            LazyVStack(spacing: 8) {
                HStack(spacing: 6) {
                    Text("\(Self.slotLabels[slot]) 空闲")
                        .font(.caption.weight(.semibold))
                        .foregroundColor(.secondary)
                    Text("\(free.count) 间")
                        .font(.caption)
                        .foregroundColor(.indigo)
                    Spacer()
                }
                .padding(.horizontal, 4)

                ForEach(free) { room in
                    GlassCard(cornerRadius: 12, padding: 12) {
                        HStack(spacing: 10) {
                            Text(room.buildingKey)
                                .font(.system(size: 10, weight: .bold))
                                .foregroundColor(.indigo)
                                .frame(width: 42, height: 26)
                                .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(Color.indigo.opacity(0.12)))
                            Text(room.name)
                                .font(.subheadline)
                                .lineLimit(1)
                            Spacer()
                            // 全天都空的加个标记，找长期自习位置有用
                            if room.freeSlots.allSatisfy({ $0 }) {
                                Text("全天")
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundColor(.green)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 2)
                                    .background(Capsule().fill(Color.green.opacity(0.14)))
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 20)
        }
    }

    private var emptyView: some View {
        VStack(spacing: 10) {
            Spacer()
            Image(systemName: "building.2")
                .font(.system(size: 40, weight: .light))
                .foregroundColor(.secondary.opacity(0.4))
            Text("没有拿到空教室数据")
                .font(.subheadline)
                .foregroundColor(.secondary)
            if !store.lastClassroomError.isEmpty {
                Text(store.lastClassroomError)
                    .font(.caption2)
                    .foregroundColor(.orange)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 30)
            } else {
                Text("空教室需要教务登录态。请在「学校」页重新绑定校园账号。")
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 40)
            }
            Spacer()
        }
    }

    /// 按楼栋过滤后的空闲教室
    private var filteredFree: [CampusClassroom] {
        let base = store.freeClassrooms(slot: slot)
        guard !building.isEmpty else { return base }
        return base.filter { $0.buildingKey == building }
    }

    /// 当前节次空闲教室涉及的楼栋（按数量排序，人多的楼排前面）
    private var buildings: [String] {
        var counts: [String: Int] = [:]
        for r in store.freeClassrooms(slot: slot) {
            counts[r.buildingKey, default: 0] += 1
        }
        return counts.sorted { $0.value > $1.value }.map(\.key)
    }

    // MARK: 加载

    private func reload() async {
        loading = true
        let cal = Calendar.current
        // 开学日期为空 / 解析失败时 currentWeekNumber 返回 nil —— 退回第 1 周而不是崩
        let week = WeekMath.currentWeekNumber(startDateStr: store.sessionStartDateString) ?? 1
        let weekday = cal.component(.weekday, from: Date())
        // Calendar 的 weekday 1=周日，教务用 1=周一
        let normalized = weekday == 1 ? 7 : weekday - 1
        await store.loadClassrooms(week: week, weekday: normalized)
        loading = false
    }
}

// MARK: - 周次计算（与全局课表共用同一套开学日期）

private extension CampusStore {
    var sessionStartDateString: String {
        // 复用 DataManager 的开学日期，保证空教室的"第几周"和课表一致
        DataManager.shared.semesterStartDate
    }
}
