// MARK: - Agent 数据模型
// 定义"宠物管家"对话系统的核心数据结构。
// 三类消息与 OpenAI Function Calling 协议对齐：
//   user      → 用户说的话
//   assistant → 模型的回复；若模型决定调用工具，则附带 toolCalls（不说话只调工具）
//   tool      → 本地工具的执行结果，通过 toolCallId 关联回那次调用
import Foundation

// MARK: 一次工具调用请求（模型发起）
struct AgentToolCall {
    let id: String            // 调用唯一 id，回填结果时必须带上
    let functionName: String  // 要调用的工具名
    let argumentsJSON: String // 参数 JSON 字符串，如 "{\"title\":\"高数作业\"}"
}

// MARK: 引擎内部的消息表示（与 API 协议解耦）
struct AgentMessage {
    enum Role: String {
        case system = "system"
        case user = "user"
        case assistant = "assistant"
        case tool = "tool"
    }
    var role: Role
    var content: String
    /// assistant 消息可能附带的工具调用（模型决定"我要查一下"）
    var toolCalls: [AgentToolCall] = []
    /// tool 消息必须携带的调用 id（告诉模型这个结果对应哪次调用）
    var toolCallID: String? = nil
    /// 拍照多模态：user 消息附带的 base64 JPEG（仅发送当轮生效）
    var imageBase64: String? = nil

    static func user(_ text: String, image: String? = nil) -> AgentMessage {
        AgentMessage(role: .user, content: text, imageBase64: image)
    }
    static func assistant(_ text: String) -> AgentMessage {
        AgentMessage(role: .assistant, content: text)
    }
    static func toolResult(id: String, name: String, content: String) -> AgentMessage {
        AgentMessage(role: .tool, content: content, toolCallID: id)
    }
}

// MARK: 聊天界面的展示消息（UI 层专用，比引擎消息多一个"工具调用过程"标签）
struct ChatDisplayMessage: Identifiable {
    enum Kind {
        case user                       // 用户气泡
        case assistant                  // 宠物回复气泡
        case toolTrace(String)          // "🔍 查了一下课表…" 过程标签
        case error                      // 出错提示
        case card(AgentCard)            // 模式 11：可点击直达的结构化卡片
        case confirmation(AgentConfirmation) // 写操作确认卡：先出卡等用户点头再落库
        case image(Data)                // 生图结果：宠物画好的图直接展示在聊天流（不入对话历史）
    }
    let id = UUID()
    let kind: Kind
    /// var：流式回答要把增量片段追加进同一个气泡（只读时是 let，编译不过）
    var text: String
    /// 流式增量片段：true = 这是 answer 的一小段，应追加到上一条 assistant 气泡而不是新建
    var isDelta: Bool = false
    /// 拍照多模态：用户气泡里展示的图片（仅 user 消息携带）
    var imageData: Data? = nil
}

// MARK: 显示层文本清洗（聊天气泡）：剥掉 Markdown 格式符号
// 模型（尤其 GLM 系）常无视 prompt 守则硬输出 **加粗**/# 标题/` 代码记号，在显示层兜底剥掉；
// 语音播报另有 AgentSpeech.spokenClean（还去 emoji、换行变句读），这里是打字显示版（保留 emoji 和换行）。
enum AgentTextClean {
    static func display(_ text: String) -> String {
        var s = text
        s = s.replacingOccurrences(of: "**", with: "")
        s = s.replacingOccurrences(of: "##", with: "")
        s = s.replacingOccurrences(of: "#", with: "")
        s = s.replacingOccurrences(of: "`", with: "")
        // 行首项目符："- xxx" / "* xxx" / "• xxx" → "· xxx"（保留列表视觉结构，且与守则约定的"· "短列表一致）
        s = s.replacingOccurrences(of: #"(?m)^\s*[-*•]\s+"#, with: "· ", options: .regularExpression)
        return s
    }
}

// MARK: 模式 11 结构化卡片（Agent 输出 = UI）
// Agent 回答不只吐文字，还能吐卡片 schema：作业卡/课表卡/账单卡直接在聊天里渲染，
// 点击走 coursepet:// 深链直达对应页面。数据形态与后端 tools.py _show_card 对齐。
struct AgentCard {
    enum CardType: String {
        case homework   // 作业/DDL 列表卡 → 事务页
        case schedule   // 今日课表卡 → 课表页
        case bill       // 本月账单卡 → 事务页（记账分段）
        case jump       // 外部服务跳转卡（订酒店/点外卖等）→ Safari 打开平台网页
    }
    struct Item {
        let primary: String     // 主标题：课程名/作业名/分类名
        let secondary: String   // 次要信息：时间/截止/金额
        let tertiary: String    // 补充信息：教室/关联课程/笔数
    }
    let cardType: CardType
    let title: String
    let items: [Item]
    let summary: String
    let platform: String    // jump 卡：平台标识（meituan/ctrip/taobao…），其余卡为空
    let query: String       // jump 卡：要搜/买的东西，其余卡为空

    /// 卡片点击后的直达路由（coursepet:// 已在主 App onOpenURL 注册）
    var deepLink: URL? {
        switch cardType {
        case .schedule: return URL(string: "coursepet://schedule")
        case .homework, .bill: return URL(string: "coursepet://todo")
        case .jump: return jumpURL
        }
    }

    /// jump 卡平台显示名（未知平台显示"网页"）
    var platformName: String { Self.platformNames[platform] ?? "网页" }

    /// jump 卡跳转链接：模型只给 platform+query，URL 一律由端侧白名单拼接（防注入/防幻觉链接）。
    /// 外卖/酒店类平台 H5 搜索参数不稳定 → 跳平台首页，要搜的内容展示在卡片上让用户自己搜。
    var jumpURL: URL? {
        let q = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        switch platform {
        case "taobao":   return URL(string: "https://s.taobao.com/search?q=\(q)")
        case "jd":       return URL(string: "https://search.jd.com/Search?keyword=\(q)")
        case "ctrip":    return URL(string: "https://hotels.ctrip.com/")
        case "meituan":  return URL(string: "https://h5.waimai.meituan.com/")
        case "eleme":    return URL(string: "https://h5.ele.me/")
        case "dianping": return URL(string: "https://www.dianping.com/")
        case "12306":    return URL(string: "https://www.12306.cn/index/")
        case "fliggy":   return URL(string: "https://www.fliggy.com/")
        case "netease":  return URL(string: "https://music.163.com/")
        case "bilibili": return URL(string: "https://search.bilibili.com/all?keyword=\(q)")
        case "amap":     return URL(string: "https://m.amap.com/")
        default:         return URL(string: "https://www.bing.com/search?q=\(platform)%20\(q)")
        }
    }

    /// jump 卡私有 scheme 直跳（只配把握大的平台）：先试 scheme 直拉 App，
    /// 没装/失败时由调用方回落 jumpURL（https）——装了 App 的真机上 https 走
    /// Universal Links 本身也会优先拉 App，scheme 只是提高命中率。
    var schemeURL: URL? {
        switch platform {
        case "taobao":   return URL(string: "taobao://")
        case "jd":       return URL(string: "openapp.jdmobile://")
        case "ctrip":    return URL(string: "ctrip://")
        case "meituan":  return URL(string: "meituanwaimai://")
        case "eleme":    return URL(string: "eleme://")
        case "dianping": return URL(string: "dianping://")
        case "fliggy":   return URL(string: "fliggy://")
        case "netease":  return URL(string: "orpheus://")
        case "bilibili": return URL(string: "bilibili://")
        case "amap":     return URL(string: "iosamap://")
        default:         return nil
        }
    }

    static let platformNames = [
        "meituan": "美团外卖", "eleme": "饿了么", "ctrip": "携程", "dianping": "大众点评",
        "taobao": "淘宝", "jd": "京东", "12306": "12306", "fliggy": "飞猪",
        "netease": "网易云音乐", "bilibili": "哔哩哔哩", "amap": "高德地图",
    ]

    var symbolName: String {
        switch cardType {
        case .homework: return "checklist"
        case .schedule: return "calendar"
        case .bill:     return "yensign.circle"
        case .jump:     return "safari"
        }
    }

    /// 解析 show_card 的参数 / 服务端 kind="card" 消息体；类型或条目非法时返回 nil
    static func parse(_ jsonText: String) -> AgentCard? {
        guard let data = jsonText.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let typeRaw = obj["cardType"] as? String,
              let cardType = CardType(rawValue: typeRaw),
              let rawItems = obj["items"] as? [[String: Any]]
        else { return nil }
        let items: [Item] = rawItems.compactMap { raw in
            guard let primary = (raw["primary"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines), !primary.isEmpty
            else { return nil }
            return Item(primary: String(primary.prefix(60)),
                        secondary: raw["secondary"] as? String ?? "",
                        tertiary: raw["tertiary"] as? String ?? "")
        }
        guard !items.isEmpty else { return nil }
        let rawTitle = (obj["title"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return AgentCard(
            cardType: cardType,
            title: rawTitle.isEmpty ? defaultTitle(cardType) : String(rawTitle.prefix(30)),
            items: Array(items.prefix(12)),
            summary: (obj["summary"] as? String) ?? "",
            platform: (obj["platform"] as? String) ?? "",
            query: (obj["query"] as? String) ?? ""
        )
    }

    private static func defaultTitle(_ type: CardType) -> String {
        switch type {
        case .homework: return "未完成作业"
        case .schedule: return "今日课表"
        case .bill:     return "本月账单"
        case .jump:     return "去完成"
        }
    }
}

// MARK: - 写操作确认卡（写工具不直接落库，先出卡等用户点头）
// 双端同构：端侧工具 / 服务器意图卡都返回 {"confirmation": {...}} JSON，
// 引擎（端侧 ReAct 循环 / 服务器 kind="confirmation" 事件）识别后渲染成本卡片。
// 用户点「记上」→ 引擎 resolveConfirmation 本地执行 DataManager 写入；
// 点「先不用」→ 只改卡片状态，不产生任何写入。防"说一句话就替用户改数据"。
struct AgentConfirmation {
    enum Action: String {
        case addLedger = "add_ledger"         // 记一笔账（rawValue 与工具侧 confirmJSON 的 action 字段对齐）
        case addHomework = "add_homework"     // 加一条待办
        case setReminder = "set_reminder"     // 定时提醒
        case addCountdown = "add_countdown"   // 倒计时
        case rememberThis = "remember_this"   // 记住这件事
        case modifySchedule = "modify_schedule" // 改课表（复制某天课程/加课/改课/删课）
        case manageHomework = "manage_homework" // 改作业（标记完成/改截止/删除）
        case manageParcel = "manage_parcel"     // 改快递（标记已取/删除）
        case manageLedger = "manage_ledger"     // 删账单
        case manageMemory = "manage_memory"     // 改记忆（忘掉/修正）
        case manageReminder = "manage_reminder" // 取消定时提醒
        case manageSettings = "manage_settings" // 改设置（白名单）
    }

    enum State: String, Equatable {
        case pending, confirmed, declined
    }

    let action: Action
    let title: String           // 卡片标题（如"记一笔账"）
    let lines: [String]         // 确认内容（每行一条，如"金额 ¥15.0"）
    let params: [String: Any]   // 原始工具参数（用户确认后执行用）
    var state: State = .pending

    var symbolName: String {
        switch action {
        case .addLedger:     return "yensign.circle"
        case .addHomework:   return "checklist"
        case .setReminder:   return "alarm"
        case .addCountdown:  return "hourglass"
        case .rememberThis:  return "brain.head.profile"
        case .modifySchedule: return "calendar.badge.plus"
        case .manageHomework: return "checkmark.circle"
        case .manageParcel:   return "shippingbox"
        case .manageLedger:   return "yensign.circle"
        case .manageMemory:   return "brain.head.profile"
        case .manageReminder: return "bell.slash"
        case .manageSettings: return "gearshape"
        }
    }

    /// 解析工具返回 / 服务器 confirmation 事件的 JSON；结构非法返回 nil
    static func parse(_ jsonText: String) -> AgentConfirmation? {
        guard let data = jsonText.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let conf = obj["confirmation"] as? [String: Any],
              let actionRaw = conf["action"] as? String,
              let action = Action(rawValue: actionRaw)
        else { return nil }
        let lines = (conf["lines"] as? [String])?
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty } ?? []
        let params = (conf["params"] as? [String: Any]) ?? [:]
        // lines 是卡片存在的意义：一条没有视为参数不合法（引擎会当普通文本回填）
        guard !lines.isEmpty else { return nil }
        let title = (conf["title"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return AgentConfirmation(
            action: action,
            title: title.isEmpty ? defaultTitle(action) : String(title.prefix(20)),
            lines: Array(lines.prefix(8)),
            params: params)
    }

    private static func defaultTitle(_ action: Action) -> String {
        switch action {
        case .addLedger:     return "记一笔账"
        case .addHomework:   return "记一条待办"
        case .setReminder:   return "定时提醒"
        case .addCountdown:  return "倒计时"
        case .rememberThis:  return "记住这件事"
        case .modifySchedule: return "改课表"
        case .manageHomework: return "改作业"
        case .manageParcel:   return "改快递"
        case .manageLedger:   return "删账单"
        case .manageMemory:   return "改记忆"
        case .manageReminder: return "取消提醒"
        case .manageSettings: return "修改设置"
        }
    }
}

// MARK: Agent 配置（设置页可改，Key 存 Keychain）
struct AgentConfig {
    /// OpenAI 兼容端点，默认 DeepSeek（国内直连、便宜、Function Calling 稳定）
    var baseURL: String
    /// API Key（不落 UserDefaults，只进 Keychain）
    var apiKey: String
    /// 模型名，如 deepseek-chat
    var model: String
    /// 图像理解模型（场景路由）：带图消息自动切换到此模型；空=跟随主模型。
    /// 同一家服务商共用接口地址与 Key（如主 glm-4.7-flash + 视觉 glm-5.3-flash）
    var visionModel: String = ""

    static let `default` = AgentConfig(
        baseURL: "https://api.deepseek.com/v1",
        apiKey: "",
        model: "deepseek-chat"
    )

    var isConfigured: Bool { !apiKey.isEmpty && !baseURL.isEmpty && !model.isEmpty }
}
