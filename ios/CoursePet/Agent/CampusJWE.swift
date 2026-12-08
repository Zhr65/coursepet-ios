// MARK: - xllite v2 传输层（compact JWE）
//
// 协议是 2026-12-08 在本机对实服逐项验证出来的，不是抄文档：
//
//   请求 = 5 段 compact JWE
//     ① base64url( {typ:JWE, kid, alg:RSA-OAEP-256, enc:A256GCM} )
//     ② base64url( RSA-OAEP-256(CEK) )
//     ③ base64url( iv 12 字节 )
//     ④ base64url( AES-256-GCM 密文去掉 16 字节 tag )
//     ⑤ base64url( tag )
//     AAD = ① 的 base64url 字符串本身
//
//   明文 = {"version":1,"request_id":<uuid>,"response_key":<base64url 32B>,
//           "issued_at":<unix>,"path":"<同请求路径>","payload":{...}}
//
//   响应 = 同结构 compact JWE，但 alg=dir，用请求里带的 response_key 解，
//          header 里带 path / request_id 供校验（防串包/重放）
//
// 三个踩过的坑，写在这里避免重犯：
//  1. response_key 必须是 **base64url**。用标准 base64 会得到 invalid_envelope
//     （'/' 和 '+' 在 base64url 里不合法）。
//  2. 业务 token 要放在**明文 payload 里**，字段名 accessToken。
//     放在 HTTP header（Authorization / Bearer / X-Token 试过 5 种）全部 401——
//     这个坑当时排了很久，因为失败信息只说 session_invalid，不提示位置错。
//  3. 业务错误（账号密码错、参数缺失）也封在 JWE 里返回，HTTP 可能仍是 200/400/401，
//     必须解包才知道真实原因。
import Foundation
import CryptoKit
import Security

enum CampusJWE {

    // MARK: - 编码工具

    static func b64u(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func b64uDecode(_ s: String) -> Data? {
        var t = s
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let pad = (4 - t.count % 4) % 4
        if pad > 0 { t += String(repeating: "=", count: pad) }
        return Data(base64Encoded: t)
    }

    // MARK: - 服务端公钥

    struct PublicKey {
        let kid: String
        /// SecKey（RSA 公钥）
        let secKey: SecKey
        let type: KeyType

        enum KeyType { case rsa }
    }

    /// 从 public-key 接口返回的 {n, e} 构造 SecKey。
    /// n / e 是 base64url 编码的大端字节串。
    static func makePublicKey(n b64n: String, e b64e: String, kid: String) throws -> PublicKey {
        guard let nData = b64uDecode(b64n), let eData = b64uDecode(b64e) else {
            throw CampusError.crypto("公钥 n/e 解码失败")
        }

        // 构造 DER 编码的 RSAPublicKey：SEQUENCE { INTEGER n, INTEGER e }
        func derInteger(_ raw: Data) -> Data {
            var bytes = [UInt8](raw)
            // 去掉前导 0
            while bytes.count > 1 && bytes[0] == 0 { bytes.removeFirst() }
            // 最高位为 1 时要补 0x00（避免被当成负数）
            if let first = bytes.first, first & 0x80 != 0 { bytes.insert(0, at: 0) }
            var out = Data([0x02])                      // INTEGER
            out.append(contentsOf: derLength(bytes.count))
            out.append(contentsOf: bytes)
            return out
        }
        func derLength(_ len: Int) -> [UInt8] {
            if len < 0x80 { return [UInt8(len)] }
            var bytes = [UInt8]()
            var l = len
            while l > 0 { bytes.insert(UInt8(l & 0xFF), at: 0); l >>= 8 }
            return [0x80 | UInt8(bytes.count)] + bytes
        }

        var body = Data()
        body.append(derInteger(nData))
        body.append(derInteger(eData))
        var der = Data([0x30])                          // SEQUENCE
        der.append(contentsOf: derLength(body.count))
        der.append(body)

        let attrs: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass: kSecAttrKeyClassPublic,
            kSecAttrKeySizeInBits: nData.count * 8,
        ]
        var err: Unmanaged<CFError>?
        guard let key = SecKeyCreateWithData(der as CFData, attrs as CFDictionary, &err) else {
            let msg = (err?.takeRetainedValue()).map { String(describing: $0) } ?? "unknown"
            throw CampusError.crypto("构造 RSA 公钥失败：\(msg)")
        }
        return PublicKey(kid: kid, secKey: key, type: .rsa)
    }

    // MARK: - 封包

    struct SealedEnvelope {
        let compact: String
        let responseKey: Data
        let requestID: String
    }

    /// 把 payload 封成 compact JWE
    static func seal(path: String,
                     payload: [String: Any],
                     key: PublicKey) throws -> SealedEnvelope {
        let requestID = UUID().uuidString.lowercased()
        // 32 字节 AES-256 密钥（响应用它解密，所以叫 response_key）
        var responseKeyBytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, responseKeyBytes.count, &responseKeyBytes) == errSecSuccess else {
            throw CampusError.crypto("随机数生成失败")
        }
        let responseKey = Data(responseKeyBytes)

        // ① protected header
        let header: [String: Any] = [
            "typ": "JWE",
            "kid": key.kid,
            "alg": "RSA-OAEP-256",
            "enc": "A256GCM",
        ]
        let headerData = try JSONSerialization.data(withJSONObject: header, options: [.sortedKeys])
        let headerB64 = b64u(headerData)

        // ② RSA-OAEP-256 加密 CEK
        var cekBytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, cekBytes.count, &cekBytes) == errSecSuccess else {
            throw CampusError.crypto("CEK 生成失败")
        }
        let cek = Data(cekBytes)
        var encErr: Unmanaged<CFError>?
        guard let encryptedKey = SecKeyCreateEncryptedData(
            key.secKey,
            .rsaEncryptionOAEPSHA256,
            cek as CFData,
            &encErr
        ) as Data? else {
            let msg = (encErr?.takeRetainedValue()).map { String(describing: $0) } ?? "unknown"
            throw CampusError.crypto("CEK 加密失败：\(msg)")
        }

        // ③④⑤ AES-256-GCM
        let ivData = randomData(12)
        let plaintextObj: [String: Any] = [
            "version": 1,
            "request_id": requestID,
            "response_key": b64u(responseKey),
            "issued_at": Int(Date().timeIntervalSince1970),
            "path": path,
            "payload": payload,
        ]
        let plaintext = try JSONSerialization.data(withJSONObject: plaintextObj, options: [])
        let nonce = try AES.GCM.Nonce(data: ivData)
        let sealed = try AES.GCM.seal(plaintext, using: SymmetricKey(data: cek),
                                      nonce: nonce, authenticating: Data(headerB64.utf8))
        guard let combined = sealed.combined else {
            throw CampusError.crypto("GCM 输出缺少 combined")
        }
        // combined = nonce(12) + ciphertext + tag(16)；这里 nonce 已单独放 ③，要剔除
        let ctWithTag = combined.dropFirst(12)
        let ciphertext = ctWithTag.dropLast(16)
        let tag = ctWithTag.suffix(16)

        let compact = [
            headerB64,
            b64u(encryptedKey),
            b64u(ivData),
            b64u(Data(ciphertext)),
            b64u(Data(tag)),
        ].joined(separator: ".")

        return SealedEnvelope(compact: compact, responseKey: responseKey, requestID: requestID)
    }

    /// 解开响应 JWE（alg=dir，用请求里的 response_key）
    static func open(_ compact: String,
                     path: String,
                     requestID: String,
                     responseKey: Data) throws -> Any? {
        let parts = compact.components(separatedBy: ".")
        guard parts.count == 5 else {
            throw CampusError.crypto("响应不是 5 段 JWE（实际 \(parts.count) 段）")
        }
        guard let headerData = b64uDecode(parts[0]),
              let header = try? JSONSerialization.jsonObject(with: headerData) as? [String: Any] else {
            throw CampusError.crypto("响应 header 解析失败")
        }
        if let alg = header["alg"] as? String, alg != "dir" {
            throw CampusError.crypto("响应 alg 预期 dir，实际 \(alg)")
        }
        if let p = header["path"] as? String, p != path {
            throw CampusError.crypto("响应 path 不匹配：\(p) != \(path)")
        }
        if let rid = header["request_id"] as? String, rid != requestID {
            throw CampusError.crypto("响应 request_id 不匹配（可能串包）")
        }
        guard let iv = b64uDecode(parts[2]),
              let ct = b64uDecode(parts[3]),
              let tag = b64uDecode(parts[4]) else {
            throw CampusError.crypto("响应密文段解码失败")
        }
        let box = try AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: iv),
                                        ciphertext: ct,
                                        tag: tag)
        let plain = try AES.GCM.open(box, using: SymmetricKey(data: responseKey),
                                     authenticating: Data(parts[0].utf8))
        guard let env = try? JSONSerialization.jsonObject(with: plain) as? [String: Any] else {
            throw CampusError.crypto("响应明文不是 JSON 对象")
        }
        // 响应体里也带 request_id，再校验一次
        if let rid = env["request_id"] as? String, rid != requestID {
            throw CampusError.crypto("响应体 request_id 不匹配")
        }
        return env["data"]
    }

    // MARK: - 工具

    static func randomData(_ count: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        _ = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        return Data(bytes)
    }
}

// MARK: - 错误类型

enum CampusError: LocalizedError {
    case network(String)
    case crypto(String)
    case http(Int, String)
    /// 服务端业务错误：code 是 xllite 的 error.code，message 是给人看的中文
    case business(code: String, message: String)
    case notLoggedIn
    case decode(String)

    var errorDescription: String? {
        switch self {
        case .network(let m):       return "网络错误：\(m)"
        case .crypto(let m):        return "加密错误：\(m)"
        case .http(let c, let m):   return "请求失败（\(c)）：\(m)"
        case .business(_, let m):   return m
        case .notLoggedIn:          return "请先登录校园账号"
        case .decode(let m):        return "数据解析失败：\(m)"
        }
    }

    /// 给 UI 判断是否该引导重新登录
    var needsLogin: Bool {
        if case .business(let code, _) = self {
            return code == "session_invalid" || code == "login_required"
        }
        if case .notLoggedIn = self { return true }
        return false
    }
}
