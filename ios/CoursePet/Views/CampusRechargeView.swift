// MARK: - 校园充值页（电费 / 校园卡）
//
// 两个充值目标的差异（不是设计选择，是接口本身的差异）：
//
//   电费   只能「余额支付」→ 需要 6 位一卡通支付密码，从校园卡扣款
//   校园卡 支持支付宝 / 微信 WAP 支付 → 不碰密码，跳外部收银台
//
// 安全红线：支付密码只活在内存里，不落盘、不写 Keychain、不上日志，
// 页面关闭即销毁。这是新理 Lite 那句「仅用于本次支付，不会保存」的实际含义。
import SwiftUI

struct CampusRechargeView: View {
    enum Target { case electricity, card }

    let target: Target

    @ObservedObject private var store = CampusStore.shared
    @Environment(\.dismiss) private var dismiss

    /// 选中金额（0 = 自定义未填）
    @State private var amount: Double = 0
    @State private var customAmount: String = ""
    /// 支付密码（6 位）——只在内存
    @State private var payPwd: String = ""
    /// 校园卡充值的支付方式 code（01=支付宝 02=微信）；电费默认余额支付（balance）
    @State private var payMethod: String = "balance"
    @State private var busy = false
    @State private var resultText: String?
    @State private var resultOK = false
    @State private var amounts: [Double] = []
    @State private var payMethods: [(code: String, name: String)] = []
    /// 电费走 newcard 网页版（微信/支付宝）的弹层
    @State private var showWebPay = false

    @FocusState private var pwdFocused: Bool

    var body: some View {
        NavigationStack {
            ZStack {
                GlassBackdrop().ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 14) {
                        targetCard
                        amountSection
                        payMethodSection
                        if let r = resultText {
                            resultBanner(r)
                        }
                        confirmButton
                        Spacer(minLength: 20)
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 6)
                }
            }
            .navigationTitle(target == .electricity ? "充值电费" : "校园卡充值")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") {
                        payPwd = ""     // 关页立刻清密码
                        dismiss()
                    }
                }
            }
            .task { await loadOptions() }
            .dismissKeyboardOnTap()
            .sheet(isPresented: $showWebPay) {
                ElectricityWebPayView(kind: target == .electricity ? .electricity : .card) { ok in
                    if ok {
                        resultOK = true
                        resultText = "网页版支付已完成，正在刷新余额…"
                        Task {
                            await store.refreshAll(force: true)
                            await store.refreshCard()
                        }
                    }
                }
            }
        }
    }

    // MARK: 顶部：充到哪

    private var targetCard: some View {
        GlassCard(cornerRadius: 18, padding: 14) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("充值到")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                    Text(target == .electricity
                         ? (store.electricity?.roomLabel ?? "宿舍")
                         : (store.session?.realName.isEmpty == false
                            ? (store.session?.realName ?? "") : "校园卡"))
                        .font(.subheadline.weight(.semibold))
                    if target == .electricity, let e = store.electricity {
                        Text(String(format: "电价 %.2f 元/度 · 卡余额 ¥%.2f",
                                    e.price, e.cardBalance))
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 3) {
                    Text(target == .electricity ? "剩余电量" : "当前余额")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                    if target == .electricity {
                        // 数字动画：进页面时从小滚到当前值（用户要求"点进去后数字从较小的值变到现在的数字值"）
                        RollingNumber(value: store.electricity?.remaining ?? 0, unit: "度",
                                      tint: (store.electricity?.isLow ?? false) ? .orange : .indigo,
                                      fontSize: 22)
                    } else {
                        RollingNumber(value: store.card?.mainBalance ?? 0, unit: "元",
                                      tint: .indigo, fontSize: 22)
                    }
                }
            }
        }
    }

    // MARK: 金额

    private var amountSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("充值金额")
                .font(.caption.weight(.semibold))
                .foregroundColor(.secondary)
                .padding(.leading, 2)

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8),
                                GridItem(.flexible(), spacing: 8),
                                GridItem(.flexible(), spacing: 8)],
                      spacing: 8) {
                ForEach(amounts, id: \.self) { a in
                    amountChip(a)
                }
            }

            // 自定义金额
            GlassCard(cornerRadius: 14, padding: 12) {
                HStack(spacing: 10) {
                    Image(systemName: "pencil")
                        .font(.system(size: 13))
                        .foregroundColor(.secondary)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("其他金额")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                        TextField("输入金额", text: $customAmount)
                            .keyboardType(.decimalPad)
                            .font(.subheadline.weight(.medium))
                            .onChange(of: customAmount) { _ in
                                // 手动输入时取消档位选中
                                if let v = Double(customAmount), v > 0 {
                                    amount = v
                                } else {
                                    amount = 0
                                }
                            }
                    }
                    Spacer()
                    if target == .electricity, amount > 0, let e = store.electricity, e.price > 0 {
                        Text(String(format: "约 %.0f 度", amount / e.price))
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                }
            }
        }
    }

    private func amountChip(_ a: Double) -> some View {
        let selected = abs(amount - a) < 0.001 && customAmount.isEmpty
        return Button {
            amount = a
            customAmount = ""
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        } label: {
            VStack(spacing: 2) {
                Text(String(format: "¥%.0f", a))
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(selected ? .indigo : .primary)
                if target == .electricity, let e = store.electricity, e.price > 0 {
                    Text(String(format: "约 %.0f 度", a / e.price))
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 11)
            .background(
                // 选中态是纯色、未选中是玻璃板：两者类型不同（Color vs View），
                // 三元表达式拼不起来，改成 ZStack 叠放 + 不透明度切换。
                ZStack {
                    GlassSurface(cornerRadius: 12, cheap: true)
                        .opacity(selected ? 0 : 1)
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.indigo.opacity(0.12))
                        .opacity(selected ? 1 : 0)
                }
            )
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(selected ? Color.indigo : Color.clear, lineWidth: 1.5))
        }
        .buttonStyle(.plain)
    }

    // MARK: 支付方式

    private var payMethodSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("支付方式")
                .font(.caption.weight(.semibold))
                .foregroundColor(.secondary)
                .padding(.leading, 2)

            if target == .electricity {
                // 电费两种通道：
                // ① 余额支付（xllite 接口，需要 6 位一卡通密码，从校园卡余额扣）
                // ② 微信/支付宝（newcard 网页版——xllite 的 payMethods 只有余额支付，
                //    但学校校园卡网页版的 /utilities/config 返回 payWayList 含支付宝/微信）
                GlassCard(cornerRadius: 14, padding: 13) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 10) {
                            Image(systemName: "creditcard.fill")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundColor(.teal)
                                .frame(width: 30, height: 30)
                                .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(Color.teal.opacity(0.14)))
                            VStack(alignment: .leading, spacing: 1) {
                                Text("余额支付").font(.subheadline.weight(.medium))
                                Text("从校园卡余额扣款")
                                    .font(.caption2).foregroundColor(.secondary)
                            }
                            Spacer()
                            Image(systemName: payMethod == "balance" ? "checkmark.circle.fill" : "circle")
                                .foregroundColor(payMethod == "balance" ? .indigo : .secondary.opacity(0.4))
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { payMethod = "balance" }

                        Divider().opacity(0.4)
                        // 微信 / 支付宝：走校园卡网页版（newcard）
                        Button {
                            payMethod = "webpay"
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "qrcode")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundColor(.green)
                                    .frame(width: 30, height: 30)
                                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(Color.green.opacity(0.14)))
                                VStack(alignment: .leading, spacing: 1) {
                                    Text("微信 / 支付宝").font(.subheadline.weight(.medium))
                                    Text("打开校园卡网页版，用微信或支付宝付款")
                                        .font(.caption2).foregroundColor(.secondary)
                                }
                                Spacer()
                                Image(systemName: payMethod == "webpay" ? "checkmark.circle.fill" : "circle")
                                    .foregroundColor(payMethod == "webpay" ? .indigo : .secondary.opacity(0.4))
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        if payMethod == "balance" {
                            Divider().opacity(0.4)
                            HStack(spacing: 6) {
                                Image(systemName: "lock.fill")
                                    .font(.system(size: 10))
                                    .foregroundColor(.secondary)
                                Text("一卡通支付密码 · 仅用于本次支付，不会保存")
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                            }
                            payPwdField
                        }
                    }
                }
                if payMethod == "webpay" {
                    Text("点「下一步」会打开校园卡网页版电费页：登录后用微信/支付宝支付，付完自动回来。")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .padding(.horizontal, 2)
                }
            } else {
                GlassCard(cornerRadius: 14, padding: 13) {
                    VStack(spacing: 0) {
                        ForEach(payMethods, id: \.code) { m in
                            Button {
                                payMethod = m.code
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: m.name.contains("支付宝")
                                          ? "a.circle.fill" : "message.fill")
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundColor(m.name.contains("支付宝")
                                                         ? Color(red: 0.09, green: 0.47, blue: 1.0)
                                                         : Color(red: 0.03, green: 0.76, blue: 0.38))
                                        .frame(width: 30, height: 30)
                                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .fill(Color.secondary.opacity(0.10)))
                                    Text(m.name).font(.subheadline)
                                    Spacer()
                                    Image(systemName: payMethod == m.code
                                          ? "checkmark.circle.fill" : "circle")
                                        .foregroundColor(payMethod == m.code ? .indigo : .secondary.opacity(0.4))
                                }
                                .padding(.vertical, 7)
                            }
                            .buttonStyle(.plain)
                            if m.code != payMethods.last?.code {
                                Divider().opacity(0.4)
                            }
                        }
                    }
                }
            }
        }
    }

    /// 6 位密码格：点一下聚焦到隐藏输入框
    private var payPwdField: some View {
        ZStack {
            // 真正接收输入的透明字段
            TextField("", text: $payPwd)
                .keyboardType(.numberPad)
                .focused($pwdFocused)
                .opacity(0.01)
                .frame(height: 44)
                .onChange(of: payPwd) { newValue in
                    // 只留数字，最多 6 位
                    let digits = newValue.filter(\.isNumber)
                    if digits.count > 6 {
                        payPwd = String(digits.prefix(6))
                    } else if digits != newValue {
                        payPwd = digits
                    }
                }
            HStack(spacing: 6) {
                ForEach(0..<6, id: \.self) { i in
                    let filled = payPwd.count > i
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.secondary.opacity(0.07))
                        .frame(height: 44)
                        .overlay(
                            Group {
                                if filled {
                                    Circle().fill(Color.primary).frame(width: 8, height: 8)
                                }
                            }
                        )
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .stroke(pwdFocused && payPwd.count == i ? Color.indigo : Color.clear,
                                    lineWidth: 1.5))
                }
            }
            .allowsHitTesting(false)
        }
        .contentShape(Rectangle())
        .onTapGesture { pwdFocused = true }
    }

    // MARK: 结果 & 确认

    private func resultBanner(_ text: String) -> some View {
        HStack(spacing: 7) {
            Image(systemName: resultOK ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundColor(resultOK ? .green : .orange)
            Text(text)
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(11)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill((resultOK ? Color.green : Color.orange).opacity(0.10)))
    }

    private var confirmButton: some View {
        // 余额支付需要 6 位密码；网页版微信/支付宝不需要密码
        let isWebPay = target == .electricity && payMethod == "webpay"
        let needsPwd = target == .electricity && !isWebPay
        let enabled = amount > 0 && !busy && (!needsPwd || payPwd.count == 6)
        let payName: String = {
            if target == .card { return "支付宝/微信支付" }
            if isWebPay { return "微信/支付宝" }
            return "余额支付"
        }()
        return Button(action: submit) {
            HStack(spacing: 8) {
                if busy { ProgressView().tint(.white).scaleEffect(0.85) }
                Text(busy ? "提交中…" : String(format: "下一步 · ¥%.2f · %@", amount, payName))
                    .fontWeight(.semibold)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(enabled ? Color.indigo : Color.gray.opacity(0.35)))
            .foregroundColor(.white)
        }
        .disabled(!enabled)
    }

    // MARK: - 逻辑

    private func loadOptions() async {
        guard let token = store.session?.accessToken, !token.isEmpty else { return }
        if target == .electricity {
            amounts = store.electricity?.amountOptions ?? []
            if amounts.isEmpty { amounts = [30, 50, 60] }
        } else {
            if let cfg = try? await CampusAPI.shared.fetchCardRechargeConfig(token: token) {
                amounts = cfg.amounts.isEmpty ? [50, 100, 200] : cfg.amounts
                // 只留能用名字显示的两种
                payMethods = cfg.payMethods.filter {
                    $0.name.contains("支付宝") || $0.name.contains("微信")
                }
                if payMethods.isEmpty {
                    payMethods = [("01", "支付宝"), ("02", "微信")]
                }
                payMethod = payMethods.first?.code ?? "01"
            } else {
                amounts = [50, 100, 200]
                payMethods = [("01", "支付宝"), ("02", "微信")]
            }
        }
        if amount == 0, let first = amounts.first { amount = first }
    }

    private func submit() {
        guard amount > 0, !busy else { return }

        // 电费「微信/支付宝」、校园卡充值 → 都走 newcard 网页版（学校支持微信/支付宝）
        if (target == .electricity && payMethod == "webpay") || target == .card {
            showWebPay = true
            return
        }

        // 电费余额支付：xllite 下单接口尚未开放，如实告知并给出网页版出口
        busy = true
        resultText = nil
        Task {
            try await Task.sleep(nanoseconds: 200_000_000)
            await MainActor.run {
                busy = false
                resultOK = false
                resultText = "余额支付暂未开放，请选择「微信/支付宝」在校园卡网页版支付。"
                payPwd = ""
            }
        }
    }
}
