// MARK: - 登录页（用户名密码 + 邀请码注册）
// App 启动时：AuthStore.isLoggedIn == false → 显示本页
// 登录成功 → 存 AuthTokens 进 Keychain → 自动进入主页
//
// 设计取舍：Sign in with Apple 按钮已移除。
//   原因：SideStore 用个人免费 Apple ID 重签包拿不到 applesignin entitlement
//   （Apple 付费 Developer 限制），点了会红字报错「重签丢权限」。
//   留着按钮 = 误导每个新用户，删了 = 引导用账号密码。
//
// 服务器地址展示已改：不再显示完整 URL（避免把开发者服务器 IP 泄露给所有安装者），
//   改成 "已配置 ✅ / 未配置 ⚠️" + 跳设置页。
import SwiftUI

struct LoginView: View {

    @StateObject private var server = ServerConfigState()    // 从 AgentConfigStore 读当前服务器地址

    @State private var username = ""
    @State private var password = ""
    @State private var inviteCode = ""                       // 注册时填的邀请码
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var isRegister = false                    // false=登录 / true=注册
    @State private var showServerConfig = false              // 登录页内直接改服务器地址（不用跳设置页）

    /// 登录成功后通知外层（ContentView）切换到主页
    var onLoggedIn: () -> Void
    /// 点击"游客模式"：进入端侧模式，不拦登录墙（下次启动还会回到登录页直到真正登录）
    var onSkipped: () -> Void

    var body: some View {
        ZStack {
            // 渐变背景（和养成页同色系）
            LinearGradient(colors: [.yellow.opacity(0.15), .orange.opacity(0.15), .pink.opacity(0.15)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
                .ignoresSafeArea()

            VStack(spacing: 28) {
                // 🐾 品牌区
                VStack(spacing: 12) {
                    Image(systemName: "pawprint.circle.fill")
                        .resizable().frame(width: 64, height: 64)
                        .foregroundStyle(.orange)
                    Text("CoursePet")
                        .font(.largeTitle.bold())
                    Text("口袋宠物管家")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 40)

                // 📝 用户名密码登录
                VStack(spacing: 12) {
                    TextField("用户名", text: $username)
                        .textFieldStyle(.roundedBorder)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("密码", text: $password)
                        .textFieldStyle(.roundedBorder)

                    if isRegister {
                        VStack(alignment: .leading, spacing: 4) {
                            TextField("邀请码", text: $inviteCode)
                                .textFieldStyle(.roundedBorder)
                                .textInputAutocapitalization(.characters)
                                .autocorrectionDisabled()
                            Text("注册需要邀请码，可向管理员索取")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Button {
                        Task { await passwordSubmit() }
                    } label: {
                        Text(isRegister ? "注册" : "登录")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(Color.orange, in: RoundedRectangle(cornerRadius: 10))
                            .foregroundStyle(.white)
                    }
                    .disabled(isLoading || username.isEmpty || password.isEmpty
                              || (isRegister && inviteCode.isEmpty))

                    Button(isRegister ? "已有账号？登录" : "还没账号？注册") {
                        withAnimation { isRegister.toggle() }
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }

                if let err = errorMessage {
                    Text(err).font(.footnote).foregroundStyle(.red)
                }

                Spacer()

                // 游客模式：不登录直接进（端侧模式照常用，服务器功能等登录后再说）
                Button {
                    onSkipped()
                } label: {
                    Text("游客模式（数据不上传）")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(.bottom, 8)

                // 服务器地址状态：登录页直接弹出配置面板。
                // 之前点这里发 .coursepetOpenSettings 通知跳设置页，但设置页在登录墙后面，
                // 没登录时根本打不开 → 表现就是"点了没反应"。改成登录页内自带配置入口。
                Button {
                    showServerConfig = true
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: server.baseURL.isEmpty ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                            .font(.caption2)
                        Text(server.baseURL.isEmpty ? "未配置服务器地址，点此设置" : "已配置服务器 · 点此修改")
                            .font(.caption2)
                    }
                    .foregroundStyle(server.baseURL.isEmpty ? .orange : .secondary)
                }
                .padding(.bottom, 20)
                .sheet(isPresented: $showServerConfig) {
                    ServerConfigSheet(onSaved: { server.baseURL = AgentConfigStore.loadServerConfig().baseURL })
                }
            }
            .padding(.horizontal, 28)

            if isLoading {
                ProgressView()
                    .scaleEffect(1.5)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.black.opacity(0.15))
            }
        }
        .dismissKeyboardOnTap()
    }

    // MARK: - Actions

    private func passwordSubmit() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        do {
            let tokens: AuthTokens
            if isRegister {
                tokens = try await AuthAPI.register(
                    baseURL: server.baseURL,
                    username: username, password: password,
                    petName: "小狼",
                    invite: inviteCode
                )
            } else {
                tokens = try await AuthAPI.passwordLogin(
                    baseURL: server.baseURL,
                    username: username, password: password
                )
            }
            AuthStore.save(tokens)
            onLoggedIn()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - 服务器配置桥接（从 AgentConfigStore 读 baseURL）
private final class ServerConfigState: ObservableObject {
    @Published var baseURL: String = ""

    init() {
        let cfg = AgentConfigStore.loadServerConfig()
        baseURL = cfg.baseURL
    }
}

// MARK: - 登录页内的服务器配置面板
/// 新装 App 的 Keychain 里没有服务器地址，登录必然报 unsupported URL。
/// 设置页在登录墙后面进不去，所以必须在登录页就能填地址。
private struct ServerConfigSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var urlText: String = AgentConfigStore.loadServerConfig().baseURL
    @State private var userText: String = AgentConfigStore.loadServerConfig().username
    @State private var passText: String = AgentConfigStore.loadServerConfig().password
    @State private var tip: String = ""
    var onSaved: () -> Void

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("服务器地址（https://...）", text: $urlText)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    TextField("用户名", text: $userText)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("密码", text: $passText)
                } header: {
                    Text("CoursePet 服务器")
                } footer: {
                    Text("填 CoursePet 后端的地址。地址必须带 https:// 或 http://，否则登录会报 unsupported URL。")
                }

                if !tip.isEmpty {
                    Section {
                        Text(tip).font(.caption).foregroundStyle(.orange)
                    }
                }

                Section {
                    Button("保存") {
                        let trimmed = urlText.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty,
                              trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://") else {
                            tip = "地址必须以 http:// 或 https:// 开头"
                            return
                        }
                        AgentConfigStore.saveServerConfig(url: trimmed, user: userText, pass: passText)
                        onSaved()
                        dismiss()
                    }
                }
            }
            .navigationTitle("服务器设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
    }
}
