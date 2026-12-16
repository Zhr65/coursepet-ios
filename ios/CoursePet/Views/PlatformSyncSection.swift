// MARK: - 课程平台同步（事务页作业列表内嵌段）
// 从设置页迁来：绑定入口放在作业页面里——点「学习通」账密登录、点「智慧树」扫码，
// 连接成功即拉取作业进列表。学习通/智慧树都由手机端直连（风控/WAF 拦服务器出口 IP），
// 凭据/会话只存手机 Keychain 不上传服务器；只同步自今天开始的作业，历史作业不导入。
// 依赖服务器模式入库（设置页填三项后可用）；回前台自动同步（3 分钟节流）。
import SwiftUI

struct PlatformSyncSection: View {
    @State private var platformAccounts: [AgentRemoteClient.PlatformAccountStatus] = []
    @State private var platformTip: String?
    @State private var platformBusy = false
    @State private var showUnbindConfirm = false
    @State private var showZhsUnbindConfirm = false
    @State private var showZhsQrSheet = false
    @State private var showCxQrSheet = false
    @State private var platformExpanded = false

    private var boundCount: Int { platformAccounts.count }

    /// 平台显示名 + SF Symbol
    private func platformIcon(_ platform: String) -> String {
        platform == "chaoxing" ? "book.closed.fill" : "leaf.fill"
    }
    private func platformColor(_ platform: String) -> Color {
        platform == "chaoxing" ? .orange : .green
    }
    private func platformName(_ platform: String) -> String {
        platform == "chaoxing" ? "学习通" : "智慧树"
    }

    var body: some View {
        // 一张可折叠的卡片：头部一行（图标 + 标题 + 绑定数 + 旋转箭头），
        // 点开才是各平台的状态与绑定/解绑按钮。之前平铺太丑、也没法收起。
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                    platformExpanded.toggle()
                }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "link.circle.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(.indigo)
                        .frame(width: 30, height: 30)
                        .background(Circle().fill(Color.indigo.opacity(0.12)))
                    VStack(alignment: .leading, spacing: 1) {
                        Text("课程平台绑定")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.primary)
                        Text(boundCount > 0 ? "已绑定 \(boundCount) 个平台" : "绑定学习通 / 智慧树，作业自动同步")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                    if boundCount > 0 {
                        Text("\(boundCount)")
                            .font(.caption.weight(.bold))
                            .foregroundColor(.indigo)
                            .frame(width: 20, height: 20)
                            .background(Circle().fill(Color.indigo.opacity(0.12)))
                    }
                    Image(systemName: "chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundColor(.secondary)
                        .rotationEffect(.degrees(platformExpanded ? 0 : -90))
                }
                .contentShape(Rectangle())
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
            }
            .buttonStyle(.plain)

            if platformExpanded {
                Divider().opacity(0.3).padding(.horizontal, 14)

                VStack(alignment: .leading, spacing: 10) {
                    // 学习通
                    platformRow(
                        platform: "chaoxing",
                        account: platformAccounts.first(where: { $0.platform == "chaoxing" }),
                        onBind: { showCxQrSheet = true },
                        onUnbind: { showUnbindConfirm = true }
                    )
                    // 智慧树
                    platformRow(
                        platform: "zhihuishu",
                        account: platformAccounts.first(where: { $0.platform == "zhihuishu" }),
                        onBind: { showZhsQrSheet = true },
                        onUnbind: { showZhsUnbindConfirm = true }
                    )

                    if let tip = platformTip {
                        Text(tip)
                            .font(.caption2)
                            .foregroundColor(tip.contains("失败") ? .red : .secondary)
                            .padding(.horizontal, 2)
                    }

                    Button {
                        refreshAssignmentsNow()
                    } label: {
                        HStack(spacing: 6) {
                            if platformBusy {
                                ProgressView().scaleEffect(0.6)
                            } else {
                                Image(systemName: "arrow.clockwise")
                                    .font(.caption.weight(.semibold))
                            }
                            Text("立即刷新作业")
                                .font(.caption.weight(.medium))
                        }
                        .foregroundColor(.indigo)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color.indigo.opacity(0.08)))
                    }
                    .buttonStyle(.plain)
                    .disabled(platformBusy || platformAccounts.isEmpty)
                }
                .padding(.horizontal, 14)
                .padding(.top, 10)
                .padding(.bottom, 12)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .background(GlassSurface(cornerRadius: 16, cheap: true))
        .alert("解绑学习通？", isPresented: $showUnbindConfirm) {
            Button("解绑", role: .destructive) { unbindChaoxing() }
            Button("取消", role: .cancel) { }
        } message: {
            Text("同步来的学习通作业会一并删除，手动添加的作业不受影响。")
        }
        .alert("解绑智慧树？", isPresented: $showZhsUnbindConfirm) {
            Button("解绑", role: .destructive) { unbindZhihuishu() }
            Button("取消", role: .cancel) { }
        } message: {
            Text("同步来的智慧树作业会一并删除，手动添加的作业不受影响。")
        }
        .onAppear {
            let server = AgentConfigStore.loadServerConfig()
            if server.isConfigured {
                Task { @MainActor in await reloadPlatformStatus(server: server) }
            }
        }
        .sheet(isPresented: $showZhsQrSheet) {
            ZhihuishuQRSheet { outcome in
                // 如实反馈：绑定成功但一门课都没拉到 / 作业为 0 / 接口报错，三种说法不一样
                if !outcome.error.isEmpty {
                    platformTip = "绑定成功，但拉作业失败：\(outcome.error)"
                } else if outcome.items.isEmpty {
                    platformTip = "绑定成功，但当前没有未提交的作业（作业已完成或老师未发布）"
                } else {
                    platformTip = "绑定成功，拉到 \(outcome.items.count) 条作业"
                }
                // 本地先合并一次：绑定即可见，不必等下次回前台
                AgentRemoteClient.mergeAssignments(outcome.items, onlyPrune: ["zhihuishu"])
                Task { @MainActor in
                    await AgentRemoteClient.syncAssignmentsIfNeeded(force: true)
                    await reloadPlatformStatus(server: AgentConfigStore.loadServerConfig())
                }
            }
        }
        .sheet(isPresented: $showCxQrSheet) {
            ChaoxingQRSheet { outcome in
                handleCxConfirmed(outcome)
            }
        }
    }

    // MARK: 学习通扫码确认后：合并 + 上报 + 刷状态
    private func handleCxConfirmed(_ outcome: ChaoxingClient.SyncOutcome) {
        platformTip = "绑定成功，今天的作业已进列表"
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        let server = AgentConfigStore.loadServerConfig()
        AgentRemoteClient.mergeAssignments(outcome.items, onlyPrune: ["chaoxing"])
        guard server.isConfigured else {
            platformTip = "扫码成功、作业已进手机，但需在设置页配置服务器模式才能入库"
            return
        }
        Task { @MainActor in
            let pushOk = await AgentRemoteClient.pushAssignments(
                baseURL: server.baseURL, username: server.username, password: server.password,
                platform: "chaoxing", platformUser: outcome.username.isEmpty ? "学习通用户" : outcome.username,
                items: outcome.items, complete: outcome.complete, error: "")
            await reloadPlatformStatus(server: server)
            if !pushOk {
                platformTip = "已同步到手机，但上报服务器失败（回前台会自动重试）"
            }
        }
    }

    // MARK: 已绑定状态行
    private func statusText(_ a: AgentRemoteClient.PlatformAccountStatus) -> String {
        switch a.status {
        case "ok": return "同步正常"
        case "auth_failed": return a.lastError.isEmpty ? "登录失效，请解绑后重新绑定" : a.lastError
        default: return a.lastError.isEmpty ? "同步异常" : a.lastError
        }
    }

    /// 一个平台的卡片行：未绑定→绑定按钮，已绑定→状态+解绑按钮。
    private func platformRow(platform: String, account: AgentRemoteClient.PlatformAccountStatus?,
                             onBind: @escaping () -> Void, onUnbind: @escaping () -> Void) -> some View {
        let tint = platformColor(platform)
        let name = platformName(platform)
        return HStack(spacing: 10) {
            Image(systemName: platformIcon(platform))
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(tint)
                .frame(width: 28, height: 28)
                .background(Circle().fill(tint.opacity(0.14)))

            if let acc = account {
                VStack(alignment: .leading, spacing: 1) {
                    Text("\(name) · \(acc.username)")
                        .font(.caption.weight(.semibold))
                        .foregroundColor(.primary)
                        .lineLimit(1)
                    Text(statusText(acc))
                        .font(.caption2)
                        .foregroundColor(acc.status == "ok" ? .secondary : .orange)
                        .lineLimit(1)
                }
                Spacer()
                Button(action: onUnbind) {
                    Text("解绑")
                        .font(.caption2.weight(.semibold))
                        .foregroundColor(.red)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(Color.red.opacity(0.10)))
                }
                .buttonStyle(.plain)
                .disabled(platformBusy)
            } else {
                Text(name)
                    .font(.caption.weight(.medium))
                    .foregroundColor(.primary)
                Spacer()
                Button(action: onBind) {
                    HStack(spacing: 4) {
                        Image(systemName: "qrcode")
                            .font(.caption2)
                        Text("绑定")
                            .font(.caption2.weight(.semibold))
                    }
                    .foregroundColor(.indigo)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(Color.indigo.opacity(0.10)))
                }
                .buttonStyle(.plain)
                .disabled(platformBusy)
            }
        }
    }

    private func reloadPlatformStatus(server: AgentConfigStore.ServerConfig) async {
        if let result = try? await AgentRemoteClient.fetchPlatformSync(
            baseURL: server.baseURL, username: server.username, password: server.password) {
            platformAccounts = result.accounts
        }
    }

    private func unbindChaoxing() {
        let server = AgentConfigStore.loadServerConfig()
        guard server.isConfigured else { return }
        platformBusy = true
        Task { @MainActor in
            defer { platformBusy = false }
            let ok = await AgentRemoteClient.unbindPlatformAccount(
                baseURL: server.baseURL, username: server.username,
                password: server.password, platform: "chaoxing")
            if ok {
                ChaoxingClient.Credentials.clear()
                await AgentRemoteClient.syncAssignmentsIfNeeded(force: true)
                await reloadPlatformStatus(server: server)
                platformTip = "已解绑，同步来的作业已清除"
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            } else {
                platformTip = "解绑失败：服务器暂时连不上"
            }
        }
    }

    private func unbindZhihuishu() {
        let server = AgentConfigStore.loadServerConfig()
        guard server.isConfigured else { return }
        platformBusy = true
        Task { @MainActor in
            defer { platformBusy = false }
            let ok = await AgentRemoteClient.unbindPlatformAccount(
                baseURL: server.baseURL, username: server.username,
                password: server.password, platform: "zhihuishu")
            if ok {
                AgentZhsClient.Credentials.clear()
                await AgentRemoteClient.syncAssignmentsIfNeeded(force: true)
                await reloadPlatformStatus(server: server)
                platformTip = "已解绑，同步来的作业已清除"
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            } else {
                platformTip = "解绑失败：服务器暂时连不上"
            }
        }
    }

    private func refreshAssignmentsNow() {
        let server = AgentConfigStore.loadServerConfig()
        guard server.isConfigured else { return }
        platformBusy = true
        platformTip = "正在刷新平台作业…"
        Task { @MainActor in
            defer { platformBusy = false }
            let ok = await AgentRemoteClient.refreshPlatformAssignments(
                baseURL: server.baseURL, username: server.username, password: server.password)
            await AgentRemoteClient.syncAssignmentsIfNeeded(force: true)
            await reloadPlatformStatus(server: server)
            platformTip = ok ? "已刷新，作业列表已更新" : "刷新失败：服务器暂时连不上"
        }
    }
}

// MARK: - 学习通扫码绑定（手机直连出码 + 轮询，二维码图官方 createqr 直出）
struct ChaoxingQRSheet: View {
    var onConfirmed: (ChaoxingClient.SyncOutcome) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var phase: Phase = .loading
    @State private var attempt = 0
    @State private var qrImage: UIImage?
    @State private var tip: String?

    enum Phase: Equatable { case loading, showing, scanned, syncing, expired, failed }

    var body: some View {
        VStack(spacing: 14) {
            Capsule().fill(Color.secondary.opacity(0.4)).frame(width: 36, height: 5).padding(.top, 10)
            Text("学习通扫码绑定").font(.headline)
            Text("用学习通 App 扫一扫，在手机上点确认登录").font(.subheadline).foregroundColor(.secondary)
            ZStack {
                // iOS 26 系统材质会在面板外画不受控的浅色边框（GlassSurface 同款），改纯色
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(Color(.systemBackground).opacity(0.85))
                    .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .fill(Color(.systemBackground).opacity(0.18)))
                    .overlay(
                        // 用 Rectangle().fill() 包一层：LinearGradient 同时符合 View 和 ShapeStyle，
                        // 两者在 iOS 16+ 都有 blendMode(_:)，直接链式调用会 ambiguous。
                        Rectangle()
                            .fill(LinearGradient(colors: [.white.opacity(0.30), .white.opacity(0.06),
                                                          .clear, .white.opacity(0.10)],
                                                 startPoint: .topLeading, endPoint: .bottomTrailing))
                            .blendMode(.plusLighter))
                    .overlay(
                        RoundedRectangle(cornerRadius: 22, style: .continuous)
                            .strokeBorder(
                                LinearGradient(colors: [.white.opacity(0.80), .white.opacity(0.14),
                                                        .white.opacity(0.32)],
                                               startPoint: .topLeading, endPoint: .bottomTrailing),
                                lineWidth: 1)
                    )
                    .shadow(color: .black.opacity(0.14), radius: 16, x: 4, y: 8)
                    .shadow(color: .black.opacity(0.05), radius: 6, x: -2, y: -3)
                    .frame(width: 248, height: 248)
                if let img = qrImage, phase == .showing || phase == .scanned {
                    Image(uiImage: img).resizable().interpolation(.none)
                        .scaledToFit().frame(width: 216, height: 216).clipShape(RoundedRectangle(cornerRadius: 4))
                    if phase == .scanned {
                        RoundedRectangle(cornerRadius: 4).fill(Color(.systemBackground).opacity(0.72)).frame(width: 216, height: 216)
                        VStack(spacing: 8) {
                            Image(systemName: "checkmark.circle.fill").font(.system(size: 40)).foregroundColor(.green)
                            Text("已扫码，请在手机上确认").font(.footnote)
                        }
                    }
                } else if phase == .loading {
                    ProgressView("正在获取二维码…")
                } else if phase == .syncing {
                    ProgressView("登录成功，正在拉取作业…")
                } else {
                    VStack(spacing: 10) {
                        Image(systemName: "exclamationmark.triangle").font(.system(size: 36)).foregroundColor(.orange)
                        Text(tip ?? "二维码已失效").font(.footnote).multilineTextAlignment(.center)
                            .padding(.horizontal, 24)
                        Button("重新获取") { attempt += 1 }
                            .buttonStyle(GlassButtonStyle(tint: .accentColor))
                    }
                }
            }
            if phase == .failed, let tip = tip {
                Text(tip).font(.caption).foregroundColor(.red).multilineTextAlignment(.center)
            }
            Spacer()
            Button("取消") { dismiss() }.foregroundStyle(.secondary).padding(.bottom, 16)
        }
        .presentationDetents([.large])
        .task(id: attempt) { await runFlow() }
    }

    private func runFlow() async {
        phase = .loading; tip = nil; qrImage = nil
        do {
            let session = try await ChaoxingClient.qrCreate()
            let (imgData, _) = try await URLSession.shared.data(from: ChaoxingClient.qrImageURL(session))
            qrImage = UIImage(data: imgData)
            phase = (qrImage == nil) ? .failed : .showing
            if qrImage == nil { tip = "二维码下载失败，请重新获取"; return }
            let deadline = Date().addingTimeInterval(150)
            while Date() < deadline {
                try await Task.sleep(nanoseconds: 2_000_000_000)
                let st = try await ChaoxingClient.qrPoll(session)
                switch st {
                case .waiting: continue
                case .scanned: phase = .scanned
                case .confirmed:
                    phase = .syncing
                    let outcome = await ChaoxingClient.syncAfterQR()
                    if outcome.error.isEmpty {
                        UINotificationFeedbackGenerator().notificationOccurred(.success)
                        onConfirmed(outcome)
                        dismiss()
                    } else {
                        phase = .failed; tip = outcome.error
                    }
                    return
                case .expired(let msg):
                    phase = .expired; tip = msg; return
                case .failed(let msg):
                    phase = .failed; tip = msg; return
                }
            }
            phase = .expired; tip = "二维码已过期，请重新获取"
        } catch {
            phase = .failed
            tip = error.localizedDescription
        }
    }
}
