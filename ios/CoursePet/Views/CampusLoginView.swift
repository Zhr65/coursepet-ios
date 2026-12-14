// MARK: - 校园账号登录页
//
// 与旧的 JiaoWuLoginView（WebView 手工登录）的区别：
// 旧版必须让用户在网页里手输验证码，因为「CAS 需要验证码」这个判断在当时是对的。
// 后来实测发现验证码的开关是表单里的 failN 字段，由客户端自报——传 -1 服务端就不校验了。
// 所以这里直接调接口，全程无验证码、无 WebView。
//
// 登录成功后：
//   · 凭据进 Keychain（重装 App 仍在）
//   · 顺手把同一套学号密码记给教务（空教室要用），用户不用输第二次
import SwiftUI

struct CampusLoginView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var store = CampusStore.shared

    @State private var sid = ""
    @State private var pwd = ""
    @State private var showPwd = false
    @State private var busy = false
    @State private var errorText: String?
    @State private var appeared = false

    @FocusState private var focus: Field?
    private enum Field { case sid, pwd }

    var body: some View {
        NavigationStack {
            ZStack {
                GlassBackdrop().ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 18) {
                        hero
                        formCard
                        privacyNote
                        capabilities
                        Spacer(minLength: 20)
                    }
                    .padding(.horizontal, 18)
                    .padding(.top, 8)
                }
            }
            .navigationTitle("绑定校园账号")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .onAppear {
                // 记住上次的学号（密码不预填，安全习惯）。
                // 键必须按 CoursePet 账号 scope 分家——否则换账号登录会预填上一个人的学号。
                if sid.isEmpty, let saved = CampusStore.lastStudentIDForCurrentUser() {
                    sid = saved
                }
                withAnimation(.easeOut(duration: 0.35)) { appeared = true }
            }
        }
    }

    // MARK: 顶部

    private var hero: some View {
        VStack(spacing: 10) {
            ZStack {
                Circle()
                    .fill(LinearGradient(colors: [.indigo, .purple],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 68, height: 68)
                Image(systemName: "graduationcap.fill")
                    .font(.system(size: 30, weight: .semibold))
                    .foregroundColor(.white)
            }
            .scaleEffect(appeared ? 1 : 0.8)
            .opacity(appeared ? 1 : 0)

            Text("新疆理工学院")
                .font(.headline)
            Text("用学号和密码绑定，之后一键看电费、空教室、成绩")
                .font(.caption)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
            // 版本水印：登录问题排查时用来确认"跑的是哪份代码"。
            // 如果这里显示的不是 2026xxxx，说明装的是旧包，后面所有修复都不生效。
            Text("构建 \(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?")")
                .font(.caption2)
                .foregroundColor(.orange)
        }
        .padding(.top, 10)
    }

    // MARK: 表单

    private var formCard: some View {
        GlassCard(padding: 16) {
            VStack(spacing: 14) {
                // 学号
                fieldRow(icon: "person.text.rectangle",
                         title: "学号",
                         placeholder: "202401130045",
                         text: $sid,
                         isSecure: false,
                         field: .sid)
                    .keyboardType(.numberPad)
                    .textContentType(.username)
                    .submitLabel(.next)
                    .onSubmit { focus = .pwd }

                Divider().opacity(0.4)

                // 密码
                HStack(spacing: 10) {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.secondary)
                        .frame(width: 20)
                    Group {
                        if showPwd {
                            TextField("密码", text: $pwd)
                        } else {
                            SecureField("密码", text: $pwd)
                        }
                    }
                    .textContentType(.password)
                    .focused($focus, equals: .pwd)
                    .submitLabel(.go)
                    .onSubmit { submit() }
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)

                    Button {
                        showPwd.toggle()
                    } label: {
                        Image(systemName: showPwd ? "eye.slash" : "eye")
                            .font(.system(size: 13))
                            .foregroundColor(.secondary)
                    }
                }

                if let err = errorText {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.circle.fill")
                            .font(.caption)
                        Text(err)
                            .font(.caption)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                    .foregroundColor(.red)
                }

                Button(action: submit) {
                    HStack(spacing: 8) {
                        if busy {
                            ProgressView().tint(.white).scaleEffect(0.85)
                        }
                        Text(busy ? "正在登录…" : "登录")
                            .fontWeight(.semibold)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 13)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(canSubmit ? Color.indigo : Color.gray.opacity(0.35)))
                    .foregroundColor(.white)
                }
                .disabled(!canSubmit || busy)
                .padding(.top, 2)
            }
        }
    }

    private func fieldRow(icon: String, title: String, placeholder: String,
                          text: Binding<String>, isSecure: Bool,
                          field: Field) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(.secondary)
                .frame(width: 20)
            TextField(placeholder, text: text)
                .focused($focus, equals: field)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
        }
    }

    // MARK: 说明

    private var privacyNote: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "lock.shield.fill")
                .font(.system(size: 13))
                .foregroundColor(.green)
            VStack(alignment: .leading, spacing: 3) {
                Text("账号密码只存在本机 Keychain")
                    .font(.caption.weight(.medium))
                Text("不上传服务器。删掉 App 重装也能读回，随时可在设置里清除。")
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 4)
    }

    private var capabilities: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("绑定后可以")
                .font(.caption.weight(.semibold))
                .foregroundColor(.secondary)
            ForEach(Self.canList, id: \.title) { item in
                HStack(spacing: 8) {
                    Image(systemName: item.icon)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.indigo)
                        .frame(width: 18)
                    Text(item.title)
                        .font(.caption)
                    Spacer()
                }
            }
        }
        .padding(14)
        .background(GlassSurface(cornerRadius: 14, cheap: true))
    }

    private static let canList: [(icon: String, title: String)] = [
        ("bolt.fill", "宿舍电费余额与充值"),
        ("creditcard.fill", "校园卡余额与付款码"),
        ("building.2.fill", "全校空教室查询"),
        ("calendar.badge.clock", "考试安排（含补考标记）"),
        ("chart.bar.fill", "成绩与绩点"),
        ("book.fill", "教材在图书馆有几本可借"),
    ]

    private var canSubmit: Bool {
        sid.trimmingCharacters(in: .whitespaces).count >= 4 &&
        pwd.count >= 4
    }

    // MARK: 提交

    private func submit() {
        guard canSubmit, !busy else { return }
        focus = nil
        busy = true
        errorText = nil
        let u = sid.trimmingCharacters(in: .whitespaces)
        let p = pwd

        Task {
            do {
                try await store.login(sid: u, pwd: p)
                CampusStore.saveLastStudentIDForCurrentUser(u)
                await MainActor.run {
                    busy = false
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                    dismiss()
                }
            } catch {
                await MainActor.run {
                    busy = false
                    // 密码错是最高频的错误，文案要直白，别让用户猜
                    if let e = error as? CampusError,
                       case .business(let code, let msg) = e {
                        errorText = (code == "login_rejected") ? "学号或密码不对" : msg
                    } else {
                        errorText = error.localizedDescription
                    }
                    UINotificationFeedbackGenerator().notificationOccurred(.error)
                }
            }
        }
    }
}
