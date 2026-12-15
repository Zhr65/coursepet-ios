// MARK: - 教材库存面板
//
// 之前点「教材库存」只调 loadTextbooksAndStock()，界面没有任何变化（数据在后台加载，
// 但用户看不到）→ 表现为"点了没反应"。改成独立 sheet：打开即触发加载并展示清单。
import SwiftUI

struct TextbookStockView: View {
    @ObservedObject private var store = CampusStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var priceTarget: PriceTarget?   // 要比价的书名

    /// sheet(item:) 需要 Identifiable
    private struct PriceTarget: Identifiable {
        let id = UUID()
        let name: String
    }

    var body: some View {
        NavigationStack {
            ZStack {
                GlassBackdrop().ignoresSafeArea()
                Group {
                    if store.textbooks.isEmpty {
                        VStack(spacing: 10) {
                            Spacer()
                            if store.textbookStockLoaded {
                                Image(systemName: "book.closed")
                                    .font(.system(size: 36))
                                    .foregroundColor(.secondary.opacity(0.5))
                                Text("暂无教材清单")
                                    .font(.subheadline)
                                    .foregroundColor(.secondary)
                            } else {
                                ProgressView("正在拉取教材清单…")
                            }
                            Spacer()
                        }
                    } else {
                        ScrollView {
                            VStack(spacing: 10) {
                                ForEach(store.textbooks) { tb in
                                    textbookRow(tb)
                                }
                            }
                            .padding(.horizontal, 14)
                            .padding(.top, 8)
                            .padding(.bottom, 20)
                        }
                    }
                }
            }
            .navigationTitle("教材库存")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .task {
                store.loadTextbooksAndStock()
            }
            .sheet(item: $priceTarget) { target in
                TextbookPriceSheet(bookName: target.name)
            }
        }
    }

    private func textbookRow(_ tb: CampusTextbook) -> some View {
        GlassCard(cornerRadius: 14, padding: 13) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text(tb.bookName)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(2)
                    Spacer()
                    stockBadge(tb)
                }
                if !tb.courseName.isEmpty {
                    Text(tb.courseName)
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
                HStack(spacing: 10) {
                    if !tb.publisher.isEmpty {
                        Label(tb.publisher, systemImage: "building.2")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                    if !tb.price.isEmpty {
                        Text("¥\(tb.price)")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                }
                if tb.stockChecked {
                    HStack(spacing: 10) {
                        Label("馆藏 \(max(tb.totalCount, 0)) 本", systemImage: "books.vertical")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                        if !tb.callNo.isEmpty {
                            Label(tb.callNo, systemImage: "number")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                        }
                    }
                    if !tb.location.isEmpty {
                        Label(tb.location, systemImage: "mappin.and.ellipse")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                }
                // AI 比价：搜各大购物平台价格，点平台直接跳对应 App
                Button {
                    priceTarget = PriceTarget(name: tb.bookName)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "magnifyingglass.circle.fill")
                            .font(.system(size: 10))
                        Text("比价 · 各大平台最低价")
                            .font(.caption2.weight(.medium))
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.system(size: 8, weight: .bold))
                    }
                    .foregroundColor(.indigo)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(Color.indigo.opacity(0.12)))
                }
                .buttonStyle(.plain)
            }
        }
    }

    @ViewBuilder
    private func stockBadge(_ tb: CampusTextbook) -> some View {
        if !tb.stockChecked {
            Text("查馆藏中…")
                .font(.caption2)
                .foregroundColor(.secondary)
        } else if tb.availableCount > 0 {
            Text("可借 \(tb.availableCount)")
                .font(.caption2.weight(.bold))
                .foregroundColor(.green)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(Capsule().fill(Color.green.opacity(0.14)))
        } else {
            Text("已借完")
                .font(.caption2.weight(.bold))
                .foregroundColor(.red)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(Capsule().fill(Color.red.opacity(0.12)))
        }
    }
}
