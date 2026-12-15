// MARK: - 教材比价面板
//
// 点某门教材 → 服务器用 Tavily/LLM 搜各大购物平台价格 → 展示平台/价格/链接，
// 点某一项跳到对应 App（淘宝/京东/拼多多）并带上书名搜索。
//
// 为什么用强类型 struct 而不是 [String: Any]：
// Dictionary 不是 Hashable，ForEach(items, id: \.self) 编译不过
// （"generic parameter 'C' could not be inferred"）。这里直接解码成 Identifiable 模型。
import SwiftUI

// MARK: - 数据模型

private struct PriceItem: Identifiable {
    let id = UUID()
    let title: String
    let url: String
    let price: Double?
}

private struct PricePlatform: Identifiable {
    let id = UUID()
    let key: String
    let name: String
    let scheme: String
    let web: String
    let items: [PriceItem]
    let minPrice: Double?
}

private struct PriceResponse {
    let platforms: [PricePlatform]
    let cheapestName: String?
    let cheapestPrice: Double?
    let answer: String
    let note: String

    /// 把服务器的 JSON 字典解成强类型；结构不符就整体为空（不崩）。
    static func parse(_ dict: [String: Any]) -> PriceResponse {
        var platforms: [PricePlatform] = []
        for raw in (dict["platforms"] as? [[String: Any]]) ?? [] {
            let key = raw["key"] as? String ?? ""
            let name = raw["name"] as? String ?? "平台"
            let scheme = raw["scheme"] as? String ?? ""
            let web = raw["web"] as? String ?? ""
            let minPrice = raw["minPrice"] as? Double
            var items: [PriceItem] = []
            for it in (raw["items"] as? [[String: Any]]) ?? [] {
                items.append(PriceItem(
                    title: it["title"] as? String ?? "",
                    url: it["url"] as? String ?? "",
                    price: it["price"] as? Double))
            }
            platforms.append(PricePlatform(key: key, name: name, scheme: scheme,
                                           web: web, items: items, minPrice: minPrice))
        }
        let cheapest = dict["cheapest"] as? [String: Any]
        return PriceResponse(
            platforms: platforms,
            cheapestName: cheapest?["platform"] as? String,
            cheapestPrice: cheapest?["price"] as? Double,
            answer: dict["answer"] as? String ?? "",
            note: dict["note"] as? String ?? "")
    }
}

// MARK: - 视图

struct TextbookPriceSheet: View {
    let bookName: String
    @Environment(\.dismiss) private var dismiss

    @State private var loading = false
    @State private var platforms: [PricePlatform] = []
    @State private var cheapestName: String?
    @State private var cheapestPrice: Double?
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
                                    .fixedSize(horizontal: false, vertical: true)
                                Button("重试") { Task { await load() } }
                                    .buttonStyle(.bordered)
                            }
                            .padding(.top, 40)
                        } else {
                            if let name = cheapestName, let price = cheapestPrice {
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
                            ForEach(platforms) { pf in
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

    private func platformCard(_ pf: PricePlatform) -> some View {
        GlassCard(cornerRadius: 14, padding: 13) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(pf.name).font(.subheadline.weight(.semibold))
                    Spacer()
                    if let p = pf.minPrice {
                        Text(String(format: "¥%.2f 起", p))
                            .font(.caption.weight(.bold))
                            .foregroundColor(.indigo)
                    }
                }
                ForEach(pf.items) { item in
                    Button {
                        openPlatform(platform: pf, item: item)
                    } label: {
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.title)
                                    .font(.caption)
                                    .foregroundColor(.primary)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                                if let p = item.price {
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
                    if item.id != pf.items.last?.id {
                        Divider().opacity(0.3)
                    }
                }
            }
        }
    }

    /// 优先拉起平台 App；失败则用网页（App 未装时也能用）。
    private func openPlatform(platform pf: PricePlatform, item: PriceItem) {
        if !pf.scheme.isEmpty, let s = URL(string: pf.scheme),
           UIApplication.shared.canOpenURL(s) {
            UIApplication.shared.open(s)
            return
        }
        // 用商品详情页（若搜到）；否则用平台搜索页
        let target = item.url.isEmpty ? pf.web : item.url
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
            let parsed = PriceResponse.parse(data)
            platforms = parsed.platforms
            cheapestName = parsed.cheapestName
            cheapestPrice = parsed.cheapestPrice
            answer = parsed.answer
            note = parsed.note
        } catch {
            note = "搜价失败：\(error.localizedDescription)"
        }
    }
}
