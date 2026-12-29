import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

let BASE_URL = "https://myfood.tuqingyu.xyz"

struct APIError: LocalizedError {
    let message: String
    let statusCode: Int? // 非 nil 时供 isNetworkError 判定：5xx 属服务端故障，可离线兜底重试
    var errorDescription: String? { message }
    init(message: String, statusCode: Int? = nil) { self.message = message; self.statusCode = statusCode }
}

enum API {
    static var session = URLSession.shared
    static func imageUrl(_ path: String?) -> URL? {
        guard let p = path, !p.isEmpty else { return nil }
        if p.hasPrefix("offline:") { return OfflineStore.localImageURL(p) } // 离线待传原图
        if p.hasPrefix("http") { return URL(string: p) }
        return URL(string: p, relativeTo: URL(string: BASE_URL + "/")!)?.absoluteURL
    }

    static func request(_ path: String, method: String = "GET", body: [String: Any]? = nil) async throws -> [String: Any] {
        guard let url = URL(string: BASE_URL + path) else { throw APIError(message: "bad url") }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = 30
        if let b = body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: b)
        }
        if path != "/auth/send" && path != "/auth/verify" { OwnerSession.authorize(&req) }
        let (data, resp) = try await session.data(for: req)
        OwnerSession.check(req, response: resp)
        guard let http = resp as? HTTPURLResponse else { throw APIError(message: "网络错误") }
        let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard (200..<300).contains(http.statusCode) else {
            if path.hasPrefix("/auth/") {
                let message: String
                switch http.statusCode {
                case 429: message = "请求过于频繁，请在 \(obj?["retryAfter"] as? Int ?? 60) 秒后重试"
                case 400, 401: message = path == "/auth/send" ? "请确认机主手机号" : "验证码有误或已过期"
                default: message = "登录服务暂时不可用，请稍后重试"
                }
                throw APIError(message: message, statusCode: http.statusCode)
            }
            throw APIError(message: (obj?["error"] as? String) ?? "HTTP \(http.statusCode)", statusCode: http.statusCode)
        }
        guard let obj else { throw APIError(message: "服务器返回的数据格式无效") }
        return obj
    }

    // 上传图片（multipart/form-data），返回 ["path": ..., "metadata": ...]
    static func uploadImage(jpegData: Data) async throws -> [String: Any] {
        guard !jpegData.isEmpty else { throw APIError(message: "图片编码失败") }
        guard let url = URL(string: BASE_URL + "/api/upload") else { throw APIError(message: "bad url") }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 90
        let boundary = "myfood\(Int.random(in: 100000...999999))"
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        var body = Data()
        body.append("--\(boundary)\r\nContent-Disposition: form-data; name=\"image\"; filename=\"photo.jpg\"\r\nContent-Type: image/jpeg\r\n\r\n".data(using: .utf8)!)
        body.append(jpegData)
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)
        req.httpBody = body
        OwnerSession.authorize(&req)
        let (data, resp) = try await session.data(for: req)
        OwnerSession.check(req, response: resp)
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            let code = (resp as? HTTPURLResponse)?.statusCode
            let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            throw APIError(message: (obj?["error"] as? String) ?? "上传失败（HTTP \(code ?? 0)）", statusCode: code)
        }
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let path = obj["path"] as? String, !path.isEmpty else {
            throw APIError(message: "上传失败：服务器未返回图片路径")
        }
        return obj
    }

    // MARK: - 接口
    static func getConfig() async throws -> [String: Any] { try await request("/api/config") }
    // 远端最新发版(CI run 号),供设置页检查更新
    static func getLatestBuild() async throws -> Int {
        let result = try await request("/api/version")
        guard let build = result["build"] as? Int, build > 0 else { throw APIError(message: "版本信息无效") }
        return build
    }
    static func getFoods(page: Int, limit: Int, search: String = "", today: Bool = false) async throws -> [String: Any] {
        var query = URLComponents()
        query.queryItems = [URLQueryItem(name: "page", value: String(page)), URLQueryItem(name: "limit", value: String(limit))]
        if !search.isEmpty { query.queryItems?.append(URLQueryItem(name: "search", value: search)) }
        if today { query.queryItems?.append(URLQueryItem(name: "today", value: "1")) }
        let encoded = query.percentEncodedQuery!.replacingOccurrences(of: "+", with: "%2B")
        let result = try await request("/api/foods?\(encoded)")
        guard let items = result["items"] as? [[String: Any]],
              let total = result["total"] as? Int, total >= 0,
              items.allSatisfy({ $0["id"] is Int }) else { throw APIError(message: "记录列表格式无效") }
        return result
    }
    static func getFoodById(_ id: Int) async throws -> [String: Any] {
        let result = try await request("/api/foods/\(id)")
        guard result["id"] as? Int == id else { throw APIError(message: "记录格式无效") }
        return result
    }
    // 第一页确定服务端实际页宽；最多三个请求同时在途。任何缺页、重复或总数变化都禁止提交快照。
    static func getAllFoods(limit: Int, today: Bool = false,
                            progress: (@MainActor (Int, Int) -> Void)? = nil) async throws -> [[String: Any]] {
        try Task.checkCancellation()
        let first = try await getFoods(page: 1, limit: limit, today: today)
        let total = first["total"] as! Int
        let initial = first["items"] as! [[String: Any]]
        let width = initial.count
        let inconsistent = APIError(message: "分页期间记录发生变化，请重试")
        var seen = Set(initial.compactMap { $0["id"] as? Int })
        guard width <= total, width == seen.count, width > 0 || total == 0 else { throw inconsistent }
        await progress?(width, total)
        guard width < total else { return initial }
        let pageCount = (total - 1) / width + 1
        var pages = [1: initial]
        try await withThrowingTaskGroup(of: (Int, [[String: Any]]).self) { group in
            var next = 2
            var inFlight = 0
            while next <= pageCount || !group.isEmpty {
                try Task.checkCancellation()
                while next <= pageCount && inFlight < 3 {
                    let index = next
                    group.addTask {
                        try Task.checkCancellation()
                        let result = try await getFoods(page: index, limit: limit, today: today)
                        let items = result["items"] as! [[String: Any]]
                        guard result["total"] as? Int == total,
                              items.count == min(width, total - (index - 1) * width) else { throw inconsistent }
                        return (index, items)
                    }
                    next += 1
                    inFlight += 1
                }
                guard let (index, items) = try await group.next() else { throw inconsistent }
                guard items.allSatisfy({ seen.insert($0["id"] as! Int).inserted }) else { throw inconsistent }
                inFlight -= 1
                pages[index] = items
                await progress?(seen.count, total)
            }
        }
        try Task.checkCancellation()
        guard seen.count == total else { throw inconsistent }
        return (1...pageCount).flatMap { pages[$0]! }
    }
    static func getCategories() async throws -> [String: Any] {
        let result = try await request("/api/categories")
        guard result["items"] is [[String: Any]] else { throw APIError(message: "类别列表格式无效") }
        return result
    }
    static func addIngredient(_ name: String) async throws -> [String: Any] { try await request("/api/ingredients", method: "POST", body: ["name": name]) }
    static func submitFood(_ record: [String: Any]) async throws -> [String: Any] {
        let result = try await request("/api/foods", method: "POST", body: record)
        guard let id = result["id"] as? Int, id > 0 else { throw APIError(message: "服务器未返回记录 ID") }
        return result
    }
    static func updateFoodDetails(_ id: Int, fields: [String: Any]) async throws -> [String: Any] {
        let body: [String: Any] = fields.isEmpty ? ["record_purchase": true, "fields": fields] : ["fields": fields]
        return try await request("/api/foods/\(id)", method: "PATCH", body: body)
    }
    static func deleteFood(_ id: Int) async throws -> [String: Any] { try await request("/api/foods/\(id)", method: "DELETE") }
}

import Security

// 仅向本应用的后端发送凭证。钥匙串与离线记录分开存放。
enum OwnerSession {
    static let expired = Notification.Name("owner.sessionExpired")
    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "app") + ".owner",
         kSecAttrAccount as String: "sms"]
    }

    static func read() -> String? {
        var attributes = query
        attributes[kSecReturnData as String] = true
        var value: CFTypeRef?
        guard SecItemCopyMatching(attributes as CFDictionary, &value) == errSecSuccess,
              let data = value as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func save(_ token: String) throws {
        guard token.utf8.count == 64, token.allSatisfy({ $0.isHexDigit }) else {
            throw LoginError("登录响应无效，请重试")
        }
        let values: [String: Any] = [
            kSecValueData as String: Data(token.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        var status = SecItemUpdate(query as CFDictionary, values as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(values) { _, new in new } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw LoginError("无法保存登录状态，请重试") }
    }

    static func clear() {
        SecItemDelete(query as CFDictionary)
        NotificationCenter.default.post(name: expired, object: nil)
    }

    static func authorize(_ req: inout URLRequest) {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-autoTest") || ProcessInfo.processInfo.arguments.contains("-autoSmoke") { return }
        #endif
        if let token = read() { req.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
    }

    static func check(_ req: URLRequest, response: URLResponse) {
        guard (response as? HTTPURLResponse)?.statusCode == 401,
              let sent = req.value(forHTTPHeaderField: "Authorization") else { return }
        DispatchQueue.main.async {
            // 忽略上一个会话晚到的失败响应。
            if let current = read(), sent == "Bearer " + current { clear() }
        }
    }

    struct LoginError: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }

    static func login(phone: String, code: String?) async throws {
        let digits = phone.filter { !$0.isWhitespace && $0 != "-" }
        let mobile = digits.hasPrefix("+86") ? String(digits.dropFirst(3)) : digits
        guard mobile.range(of: "^1[3-9][0-9]{9}$", options: .regularExpression) != nil else {
            throw LoginError("请输入 11 位手机号")
        }
        var payload = ["phone": "+86" + mobile]
        if let code { payload["code"] = code }
        let path = code == nil ? "/auth/send" : "/auth/verify"
        let result = try await API.request(path, method: "POST", body: payload)
        guard result["ok"] as? Bool == true else { throw LoginError("登录服务暂时不可用") }
        if code != nil {
            guard let token = result["token"] as? String else { throw LoginError("未收到登录凭证") }
            try save(token)
        }
    }
}
