// MARK: - 淘宝授权页（在 App 内登录，拿到菜鸟所需的登录态）
//
// iOS 上拿不到其他 App 的 Cookie，也没有"用淘宝账号登录"的开放授权，
// 所以只能自己起一个 WKWebView 让用户登一次，再把 Cookie 留下来复用。
//
// 两个关键设计：
// 1. **用持久化的 websiteDataStore**（.default()），不是 .nonPersistent()。
//    否则每次进授权页都要重新登录，用户会骂人。
// 2. **判登录成功不能看 URL**。淘宝登录后是同页 JS 跳转，navigationDelegate
//    的 didFinish 经常不触发；唯一可靠信号是 Cookie 里出现了 `unb`（用户数字 ID，
//    未登录时不存在）。所以用定时轮询 cookie 作为主判据。
import SwiftUI
import WebKit

struct TaobaoAuthView: View {
    /// true = 授权成功；false = 用户取消
    var onFinish: (Bool) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var statusText = "正在打开淘宝登录页…"
    @State private var isLoading = true
    /// 主线程共享的"已登录"标记：WebView 的 Coordinator 检测到后置 true，触发自动关闭
    @State private var authorized = false

    var body: some View {
        NavigationStack {
            ZStack(alignment: .top) {
                TaobaoWebView(
                    statusText: $statusText,
                    isLoading: $isLoading,
                    onAuthorized: { nickname in
                        guard !authorized else { return }
                        authorized = true
                        statusText = nickname.map { "已登录：\($0)，正在保存…" } ?? "登录成功，正在保存…"
                        // 给用户 0.6 秒看到成功提示再关，避免"闪一下就没了"
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                            onFinish(true)
                            dismiss()
                        }
                    }
                )
                .ignoresSafeArea(edges: .bottom)

                if isLoading {
                    ProgressView()
                        .padding(.top, 8)
                }
            }
            .navigationTitle("授权淘宝")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        onFinish(false)
                        dismiss()
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                HStack(spacing: 8) {
                    Image(systemName: "lock.shield")
                        .foregroundColor(.secondary)
                    Text(statusText)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(2)
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(.ultraThinMaterial)
            }
        }
    }
}

// MARK: - WKWebView 封装
private struct TaobaoWebView: UIViewRepresentable {
    @Binding var statusText: String
    @Binding var isLoading: Bool
    var onAuthorized: (String?) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(statusText: $statusText, isLoading: $isLoading, onAuthorized: onAuthorized)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        // .default() 持久化：第二次进来（比如 token 过期要重新授权）大概率还是登录态
        config.websiteDataStore = .default()
        config.defaultWebpagePreferences.allowsContentJavaScript = true

        let web = WKWebView(frame: .zero, configuration: config)
        // 必须伪装成移动版 Safari：用默认 UA 会加载 PC 版登录页，还容易触发滑块
        web.customUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 16_1 like Mac OS X) "
            + "AppleWebKit/605.1.15 (KHTML, like Gecko) Version/16.1 Mobile/15E148 Safari/604.1"
        web.navigationDelegate = context.coordinator
        web.allowsBackForwardNavigationGestures = true

        // 直达移动版登录页。先试 msg_login（最短路径），失败会在 didFail 里回退首页
        if let url = URL(string: "https://login.m.taobao.com/msg_login.htm") {
            web.load(URLRequest(url: url))
        }
        context.coordinator.attach(web)
        return web
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        coordinator.stopPolling()
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        private let statusText: Binding<String>
        private let isLoading: Binding<Bool>
        private let onAuthorized: (String?) -> Void
        private weak var web: WKWebView?
        private var timer: Timer?
        private var finished = false
        /// 已尝试过回退首页，防止失败时无限循环加载
        private var didFallback = false

        init(statusText: Binding<String>, isLoading: Binding<Bool>, onAuthorized: @escaping (String?) -> Void) {
            self.statusText = statusText
            self.isLoading = isLoading
            self.onAuthorized = onAuthorized
        }

        func attach(_ web: WKWebView) {
            self.web = web
            // 1.2 秒一轮：太密浪费电，太慢用户以为卡住。
            // 轮询而不只依赖 didFinish —— 淘宝登录是同页 JS 跳转，didFinish 不可靠。
            timer = Timer.scheduledTimer(withTimeInterval: 1.2, repeats: true) { [weak self] _ in
                self?.checkCookies()
            }
        }

        func stopPolling() {
            timer?.invalidate()
            timer = nil
        }

        // MARK: 登录态判定
        private func checkCookies() {
            guard !finished, let web else { return }
            web.configuration.websiteDataStore.httpCookieStore.getAllCookies { [weak self] cookies in
                // getAllCookies 的回调不保证在主线程，这里统一回主线程处理，
                // 否则 finished/timer 的读写会跟定时器线程撞车
                DispatchQueue.main.async { self?.handle(cookies) }
            }
        }

        private func handle(_ cookies: [HTTPCookie]) {
            guard !finished else { return }
            // unb = 用户数字 ID，只有真正登录后淘宝才下发
            let hasUnb = cookies.contains { $0.name == "unb" && !$0.value.isEmpty }
            guard hasUnb else { return }

            let header = ParcelPlatformAuth.cookieHeader(from: cookies)
            // MTOP 签名需要 _m_h5_tk；登录刚完成时可能还没访问过 h5 域名，
            // 这时也先把 cookie 存了，token 由 TaobaoMTop 首次调用时自行补拉
            let nickname = self.nickname(from: cookies)
            ParcelPlatformAuth.saveTaobao(cookieHeader: header, nickname: nickname)
            finished = true
            stopPolling()
            onAuthorized(nickname)
        }

        private func nickname(from cookies: [HTTPCookie]) -> String? {
            for name in ["tracknick", "_nk_", "lgc"] {
                guard let c = cookies.first(where: { $0.name == name }), !c.value.isEmpty else { continue }
                let raw = c.value.removingPercentEncoding ?? c.value
                // tracknick 里的中文常被转成 \uXXXX 形式，用 JSON 解码器还原；
                // 不是这种形式就原样返回
                if raw.contains("\\u"),
                   let data = "\"\(raw)\"".data(using: .utf8),
                   let decoded = try? JSONDecoder().decode(String.self, from: data),
                   !decoded.isEmpty {
                    return decoded
                }
                return raw
            }
            return nil
        }

        // MARK: 导航回调
        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            isLoading.wrappedValue = true
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            isLoading.wrappedValue = false
            if !finished {
                statusText.wrappedValue = "在下方页面登录淘宝账号，登录成功后会自动保存"
            }
            checkCookies()
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            isLoading.wrappedValue = false
            handleFailure(error)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            isLoading.wrappedValue = false
            handleFailure(error)
        }

        private func handleFailure(_ error: Error) {
            let ns = error as NSError
            // -999 = 被新导航取消，正常现象，不提示
            if ns.code == NSURLErrorCancelled { return }
            if !didFallback {
                // 登录页直链打不开时回退到 h5 首页（会自动跳登录）
                didFallback = true
                if let url = URL(string: "https://h5.m.taobao.com/") {
                    web?.load(URLRequest(url: url))
                    statusText.wrappedValue = "登录页打不开，已改用淘宝首页，请点右上角「我的淘宝」登录"
                    return
                }
            }
            statusText.wrappedValue = "加载失败：\(ns.localizedDescription)。检查网络后重试"
        }
    }
}
