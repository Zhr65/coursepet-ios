// MARK: - 「学校」tab 主页面
//
// 定位：校园数据的唯一入口。不占日常操作动线（课表/生活才是高频），
// 但需要时一眼看到该看的：电费还剩多少、明天考什么、哪有空教室。
//
// 布局参考了新理 Lite 的首页（资产与宿舍 / 校园生活 / 教务与服务 三段），
// 但视觉换成 CoursePet 自己的玻璃卡语言，不做照搬。
//
// 数据加载策略：进页面先刷一次（60 秒内不重复），教材库存单独异步加载
// ——它要给图书馆逐本查馆藏，慢，不该拖住首屏。
import SwiftUI

struct SchoolView: View {
    @ObservedObject private var store = CampusStore.shared

    @State private var showLogin = false
    @State private var showGrades = false
    @State private var showClassroom = false
    @State private var showRecharge = false
    @State private var showPayCode = false
    @State private var showExams = false
    @State private var showShower = false     // 洗浴详情（趣智余额 + 倒计时）
    @State private var rechargeTarget: RechargeTarget = .electricity

    /// 充值目标：电费 / 校园卡，两个走不同接口
    enum RechargeTarget: Identifiable {
        case electricity, card
        var id: Int { self == .electricity ? 0 : 1 }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                GlassBackdrop().ignoresSafeArea()

                if !store.isLoggedIn {
                    notBoundView
                } else {
                    content
                }
            }
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if store.isLoggedIn {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Button {
                            Task { await store.refreshAll(force: true) }
                        } label: {
                            if store.refreshing {
                                ProgressView().scaleEffect(0.8)
                            } else {
                                Image(systemName: "arrow.clockwise")
                            }
                        }
                        .disabled(store.refreshing)
                    }
                }
            }
            .sheet(isPresented: $showLogin) {
                CampusLoginView()
            }
            .sheet(isPresented: $showGrades) {
                GradesDetailView()
            }
            .sheet(isPresented: $showClassroom) {
                ClassroomSearchView()
            }
            .sheet(isPresented: $showPayCode) {
                CampusPayCodeView()
            }
            .sheet(isPresented: $showRecharge) {
                CampusRechargeView(target: rechargeTarget == .electricity ? .electricity : .card)
            }
            .sheet(isPresented: $showExams) {
                CampusExamListSheet()
            }
            .sheet(isPresented: $showShower) {
                ShowerPanelView()
            }
        }
        .task {
            if store.isLoggedIn {
                await store.refreshAll()
            }
        }
    }

    // MARK: - 未绑定

    private var notBoundView: some View {
        ScrollView {
            VStack(spacing: 20) {
                Spacer(minLength: 40)

                ZStack {
                    Circle()
                        .fill(LinearGradient(colors: [.indigo.opacity(0.16), .purple.opacity(0.12)],
                                             startPoint: .topLeading, endPoint: .bottomTrailing))
                        .frame(width: 104, height: 104)
                    Image(systemName: "building.columns.fill")
                        .font(.system(size: 42, weight: .light))
                        .foregroundColor(.indigo)
                }

                VStack(spacing: 8) {
                    Text("还没绑定校园账号")
                        .font(.title3.weight(.semibold))
                    Text("绑定后可查看电费、校园卡、空教室、考试与成绩\n账号密码只保存在本机")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                }

                Button {
                    showLogin = true
                } label: {
                    Text("绑定校园账号")
                        .fontWeight(.semibold)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(Color.indigo))
                        .foregroundColor(.white)
                }
                .padding(.horizontal, 40)
                .padding(.top, 4)

                // 未绑定时也把"能干什么"说清楚，降低绑定心理门槛
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Self.previewItems, id: \.title) { item in
                        HStack(spacing: 10) {
                            Image(systemName: item.icon)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundColor(.indigo)
                                .frame(width: 22)
                            Text(item.title)
                                .font(.caption)
                                .foregroundColor(.secondary)
                            Spacer()
                        }
                    }
                }
                .padding(16)
                .background(GlassSurface(cornerRadius: 16, cheap: true))
                .padding(.horizontal, 24)
                .padding(.top, 10)

                Spacer(minLength: 30)
            }
        }
    }

    private static let previewItems: [(icon: String, title: String)] = [
        ("bolt.fill", "宿舍还剩下几度电，不用等断电才发现"),
        ("building.2.fill", "全校哪些教室现在空着，今晚去哪自习"),
        ("calendar.badge.clock", "考试时间地点，含是不是补考"),
        ("book.fill", "教材在图书馆有几本可借、几楼几号架"),
    ]

    // MARK: - 主内容

    private var content: some View {
        ScrollView {
            VStack(spacing: 14) {
                profileHeader

                if let err = store.lastError {
                    errorBanner(err)
                }

                assetsSection
                campusLifeSection
                academicSection
                Spacer(minLength: 20)
            }
            .padding(.horizontal, 14)
            .padding(.top, 4)
        }
    }

    private var profileHeader: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(LinearGradient(colors: [.indigo, .purple],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 44, height: 44)
                Text(String((store.session?.realName ?? "?").prefix(1)))
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundColor(.white)
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(displayName)
                        .font(.headline)
                    Text("新疆理工学院")
                        .font(.caption2)
                        .foregroundColor(.indigo)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.indigo.opacity(0.12)))
                }
                Text(profileLine)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
            Spacer()
        }
        .padding(.top, 4)
    }

    /// 姓名兜底：接口没返回真实姓名时显示"校园账号"而不是空白
    private var displayName: String {
        let name = store.session?.realName ?? ""
        return name.isEmpty ? "校园账号" : name
    }

    /// 学籍行兜底：学院/专业/班级都没拿到就退回学号
    private var profileLine: String {
        let line = store.session?.profileLine ?? ""
        if !line.isEmpty { return line }
        return store.session?.studentId ?? ""
    }

    private func errorBanner(_ text: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundColor(.orange)
            Text(text)
                .font(.caption)
                .foregroundColor(.secondary)
                .lineLimit(2)
            Spacer(minLength: 0)
            Button("重试") {
                Task { await store.refreshAll(force: true) }
            }
            .font(.caption.weight(.medium))
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(Color.orange.opacity(0.10)))
    }

    // MARK: - 资产（电费 + 校园卡）

    private var assetsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle("资产与宿舍")

            HStack(spacing: 10) {
                // 校园卡
                assetCard(
                    icon: "creditcard.fill",
                    tint: .teal,
                    title: "校园卡",
                    value: String(format: "¥%.2f", store.card?.mainBalance ?? 0),
                    subtitle: "主钱包 · 消费与充值",
                    valueColor: .primary
                ) {
                    HStack(spacing: 8) {
                        smallAction("付款码", icon: "qrcode") { showPayCode = true }
                        smallAction("充值", icon: "plus") {
                            rechargeTarget = .card
                            showRecharge = true
                        }
                    }
                }

                // 电费
                let elec = store.electricity
                assetCard(
                    icon: "bolt.fill",
                    tint: .orange,
                    title: "宿舍电量",
                    value: elec == nil ? "--" : String(format: "%.2f", elec!.remaining),
                    subtitle: elec == nil ? "加载中…" : "\(elec!.unit) · \(elec!.roomLabel)",
                    valueColor: (elec?.isLow ?? false) ? .orange : .primary
                ) {
                    smallAction("充值", icon: "plus") {
                        rechargeTarget = .electricity
                        showRecharge = true
                    }
                }
            }

            // 电量偏低提示条：只在真的低时才出现，避免天天看红字麻木
            if let e = store.electricity, e.isLow {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption2)
                    Text(String(format: "只剩 %.2f 度（约 %.2f 元），建议尽快充值",
                                e.remaining, e.remaining * e.price))
                        .font(.caption2)
                    Spacer()
                }
                .foregroundColor(.orange)
                .padding(.horizontal, 4)
            }
        }
    }

    /// 资产卡：图标 + 标题 + 大数字 + 副标题 + 底部操作
    private func assetCard<Actions: View>(
        icon: String, tint: Color, title: String,
        value: String, subtitle: String, valueColor: Color,
        @ViewBuilder actions: () -> Actions
    ) -> some View {
        GlassCard(cornerRadius: 18, padding: 13) {
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text(title)
                        .font(.caption.weight(.medium))
                        .foregroundColor(.secondary)
                    Spacer()
                    Image(systemName: icon)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(tint)
                        .frame(width: 22, height: 22)
                        .background(Circle().fill(tint.opacity(0.14)))
                }
                Text(value)
                    .font(.system(size: 24, weight: .bold, design: .rounded))
                    .foregroundColor(valueColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text(subtitle)
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                actions()
            }
        }
    }

    private func smallAction(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Image(systemName: icon).font(.system(size: 9, weight: .bold))
                Text(title).font(.caption2.weight(.medium))
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Capsule().fill(Color.indigo.opacity(0.12)))
            .foregroundColor(.indigo)
        }
        .buttonStyle(.plain)
    }

    // MARK: - 校园生活

    private var campusLifeSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle("校园生活")

            HStack(spacing: 10) {
                lifeCard(icon: "shower.fill", tint: .cyan, title: "洗浴",
                         subtitle: "趣智 · 余额与倒计时") {
                    showShower = true
                }
                lifeCard(icon: "washer.fill", tint: .blue, title: "洗衣",
                         subtitle: "U净 · 查空机") {
                    CampusQRRouter.shared.begin(target: .washer)
                }
            }

            lifeWideCard(icon: "wind", tint: .mint, title: "吹风",
                         subtitle: "U净自助 · 需蓝牙连接") {
                CampusQRRouter.shared.begin(target: .hairdryer)
            }
        }
    }

    private func lifeCard(icon: String, tint: Color, title: String,
                          subtitle: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            GlassCard(cornerRadius: 18, padding: 13) {
                VStack(alignment: .leading, spacing: 8) {
                    Image(systemName: icon)
                        .font(.system(size: 18, weight: .medium))
                        .foregroundColor(tint)
                        .frame(width: 34, height: 34)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(tint.opacity(0.14)))
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.primary)
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .buttonStyle(.plain)
    }

    private func lifeWideCard(icon: String, tint: Color, title: String,
                              subtitle: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            GlassCard(cornerRadius: 18, padding: 13) {
                HStack(spacing: 12) {
                    Image(systemName: icon)
                        .font(.system(size: 18, weight: .medium))
                        .foregroundColor(tint)
                        .frame(width: 34, height: 34)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(tint.opacity(0.14)))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).font(.subheadline.weight(.semibold))
                        Text(subtitle).font(.caption2).foregroundColor(.secondary)
                    }
                    Spacer()
                    HStack(spacing: 3) {
                        Text("扫码").font(.caption.weight(.medium))
                        Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold))
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(Color.indigo.opacity(0.12)))
                    .foregroundColor(.indigo)
                }
            }
        }
        .buttonStyle(.plain)
    }

    // MARK: - 教务

    private var academicSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle("教务")

            // 最近的考试：整块高亮，因为它有时效性
            if let next = store.exams.first {
                Button {
                    if let idx = store.exams.firstIndex(where: { $0.id == next.id }) {
                        _ = idx
                    }
                    showExamDetail()
                } label: {
                    examHighlightCard(next)
                }
                .buttonStyle(.plain)
            }

            // 四宫格入口
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10),
                                GridItem(.flexible(), spacing: 10)],
                      spacing: 10) {
                gridEntry(icon: "chart.bar.fill", tint: .purple, title: "成绩绩点",
                          detail: store.grades.map { String(format: "%.2f", $0.weightedGradePoint) } ?? "--") {
                    showGrades = true
                }
                gridEntry(icon: "calendar.badge.clock", tint: .indigo, title: "考试安排",
                          detail: "\(store.exams.count) 门") {
                    showExamDetail()
                }
                gridEntry(icon: "building.2.fill", tint: .teal, title: "空教室",
                          detail: "\(store.classrooms.count) 间") {
                    showClassroom = true
                }
                gridEntry(icon: "book.fill", tint: .green, title: "教材库存",
                          detail: textbookDetail) {
                    // 展开教材列表：复用空教室的 sheet 结构太重，这里直接切到成绩页的教材段不划算，
                    // 先只触发加载并给出提示（后续单独页面）
                    store.loadTextbooksAndStock()
                }
            }
        }
    }

    private var textbookDetail: String {
        if !store.textbookStockLoaded { return "点我加载" }
        let avail = store.textbooks.filter { $0.availableCount > 0 }.count
        return avail > 0 ? "\(avail) 本可借" : "\(store.textbooks.count) 本"
    }

    private func examHighlightCard(_ exam: CampusExam) -> some View {
        GlassCard(cornerRadius: 18, padding: 14) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    if let d = exam.daysUntil {
                        if d == 0 {
                            urgentBadge("今天")
                        } else if d == 1 {
                            urgentBadge("明天")
                        } else if d > 0 {
                            Text("还有 \(d) 天")
                                .font(.caption2.weight(.semibold))
                                .foregroundColor(.secondary)
                        }
                    }
                    if exam.isMakeup {
                        Text("补考")
                            .font(.caption2.weight(.bold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color.red))
                    }
                    Spacer()
                    Text("最近考试")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
                Text(exam.courseName)
                    .font(.headline)
                    .foregroundColor(.primary)
                    .lineLimit(1)
                HStack(spacing: 10) {
                    Label(exam.examTime, systemImage: "clock")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
                HStack(spacing: 10) {
                    Label(exam.placeShort, systemImage: "mappin.and.ellipse")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
            }
        }
    }

    private func urgentBadge(_ text: String) -> some View {
        Text(text)
            .font(.caption2.weight(.bold))
            .foregroundColor(.white)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Capsule().fill(Color.red))
    }

    private func gridEntry(icon: String, tint: Color, title: String, detail: String,
                           action: @escaping () -> Void) -> some View {
        Button(action: action) {
            GlassCard(cornerRadius: 16, padding: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    Image(systemName: icon)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundColor(tint)
                        .frame(width: 30, height: 30)
                        .background(RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(tint.opacity(0.14)))
                    Text(title)
                        .font(.caption.weight(.medium))
                        .foregroundColor(.primary)
                    Text(detail)
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .buttonStyle(.plain)
    }

    // MARK: - 工具

    private func sectionTitle(_ text: String) -> some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .foregroundColor(.secondary)
            .padding(.leading, 2)
            .padding(.top, 2)
    }

    /// 考试详情用 sheet 展示全部
    private func showExamDetail() {
        showExams = true
    }
}

// MARK: - 考试列表 sheet

struct CampusExamListSheet: View {
    @ObservedObject private var store = CampusStore.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ZStack {
                GlassBackdrop().ignoresSafeArea()
                ScrollView {
                    VStack(spacing: 10) {
                        if store.exams.isEmpty {
                            Text("暂无考试安排")
                                .font(.subheadline)
                                .foregroundColor(.secondary)
                                .padding(.top, 40)
                        } else {
                            ForEach(store.exams) { exam in
                                examRow(exam)
                            }
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 6)
                }
            }
            .navigationTitle("考试安排")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }

    private func examRow(_ exam: CampusExam) -> some View {
        GlassCard(cornerRadius: 16, padding: 13) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text(exam.courseName).font(.subheadline.weight(.semibold))
                    if exam.isMakeup {
                        Text("补考")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill(Color.red))
                    }
                    Spacer()
                    if let d = exam.daysUntil, d >= 0, d <= 3 {
                        Text(d == 0 ? "今天" : "\(d) 天后")
                            .font(.caption2.weight(.semibold))
                            .foregroundColor(.orange)
                    }
                }
                Label(exam.examTime, systemImage: "clock")
                    .font(.caption).foregroundColor(.secondary)
                Label(exam.placeShort, systemImage: "mappin.and.ellipse")
                    .font(.caption).foregroundColor(.secondary)
            }
        }
    }
}
