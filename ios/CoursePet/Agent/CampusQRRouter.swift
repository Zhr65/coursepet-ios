// MARK: - 校园扫码路由
//
// 解决的问题：锁屏扫码要「扫完直接进对应流程」，中间不跳第三方 App。
//
// 链路：
//   锁屏小组件  coursepet://scan?target=shower
//     ↓ 主 App handleDeepLink
//   CampusQRRouter.begin(target:)
//     ↓ 记下意图，拉起扫码器
//   ScanCodeView 扫到字符串
//     ↓ 按 content 形态判断是趣智 / U净 / 吹风
//   对应流程页（洗浴下单 / 洗衣空机 / 吹风 BLE）
//
// 为什么用单例：扫码器是 ContentView 根部的 fullScreenCover，而发起方可能是
// 学校页的按钮、锁屏小组件深链、或通知。统一走一个中枢比每个入口各挂一份状态省事，
// 也避免"两个入口同时要求扫码"时状态互相覆盖。
import Foundation
import SwiftUI

/// 扫码后要去的流程
enum CampusFlow: String, Identifiable {
    case shower      // 趣智校园洗浴
    case washer      // U净 洗衣
    case hairdryer   // U净 吹风（BLE）

    var id: String { rawValue }

    var title: String {
        switch self {
        case .shower:    return "校园洗浴"
        case .washer:    return "校园洗衣"
        case .hairdryer: return "校园吹风"
        }
    }

    var subtitle: String {
        switch self {
        case .shower:    return "趣智校园热水"
        case .washer:    return "U净 空机查询"
        case .hairdryer: return "U净自助 · 需蓝牙"
        }
    }

    var icon: String {
        switch self {
        case .shower:    return "shower.fill"
        case .washer:    return "washer.fill"
        case .hairdryer: return "wind"
        }
    }
}

@MainActor
final class CampusQRRouter: ObservableObject {

    static let shared = CampusQRRouter()

    /// 当前正在等待扫码的目标流程（nil = 通用扫码）
    @Published var pending: CampusFlow?
    /// 扫到的原始内容
    @Published var scannedContent: String?
    /// 是否要弹出扫码器（由 ContentView 监听从 false→true 来触发 fullScreenCover）
    @Published var shouldPresentScanner = false
    /// 扫码完成后要弹的流程页
    @Published var activeFlow: CampusFlow?

    private init() {}

    /// 从某个入口发起扫码
    func begin(target: CampusFlow?) {
        pending = target
        scannedContent = nil
        shouldPresentScanner = true
    }

    /// 扫码器把结果交回来。
    /// 这里做一次内容归因：即便入口没指定 target，也能从二维码内容判断该走哪条流程。
    func handleScanned(_ content: String) {
        scannedContent = content
        let flow = pending ?? Self.inferFlow(from: content)
        pending = nil
        shouldPresentScanner = false
        if let flow {
            activeFlow = flow
        }
    }

    /// 取消扫码（用户点了取消/扫完不需要后续流程）
    func cancel() {
        pending = nil
        scannedContent = nil
        shouldPresentScanner = false
    }

    func finishFlow() {
        activeFlow = nil
        scannedContent = nil
    }

    /// 按二维码内容推断流程。
    /// 依据是新理 Lite 里的真实码格式（从 APK 提取）：
    ///   吹风：type=Ujing&uuid=<36 位>
    ///   洗衣：U净 的洗衣机二维码（phoenix.ujing.online / washer / laundry / scanWasherCode）
    ///   洗浴：趣智的设备编号（v3-api.china-qzxy.cn / qzxy / shower）
    /// 判断顺序按"特征最独特优先"，避免互相误判。
    nonisolated static func inferFlow(from content: String) -> CampusFlow? {
        let s = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        let lower = s.lowercased()

        // 吹风：APK 里明确的 Ujing + uuid 格式
        if lower.contains("type=ujing") || (lower.contains("ujing") && lower.contains("uuid")) {
            return .hairdryer
        }
        // U净 洗衣：先判 ujing（域名/路径特征比"qzxy"更独特）
        if lower.contains("ujing.online") || lower.contains("phoenix.ujing")
            || lower.contains("scanwashercode") || lower.contains("washer")
            || lower.contains("laundry") || lower.contains("deviceno=") {
            return .washer
        }
        // 趣智：域名或参数特征
        if lower.contains("china-qzxy") || lower.contains("qzxy") || lower.contains("shower") {
            return .shower
        }
        // 纯设备编号：无法区分时交给调用方处理（进通用流程）
        return nil
    }
}
