// MARK: - 「学校」tab 主页面（炫酷版）
//
// 视觉：沿用 CoursePet 玻璃卡语言，叠加流光、呼吸、交错入场与弹性交互。
// 数据：全部走 CampusStore，本文件只负责呈现，不碰网络与持久化。
//
// 动效清单（全部 iOS 16.1 兼容，无 symbolEffect 之类高版本 API）：
//   · 头像三层光环持续旋转 + 呼吸
//   · 卡片按序交错入场（spring + delay）
//   · 通用弹性按压 SpringPressStyle + 触感反馈
//   · 电量环形进度 + 低电量脉冲警示
//   · 最近考试徽章脉冲、刷新按钮旋转
import SwiftUI

struct SchoolView: View {
    @ObservedObject private var store = CampusStore.shared

    @State private var showLogin = false
    @State private var showAccounts = false
    @State private var showGrades = false
    @State private var showClassroom = false
    @State private var showRecharge = false
    @State private var showPayCode = false
    @State private var showExams = false
    @State private var showShower = false
    @State private var showWasher = false
    @State private var showCardTransactions = false
    @State private var showTextbooks = false
    @State private var rechargeTarget: RechargeTarget = .electricity
    @State private var appeared = false
    @State private var ringRotation: Double = 0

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
                            haptic(.light)
                            Task { await store.refreshAll(force: true) }
                        } label: {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .font(.system(size: 14, weight: .semibold))
                                .rotationEffect(.degrees(store.refreshing ? 360 : 0))
                                .animation(store.refreshing
                                           ? .linear(duration: 1).repeatForever(autoreverses: false)
                                           : .default, value: store.refreshing)
                        }
                        .disabled(store.refreshing)
                    }
                }
            }
            .sheet(isPresented: $showLogin) { CampusLoginView() }
            .sheet(isPresented: $showAccounts) { CampusAccountsView() }
            .sheet(isPresented: $showGrades) { GradesDetailView() }
            .sheet(isPresented: $showClassroom) { ClassroomSearchView() }
            .sheet(isPresented: $showPayCode) { CampusPayCodeView() }
            .sheet(isPresented: $showRecharge) {
                CampusRechargeView(target: rechargeTarget == .electricity ? .electricity : .card)
            }
            .sheet(isPresented: $showExams) { CampusExamListSheet() }
            .sheet(isPresented: $showShower) { ShowerPanelView() }
            .sheet(isPresented: $showWasher) { WasherPanelView() }
            .sheet(isPresented: $showCardTransactions) { CardTransactionsView() }
            .sheet(isPresented: $showTextbooks) { TextbookStockView() }
        }
        .task {
            if store.isLoggedIn { await store.refreshAll() }
            withAnimation { appeared = true }
            withAnimation(.linear(duration: 14).repeatForever(autoreverses: false)) {
                ringRotation = 360
            }
        }
        // 电量实时刷新：停留在学校页时每 30 秒拉一次电费，
        // 用掉一度电数字会自己往下跳，不用退出重进。
        .onReceive(Timer.publish(every: 30, on: .main, in: .common).autoconnect()) { _ in
            guard store.isLoggedIn, !store.refreshing else { return }
            Task { await store.refreshElectricity() }
        }
        // 每次切到学校页（tab 选中触发）都静默刷新一次电量——数据变了数字会滚动/高亮
        .onReceive(NotificationCenter.default.publisher(for: .coursepetSchoolTabAppeared)) { _ in
            guard store.isLoggedIn else { return }
            Task { await store.refreshAll(force: true) }
        }
    }

    // MARK: - 未绑定

    private var notBoundView: some View {
        ScrollView {
            VStack(spacing: 22) {
                Spacer(minLength: 50)

                ZStack {
                    ForEach(0..<3, id: \.self) { i in
                        Circle()
                            .stroke(
                                LinearGradient(colors: [.indigo.opacity(0.35), .purple.opacity(0.05)],
                                               startPoint: .topLeading, endPoint: .bottomTrailing),
                                lineWidth: 2
                            )
                            .frame(width: 110 + CGFloat(i * 26), height: 110 + CGFloat(i * 26))
                            .rotationEffect(.degrees(ringRotation * (i % 2 == 0 ? 1 : -1)))
                    }
                    Circle()
                        .fill(LinearGradient(colors: [.indigo.opacity(0.22), .purple.opacity(0.14)],
                                             startPoint: .topLeading, endPoint: .bottomTrailing))
                        .frame(width: 104, height: 104)
                        .scaleEffect(appeared ? 1 : 0.7)
                    Image(systemName: "building.columns.fill")
                        .font(.system(size: 42, weight: .light))
                        .foregroundStyle(
                            LinearGradient(colors: [.indigo, .purple], startPoint: .top, endPoint: .bottom)
                        )
                        .symbolRenderingMode(.hierarchical)
                }
                .frame(height: 180)
                .opacity(appeared ? 1 : 0)
                .animation(.spring(response: 0.7, dampingFraction: 0.7), value: appeared)

                VStack(spacing: 8) {
                    Text("还没绑定校园账号")
                        .font(.title3.weight(.semibold))
                    Text("绑定后可查看电费、校园卡、空教室、考试与成绩\n账号密码只保存在本机")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                }
                .opacity(appeared ? 1 : 0)
                .offset(y: appeared ? 0 : 14)
                .animation(.spring(response: 0.6, dampingFraction: 0.8).delay(0.1), value: appeared)

                Button {
                    haptic(.medium)
                    showLogin = true
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "person.badge.key.fill")
                        Text("绑定校园账号").fontWeight(.semibold)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(
                        LinearGradient(colors: [.indigo, .purple], startPoint: .leading, endPoint: .trailing)
                    )
                    .foregroundColor(.white)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .shadow(color: .indigo.opacity(0.3), radius: 12, x: 0, y: 6)
                }
                .buttonStyle(SpringPressStyle())
                .padding(.horizontal, 40)
                .padding(.top, 4)
                .opacity(appeared ? 1 : 0)
                .offset(y: appeared ? 0 : 18)
                .animation(.spring(response: 0.6, dampingFraction: 0.8).delay(0.18), value: appeared)

                VStack(alignment: .leading, spacing: 11) {
                    ForEach(Array(Self.previewItems.enumerated()), id: \.element.title) { idx, item in
                        HStack(spacing: 10) {
                            Image(systemName: item.icon)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundColor(.indigo)
                                .frame(width: 24, height: 24)
                                .background(Circle().fill(Color.indigo.opacity(0.12)))
                            Text(item.title)
                                .font(.caption)
                                .foregroundColor(.secondary)
                            Spacer()
                        }
                        .opacity(appeared ? 1 : 0)
                        .offset(x: appeared ? 0 : -10)
                        .animation(.spring(response: 0.5, dampingFraction: 0.8)
                                   .delay(0.25 + Double(idx) * 0.06), value: appeared)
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
            VStack(spacing: 16) {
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
            .padding(.top, 8)
        }
    }

    private var profileHeader: some View {
        HStack(spacing: 13) {
            ZStack {
                Circle()
                    .stroke(
                        LinearGradient(colors: [.indigo.opacity(0.7), .purple.opacity(0.1)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing),
                        lineWidth: 2.5
                    )
                    .frame(width: 52, height: 52)
                    .rotationEffect(.degrees(ringRotation))
                Circle()
                    .fill(LinearGradient(colors: [.indigo, .purple],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 44, height: 44)
                    .shadow(color: .indigo.opacity(0.35), radius: 8, x: 0, y: 3)
                Text(String((store.session?.realName ?? "?").prefix(1)))
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundColor(.white)
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(displayName)
                        .font(.headline)
                    Text("新疆理工学院")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(
                            LinearGradient(colors: [.indigo, .purple], startPoint: .leading, endPoint: .trailing)
                        )
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(Capsule().fill(Color.indigo.opacity(0.12)))
                }
                Text(profileLine)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            // 校园账号切换入口（自由切换，不退出 CoursePet 账号）
            Button {
                haptic(.light)
                showAccounts = true
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.left.arrow.right")
                        .font(.system(size: 11, weight: .semibold))
                    Text("切换")
                        .font(.caption2.weight(.medium))
                }
                .foregroundColor(.indigo)
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(Capsule().fill(Color.indigo.opacity(0.10)))
            }
            .buttonStyle(.plain)
        }
        .padding(.vertical, 4)
        .opacity(appeared ? 1 : 0)
        .offset(y: appeared ? 0 : -12)
        .animation(.spring(response: 0.6, dampingFraction: 0.8), value: appeared)
    }

    private var displayName: String {
        let name = store.session?.realName ?? ""
        return name.isEmpty ? "校园账号" : name
    }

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
                haptic(.light)
                Task { await store.refreshAll(force: true) }
            }
            .font(.caption.weight(.medium))
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(Color.orange.opacity(0.10)))
        .transition(.move(edge: .top).combined(with: .opacity))
    }

    // MARK: - 资产（电费 + 校园卡）

    private var assetsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("资产与宿舍", icon: "wallet.bilateral.fill", tint: .orange)
                .enter(index: 0, appeared: appeared)

            HStack(spacing: 12) {
                // 校园卡：整卡点击 → 交易记录（与电费卡一致的交互）
                cardCard(index: 1)
                // 电费：带环形进度
                electricityCard(index: 2)
            }

            if let e = store.electricity, e.isLow {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption2)
                        .modifier(CompatPhaseAnimator())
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

    /// 电费卡：环形进度 + 大数字。进度按 100 度封顶做视觉映射（仅示意）。
    private func electricityCard(index: Int) -> some View {
        let elec = store.electricity
        let progress = min(max((elec?.remaining ?? 0) / 100, 0), 1)
        return GlassCard(cornerRadius: 18, padding: 13) {
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text("宿舍电量")
                        .font(.caption.weight(.medium))
                        .foregroundColor(.secondary)
                    Spacer()
                    ZStack {
                        Circle().stroke(Color.orange.opacity(0.18), lineWidth: 5)
                        Circle()
                            .trim(from: 0, to: CGFloat(progress))
                            .stroke(
                                LinearGradient(colors: [.yellow, .orange],
                                               startPoint: .top, endPoint: .bottom),
                                style: StrokeStyle(lineWidth: 5, lineCap: .round)
                            )
                            .rotationEffect(.degrees(-90))
                            .animation(.spring(response: 0.8, dampingFraction: 0.8), value: progress)
                        Image(systemName: "bolt.fill")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundColor(.orange)
                    }
                    .frame(width: 22, height: 22)
                }
                if let elec {
                    RollingNumber(value: elec.remaining, unit: "",
                                  tint: elec.isLow ? .orange : .primary,
                                  fontSize: 24)
                } else {
                    Text("--")
                        .font(.system(size: 24, weight: .bold, design: .rounded))
                        .foregroundColor(.secondary)
                }
                Text(elec == nil ? "加载中…" : "\(elec!.unit) · \(elec!.roomLabel)")
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                HStack(spacing: 3) {
                    Image(systemName: "plus.circle.fill").font(.system(size: 9))
                    Text(priceLabel(elec)).font(.caption2)
                }
                .foregroundColor(.indigo.opacity(0.75))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        // 整卡可点进充值页（旧的"充值"小按钮太难点，用户反馈）
        .onTapGesture {
            haptic(); rechargeTarget = .electricity; showRecharge = true
        }
        .enter(index: index, appeared: appeared)
    }

    private func priceLabel(_ elec: CampusElectricity?) -> String {
        guard let e = elec else { return "点此充值" }
        return String(format: "电价 ¥%.2f/度 · 点此充值", e.price)
    }

    /// 校园卡卡片：上半部分点击 → 交易记录；底部保留付款码/充值入口
    private func cardCard(index: Int) -> some View {
        GlassCard(cornerRadius: 18, padding: 13) {
            VStack(alignment: .leading, spacing: 7) {
                // 可点区域（余额 + 标题）：进交易记录
                VStack(alignment: .leading, spacing: 7) {
                    HStack {
                        Text("校园卡")
                            .font(.caption.weight(.medium))
                            .foregroundColor(.secondary)
                        Spacer()
                        Image(systemName: "creditcard.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(.teal)
                            .frame(width: 22, height: 22)
                            .background(Circle().fill(Color.teal.opacity(0.14)))
                    }
                    RollingNumber(value: store.card?.mainBalance ?? 0, unit: "元",
                                  tint: .primary, fontSize: 24)
                    Text("主钱包 · 点看交易记录")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture {
                    haptic(); showCardTransactions = true
                }

                HStack(spacing: 8) {
                    smallAction("付款码", icon: "qrcode") {
                        haptic(); showPayCode = true
                    }
                    smallAction("充值", icon: "plus") {
                        haptic(); rechargeTarget = .card; showRecharge = true
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .enter(index: index, appeared: appeared)
    }

    private func assetCard<Actions: View>(
        icon: String, tint: Color, title: String,
        value: String, subtitle: String, index: Int,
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
                    .foregroundColor(.primary)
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
        .enter(index: index, appeared: appeared)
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
        .buttonStyle(SpringPressStyle())
    }

    // MARK: - 校园生活

    private var campusLifeSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("校园生活", icon: "sparkles", tint: .cyan)
                .enter(index: 3, appeared: appeared)

            HStack(spacing: 12) {
                lifeCard(icon: "shower.fill", tint: .cyan, title: "洗浴",
                         subtitle: "趣智 · 余额与倒计时", index: 4) {
                    haptic(); showShower = true
                }
                lifeCard(icon: "washer.fill", tint: .blue, title: "洗衣",
                         subtitle: "U净 · 余额与空机", index: 5) {
                    haptic(); showWasher = true
                }
            }

            lifeWideCard(icon: "wind", tint: .mint, title: "吹风",
                         subtitle: "U净自助 · 需蓝牙连接", index: 6) {
                haptic(); CampusQRRouter.shared.begin(target: .hairdryer)
            }
        }
    }

    private func lifeCard(icon: String, tint: Color, title: String,
                          subtitle: String, index: Int,
                          action: @escaping () -> Void) -> some View {
        Button(action: action) {
            GlassCard(cornerRadius: 18, padding: 13) {
                VStack(alignment: .leading, spacing: 8) {
                    Image(systemName: icon)
                        .font(.system(size: 18, weight: .medium))
                        .foregroundColor(tint)
                        .frame(width: 34, height: 34)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(tint.opacity(0.14)))
                    Text(title).font(.subheadline.weight(.semibold)).foregroundColor(.primary)
                    Text(subtitle).font(.caption2).foregroundColor(.secondary).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .buttonStyle(SpringPressStyle())
        .enter(index: index, appeared: appeared)
    }

    private func lifeWideCard(icon: String, tint: Color, title: String,
                              subtitle: String, index: Int,
                              action: @escaping () -> Void) -> some View {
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
        .buttonStyle(SpringPressStyle())
        .enter(index: index, appeared: appeared)
    }

    // MARK: - 教务

    private var academicSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("教务", icon: "book.closed.fill", tint: .purple)
                .enter(index: 7, appeared: appeared)

            if let next = store.exams.first {
                Button {
                    haptic(); showExamDetail()
                } label: {
                    examHighlightCard(next)
                }
                .buttonStyle(SpringPressStyle())
                .enter(index: 8, appeared: appeared)
            }

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12),
                                GridItem(.flexible(), spacing: 12)], spacing: 12) {
                gridEntry(icon: "chart.bar.fill", tint: .purple, title: "成绩绩点",
                          detail: store.grades.map { String(format: "%.2f", $0.weightedGradePoint) } ?? "--",
                          index: 9) {
                    haptic(); showGrades = true
                }
                gridEntry(icon: "calendar.badge.clock", tint: .indigo, title: "考试安排",
                          detail: "\(store.exams.count) 门", index: 10) {
                    haptic(); showExamDetail()
                }
                gridEntry(icon: "building.2.fill", tint: .teal, title: "空教室",
                          detail: "\(store.classrooms.count) 间", index: 11) {
                    haptic(); showClassroom = true
                }
                gridEntry(icon: "book.fill", tint: .green, title: "教材库存",
                          detail: textbookDetail, index: 12) {
                    haptic(); showTextbooks = true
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
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 6) {
                    if let d = exam.daysUntil, d >= 0, d <= 1 {
                        urgentBadge(d == 0 ? "今天" : "明天")
                    } else if let d = exam.daysUntil, d > 0 {
                        Text("还有 \(d) 天")
                            .font(.caption2.weight(.semibold))
                            .foregroundColor(.secondary)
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
                Label(exam.examTime, systemImage: "clock")
                    .font(.caption).foregroundColor(.secondary).lineLimit(1)
                Label(exam.placeShort, systemImage: "mappin.and.ellipse")
                    .font(.caption).foregroundColor(.secondary).lineLimit(1)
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
            .modifier(PulseModifier())
    }

    private func gridEntry(icon: String, tint: Color, title: String, detail: String,
                           index: Int, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            GlassCard(cornerRadius: 16, padding: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    Image(systemName: icon)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundColor(tint)
                        .frame(width: 30, height: 30)
                        .background(RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(tint.opacity(0.14)))
                    Text(title).font(.caption.weight(.medium)).foregroundColor(.primary)
                    Text(detail).font(.caption2).foregroundColor(.secondary).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .buttonStyle(SpringPressStyle())
        .enter(index: index, appeared: appeared)
    }

    // MARK: - 工具

    private func sectionTitle(_ text: String, icon: String, tint: Color) -> some View {
        HStack(spacing: 7) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .bold))
                .foregroundColor(tint)
            Text(text)
                .font(.caption.weight(.semibold))
                .foregroundColor(.secondary)
            Spacer()
            Rectangle()
                .fill(LinearGradient(colors: [tint.opacity(0.4), .clear],
                                     startPoint: .leading, endPoint: .trailing))
                .frame(height: 1)
        }
        .padding(.leading, 2)
        .padding(.top, 2)
    }

    private func showExamDetail() { showExams = true }
}

// MARK: - 通用炫酷组件

/// 弹性按压按钮样式
private struct SpringPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.955 : 1)
            .opacity(configuration.isPressed ? 0.9 : 1)
            .animation(.spring(response: 0.32, dampingFraction: 0.6), value: configuration.isPressed)
    }
}

/// 交错入场：按 index 延迟，spring 弹入
private struct EnterModifier: ViewModifier {
    let index: Int
    let appeared: Bool
    func body(content: Content) -> some View {
        content
            .opacity(appeared ? 1 : 0)
            .offset(y: appeared ? 0 : 22)
            .animation(.spring(response: 0.55, dampingFraction: 0.8)
                       .delay(Double(index) * 0.035), value: appeared)
    }
}

private extension View {
    func enter(index: Int, appeared: Bool) -> some View {
        modifier(EnterModifier(index: index, appeared: appeared))
    }
}

/// 脉冲呼吸（用在警示徽章）
private struct PulseModifier: ViewModifier {
    @State private var on = false
    func body(content: Content) -> some View {
        content
            .scaleEffect(on ? 1.08 : 1)
            .shadow(color: .red.opacity(on ? 0.5 : 0.1), radius: on ? 8 : 2)
            .animation(.easeInOut(duration: 0.85).repeatForever(autoreverses: true), value: on)
            .onAppear { on = true }
    }
}

/// iOS 16 兼容的脉冲占位：phaseAnimator 是 iOS 17+，这里用一个简单呼吸替代
private struct CompatPhaseAnimator: ViewModifier {
    @State private var on = false
    func body(content: Content) -> some View {
        content
            .opacity(on ? 0.5 : 1)
            .animation(.easeInOut(duration: 0.7).repeatForever(autoreverses: true), value: on)
            .onAppear { on = true }
    }
}

/// 轻触感反馈（无参版，iOS 16.1 兼容）
private func haptic() {
    UISelectionFeedbackGenerator().selectionChanged()
}

/// 带强度的触感（light / medium 都映射成 impact，强度不同）
private enum HapticWeight { case light, medium }
private func haptic(_ weight: HapticWeight) {
    switch weight {
    case .light:
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    case .medium:
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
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
                            VStack(spacing: 10) {
                                Image(systemName: "calendar.badge.checkmark")
                                    .font(.system(size: 36))
                                    .foregroundColor(.secondary.opacity(0.6))
                                Text("暂无考试安排")
                                    .font(.subheadline)
                                    .foregroundColor(.secondary)
                            }
                            .padding(.top, 60)
                        } else {
                            ForEach(Array(store.exams.enumerated()), id: \.element.id) { idx, exam in
                                examRow(exam).enter(index: idx, appeared: true)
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
