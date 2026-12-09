// MARK: - 菜鸟驿站包裹同步（走淘宝登录态 + MTOP）
//
// 这是「所有平台快递集中到一处」的主干：淘宝/天猫以及相当一部分拼多多、抖音订单
// 最终都会进菜鸟驿站，一个 queryPdsPackageDataList 就能覆盖大部分待取件。
//
// 设计取舍：**不写死字段名别名表，改用「键名特征 + 值格式」双条件识别**。
// 原因很实在：这类私有接口每改一版就换一层壳（pickupCode → takeCode → codeText），
// 靠死表维护是无底洞。按特征识别的话，只要语义没变，换壳也能认出来。
// 代价是可能误取（比如把 stationCode 当取件码），所以每个字段都配了格式校验。
import Foundation

/// 单条菜鸟包裹（已归一化）
struct CainiaoPackage {
    var code: String = ""
    var mailNo: String = ""
    var station: String = ""
    var company: String = ""
    var title: String = ""
    var statusText: String = ""
    var arrivedAt: Date?
    /// 原始键名（首次同步 0 条时回显给用户，用来判断是不是接口改版了）
    var rawKeys: [String] = []

    /// 有取件码才有"去取件"的意义；只有单号的是在途
    var hasCode: Bool { !code.isEmpty }
}

struct CainiaoSyncResult {
    var fetched: Int = 0
    var added: Int = 0
    var updated: Int = 0
    /// 有单号但没取件码的条数（在途件，不新建记录，只补已有）
    var transitOnly: Int = 0
    /// 一条都没解析出来时，把首条的键名带回来做诊断
    var sampleKeys: [String] = []

    var summary: String {
        if fetched == 0 { return "菜鸟没有返回包裹" }
        if added == 0 && updated == 0 && !sampleKeys.isEmpty {
            return "菜鸟返回 \(fetched) 条但一条都没认出来（字段：\(sampleKeys.prefix(8).joined(separator: ","))）"
        }
        var bits: [String] = []
        if added > 0 { bits.append("新增 \(added)") }
        if updated > 0 { bits.append("更新 \(updated)") }
        if transitOnly > 0 { bits.append("在途 \(transitOnly)") }
        if bits.isEmpty { bits.append("没有变化") }
        return "菜鸟 " + bits.joined(separator: " · ")
    }
}

enum CainiaoSync {

    private static let listAPI = "mtop.cainiao.lpc.packageservice.queryPdsPackageDataList"
    private static let pageSize = 50

    // MARK: - 拉取
    /// 拉取驿站包裹。pages 默认 2 页（100 条），对个人用户足够；
    /// 拉太多没意义——已取的历史件不该灌进待取列表。
    static func fetch(pages: Int = 2) async throws -> [CainiaoPackage] {
        var all: [CainiaoPackage] = []
        for page in 1...max(1, pages) {
            let json = try await TaobaoMTop.call(api: listAPI, data: [
                "pageSize": pageSize,
                "currentPage": page,
                // 这两个参数的语义没公开文档，值是实测能拿到"带取件码 + 带动态信息"的组合
                "needTemporality": false,
                "needDynInfo": true,
            ])
            let payload = TaobaoMTop.payload(json) ?? json
            let rows = findPackageArray(in: payload, depth: 0) ?? []
            if rows.isEmpty { break }
            for row in rows {
                all.append(parse(row))
            }
            if rows.count < pageSize { break }
        }
        return all
    }

    // MARK: - 同步进 DataManager
    @MainActor
    static func sync(into dm: DataManager, pages: Int = 2) async -> CainiaoSyncResult {
        var result = CainiaoSyncResult()
        do {
            let packages = try await fetch(pages: pages)
            result.fetched = packages.count
            result.sampleKeys = packages.first?.rawKeys ?? []
            guard !packages.isEmpty else { return result }

            var incoming: [ParcelItem] = []
            for p in packages {
                if !p.hasCode && p.mailNo.isEmpty {
                    // 既没码也没单号 —— 这条数据对用户毫无价值
                    continue
                }
                if !p.hasCode { result.transitOnly += 1 }
                var item = ParcelItem(code: p.code,
                                      station: p.station,
                                      note: nil,
                                      trackingNumber: p.mailNo.isEmpty ? nil : p.mailNo)
                item.company = p.company.isEmpty ? nil : p.company
                item.title = p.title.isEmpty ? nil : p.title
                item.statusText = p.statusText.isEmpty ? nil : p.statusText
                item.statusKind = p.hasCode ? "awaiting" : "transit"
                item.source = "cainiao"
                item.arrivedAt = p.arrivedAt
                incoming.append(item)
            }

            let (added, updated) = dm.mergeSyncedParcels(incoming)
            result.added = added
            result.updated = updated
            return result
        } catch {
            return CainiaoSyncResult(fetched: 0, added: 0, updated: 0, transitOnly: 0,
                                     sampleKeys: ["错误：\(error.localizedDescription)"])
        }
    }

    // MARK: - 响应结构定位
    /// 递归找「最像包裹列表」的字典数组。
    /// 判据不是键名（每版都换），而是**元素内容**：某个元素里能解析出取件码或单号。
    private static func findPackageArray(in node: Any?, depth: Int) -> [[String: Any]]? {
        guard depth <= 5, let node else { return nil }

        if let dict = node as? [String: Any] {
            // 先看直接子层有没有"元素里有取件码/单号"的数组
            var best: [[String: Any]]?
            var bestScore = 0
            for (_, v) in dict {
                if let arr = v as? [[String: Any]], !arr.isEmpty {
                    let score = arr.prefix(3).reduce(0) { acc, row in
                        acc + ((codeField(row) != nil ? 2 : 0) + (mailField(row) != nil ? 1 : 0))
                    }
                    if score > bestScore { best = arr; bestScore = score }
                }
                if let found = findPackageArray(in: v, depth: depth + 1) {
                    let score = found.prefix(3).reduce(0) { acc, row in
                        acc + ((codeField(row) != nil ? 2 : 0) + (mailField(row) != nil ? 1 : 0))
                    }
                    if score > bestScore { best = found; bestScore = score }
                }
            }
            // 至少要有取件码或单号才认，否则宁可返回 nil 让上层报"没找到列表"
            return bestScore > 0 ? best : nil
        }

        if let arr = node as? [Any] {
            for v in arr {
                if let found = findPackageArray(in: v, depth: depth + 1) { return found }
            }
        }
        return nil
    }

    // MARK: - 单条解析
    static func parse(_ row: [String: Any]) -> CainiaoPackage {
        // 接口有两种返回形态：字段平铺在一条记录上，或包一层 packageInfo/packageData。
        // 先压平再识别，否则嵌套那一版整条解不出来。
        let flat = flatten(row, depth: 0)
        var p = CainiaoPackage()
        p.rawKeys = flat.keys.sorted()
        p.code = codeField(flat) ?? ""
        p.mailNo = mailField(flat) ?? ""
        p.station = stationField(flat) ?? ""
        p.company = companyField(flat) ?? ""
        p.title = titleField(flat) ?? ""
        p.statusText = statusField(flat) ?? ""
        p.arrivedAt = arrivedField(flat)
        return p
    }

    /// 把嵌套字典的键提到同一层（最多 3 层，防环）。
    /// 冲突时保留外层：外层通常是"这条记录自己的字段"，内层是关联对象。
    private static func flatten(_ row: [String: Any], depth: Int) -> [String: Any] {
        guard depth < 3 else { return row }
        var out = row
        for (_, value) in row {
            guard let dict = value as? [String: Any] else { continue }
            let inner = flatten(dict, depth: depth + 1)
            for (k, v) in inner where out[k] == nil {
                out[k] = v
            }
        }
        return out
    }

    /// 取件码：键名里含 code/pick/take/receive，且值长得像驿站取件码
    /// （三段式 1-2-0913，或字母前缀 K-2-6355；纯数字 4~8 位也接受，部分驿站就是纯数字）
    private static func codeField(_ row: [String: Any]) -> String? {
        for key in row.keys.sorted() {
            let k = key.lowercased()
            let value = row[key]
            // 排除单号/驿站编号这类"看着像 code 其实不是"的键
            if k.contains("mail") || k.contains("waybill") || k.contains("bill") { continue }
            if k.contains("station") || k.contains("point") { continue }
            guard k.contains("code") || k.contains("pick") || k.contains("take") || k.contains("receive") else { continue }
            guard let s = stringValue(value) else { continue }
            if isPickupCode(s) { return s }
        }
        return nil
    }

    /// 运单号：键名含 mail/waybill/bill/express/nu，值是 8~24 位字母数字（含常见前缀）
    private static func mailField(_ row: [String: Any]) -> String? {
        for key in row.keys.sorted() {
            let k = key.lowercased()
            let value = row[key]
            guard k.contains("mail") || k.contains("waybill") || k.contains("bill")
                    || k.contains("express") || k == "nu" || k.contains("tracking") else { continue }
            guard let s = stringValue(value) else { continue }
            if isMailNo(s) { return s }
        }
        return nil
    }

    /// 驿站名：优先取嵌套字典里的 name/pointName，其次本层的字符串
    private static func stationField(_ row: [String: Any]) -> String? {
        for key in row.keys.sorted() {
            let k = key.lowercased()
            let value = row[key]
            guard k.contains("station") || k.contains("point") || k.contains("pickup") else { continue }
            if let dict = value as? [String: Any] {
                for inner in ["pointName", "stationName", "name", "point_name", "station_name"] {
                    if let s = stringValue(dict[inner]), isStationName(s) { return s }
                }
            }
            if let s = stringValue(value), isStationName(s) { return s }
        }
        // 兜底：全层扫一遍，找含"驿站/快递柜/超市/服务点"的短字符串。
        // 同样按 key 排序，避免同样的数据两次解析出不同驿站名
        for key in row.keys.sorted() {
            if let s = stringValue(row[key]), isStationName(s) { return s }
        }
        return nil
    }

    private static func companyField(_ row: [String: Any]) -> String? {
        let names = ["中通", "圆通", "申通", "韵达", "顺丰", "极兔", "百世", "邮政", "EMS", "京东", "德邦", "丰网", "菜鸟"]
        for key in row.keys.sorted() {
            let k = key.lowercased()
            let value = row[key]
            guard k.contains("company") || k.contains("cpname") || k.contains("cp_name")
                    || k.contains("logistics") || k.contains("express") else { continue }
            if let s = stringValue(value), names.contains(where: { s.contains($0) }) { return s }
        }
        return nil
    }

    private static func titleField(_ row: [String: Any]) -> String? {
        for key in row.keys.sorted() {
            let k = key.lowercased()
            let value = row[key]
            guard k.contains("title") || k.contains("product") || k.contains("itemname")
                    || k.contains("goods") || k.contains("desc") else { continue }
            if let s = stringValue(value), s.count >= 2, s.count <= 60 { return s }
        }
        return nil
    }

    private static func statusField(_ row: [String: Any]) -> String? {
        for key in row.keys.sorted() {
            let k = key.lowercased()
            let value = row[key]
            guard k.contains("status") || k.contains("state") else { continue }
            if let s = stringValue(value), s.count <= 20, !s.allSatisfy({ $0.isNumber }) { return s }
        }
        return nil
    }

    /// 到站时间：键名含 arrive/time，值要落在合理区间
    private static func arrivedField(_ row: [String: Any]) -> Date? {
        for key in row.keys.sorted() {
            let k = key.lowercased()
            let value = row[key]
            guard k.contains("arrive") || k.contains("time") || k.contains("date") else { continue }
            if let d = dateValue(value) { return d }
        }
        return nil
    }

    // MARK: - 格式校验
    /// 驿站取件码，四种真实形态：
    ///   10-1-0913（菜鸟纯数字） / K-2-6355（拼多多带字母前缀） / 12-1-8888 / 8888（纯数字短码）
    ///
    /// 第一段必须允许**纯字母**：K-2-6355 的第一段就是 "K"，不是"K2"。
    /// 用负向断言排掉 2024-12-01 这种日期——它的三段式结构与取件码完全一致。
    static func isPickupCode(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: .whitespaces)
        guard t.count >= 4, t.count <= 20 else { return false }
        let pattern = "^(?!(?:19|20)\\d{2}[-－—–]\\d{1,2}[-－—–]\\d{1,2}$)"
            + "[A-Za-z0-9]{1,4}[-－—–]\\d{1,4}[-－—–]\\d{1,6}$"
        if t.range(of: pattern, options: .regularExpression) != nil {
            return true
        }
        // 带字母前缀的两段式（K2-6355）。只认"字母+数字-数字"，
        // 纯数字两段式一律拒绝 —— 那是 2024-12 / 138-0000 这种日期和电话的形状。
        if t.range(of: "^[A-Za-z]{1,2}\\d{1,4}[-－—–]\\d{3,6}$", options: .regularExpression) != nil {
            return true
        }
        // 纯数字短码：4~8 位
        if t.allSatisfy({ $0.isNumber }), (4...8).contains(t.count) {
            if let n = Int(t) {
                // 4 位年份
                if (1900...2100).contains(n) { return false }
                // 8 位 YYYYMMDD（20241201）——订单号/日期会被误认成取件码
                if t.count == 8, looksLikeDate(t) { return false }
            }
            return true
        }
        return false
    }

    /// 8 位纯数字是否是 YYYYMMDD。只挡"像日期"的，不挡真实的 8 位取件码。
    private static func looksLikeDate(_ t: String) -> Bool {
        guard t.count == 8, t.allSatisfy({ $0.isNumber }) else { return false }
        guard let year = Int(t.prefix(4)),
              let month = Int(t.dropFirst(4).prefix(2)),
              let day = Int(t.suffix(2)) else { return false }
        return (2000...2100).contains(year) && (1...12).contains(month) && (1...31).contains(day)
    }

    /// 运单号：字母前缀 ≤4 位 + 8~24 位数字（SF1234567890 / YT8888888888 / 773123456789）
    static func isMailNo(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: .whitespaces).uppercased()
        guard t.count >= 8, t.count <= 26 else { return false }
        return t.range(of: "^[A-Z]{0,4}\\d{8,24}$", options: .regularExpression) != nil
    }

    private static func isStationName(_ s: String) -> Bool {
        guard s.count >= 2, s.count <= 30 else { return false }
        // 不能是纯数字（那是编号）、不能像单号
        if s.allSatisfy({ $0.isNumber || $0 == "-" }) { return false }
        if isMailNo(s) { return false }
        let hints = ["驿站", "快递柜", "超市", "服务点", "代收", "菜鸟", "丰巢", "妈妈", "兔喜", "小店", "门市", "便利店", "自提"]
        return hints.contains(where: { s.contains($0) })
    }

    private static func stringValue(_ v: Any?) -> String? {
        if let s = v as? String {
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty, t != "null", t != "0", t.lowercased() != "nil" else { return nil }
            return t
        }
        if let n = v as? NSNumber {
            let t = n.stringValue
            return (t == "0" || t.isEmpty) ? nil : t
        }
        return nil
    }

    private static func dateValue(_ v: Any?) -> Date? {
        if let n = v as? NSNumber { return dateFromEpoch(n.doubleValue) }
        guard let s = stringValue(v) else { return nil }
        if let d = Double(s) { return dateFromEpoch(d) }
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.timeZone = TimeZone(identifier: "Asia/Shanghai")
        for fmt in ["yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm", "yyyy-MM-dd",
                    "yyyy/MM/dd HH:mm:ss", "yyyy/MM/dd HH:mm", "yyyy/MM/dd"] {
            f.dateFormat = fmt
            if let d = f.date(from: s) { return d }
        }
        return nil
    }

    private static func dateFromEpoch(_ v: Double) -> Date? {
        guard v > 0 else { return nil }
        // 13 位是毫秒
        let seconds = v > 10_000_000_000 ? v / 1000 : v
        let d = Date(timeIntervalSince1970: seconds)
        // 落在 2014 年之后、明天之前才算有效时间（防止把版本号、状态码当时时间）
        guard d > Date(timeIntervalSince1970: 1_400_000_000),
              d < Date().addingTimeInterval(86_400) else { return nil }
        return d
    }
}
