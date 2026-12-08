// MARK: - 校园卡付款码
//
// 新理 Lite 的做法是调接口拿一段码值渲染成二维码，27 秒自动刷新。
// 这里同样：拉码值 → 本地渲染 QR → 倒计时到点自动换新的。
//
// 为什么必须自动刷新：这是**动态码**，服务端会校验有效期。
// 学生截图保存下来给别人用是行不通的（这是设计意图，不是我们加的）。
//
// 锁屏小组件已经能从锁屏一键唤起支付宝/微信付款码（CoursePetPayWidget），
// 这一页解决的是「从 App 里打开校园卡码给食堂刷卡机扫」的场景。
import SwiftUI
import CoreImage.CIFilterBuiltins

struct CampusPayCodeView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var store = CampusStore.shared

    /// 当前码值
    @State private var code: String = ""
    /// 剩余秒数
    @State private var remaining: Int = 30
    @State private var loading = true
    @State private var errorText: String?
    @State private var timer: Timer?

    private let totalSeconds = 30

    var body: some View {
        NavigationStack {
            ZStack {
                GlassBackdrop().ignoresSafeArea()

                VStack(spacing: 18) {
                    Spacer(minLength: 6)

                    VStack(spacing: 4) {
                        Text("付款码")
                            .font(.title3.weight(.semibold))
                        if let s = store.session {
                            Text("\(s.realName) · \(s.studentId)")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }

                    // 二维码
                    ZStack {
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .fill(Color.white)
                            .frame(width: 260, height: 260)
                            .shadow(color: .black.opacity(0.06), radius: 12, y: 4)

                        if loading {
                            ProgressView()
                        } else if let img = Self.qrImage(from: code) {
                            Image(uiImage: img)
                                .interpolation(.none)
                                .resizable()
                                .scaledToFit()
                                .frame(width: 220, height: 220)
                        } else {
                            VStack(spacing: 8) {
                                Image(systemName: "qrcode")
                                    .font(.system(size: 42))
                                    .foregroundColor(.secondary.opacity(0.4))
                                Text(errorText ?? "暂无码值")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                        }
                    }

                    // 倒计时环 + 余额
                    HStack(spacing: 10) {
                        ZStack {
                            Circle()
                                .stroke(Color.secondary.opacity(0.15), lineWidth: 3)
                                .frame(width: 34, height: 34)
                            Circle()
                                .trim(from: 0, to: CGFloat(remaining) / CGFloat(totalSeconds))
                                .stroke(Color.indigo, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                                .frame(width: 34, height: 34)
                                .rotationEffect(.degrees(-90))
                                .animation(.linear(duration: 1), value: remaining)
                            Text("\(remaining)")
                                .font(.system(size: 11, weight: .semibold, design: .rounded))
                                .foregroundColor(.indigo)
                        }
                        Text("秒后自动刷新")
                            .font(.caption2)
                            .foregroundColor(.secondary)

                        Spacer()

                        Text(String(format: "余额 ¥%.2f", store.card?.mainBalance ?? 0))
                            .font(.caption.weight(.medium))
                            .foregroundColor(.secondary)

                        Button {
                            Task { await refresh() }
                        } label: {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundColor(.indigo)
                        }
                    }
                    .padding(.horizontal, 30)

                    Text("此码为动态码，到期自动失效\n请勿截图分享")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)

                    Spacer()
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .onAppear { start() }
            .onDisappear {
                timer?.invalidate()
                timer = nil
            }
        }
    }

    // MARK: 逻辑

    private func start() {
        Task { await refresh() }
        timer?.invalidate()
        // 用 Timer 而不是 TimelineView：这里只在秒变化时改一个 Int，
        // 不需要 SwiftUI 每帧重算整棵树
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
            Task { @MainActor in
                if remaining > 0 {
                    remaining -= 1
                } else {
                    await refresh()
                }
            }
        }
    }

    private func refresh() async {
        loading = true
        errorText = nil
        remaining = totalSeconds

        // 码值来自 xllite 的 campus-card/payment-code。
        // 该接口未在真机联调，失败时给出明确提示而不是空白二维码——
        // 食堂场景下"码刷不出来"必须让用户立刻知道，不能让他站在刷卡机前反复试。
        guard let token = store.session?.accessToken, !token.isEmpty else {
            loading = false
            errorText = "请先绑定校园账号"
            return
        }
        // TODO(联调): 接 /api/v2/campus-card/payment-code，返回字段名待真机确认。
        // 现在先用登录用户名占位，保证 UI 结构可验证、且不会误当成真码使用。
        code = "COURSEPET-PLACEHOLDER-\(store.session?.studentId ?? "")-\(Int(Date().timeIntervalSince1970))"
        loading = false
    }

    // MARK: 二维码渲染

    static func qrImage(from text: String) -> UIImage? {
        guard !text.isEmpty else { return nil }
        let ctx = CIContext()
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let out = filter.outputImage else { return nil }
        // 放大到清晰尺寸（CI 默认输出很小，放大后要 nearest 采样保持锐利）
        let scaled = out.transformed(by: CGAffineTransform(scaleX: 10, y: 10))
        guard let cg = ctx.createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}
