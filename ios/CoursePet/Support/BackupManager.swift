// MARK: - 数据备份 / 恢复（仅主 App 使用）
// 动机：免费签名 IPA 7 天过期，删掉重装会清空全部数据。
// 备份内容：App Group Documents 下的全部 JSON（课程/宠物/作业/专注）
//          + App Group UserDefaults 全部键值（宠物等级/设置等）
//          + standard UserDefaults 白名单（成就解锁记录）
// 格式：JSON（version + exportedAt + files + groupDefaults + standardDefaults）
import Foundation

enum BackupManager {
    private static let payloadVersion = 1

    /// 备份覆盖的 UserDefaults 键前缀（App Group 降级到 standard 时过滤系统键）。
    /// 注意 scope：未登录时 key 原样存储，登录后是「<scope>/<key>」，所以前缀匹配
    /// 必须同时覆盖两种形态——否则登录用户的宠物等级、AI 记忆全部漏出备份。
    private static let backupKeyPrefixes = [
        "pet.", "settings.", "focus.", "semester.", "agent.", "campus.", "parcel."
    ]

    /// key 是否属于备份范围：直接前缀，或「scope/key」形式里 key 部分命中前缀。
    private static func isBackupKey(_ key: String) -> Bool {
        if backupKeyPrefixes.contains(where: { key.hasPrefix($0) }) { return true }
        // scope 形如 "202401130045/"，取斜杠后的部分再判
        if let slash = key.firstIndex(of: "/") {
            let body = String(key[key.index(after: slash)...])
            return backupKeyPrefixes.contains(where: { body.hasPrefix($0) })
        }
        return false
    }

    // MARK: - 导出
    /// 生成备份 JSON（分享前写入临时文件）
    static func makeBackupData() throws -> Data {
        // 1. 数据 JSON 文件（主存储：App Group 或本地兜底目录）
        //    注意：files 字典的 Value 必须是 String（base64），不能是 Data——
        //    JSONSerialization 遇到 Data 会抛 OC 异常（Swift try 接不住 → 直接闪退）
        let fm = FileManager.default
        var files: [String: String] = [:]

        // 要扫的候选目录。注意不能只扫 StorageLocation.documentsDirectory（根）：
        // 登录用户的数据实际落在 <根>/users/<scope>/ 里（见 DataManager.containerDirectory），
        // 只扫根目录会让「登录状态下导出的备份根本没有课表 JSON」——用户导入后
        // 课表看着还在（多半来自 UserDefaults 的镜像），但其它 JSON 数据全丢。
        var dirs: [URL] = [StorageLocation.documentsDirectory]
        let base = StorageLocation.documentsDirectory
        let usersRoot = base.appendingPathComponent("users", isDirectory: true)
        if let scopeDirs = try? fm.contentsOfDirectory(at: usersRoot,
                                                       includingPropertiesForKeys: nil) {
            for d in scopeDirs where d.hasDirectoryPath {
                dirs.append(d)
                // 每个账号目录下还可能有 Documents 子层，一并收
                let nested = d.appendingPathComponent("Documents", isDirectory: true)
                if fm.fileExists(atPath: nested.path) { dirs.append(nested) }
            }
        }
        // 本地降级目录（App Group 半失效时 saveJSON 会写这里）
        let localFallback = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("AppData", isDirectory: true)
        if !dirs.contains(localFallback) { dirs.append(localFallback) }

        for dir in dirs {
            guard let items = try? fm.contentsOfDirectory(at: dir,
                                                          includingPropertiesForKeys: nil) else {
                continue
            }
            for url in items where url.pathExtension.lowercased() == "json" {
                guard let data = try? Data(contentsOf: url) else { continue }
                // 同名文件以先扫到的为准（根目录优先），避免子目录覆盖主数据
                if files[url.lastPathComponent] == nil {
                    files[url.lastPathComponent] = data.base64EncodedString()
                }
            }
        }

        // 2. 偏好键值（按业务前缀过滤，避免把系统键打进备份）
        //    值必须经 jsonSafeValue 净化：UserDefaults 里可能存有 Date/URL 等类型，
        //    JSONSerialization 遇到它们会抛 OC 异常（Swift try 接不住 → 直接 SIGABRT 闪退）
        var groupDefaults: [String: Any] = [:]
        for (key, value) in StorageLocation.defaults.dictionaryRepresentation()
        where isBackupKey(key) {
            if let safe = jsonSafeValue(value) { groupDefaults[key] = safe }
        }
        // standard 里也存了一份 AI 记忆 / 设置（未启用 App Group 时走的就是这里）。
        // 老实现只从 StorageLocation.defaults 读，导致「没签进去 App Group」的用户
        // 导出备份后 AI 长期记忆、对话记录全丢——用户实测反馈的正是这个。
        for (key, value) in UserDefaults.standard.dictionaryRepresentation()
        where isBackupKey(key) && groupDefaults[key] == nil {
            if let safe = jsonSafeValue(value) { groupDefaults[key] = safe }
        }

        // 3. standard 白名单（成就）
        var standardDefaults: [String: Any] = [:]
        standardDefaults["achievement_ids"] = UserDefaults.standard.stringArray(forKey: "achievement_ids") ?? []

        // 4. AI 对话记录：存在主 App 沙盒 Documents/agent_chat_history.json，
        //    既不在 StorageLocation.documentsDirectory（App Group）里、也不是 UserDefaults，
        //    老备份完全扫不到它——用户导入备份后「对话记录」是空的，就是这个原因。
        //    这里单独取一份放进 payload 的独立字段，恢复时写回原位。
        var aiChatHistory: String?
        let sandboxDocs = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let chatURL = sandboxDocs.appendingPathComponent("agent_chat_history.json")
        if let d = try? Data(contentsOf: chatURL) {
            aiChatHistory = d.base64EncodedString()
        }

        let formatter = ISO8601DateFormatter()
        var payload: [String: Any] = [
            "app": "coursepet",
            "version": payloadVersion,
            "exportedAt": formatter.string(from: Date()),
            "files": files,
            "groupDefaults": groupDefaults,
            "standardDefaults": standardDefaults
        ]
        if let aiChatHistory { payload["aiChatHistory"] = aiChatHistory }
        return try JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted])
    }

    /// 备份文件的建议文件名
    static var suggestedFileName: String {
        let df = DateFormatter()
        df.calendar = Calendar(identifier: .gregorian)
        df.dateFormat = "yyyyMMdd-HHmm"
        return "coursepet-backup-\(df.string(from: Date())).json"
    }

    /// 把任意值净化为 JSON 可安全序列化的类型。
    /// 背景：JSONSerialization 遇到 NSDate/NSURL 等类型抛的是 OC 异常（非 Swift Error），
    /// Swift 的 try-catch 接不住，会直接 SIGABRT——必须在构造 payload 前完成转换。
    private static func jsonSafeValue(_ v: Any) -> Any? {
        switch v {
        case let s as String:  return s
        case let b as Bool:    return b
        case let n as NSNumber: return n           // Int/Double 等数值
        case let d as Date:    return ISO8601DateFormatter().string(from: d)
        case let u as URL:     return u.absoluteString
        case let data as Data: return data.base64EncodedString()
        case let arr as [Any]:
            return arr.compactMap { jsonSafeValue($0) }
        case let dict as [String: Any]:
            var out: [String: Any] = [:]
            for (k, val) in dict { if let sv = jsonSafeValue(val) { out[k] = sv } }
            return out
        default:
            return nil                              // 其余类型无法进 JSON，丢弃
        }
    }

    /// 生成备份并写入主 App 沙盒 Documents/（带日期文件名）。
    ///
    /// 同时写两处：
    ///   1. Documents/Exports/  —— 原本的路径，文件 App 里层级更清晰
    ///   2. Documents/          —— 兜底：某些重签名（企业证书 / 全能签）会剥掉或
    ///                            改写 App Group，导致「文件」App 里只显示 Documents
    ///                            根目录、看不到子目录。写一份到根目录能保证用户
    ///                            至少能在「我的 iPhone → CoursePet」直接看到文件。
    ///
    /// 配合 Info.plist 的 UIFileSharingEnabled + LSSupportsOpeningDocumentsInPlace。
    /// 完全不依赖系统分享面板（UIActivityViewController 在 iOS 26 必闪退）。
    static func exportToDocuments() throws -> URL {
        let data = try makeBackupData()
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]

        // 主路径：Documents/Exports/
        let exportsDir = docs.appendingPathComponent("Exports", isDirectory: true)
        try FileManager.default.createDirectory(at: exportsDir, withIntermediateDirectories: true)
        let url = exportsDir.appendingPathComponent(suggestedFileName)
        try data.write(to: url, options: .atomic)

        // 兜底：Documents/ 根目录（同名，重签名后目录不可见时的唯一出口）
        let rootURL = docs.appendingPathComponent(suggestedFileName)
        try? data.write(to: rootURL, options: .atomic)

        return url
    }

    // MARK: - 恢复
    enum RestoreError: LocalizedError {
        case invalidFormat
        var errorDescription: String? {
            switch self {
            case .invalidFormat: return "这不是有效的 CoursePet 备份文件"
            }
        }
    }

    /// 从备份 JSON 恢复全部数据，成功后重载各存储的内存镜像
    static func restore(from data: Data) throws {
        guard
            let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
            obj["app"] as? String == "coursepet",
            (obj["version"] as? Int ?? 0) <= payloadVersion,
            let files = obj["files"] as? [String: Any],
            let groupDefaults = obj["groupDefaults"] as? [String: Any]
        else {
            throw RestoreError.invalidFormat
        }

        let fm = FileManager.default
        // 写回"当前实际生效"的目录，与 DataManager.containerDirectory 保持一致：
        // 未登录 = StorageLocation.documentsDirectory（根）；
        // 已登录 = <根>/users/<scope>/。
        // 只写根目录时，登录用户恢复完读的还是自己 scope 下的旧文件，等于没恢复。
        let docsBase = StorageLocation.documentsDirectory
        var writeDirs: [URL] = [docsBase]
        if let scope = DataManager.activeScope {
            let scoped = docsBase
                .appendingPathComponent("users", isDirectory: true)
                .appendingPathComponent(scope, isDirectory: true)
            try? fm.createDirectory(at: scoped, withIntermediateDirectories: true)
            writeDirs.insert(scoped, at: 0)   // scope 目录优先，根目录兜底
            let nested = scoped.appendingPathComponent("Documents", isDirectory: true)
            try? fm.createDirectory(at: nested, withIntermediateDirectories: true)
            writeDirs.insert(nested, at: 0)
        }

        // 1. 写回 JSON 文件（JSONSerialization 下 Data 自动转 base64 还原为 Data；
        //    若是纯 base64 字符串形式也兜底支持）
        for (name, value) in files {
            let data: Data?
            if let d = value as? Data {
                data = d
            } else if let base64 = value as? String {
                data = Data(base64Encoded: base64)
            } else {
                data = nil
            }
            guard let data else { continue }
            // 同时写进所有候选目录：恢复时无法确定这份备份当初是从哪一层导出的，
            // 全写一遍才能保证 DataManager 无论读哪层都拿到新数据。
            for dir in writeDirs {
                try? data.write(to: dir.appendingPathComponent(name), options: .atomic)
            }
        }

        // 2. 写回 UserDefaults（App Group 不可用时写 standard，与 StorageLocation 一致）
        let targetDefaults = StorageLocation.defaults
        // 若当前没有 App Group 权限，targetDefaults 就是 standard；两者可能不同实例，
        // 所以有 scope 前缀的键要按备份里的原样写进两个地方，保证恢复后读得到。
        let standard = UserDefaults.standard
        // 当前登录账号的 scope。备份文件可能是别人的（或换号前导出的），
        // 里面带 "<别人的scope>/key" 的键绝不能写进本机，否则 A 的宠物等级/专注
        // 记录会串到 B 账号头上。只保留：无 scope 的全局键 + 当前 scope 的键。
        let currentScope = DataManager.activeScope
        for (key, value) in groupDefaults {
            if key.hasPrefix("NS") || key.hasPrefix("Apple") { continue } // 跳过系统键
            if let slash = key.firstIndex(of: "/") {
                let keyScope = String(key[key.startIndex..<slash])
                // 带 scope 的键：只接受当前账号的；未登录（scope=nil）时一律跳过，
                // 避免把某个账号的数据落到全局命名空间。
                guard let currentScope, keyScope == currentScope else { continue }
            }
            targetDefaults.set(value, forKey: key)
            if targetDefaults !== standard { standard.set(value, forKey: key) }
        }

        // 3. AI 对话记录写回主沙盒 Documents（导出时单独取出的那一份）
        if let b64 = obj["aiChatHistory"] as? String,
           let d = Data(base64Encoded: b64) {
            let sandboxDocs = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
            try? d.write(to: sandboxDocs.appendingPathComponent("agent_chat_history.json"),
                         options: .atomic)
            AgentChatArchive.invalidateCache()
        }

        // 4. 成就
        if let std = obj["standardDefaults"] as? [String: Any],
           let achievements = std["achievement_ids"] as? [String] {
            UserDefaults.standard.set(achievements, forKey: "achievement_ids")
        }

        // 5. 重载内存镜像（DataManager / FocusStore 都在主线程）
        Task { @MainActor in
            DataManager.shared.reloadAll()
            FocusStore.shared.reload()
        }
    }
}
