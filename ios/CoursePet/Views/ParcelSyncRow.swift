// MARK: - 快递页顶部的「菜鸟驿站同步」入口
//
// 这是整个快递聚合的入口。没有它，CainiaoSync 写了也没人能触发。
//
// 状态机就三态：未授权 → 去授权；已授权 → 同步；同步中 → 转圈。
// 错误一律落到 message 里显示原文，不做"同步失败"这种没信息量的兜底 —
// 用户看不懂"失败"两个字，但看懂"淘宝登录态已过期"。
import SwiftUI

struct CainiaoSyncRow: View {
    @EnvironmentObject var dataManager: DataManager

    @State private var showAuth = false
    @State private var syncing = false
    @State private var message: String?
    // 注意：不要用 `= ParcelPlatformAuth.isTaobaoAuthorized` 当 State 初始值。
    // SwiftUI 的 @State 初值表达式在每次 body 重建时都会求值（只有一个真正生效），
    // 而读 Keychain 是同步 IO —— 放在这里等于每次重绘都读一遍钥匙串，列表滚动会卡。
    @State private var authorized = false
    @State private var nickname: String?
    @State private var didLoadAuth = false

    /// 上次同步时间存在 UserDefaults：快递数据是按账号隔离的，
    /// 但淘宝授权是设备级的（换 CoursePet 账号不用重登淘宝），同步时间也跟着设备走
    @AppStorage("parcel.cainiao.lastSync") private var lastSyncEpoch: Double = 0

    private var lastSyncText: String {
        guard lastSyncEpoch > 0 else { return "还没同步过" }
        let date = Date(timeIntervalSince1970: lastSyncEpoch)
        let mins = Int(Date().timeIntervalSince(date) / 60)
        if mins < 1 { return "刚刚同步" }
        if mins < 60 { return "\(mins) 分钟前同步" }
        let hours = mins / 60
        if hours < 24 { return "\(hours) 小时前同步" }
        return "\(hours / 24) 天前同步"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Image(systemName: authorized ? "shippingbox.circle.fill" : "link.circle")
                    .font(.title3)
                    .foregroundColor(authorized ? .blue : .secondary)

                VStack(alignment: .leading, spacing: 2) {
                    Text(authorized ? "菜鸟驿站" : "连接淘宝 · 自动收快递")
                        .font(.subheadline.weight(.medium))
                    Text(authorized
                         ? (nickname.map { "已授权：\($0) · \(lastSyncText)" } ?? "已授权 · \(lastSyncText)")
                         : "登录一次，之后驿站包裹自动汇总到这里")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .lineLimit(2)
                }
                Spacer()
            }

            Text("淘宝/天猫订单直连菜鸟同步；拼多多、抖音等平台只要包裹走菜鸟驿站也会自动汇总。京东物流等非菜鸟渠道请在对应 App 查看。")
                .font(.caption2)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Spacer()

                if syncing {
                    ProgressView().scaleEffect(0.8)
                } else {
                    Button(authorized ? "同步" : "去授权") {
                        if authorized {
                            Task { await runSync() }
                        } else {
                            showAuth = true
                        }
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }

            if let message {
                Text(message)
                    .font(.caption2)
                    .foregroundColor(message.contains("错误") || message.contains("过期") || message.contains("失败")
                                     ? .orange : .secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if authorized {
                HStack(spacing: 12) {
                    Button("重新授权") { showAuth = true }
                    Button("退出授权") {
                        ParcelPlatformAuth.signOutTaobao()
                        authorized = false
                        nickname = nil
                        message = "已退出淘宝授权，本地已同步的快递不会被删除"
                    }
                }
                .font(.caption2)
                .buttonStyle(.plain)
                .foregroundColor(.secondary)
            }
        }
        .padding(.vertical, 2)
        .glassListRow()
        .task {
            // 授权状态只在首次挂载时读一次，之后靠 sheet 回调与同步结果更新
            guard !didLoadAuth else { return }
            didLoadAuth = true
            authorized = ParcelPlatformAuth.isTaobaoAuthorized
            nickname = ParcelPlatformAuth.taobaoSession()?.nickname
        }
        .sheet(isPresented: $showAuth) {
            TaobaoAuthView { ok in
                showAuth = false
                if ok {
                    authorized = ParcelPlatformAuth.isTaobaoAuthorized
                    nickname = ParcelPlatformAuth.taobaoSession()?.nickname
                    message = "授权成功，正在同步第一批包裹…"
                    Task { await runSync() }
                }
            }
        }
    }

    private func runSync() async {
        syncing = true
        message = nil
        let result = await CainiaoSync.sync(into: dataManager)
        lastSyncEpoch = Date().timeIntervalSince1970
        message = result.summary
        syncing = false
        // 同步后重新读一次授权状态：如果返回的是"登录态过期"，说明 cookie 已废
        let stillAuthorized = ParcelPlatformAuth.isTaobaoAuthorized
        if stillAuthorized != authorized { authorized = stillAuthorized }
    }
}
