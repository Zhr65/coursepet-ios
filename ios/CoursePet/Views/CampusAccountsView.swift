// MARK: - 校园账号管理（添加 / 自由切换 / 删除）
//
// 这是 CoursePet 账号**内部**的校园账号管理：一个 CoursePet 账号下可以绑定多个
// 学号（比如本人 + 同学），点一下自由切换，不需要退出 CoursePet 账号。
import SwiftUI

struct CampusAccountsView: View {
    @ObservedObject private var store = CampusStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var showAdd = false

    var body: some View {
        NavigationStack {
            ZStack {
                GlassBackdrop().ignoresSafeArea()
                ScrollView {
                    VStack(spacing: 12) {
                        ForEach(store.accounts, id: \.sid) { acc in
                            accountRow(acc)
                        }
                        if store.accounts.isEmpty {
                            VStack(spacing: 8) {
                                Image(systemName: "person.crop.circle.badge.plus")
                                    .font(.system(size: 36))
                                    .foregroundColor(.secondary.opacity(0.5))
                                Text("还没有绑定校园账号")
                                    .font(.subheadline)
                                    .foregroundColor(.secondary)
                            }
                            .padding(.top, 40)
                        }
                        Button {
                            showAdd = true
                        } label: {
                            HStack(spacing: 7) {
                                Image(systemName: "plus.circle.fill")
                                Text("添加校园账号")
                                    .fontWeight(.semibold)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(Color.indigo.opacity(0.12)))
                            .foregroundColor(.indigo)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 8)
                }
            }
            .navigationTitle("校园账号")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .sheet(isPresented: $showAdd) {
                CampusLoginView()
            }
        }
    }

    private func accountRow(_ acc: CampusAccount) -> some View {
        let active = acc.sid == store.activeSID
        let name = acc.session?.realName ?? ""
        return GlassCard(cornerRadius: 16, padding: 13) {
            HStack(spacing: 11) {
                ZStack {
                    Circle().fill(LinearGradient(colors: [.indigo, .purple],
                                                 startPoint: .topLeading, endPoint: .bottomTrailing))
                    Text(String((name.isEmpty ? acc.sid : name).prefix(1)))
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(.white)
                }
                .frame(width: 38, height: 38)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(name.isEmpty ? acc.sid : name)
                            .font(.subheadline.weight(.semibold))
                        if active {
                            Text("当前")
                                .font(.caption2.weight(.bold))
                                .foregroundColor(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(Color.green))
                        }
                    }
                    Text(acc.sid)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Spacer()
                if active {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundColor(.green)
                        .font(.title3)
                } else {
                    Button("切换") {
                        Task { await store.switchAccount(to: acc.sid) }
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.indigo)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(Color.indigo.opacity(0.10)))
                    .buttonStyle(.plain)
                }
            }
            .contextMenu {
                Button(role: .destructive) {
                    Task { await store.removeAccount(sid: acc.sid) }
                } label: {
                    Label("删除此账号", systemImage: "trash")
                }
            }
        }
    }
}
