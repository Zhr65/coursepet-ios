// MARK: - 洗浴详情面板（模仿新理Lite 的趣智洗浴）
//
// 展示：
//   · 钱包余额（/account/wallet/money）
//   · 使用中的订单 + 剩余倒计时（/order/tcpDevice/query/rateOrder/using）
//   · 未配置账号时给出明确指引，不假装有数据
//
// 数据来源：QzxyClient（协议见该文件头部的双重验证说明）。
import SwiftUI

struct ShowerPanelView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var balance: QzxyWallet?
    @State private var usingOrders: [QzxyUsingOrder] = []
    @State private var errorMessage: String?
    @State private var loading = false

    // 短信登录字段
    @State private var phone = ""
    @State private var smsCode = ""
    @State private var sendingCode = false
    @State private var codeSent = false
    @State private var loggingIn = false
    @State private var showManualConfig = false
    @State private var projectIdStr = ""
    @State private var userIdStr = ""
    @State private var accountIdStr = ""
    @State private var loginCode = ""
    @State private var telephone = ""

    var body: some View {
        NavigationStack {
            ZStack {
                GlassBackdrop().ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 16) {
                        balanceCard
                        usingCard
                        accountSection
                        Spacer(minLength: 24)
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                }
                .refreshable { await load() }
                // 点击非输入区域收起键盘
                .scrollDismissesKeyboard(.interactively)
                .onTapGesture { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) }
            }
            .navigationTitle("校园洗浴")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .task {
                prefillForm()
                await load()
            }
        }
    }

    // MARK: 余额卡

    private var balanceCard: some View {
        GlassCard(cornerRadius: 20, padding: 18) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Image(systemName: "yuan.sign.circle.fill")
                        .foregroundColor(.cyan)
                    Text("账户余额")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
                if let balance {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(String(format: "%.2f", balance.balance))
                            .font(.system(size: 34, weight: .semibold, design: .rounded))
                        Text("元").font(.caption).foregroundColor(.secondary)
                    }
                } else if loading {
                    ProgressView()
                } else {
                    Text("—").font(.system(size: 34, weight: .semibold)).foregroundColor(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: 使用中的订单（倒计时）

    private var usingCard: some View {
        GlassCard(cornerRadius: 20, padding: 18) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Image(systemName: "drop.fill").foregroundColor(.blue)
                    Text("正在使用").font(.subheadline).foregroundColor(.secondary)
                }
                if usingOrders.isEmpty {
                    Text("当前没有正在进行的洗浴")
                        .font(.caption)
                        .foregroundColor(.secondary)
                } else {
                    ForEach(usingOrders) { order in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(order.deviceName.isEmpty ? "洗浴设备" : order.deviceName)
                                    .font(.subheadline.weight(.medium))
                                Spacer()
                                Label("剩余 \(order.remainMinutes) 分钟",
                                      systemImage: "timer")
                                    .font(.caption.weight(.semibold))
                                    .foregroundColor(.orange)
                            }
                            if !order.estimatedFinishAt.isEmpty {
                                Text("预计结束：\(order.estimatedFinishAt)")
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                            }
                        }
                        .padding(.vertical, 6)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: 账号配置（短信登录为主，手动配置收进折叠区）

    private var isLoggedInQzxy: Bool {
        balance != nil && usingOrders.isEmpty || balance != nil
    }

    private var accountSection: some View {
        GlassCard(cornerRadius: 20, padding: 18) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Image(systemName: "key.fill").foregroundColor(.indigo)
                    Text("趣智账号").font(.subheadline.weight(.semibold))
                    Spacer()
                    if balance != nil {
                        Label("已登录", systemImage: "checkmark.circle.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundColor(.green)
                    }
                }
                if balance != nil {
                    // 已登录：只显示账号 + 退出/重新登录按钮，不再显示验证码表单
                    let acc = loadSavedAccount()
                    Text(maskPhone(acc?.telephone ?? phone))
                        .font(.subheadline.weight(.medium))
                    Text("余额和正在进行的洗浴已同步")
                        .font(.caption2).foregroundColor(.secondary)
                    HStack(spacing: 10) {
                        Button("刷新") { Task { await load() } }
                            .buttonStyle(GlassButtonStyle())
                        Button("退出登录") { logoutQzxy() }
                            .buttonStyle(GlassButtonStyle())
                    }
                } else {
                    Text("用手机号 + 短信验证码登录，登录后可查余额、正在洗浴和账单。")
                        .font(.caption2).foregroundColor(.secondary)

                    TextField("手机号", text: $phone)
                        .keyboardType(.phonePad)
                        .textContentType(.telephoneNumber)

                    HStack(spacing: 10) {
                        TextField("短信验证码", text: $smsCode)
                            .keyboardType(.numberPad)
                            .textContentType(.oneTimeCode)
                        Button {
                            Task { await sendCode() }
                        } label: {
                            if sendingCode {
                                ProgressView().scaleEffect(0.7)
                            } else {
                                Text(codeSent ? "重新发送" : "获取验证码")
                                    .font(.caption.weight(.semibold))
                                    .foregroundColor(.indigo)
                            }
                        }
                        .disabled(phone.count < 11 || sendingCode)
                    }

                    if let err = errorMessage {
                        Text(err).font(.caption2).foregroundColor(.red)
                    }

                    Button {
                        Task { await smsLogin() }
                    } label: {
                        if loggingIn {
                            ProgressView()
                        } else {
                            Text("登录").frame(maxWidth: .infinity)
                        }
                    }
                    .disabled(phone.count < 11 || smsCode.count < 4 || loggingIn)
                    .buttonStyle(GlassButtonStyle())
                }

                // 高级：手动填账号参数（从抓包/其他工具导出）
                DisclosureGroup("手动配置账号参数", isExpanded: $showManualConfig) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("从抓包或其他工具导出的趣智参数；一般用短信登录即可。")
                            .font(.caption2).foregroundColor(.secondary)
                        TextField("projectId", text: $projectIdStr).keyboardType(.numberPad)
                        TextField("userId", text: $userIdStr).keyboardType(.numberPad)
                        TextField("accountId", text: $accountIdStr).keyboardType(.numberPad)
                        TextField("loginCode (32位)", text: $loginCode)
                        TextField("手机号", text: $telephone).keyboardType(.phonePad)
                        Button {
                            Task { await saveAndLoad() }
                        } label: {
                            Text("保存并刷新").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(GlassButtonStyle())
                    }
                    .padding(.top, 6)
                }
                .font(.caption)
            }
        }
    }

    private func maskPhone(_ p: String) -> String {
        guard p.count == 11 else { return p }
        return String(p.prefix(3)) + "****" + String(p.suffix(4))
    }

    private func logoutQzxy() {
        UserDefaults.standard.removeObject(forKey: "qzxy.account")
        balance = nil
        usingOrders = []
        smsCode = ""
        codeSent = false
        // 清 QzxyClient 内存账号
        Task { await QzxyClient.shared.configure(QzxyAccount()) }
    }

    // MARK: 短信登录动作

    private func sendCode() async {
        sendingCode = true
        errorMessage = nil
        defer { sendingCode = false }
        do {
            try await QzxyClient.shared.sendSmsCode(phone: phone)
            codeSent = true
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func smsLogin() async {
        loggingIn = true
        errorMessage = nil
        defer { loggingIn = false }
        do {
            let acc = try await QzxyClient.shared.loginWithSms(phone: phone, code: smsCode)
            saveAccount(acc)
            await load()
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: 逻辑

    private func prefillForm() {
        guard let acc = loadSavedAccount() else { return }
        projectIdStr = String(acc.projectId)
        userIdStr = String(acc.userId)
        accountIdStr = String(acc.accountId)
        loginCode = acc.loginCode
        telephone = acc.telephone
        // 已登录过就把手机号回填到短信登录框，方便重新登录
        if phone.isEmpty { phone = acc.telephone }
    }

    private func load() async {
        loading = true
        errorMessage = nil
        defer { loading = false }

        let client = QzxyClient.shared
        var acc = await client.currentAccount()
        if acc == nil || acc?.isValid != true {
            if let saved = loadSavedAccount() {
                await client.configure(saved)
                acc = saved
            }
        }
        guard let acc, acc.isValid else {
            errorMessage = "请先配置趣智账号"
            return
        }

        do {
            balance = try await client.balance()
        } catch {
            errorMessage = error.localizedDescription
        }
        do {
            usingOrders = try await client.usingOrder()
        } catch {
            if errorMessage == nil { errorMessage = error.localizedDescription }
        }
    }

    private func saveAndLoad() async {
        guard let pid = Int(projectIdStr),
              let uid = Int(userIdStr),
              let aid = Int(accountIdStr) else {
            errorMessage = "projectId / userId / accountId 必须是数字"
            return
        }
        var acc = QzxyAccount()
        acc.projectId = pid
        acc.userId = uid
        acc.accountId = aid
        acc.loginCode = loginCode.trimmingCharacters(in: .whitespaces)
        acc.telephone = telephone.trimmingCharacters(in: .whitespaces)
        guard acc.isValid else {
            errorMessage = "请填全 loginCode 和手机号"
            return
        }
        saveAccount(acc)
        await QzxyClient.shared.configure(acc)
        await load()
    }

    /// 保存账号（短信登录后写入，下次打开自动登录）
    private func loadSavedAccount() -> QzxyAccount? {
        guard let data = UserDefaults.standard.data(forKey: "qzxy.account"),
              let acc = try? JSONDecoder().decode(QzxyAccount.self, from: data),
              acc.isValid else { return nil }
        return acc
    }

    private func saveAccount(_ acc: QzxyAccount) {
        guard let data = try? JSONEncoder().encode(acc) else { return }
        UserDefaults.standard.set(data, forKey: "qzxy.account")
    }
}
