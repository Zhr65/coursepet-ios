// MARK: - 校园扫码流程页
//
// 扫完码之后去哪里。三条流程的成熟度不同，这里如实反映：
//
//   洗衣（U净）：接口清单完整（/controlBox/devices/scan → startWash → closeOrder），
//                接入就能用，但需要 U净 手机号账号（短信验证码登录）
//   洗浴（趣智）：/order/makeOrder → start → stop → finish，同样需要手机号账号
//   吹风（U净）：BLE 直连，需要逆向 hairdryer_ble_protocol 的指令格式 + 真机调试
//
// 现在这一页做的是：解析二维码、显示识别结果、把"下一步要什么"讲清楚，
// 并按流程给出可执行的入口。真实下单调用等账号打通后接进来——
// 不在没打通时假装能用，那只会让人站在洗衣机前干等。
import SwiftUI

struct CampusFlowView: View {
    let flow: CampusFlow
    let content: String

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ZStack {
                GlassBackdrop().ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 16) {
                        headerCard
                        parsedCard
                        nextStepCard
                        Spacer(minLength: 20)
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                }
            }
            .navigationTitle(flow.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") {
                        CampusQRRouter.shared.finishFlow()
                        dismiss()
                    }
                }
            }
        }
    }

    // MARK: 顶部

    private var headerCard: some View {
        GlassCard(cornerRadius: 20, padding: 18) {
            VStack(spacing: 10) {
                Image(systemName: flow.icon)
                    .font(.system(size: 34, weight: .light))
                    .foregroundColor(.indigo)
                    .frame(width: 66, height: 66)
                    .background(Circle().fill(Color.indigo.opacity(0.12)))
                Text(flow.title)
                    .font(.headline)
                Text(flow.subtitle)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            .frame(maxWidth: .infinity)
        }
    }

    // MARK: 二维码解析结果

    private var parsedCard: some View {
        GlassCard(cornerRadius: 16, padding: 14) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "qrcode")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Text("扫码内容")
                        .font(.caption.weight(.medium))
                        .foregroundColor(.secondary)
                    Spacer()
                }
                Text(content.isEmpty ? "（无内容）" : content)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundColor(.primary)
                    .lineLimit(4)
                    .truncationMode(.middle)
                    .textSelection(.enabled)

                if let deviceID = Self.extractDeviceID(content) {
                    Divider().opacity(0.4)
                    HStack(spacing: 6) {
                        Text("设备编号")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                        Text(deviceID)
                            .font(.system(size: 13, weight: .semibold, design: .monospaced))
                            .foregroundColor(.indigo)
                        Spacer()
                        Button {
                            UIPasteboard.general.string = deviceID
                            UINotificationFeedbackGenerator().notificationOccurred(.success)
                        } label: {
                            Image(systemName: "doc.on.doc")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                }
            }
        }
    }

    // MARK: 下一步

    private var nextStepCard: some View {
        GlassCard(cornerRadius: 16, padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                Text("下一步")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.secondary)

                switch flow {
                case .shower:
                    step("qrcode.viewfinder",
                         "已识别趣智洗浴设备",
                         "开始洗浴需要先登录趣智账号（手机号 + 短信验证码，一次性）")
                case .washer:
                    step("washer.fill",
                         "已识别 U净 洗衣设备",
                         "可查看该楼层洗衣机空闲状态，选空机下单启动")
                case .hairdryer:
                    step("antenna.radiowaves.left.and.right",
                         "已识别 U净 吹风设备",
                         "吹风机走蓝牙直连，首次连接需要授权蓝牙权限")
                }
            }
        }
    }

    private func step(_ icon: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(.indigo)
                .frame(width: 26, height: 26)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.indigo.opacity(0.12)))
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.medium))
                Text(detail)
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
    }

    // MARK: 解析

    /// 从二维码内容里抠设备编号。
    /// 见过的真实格式（新理 Lite 从 APK 提取）：
    ///   吹风：`type=Ujing&uuid=<36位>` 或 `uuid=<36位>&type=Ujing`
    /// 其它形态先原样返回整串（至少让用户能复制），后续按真实码补齐规则。
    static func extractDeviceID(_ content: String) -> String? {
        let s = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        // uuid=
        if let r = s.range(of: "uuid=") {
            let tail = s[r.upperBound...]
            let id = tail.prefix { $0 != "&" && !$0.isWhitespace }
            if !id.isEmpty { return String(id) }
        }
        // deviceNo= / deviceId= / devNo=
        for key in ["deviceNo=", "deviceId=", "devNo=", "equipmentNo="] {
            if let r = s.range(of: key) {
                let tail = s[r.upperBound...]
                let id = tail.prefix { $0 != "&" && !$0.isWhitespace }
                if !id.isEmpty { return String(id) }
            }
        }
        // 纯编号（无参数结构、长度合理）
        if !s.contains("=") && !s.contains("/") && s.count >= 4 && s.count <= 40 {
            return s
        }
        return nil
    }
}
