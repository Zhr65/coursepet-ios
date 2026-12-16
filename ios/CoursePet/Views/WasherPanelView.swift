// MARK: - U净洗衣面板（登录 + 门店空机看板 + 扫码查设备）
//
// 数据源：phoenix.ujing.online（协议见 UJingAPI.swift 注释）
//
// 2026-12-16 修正：
//   · 余额路径错了（account/wallet/balance 不存在）→ 改 bill/user/balance?serviceSubjectId=
//     （之前页面一直在转圈，就是因为打到了 404）
//   · 新增「楼栋空闲看板」：stores/near?keyword=<店名>，data.storeInfo[] 里
//     category 1=洗衣机 2=烘干机，access=空闲数、num=总数。这是 U净 官方看板的数据源。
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
    @State private var buildingInput = ""
    @State private var boards: [StoreBoard] = []
    @State private var boardError: String?

    /// 一条门店看板行（storeInfo 的一条）
    struct StoreBoard: Identifiable {
        let id = UUID()
        let storeName: String
        let washerFree: Int
        let washerTotal: Int
        let dryerFree: Int
        let dryerTotal: Int
    }

    var body: some View {
        NavigationStack {
            ZStack {
                GlassBackdrop().ignoresSafeArea()
                ScrollView {
                    VStack(spacing: 16) {
                        balanceCard
                        boardCard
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
                await loadBoard()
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

    // MARK: 楼栋空机看板

    private var boardCard: some View {
        GlassCard(cornerRadius: 20, padding: 18) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Image(systemName: "building.2.fill").foregroundColor(.orange)
                    Text("楼栋空闲洗衣机").font(.subheadline).foregroundColor(.secondary)
                }
                Text("输入楼栋名（如 5号楼 / 13栋）查这栋楼还有几台空闲洗衣机、烘干机。")
                    .font(.caption2).foregroundColor(.secondary)

                if account == nil {
                    Text("登录后可用").font(.caption2).foregroundColor(.secondary)
                } else {
                    HStack(spacing: 8) {
                        TextField("楼栋名（如 5号楼）", text: $buildingInput)
                            .font(.caption)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        Button("查询") { Task { await loadBoard() } }
                            .font(.caption.weight(.semibold))
                            .disabled(buildingInput.isEmpty)
                    }
                    if let e = boardError {
                        Text(e).font(.caption2).foregroundColor(.red)
                    }
                    ForEach(boards) { b in
                        Divider().opacity(0.4)
                        VStack(alignment: .leading, spacing: 6) {
                            Text(b.storeName).font(.caption.weight(.semibold))
                            HStack(spacing: 14) {
                                // 洗衣机
                                VStack(alignment: .leading, spacing: 1) {
                                    Text("洗衣机").font(.caption2).foregroundColor(.secondary)
                                    HStack(alignment: .firstTextBaseline, spacing: 2) {
                                        Text("\(b.washerFree)")
                                            .font(.system(size: 20, weight: .bold, design: .rounded))
                                            .foregroundColor(b.washerFree > 0 ? .green : .red)
                                        Text("/ \(b.washerTotal)")
                                            .font(.caption2).foregroundColor(.secondary)
                                    }
                                }
                                // 烘干机
                                VStack(alignment: .leading, spacing: 1) {
                                    Text("烘干机").font(.caption2).foregroundColor(.secondary)
                                    HStack(alignment: .firstTextBaseline, spacing: 2) {
                                        Text("\(b.dryerFree)")
                                            .font(.system(size: 20, weight: .bold, design: .rounded))
                                            .foregroundColor(b.dryerFree > 0 ? .green : .red)
                                        Text("/ \(b.dryerTotal)")
                                            .font(.caption2).foregroundColor(.secondary)
                                    }
                                }
                                Spacer()
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: 扫码查设备

    private var scanCard: some View {
        GlassCard(cornerRadius: 20, padding: 18) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Image(systemName: "washer.fill").foregroundColor(.cyan)
                    Text("扫码查设备").font(.subheadline).foregroundColor(.secondary)
                }
                Text("扫洗衣机上的二维码，这里会显示设备信息与洗衣套餐。")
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
                        Button("刷新") { Task { await loadBalance(); await loadBoard() } }
                            .buttonStyle(GlassButtonStyle())
                        Button("退出登录") {
                            UJingStore.clear()
                            account = nil
                            balanceText = nil
                            scanResult = nil
                            boards = []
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
            await loadBoard()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func loadBalance() async {
        guard let acc = account else { return }
        do {
            let r = try await UJingAPI.balance(token: acc.token,
                                               subjectID: acc.serviceSubjectId)
            if r.ok, let d = r.object {
                // 余额单位是「分」→ 元
                let fen = (d["rechargeBalance"] as? Double) ?? (d["channelBalance"] as? Double) ?? 0
                balanceText = String(format: "%.2f", fen / 100.0)
            } else if !r.ok {
                errorMessage = r.message.isEmpty ? "余额查询失败（code \(r.code)）" : r.message
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// 楼栋空机看板：stores/near?keyword=<店名>
    private func loadBoard() async {
        guard let acc = account else { return }
        let kw = buildingInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !kw.isEmpty else { return }
        boardError = nil
        do {
            let r = try await UJingAPI.storesNear(token: acc.token, keyword: kw)
            guard r.ok else {
                boardError = r.message.isEmpty ? "查询失败（code \(r.code)）" : r.message
                return
            }
            let infos = (r.object?["storeInfo"] as? [[String: Any]]) ?? []
            // 结构兼容两种：① storeInfo[] 每项是一条设备行（直接带 category/access/num，
            // 店名在 storeName/name）；② storeInfo[] 每项是门店，下挂 devices[]。
            // 文档原话「从 storeInfo[] 按 category 1/2 拼洗衣机/烘干机组」更像 ①。
            var byStore: [String: StoreBoard] = [:]
            for info in infos {
                let storeName = (info["storeName"] as? String)
                    ?? (info["name"] as? String) ?? kw
                let cat = (info["category"] as? Int) ?? 0
                let access = (info["access"] as? Int) ?? 0
                let num = (info["num"] as? Int) ?? 0
                if cat == 1 || cat == 2 {
                    // 形态 ①：整条就是设备行
                    let cur = byStore[storeName] ?? StoreBoard(
                        storeName: storeName, washerFree: 0, washerTotal: 0,
                        dryerFree: 0, dryerTotal: 0)
                    byStore[storeName] = StoreBoard(
                        storeName: storeName,
                        washerFree: cur.washerFree + (cat == 1 ? access : 0),
                        washerTotal: cur.washerTotal + (cat == 1 ? num : 0),
                        dryerFree: cur.dryerFree + (cat == 2 ? access : 0),
                        dryerTotal: cur.dryerTotal + (cat == 2 ? num : 0))
                } else {
                    // 形态 ②：门店下挂 devices[]
                    let items = (info["devices"] as? [[String: Any]])
                        ?? (info["deviceInfo"] as? [[String: Any]]) ?? []
                    var wasFree = 0, wasTotal = 0, dryFree = 0, dryTotal = 0
                    for it in items {
                        let c = (it["category"] as? Int) ?? 0
                        let a = (it["access"] as? Int) ?? 0
                        let n = (it["num"] as? Int) ?? 0
                        if c == 1 { wasFree += a; wasTotal += n }
                        else if c == 2 { dryFree += a; dryTotal += n }
                    }
                    byStore[storeName] = StoreBoard(
                        storeName: storeName, washerFree: wasFree, washerTotal: wasTotal,
                        dryerFree: dryFree, dryerTotal: dryTotal)
                }
            }
            boards = byStore.values.sorted { $0.storeName < $1.storeName }
            if boards.isEmpty {
                boardError = "没找到「\(kw)」的门店（店名要跟 U净 上的一致，比如 5号楼）"
            }
        } catch {
            boardError = error.localizedDescription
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
