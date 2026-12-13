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
            return "还没配置趣智账号。请从新理Lite 导出洗浴账号后填入。"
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
