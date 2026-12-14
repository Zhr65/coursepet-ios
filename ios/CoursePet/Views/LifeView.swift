// MARK: - 「生活」页（原「事务」页）
//
// 2026-12 结构调整：
//   · 记账分段删除 —— 手动记账是低频伪需求。数据层（LedgerEntry / ledgerEntries /
//     onLedgerChanged 服务器同步）**全部保留**，因为短信与银行短信自动记账仍在跑，
//     删的只是手动录入 UI。别把这里的"看不见"当成"功能没了"。
//   · 专注从独立 tab 并入，成为第 3 段 —— 专注的使用频率撑不起一个 tab，
//     但它的能力（计时环、统计、灵动岛）一个都不能少，所以整块 FocusView 原样嵌进来。
//
// 分段顺序按使用频率排：作业 > 快递 > 专注。
import SwiftUI

struct LifeView: View {
    @EnvironmentObject var dataManager: DataManager

    private enum Segment {
        case homework   // 作业
        case parcel     // 快递取件
        case focus      // 专注（原独立 tab）
    }
    @State private var segment: Segment = .homework
    @State private var dragOffset: CGFloat = 0       // 左右滑动时的跟手位移
    @State private var isDragging = false

    private static let segments: [Segment] = [.homework, .parcel, .focus]

    private var segmentIndex: Int {
        Self.segments.firstIndex(of: segment) ?? 0
    }

    var body: some View {
        NavigationStack {
            ZStack {
                GlassBackdrop()
                    .ignoresSafeArea()

                GeometryReader { geo in
                    let width = geo.size.width
                    HStack(spacing: 0) {
                        homeworkList.frame(width: width)
                        ParcelSection().frame(width: width)
                        focusSection.frame(width: width)
                    }
                    .frame(width: width * CGFloat(Self.segments.count), alignment: .leading)
                    .offset(x: -CGFloat(segmentIndex) * width + dragOffset)
                    .animation(.spring(response: 0.35, dampingFraction: 0.86), value: segment)
                    .gesture(
                        DragGesture(minimumDistance: 14)
                            .onChanged { value in
                                // 只跟水平方向，且带阻尼（拖到边界时更"黏"）
                                let dx = value.translation.width
                                let atEdge = (segmentIndex == 0 && dx > 0)
                                    || (segmentIndex == Self.segments.count - 1 && dx < 0)
                                isDragging = true
                                dragOffset = atEdge ? dx * 0.25 : dx
                            }
                            .onEnded { value in
                                isDragging = false
                                let dx = value.translation.width
                                let threshold = width * 0.22
                                var next = segmentIndex
                                if dx < -threshold, next < Self.segments.count - 1 { next += 1 }
                                else if dx > threshold, next > 0 { next -= 1 }
                                withAnimation(.spring(response: 0.35, dampingFraction: 0.86)) {
                                    segment = Self.segments[next]
                                    dragOffset = 0
                                }
                                UISelectionFeedbackGenerator().selectionChanged()
                            }
                    )
                }
            }
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                // 扫一扫：全分段可用（扫二维码/快递条码 → 直达目标 App / 复制内容）
                ToolbarItem(placement: .navigationBarLeading) {
                    Button {
                        NotificationCenter.default.post(
                            name: .coursepetOpenNotificationRoute,
                            object: nil,
                            userInfo: ["url": URL(string: "coursepet://scan")!])
                    } label: {
                        Image(systemName: "qrcode.viewfinder")
                    }
                }
                // 顶部三分段切换器（居中）
                ToolbarItem(placement: .principal) {
                    Picker("生活分段", selection: $segment) {
                        Text("作业").tag(Segment.homework)
                        Text("快递").tag(Segment.parcel)
                        Text("专注").tag(Segment.focus)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 210)
                }
                // 添加按钮只在家务分段显示；快递/专注各自有自己的入口
                ToolbarItem(placement: .navigationBarTrailing) {
                    if segment == .homework {
                        Button {
                            showAddSheet = true
                        } label: {
                            Label("添加作业", systemImage: "plus")
                        }
                    } else {
                        EmptyView()
                    }
                }
            }
            .sheet(isPresented: $showAddSheet) {
                AddHomeworkView()
                    .environmentObject(dataManager)
            }
        }
    }

    // MARK: - 专注分段

    /// 直接把 FocusView 整块嵌进来。
    /// 它内部自带 NavigationStack，嵌在这里会多一层导航栏；
    /// 所以外面这层 NavigationStack 在专注分段下不显示标题（navigationTitle 已设空）。
    private var focusSection: some View {
        FocusView()
    }

    // MARK: - 作业列表（自 TodoView 迁入，逻辑未改）

    @State private var showAddSheet = false
    @State private var showCompleted = false
    @State private var toastMessage: String?

    /// 待完成：DDL 智能排序——逾期最前 → 今天 → 未来按日期 → 无日期最后
    private var pendingItems: [HomeworkItem] {
        dataManager.homeworks.filter { !$0.isDone }.sorted { a, b in
            switch (a.dueDate, b.dueDate) {
            case let (l?, r?):
                if dayRank(l) != dayRank(r) { return dayRank(l) < dayRank(r) }
                return l < r
            case (_?, nil): return true
            default:        return false
            }
        }
    }

    private func dayRank(_ date: Date) -> Int {
        let cal = Calendar.current
        return cal.dateComponents([.day],
                                  from: cal.startOfDay(for: Date()),
                                  to: cal.startOfDay(for: date)).day ?? 0
    }

    private var doneItems: [HomeworkItem] {
        dataManager.homeworks.filter { $0.isDone }
    }

    private var homeworkList: some View {
        ScrollView {
            LazyVStack(spacing: 8) {
                // 课程平台绑定入口（学习通/智慧树）——之前搬家时被漏掉，
                // 平台同步段没挂在任何页面上，用户找不到绑定入口
                PlatformSyncSection()
                    .padding(.horizontal, 8)

                if pendingItems.isEmpty && doneItems.isEmpty {
                    emptyHomework
                }

                ForEach(pendingItems) { item in
                    homeworkRow(item)
                }

                if !doneItems.isEmpty {
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) { showCompleted.toggle() }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: showCompleted ? "chevron.down" : "chevron.right")
                                .font(.system(size: 10, weight: .semibold))
                            Text("已完成 \(doneItems.count)")
                                .font(.caption.weight(.medium))
                            Spacer()
                        }
                        .foregroundColor(.secondary)
                        .padding(.vertical, 8)
                        .padding(.horizontal, 4)
                    }
                    .buttonStyle(.plain)

                    if showCompleted {
                        ForEach(doneItems) { item in
                            homeworkRow(item)
                        }
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 4)
            .padding(.bottom, 20)
        }
    }

    private var emptyHomework: some View {
        VStack(spacing: 10) {
            Image(systemName: "checkmark.circle")
                .font(.system(size: 40, weight: .light))
                .foregroundColor(.secondary.opacity(0.35))
            Text("没有待办作业")
                .font(.subheadline)
                .foregroundColor(.secondary)
            Text("点右上角 + 添加")
                .font(.caption2)
                .foregroundColor(.secondary.opacity(0.7))
        }
        .padding(.top, 60)
    }

    private func homeworkRow(_ item: HomeworkItem) -> some View {
        let overdue = (item.dueDate.map { dayRank($0) < 0 } ?? false) && !item.isDone
        return GlassCard(cornerRadius: 14, padding: 12) {
            HStack(spacing: 10) {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        dataManager.toggleHomework(id: item.id)
                    }
                } label: {
                    Image(systemName: item.isDone ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 19))
                        .foregroundColor(item.isDone ? .indigo : .secondary.opacity(0.45))
                }
                .buttonStyle(.plain)

                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title)
                        .font(.subheadline)
                        .strikethrough(item.isDone)
                        .foregroundColor(item.isDone ? .secondary : .primary)
                        .lineLimit(2)
                    HStack(spacing: 6) {
                        if let course = item.courseName, !course.isEmpty {
                            Text(course)
                                .font(.caption2)
                                .foregroundColor(.indigo)
                        }
                        if let due = item.dueDate {
                            Text(dueLabel(due, overdue: overdue))
                                .font(.caption2)
                                .foregroundColor(overdue ? .red : .secondary)
                        }
                    }
                }
                Spacer()
            }
        }
    }

    private func dueLabel(_ date: Date, overdue: Bool) -> String {
        let d = dayRank(date)
        if d == 0 { return "今天" }
        if d == 1 { return "明天" }
        if d < 0 { return "逾期 \(abs(d)) 天" }
        let f = DateFormatter()
        f.dateFormat = "M月d日"
        return f.string(from: date)
    }
}
