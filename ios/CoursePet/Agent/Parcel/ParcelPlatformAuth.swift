// MARK: - 平台会话凭证（淘宝 / 菜鸟 Cookie）
//
// 为什么单独一个文件、不复用 AgentKeychain：
// AgentKeychain 的命名空间里放的是「服务器账号密码」，跟快递模块无关；
// 混在一起以后排障时分不清哪个 Key 是谁的。独立 Keychain service 更干净。
//
// 为什么必须双写（Keychain + 文件）：
// 本项目在 SideStore 免费签名下跑，重签会换掉 keychain-access-group，
// SecItemAdd 直接返回 -34018（errSecMissingEntitlement），而且是**静默失败**——
// 表现为「登录了淘宝，下次打开又要重新登录」。所以写失败必须落到文件，
// 并且读的时候要回读校验，不能信任写入返回值。
import Foundation
import Security

/// 淘宝登录后保存的会话
struct TaobaoSession: Codable {
    /// 请求头用的 Cookie 串（"k=v; k=v"）。只保留淘宝域下、白名单里的键。
    var cookieHeader: String
    /// 昵称（登录后页面上的 tracknick / lgc），仅用于界面显示"已登录：xxx"
    var nickname: String?
    /// 保存时间，用于判断超过 30 天大概率失效、提示重新授权
    var updatedAt: Date
}

enum ParcelPlatformAuth {
    private static let keychainService = "com.coursepet.parcel.session"
    private static let keychainAccount = "taobao"
    private static let fileName = "parcel_session.json"

    /// 只存这些 Cookie 键。全量存 = 把整个淘宝账号凭证落盘，
    /// 一旦文件被读走等于账号被盗；白名单里是 MTOP 签名与登录态必需的那几个。
    static let cookieKeys: Set<String> = [
        "_m_h5_tk", "_m_h5_tk_enc",   // MTOP 签名 token（必需）
        "cookie2", "sgcookie",         // 网关反爬与设备标识（必需，缺了容易 FAIL_SYS_USER_VALIDATE）
        "unb",                         // 用户数字 ID，登录后才存在 → 登录态判据
        "tracknick", "_nk_", "lgc",    // 昵称，仅展示
        "cna",                         // 设备指纹，部分接口校验
    ]

    // MARK: - 读
    static func taobaoSession() -> TaobaoSession? {
        if let s = readFromKeychain() { return s }
        // Keychain 没有 → 读文件（免费签名场景这是主路径）
        if let s = readFromFile() {
            // 顺手补写回 Keychain：等用户换回正式签名后，能自动恢复
            _ = writeToKeychain(s)
            return s
        }
        return nil
    }

    static var isTaobaoAuthorized: Bool {
        guard let s = taobaoSession() else { return false }
        // 有 unb 才说明真的登录过（只访问首页也会下发 _m_h5_tk，但不带 unb）
        return s.cookieHeader.contains("unb=")
    }

    // MARK: - 写
    /// 保存。返回 true 表示 Keychain 写成功；false 表示走了文件兜底（依然可用）。
    @discardableResult
    static func saveTaobao(cookieHeader: String, nickname: String?) -> Bool {
        let trimmed = cookieHeader.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let session = TaobaoSession(cookieHeader: trimmed, nickname: nickname, updatedAt: Date())
        let keychainOK = writeToKeychain(session)
        // 文件始终写一份：Keychain 成功也写，因为重签之后 Keychain 会清空，
        // 而文件在沙盒里还在——这是"重装/重签不丢登录"的关键
        writeToFile(session)
        return keychainOK
    }

    /// 退出授权：两处都清，避免"删了又自动回来"
    static func signOutTaobao() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount,
        ]
        SecItemDelete(query as CFDictionary)
        try? FileManager.default.removeItem(at: fileURL)
    }

    /// 从 Cookie 字典里挑白名单键，拼成请求头串。
    /// Cookie 有同名的重复项时后者覆盖前者（淘宝会同时下发 domain 级和 path 级）。
    static func cookieHeader(from cookies: [HTTPCookie]) -> String {
        var map: [String: String] = [:]
        for c in cookies where cookieKeys.contains(c.name) {
            map[c.name] = c.value
        }
        // 顺序固定，便于调试时肉眼比对
        return cookieKeys.sorted().compactMap { key in
            guard let v = map[key] else { return nil }
            return "\(key)=\(v)"
        }.joined(separator: "; ")
    }

    // MARK: - Keychain
    private static func writeToKeychain(_ session: TaobaoSession) -> Bool {
        guard let data = try? JSONEncoder().encode(session) else { return false }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount,
        ]
        SecItemDelete(query as CFDictionary)
        var add = query
        add[kSecValueData as String] = data
        // AfterFirstUnlock：App 在后台被唤起（快捷指令）时也能读
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let status = SecItemAdd(add as CFDictionary, nil)
        if status != errSecSuccess {
            // -34018 = 没有 keychain entitlement（免费签名典型症状）；-25299 = 已存在
            print("[ParcelAuth] Keychain 写入失败 status=\(status)，已降级文件存储")
            return false
        }
        return true
    }

    private static func readFromKeychain() -> TaobaoSession? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let session = try? JSONDecoder().decode(TaobaoSession.self, from: data) else {
            return nil
        }
        return session
    }

    // MARK: - 文件兜底
    private static var fileURL: URL {
        StorageLocation.documentsDirectory.appendingPathComponent(fileName)
    }

    /// 落盘前做一层 base64 + 定长异或。
    /// 说清楚：这不叫加密（密钥就在二进制里），只是防止文件被随手拷走/贴进聊天框时
    /// 直接暴露 cookie 明文。真正的边界是 App 沙箱。
    private static let obfuscateKey: [UInt8] = Array("coursepet-parcel-session-v1".utf8)

    private static func obfuscate(_ data: Data) -> Data {
        var out = Data(count: data.count)
        for i in 0..<data.count {
            out[i] = data[i] ^ obfuscateKey[i % obfuscateKey.count]
        }
        return Data(out.base64EncodedString().utf8)
    }

    private static func deobfuscate(_ data: Data) -> Data? {
        guard let raw = Data(base64Encoded: data) else { return nil }
        var out = Data(count: raw.count)
        for i in 0..<raw.count {
            out[i] = raw[i] ^ obfuscateKey[i % obfuscateKey.count]
        }
        return out
    }

    private static func writeToFile(_ session: TaobaoSession) {
        guard let data = try? JSONEncoder().encode(session) else { return }
        let dir = StorageLocation.documentsDirectory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // 原子写：写一半被杀进程不会留下半截 JSON（半截 = 下次解不出来 = 掉登录）
        try? obfuscate(data).write(to: fileURL, options: .atomic)
    }

    private static func readFromFile() -> TaobaoSession? {
        guard let data = try? Data(contentsOf: fileURL),
              let plain = deobfuscate(data),
              let session = try? JSONDecoder().decode(TaobaoSession.self, from: plain),
              !session.cookieHeader.isEmpty else { return nil }
        return session
    }
}
