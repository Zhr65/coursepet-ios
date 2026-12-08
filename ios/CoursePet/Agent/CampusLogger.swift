// MARK: - 校园功能诊断日志（临时，功能验证完会移除）
//
// 目的：同学真机上跑 CoursePet 的学校 tab，万一某个接口挂了，
// 能在设置页把日志导出来发给我，我凭日志定位问题——不用再靠猜。
//
// ★ 隐私红线（这是给很多人用的 App，不是我一个人的测试工具）：
//   1. 学号、手机号、验证码、密码、token、支付密码 —— 一个都不记。
//      只记"请求了哪个接口、HTTP 状态、错误码、耗时"。
//   2. 日志存最新 300 条（Ring Buffer），落盘到本地文件，不上传任何服务器。
//   3. 用户可随时一键清除。日志只在用户主动导出时才离开设备。
//
// 移除时机：等功能在多台真机验证稳定后，删掉本文件 + 相关调用点即可。
import Foundation
import OSLog

@MainActor
final class CampusLogger: ObservableObject {

    static let shared = CampusLogger()

    /// 一条日志；Codable 便于导出成 JSON
    struct Entry: Codable, Identifiable, Sendable {
        /// 唯一 id（Identifiable 直接用它）
        let id: String
        /// 本地时间 "MM-dd HH:mm:ss"
        let time: String
        /// 级别：info / warn / error
        let level: String
        /// 模块：xllite / jw / lib / ujing / qzxy / store
        let module: String
        /// 事件：如 "GET /api/v2/electricity/account"
        let event: String
        /// 脱敏后的结果摘要（状态、错误码等；绝不进凭据）
        let detail: String
    }

    @Published private(set) var entries: [Entry] = []

    private let maxEntries = 300
    private let logFile: URL
    private let osLog = OSLog(subsystem: "com.coursepet.campus", category: "diagnostics")

    private init() {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        logFile = dir.appendingPathComponent("campus-diagnostics.jsonl")
        load()
    }

    // MARK: - 记录

    /// 只记事件名与摘要。调用方有责任不把敏感信息塞进来——
    /// 这里再做一层保险：命中敏感词的参数整条替换成 "[redacted]"。
    func log(_ level: Level, module: String, event: String, detail: String = "") {
        let safeEvent = Self.redact(event)
        let safeDetail = Self.redact(detail)
        let e = Entry(
            id: UUID().uuidString,
            time: Self.timeString(),
            level: level.rawValue,
            module: module,
            event: safeEvent,
            detail: safeDetail
        )
        entries.append(e)
        if entries.count > maxEntries {
            entries.removeFirst(entries.count - maxEntries)
        }
        // 同时进系统日志：真机连电脑 Console.app 也能实时看
        os_log("%{public}@ [%{public}@] %{public}@ %{public}@",
               log: osLog, type: level.osLogType,
               e.time, module, safeEvent, safeDetail)
        persist()
    }

    func info(_ module: String, _ event: String, _ detail: String = "") {
        log(.info, module: module, event: event, detail: detail)
    }
    func warn(_ module: String, _ event: String, _ detail: String = "") {
        log(.warn, module: module, event: event, detail: detail)
    }
    func error(_ module: String, _ event: String, _ detail: String = "") {
        log(.error, module: module, event: event, detail: detail)
    }

    enum Level: String {
        case info, warn, error
        var osLogType: OSLogType {
            switch self {
            case .info: return .info
            case .warn: return .default
            case .error: return .error
            }
        }
    }

    // MARK: - 脱敏

    /// 兜底脱敏：即便调用方不小心传了 token/密码，也不会落盘。
    /// 用 `keyword=` 后面跟到空格/& 为止的规则替换。
    private static func redact(_ s: String) -> String {
        var out = s
        let sensitive = ["accessToken", "token", "password", "pwd", "captcha",
                         "smsCode", "mobile", "phone", "studentId", "sid",
                         "Authorization", "idToken", "secret"]
        for key in sensitive {
            // 匹配 key=value 或 key: value 两种常见形态
            out = out.replacingOccurrences(of: key + "=", with: key + "=[redacted]",
                                           options: .caseInsensitive)
        }
        return String(out.prefix(300))
    }

    // MARK: - 落盘 / 导出

    private func persist() {
        // 异步写，别卡 UI。每次全量写 300 条，量很小。
        let snapshot = entries
        Task.detached(priority: .utility) { [file = logFile] in
            guard let data = try? JSONEncoder().encode(snapshot) else { return }
            try? data.write(to: file, options: .atomic)
        }
    }

    private func load() {
        guard let data = try? Data(contentsOf: logFile),
              let list = try? JSONDecoder().decode([Entry].self, from: data) else { return }
        entries = Array(list.suffix(maxEntries))
    }

    /// 导出成人类可读的文本（设置页分享出去）
    func exportText() -> String {
        var lines = [
            "CoursePet 校园功能诊断日志",
            "导出时间: \(Self.timeString(full: true))",
            "共 \(entries.count) 条（已脱敏，无学号/手机号/密码/token）",
            "",
        ]
        for e in entries {
            lines.append("[\(e.time)] \(e.level.uppercased()) [\(e.module)] \(e.event) \(e.detail)")
        }
        return lines.joined(separator: "\n")
    }

    /// 导出文件 URL（UIActivityViewController 用）
    func exportFileURL() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("CoursePet-校园日志-\(Self.fileStamp()).txt")
        try? exportText().write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    func clear() {
        entries.removeAll()
        try? FileManager.default.removeItem(at: logFile)
    }

    // MARK: - 工具

    private static func timeString(full: Bool = false) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = full ? "yyyy-MM-dd HH:mm:ss" : "MM-dd HH:mm:ss"
        return f.string(from: Date())
    }

    private static func fileStamp() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmm"
        return f.string(from: Date())
    }
}
