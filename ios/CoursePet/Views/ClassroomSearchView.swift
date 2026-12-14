// MARK: - 空教室查询（选座式 UI）
//
// 数据来自教务 jw.xjit.edu.cn 的 kbxx_classroom_ifr。
// UI：顶部日期选择 + 大节切换，下面是"选座位"式网格——每个教室是一格：
//   · 绿色=当前节次空闲，灰色=有课，点击展开该教室今天各节状态
//   · 按楼栋分组，顶部可筛选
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
    /// 选中的教室（点击格子看详情）
    @State private var selectedRoom: CampusClassroom?

    private static let slotLabels = ["1-2节", "3-4节", "5-6节", "7-8节", "9-10节"]

    private var dateString: String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M月d日 EEE"
        return f.string(from: queryDate)
    }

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
                        seatMap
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
            .onChange(of: queryDate) { _ in
                Task { await reload() }
            }
        }
    }

    // MARK: 顶部：日期 + 节次 + 楼栋

    private var header: some View {
        VStack(spacing: 10) {
            // 日期选择：左右箭头切换 ±1 天 + 点击弹日期选择器
            HStack(spacing: 10) {
                Button {
                    changeDate(-1)
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 13, weight: .bold))
                        .frame(width: 30, height: 30)
                        .background(Circle().fill(Color.secondary.opacity(0.12)))
                }
                Spacer()
                DatePicker("", selection: $queryDate, displayedComponents: .date)
                    .labelsHidden()
                    .datePickerStyle(.compact)
                Text(dateString)
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Button {
                    changeDate(1)
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .bold))
                        .frame(width: 30, height: 30)
                        .background(Circle().fill(Color.secondary.opacity(0.12)))
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 6)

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

    private func changeDate(_ delta: Int) {
        let cal = Calendar.current
        if let d = cal.date(byAdding: .day, value: delta, to: queryDate) {
            queryDate = d
            UISelectionFeedbackGenerator().selectionChanged()
        }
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

    // MARK: 选座式展示

    private var seatMap: some View {
        let free = filteredFree
        return ScrollView {
            VStack(spacing: 10) {
                HStack(spacing: 6) {
                    Text("\(Self.slotLabels[slot]) 空闲")
                        .font(.caption.weight(.semibold))
                        .foregroundColor(.secondary)
                    Text("\(free.count) 间")
                        .font(.caption)
                        .foregroundColor(.indigo)
                    Spacer()
                    legend
                }
                .padding(.horizontal, 4)

                // 选座网格：每格是一个教室
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 72), spacing: 8)], spacing: 8) {
                    ForEach(free) { room in
                        seatTile(room)
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 20)
        }
        .sheet(item: $selectedRoom) { room in
            RoomDetailSheet(room: room, slot: slot, date: queryDate)
        }
    }

    private var legend: some View {
        HStack(spacing: 8) {
            HStack(spacing: 3) {
                Circle().fill(Color.green).frame(width: 7, height: 7)
                Text("空闲").font(.caption2).foregroundColor(.secondary)
            }
        }
    }

    /// 选座格：左上是楼栋色条，中间是房间名，底部小圆点表示 5 大节状态
    private func seatTile(_ room: CampusClassroom) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            selectedRoom = room
        } label: {
            VStack(spacing: 5) {
                Text(room.buildingKey)
                    .font(.system(size: 9, weight: .bold))
                    .foregroundColor(.indigo)
                    .lineLimit(1)
                Text(room.name)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                HStack(spacing: 3) {
                    ForEach(0..<5, id: \.self) { i in
                        Circle()
                            .fill(room.freeSlots[i] ? Color.green : Color.secondary.opacity(0.25))
                            .frame(width: 5, height: 5)
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .padding(.horizontal, 6)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.green.opacity(0.08))
            )
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.green.opacity(0.35), lineWidth: 1))
        }
        .buttonStyle(.plain)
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

    private var filteredFree: [CampusClassroom] {
        let base = store.freeClassrooms(slot: slot)
        guard !building.isEmpty else { return base }
        return base.filter { $0.buildingKey == building }
    }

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
        // 用「所选日期」算周次与星期，而不是今天
        let sessionStart = store.semesterStartString
        let week = WeekMath.currentWeekNumber(startDateStr: sessionStart, now: queryDate) ?? 1
        let weekday = cal.component(.weekday, from: queryDate)
        let normalized = weekday == 1 ? 7 : weekday - 1
        await store.loadClassrooms(week: week, weekday: normalized)
        loading = false
    }
}

// MARK: - 教室详情弹层

private struct RoomDetailSheet: View {
    let room: CampusClassroom
    let slot: Int
    let date: Date
    @Environment(\.dismiss) private var dismiss

    private static let slotLabels = ["1-2节", "3-4节", "5-6节", "7-8节", "9-10节"]

    var body: some View {
        NavigationStack {
            ZStack {
                GlassBackdrop().ignoresSafeArea()
                VStack(spacing: 16) {
                    GlassCard(cornerRadius: 20, padding: 18) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(room.name)
                                .font(.title3.weight(.bold))
                            Text(room.buildingKey)
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Text("今日各节状态")
                            .font(.caption.weight(.semibold))
                            .foregroundColor(.secondary)
                        ForEach(0..<5, id: \.self) { i in
                            HStack(spacing: 10) {
                                Image(systemName: room.freeSlots[i] ? "checkmark.circle.fill" : "xmark.circle.fill")
                                    .foregroundColor(room.freeSlots[i] ? .green : .secondary)
                                Text(Self.slotLabels[i])
                                    .font(.subheadline)
                                Spacer()
                                Text(room.freeSlots[i] ? "空闲" : "有课")
                                    .font(.caption)
                                    .foregroundColor(room.freeSlots[i] ? .green : .secondary)
                            }
                            .padding(.vertical, 6)
                            .padding(.horizontal, 12)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(room.freeSlots[i] ? Color.green.opacity(0.08) : Color.secondary.opacity(0.06))
                            )
                        }
                    }
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
            }
            .navigationTitle("教室详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium])
    }
}

// MARK: - 周次计算

private extension CampusStore {
    var semesterStartString: String {
        DataManager.shared.semesterStartDate
    }
}
