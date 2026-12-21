// MARK: - 校园卡/电费充值（newcard 网页版，支持微信/支付宝）
//
// 为什么走 newcard 网页版：
//   xllite 的充值接口只暴露余额支付；而学校官方校园卡网页版（newcard.xjit.edu.cn）
//   的充值页里 payWayList 同时含支付宝/微信。直接内嵌 WKWebView 打开对应页面，
//   让用户在里面选微信/支付宝付，支付完成页统一跳 /#/pages_plugins/recharge/webSuccess。
//
//   · 电费页：#/pages_payment/electrictyFees/electrictyFees
//   · 校园卡充值页：#/pages_plugins/recharge/recharge
import SwiftUI
import WebKit

enum WebPayKind {
    case electricity
    case card

    var entryURL: String {
        switch self {
        case .electricity: return "https://newcard.xjit.edu.cn/#/pages_payment/electrictyFees/electrictyFees"
        case .card:        return "https://newcard.xjit.edu.cn/#/pages_plugins/recharge/recharge"
        }
    }

    var navTitle: String {
        switch self {
        case .electricity: return "电费充值"
        case .card:        return "校园卡充值"
        }
    }
}

struct ElectricityWebPayView: View {
    /// 支付类型（电费 / 校园卡）
    let kind: WebPayKind
    /// 支付完成后回调（true = 成功）
    var onFinish: (Bool) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var loading = true
    @State private var title: String
    @State private var didFinish = false

    init(kind: WebPayKind = .electricity, onFinish: @escaping (Bool) -> Void) {
        self.kind = kind
        self.onFinish = onFinish
        _title = State(initialValue: kind.navTitle)
    }

    var body: some View {
        NavigationStack {
            ZStack(alignment: .top) {
                ElectricityWebView(
                    urlString: kind.entryURL,
                    loading: $loading,
                    title: $title,
                    onSuccess: {
                        guard !didFinish else { return }
                        didFinish = true
                        onFinish(true)
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                            dismiss()
                        }
                    }
                )
                .ignoresSafeArea(edges: .bottom)

                if loading {
                    ProgressView().padding(.top, 8)
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") {
                        if !didFinish { onFinish(false) }
                        dismiss()
                    }
                }
            }
        }
    }
}

// MARK: - WKWebView 封装

private struct ElectricityWebView: UIViewRepresentable {
    let urlString: String
    @Binding var loading: Bool
    @Binding var title: String
    var onSuccess: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()   // 持久化：登录态不用每次重登
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = context.coordinator
        web.uiDelegate = context.coordinator
        web.allowsBackForwardNavigationGestures = true
        if let url = URL(string: urlString) {
            web.load(URLRequest(url: url))
        }
        return web
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        let parent: ElectricityWebView
        init(_ parent: ElectricityWebView) { self.parent = parent }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            parent.loading = true
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            parent.loading = false
            if let t = webView.title, !t.isEmpty {
                parent.title = t
            }
            // 支付成功页：newcard 的 webSuccess 页面
            if let url = webView.url?.absoluteString,
               url.contains("recharge/webSuccess") {
                parent.onSuccess()
            }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            parent.loading = false
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            parent.loading = false
        }

        // 支持 target=_blank / window.open（支付可能新开窗口）
        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for navigationAction: WKNavigationAction,
                     windowFeatures: WKWindowFeatures) -> WKWebView? {
            if let url = navigationAction.request.url {
                webView.load(URLRequest(url: url))
            }
            return nil
        }
    }
}
