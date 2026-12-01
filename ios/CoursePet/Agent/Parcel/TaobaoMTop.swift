// MARK: - 淘宝 MTOP H5 网关客户端
//
// 菜鸟的全部能力（驿站包裹列表、身份码）都挂在 MTOP 上，而 MTOP 只认一种鉴权：
//   sign = md5("{_m_h5_tk 的 token 段}&{t}&{appKey}&{data}")
// 其中 token 来自 Cookie `_m_h5_tk`（值形如 "abc123..._1699999999000"，取 `_` 前那段）。
//
// 三个必须踩对的点，错一个就只会拿到 FAIL_SYS_TOKEN_EMPTY / 非法签名：
// 1. **sign 里的 data 必须与请求参数里的 data 逐字节相同**（同序同格式）。
//    所以 JSON 序列化固定用 .sortedKeys，且只序列化一次、复用同一个字符串。
// 2. **query 必须手工编码**。用 URLComponents.queryItems 会自动编码，
//    但部分字符（+ / &）在淘宝侧解码规则不同，会导致签名对不上；改用
//    percentEncodedQuery 直接塞已编码串，完全绕过自动编码。
// 3. **token 会换**。响应头 Set-Cookie 里会下发新的 _m_h5_tk，
//    不接住的话过一段时间（约 1~2 小时）就开始整片失败。
import Foundation
import CryptoKit

enum TaobaoMTop {

    // 淘宝 H5 网关的公开 appKey（网页版自己也在用，不是密钥）
    private static let appKey = "12574478"
    private static let host = "https://h5api.m.taobao.com"
    /// 必须带 Referer，否则网关按"非浏览器来源"直接拒绝
    private static let referer = "https://h5.m.taobao.com/"

    enum Failure: LocalizedError {
        case notLoggedIn
        case tokenMissing
        case sessionExpired
        case apiFailed(code: String, message: String)
        case badResponse

        var errorDescription: String? {
            switch self {
            case .notLoggedIn:
                return "还没授权淘宝，去「快递 → 平台授权」登录一次"
            case .tokenMissing:
                return "没拿到 MTOP 令牌（_m_h5_tk），先打开一次淘宝页面再试"
            case .sessionExpired:
                return "淘宝登录态已过期，需要重新授权"
            case let .apiFailed(code, message):
                return message.isEmpty ? "淘宝接口返回 \(code)" : "\(code)：\(message)"
            case .badResponse:
                return "淘宝返回的数据格式不对（可能被风控拦了）"
            }
        }
    }

    // MARK: - 对外入口
    /// 调用一个 MTOP api，返回整个响应 JSON（含 ret / data）
    static func call(api: String, data: [String: Any], version: String = "1.0") async throws -> [String: Any] {
        let token = try await ensureToken()
        do {
            return try await send(api: api, data: data, version: version, token: token)
        } catch RetrySignal.tokenExpired {
            // 网关说 token 不行了：让网关下发新的 _m_h5_tk，再重发一次。
            // 只重试一次 —— token 在有效期内连挂两次，说明是登录态本身废了，
            // 反复重试只会把用户卡在转圈里。
            let fresh = try await refreshTokenFromGateway()
            do {
                return try await send(api: api, data: data, version: version, token: fresh)
            } catch RetrySignal.tokenExpired {
                throw Failure.sessionExpired
            }
        }
    }

    /// 内部信号：send 内部识别到 token 类错误时用它跳出，交给 call 统一重试
    private enum RetrySignal: Error { case tokenExpired }

    /// 只取 data 段（绝大多数接口用这个）
    static func payload(_ json: [String: Any]) -> Any? {
        json["data"]
    }

    // MARK: - token
    private static func currentToken() -> String? {
        guard let header = ParcelPlatformAuth.taobaoSession()?.cookieHeader else { return nil }
        for pair in header.split(separator: ";") {
            let kv = pair.split(separator: "=", maxSplits: 1)
            guard kv.count == 2 else { continue }
            let key = kv[0].trimmingCharacters(in: .whitespaces)
            guard key == "_m_h5_tk" else { continue }
            let value = kv[1].trimmingCharacters(in: .whitespaces)
            // 值格式 "<token>_<过期毫秒>"，取第一段
            guard let token = value.split(separator: "_").first, !token.isEmpty else { return nil }
            return String(token)
        }
        return nil
    }

    private static func ensureToken() async throws -> String {
        guard ParcelPlatformAuth.isTaobaoAuthorized else { throw Failure.notLoggedIn }
        if let t = currentToken() { return t }
        return try await refreshTokenFromGateway()
    }

    /// 访问一次 H5 首页，让网关通过 Set-Cookie 下发新的 _m_h5_tk
    private static func refreshTokenFromGateway() async throws -> String {
        guard let cookie = ParcelPlatformAuth.taobaoSession()?.cookieHeader else {
            throw Failure.notLoggedIn
        }
        guard let url = URL(string: referer) else { throw Failure.badResponse }
        var req = URLRequest(url: url)
        req.setValue(cookie, forHTTPHeaderField: "Cookie")
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 20

        _ = try await URLSession.shared.data(for: req)
        // URLSession 会自动把 Set-Cookie 存进 HTTPCookieStorage，这里只负责读回来
        captureCookies()
        guard let token = currentToken() else { throw Failure.tokenMissing }
        return token
    }

    // MARK: - 请求
    private static func send(api: String, data: [String: Any], version: String,
                             token: String) async throws -> [String: Any] {
        guard let cookie = ParcelPlatformAuth.taobaoSession()?.cookieHeader else {
            throw Failure.notLoggedIn
        }

        // ① data 只序列化这一次，签名与请求共用同一个字符串
        let dataString: String
        if let d = try? JSONSerialization.data(withJSONObject: data, options: [.sortedKeys]),
           let s = String(data: d, encoding: .utf8) {
            dataString = s
        } else {
            dataString = "{}"
        }

        // ② 毫秒时间戳（必须与签名用的完全一致）
        let t = String(Int(Date().timeIntervalSince1970 * 1000))
        let sign = md5Hex("\(token)&\(t)&\(appKey)&\(dataString)")

        // ③ 手工拼 query + percentEncodedQuery，避免自动编码改动 data
        let items: [(String, String)] = [
            ("jsv", "2.5.1"),
            ("appKey", appKey),
            ("t", t),
            ("sign", sign),
            ("api", api),
            ("v", version),
            ("type", "originaljson"),
            ("dataType", "json"),
            ("data", dataString),
        ]
        let query = items.map { "\($0.0)=\(percentEncode($0.1))" }.joined(separator: "&")

        guard var comps = URLComponents(string: "\(host)/h5/\(api.lowercased())/\(version)/") else {
            throw Failure.badResponse
        }
        comps.percentEncodedQuery = query
        guard let url = comps.url else { throw Failure.badResponse }

        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue(cookie, forHTTPHeaderField: "Cookie")
        req.setValue(referer, forHTTPHeaderField: "Referer")
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.timeoutInterval = 25

        let (body, _) = try await URLSession.shared.data(for: req)
        // 网关每次响应都可能换发 _m_h5_tk，不收回来的话过一两小时就整片失败
        captureCookies()
        guard let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else {
            // 最常见的原因：被风控甩了一张 HTML 验证页
            throw Failure.badResponse
        }

        // ret 形如 ["SUCCESS::调用成功"]；非 SUCCESS 时把 code 与 message 拆开
        if let ret = firstRet(json), !ret.hasPrefix("SUCCESS") {
            let parts = ret.split(separator: ":", maxSplits: 1).map(String.init)
            let code = parts.first ?? ret
            let message = parts.count > 1 ? parts[1].trimmingCharacters(in: CharacterSet(charactersIn: ":")) : ""
            if isTokenError(ret) { throw RetrySignal.tokenExpired }
            throw Failure.apiFailed(code: code, message: message)
        }
        return json
    }

    // MARK: - Cookie 回收
    /// 令牌续期：从 URLSession 的 cookie 仓库里捞出网关刚下发的新 _m_h5_tk。
    ///
    /// 为什么不去解析响应头 Set-Cookie：URLSession 会把多个 Set-Cookie 合并成一个
    /// 逗号分隔的字符串，而 Expires 的值本身带逗号（"Wed, 01 Jan 2025..."），
    /// 按逗号切开必然切错。改用 HTTPCookieStorage —— URLSession 已经替我们解析并存好了，
    /// 直接按域名取，零解析风险。
    private static func captureCookies() {
        guard let session = ParcelPlatformAuth.taobaoSession() else { return }
        var map: [String: String] = [:]
        for pair in session.cookieHeader.split(separator: ";") {
            let kv = pair.split(separator: "=", maxSplits: 1)
            guard kv.count == 2 else { continue }
            map[kv[0].trimmingCharacters(in: .whitespaces)] = kv[1].trimmingCharacters(in: .whitespaces)
        }

        var changed = false
        for host in ["https://h5.m.taobao.com/", "https://h5api.m.taobao.com/", "https://login.m.taobao.com/"] {
            guard let url = URL(string: host),
                  let cookies = HTTPCookieStorage.shared.cookies(for: url) else { continue }
            for c in cookies where ParcelPlatformAuth.cookieKeys.contains(c.name) {
                if map[c.name] != c.value { map[c.name] = c.value; changed = true }
            }
        }
        guard changed else { return }
        let merged = ParcelPlatformAuth.cookieKeys.sorted().compactMap { k in
            map[k].map { "\(k)=\($0)" }
        }.joined(separator: "; ")
        ParcelPlatformAuth.saveTaobao(cookieHeader: merged, nickname: session.nickname)
    }

    // MARK: - 工具
    private static var userAgent: String {
        // 用 iPhone Safari 的 UA：淘宝网关对"未知来源 UA"会加大风控概率
        "Mozilla/5.0 (iPhone; CPU iPhone OS 16_1 like Mac OS X) AppleWebKit/605.1.15 "
            + "(KHTML, like Gecko) Version/16.1 Mobile/15E148 Safari/604.1"
    }

    private static func md5Hex(_ s: String) -> String {
        Insecure.MD5.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// RFC 3986 unreserved：字母数字 + - . _ ~ ，其余全部百分号编码。
    /// 不能放宽到 .urlQueryAllowed（它会保留 + & = ，那些在淘宝侧会被误解）
    private static func percentEncode(_ s: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }

    private static func firstRet(_ json: [String: Any]) -> String? {
        if let arr = json["ret"] as? [String], let first = arr.first { return first }
        if let s = json["ret"] as? String { return s }
        return nil
    }

    private static func isTokenError(_ ret: String) -> Bool {
        let upper = ret.uppercased()
        return upper.contains("TOKEN")
            || upper.contains("SESSION")
            || upper.contains("令牌")
            || upper.contains("过期")
    }
}
