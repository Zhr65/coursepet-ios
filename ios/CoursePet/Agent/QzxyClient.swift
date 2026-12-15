// MARK: - 趣智校园洗浴 API（QzxyHotWaterClient）
//
// 协议来源（双重交叉验证，可信度高）：
//   ① 开源项目 Solbrilo/quzhi-campus-third-party（沐芳），qzxy_hotwater.py
//   ② 新理Lite 1.0.12 的 libapp.so 逆向：
//      - 域名 https://v3-api.china-qzxy.cn（与开源项目一致）
//      - 路径 /account/wallet、/order/tcpDevice/query/rateOrder/using、
//        /device/info/mac（与开源项目一致）
//      - local_shower_account.dart 说明 App 把账号存本地
//
// 认证不是短信验证码，而是 5 个从登录态派生的参数：
//   projectId / userId / loginCode(32位md5) / accountId / telephone
// 首次使用需要用户提供这组参数（从新理Lite 里导出，或抓一次 /user/login）。
//
// 全部遵循项目约定：Codable + decodeIfPresent 兜底，字段缺失不会整块解码失败。
import Foundation
import CryptoKit

// MARK: - 账号配置

struct QzxyAccount: Codable, Sendable {
    var projectId: Int = 0
    var userId: Int = 0
    var accountId: Int = 0
    /// 32 位 md5，来自 /user/login 响应
    var loginCode: String = ""
    /// 手机号
    var telephone: String = ""
    /// 设备 snCode（扫码或设备选择时拿到）
    var snCode: String = ""

    var isValid: Bool {
        projectId > 0 && userId > 0 && accountId > 0
            && !loginCode.isEmpty && !telephone.isEmpty
    }

    private enum CodingKeys: String, CodingKey {
        case projectId, userId, accountId, loginCode, telephone, snCode
    }
}

// MARK: - 余额

struct QzxyWallet: Codable, Sendable {
    /// 余额（元）
    var balance: Double = 0

    private enum CodingKeys: String, CodingKey { case balance }
    init() {}
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // 服务端可能返回字符串也可能返回数字，两种情况都接
        if let d = try? c.decode(Double.self, forKey: .balance) {
            balance = d
        } else if let s = try? c.decode(String.self, forKey: .balance) {
            balance = Double(s) ?? 0
        } else {
            balance = 0
        }
    }
}

// MARK: - 使用中的订单（洗澡倒计时）

struct QzxyUsingOrder: Codable, Sendable, Identifiable {
    /// 订单号
    var orderNo: String = ""
    /// 设备名/位置
    var deviceName: String = ""
    /// 剩余分钟
    var remainMinutes: Int = 0
    /// 预计结束时间
    var estimatedFinishAt: String = ""

    var id: String { orderNo }

    private enum CodingKeys: String, CodingKey {
        case orderNo, deviceName, remainMinutes, estimatedFinishAt
    }
}

// MARK: - 账户错误

enum QzxyError: LocalizedError {
    case notConfigured
    case network(String)
    case business(code: String, message: String)

    var errorDescription: String? {
        switch self {
        case .notConfigured:
            return "还没登录趣智账号。请用手机号 + 短信验证码登录。"
        case .network(let m):
            return "网络错误：\(m)"
        case .business(let code, let message):
            return "趣智返回错误 [\(code)]：\(message)"
        }
    }
}

// MARK: - API 客户端

actor QzxyClient {
    static let shared = QzxyClient()

    private let baseURL = "https://v3-api.china-qzxy.cn"
    private var account: QzxyAccount?

    /// 配置账号（从设置页导入）
    func configure(_ account: QzxyAccount) {
        self.account = account
    }

    /// 当前账号
    func currentAccount() -> QzxyAccount? { account }

    /// 通用 GET。趣智的认证参数全部放 query，没有 Authorization 头。
    private func get(_ path: String, extra: [String: String] = [:]) async throws -> [String: Any] {
        guard let account, account.isValid else { throw QzxyError.notConfigured }

        var comps = URLComponents(string: baseURL + path)!
        var items: [URLQueryItem] = [
            .init(name: "projectId", value: String(account.projectId)),
            .init(name: "userId", value: String(account.userId)),
            .init(name: "loginCode", value: account.loginCode),
            .init(name: "accountId", value: String(account.accountId)),
            .init(name: "telephone", value: account.telephone),
        ]
        for (k, v) in extra {
            items.append(.init(name: k, value: v))
        }
        comps.queryItems = items

        guard let url = comps.url else { throw QzxyError.network("URL 构造失败") }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        req.setValue("Mozilla/5.0 (Linux; Android 14; Mobile Safari/537.36)",
                     forHTTPHeaderField: "User-Agent")

        let (data, _) = try await URLSession.shared.data(for: req)
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw QzxyError.network("响应不是 JSON")
        }
        // 趣智业务错误一般放在 code/message 里，成功时 code=0 或 200
        if let code = obj["code"] as? Int, code != 0, code != 200 {
            let msg = (obj["message"] as? String) ?? (obj["msg"] as? String) ?? ""
            throw QzxyError.business(code: String(code), message: msg)
        }
        return obj
    }

    /// 用户信息
    func userInfo() async throws -> [String: Any] {
        try await get("/user/info")
    }

    // MARK: - 独立短信登录（不依赖新理Lite）

    /// 发送短信验证码。协议参考开源 CampusKit 的 SmsLoginProtocol：
    ///   GET /user/verification/code/get?telephone=...&typeId=3&platform=1&
    ///   phoneSystem=android&version=6.5.28&secret=md5(前3位+后4位+"klcx")
    /// 实测 POST 会返回 errorCode=5「请求方式错误」，这个接口必须用 GET。
    func sendSmsCode(phone: String) async throws {
        guard phone.count == 11, phone.hasPrefix("1") else {
            throw QzxyError.network("请输入 11 位手机号")
        }
        var form = URLComponents()
        form.queryItems = [
            .init(name: "telephone", value: phone),
            .init(name: "typeId", value: "3"),
            .init(name: "platform", value: "1"),
            .init(name: "phoneSystem", value: "android"),
            .init(name: "version", value: "6.5.28"),
            .init(name: "secret", value: Self.smsSecret(phone)),
        ]
        let obj = try await getRaw(path: "/user/verification/code/get",
                                   query: form.percentEncodedQuery ?? "")
        if let ok = obj["success"] as? Bool, ok == false {
            let msg = (obj["errorMessage"] as? String) ?? (obj["message"] as? String) ?? "发送失败"
            throw QzxyError.business(code: String(obj["errorCode"] as? Int ?? -1), message: msg)
        }
    }

    /// 无账号的原始 GET（发验证码用）
    private func getRaw(path: String, query: String) async throws -> [String: Any] {
        guard let url = URL(string: baseURL + path + (query.isEmpty ? "" : "?" + query)) else {
            throw QzxyError.network("URL 构造失败")
        }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        req.setValue("Mozilla/5.0 (Linux; Android 14; Mobile Safari/537.36)",
                     forHTTPHeaderField: "User-Agent")
        let (data, _) = try await URLSession.shared.data(for: req)
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw QzxyError.network("响应不是 JSON")
        }
        return obj
    }

    /// 短信验证码登录。成功后返回并保存账号配置。
    ///   POST /user/registerAndLogin  form: type=5, telephone, smsCode,
    ///   phoneSystem=android, version=6.5.28
    /// 响应里带 userId/loginCode/projectId/accountId（藏在 data / userAccount 里）。
    @discardableResult
    func loginWithSms(phone: String, code: String) async throws -> QzxyAccount {
        var form = URLComponents()
        form.queryItems = [
            .init(name: "type", value: "5"),
            .init(name: "telephone", value: phone),
            .init(name: "smsCode", value: code),
            .init(name: "phoneSystem", value: "android"),
            .init(name: "version", value: "6.5.28"),
        ]
        let obj = try await postFormRaw(path: "/user/registerAndLogin",
                                        body: form.percentEncodedQuery ?? "")
        if let ok = obj["success"] as? Bool, ok == false {
            let msg = (obj["errorMessage"] as? String) ?? (obj["message"] as? String) ?? "登录失败"
            throw QzxyError.business(code: String(obj["errorCode"] as? Int ?? -1), message: msg)
        }
        // 从响应里递归找认证字段（字段层级不固定：data / userAccount / 顶层）
        var acc = QzxyAccount()
        acc.telephone = phone
        func findInt(_ key: String) -> Int {
            func dig(_ v: Any?, _ d: Int) -> Int? {
                if d > 6 { return nil }
                if let dict = v as? [String: Any] {
                    if let x = dict[key] as? Int { return x }
                    if let s = dict[key] as? String, let x = Int(s) { return x }
                    for (_, child) in dict {
                        if let x = dig(child, d + 1) { return x }
                    }
                }
                return nil
            }
            return dig(obj, 0) ?? 0
        }
        func findStr(_ key: String) -> String {
            func dig(_ v: Any?, _ d: Int) -> String? {
                if d > 6 { return nil }
                if let dict = v as? [String: Any] {
                    if let x = dict[key] as? String, !x.isEmpty { return x }
                    for (_, child) in dict {
                        if let x = dig(child, d + 1) { return x }
                    }
                }
                return nil
            }
            return dig(obj, 0) ?? ""
        }
        acc.userId = findInt("userId")
        acc.projectId = findInt("projectId")
        acc.accountId = findInt("accountId")
        acc.loginCode = findStr("loginCode")
        guard acc.userId > 0, !acc.loginCode.isEmpty else {
            throw QzxyError.network("登录响应缺少 userId/loginCode，请重试")
        }
        // 若服务端没返回 projectId/accountId，尝试从 /user/info 补齐
        self.account = acc
        if acc.projectId <= 0 || acc.accountId <= 0 {
            if let info = try? await userInfo() {
                func dig(_ v: Any?, _ key: String, _ d: Int = 0) -> Any? {
                    if d > 5 { return nil }
                    if let dict = v as? [String: Any] {
                        if let x = dict[key] { return x }
                        for (_, child) in dict {
                            if let x = dig(child, key, d + 1) { return x }
                        }
                    }
                    return nil
                }
                if acc.projectId <= 0, let x = dig(info, "projectId") {
                    acc.projectId = (x as? Int) ?? Int((x as? String) ?? "") ?? 0
                }
                if acc.accountId <= 0, let x = dig(info, "accountId") {
                    acc.accountId = (x as? Int) ?? Int((x as? String) ?? "") ?? 0
                }
            }
        }
        self.account = acc
        return acc
    }

    /// md5(手机号前3位 + 后4位 + "klcx")
    private static func smsSecret(_ phone: String) -> String {
        let s = (String(phone.prefix(3)) + String(phone.suffix(4)) + "klcx")
        return Self.md5Hex(s)
    }

    private static func md5Hex(_ s: String) -> String {
        // 用 CryptoKit 的 Insecure.MD5
        let digest = Insecure.MD5.hash(data: Data(s.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// 原始表单 POST（认证前也能调，不带账号参数）
    private func postFormRaw(path: String, body: String) async throws -> [String: Any] {
        guard let url = URL(string: baseURL + path) else {
            throw QzxyError.network("URL 构造失败")
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded; charset=UTF-8",
                     forHTTPHeaderField: "Content-Type")
        req.setValue("Mozilla/5.0 (Linux; Android 14; Mobile Safari/537.36)",
                     forHTTPHeaderField: "User-Agent")
        req.httpBody = body.data(using: .utf8)
        let (data, _) = try await URLSession.shared.data(for: req)
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw QzxyError.network("响应不是 JSON")
        }
        return obj
    }

    /// 钱包余额
    func balance() async throws -> QzxyWallet {
        let obj = try await get("/account/wallet/money")
        var w = QzxyWallet()
        let data = (obj["data"] as? [String: Any]) ?? obj
        if let money = data["balance"] as? Double {
            w.balance = money
        } else if let money = data["money"] as? Double {
            w.balance = money
        } else if let money = data["balance"] as? String {
            w.balance = Double(money) ?? 0
        } else if let money = data["money"] as? String {
            w.balance = Double(money) ?? 0
        }
        return w
    }

    /// 使用中的订单（洗澡倒计时）
    func usingOrder() async throws -> [QzxyUsingOrder] {
        let obj = try await get("/order/tcpDevice/query/rateOrder/using")
        let data = (obj["data"] as? [[String: Any]]) ?? (obj["list"] as? [[String: Any]]) ?? []
        return data.compactMap { item in
            var o = QzxyUsingOrder()
            o.orderNo = (item["orderNo"] as? String) ?? ""
            o.deviceName = (item["deviceName"] as? String)
                ?? (item["deviceSnCode"] as? String) ?? ""
            if let m = item["remainMinutes"] as? Int {
                o.remainMinutes = m
            } else if let m = item["remainTime"] as? Int {
                o.remainMinutes = m
            } else if let m = item["remainMinutes"] as? String {
                o.remainMinutes = Int(m) ?? 0
            }
            o.estimatedFinishAt = (item["estimatedFinishAt"] as? String) ?? ""
            return o.orderNo.isEmpty ? nil : o
        }
    }
}
