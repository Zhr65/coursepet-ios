// MARK: - 教材比价面板
//
// 点某门教材 → 服务器用 Tavily 搜各大购物平台价格 → 展示平台/价格/链接，
// 点某一项跳到对应 App（淘宝/京东/拼多多）并带上书名搜索。
import SwiftUI

struct TextbookPriceSheet: View {
    let bookName: String
    @Environment(\.dismiss) private var dismiss

    @State private var loading = false
    @State private var platforms: [[String: Any]] = []
    @State private var cheapest: [String: Any]?
    @State private var note: String = ""
    @State private var answer: String = ""

    var body: some View {
        NavigationStack {
            ZStack {
                GlassBackdrop().ignoresSafeArea()
                ScrollView {
                    VStack(spacing: 12) {
                        if loading {
                            ProgressView("正在搜价格…")
                                .font(.caption)
                                .padding(.top, 40)
                        } else if platforms.isEmpty {
                            VStack(spacing: 10) {
                                Image(systemName: "magnifyingglass")
                                    .font(.system(size: 34))
                                    .foregroundColor(.secondary.opacity(0.5))
                                Text(note.isEmpty ? "没搜到该书的商品链接" : note)
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                    .multilineTextAlignment(.center)
                                Button("重试") { Task { await load() } }
                                    .buttonStyle(.bordered)
                            }
                            .padding(.top, 40)
                        } else {
                            if let c = cheapest, let name = c["platform"] as? String,
                               let price = c["price"] as? Double {
                                cheapestBanner(platform: name, price: price)
                            }
                            if !answer.isEmpty {
                                Text(answer)
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 4)
                            }
                            ForEach(platforms, id: \.self) { pf in
                                platformCard(pf)
                            }
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 8)
                    .padding(.bottom, 24)
                }
            }
            .navigationTitle(bookName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .task { await load() }
        }
    }

    private func cheapestBanner(platform: String, price: Double) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "crown.fill")
                .foregroundColor(.yellow)
            Text("最低价：\(platform) ¥\(String(format: "%.2f", price))")
                .font(.subheadline.weight(.semibold))
            Spacer()
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .fill(Color.yellow.opacity(0.12)))
    }

    private func platformCard(_ pf: [String: Any]) -> some View {
        let name = pf["name"] as? String ?? "平台"
        let minPrice = pf["minPrice"] as? Double
        let items = pf["items"] as? [[String: Any]] ?? []
        let scheme = pf["scheme"] as? String ?? ""
        let web = pf["web"] as? String ?? ""
        return GlassCard(cornerRadius: 14, padding: 13) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(name).font(.subheadline.weight(.semibold))
                    Spacer()
                    if let p = minPrice {
                        Text(String(format: "¥%.2f 起", p))
                            .font(.caption.weight(.bold))
                            .foregroundColor(.indigo)
                    }
                }
                ForEach(items.prefix(4), id: \.self) { item in
                    let price = item["price"] as? Double
                    let title = item["title"] as? String ?? ""
                    let url = item["url"] as? String ?? ""
                    Button {
                        openPlatform(scheme: scheme, web: web, itemURL: url, title: title)
                    } label: {
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(title)
                                    .font(.caption)
                                    .foregroundColor(.primary)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                                if let p = price {
                                    Text(String(format: "¥%.2f", p))
                                        .font(.caption2.weight(.bold))
                                        .foregroundColor(.indigo)
                                }
                            }
                            Spacer()
                            Image(systemName: "arrow.up.right.square")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if item["url"] as? String != nil {
                        Divider().opacity(0.3)
                    }
                }
            }
        }
    }

    /// 优先拉起平台 App；失败则用网页搜索（App 未装时也能用）。
    private func openPlatform(scheme: String, web: String, itemURL: String, title: String) {
        if !scheme.isEmpty, let s = URL(string: scheme),
           UIApplication.shared.canOpenURL(s) {
            UIApplication.shared.open(s)
            return
        }
        // 用商品详情页（若搜到）；否则用平台搜索页
        let target = (itemURL.isEmpty) ? web : itemURL
        if let u = URL(string: target) {
            UIApplication.shared.open(u)
        }
    }

    private func load() async {
        loading = true
        note = ""
        defer { loading = false }
        let cfg = AgentConfigStore.loadServerConfig()
        guard cfg.isConfigured else {
            note = "没配置服务器，无法搜索价格"
            return
        }
        do {
            let data = try await AgentRemoteClient.fetchTextbookPrices(
                baseURL: cfg.baseURL, username: cfg.username, password: cfg.password,
                query: bookName)
            platforms = data["platforms"] as? [[String: Any]] ?? []
            cheapest = data["cheapest"] as? [String: Any]
            answer = data["answer"] as? String ?? ""
            note = data["note"] as? String ?? ""
        } catch {
            note = "搜价失败：\(error.localizedDescription)"
        }
    }
}
