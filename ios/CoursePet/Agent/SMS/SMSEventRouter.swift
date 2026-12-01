// MARK: - 短信事件路由器（短信管家的大脑，端侧闭合）
// 两条入口汇到这里：
//   路径 A（灰色）：CoreTelephony 私有 API 监听（SMSSyncManager），App 活着就自动收
//   路径 B（正规）：快捷指令「收到信息」自动化 → ReceiveSMSIntent，App 被杀也能跑
// 四类动作（短信原文不过咱们服务器；Bark 镜像只发通知内容到 Bark 官方接口）：
//   快递      → 解析取件码/驿站/单号 → 自动入快递库 → 本地通知确认 + Bark 镜像
//   验证码    → 抠出验证码 → 自动复制剪贴板 → 本地通知（不 Bark：码不过第三方）
//   银行/支付 → 能解析出金额就自动记一笔账（BankPayParser）+ 通知/Bark；解析不出则只提醒
//   学校/教务 → 截断入长期记忆（宠物下次聊天想得起来）+ 本地通知
// 其余短信静默忽略。同一条短信双路都送到时靠 60 秒指纹去重，只处理一次。
import Foundation
import UIKit
import UserNotifications

enum SMSEventRouter {

    // MARK: - 总开关（设置页「短信助手」；关掉后两条路径都静默）
    static var isEnabled: Bool {
        UserDefaults.standard.bool(forKey: "sms.enabled")
    }

    // MARK: - 分类结果
    enum SMSEvent {
        case parcel(code: String, station: String?, tracking: String?)
        case otp(code: String)
        case bankPay
        case schoolNotice
        case ignore
    }

    // MARK: - 去重（路径 A/B 双保险：同内容 60 秒内只处理一次）
    private static var recentFingerprints: [String: Date] = [:]
    private static let dedupWindow: TimeInterval = 60

    // MARK: - 唯一入口（同步执行，主线程）
    /// 处理一条短信，返回处理摘要（快捷指令弹窗 / 设置页测试按钮展示用）。
    /// dryRun = true 时纯演示：只走分类识别，不落库、不复制剪贴板、不发任何通知
    /// （设置页测试按钮专用；也不受总开关和去重限制——演示随时可做）
    @MainActor
    @discardableResult
    static func handle(sender: String, text: String, dryRun: Bool = false) -> String {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return "短信内容是空的，没处理" }

        if !dryRun {
            guard isEnabled else { return "短信自动处理已在 App 设置里关闭" }
            // 去重：同一条短信两条路径都会送到，窗口内第二份直接丢弃
            let now = Date()
            recentFingerprints = recentFingerprints.filter { now.timeIntervalSince($0.value) < 300 }
            if let seen = recentFingerprints[body], now.timeIntervalSince(seen) < dedupWindow {
                return "（60 秒内已处理过同一条短信，跳过重复件）"
            }
            recentFingerprints[body] = now
        }

        let tag = dryRun ? "（演示模式，没有真的执行）" : ""

        switch classify(sender: sender, text: body) {
        case let .parcel(code, station, tracking):
            let stationText = station ?? "未识别驿站"
            if dryRun {
                var line = "测试通过：识别为快递短信，取件码 \(code)，驿站 \(stationText)"
                if let tracking { line += "，单号 \(tracking)" }
                return line + "。" + tag
            }
            var parcel = ParcelItem(
                code: code,
                station: stationText,
                note: "短信自动识别 · \(sender.isEmpty ? "未知号码" : sender)",
                trackingNumber: tracking)
            // 标来源：平台同步命中这条记录时不覆盖，界面也能区分"短信记的"和"同步来的"
            parcel.source = "sms"
            DataManager.shared.addParcel(parcel)
            ActivityTimelineStore.record(icon: "shippingbox",
                                         title: "从短信记下了一个快递",
                                         detail: "取件码 \(code) · \(stationText)")
            notify(title: "📦 快递已记上", body: "取件码 \(code) · \(stationText)")
            BarkPush.send(title: "📦 快递已记上", body: "取件码 \(code) · \(stationText)", group: "CoursePet短信")
            return "已记上快递：取件码 \(code)，驿站 \(stationText)"

        case let .otp(code):
            if dryRun {
                return "测试通过：识别为验证码 \(code)，真实短信到来时会自动复制到剪贴板并弹通知。\(tag)"
            }
            UIPasteboard.general.string = code
            ActivityTimelineStore.record(icon: "keyboard",
                                         title: "从短信复制了一个验证码",
                                         detail: "\(displayName(sender)) · \(code)")
            notify(title: "验证码已复制：\(code)", body: "\(displayName(sender))：\(String(body.prefix(60)))")
            return "验证码 \(code) 已复制到剪贴板"

        case .bankPay:
            if dryRun {
                // 演示模式：把解析结果一并吐出来，方便在「设置 → 短信助手」里验证正则
                guard let parsed = BankPayParser.parse(body) else {
                    return "测试通过：识别为银行/支付短信，但金额没解析出来 —— 真实到来时只弹通知、不记账。\(tag)"
                }
                let notePart = parsed.note.isEmpty ? "无备注" : parsed.note
                let suffix = parsed.isExpense ? "，真实到来时会自动记一笔账" : "，属非支出，真实到来时只提醒不记账"
                return "测试通过：银行/支付短信，解析为 ¥\(money(parsed.amount)) · 分类「\(parsed.category)」· \(notePart)\(suffix)。\(tag)"
            }
            // 能明确判定为「支出」→ 直接落账。账本只在手机本地（ledger.json），不经过服务器
            if let parsed = BankPayParser.parse(body), parsed.isExpense {
                DataManager.shared.addLedgerEntry(LedgerEntry(
                    amount: parsed.amount,
                    category: parsed.category,
                    note: parsed.note.isEmpty ? nil : parsed.note,
                    source: "短信"))
                let amountText = money(parsed.amount)
                let detail = "¥\(amountText) · \(parsed.category)"
                    + (parsed.note.isEmpty ? "" : " · \(parsed.note)")
                ActivityTimelineStore.record(icon: "yensign.circle",
                                             title: "从短信记了一笔账",
                                             detail: detail)
                notify(title: "💳 已记一笔 ¥\(amountText)",
                       body: "\(detail)（短信自动记，记错可在账本里删）")
                BarkPush.send(title: "💳 已记账 ¥\(amountText)", body: detail, group: "CoursePet短信")
                return "已自动记一笔：¥\(amountText) · \(parsed.category)"
            }
            // 金额没解析出来 / 方向存疑 → 保持原行为，只转发提醒，绝不硬猜一个数字记账
            ActivityTimelineStore.record(icon: "creditcard",
                                         title: "收到一条银行/支付短信",
                                         detail: String(body.prefix(40)))
            let brief = String(body.prefix(120))
            notify(title: "💳 \(displayName(sender))", body: brief)
            BarkPush.send(title: "💳 银行/支付提醒", body: "\(displayName(sender))：\(brief)", group: "CoursePet短信")
            return "银行/支付提醒已转发（金额未识别，未记账）"

        case .schoolNotice:
            if dryRun {
                return "测试通过：识别为学校/教务通知，真实到来时会记进宠物长期记忆。\(tag)"
            }
            AgentMemoryStore.remember(["收到学校通知（\(dateText())）：\(String(body.prefix(90)))"])
            ActivityTimelineStore.record(icon: "graduationcap",
                                         title: "把学校通知记进了记忆",
                                         detail: String(body.prefix(40)))
            notify(title: "🎓 学校通知已记进记忆", body: String(body.prefix(100)))
            return "学校通知已记进记忆，之后聊天我能想起来"

        case .ignore:
            return "普通短信，已静默忽略"
        }
    }

    // MARK: - 分类（纯本地正则，零网络零 token）
    static func classify(sender: String, text: String) -> SMSEvent {
        // 1) 验证码最优先：银行/学校短信也常夹验证码，先到先得；
        //    "取件码/提货码"不含这些关键词，不会误入本分支
        if let code = extractOTP(text) { return .otp(code: code) }
        // 2) 快递：ParcelSmsParser 认出取件码才算（解析失败绝不猜数据）
        if let parsed = ParcelSmsParser.parse(text) {
            return .parcel(code: parsed.code, station: parsed.station,
                           tracking: ParcelSmsParser.extractTrackingNumber(text))
        }
        // 3) 银行/支付：关键词 + 金额双条件（只有关键词不弹，避免营销短信刷屏）
        if bankKeywords.contains(where: text.contains), hasAmount(text) {
            return .bankPay
        }
        // 4) 学校/教务
        if schoolKeywords.contains(where: text.contains) {
            return .schoolNotice
        }
        return .ignore
    }

    // MARK: - 正则库
    /// 银行/支付关键词（命中其一 + 金额才算）
    private static let bankKeywords = [
        "银行", "储蓄卡", "信用卡", "余额", "扣款", "支出", "收入", "到账", "入账",
        "转账", "退款", "工资", "花呗", "支付宝", "微信支付", "财付通", "尾号",
    ]
    /// 学校/教务关键词（命中其一即入记忆）
    private static let schoolKeywords = [
        "教务处", "教务系统", "学院", "大学", "学校", "辅导员", "班主任",
        "选课", "调课", "停课", "补考", "考试", "成绩", "奖学金",
        "开学", "校医院", "校园卡", "图书馆", "讲座", "期末",
    ]
    /// 金额样式：¥123 或 123.45 元
    private static let amountRegex = try? NSRegularExpression(pattern: #"(?:[¥￥]\s*\d)|(\d[\d,]*(?:\.\d{1,2})?\s*元)"#)

    private static func hasAmount(_ text: String) -> Bool {
        guard let regex = amountRegex else { return false }
        let ns = text as NSString
        return regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) != nil
    }

    /// 验证码：关键词后 0~8 个非字母数字字符 + 4~8 位字母数字码
    /// （"回复TD退订"里的 TD 只有 2 位，够不到 4 位下限，不会误报）
    private static func extractOTP(_ text: String) -> String? {
        let pattern = #"(?:验证码|校验码|动态密码|动态码|确认码|verification code|code is)[^0-9A-Za-z]{0,8}([0-9A-Za-z]{4,8})"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = text as NSString
        guard let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges > 1 else { return nil }
        return ns.substring(with: match.range(at: 1))
    }

    // MARK: - 展示辅助
    /// 常见客服短号 → 人话名（银行短信标题更友好）
    private static func displayName(_ sender: String) -> String {
        switch sender {
        case "95588": return "工商银行"
        case "95533": return "建设银行"
        case "95599": return "农业银行"
        case "95566": return "中国银行"
        case "95555": return "招商银行"
        case "95580": return "邮储银行"
        case "95528": return "交通银行"
        case "95568": return "民生银行"
        case "10086": return "中国移动"
        case "10010": return "中国联通"
        case "10000": return "中国电信"
        case "12306": return "12306 铁路"
        default: return sender.isEmpty ? "短信" : sender
        }
    }

    private static func dateText(_ date: Date = Date()) -> String {
        let f = DateFormatter()
        f.dateFormat = "M月d日 HH:mm"
        return f.string(from: date)
    }

    /// 金额显示：固定两位小数（¥25.5 显示成 ¥25.50，账目上更像账目）
    private static func money(_ value: Double) -> String {
        String(format: "%.2f", value)
    }

    // MARK: - 本地通知（前台也弹：NotificationRouter 会 banner + 声音）
    private static func notify(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let request = UNNotificationRequest(
            identifier: "coursepet_sms_\(UUID().uuidString)", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { _ in }
    }

    // Bark 镜像逻辑已上移至共用组件 BarkPush（短信/事件提醒双处共用），
    // 隐私边界不变：只发"通知内容"到 Bark 官方接口 api.day.app，不经过咱们服务器。
}
