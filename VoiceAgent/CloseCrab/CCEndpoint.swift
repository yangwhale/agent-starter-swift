import Foundation

/// 跟自家后端说话的两件公共事：地址怎么拼、请求怎么签。
///
/// 抽出来是因为现在有两个调用方（要 token 的 `CloseCrabTokenSource`、
/// 要房间列表的 `CCRoomDirectory`），而签名格式一旦两边写歪一个字符，
/// 症状是 403「签名不匹配」—— 看不出是哪边错的。一份实现就没这个问题。
///
/// `nonisolated` 的理由同 `CCStore`：工程默认 MainActor 隔离，而两个调用方里
/// `CloseCrabTokenSource.fetch` 是 nonisolated async，不脱离 actor 就调不到。
/// 这里全是纯函数（拼地址、算 HMAC、查状态码），没有状态可言。
nonisolated enum CCEndpoint {
    /// 在配置的根地址后面接一段路径。
    ///
    /// 会把根地址尾部的 `/` 吃掉：`https://x/native/` + `/api/token` 拼成
    /// `//api/token` 的话，Next.js 直接 404，而设置页里多打一个斜杠太常见了。
    static func url(path: String, query: [URLQueryItem] = []) throws -> URL {
        try url(base: CCStore.baseURL, path: path, query: query)
    }

    static func url(base: String, path: String, query: [URLQueryItem] = []) throws -> URL {
        guard var comps = URLComponents(string: base) else {
            throw CCTokenError("服务器地址填得不对：\(base)")
        }
        let trimmed = comps.path.hasSuffix("/") ? String(comps.path.dropLast()) : comps.path
        comps.path = trimmed + path
        comps.queryItems = query.isEmpty ? nil : query
        guard let url = comps.url else {
            throw CCTokenError("拼不出请求地址：\(base)\(path)")
        }
        return url
    }

    /// 线上请求签名：已配对设备时发 `X-CC-Device` 并签 `<scope>:<ts>:<deviceID>`，否则退回旧共享密钥。
    static func signedHeaders(scope: String) -> [String: String] {
        if let creds = CCStore.deviceCredentials {
            return signedHeaders(scope: scope, deviceID: creds.deviceID, secret: creds.secret)
        }
        return signedHeaders(scope: scope, secret: CCStore.sharedSecret)
    }

    /// 旧签法（不发 `X-CC-Device`）。本机一键版固定走这里。
    static func signedHeaders(scope: String, secret: String) -> [String: String] {
        signedHeaders(scope: scope, deviceID: nil, secret: secret)
    }

    static func signedHeaders(scope: String, deviceID: String?, secret: String, now: Date = Date()) -> [String: String] {
        CCDeviceAuthRules.signHeaders(
            scope: scope,
            timestamp: Int(now.timeIntervalSince1970),
            deviceID: deviceID,
            secret: secret
        )
    }

    /// 发送线上签名请求：优先按设备签发；若服务端回 503「设备表未配置」且存在旧共享密钥，退回旧签法重试一次。
    static func sendOnlineSigned(
        _ baseRequest: URLRequest,
        scope: String,
        what: String,
        session: URLSession = .shared
    ) async throws -> (Data, HTTPURLResponse) {
        let creds = CCStore.deviceCredentials
        var req = baseRequest
        req.setValue(nil, forHTTPHeaderField: "X-CC-Device")
        let usedDeviceAuth: Bool
        if let creds {
            for (k, v) in signedHeaders(scope: scope, deviceID: creds.deviceID, secret: creds.secret) {
                req.setValue(v, forHTTPHeaderField: k)
            }
            usedDeviceAuth = true
        } else {
            for (k, v) in signedHeaders(scope: scope, secret: CCStore.sharedSecret) {
                req.setValue(v, forHTTPHeaderField: k)
            }
            usedDeviceAuth = false
        }

        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw CCTokenError("\(what)没给出 HTTP 响应")
        }

        if usedDeviceAuth {
            let text = String(data: data, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if CCDeviceAuthRules.shouldFallbackToLegacy(statusCode: http.statusCode, body: text) {
                let legacy = CCStore.sharedSecret
                if !legacy.isEmpty {
                    var retry = baseRequest
                    retry.setValue(nil, forHTTPHeaderField: "X-CC-Device")
                    for (k, v) in signedHeaders(scope: scope, secret: legacy) {
                        retry.setValue(v, forHTTPHeaderField: k)
                    }
                    let (retryData, retryResponse) = try await session.data(for: retry)
                    let retryHTTP = try checkStatus(retryResponse, body: retryData, what: what, usedDeviceAuth: false)
                    return (retryData, retryHTTP)
                }
            }
        }

        let checked = try checkStatus(response, body: data, what: what, usedDeviceAuth: usedDeviceAuth)
        return (data, checked)
    }

    @discardableResult
    static func checkStatus(
        _ response: URLResponse,
        body: Data,
        what: String,
        usedDeviceAuth: Bool = false
    ) throws -> HTTPURLResponse {
        guard let http = response as? HTTPURLResponse else {
            throw CCTokenError("\(what)没给出 HTTP 响应")
        }
        guard (200 ..< 300).contains(http.statusCode) else {
            let text = String(data: body, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let info = CCDeviceAuthRules.classifyHTTPError(
                statusCode: http.statusCode,
                body: text,
                what: what,
                usedDeviceAuth: usedDeviceAuth
            )
            throw CCTokenError(
                info.message,
                statusCode: http.statusCode,
                kind: info.kind,
                shouldRetry: info.shouldRetry,
                requiresRepairing: info.requiresRepairing
            )
        }
        return http
    }
}
