// MARK: - 校园扫码流程页
//
// 扫完码之后去哪里。2026-12-15 起改成**真正执行**：扫到 U净 洗衣码就直接查设备，
// 扫到趣智洗浴码就查该设备与账户状态，不再只显示"下一步说明"。
//
// 三条流程：
//   洗浴（趣智）：/account/wallet/money 余额 + 正在使用的订单
//   洗衣（U净）：devices/scanWasherCode → 设备信息 + app/washer/devices/program/info 套餐
//   吹风（U净）：BLE 直连，需要逆向 hairdryer_ble_protocol —— 这里只做识别与说明
import SwiftUI

struct CampusFlowView: View {
    let flow: CampusFlow
    let content: String

    @Environment(\.dismiss) private var dismiss
    @State private var loading = false
    @State private var errorText: String?
    @State private var deviceInfo: [String: Any]?
    @State private var programs: [WashProgram] = []
    @State private var balanceText: String?

    var body: some View {
        NavigationStack {
            ZStack {
                GlassBackdrop().ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 16) {
                        headerCard
                        parsedCard
                        if loading {
                            ProgressView("正在查询…").padding(.vertical, 20)
                        }
                        if let dev = deviceInfo {
                            deviceCard(dev)
                        }
                        if !programs.isEmpty {
                            programsCard
                        }
                        if let b = balanceText {
                            balanceCard(b)
                        }
                        if let e = errorText {
                            errorCard(e)
                        }
                        nextStepCard
                        Spacer(minLength: 20)
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                }
            }
            .navigationTitle(flow.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") {
                        CampusQRRouter.shared.finishFlow()
                        dismiss()
                    }
                }
            }
            .task { await run() }
        }
    }

    // MARK: 顶部

    private var headerCard: some View {
        GlassCard(cornerRadius: 20, padding: 18) {
            VStack(spacing: 10) {
                Image(systemName: flow.icon)
                    .font(.system(size: 34, weight: .light))
                    .foregroundColor(.indigo)
                    .frame(width: 66, height: 66)
                    .background(Circle().fill(Color.indigo.opacity(0.12)))
                Text(flow.title)
                    .font(.headline)
                Text(flow.subtitle)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            .frame(maxWidth: .infinity)
        }
    }

    // MARK: 二维码解析结果

    private var parsedCard: some View {
        GlassCard(cornerRadius: 16, padding: 14) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "qrcode")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Text("扫码内容")
                        .font(.caption.weight(.medium))
                        .foregroundColor(.secondary)
                    Spacer()
                }
                Text(content.isEmpty ? "（无内容）" : content)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundColor(.primary)
                    .lineLimit(4)
                    .truncationMode(.middle)
                    .textSelection(.enabled)

                if let deviceID = Self.extractDeviceID(content) {
                    Divider().opacity(0.4)
                    HStack(spacing: 6) {
                        Text("设备编号")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                        Text(deviceID)
                            .font(.system(size: 13, weight: .semibold, design: .monospaced))
                            .foregroundColor(.indigo)
                        Spacer()
                        Button {
                            UIPasteboard.general.string = deviceID
                            UINotificationFeedbackGenerator().notificationOccurred(.success)
                        } label: {
                            Image(systemName: "doc.on.doc")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                }
            }
        }
    }

    // MARK: 设备信息

    private func deviceCard(_ dev: [String: Any]) -> some View {
        GlassCard(cornerRadius: 16, padding: 14) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Image(systemName: "washer.fill").foregroundColor(.cyan)
                    Text("设备状态").font(.caption.weight(.semibold)).foregroundColor(.secondary)
                    Spacer()
                    if let enabled = dev["createOrderEnabled"] as? Bool {
                        Text(enabled ? "可下单" : "不可下单")
                            .font(.caption2.weight(.bold))
                            .foregroundColor(enabled ? .green : .orange)
                    }
                }
                if let reason = dev["reason"] as? String, !reason.isEmpty {
                    Text(reason).font(.caption2).foregroundColor(.secondary)
                }
                if let id = dev["deviceId"] as? String {
                    row("设备 ID", id)
                }
                if let t = dev["deviceTypeId"] as? Int {
                    row("类型", t == 1 ? "洗衣机" : (t == 2 ? "烘干机" : "设备 \(t)"))
                }
            }
        }
    }

    private func row(_ k: String, _ v: String) -> some View {
        HStack {
            Text(k).font(.caption2).foregroundColor(.secondary)
            Spacer()
            Text(v).font(.caption.weight(.medium)).foregroundColor(.primary).lineLimit(1)
        }
    }

    // MARK: 洗衣套餐

    /// 套餐条目（强类型：Dictionary 不是 Hashable，不能直接 ForEach(id: \.self)）
    private struct WashProgram: Identifiable {
        let id = UUID()
        let name: String
        let price: Double
    }

    private var programsCard: some View {
        GlassCard(cornerRadius: 16, padding: 14) {
            VStack(alignment: .leading, spacing: 8) {
                Text("可选套餐").font(.caption.weight(.semibold)).foregroundColor(.secondary)
                ForEach(programs) { p in
                    HStack {
                        Text(p.name).font(.caption)
                        Spacer()
                        if p.price > 0 {
                            Text(String(format: "¥%.2f", p.price))
                                .font(.caption.weight(.bold)).foregroundColor(.indigo)
                        }
                    }
                    .padding(.vertical, 2)
                    if p.id != programs.last?.id {
                        Divider().opacity(0.3)
                    }
                }
            }
        }
    }

    private func balanceCard(_ b: String) -> some View {
        GlassCard(cornerRadius: 16, padding: 14) {
            HStack {
                Image(systemName: "yuan.sign.circle.fill").foregroundColor(.cyan)
                Text("账户余额").font(.caption).foregroundColor(.secondary)
                Spacer()
                Text("\(b) 元").font(.subheadline.weight(.bold)).foregroundColor(.indigo)
            }
        }
    }

    private func errorCard(_ e: String) -> some View {
        HStack(spacing: 7) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.caption).foregroundColor(.orange)
            Text(e).font(.caption).foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(11)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(Color.orange.opacity(0.10)))
    }

    // MARK: 下一步

    private var nextStepCard: some View {
        GlassCard(cornerRadius: 16, padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                Text("下一步")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.secondary)

                switch flow {
                case .shower:
                    step("qrcode.viewfinder",
                         "已识别趣智洗浴设备",
                         "登录趣智账号后可查余额与正在进行的洗浴（学校页 → 洗浴）")
                case .washer:
                    step("washer.fill",
                         "已识别 U净 洗衣设备",
                         "登录 U净 账号后可查该机柜空机并下单（学校页 → 洗衣）")
                case .hairdryer:
                    step("antenna.radiowaves.left.and.right",
                         "已识别 U净 吹风设备",
                         "吹风机走蓝牙直连，首次连接需要授权蓝牙权限")
                }
            }
        }
    }

    private func step(_ icon: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(.indigo)
                .frame(width: 26, height: 26)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.indigo.opacity(0.12)))
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.medium))
                Text(detail)
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
    }

    // MARK: 执行

    private func run() async {
        switch flow {
        case .washer:
            await runWasher()
        case .shower:
            await runShower()
        case .hairdryer:
            break   // BLE，暂不自动执行
        }
    }

    private func runWasher() async {
        guard let acc = UJingStore.load() else {
            errorText = "还没登录 U净 账号。到「学校 → 洗衣」用手机号 + 短信验证码登录，登录后回来再扫一次。"
            return
        }
        loading = true
        defer { loading = false }
        do {
            let r = try await UJingAPI.washerScan(token: acc.token, qrCode: content)
            guard r.ok else {
                errorText = r.message.isEmpty ? "U净 查询失败（code \(r.code)）" : r.message
                return
            }
            guard let res = r.object?["result"] as? [String: Any] else {
                errorText = "U净 返回里没有设备信息"
                return
            }
            deviceInfo = res
            if let deviceId = res["deviceId"] as? String {
                let p = try await UJingAPI.washerPrograms(token: acc.token, deviceID: deviceId)
                if p.ok {
                    let arr = (p.object?["deviceWashModel"] as? [[String: Any]]) ?? []
                    programs = arr.map { raw in
                        WashProgram(
                            name: (raw["name"] as? String) ?? (raw["modelName"] as? String) ?? "套餐",
                            price: (raw["price"] as? Double) ?? (raw["amount"] as? Double) ?? 0)
                    }
                }
            }
        } catch {
            errorText = error.localizedDescription
        }
    }

    private func runShower() async {
        guard let acc = await QzxyClient.shared.currentAccount(), acc.isValid else {
            errorText = "还没登录趣智 账号。到「学校 → 洗浴」用手机号 + 短信验证码登录。"
            return
        }
        loading = true
        defer { loading = false }
        do {
            let wallet = try await QzxyClient.shared.balance()
            balanceText = String(format: "%.2f", wallet.balance)
        } catch {
            errorText = error.localizedDescription
        }
    }

    // MARK: 解析

    /// 从二维码内容里抠设备编号。
    /// 见过的真实格式：
    ///   吹风：`type=Ujing&uuid=<36位>`
    ///   U净洗衣：`https://phoenix.ujing.online/...` 或裸设备号
    static func extractDeviceID(_ content: String) -> String? {
        let s = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        if let r = s.range(of: "uuid=") {
            let tail = s[r.upperBound...]
            let id = tail.prefix { $0 != "&" && !$0.isWhitespace }
            if !id.isEmpty { return String(id) }
        }
        for key in ["deviceNo=", "deviceId=", "devNo=", "equipmentNo=", "qrCode="] {
            if let r = s.range(of: key) {
                let tail = s[r.upperBound...]
                let id = tail.prefix { $0 != "&" && !$0.isWhitespace }
                if !id.isEmpty { return String(id) }
            }
        }
        if !s.contains("=") && !s.contains("/") && s.count >= 4 && s.count <= 40 {
            return s
        }
        return nil
    }
}
