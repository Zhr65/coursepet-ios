// MARK: - 校园卡交易记录（点击校园卡卡片进入）
//
// 数据源：/api/v2/campus-card/transactions（近 30 天，分页）
// 每笔：date / summary / merchantName / amount / isRefund / journo
import SwiftUI

struct CardTransactionsView: View {
    @ObservedObject private var store = CampusStore.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ZStack {
                GlassBackdrop().ignoresSafeArea()
                ScrollView {
                    VStack(spacing: 12) {
                        balanceHeader
                        if store.cardTransactionsLoading && store.cardTransactions.isEmpty {
                            ProgressView("正在拉取交易记录…").padding(.top, 30)
                        } else if store.cardTransactions.isEmpty {
                            VStack(spacing: 8) {
                                Image(systemName: "list.bullet.rectangle")
                                    .font(.system(size: 34))
                                    .foregroundColor(.secondary.opacity(0.5))
                                Text(store.cardTransactionsError.isEmpty
                                     ? "近 30 天没有交易记录"
                                     : store.cardTransactionsError)
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                    .multilineTextAlignment(.center)
                                Button("重试") { Task { await store.loadCardTransactions() } }
                                    .buttonStyle(.bordered)
                            }
                            .padding(.top, 30)
                        } else {
                            ForEach(store.cardTransactions) { tx in
                                transactionRow(tx)
                            }
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 8)
                    .padding(.bottom, 24)
                }
                .refreshable { await store.loadCardTransactions() }
            }
            .navigationTitle("校园卡交易记录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .task { await store.loadCardTransactions() }
        }
    }

    private var balanceHeader: some View {
        GlassCard(cornerRadius: 16, padding: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("当前余额")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                    Text(String(format: "¥%.2f", store.card?.mainBalance ?? 0))
                        .font(.system(size: 26, weight: .bold, design: .rounded))
                        .foregroundColor(.primary)
                }
                Spacer()
                Text("近 30 天")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
        }
    }

    private func transactionRow(_ tx: CampusCardTransaction) -> some View {
        GlassCard(cornerRadius: 14, padding: 12) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: tx.isIncome ? "arrow.down.left.circle.fill" : "arrow.up.right.circle.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(tx.isIncome ? .green : .orange)
                    .frame(width: 28, height: 28)
                    .background(Circle().fill((tx.isIncome ? Color.green : Color.orange).opacity(0.12)))

                VStack(alignment: .leading, spacing: 3) {
                    Text(tx.merchantName.isEmpty ? tx.summary : tx.merchantName)
                        .font(.subheadline.weight(.medium))
                        .foregroundColor(.primary)
                        .lineLimit(2)
                    if !tx.summary.isEmpty && tx.summary != tx.merchantName {
                        Text(tx.summary)
                            .font(.caption2)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                    Text(shortDate(tx.date))
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text(tx.isIncome
                         ? String(format: "+¥%.2f", tx.amountValue)
                         : String(format: "-¥%.2f", abs(tx.amountValue)))
                        .font(.subheadline.weight(.bold))
                        .foregroundColor(tx.isIncome ? .green : .primary)
                    if tx.isRefund == "1" {
                        Text("退款")
                            .font(.caption2.weight(.semibold))
                            .foregroundColor(.green)
                    }
                }
            }
        }
    }

    /// "2026-12-16 19:38:16" → "12-16 19:38"
    private func shortDate(_ s: String) -> String {
        guard s.count >= 16 else { return s }
        let start = s.index(s.startIndex, offsetBy: 5)
        let end = s.index(s.startIndex, offsetBy: 16)
        return String(s[start..<end])
    }
}
