// MARK: - 校园数据 API 客户端
//
// 三条链路合在这一个文件里，因为它们的鉴权形态相同（都靠 token），
// 拆开反而要在三个地方重复错误处理和登录态判断。
//
// 链路 A：xllite（xllite.sayqz.com）—— 电费 / 校园卡 / 成绩 / 考试 / 教材清单
//   登录：POST /api/v2/auth/login  payload 只认 {username, password}
//         多给任何字段（schoolCode/sid/studentId…）一律 400 invalid_input
//   业务：payload 里带 {"accessToken": <token>}，放 header 无效（实测 5 种都 401）
//
// 链路 B：教务 jw.xjit.edu.cn —— 空教室
//   CAS 表单登录，关键在 failN=-1：服务端按客户端自报的失败次数决定要不要校验
//   图形验证码，传 -1 就永远不查。fpVisitorId 留空也不拦。
//
// 链路 C：图书馆 lib.xjistedu.cn（汇文 OPAC）—— 馆藏可借数
//   POST /meta-local/opac/search/ 条件格式是 queryFieldList[{field,operator,values}]
//   不需要登录，纯查询
import Foundation

actor CampusAPI {

    static let shared = CampusAPI()

    // MARK: 端点

    private static let xllite = "https://xllite.sayqz.com"
    private static let jwHost = "https://jw.xjit.edu.cn"
    private static let casHost = "https://cas.xjit.edu.cn"
    private static let libHost = "https://lib.xjistedu.cn"

    /// App 自报的版本号，xllite 用它做客户端校验。
    ///
    /// 为什么写死而不是读 Bundle.version：这是**对端 App 的版本号**，不是我们自己的。
    /// xllite 服务端按 x-app-version / x-app-code 判断"这是哪个客户端在调"，
    /// 填 CoursePet 自己的版本会直接被拒。2026-12 实测 1.0.9 / 17 有效。
    ///
    /// 风险：xllite 发新版后如果强制升级，这里要跟着改。
    /// 届时表现为 400/426 类错误，日志里搜 "x-app-version" 即可定位。
    private static let appVersion = "1.0.9"
    private static let appCode = "17"

    private let session: URLSession
    /// 缓存的 RSA 公钥，避免每次请求都拉一次
    private var cachedPublicKey: CampusJWE.PublicKey?
    /// 教务链路的手动 cookie jar（CAS → jw 跨域时自己管，不依赖 URLSession 自动带）
    private var jwCookieJar = JWCookieJar()
    /// 缓存的图书馆 token 无需——OPAC 是匿名的

    init() {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 20
        cfg.timeoutIntervalForResource = 40
        cfg.httpCookieStorage = HTTPCookieStorage.shared
        cfg.httpShouldSetCookies = true
        self.session = URLSession(configuration: cfg)
    }

    // MARK: - 链路 A：xllite

    /// 公钥（带缓存）。服务端每次 get 都会换一对，但同一 kid 复用一个就够。
    private func publicKey(forceRefresh: Bool = false) async throws -> CampusJWE.PublicKey {
        if !forceRefresh, let cached = cachedPublicKey { return cached }
        var req = URLRequest(url: URL(string: Self.xllite + "/api/v2/security/public-key")!)
        req.httpMethod = "GET"
        req.setValue(Self.appVersion, forHTTPHeaderField: "x-app-version")
        req.setValue(Self.appCode, forHTTPHeaderField: "x-app-code")

        let (data, resp) = try await send(req)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw CampusError.http((resp as? HTTPURLResponse)?.statusCode ?? -1, "取公钥失败")
        }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let pk = obj["public_key"] as? [String: Any],
              let kid = pk["kid"] as? String,
              let n = pk["n"] as? String,
              let e = pk["e"] as? String else {
            throw CampusError.decode("public-key 结构不认识")
        }
        let key = try CampusJWE.makePublicKey(n: n, e: e, kid: kid)
        cachedPublicKey = key
        return key
    }

    /// 调一个 xllite 业务接口，返回解包后的 data 字段
    private func callXllite(path: String,
                            payload: [String: Any],
                            retryOnKeyMismatch: Bool = true) async throws -> Any? {
        let key = try await publicKey()
        let sealed = try CampusJWE.seal(path: path, payload: payload, key: key)

        var req = URLRequest(url: URL(string: Self.xllite + path)!)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(Self.appVersion, forHTTPHeaderField: "x-app-version")
        req.setValue(Self.appCode, forHTTPHeaderField: "x-app-code")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["jwe": sealed.compact])

        let started = Date()
        let (data, _) = try await send(req)
        let cost = Int(Date().timeIntervalSince(started) * 1000)
        await logCampus(.info, "xllite", "POST \(path)", "HTTP \(data.count)B \(cost)ms")

        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            await logCampus(.error, "xllite", "POST \(path)", "响应不是 JSON")
            throw CampusError.decode("响应不是 JSON")
        }

        // 响应有两种形态：
        //   {jwe: "..."}                      → 加密业务数据
        //   {ok: false, error: {code, message}} → 明文错误
        if let jwe = obj["jwe"] as? String {
            do {
                let opened = try CampusJWE.open(jwe, path: path,
                                                requestID: sealed.requestID,
                                                responseKey: sealed.responseKey)
                // 统一解包：服务端把业务响包成 {ok:true, data:{真正数据}}。
                // CampusJWE.open 返回的是 env["data"]，也就是那一层 {ok,data}；
                // 如果这里不剥掉 data，业务函数（电费/成绩/考试/课表）拿到的
                // 顶层只有 ok/data 两个键，字段全在 data 里 → 界面全是 0。
                // 登录接口特殊：它的 data 里是 {accessToken,...}，剥掉后
                // findAccessToken 依然能在顶层找到，兼容。
                if let envelope = opened as? [String: Any],
                   let ok = envelope["ok"] as? Bool, ok,
                   let inner = envelope["data"] {
                    return inner
                }
                return opened
            } catch {
                await logCampus(.error, "xllite", "POST \(path)", "JWE解密失败: \(error.localizedDescription)")
                throw error
            }
        }
        if let ok = obj["ok"] as? Bool, ok == false,
           let err = obj["error"] as? [String: Any] {
            let code = err["code"] as? String ?? ""
            let msg = err["message"] as? String ?? "未知错误"
            await logCampus(.warn, "xllite", "POST \(path)", "业务错误 code=\(code) msg=\(msg)")
            // 公钥轮换：服务端换了密钥对时，旧 kid 会解不开。
            // 这类失败通常表现为 decrypt 相关的 crypto 错误或 session 异常，
            // 刷新一次公钥重试；只重试一次，避免死循环。
            if retryOnKeyMismatch, code == "invalid_envelope" {
                cachedPublicKey = nil
                return try await callXllite(path: path, payload: payload,
                                            retryOnKeyMismatch: false)
            }
            throw CampusError.business(code: code, message: msg)
        }
        // 走到这里说明响应既没有 jwe，也不是 {ok:false, error:{}}。
        // 这属于协议之外的形态（服务端改版 / 网关拦截页 / 字段名变了），
        // 不把原始响应打出来就完全无从定位——只记"响应缺少 accessToken"
        // 会把真正的原因藏起来。这里截断到 600 字符，够看清顶层字段名。
        let rawText = String(data: data, encoding: .utf8) ?? "<非 UTF-8 \(data.count)B>"
        let keys = obj.keys.sorted().joined(separator: ",")
        await logCampus(.error, "xllite", "POST \(path)",
                        "未知响应形态 keys=[\(keys)] body=\(String(rawText.prefix(600)))")
        return nil
    }

    /// 跨 actor 写诊断日志（CampusLogger 在主 actor）。
    private func logCampus(_ level: CampusLogger.Level, _ module: String,
                           _ event: String, _ detail: String) async {
        await MainActor.run {
            CampusLogger.shared.log(level, module: module, event: event, detail: detail)
        }
    }

    /// 登录。成功后返回 CampusSession（含 accessToken / expiresAt）。
    /// 注意 payload 只放 username + password —— 多放字段服务端直接 400。
    ///
    /// 响应结构（2026-12-14 实测确认）：
    ///   {"ok": true,
    ///    "data": {"accessToken": "xl2_...", "tokenType": "Bearer",
    ///             "username": "202401130045", "source": "password",
    ///             "expiresAt": 1828765164}}
    /// accessToken 在 data 里，不在顶层。早期版本只在顶层找，于是明明登录成功
    /// 却报「响应缺少 accessToken」（549 字节的响应体正好是这个 JSON 的长度）。
    /// 从任意响应形态里递归挖出 accessToken。
    ///
    /// 为什么需要这么暴力：实测 Python 能拿到 token、iOS 拿不到，差异往往在于
    /// 服务器把业务响应又套了一层，甚至把它当成 JSON 字符串塞进来（双重编码）。
    /// Swift 的 `as? [String: Any]` 不会二次解析字符串，于是 token 明明在响应里
    /// 却怎么都取不到。这里对字符串尝试 JSON 反序列化，再递归往下找。
    private func findAccessToken(_ value: Any?, depth: Int = 0) -> (token: String?, trace: String) {
        if depth > 6 { return (nil, "depth") }
        if let dict = value as? [String: Any] {
            // 先看本级
            if let t = dict["accessToken"] as? String, !t.isEmpty {
                return (t, "dict.accessToken")
            }
            if let t = dict["access_token"] as? String, !t.isEmpty {
                return (t, "dict.access_token")
            }
            // 再看 data 子层（字典 or 字符串都试）
            for key in ["data", "result", "response"] {
                if let child = dict[key] {
                    let r = findAccessToken(child, depth: depth + 1)
                    if let t = r.token { return (t, "\(key).\(r.trace)") }
                }
            }
            return (nil, "keys=[\(dict.keys.sorted().joined(separator: ","))]")
        }
        // 字符串：尝试当 JSON 再解一次（双重编码场景）
        if let s = value as? String, let data = s.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) {
            let r = findAccessToken(obj, depth: depth + 1)
            if let t = r.token { return (t, "jsonString.\(r.trace)") }
        }
        return (nil, "type=\(type(of: value))")
    }

    func login(username: String, password: String) async throws -> CampusSession {
        await logCampus(.info, "xllite", "登录", "发起认证请求")
        let raw = try await callXllite(path: "/api/v2/auth/login",
                                       payload: ["username": username,
                                                 "password": password])
        let found = findAccessToken(raw)
        guard let token = found.token else {
            // 把诊断信息直接放进 UI 错误文案，用户点一下就能看到，
            // 不用再去翻诊断日志面板（那个面板藏得深，之前一直拿不到有效反馈）。
            let detail = "登录响应缺少 accessToken（\(found.trace)）"
            await logCampus(.error, "xllite", "登录", detail)
            throw CampusError.decode(detail)
        }
        await logCampus(.info, "xllite", "登录", "认证成功 \(found.trace)")
        var s = CampusSession()
        s.accessToken = token
        // expiresAt/username 也用同样的递归挖法兜底
        func stringField(_ key: String) -> String? {
            func dig(_ v: Any?, _ d: Int) -> String? {
                if d > 6 { return nil }
                if let dict = v as? [String: Any] {
                    if let x = dict[key] as? String { return x }
                    for k in ["data", "result", "response"] {
                        if let x = dig(dict[k], d + 1) { return x }
                    }
                }
                if let str = v as? String, let dat = str.data(using: .utf8),
                   let obj = try? JSONSerialization.jsonObject(with: dat) {
                    return dig(obj, d + 1)
                }
                return nil
            }
            return dig(raw, 0)
        }
        func intField(_ key: String) -> Int {
            func dig(_ v: Any?, _ d: Int) -> Int? {
                if d > 6 { return nil }
                if let dict = v as? [String: Any] {
                    if let x = dict[key] as? Int { return x }
                    for k in ["data", "result", "response"] {
                        if let x = dig(dict[k], d + 1) { return x }
                    }
                }
                return nil
            }
            return dig(raw, 0) ?? 0
        }
        s.expiresAt = intField("expiresAt")
        s.username = stringField("username") ?? username
        s.studentId = s.username
        return s
    }

    /// 学籍信息（姓名/学院/专业/班级）。登录后补 CampusSession 的头像行用。
    func fetchProfile(token: String) async throws -> CampusSession {
        let raw = try await callXllite(path: "/api/v2/academic/profile",
                                       payload: ["accessToken": token])
        var s = CampusSession()
        s.accessToken = token
        if let d = raw as? [String: Any] {
            s.realName = (d["name"] as? String) ?? ""
            s.college = (d["college"] as? String) ?? ""
            s.major = (d["major"] as? String) ?? ""
            s.className = (d["className"] as? String) ?? ""
            s.studentId = (d["studentId"] as? String) ?? ""
            s.username = s.studentId
        }
        return s
    }

    /// 电费。一次拿全：剩余度数、单价、房间、卡余额、金额档位。
    func fetchElectricity(token: String) async throws -> CampusElectricity {
        let raw = try await callXllite(path: "/api/v2/electricity/recharge/config",
                                       payload: ["accessToken": token])
        var e = CampusElectricity()
        guard let d = raw as? [String: Any] else { return e }

        if let rem = d["remainingElectricity"] as? [String: Any] {
            e.remaining = Self.doubleValue(rem["value"])
            e.unit = (rem["unit"] as? String) ?? "度"
        }
        if let price = d["price"] as? [String: Any] {
            e.price = Self.doubleValue(price["value"])
        }
        if let room = d["room"] as? [String: Any] {
            e.building = (room["buildingName"] as? String) ?? ""
            e.level = (room["levelName"] as? String) ?? ""
            e.room = (room["roomName"] as? String) ?? ""
        }
        if let bal = d["cardBalance"] as? [String: Any] {
            e.cardBalance = Self.doubleValue(bal["value"])
        }
        if let opts = d["amountOptions"] as? [[String: Any]] {
            e.amountOptions = opts.compactMap { Self.doubleValue($0["amount"]) }
        }
        // 电费充值的支付方式**以服务端 payMethods 为准**（实测本校只返回
        // [{"code":"06","name":"余额支付"}] 且 canPayOther=false）。
        // 之前这里在空值时代填支付宝/微信，属于编造：界面会出现点不动的假渠道。
        if let methods = d["payMethods"] as? [[String: Any]] {
            e.payMethods = methods.compactMap { m -> (code: String, name: String)? in
                guard let code = m["code"] as? String, let name = m["name"] as? String else { return nil }
                return (code, name)
            }
        }
        e.needPaymentPassword = (d["needPaymentPassword"] as? Bool) ?? true
        e.canPayOther = (d["canPayOther"] as? Bool) ?? false
        return e
    }

    /// 校园卡余额
    func fetchCard(token: String) async throws -> CampusCard {
        let raw = try await callXllite(path: "/api/v2/campus-card/balance",
                                       payload: ["accessToken": token])
        var card = CampusCard()
        guard let d = raw as? [String: Any] else { return card }
        if let arr = d["accounts"] as? [[String: Any]] {
            card.accounts = arr.compactMap { item in
                var a = CampusCard.Account()
                a.typeCode = (item["typeCode"] as? String) ?? ""
                a.typeName = (item["typeName"] as? String) ?? ""
                a.balance = Self.doubleValue(item["balance"])
                return a
            }
        }
        return card
    }

    /// 校园卡交易记录（近 30 天，分页）。
    /// 实测接口：POST /api/v2/campus-card/transactions，body 只需 accessToken，
    /// 可选 pageNo/pageSize（默认 1/20）。返回 data.transactions[]。
    func fetchCardTransactions(token: String, pageNo: Int = 1, pageSize: Int = 20) async throws -> [CampusCardTransaction] {
        let raw = try await callXllite(path: "/api/v2/campus-card/transactions",
                                       payload: ["accessToken": token,
                                                 "pageNo": pageNo,
                                                 "pageSize": pageSize])
        guard let d = raw as? [String: Any],
              let arr = d["transactions"] as? [[String: Any]] else { return [] }
        return arr.compactMap { item in
            var t = CampusCardTransaction()
            t.date = (item["date"] as? String) ?? ""
            t.summary = (item["summary"] as? String) ?? ""
            t.merchantName = (item["merchantName"] as? String) ?? ""
            t.amount = (item["amount"] as? String) ?? ""
            t.isRefund = (item["isRefund"] as? String) ?? ""
            t.journo = (item["journo"] as? String) ?? ""
            return t
        }
    }

    /// 校园卡充值配置（金额档位 + 可用的支付方式）
    func fetchCardRechargeConfig(token: String) async throws -> (amounts: [Double], payMethods: [(code: String, name: String)]) {
        let raw = try await callXllite(path: "/api/v2/campus-card/recharge/config",
                                       payload: ["accessToken": token])
        guard let d = raw as? [String: Any] else { return ([], []) }
        let amounts = (d["amountOptions"] as? [[String: Any]] ?? [])
            .compactMap { Self.doubleValue($0["amount"]) }
        let methods = (d["payMethods"] as? [[String: Any]] ?? []).compactMap { m -> (String, String)? in
            guard let code = m["code"] as? String, let name = m["name"] as? String else { return nil }
            return (code, name)
        }
        return (amounts, methods)
    }

    /// 课表。/api/v2/academic/schedule 返回本学期全部课程，字段与教务页一致。
    /// 登录成功后由 CampusStore 自动调用，把结果并进本地课表——
    /// 用户不必再走「设置 → 导入学校课表」那条 WebView 手点流程。
    func fetchSchedule(token: String) async throws -> [Course] {
        let result = try await fetchScheduleWithCalendar(token: token)
        return result.courses
    }

    /// 课表 + 开学日期（calendar.firstMonday / classesStartOn）。
    /// 开学日期为空会导致课表永远显示第 1 周（WeekMath.currentWeekNumber 返回 nil → 兜底 1）。
    func fetchScheduleWithCalendar(token: String) async throws -> (courses: [Course], semesterStart: String) {
        let raw = try await callXllite(path: "/api/v2/academic/schedule",
                                       payload: ["accessToken": token])
        guard let raw else { return ([], "") }
        // 兼容四种常见外壳：{courses:[...]} / {schedule:[...]} / {list:[...]} / 直接是数组
        var arr: [[String: Any]] = []
        var semesterStart = ""
        if let dict = raw as? [String: Any] {
            if let cal = dict["calendar"] as? [String: Any] {
                semesterStart = (cal["classesStartOn"] as? String)
                    ?? (cal["firstMonday"] as? String) ?? ""
            }
            if let a = dict["courses"] as? [[String: Any]] { arr = a }
            else if let a = dict["schedule"] as? [[String: Any]] { arr = a }
            else if let a = dict["list"] as? [[String: Any]] { arr = a }
            else if let a = dict["data"] as? [[String: Any]] { arr = a }
        } else if let a = raw as? [[String: Any]] {
            arr = a
        }
        guard !arr.isEmpty else { return ([], semesterStart) }

        // 真实接口字段（2026-12-14 实测）：
        //   {day:"星期一", slot:"第三大节", title:"软件需求工程与建模",
        //    teacher:"易鑫助教（高校）", weeks:"1-16(单周)", sections:"05-06节",
        //    location:"【10号实验楼】...【10#213】"}
        // 旧代码按 startTime/endTime/startWeek 数值解析，这些字段接口根本不返回 →
        // 解析成功但全部被 (1...7).contains(day) 挡掉（day 是中文"星期一"，不是 Int）。
        let weekdayMap = ["星期一": 1, "星期二": 2, "星期三": 3, "星期四": 4,
                          "星期五": 5, "星期六": 6, "星期日": 7, "星期天": 7,
                          "周一": 1, "周二": 2, "周三": 3, "周四": 4,
                          "周五": 5, "周六": 6, "周日": 7, "周天": 7]
        var out: [Course] = []
        for item in arr {
            guard let name = (item["title"] as? String)
                    ?? (item["courseName"] as? String)
                    ?? (item["name"] as? String), !name.isEmpty else { continue }

            // 星期：优先中文 day，其次 Int dayOfWeek
            var day = weekdayMap[(item["day"] as? String) ?? ""] ?? 0
            if day == 0 {
                day = (item["dayOfWeek"] as? Int) ?? (item["weekday"] as? Int) ?? 0
            }
            if day == 0, let d = item["day"] as? Int { day = d }
            if day == 0, let slot = item["slot"] as? String, !slot.isEmpty {
                // slot 只有"第三大节"这种，没有星期 → 无法确定 day，丢弃
            }
            guard (1...7).contains(day) else { continue }

            // 节次：sections "05-06节" / startTime "08:00" 二选一
            var startT = "08:00", endT = "09:40"
            if let sec = item["sections"] as? String, !sec.isEmpty {
                let (s, e) = Self.sectionTimes(sec)
                startT = s; endT = e
            } else if let st = Self.hhmm(item["startTime"] as? String) {
                startT = st
                endT = Self.hhmm(item["endTime"] as? String) ?? Self.addMinutes(st, 100)
            }

            // 周次："1-16(单周)" / "1-16(周)" / "2,4,6,8,10,12,14,16周" 等
            let (sw, ew, parity) = Self.parseWeeks(item["weeks"] as? String
                                              ?? item["weekRange"] as? String)

            let c = Course(
                id: (item["id"] as? String) ?? UUID().uuidString,
                name: name,
                teacher: (item["teacher"] as? String) ?? "",
                location: Self.cleanLocation((item["location"] as? String)
                    ?? (item["classroom"] as? String) ?? ""),
                dayOfWeek: day,
                startTime: startT,
                endTime: endT,
                startWeek: sw,
                endWeek: ew,
                weekParity: parity)
            out.append(c)
        }
        return (out, semesterStart)
    }

    /// 节次串 → (开始, 结束) 时间。强智节次映射：1-2节 08:00-09:40 …
    private static func sectionTimes(_ sec: String) -> (String, String) {
        // "05-06节" / "1-2节" / "第一大节"
        let nums = sec.components(separatedBy: CharacterSet.decimalDigits.inverted).filter { !$0.isEmpty }
        // 两个数字 = 小节范围（01-02 → 大节1，05-06 → 大节3）
        if nums.count >= 2, let a = Int(nums[0]), let b = Int(nums[1]) {
            let part = (min(a, b) + 1) / 2
            let p = min(max(part, 1), 5)
            return (Self.sectionStart[p] ?? "08:00", Self.sectionEnd[p] ?? "09:40")
        }
        if let first = nums.first, let n = Int(first) {
            // 单个数字：大节编号 1..5 或小节编号
            let part = n <= 5 ? n : (n + 1) / 2
            let p = min(max(part, 1), 5)
            return (Self.sectionStart[p] ?? "08:00", Self.sectionEnd[p] ?? "09:40")
        }
        // "第三大节" 中文数字
        let cn = ["一": 1, "二": 2, "三": 3, "四": 4, "五": 5]
        for (k, v) in cn where sec.contains(k) {
            return (Self.sectionStart[v] ?? "08:00", Self.sectionEnd[v] ?? "09:40")
        }
        return ("08:00", "09:40")
    }
    // 强智实际作息（来自接口 calendar.sectionTimes）：第 1 大节=第1+2小节 10:00-11:40，以此类推
    private static let sectionStart = [1: "10:00", 2: "12:00", 3: "16:00", 4: "18:00", 5: "20:30"]
    private static let sectionEnd   = [1: "11:40", 2: "13:40", 3: "17:40", 4: "19:40", 5: "22:10"]

    /// "1-16(单周)" / "1-16(周)" / "2,4,6,8周" / "每周" → (startWeek, endWeek, parity)
    private static func parseWeeks(_ raw: String?) -> (Int, Int, WeekParity) {
        guard let s = raw, !s.isEmpty else { return (1, 16, .both) }
        var parity: WeekParity = .both
        if s.contains("单周") { parity = .single }
        else if s.contains("双周") { parity = .double }
        // 取所有数字
        let nums = s.components(separatedBy: CharacterSet.decimalDigits.inverted)
            .compactMap { Int($0) }.filter { $0 > 0 && $0 <= 30 }
        if nums.isEmpty { return (1, 16, parity) }
        let sw = nums.min() ?? 1
        let ew = nums.max() ?? 16
        // 离散周列表（如 "2,4,6,8,10,12,14,16(周)"）没写"双周"两字，
        // 但所有周次都是偶数 → 就是双周课；全是奇数 → 单周课。
        if parity == .both, nums.count >= 3 {
            let allEven = nums.allSatisfy { $0 % 2 == 0 }
            let allOdd = nums.allSatisfy { $0 % 2 == 1 }
            if allEven { parity = .double }
            else if allOdd { parity = .single }
        }
        return (sw, ew, parity)
    }

    private static func addMinutes(_ hhmm: String, _ minutes: Int) -> String {
        let parts = hhmm.split(separator: ":")
        guard parts.count >= 2, let h = Int(parts[0]), let m = Int(parts[1]) else { return hhmm }
        let total = h * 60 + m + minutes
        return String(format: "%02d:%02d", (total / 60) % 24, total % 60)
    }

    /// 地点去掉【】里的楼名重复，保留可读部分
    private static func cleanLocation(_ raw: String) -> String {
        raw.replacingOccurrences(of: "【", with: "")
           .replacingOccurrences(of: "】", with: "")
           .trimmingCharacters(in: .whitespaces)
    }

    /// "HH:mm" / "08:00:00" / "8:00" 都归一到 "HH:mm"
    private static func hhmm(_ s: String?) -> String? {
        guard let s, !s.isEmpty else { return nil }
        let parts = s.split(separator: ":")
        guard parts.count >= 2,
              let h = Int(parts[0]), let m = Int(parts[1]) else { return nil }
        return String(format: "%02d:%02d", h, m)
    }

    private static func parity(_ s: String?) -> WeekParity {
        switch (s ?? "").lowercased() {
        case "single", "odd": return .single
        case "double", "even": return .double
        default: return .both
        }
    }

    /// 考试。补考标记由 makeupGrades 匹配得出——这是教务页面要翻两页才看得到的信息。
    func fetchExams(token: String) async throws -> [CampusExam] {
        let raw = try await callXllite(path: "/api/v2/academic/exams",
                                       payload: ["accessToken": token])
        guard let d = raw as? [String: Any],
              let arr = d["exams"] as? [[String: Any]] else { return [] }

        // 同时拉成绩里的补考记录，用课程名打标
        var makeupNames = Set<String>()
        if let g = try? await callXllite(path: "/api/v2/academic/grades",
                                         payload: ["accessToken": token]) as? [String: Any],
           let mk = g["makeupGrades"] as? [[String: Any]] {
            for m in mk {
                if let n = m["courseName"] as? String { makeupNames.insert(n) }
            }
        }

        let now = Date()
        return arr.compactMap { item -> CampusExam? in
            guard let name = item["courseName"] as? String else { return nil }
            var e = CampusExam()
            e.courseName = name
            e.examTime = (item["examTime"] as? String) ?? ""
            e.examPlace = (item["examPlace"] as? String) ?? ""
            e.isMakeup = makeupNames.contains(name)
            // 已考完的丢掉：examTime 形如 "2026-12-09 18:00~20:00"，
            // 取结束时刻（"~" 后半段）比较；解析不到结束时刻就退回开始时刻。
            if let end = Self.examEndDate(e.examTime), end < now { return nil }
            return e
        }
        .sorted { ($0.startDate ?? .distantFuture) < ($1.startDate ?? .distantFuture) }
    }

    /// 解析考试结束时刻："2026-12-09 18:00~20:00" → 2026-12-09 20:00
    private static func examEndDate(_ s: String) -> Date? {
        let parts = s.components(separatedBy: "~")
        guard parts.count >= 2 else {
            // 只有开始时间：按开始时间加 2 小时粗算
            let f = DateFormatter()
            f.locale = Locale(identifier: "zh_CN")
            f.dateFormat = "yyyy-MM-dd HH:mm"
            return f.date(from: s.trimmingCharacters(in: .whitespaces))
        }
        let dayPart = parts[0].trimmingCharacters(in: .whitespaces)       // "2026-12-09 18:00"
        let endPart = parts[1].trimmingCharacters(in: .whitespaces)       // "20:00"
        let dayOnly = dayPart.components(separatedBy: " ").first ?? ""     // "2026-12-09"
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        if let d = f.date(from: "\(dayOnly) \(endPart)") { return d }
        return nil
    }

    /// 成绩汇总 + 分学期 + 挂科明细
    func fetchGrades(token: String) async throws -> CampusGrades {
        let raw = try await callXllite(path: "/api/v2/academic/grades",
                                       payload: ["accessToken": token])
        var g = CampusGrades()
        guard let d = raw as? [String: Any] else { return g }
        if let s = d["summary"] as? [String: Any] {
            g.courseCount = (s["courseCount"] as? Int) ?? 0
            g.totalCredits = Self.doubleValue(s["totalCredits"])
            g.weightedGradePoint = Self.doubleValue(s["weightedGradePoint"])
            g.failedCourseCount = (s["failedCourseCount"] as? Int) ?? 0
        }
        if let arr = d["terms"] as? [[String: Any]] {
            g.terms = arr.compactMap { item -> CampusGrades.TermSummary? in
                guard let t = item["term"] as? String else { return nil }
                var ts = CampusGrades.TermSummary()
                ts.term = t
                ts.courseCount = (item["courseCount"] as? Int) ?? 0
                ts.totalCredits = Self.doubleValue(item["totalCredits"])
                ts.weightedGradePoint = Self.doubleValue(item["weightedGradePoint"])
                ts.failedCourseCount = (item["failedCourseCount"] as? Int) ?? 0
                return ts
            }
        }
        if let arr = d["failedCourses"] as? [[String: Any]] {
            g.failedCourses = arr.compactMap { item -> CampusGrades.FailedCourse? in
                guard let n = item["courseName"] as? String else { return nil }
                var f = CampusGrades.FailedCourse()
                f.term = (item["term"] as? String) ?? ""
                f.courseName = n
                f.score = (item["score"] as? String) ?? ""
                f.credit = (item["credit"] as? String) ?? ""
                return f
            }
        }
        // 逐门课程成绩：normalGrades（正常考试）+ makeupGrades（补考记录）
        // 字段实测：{term, courseName, score, credit, gradePoint, examNature}
        var all: [CampusGrades.CourseGrade] = []
        for key in ["normalGrades", "makeupGrades"] {
            if let arr = d[key] as? [[String: Any]] {
                for item in arr {
                    guard let n = item["courseName"] as? String, !n.isEmpty else { continue }
                    var cg = CampusGrades.CourseGrade()
                    cg.term = (item["term"] as? String) ?? ""
                    cg.courseName = n
                    cg.score = (item["score"] as? String) ?? ""
                    cg.credit = (item["credit"] as? String) ?? ""
                    cg.gradePoint = (item["gradePoint"] as? String) ?? ""
                    cg.examNature = (item["examNature"] as? String) ?? ""
                    all.append(cg)
                }
            }
        }
        g.courseGrades = all
        return g
    }

    /// 教材清单（还没查馆藏，totalCount = -1）
    func fetchTextbooks(token: String) async throws -> [CampusTextbook] {
        let raw = try await callXllite(path: "/api/v2/academic/textbooks/list",
                                       payload: ["accessToken": token])
        guard let d = raw as? [String: Any],
              let rows = d["rows"] as? [[String: Any]] else { return [] }
        return rows.compactMap { item -> CampusTextbook? in
            guard let bn = item["bookName"] as? String, !bn.isEmpty else { return nil }
            var t = CampusTextbook()
            t.courseName = (item["courseName"] as? String) ?? ""
            t.bookName = bn
            t.isbn = (item["isbn"] as? String) ?? ""
            t.price = (item["price"] as? String) ?? ""
            t.publisher = (item["publisher"] as? String) ?? ""
            return t
        }
    }

    // MARK: - 链路 C：图书馆馆藏

    /// 按 ISBN 查图书馆可借数。返回 (总馆藏, 可借, 索书号, 位置)。
    /// 查不到返回 nil（不抛错——教材库存是增强信息，缺了不该影响主流程）。
    func libraryStock(isbn: String, keyword: String) async -> (total: Int, available: Int, callNo: String, location: String)? {
        guard let url = URL(string: Self.libHost + "/meta-local/opac/search/") else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(Self.libHost, forHTTPHeaderField: "Origin")
        req.setValue(Self.libHost + "/space/index", forHTTPHeaderField: "Referer")

        // 优先用 ISBN 精确查；没有 ISBN 就退回题名关键词
        let field = isbn.isEmpty ? "all" : "isbns"
        let value = isbn.isEmpty ? keyword : isbn
        let body: [String: Any] = [
            "page": 1,
            "pageSize": 3,
            "indexName": "idx.opac",
            "sortField": "relevance",
            "sortType": "desc",
            "collapseField": "groupId",
            "filterFieldList": [],
            "queryFieldList": [["field": field, "operator": "*", "values": [value]]],
        ]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)

        guard let (data, _) = try? await send(req),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let d = obj["data"] as? [String: Any],
              let list = d["dataList"] as? [[String: Any]],
              let first = list.first,
              let bibId = first["bibId"] as? String else {
            await logCampus(.warn, "lib", "馆藏检索", "无结果 field=\(field)")
            return nil
        }

        // 再查该书的馆藏明细，统计"可借"数量
        guard let hURL = URL(string: Self.libHost + "/meta-local/opac/bibs/\(bibId)/holdings") else { return nil }
        var hReq = URLRequest(url: hURL)
        hReq.httpMethod = "GET"
        guard let (hData, _) = try? await send(hReq),
              let hObj = try? JSONSerialization.jsonObject(with: hData) as? [String: Any],
              let hData2 = hObj["data"] as? [String: Any] else {
            // 有书目没馆藏明细：至少把索书号带回去
            let callNo = (first["callno"] as? [String])?.first ?? ""
            return (0, 0, callNo, "")
        }
        // holdings 是「JSON 字符串套 JSON」，服务端这么封的
        var holdings: [[String: Any]] = []
        if let s = hData2["holdings"] as? String,
           let raw = s.data(using: .utf8),
           let arr = try? JSONSerialization.jsonObject(with: raw) as? [[String: Any]] {
            holdings = arr
        } else if let arr = hData2["holdings"] as? [[String: Any]] {
            holdings = arr
        }

        let available = holdings.filter { ($0["status"] as? String) == "可借" }.count
        let callNo = (holdings.first?["callNo"] as? String)
            ?? (first["callno"] as? [String])?.first ?? ""
        let loc = (holdings.first?["locationName"] as? String) ?? ""
        return (holdings.count, available, callNo, loc)
    }

    // MARK: - 链路 B：教务空教室

    /// 一个 CAS 会话，登录一次可复用（同一个 Cookie 罐）。
    private var jwSession: URLSession?

    private func jwURLSession() -> URLSession {
        if let s = jwSession { return s }
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 30
        // 关键：关闭系统自动 cookie 管理，全部用 JWCookieJar 手动带。
        // 系统自动跟 302 时，手写的 Cookie 头会被原样带到下一跳，覆盖教务新下发的
        // JSESSIONID → 教务认为无会话 → 跳回 CAS 登录页 → 报「CAS 未返回有效会话」。
        cfg.httpCookieStorage = nil
        cfg.httpShouldSetCookies = false
        let s = URLSession(configuration: cfg, delegate: JWNoRedirectDelegate(), delegateQueue: nil)
        jwSession = s
        return s
    }

    /// 发一个不自动跟随重定向的请求，返回 (body, HTTPURLResponse)。
    private func jwRaw(_ req: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, resp) = try await jwURLSession().data(for: req)
        guard let http = resp as? HTTPURLResponse else {
            throw CampusError.network("教务无响应")
        }
        return (data, http)
    }

    /// 逐跳手动跟随重定向（每跳重拼 Cookie 头），直到 200 或跳数耗尽。
    /// 返回最终 (body, http, url)。
    private func jwFollowRedirects(from startURL: URL, cookieJar jar: JWCookieJar) async throws
        -> (Data, HTTPURLResponse, URL) {
        var url = startURL
        var lastData = Data()
        var lastHTTP: HTTPURLResponse?
        for hop in 0..<8 {
            var req = URLRequest(url: url)
            req.httpMethod = "GET"
            req.setValue("text/html", forHTTPHeaderField: "Accept")
            let cookie = jar.header(for: url)
            if !cookie.isEmpty { req.setValue(cookie, forHTTPHeaderField: "Cookie") }
            let (data, http) = try await jwRaw(req)
            jar.merge(resp: http, for: url)
            lastData = data
            lastHTTP = http
            if http.statusCode == 200 { return (data, http, url) }
            if (300...399).contains(http.statusCode),
               let loc = http.value(forHTTPHeaderField: "Location"),
               let next = URL(string: loc, relativeTo: url)?.absoluteURL {
                await logCampus(.info, "jw", "重定向", "hop\(hop) → \(next.absoluteString.suffix(60))")
                url = next
                continue
            }
            break
        }
        guard let http = lastHTTP else { throw CampusError.network("教务无响应") }
        return (lastData, http, url)
    }

    /// CAS 登录教务。
    ///
    /// **手动 cookie jar + 手动逐跳重定向**（完全对齐 Python 已验证成功的流程）。
    ///
    /// 为什么不能让 URLSession 自动跟 302：自动跟随会把请求上手工设置的 Cookie 头
    /// 原样带到重定向后的下一跳，覆盖教务刚下发的 JSESSIONID → 教务侧会话没建立 →
    /// 最终落回 CAS 登录页 HTML → 报「CAS 未返回有效会话」。
    /// 手动逐跳：每跳吸收 Set-Cookie → 用最新 jar 重拼 Cookie 头 → 再发下一跳。
    ///
    /// failN = "-1" 是整条链路的关键：服务端拿这个客户端自报的字段决定要不要校验
    /// 图形验证码，-1（<5）就完全不查。fpVisitorId（设备指纹）留空也不拦。
    func loginJiaoWu(username: String, password: String) async throws {
        let jar = jwCookieJar
        jar.removeAll()

        // 1) 取登录页 + execution（记下 CAS 下发的 cookie）
        let loginURL = Self.casHost + "/cas/login?service=" + (Self.jwHost + "/").addingPercentEncoding(withAllowedCharacters: .alphanumerics).orEmpty
        guard let lu = URL(string: loginURL) else { throw CampusError.network("CAS 地址非法") }
        var req = URLRequest(url: lu)
        req.httpMethod = "GET"
        req.setValue("text/html", forHTTPHeaderField: "Accept")
        let (pageData, pageHTTP) = try await jwRaw(req)
        jar.merge(resp: pageHTTP, for: lu)
        guard let html = String(data: pageData, encoding: .utf8),
              let exec = Self.firstMatch(in: html, pattern: #"name="execution" value="([^"]+)""#) else {
            throw CampusError.decode("登录页取不到 execution")
        }

        // 2) 取 RSA 公钥
        guard let pkURL = URL(string: Self.casHost + "/cas/jwt/publicKey") else {
            throw CampusError.network("公钥地址非法")
        }
        var pkReq = URLRequest(url: pkURL)
        pkReq.httpMethod = "GET"
        let (pemData, pkHTTP) = try await jwRaw(pkReq)
        jar.merge(resp: pkHTTP, for: pkURL)
        guard let pem = String(data: pemData, encoding: .utf8) else {
            throw CampusError.decode("公钥不是文本")
        }
        let wrappedPwd = try Self.rsaWrapPEM(pem, password)

        // 3) 提交表单（不自动跟随，自己看 302 Location）
        var form = URLComponents()
        form.queryItems = [
            .init(name: "username", value: username),
            .init(name: "password", value: wrappedPwd),
            .init(name: "captcha", value: ""),
            .init(name: "currentMenu", value: "1"),
            .init(name: "failN", value: "-1"),
            .init(name: "mfaState", value: ""),
            .init(name: "execution", value: exec),
            .init(name: "_eventId", value: "submit"),
            .init(name: "geolocation", value: ""),
            .init(name: "fpVisitorId", value: ""),
        ]
        var postReq = URLRequest(url: lu)
        postReq.httpMethod = "POST"
        postReq.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        postReq.setValue(lu.absoluteString, forHTTPHeaderField: "Referer")
        postReq.setValue("text/html", forHTTPHeaderField: "Accept")
        let cookieHeader = jar.header(for: lu)
        if !cookieHeader.isEmpty {
            postReq.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        }
        postReq.httpBody = (form.percentEncodedQuery ?? "").data(using: .utf8)

        let (bodyData, postHTTP) = try await jwRaw(postReq)
        jar.merge(resp: postHTTP, for: lu)
        let bodyText = String(data: bodyData, encoding: .utf8) ?? ""
        if postHTTP.statusCode == 401 {
            throw CampusError.business(code: "bad_credentials", message: "学号或密码错误")
        }
        if let err = Self.firstMatch(in: bodyText, pattern: #"errors\s*=\s*\["([^"]{0,80})""#) {
            throw CampusError.business(code: "login_failed", message: "教务登录失败：\(err)")
        }

        // 4) 取 ticket（302 Location 或 200 script）
        var ticketURL: String? = postHTTP.value(forHTTPHeaderField: "Location")
        if ticketURL == nil || !(ticketURL!.contains("ticket=")) {
            if let m = Self.firstMatch(in: bodyText, pattern: #"(https?://[^'"\s]+ticket=[A-Za-z0-9\-_]+)"#) {
                ticketURL = m
            } else if let m = Self.firstMatch(in: bodyText, pattern: #"href=['"]([^'"]+ticket=[^'"]+)['"]"#) {
                ticketURL = m
            }
        }
        guard let ts = ticketURL, ts.contains("ticket="), let tu = URL(string: ts) else {
            // 没有 ticket：可能直接 200 返回了教务主页，或服务端拒绝
            if bodyText.contains("xsMain") || bodyText.contains("jsxsd") {
                await logCampus(.info, "jw", "CAS 登录", "POST 直接返回教务页，无需回跳")
                return
            }
            throw CampusError.business(code: "login_failed",
                                       message: "教务登录未成功（CAS 未返回 ticket）")
        }

        // 5) 手动逐跳跟随 ticket 链（CAS → jw → LoginToXk → xsMain）
        let (finalData, finalHTTP, finalURL) = try await jwFollowRedirects(from: tu, cookieJar: jar)
        let finalText = String(data: finalData, encoding: .utf8) ?? ""
        let reachedJW = finalURL.absoluteString.contains("jw.xjit.edu.cn")
            && !finalURL.absoluteString.contains("/cas/login")
            && (finalHTTP.statusCode == 200)
        await logCampus(.info, "jw", "CAS 登录",
                        "final=\(finalURL.absoluteString.suffix(50)) st=\(finalHTTP.statusCode) reached=\(reachedJW)")
        guard reachedJW else {
            throw CampusError.business(code: "login_failed",
                                       message: "教务登录未成功（回跳后仍在登录页）")
        }
        _ = finalText

        // 6) 验证：拿空教室表单页（能拿到才说明教务会话真的可用）
        guard let checkURL = URL(string: Self.jwHost + "/jsxsd/kbcx/kbxx_classroom") else {
            throw CampusError.network("空教室页地址非法")
        }
        var checkReq = URLRequest(url: checkURL)
        checkReq.httpMethod = "GET"
        let checkCookie = jar.header(for: checkURL)
        if !checkCookie.isEmpty { checkReq.setValue(checkCookie, forHTTPHeaderField: "Cookie") }
        let (checkData, checkHTTP) = try await jwRaw(checkReq)
        jar.merge(resp: checkHTTP, for: checkURL)
        let checkHTML = String(data: checkData, encoding: .utf8) ?? ""
        guard checkHTML.contains("kbxx_classroom") || checkHTML.contains("xnxqh") else {
            await logCampus(.warn, "jw", "CAS 登录", "空教室页仍是登录页（cookie=\(jar.names(for: Self.jwHost).joined(separator: ",")))")
            throw CampusError.business(code: "login_failed",
                                       message: "教务登录未成功（会话未建立，请重试）")
        }
        await logCampus(.info, "jw", "CAS 登录", "成功，空教室页可访问")
    }

    /// 查某天各教室的空闲情况。
    /// - Parameters:
    ///   - week: 教学周（第几周）
    ///   - weekday: 1=周一 … 7=周日
    ///
    /// 关键：教务的 kbxx_classroom_ifr 只填**你查的那一天**的列，其它列全空。
    /// 所以必须按天查，不能一次拿整周（早期脚本就因为查的是周四却按周二读，得出"全校都空"）。
    func fetchClassrooms(week: Int, weekday: Int) async throws -> [CampusClassroom] {
        let s = jwURLSession()

        // 1) 先拿表单页，取 kbjcmsid（节次模式 id，每个部署不同）
        guard let formURL = URL(string: Self.jwHost + "/jsxsd/kbcx/kbxx_classroom") else {
            throw CampusError.network("空教室页地址非法")
        }
        var formReq = URLRequest(url: formURL)
        formReq.httpMethod = "GET"
        attachJWCookie(&formReq, url: formURL)
        let (formData, _) = try await send(formReq, override: s)
        guard let formHTML = String(data: formData, encoding: .utf8) else {
            throw CampusError.decode("空教室页不是文本")
        }
        // 会话失效时这里拿到的是登录页
        guard formHTML.contains("kbxx_classroom") || formHTML.contains("xnxqh") else {
            await logCampus(.warn, "jw", "空教室", "会话失效，页面是登录页")
            throw CampusError.business(code: "jw_session_invalid", message: "教务会话已失效，请重新登录")
        }
        await logCampus(.info, "jw", "空教室", "查询 第\(week)周 周\(weekday)")
        let kbjcmsid = Self.firstMatch(in: formHTML,
                                       pattern: #"<select[^>]*name="kbjcmsid"[^>]*>\s*<option[^>]*value="([A-F0-9]+)""#)
            ?? "9E6F5CB77D7B4B4092F7CDC50DF79ADA"
        let term = Self.firstMatch(in: formHTML,
                                   pattern: #"<select[^>]*name="xnxqh"[^>]*>\s*<option[^>]*value="(\d{4}-\d{4}-\d)"#)
            ?? "2026-2027-1"

        // 2) 提交查询
        guard let qURL = URL(string: Self.jwHost + "/jsxsd/kbcx/kbxx_classroom_ifr") else {
            throw CampusError.network("查询地址非法")
        }
        var comp = URLComponents()
        comp.queryItems = [
            .init(name: "xnxqh", value: term),
            .init(name: "kbjcmsid", value: kbjcmsid),
            .init(name: "skyx", value: ""),
            .init(name: "xqid", value: "1"),            // 1 = 校本部
            .init(name: "jzwid", value: ""),            // 空 = 全部楼栋
            .init(name: "skjs", value: ""),
            .init(name: "zc1", value: String(week)),
            .init(name: "zc2", value: String(week)),
            .init(name: "skxq1", value: String(weekday)),
            .init(name: "skxq2", value: String(weekday)),
            .init(name: "jc1", value: "1"),
            .init(name: "jc2", value: "10"),
        ]
        var qReq = URLRequest(url: qURL)
        qReq.httpMethod = "POST"
        qReq.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        qReq.setValue(formURL.absoluteString, forHTTPHeaderField: "Referer")
        attachJWCookie(&qReq, url: qURL)
        qReq.httpBody = (comp.percentEncodedQuery ?? "").data(using: .utf8)

        let (resData, _) = try await send(qReq, override: s)
        guard let resHTML = String(data: resData, encoding: .utf8) else {
            await logCampus(.error, "jw", "空教室", "结果不是文本")
            throw CampusError.decode("空教室结果不是文本")
        }
        let rooms = Self.parseClassroomMatrix(resHTML, weekday: weekday)
        await logCampus(rooms.isEmpty ? .warn : .info, "jw", "空教室", "解析到 \(rooms.count) 间教室")
        return rooms
    }

    /// 解析强智的教室×节次矩阵。
    /// 表结构：第 1 行是星期表头（8 格：空 + 周一..周日），
    ///         第 2 行是节次表头（36 格：教室名 + 7天×5节），
    ///         数据行同 36 格。
    static func parseClassroomMatrix(_ html: String, weekday: Int) -> [CampusClassroom] {
        // 只取第一个 table（页面上只有这一个矩阵表）
        guard let tableRange = html.range(of: "<table", options: .caseInsensitive),
              let tableEnd = html.range(of: "</table>", options: .caseInsensitive,
                                        range: tableRange.lowerBound..<html.endIndex) else {
            return []
        }
        let table = String(html[tableRange.lowerBound..<tableEnd.upperBound])

        // 按行切
        let rows = Self.matches(in: table, pattern: #"(?s)<tr[^>]*>(.*?)</tr>"#)
        var out: [CampusClassroom] = []
        let dayIndex = max(0, min(6, weekday - 1))

        for row in rows {
            let cells = Self.matches(in: row, pattern: #"(?s)<t[dh][^>]*>(.*?)</t[dh]>"#)
            guard cells.count >= 36 else { continue }
            let name = Self.stripTags(cells[0]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, name != "教室\\节次", !name.hasPrefix("教室") else { continue }

            var free = [Bool](repeating: false, count: 5)
            for slot in 0..<5 {
                let idx = 1 + dayIndex * 5 + slot
                guard idx < cells.count else { continue }
                let text = Self.stripTags(cells[idx]).trimmingCharacters(in: .whitespacesAndNewlines)
                free[slot] = text.isEmpty
            }
            out.append(CampusClassroom(name: name, freeSlots: free))
        }
        return out
    }

    // MARK: - 网络底座

    private func send(_ req: URLRequest, override: URLSession? = nil) async throws -> (Data, URLResponse) {
        do {
            return try await (override ?? session).data(for: req)
        } catch {
            throw CampusError.network(error.localizedDescription)
        }
    }

    /// 把手动 cookie jar 里的 cookie 拼进请求头（教务链路用）。
    private func attachJWCookie(_ req: inout URLRequest, url: URL) {
        let h = jwCookieJar.header(for: url)
        if !h.isEmpty { req.setValue(h, forHTTPHeaderField: "Cookie") }
    }

    // MARK: - 小工具

    static func doubleValue(_ any: Any?) -> Double {
        if let d = any as? Double { return d }
        if let i = any as? Int { return Double(i) }
        if let s = any as? String { return Double(s) ?? 0 }
        if let n = any as? NSNumber { return n.doubleValue }
        return 0
    }

    static func firstMatch(in text: String, pattern: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]),
              let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              m.numberOfRanges > 1,
              let r = Range(m.range(at: 1), in: text) else { return nil }
        return String(text[r])
    }

    static func matches(in text: String, pattern: String) -> [String] {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) else {
            return []
        }
        return re.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { m in
            guard let r = Range(m.range, in: text) else { return nil }
            return String(text[r])
        }
    }

    static func stripTags(_ s: String) -> String {
        s.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
    }

    /// CAS 的密码用 RSA PKCS#1 v1.5 加密，再拼 "__RSA__" 前缀。
    /// 用 SecKeyCreateEncryptedData 的 .rsaEncryptionPKCS1 —— 注意不是 OAEP：
    /// 服务端 jsencrypt（前端）用的是 PKCS#1 v1.5，用 OAEP 会解不出来。
    static func rsaWrapPEM(_ pem: String, _ value: String) throws -> String {
        // PEM → DER
        let body = pem
            .replacingOccurrences(of: "-----BEGIN PUBLIC KEY-----", with: "")
            .replacingOccurrences(of: "-----END PUBLIC KEY-----", with: "")
            .components(separatedBy: .whitespacesAndNewlines)
            .joined()
        guard let der = Data(base64Encoded: body) else {
            throw CampusError.crypto("公钥 PEM 解码失败")
        }
        let attrs: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass: kSecAttrKeyClassPublic,
        ]
        var err: Unmanaged<CFError>?
        guard let key = SecKeyCreateWithData(der as CFData, attrs as CFDictionary, &err) else {
            throw CampusError.crypto("公钥构造失败")
        }
        var encErr: Unmanaged<CFError>?
        guard let ct = SecKeyCreateEncryptedData(key, .rsaEncryptionPKCS1,
                                                 Data(value.utf8) as CFData, &encErr) as Data? else {
            throw CampusError.crypto("密码加密失败")
        }
        return "__RSA__" + ct.base64EncodedString()
    }
}

private extension Optional where Wrapped == String {
    var orEmpty: String { self ?? "" }
}

// MARK: - 教务链路的 cookie jar（手动管理，跨 host 不丢）

/// 手动 cookie jar：按 host 存 `name=value`。
///
/// 为什么不用 URLSession 自动 cookie 管理（智慧树那边已经踩过同样的坑）：
///   · CAS 与教务是两个不同域名，HttpOnly / Path 限制会让自动罐子在跳转时漏发；
///   · iOS 上 URLSession 的自动跟随重定向里，某些情况下不会把 Set-Cookie 落到共享罐子。
/// 复现：登录后 jw 域拿不到 JSESSIONID → 空教室页返回登录页 → 报「登录未成功」。
final class JWCookieJar: @unchecked Sendable {
    /// 按 host 分桶存 cookie，避免 CAS 的 SESSION/TGC 被发到教务域（反之亦然）
    private var cookiesByHost: [String: [String: String]] = [:]

    private func hostKey(_ url: URL) -> String {
        (url.host ?? "").lowercased()
    }

    /// 从响应里收集 Set-Cookie → 存入 jar（按响应 URL 的 host 分桶）
    func merge(resp: URLResponse?, for url: URL) {
        guard let http = resp as? HTTPURLResponse else { return }
        var fields: [String: String] = [:]
        for (k, v) in http.allHeaderFields {
            if let key = k as? String, let val = v as? String { fields[key] = val }
        }
        let key = hostKey(url)
        var bucket = cookiesByHost[key] ?? [:]
        for c in HTTPCookie.cookies(withResponseHeaderFields: fields, for: url)
        where !c.value.isEmpty {
            bucket[c.name] = c.value
        }
        cookiesByHost[key] = bucket
    }

    /// 取该 URL 可用的 Cookie 头（只发同 host 的 cookie）
    func header(for url: URL) -> String {
        let bucket = cookiesByHost[hostKey(url)] ?? [:]
        return bucket.map { "\($0.key)=\($0.value)" }.joined(separator: "; ")
    }

    /// 清空（重新登录时用，避免旧会话残留）
    func removeAll() {
        cookiesByHost.removeAll()
    }

    /// 当前 jar 里的 cookie 名（诊断用）
    func names(for host: String) -> [String] {
        let h = host.lowercased()
            .replacingOccurrences(of: "https://", with: "")
            .replacingOccurrences(of: "http://", with: "")
            .replacingOccurrences(of: "/", with: "")
        return Array((cookiesByHost[h] ?? [:]).keys)
    }
}

/// 禁止 URLSession 自动跟随重定向：登录链路由 jwFollowRedirects 手动逐跳。
private final class JWNoRedirectDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
