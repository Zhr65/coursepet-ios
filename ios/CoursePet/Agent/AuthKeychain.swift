// MARK: - 登录态存取（Keychain + Token 自动刷新）
// 和 AgentConfigStore 不同：这里存的是登录凭证（access_token + refresh_token），
// 绑定用户身份，删除重装 App 后也不丢（和所有 Keychain 条目一样）。
// "一次登录"的实现：App 启动 → 读 Keychain 的 refresh_token → POST /auth/refresh →
// 拿新 access_token → 存回 Keychain → 进主页；用户全程无感知。
import Foundation
import Security

/// 登录态（从 /auth/* 接口返回后落 Keychain）
struct AuthTokens: Codable {
    var accessToken: String
    var refreshToken: String
    var petName: String
    var loginMethod: String      // "password" / "apple" / "wechat"
    /// 是否管理员：后端 /auth/login /auth/register /auth/apple-login /auth/refresh
    /// 都在 TokenOut 里返 is_admin；保存是为了刷新 token 后不被擦掉。
    /// 默认 false 兼容老 Keychain（反序列化缺失字段时 Codable 默认值兜底）
    var isAdmin: Bool = false
    /// 服务端用户主键 + 用户名：端侧本地数据（课表/作业/账本/宠物状态）按它分数据集。
    /// 可选类型是有意的：老版本 Keychain 里没有这两个字段，合成解码对 Optional 用
    /// decodeIfPresent，缺 key 不抛错；如果是非可选 Int 且带默认值，合成解码仍会抛
    /// keyNotFound（2026-11-25 三 bug 的同一根因），所以必须手写 init(from:)。
    var userId: Int? = nil
    var username: String? = nil
    /// 签发这个 token 的服务器地址。隔离键里带上 host，防止换服务器后
    /// 两台服务器的 user_id 都是 1 而互相串数据。
    var serverHost: String = ""
    /// access_token 服务端签发时带过期时间，客户端不精确依赖它——
    /// 401 时兜底用 refresh_token 换新；refresh_token 30 天过期由服务端校验。

    init(accessToken: String, refreshToken: String, petName: String, loginMethod: String,
         isAdmin: Bool = false, userId: Int? = nil, username: String? = nil, serverHost: String = "") {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.petName = petName
        self.loginMethod = loginMethod
        self.isAdmin = isAdmin
        self.userId = userId
        self.username = username
        self.serverHost = serverHost
    }

    private enum CodingKeys: String, CodingKey {
        case accessToken, refreshToken, petName, loginMethod, isAdmin, userId, username, serverHost
    }

    /// 全部字段 decodeIfPresent：任何一项缺失（老版本写入的 Keychain）都不能让整个
    /// 登录态解不出来——那会表现成"每次打开 App 都要重新登录"。
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        accessToken = (try? c.decodeIfPresent(String.self, forKey: .accessToken)) ?? ""
        refreshToken = (try? c.decodeIfPresent(String.self, forKey: .refreshToken)) ?? ""
        petName = (try? c.decodeIfPresent(String.self, forKey: .petName)) ?? "小狼"
        loginMethod = (try? c.decodeIfPresent(String.self, forKey: .loginMethod)) ?? "password"
        isAdmin = (try? c.decodeIfPresent(Bool.self, forKey: .isAdmin)) ?? false
        userId = try? c.decodeIfPresent(Int.self, forKey: .userId)
        username = try? c.decodeIfPresent(String.self, forKey: .username)
        serverHost = (try? c.decodeIfPresent(String.self, forKey: .serverHost)) ?? ""
    }

    /// 本地数据集隔离键：nil = 老数据（未登录 / 升级前写入），继续读写旧路径不迁移；
    /// 登录后非 nil，所有本地文件与 UserDefaults 键都挂这个前缀。
    var datasetScope: String? {
        guard let uid = userId else { return nil }
        let host = URL(string: serverHost)?.host ?? serverHost
        return host.isEmpty ? "u\(uid)" : "u\(uid)@\(host)"
    }
}

enum AuthStore {

    private static let service = "com.coursepet.auth"
    private static let account = "tokens"

    // MARK: - 存取

    static func save(_ tokens: AuthTokens) {
        guard let data = try? JSONEncoder().encode(tokens) else { return }
        // 先删旧值（Keychain 同 key 重复写入报 duplicate）
        SecItemDelete(baseQuery() as CFDictionary)
        var attrs = baseQuery()
        attrs[kSecValueData as String] = data
        // 首次解锁后可读：App 启动需要读到才能自动登录
        attrs[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(attrs as CFDictionary, nil)
    }

    static func load() -> AuthTokens? {
        var query = baseQuery()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject? = nil
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(AuthTokens.self, from: data)
    }

    static func clear() {
        SecItemDelete(baseQuery() as CFDictionary)
    }

    /// 是否已登录（有 refresh_token 就行——access_token 过期可以续）
    static var isLoggedIn: Bool { load() != nil }

    // MARK: - 数据集隔离（本地数据按账号分家）

    /// 当前登录用户的数据集键；nil = 未登录（继续读写升级前的旧路径，不迁不删）
    static var currentScope: String? { load()?.datasetScope }

    /// baseURL → 隔离键用的 host。解析失败退回原文，并过滤掉路径分隔符等
    /// 会把目录名变成多层路径的字符（host 正常只有字母数字点横线）。
    static func host(of baseURL: String) -> String {
        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let host = URL(string: trimmed)?.host ?? trimmed
        let safe = host.filter { $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" }
        return safe.isEmpty ? "local" : safe
    }

    // MARK: - 自动刷新（网络层 401 时调用，或 App 启动时调用）

    /// 刷新结果：
    ///   ok      = 拿到新 token
    ///   invalid = 服务器明确拒绝（refresh_token 无效/过期）——登录态已清，该回登录页
    ///   offline = 暂时连不上（网络断 / 服务器僵死 / 网关拦截 403 / 5xx）——登录态保留，
    ///             不能因为一次网络抖动把用户踢回登录页（2026-10-09 域名 403 事件的教训）
    enum AuthRefreshResult { case ok, invalid, offline }

    /// 用 refresh_token 换新 access_token。仅 invalid 时清 Keychain（调用方跳登录页）。
    /// 注意：这个函数自己发 HTTP 请求，需要拿到服务器 baseURL——从 AgentConfigStore 读。
    @MainActor
    static func refreshAccessToken(baseURL: String) async -> AuthRefreshResult {
        guard let tokens = load(), !tokens.refreshToken.isEmpty else { return .invalid }
        let url = URL(string: baseURL.trimmingCharacters(in: .whitespacesAndNewlines) + "/auth/refresh")!
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 15   // 启动自动刷新走这里，默认 60s 会拖慢进主页
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONEncoder().encode(["refresh_token": tokens.refreshToken])
        do {
            let (data, resp) = try await URLSession.shared.data(for: request)
            guard let http = resp as? HTTPURLResponse else { return .offline }
            struct NewToken: Codable {
                let access_token: String
                let refresh_token: String
                let pet_name: String
                let login_method: String
                let is_admin: Bool?
                // 老服务器不返这两个字段 → Optional 缺失不抛错（decodeIfPresent 语义）
                let user_id: Int?
                let username: String?
            }
            if http.statusCode == 200, let nt = try? JSONDecoder().decode(NewToken.self, from: data) {
                // 刷新时也要带上隔离身份：缺了它，这一次刷新等于把"这份数据是谁的"抹掉，
                // 端侧会退回未隔离的老路径（表现为课表突然变空）
                save(AuthTokens(accessToken: nt.access_token, refreshToken: nt.refresh_token,
                                petName: nt.pet_name, loginMethod: nt.login_method,
                                isAdmin: nt.is_admin ?? false,
                                userId: nt.user_id ?? tokens.userId,
                                username: nt.username ?? tokens.username,
                                serverHost: Self.host(of: baseURL)))
                return .ok
            }
            // 只有服务器明确说"这个 refresh_token 不对"（401）才算登录态失效；
            // 403 多为网关/防火墙拦截（阿里云未备案拦截就是 403），5xx 为服务器异常——都算 offline
            if http.statusCode == 401 {
                clear()
                return .invalid
            }
            return .offline
        } catch {
            return .offline   // 网络不通：不清登录态
        }
    }

    // MARK: - 登出

    @MainActor
    static func logout(baseURL: String) async {
        // 通知服务器注销是可选的：服务器连不上、地址为空、超时都不该阻塞本地登出。
        // 这里必须先清本地——之前用 URL(string:)! 强解包，baseURL 为空时直接崩，
        // 表现就是"点退出登录没反应"。
        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty,
           let tokens = load(), !tokens.accessToken.isEmpty,
           let url = URL(string: trimmed + "/auth/logout") {
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.timeoutInterval = 5   // 5 秒足够，连不上就放弃
            request.setValue("Bearer \(tokens.accessToken)", forHTTPHeaderField: "Authorization")
            _ = try? await URLSession.shared.data(for: request)
        }
        clear()
        // 顺手清掉网络层的 token 内存缓存，防止登出后旧 token 还被复用
        AgentRemoteClient.invalidateCachedToken()
        // 本地数据集退回未登录态：登出后谁都不该再往"上一个人"的目录里写东西。
        // 注意这里只切指针、不删文件——同一台手机换回原账号时数据还在。
        DataManager.shared.switchDataset(scope: nil)
    }

    // MARK: - Private

    private static func baseQuery() -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }
}
