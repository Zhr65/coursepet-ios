// MARK: - 端侧长期记忆（零 VM 依赖）
// 与服务器端 MemoryEntry 表同思路，全部搬到本机：
//   1. 存储：UserDefaults JSON 数组（上限 200 条，进程内缓存；每条带 kind 分类与 source 来源）
//   2. 提取：每 3 轮对话后 fire-and-forget 调一次轻量 LLM，对照已有记忆输出
//      memory_diff（add 新增 / update 修正 / forget 过时）——端侧存储简单，update/forget 直接改删
//   3. 注入：AgentPromptBuilder.buildSystemPrompt 按 kind 分组取相关条目写进 system prompt
//   4. 服务器模式镜像：服务器提炼落库后，客户端拉 /agent/memory 合并进本地（管理页秒开、切模式不丢）
// 失败静默：提取/同步失败不影响对话主流程（宁可忘了也不打扰）。
import Foundation

struct AgentMemoryFact: Codable, Equatable {
    var fact: String
    var createdAt: Date
    // 以下字段后加，老数据 JSON 缺失时合成解码自动给 nil（decodeIfPresent）
    var kind: String?      // fact/preference/person/promise，nil 视为 fact
    var source: String?    // auto=端侧自动提炼 / server=服务器镜像同步 / manual=手动加，nil 视为 auto
    /// 重要度 1~5：模型在提炼时自评，召回排序与淘汰都看它。nil 视为 3（中等）。
    /// 加这个字段的意义：旧实现里所有记忆权重一样，200 条塞满后淘汰的是"最早记的"，
    /// 而不是"最不重要的"——结果"主人叫浩哥"这种会被一个月前的临时取件码挤掉。
    var importance: Int? = nil
    /// 最近一次被召回注入 system prompt 的时间。衰减层的时间基准（不是创建时间）。
    var lastHitAt: Date? = nil
    /// 被召回次数：命中越多说明越常用，重要度跟着涨（封顶 5）
    var hitCount: Int? = nil

    var resolvedKind: String { (kind ?? "fact") }
    var resolvedImportance: Int { min(5, max(1, importance ?? 3)) }
    var sourceLabel: String {
        switch source {
        case "server": return "服务器同步"
        case "manual": return "手动添加"
        case "auto": return "聊天里记住的"
        default: return "聊天里记住的"
        }
    }
}

enum AgentMemoryStore {
    /// 记忆是**用户数据**，必须按数据集隔离：不加前缀的话，换账号后新用户会读到
    /// 上一个人的全部长期记忆（"主任叫浩哥""在准备考研"），这是最尴尬的一种串数据。
    private static var key: String { DataManager.scopedKey("agent.memory.facts") }
    private static let maxCount = 200
    private static var cache: [AgentMemoryFact]?
    /// 缓存属于哪个数据集：切账号后必须整份重读，否则新用户会看到上一个人的记忆
    private static var cacheScope: String?

    static func loadAll() -> [AgentMemoryFact] {
        let scope = DataManager.activeScope
        if let cache, cacheScope == scope { return cache }
        cacheScope = scope
        guard let data = UserDefaults.standard.data(forKey: key),
              let items = try? JSONDecoder().decode([AgentMemoryFact].self, from: data) else {
            cache = []
            return []
        }
        cache = items
        return items
    }

    /// system prompt 注入用：称呼类 PROFILE 记忆常驻置顶 + 其余按加权分数取 top-N。
    /// 打分 = 0.55 语义相关 + 0.15 重要度 + 0.15 新鲜度 + 0.15 类型权重。
    /// 旧实现只用哈希嵌入余弦：同义不同词召回为 0（"考研"和"读研"、"高数"和"数学分析"），
    /// 且所有条目权重一样，"主人叫浩哥"和"上周三吃了黄焖鸡"抢同一个名额。
    /// PROFILE 常驻原因：用户问"你知道我叫什么吗"与称呼记忆的相关性弱，纯检索容易漏召回。
    static func topEntries(query: String, limit: Int = 8) -> [(kind: String, fact: String)] {
        let items = loadAll()
        guard !items.isEmpty else { return [] }
        let profile = items.filter { Self.profilePattern.matches(in: $0.fact, range: NSRange($0.fact.startIndex..., in: $0.fact)).count > 0 }
        let rest = items.filter { !profile.contains($0) }
        let slots = max(0, limit - profile.count)

        let pickedRest: [AgentMemoryFact]
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if q.isEmpty {
            // 没有 query（主动消息生成等场景）：按重要度 × 新鲜度排，别一股脑取最旧的
            pickedRest = rest
                .sorted { baseScore($0) > baseScore($1) }
                .prefix(slots)
                .map { $0 }
        } else if rest.count > slots {
            let qv = LocalEmbedder.embed(q)
            pickedRest = rest
                .map { (item: $0, score: weightedScore($0, queryVector: qv)) }
                .sorted { $0.score > $1.score }
                .prefix(slots)
                .map { $0.item }
        } else {
            pickedRest = rest
        }
        let picked = profile + pickedRest
        markHit(picked)
        return picked.map { ($0.resolvedKind, $0.fact) }
    }

    // MARK: - 召回打分（加权混合）

    /// 无 query 时的排序分：重要度为主、新鲜度为辅
    private static func baseScore(_ item: AgentMemoryFact) -> Double {
        0.55 * Double(item.resolvedImportance) / 5.0
            + 0.35 * freshness(item)
            + 0.10 * kindWeight(item.resolvedKind)
    }

    /// 有 query 时的排序分（四项加权，权重和为 1.0）
    private static func weightedScore(_ item: AgentMemoryFact, queryVector: [Double]) -> Double {
        let semantic = Double(LocalEmbedder.cosine(queryVector, LocalEmbedder.embed(item.fact)))
         // 余弦在 [0,1]（哈希嵌入非负），负值归零防止旧数据带符号
        let sem = max(0, min(1, semantic))
        return 0.55 * sem
             + 0.15 * Double(item.resolvedImportance) / 5.0
             + 0.15 * freshness(item)
             + 0.15 * kindWeight(item.resolvedKind)
    }

    /// 类型权重：偏好和人都比普通事实更该被想起来；承诺次之
    private static func kindWeight(_ kind: String) -> Double {
        switch kind {
        case "preference": return 1.0
        case "person":     return 1.0
        case "promise":    return 0.85
        default:           return 0.7
        }
    }

    /// 新鲜度：以"最近被召回"为基准做指数衰减，半衰期 60 天。
    /// 用 lastHitAt 而不是 createdAt——一条半年没提但每次都被召回的偏好，
    /// 不该因为"记得早"被判成过时。
    private static func freshness(_ item: AgentMemoryFact) -> Double {
        let base = item.lastHitAt ?? item.createdAt
        let days = max(0, Date().timeIntervalSince(base) / 86_400)
        return pow(0.5, days / 60.0)
    }

    // MARK: - 命中回写（衰减层的正向信号）

    private static var lastHitWriteAt: Date?

    /// 被召回 = 有用。更新 lastHitAt / hitCount，每累计 3 次抬一档重要度（封顶 5）。
    /// 写盘节流 1 小时：衰减精度按天算，每轮都写 UserDefaults 纯属浪费。
    private static func markHit(_ picked: [AgentMemoryFact]) {
        guard !picked.isEmpty else { return }
        if let t = lastHitWriteAt, Date().timeIntervalSince(t) < 3600 { return }
        var items = loadAll()
        let hitKeys = Set(picked.map { $0.fact })
        var changed = false
        // 用 for + guard 而不是 for-where：where 子句里读 items、循环体里写 items，
        // 会被独占访问检查判成重叠访问（编译期报错），拆成两步就不会
        for i in items.indices {
            guard hitKeys.contains(items[i].fact), items[i].source != "server" else { continue }
            items[i].lastHitAt = Date()
            let count = (items[i].hitCount ?? 0) + 1
            items[i].hitCount = count
            // 每 5 次命中抬一档：抬太快（比如 3 次）会让常用条目两三天就顶到 5 分，
            // 衰减层失去区分度
            if count % 5 == 0 {
                items[i].importance = min(5, items[i].resolvedImportance + 1)
            }
            changed = true
        }
        if changed {
            persist(items)
            lastHitWriteAt = Date()
        }
    }

    // MARK: - 衰减与淘汰（衰减层）

    /// 每天最多跑一次：
    ///   1. 180 天没被召回且重要度 ≤ 2 → 直接删（"上周三吃了黄焖鸡"这种本来就该忘）
    ///   2. 90 天没被召回 → 重要度 -1（下限 1），让它在排序里慢慢沉底
    /// 淘汰按"没被用"判而不是按"记得早"判——旧实现 FIFO 满了就删最早的，
    /// 结果最该留的身份类记忆会被临时信息挤掉。
    static func decayIfNeeded() {
        let stampKey = DataManager.scopedKey("agent.memory.lastDecay")
        let ud = UserDefaults.standard
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd"
        let today = f.string(from: Date())
        guard ud.string(forKey: stampKey) != today else { return }
        ud.set(today, forKey: stampKey)

        let items = loadAll()
        guard !items.isEmpty else { return }
        let now = Date()
        var kept: [AgentMemoryFact] = []
        kept.reserveCapacity(items.count)
        for var item in items {
            // 手动添加和服务器镜像不由端侧衰减决定（用户主动加的不能自己消失）
            if item.source == "manual" || item.source == "server" {
                kept.append(item)
                continue
            }
            let base = item.lastHitAt ?? item.createdAt
            let days = now.timeIntervalSince(base) / 86_400
            if days > 180 && item.resolvedImportance <= 2 { continue }
            if days > 90 && item.resolvedImportance > 1 {
                item.importance = item.resolvedImportance - 1
            }
            kept.append(item)
        }
        if kept.count != items.count {
            print("[AgentMemory] 衰减淘汰 \(items.count - kept.count) 条，剩余 \(kept.count) 条")
        }
        persist(kept)
    }

    // MARK: 确定性称呼捕获（与服务器 _capture_directive_memories 逐字对齐）
    // "叫我浩哥"这类指示不赌 3 轮一次的 LLM 提取采样（没被采样的那轮永久丢失）。
    // 落库文案与服务器逐字一致，镜像同步按同文去重才不会出双份。
    // 交替必须最长优先："(我|我啥|我什么)"会让"叫我啥时候"把"啥"抓进昵称
    private static let profilePattern = try! NSRegularExpression(pattern: "叫我|称呼|喊我|昵称|名字")
    private static let nickPattern = try! NSRegularExpression(
        pattern: "(不要|别|不准|不许)?(?:叫|喊)(?:我什么|我啥|我)为?([\\u4e00-\\u9fa5a-zA-Z0-9]{1,8})")
    private static let nickTailPattern = try! NSRegularExpression(pattern: "(?:就行|好了|吧|呀|啊|哦|啦|呗|嘛|了)+$")
    private static let nickStopPrefix = [
        "怎么", "什么", "啥", "哪", "谁", "几", "时候", "干啥", "干嘛",
        "说", "讲", "做", "学", "看", "听", "写", "读", "去", "来", "等",
        "想", "要", "干", "搞", "弄", "办", "滚", "闭", "别", "不", "我",
    ]

    /// 用户消息命中「(别)叫我X」时直接落一条 preference 记忆（零 LLM 成本，正则零命中零开销）
    static func captureDirectives(from text: String) {
        let ns = text as NSString
        let full = NSRange(location: 0, length: ns.length)
        for m in nickPattern.matches(in: text, range: full) {
            let negation = m.range(at: 1).location != NSNotFound
            guard m.range(at: 2).location != NSNotFound else { continue }
            var nick = ns.substring(with: m.range(at: 2)).trimmingCharacters(in: .whitespaces)
            // 去尾语气词："浩就行"→"浩"（单字丢弃）；"浩哥呀"→"浩哥"
            let tailNS = nick as NSString
            if let tail = nickTailPattern.matches(in: nick, range: NSRange(location: 0, length: tailNS.length)).first {
                nick = tailNS.substring(to: tail.range.location)
            }
            // 过滤误命中：疑问词/动词开头（"叫我怎么学""你叫我说什么"）不是称呼；单字中文名不存（英文昵称除外）
            guard !nick.isEmpty, !nickStopPrefix.contains(where: { nick.hasPrefix($0) }) else { continue }
            if nick.count == 1 && !nick.allSatisfy(\.isASCII) { continue }
            let content = negation ? "主人不喜欢被称呼为\(nick)" : "主人希望被称呼为\(nick)"
            var items = loadAll()
            guard !items.contains(where: { $0.fact == content }) else { continue }
            items.insert(AgentMemoryFact(fact: content, createdAt: Date(), kind: "preference", source: "auto"), at: 0)
            if items.count > maxCount { items = Array(items.prefix(maxCount)) }
            persist(items)
        }
    }

    static var count: Int { loadAll().count }

    /// kind → 中文分组名（管理页分组与 system prompt 注入共用同一套）
    static func kindLabel(_ kind: String?) -> String {
        switch kind ?? "fact" {
        case "preference": return "偏好"
        case "person": return "提到的人"
        case "promise": return "答应的事"
        default: return "它记住的事"
        }
    }

    /// 记住一批事实（自动提炼入口：去重、长度过滤、FIFO 上限）
    static func remember(_ facts: [String]) {
        remember(facts.map { ExtractedFact(content: $0, kind: nil, importance: nil) })
    }

    /// 提炼产物（带类型与重要度）
    struct ExtractedFact {
        var content: String
        var kind: String?
        var importance: Int?
    }

    /// 记住一批带元信息的事实：去重、长度过滤、上限淘汰
    static func remember(_ facts: [ExtractedFact]) {
        var items = loadAll()
        for raw in facts {
            let fact = raw.content.trimmingCharacters(in: .whitespacesAndNewlines)
            guard fact.count >= 4, fact.count <= 120 else { continue }  // 太短是噪声，太长是复制粘贴
            if items.contains(where: { $0.fact == fact }) { continue }  // 完全相同跳过
            items.insert(AgentMemoryFact(
                fact: fact, createdAt: Date(),
                kind: raw.kind, source: "auto",
                importance: raw.importance.map { min(5, max(1, $0)) }
            ), at: 0)
        }
        guard items != loadAll() else { return }
        if items.count > maxCount {
            // 满了不按"最早"淘汰，按"重要度 + 新鲜度"最低的淘汰：
            // 否则身份类记忆会被一个月前的临时信息挤掉
            items.sort { lhs, rhs in
                if lhs.resolvedImportance != rhs.resolvedImportance {
                    return lhs.resolvedImportance > rhs.resolvedImportance
                }
                return lhs.createdAt > rhs.createdAt
            }
            items = Array(items.prefix(maxCount))
        }
        persist(items)
    }

    /// 管理页手动加一条（source=manual）
    static func addManual(_ text: String) {
        let fact = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard fact.count >= 2, fact.count <= 180 else { return }
        var items = loadAll()
        guard !items.contains(where: { $0.fact == fact }) else { return }
        items.insert(AgentMemoryFact(fact: fact, createdAt: Date(), kind: nil, source: "manual"), at: 0)
        if items.count > maxCount { items = Array(items.prefix(maxCount)) }
        persist(items)
    }

    /// 管理页编辑一条（按旧原文定位，原地改内容）
    static func update(_ oldFact: String, to newFact: String) {
        let trimmed = newFact.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2, trimmed.count <= 180 else { return }
        var items = loadAll()
        guard let idx = items.firstIndex(where: { $0.fact == oldFact }) else { return }
        items[idx].fact = trimmed
        persist(items)
    }

    static func clear() {
        cache = []
        UserDefaults.standard.removeObject(forKey: key)
    }

    /// 删除单条（记忆管理页左滑删除用）
    static func remove(_ fact: String) {
        var items = loadAll()
        items.removeAll { $0.fact == fact }
        persist(items)
    }

    private static func persist(_ items: [AgentMemoryFact]) {
        cache = items
        if let data = try? JSONEncoder().encode(items) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    // MARK: 服务器记忆镜像（服务器模式专用）
    /// 拉 /agent/memory 合并进本地：按内容去重，服务器没有而本地标记为 server 来源的条目清掉
    /// （服务器侧删了，镜像跟着删；本地 auto/manual 的条目不受影响）。
    /// 管理页秒开缓存 + 切回端侧模式后注入仍有货。失败静默。
    static func syncServerMirror() async {
        let server = AgentConfigStore.loadServerConfig()
        guard server.isConfigured else { return }
        guard let token = try? await AgentRemoteClient.ensureToken(
            baseURL: server.baseURL, username: server.username, password: server.password),
              let url = URL(string: AgentRemoteClient.trimmedBase(server.baseURL) + "/agent/memory") else { return }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 30
        guard let (data, _) = try? await URLSession.shared.data(for: request),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = obj["items"] as? [[String: Any]] else { return }

        var items = loadAll()
        // 先清掉本地旧的 server 镜像条目（服务器侧已删的不再留着）
        items.removeAll { $0.source == "server" }
        // 合并服务器当前列表（服务器顺序新→旧，本地 insert(0:) 后保持一致）
        for row in rows.reversed() {
            guard let fact = row["fact"] as? String, fact.count >= 2 else { continue }
            if items.contains(where: { $0.fact == fact }) { continue }
            let kind = row["kind"] as? String
            items.insert(AgentMemoryFact(fact: fact, createdAt: Date(), kind: kind, source: "server"), at: 0)
        }
        if items.count > maxCount { items = Array(items.prefix(maxCount)) }
        persist(items)
    }

    // MARK: 每轮对话后的提取入口（sendOnDevice 最终回答后调用）
    /// 待提炼的对话轮次（内存队列）。
    /// 旧实现每 3 轮只看"最后一轮"——中间两轮的信息永久丢失；而且跨轮才浮现的事实
    /// （先说在考公、再说家里催、最后说决定考研），单看每句都像闲聊，合起来才是重要信息。
    /// 改成攒 3 轮一次性总结，模型看到的是整段对话。
    private static var pendingTurns: [(user: String, answer: String)] = []
    private static let windowTurns = 3

    /// 最近一段对话的一句话摘要（注入 prompt 用，让"上次聊到哪"不断线）。
    /// 单独存、不混进记忆列表——摘要不是"关于主人的事实"，混进去会污染召回。
    static var lastConversationSummary: String {
        UserDefaults.standard.string(forKey: DataManager.scopedKey("agent.memory.lastSummary")) ?? ""
    }

    static func maybeExtractFrom(lastUser: String, lastAnswer: String) async {
        pendingTurns.append((lastUser, lastAnswer))
        guard pendingTurns.count >= windowTurns else { return }
        let batch = pendingTurns
        pendingTurns.removeAll()
        await extract(from: batch)
    }

    private static func extract(from turns: [(user: String, answer: String)]) async {
        let config = AgentConfigStore.load()
        guard config.isConfigured else { return }
        let existing = loadAll().prefix(30).map { $0.fact }
        let existingText = existing.isEmpty ? "（还没有任何记忆）" : existing.joined(separator: "\n")
        let system = """
        你从一段校园助手对话里维护主人的长期记忆（分四类：fact 事实 / preference 偏好 / person 重要的人 / promise 承诺）。
        对照已知记忆，只输出一个 JSON 对象，不要输出任何其他内容：
        {"summary":"这段对话一句话概括（≤40字）","add":[{"kind":"fact","importance":3,"content":"一句话新记忆"}],"update":[{"old":"要修改的旧记忆原文","kind":"fact","importance":3,"content":"修改后的一句话"}],"forget":["要删除的旧记忆原文"]}
        规则：
        - 闲聊客套不记；课表/作业/天气/快递这类工具查得到的数据不记（它们不是"关于主人"的事实，是可变状态）
        - importance 打分：5=身份或长期目标（姓名、专业、考研/考公/就业决定）；4=稳定偏好或重要的人；3=一般事实；2=短期状态（这周在赶论文）；1=一次性临时信息（取件码、临时电话）
        - add 最多 3 条；信息没变化就输出 {"summary":"...","add":[],"update":[],"forget":[]}；禁止编造；content 一句话不超过 60 字
        """
        let transcript = turns.enumerated().map { idx, t in
            "第\(idx + 1)轮\n用户：\(String(t.user.prefix(400)))\n宠物：\(String(t.answer.prefix(300)))"
        }.joined(separator: "\n\n")
        let user = "已知记忆：\n\(existingText)\n\n这一段对话（共 \(turns.count) 轮）：\n\(transcript)"
        guard let answer = try? await LiteLLM.complete(system: system, user: user, config: config, maxTokens: 600) else { return }
        guard let start = answer.firstIndex(of: "{"), let end = answer.lastIndex(of: "}"), start < end,
              let data = answer[start...end].data(using: .utf8),
              let diff = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }

        // 摘要落盘（注入"最近聊过"，让跨会话有连续性）
        if let summary = diff["summary"] as? String {
            let trimmed = summary.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, trimmed.count <= 60 {
                UserDefaults.standard.set(trimmed, forKey: DataManager.scopedKey("agent.memory.lastSummary"))
            }
        }

        // update：原地改；forget：直接删（本地存储不需要 superseded 软删链）
        var items = loadAll()
        let existingTexts = Set(items.map { $0.fact })
        func indexOfOld(_ old: String) -> Int? {
            let o = old.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !o.isEmpty else { return nil }
            return items.firstIndex { $0.fact == o || $0.fact.hasPrefix(o) || o.hasPrefix($0.fact) }
        }
        for item in diff["update"] as? [[String: Any]] ?? [] {
            guard let old = item["old"] as? String, let content = item["content"] as? String else { continue }
            if let idx = indexOfOld(old), content.count >= 4, content.count <= 180, !existingTexts.contains(content) {
                items[idx].fact = content
                if let k = item["kind"] as? String { items[idx].kind = k }
                if let imp = item["importance"] as? Int {
                    items[idx].importance = min(5, max(1, imp))
                }
            }
        }
        for old in diff["forget"] as? [String] ?? [] {
            if let idx = indexOfOld(old) {
                items.remove(at: idx)
            }
        }
        persist(items)
        // add：走 remember 的去重/长度/上限逻辑，带上类型与重要度
        let adds: [ExtractedFact] = (diff["add"] as? [[String: Any]] ?? []).compactMap { item in
            guard let content = item["content"] as? String else { return nil }
            return ExtractedFact(content: content,
                                 kind: item["kind"] as? String,
                                 importance: item["importance"] as? Int)
        }
        if !adds.isEmpty { remember(adds) }
    }
}

/// 单轮轻量 LLM 调用（无工具、无历史）：记忆提取等辅助任务专用。
/// 与 AgentEngine.callLLM 同一配置通道（OpenAI 兼容 /chat/completions）。
enum LiteLLM {
    static func complete(system: String, user: String, config: AgentConfig,
                         maxTokens: Int = 150) async throws -> String {
        var body: [String: Any] = [
            "model": config.model,
            "messages": [
                ["role": "system", "content": system],
                ["role": "user", "content": user],
            ],
            "temperature": 0.2,
            "max_tokens": maxTokens,
        ]
        // GLM 系默认思考模式会把 token 上限整个吃光 → 记忆提取永远空转，
        // 必须显式关掉（与 AgentEngine 主通道同规则：glm 前缀才注入）
        if config.model.lowercased().hasPrefix("glm") {
            body["thinking"] = ["type": "disabled"]
        }
        var request = URLRequest(url: URL(string: config.baseURL + "/chat/completions")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 45
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(config.apiKey)", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, httpResponse) = try await URLSession.shared.data(for: request)
        guard (httpResponse as? HTTPURLResponse)?.statusCode == 200 else {
            throw AgentEngineError.network
        }
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = root["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any],
              let content = message["content"] as? String else {
            throw AgentEngineError.badResponse
        }
        return content
    }
}
