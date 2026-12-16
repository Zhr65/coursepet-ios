// MARK: - U净（ujing.online）协议客户端 · 端侧直连
//
// 协议来源：多个开源实现的交叉验证（TGYou 的 UJingAPI.swift / ujing-mini 的逆向报告 /
// DUT-Ujing 的 ujing-api.md）。要点都写在各方法注释里——这些是踩过坑的地方。
//
// 为什么放在端侧而不是服务器：U净的接口要带 x-mobile-* 设备指纹头 + Bearer token，
// 用手机网络出口比服务器机房 IP 更不容易被风控（和智慧树/学习通同一策略）。
import Foundation

// MARK: - 结果封装

struct UJingResult {
    var code: Int = -1
    var message: String = ""
    var data: Any?

    var ok: Bool { code == 0 }
    var object: [String: Any]? { data as? [String: Any] }
    var array: [Any]? { data as? [Any] }
}

// MARK: - 账号

struct UJingAccount: Codable, Sendable {
    var token: String = ""
    var mobile: String = ""
    var nickName: String = ""
    var serviceSubjectId: Int = 0
    var college: String = ""

    var isValid: Bool { !token.isEmpty && !mobile.isEmpty }
}

// MARK: - 错误

enum UJingError: LocalizedError {
    case notConfigured
    case network(String)
    case server(code: Int, message: String)

    var errorDescription: String? {
        switch self {
        case .notConfigured:
            return "还没登录 U净账号。请用手机号 + 短信验证码登录。"
        case .network(let m):
            return "网络错误：\(m)"
        case .server(let code, let msg):
            return msg.isEmpty ? "U净返回错误 [\(code)]" : "U净返回错误 [\(code)]：\(msg)"
        }
    }
}

// MARK: - API

enum UJingAPI {
    static let base = "https://phoenix.ujing.online/api/v1/"

    /// 业务码：登录 / 洗衣 / 饮水 / 洗浴 / 吹风
    static let codeLogin = "ZA"
    static let codeWasher = "BA"
    static let codeWater = "CA"
    static let codeShower = "DA"
    static let codeDryer = "FA"

    static let appVersion = "2.4.14"
    static let weexVersion = "1.1.68"
    static let mobileBrand = "HUAWEI"
    static let mobileModel = "HBN-AL00"
    static let userAgent = "okhttp/4.3.1"

    // MARK: 请求头

    /// H5 通道与 Weex 通道的头完全不同——这是上游踩过的坑。
    /// minimalHeaders=true 时只发 x-app-code/x-app-version（文档：stores/near 这个请求
    /// 用 ZA + 2.4.18、不带 weex-version / UA；多带会被风控拒）。
    private static func headers(appCode: String, token: String, h5: Bool,
                                version: String, minimalHeaders: Bool) -> [String: String] {
        var h: [String: String] = [
            "x-app-code": appCode,
            "x-app-version": version,
        ]
        if minimalHeaders {
            // stores/near：只有这两个业务头 + Accept
            h["Accept"] = "application/json"
        } else if h5 {
            h["Content-Type"] = "application/json; charset=utf-8"
        } else {
            h["x-mobile-brand"] = mobileBrand
            h["x-mobile-model"] = mobileModel
            h["x-mobile-id"] = ""
            h["weex-version"] = weexVersion
            h["accept-encoding"] = "identity"
            h["User-Agent"] = userAgent
        }
        if !token.isEmpty {
            h["Authorization"] = "Bearer \(token)"
        }
        return h
    }

    /// H5 通道要在路径前插入业务码 `CA/`。
    private static func url(path: String, h5: Bool) -> URL? {
        let trimmed = path.hasPrefix("/") ? String(path.dropFirst()) : path
        let full = h5 ? "CA/" + trimmed : trimmed
        return URL(string: base + full)
    }

    /// 解析响应体。
    /// ★ JSONSerialization 把 JSON 的 null 解析成 NSNull 而不是 nil——短信验证码接口
    ///   真实返回 {"data":null}，不归一会让 data == nil 判断失效。
    private static func parseResponse(status: Int, body: String) throws -> UJingResult {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            if (200...299).contains(status) { return UJingResult(code: 0, message: "", data: nil) }
            throw UJingError.server(code: status, message: "空响应")
        }
        guard let data = trimmed.data(using: .utf8),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            if (200...299).contains(status) {
                return UJingResult(code: 0, message: String(trimmed.prefix(200)), data: nil)
            }
            throw UJingError.server(code: status, message: "响应格式不对")
        }
        let code = (object["code"] as? NSNumber)?.intValue ?? -1
        let message = (object["message"] as? String) ?? ""
        let rawData = object["data"]
        let payload: Any? = (rawData is NSNull) ? nil : rawData
        return UJingResult(code: code, message: message, data: payload)
    }

    /// 底层请求。
    static func call(method: String, path: String, appCode: String,
                     token: String = "", body: [String: Any]? = nil,
                     h5: Bool = false, version: String = "2.4.14",
                     minimalHeaders: Bool = false) async throws -> UJingResult {
        guard let u = url(path: path, h5: h5) else {
            throw UJingError.network("URL 拼接失败")
        }
        var request = URLRequest(url: u)
        request.httpMethod = method
        request.timeoutInterval = 25
        for (k, v) in headers(appCode: appCode, token: token, h5: h5,
                              version: version, minimalHeaders: minimalHeaders) {
            request.setValue(v, forHTTPHeaderField: k)
        }
        if method == "POST" {
            request.httpBody = try? JSONSerialization.data(
                withJSONObject: body ?? [:])
            if request.value(forHTTPHeaderField: "Content-Type") == nil {
                request.setValue("application/json; charset=utf-8",
                                forHTTPHeaderField: "Content-Type")
            }
        }
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            let text = String(data: data, encoding: .utf8) ?? ""
            return try parseResponse(status: status, body: text)
        } catch let e as UJingError {
            throw e
        } catch {
            throw UJingError.network(error.localizedDescription)
        }
    }

    // MARK: 登录

    /// 发短信验证码。★ 真实路径是 `v1/captcha`（拼出来是 /api/v1/v1/captcha，双 v1）。
    /// AFS_SWITCH_OFF 是跳过阿里云一键登录风控的占位符。
    static func sendCaptcha(mobile: String, voice: Bool = false) async throws -> UJingResult {
        let type = voice ? 3 : 1
        let path = "v1/captcha?mobile=\(mobile)&type=\(type)"
            + "&sessionId=AFS_SWITCH_OFF&token=AFS_SWITCH_OFF&sig=AFS_SWITCH_OFF"
        return try await call(method: "GET", path: path, appCode: codeLogin)
    }

    /// 登录。成功时 data 含 token / nickName / mobile / serviceSubjectId / college。
    static func login(mobile: String, captcha: String) async throws -> UJingResult {
        try await call(method: "POST", path: "login", appCode: codeLogin,
                      body: ["mobile": mobile, "captcha": captcha])
    }

    // MARK: 洗衣

    /// 扫洗衣机二维码。data.result 含 deviceId / deviceTypeId /
    /// createOrderEnabled / reason。
    static func washerScan(token: String, qrCode: String) async throws -> UJingResult {
        try await call(method: "POST", path: "devices/scanWasherCode",
                      appCode: codeWasher, token: token,
                      body: ["qrCode": qrCode], h5: false)
    }

    /// 该设备的洗衣套餐：data.deviceWashModel[]
    static func washerPrograms(token: String, deviceID: String) async throws -> UJingResult {
        try await call(method: "GET",
                      path: "app/washer/devices/program/info?deviceId=\(deviceID)",
                      appCode: codeWasher, token: token, h5: false)
    }

    /// 下单。字段名与上游一致：type 1=洗衣机 2=烘干机。
    static func washerCreateOrder(token: String, body: [String: Any]) async throws -> UJingResult {
        try await call(method: "POST", path: "orders/create",
                      appCode: codeWasher, token: token, body: body, h5: false)
    }

    /// 正在运行的洗衣订单
    static func washerRunning(token: String) async throws -> UJingResult {
        try await call(method: "GET", path: "app/washer/orders/running",
                      appCode: codeWasher, token: token, h5: false)
    }

    /// 余额。真实路径是 `bill/user/balance?serviceSubjectId=<id>`（appCode BA）。
    /// 我们之前写成 account/wallet/balance（h5=true，带 CA/）——该路径不存在，
    /// 页面「余额」一直转圈就是这个原因（2026-12-16 按协议文档修正）。
    static func balance(token: String, subjectID: Int) async throws -> UJingResult {
        try await call(method: "GET",
                      path: "bill/user/balance?serviceSubjectId=\(subjectID)",
                      appCode: codeWasher, token: token, h5: false)
    }

    /// 空闲设备看板：按门店名查（keyword）。`data.storeInfo[]` 里：
    ///   category 1=洗衣机 2=烘干机；access=空闲数；num=总数。
    ///
    /// 注意（协议文档实测）：
    ///   · 别用不带 keyword 的附近列表——只回最近几十家，本校「13 栋」这类会被截掉；
    ///   · 别用 devices/reserve——服务端回 1614「暂不支持预约，请扫码洗衣」；
    ///   · 这一组头用 ZA（2.4.18），不带 weex / UA。
    static func storesNear(token: String, keyword: String) async throws -> UJingResult {
        let q = keyword.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? keyword
        return try await call(method: "GET", path: "stores/near?keyword=\(q)",
                              appCode: codeLogin, token: token, h5: false,
                              version: "2.4.18", minimalHeaders: true)
    }

    // MARK: 吹风

    /// 扫吹风机二维码。★ 二维码是 URL，必须整条传（只传 cd 会报 1002）。
    static func dryerScan(token: String, qrCode: String) async throws -> UJingResult {
        try await call(method: "POST", path: "controlBox/devices/scan",
                      appCode: codeDryer, token: token,
                      body: ["qrCode": qrCode], h5: false)
    }

    /// 机柜下的子设备（左右两台）
    static func dryerDevices(token: String, hubID: String) async throws -> UJingResult {
        try await call(method: "GET", path: "controlBox/devices/\(hubID)/info",
                      appCode: codeDryer, token: token, h5: false)
    }

    /// 子设备状态：status 1=空闲 3=使用中
    static func dryerStatus(token: String, subDeviceID: String) async throws -> UJingResult {
        try await call(method: "GET", path: "controlBox/devices/\(subDeviceID)/status",
                      appCode: codeDryer, token: token, h5: false)
    }
}

// MARK: - 账号存储

enum UJingStore {
    private static let key = "ujing.account"

    static func load() -> UJingAccount? {
        guard let data = UserDefaults.standard.data(forKey: key),
              let acc = try? JSONDecoder().decode(UJingAccount.self, from: data),
              acc.isValid else { return nil }
        return acc
    }

    static func save(_ acc: UJingAccount) {
        guard let data = try? JSONEncoder().encode(acc) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }

    static func clear() {
        UserDefaults.standard.removeObject(forKey: key)
    }
}
