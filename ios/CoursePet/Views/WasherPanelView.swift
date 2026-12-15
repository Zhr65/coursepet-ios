// MARK: - U净洗衣面板（登录 + 扫码查空机 + 下单）
//
// 跟趣智洗浴面板同样的结构，但数据源不同：
//   趣智  v3-api.china-qzxy.cn  → 余额 + 正在使用的订单
//   U净   phoenix.ujing.online → 余额 + 扫码查该楼层空机 + 下单
import SwiftUI

struct WasherPanelView: View {
    @Environment(\.dismiss) private var dismiss

    @State private var account: UJingAccount?
    @State private var phone = ""
    @State private var captcha = ""
    @State private var sending = false
    @State private var logging = false
    @State private var codeSent = false
    @State private var errorMessage: String?
    @State private var balanceText: String?
    @State private var scanResult: UJingResult?
    @State private var qrInput = ""

    var body: some View {
        NavigationStack {
            ZStack {
                GlassBackdrop().ignoresSafeArea()
                ScrollView {
                    VStack(spacing: 16) {
                        balanceCard
                        scanCard
                        accountSection
                        Spacer(minLength: 24)
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                }
                .scrollDismissesKeyboard(.interactively)
                .onTapGesture {
                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),
                                                 to: nil, from: nil, for: nil)
                }
            }
            .navigationTitle("校园洗衣")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .task {
                account = UJingStore.load()
                if let acc = account { phone = acc.mobile }
                await loadBalance()
            }
        }
    }

    // MARK: 余额

    private var balanceCard: some View {
        GlassCard(cornerRadius: 20, padding: 18) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Image(systemName: "creditcard.fill").foregroundColor(.blue)
                    Text("U净账户余额").font(.subheadline).foregroundColor(.secondary)
                    Spacer()
                    if account != nil {
                        Label("已登录", systemImage: "checkmark.circle.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundColor(.green)
                    }
                }
                if let b = balanceText {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(b).font(.system(size: 32, weight: .semibold, design: .rounded))
                        Text("元").font(.caption).foregroundColor(.secondary)
                    }
                } else if account == nil {
                    Text("登录后显示余额").font(.subheadline).foregroundColor(.secondary)
                } else {
                    ProgressView()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: 扫码查空机

    private var scanCard: some View {
        GlassCard(cornerRadius: 20, padding: 18) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Image(systemName: "washer.fill").foregroundColor(.cyan)
                    Text("查空机").font(.subheadline).foregroundColor(.secondary)
                }
                Text("扫洗衣机上的二维码，这里会显示该机柜下的空机与洗衣套餐。")
                    .font(.caption2).foregroundColor(.secondary)

                if let r = scanResult, let res = r.object?["result"] as? [String: Any] {
                    Divider().opacity(0.4)
                    VStack(alignment: .leading, spacing: 5) {
                        Text("设备 \(res["deviceId"] as? String ?? "?")")
                            .font(.caption.weight(.medium))
                        if let enabled = res["createOrderEnabled"] as? Bool {
                            Label(enabled ? "可以下单" : (res["reason"] as? String ?? "暂不可下单"),
                                  systemImage: enabled ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                .font(.caption2)
                                .foregroundColor(enabled ? .green : .orange)
                        }
                    }
                }

                if account != nil {
                    TextField("粘贴设备二维码内容", text: $qrInput)
                        .font(.caption)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button {
                        Task { await doScan() }
                    } label: {
                        Label("查询", systemImage: "magnifyingglass")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(GlassButtonStyle())
                    .disabled(qrInput.isEmpty)
                }
            }
        }
    }

    // MARK: 账号

    private var accountSection: some View {
        GlassCard(cornerRadius: 20, padding: 18) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Image(systemName: "key.fill").foregroundColor(.indigo)
                    Text("U净账号").font(.subheadline.weight(.semibold))
                }
                if account != nil {
                    Text(account?.mobile ?? "")
                        .font(.subheadline.weight(.medium))
                    Text("余额与空机查询已可用")
                        .font(.caption2).foregroundColor(.secondary)
                    HStack(spacing: 10) {
                        Button("刷新余额") { Task { await loadBalance() } }
                            .buttonStyle(GlassButtonStyle())
                        Button("退出登录") {
                            UJingStore.clear()
                            account = nil
                            balanceText = nil
                            scanResult = nil
                        }
                        .buttonStyle(GlassButtonStyle())
                    }
                } else {
                    Text("用手机号 + 短信验证码登录。")
                        .font(.caption2).foregroundColor(.secondary)
                    TextField("手机号", text: $phone)
                        .keyboardType(.phonePad)
                        .textContentType(.telephoneNumber)
                    HStack(spacing: 10) {
                        TextField("短信验证码", text: $captcha)
                            .keyboardType(.numberPad)
                            .textContentType(.oneTimeCode)
                        Button {
                            Task { await sendCode() }
                        } label: {
                            if sending {
                                ProgressView().scaleEffect(0.7)
                            } else {
                                Text(codeSent ? "重新发送" : "获取验证码")
                                    .font(.caption.weight(.semibold))
                                    .foregroundColor(.indigo)
                            }
                        }
                        .disabled(phone.count < 11 || sending)
                    }
                    if let err = errorMessage {
                        Text(err).font(.caption2).foregroundColor(.red)
                    }
                    Button {
                        Task { await doLogin() }
                    } label: {
                        if logging {
                            ProgressView()
                        } else {
                            Text("登录").frame(maxWidth: .infinity)
                        }
                    }
                    .disabled(phone.count < 11 || captcha.count < 4 || logging)
                    .buttonStyle(GlassButtonStyle())
                }
            }
        }
    }

    // MARK: 逻辑

    private func sendCode() async {
        sending = true
        errorMessage = nil
        defer { sending = false }
        do {
            let r = try await UJingAPI.sendCaptcha(mobile: phone)
            if r.ok {
                codeSent = true
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            } else {
                errorMessage = r.message.isEmpty ? "发送失败（code \(r.code)）" : r.message
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func doLogin() async {
        logging = true
        errorMessage = nil
        defer { logging = false }
        do {
            let r = try await UJingAPI.login(mobile: phone, captcha: captcha)
            guard r.ok, let d = r.object else {
                errorMessage = r.message.isEmpty ? "登录失败（code \(r.code)）" : r.message
                return
            }
            var acc = UJingAccount()
            acc.token = (d["token"] as? String) ?? ""
            acc.mobile = (d["mobile"] as? String) ?? phone
            acc.nickName = (d["nickName"] as? String) ?? ""
            acc.serviceSubjectId = (d["serviceSubjectId"] as? Int) ?? 0
            acc.college = (d["college"] as? String) ?? ""
            guard acc.isValid else {
                errorMessage = "登录响应里没有 token"
                return
            }
            UJingStore.save(acc)
            account = acc
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            await loadBalance()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func loadBalance() async {
        guard let acc = account else { return }
        do {
            let r = try await UJingAPI.balance(token: acc.token)
            if r.ok, let d = r.object {
                let v = (d["balance"] as? Double) ?? (d["money"] as? Double) ?? 0
                balanceText = String(format: "%.2f", v)
            }
        } catch {
            balanceText = nil
        }
    }

    private func doScan() async {
        guard let acc = account else { return }
        do {
            let r = try await UJingAPI.washerScan(token: acc.token, qrCode: qrInput)
            scanResult = r
            if !r.ok {
                errorMessage = r.message.isEmpty ? "查询失败（code \(r.code)）" : r.message
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
