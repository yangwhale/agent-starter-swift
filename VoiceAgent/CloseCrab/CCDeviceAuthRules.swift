import CryptoKit
import Foundation

/// 按设备签发取票的纯规则（CloseCrab `docs/livekit-cross-end-contract.md` §5i）。
/// 只依赖 Foundation 与 CryptoKit，离线可测。
nonisolated enum CCDeviceAuthRules {
    static let urlScheme = "closecrab"
    static let pairHost = "pair"

    nonisolated struct Pairing: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
        let deviceID: String
        let secret: String

        var description: String { "Pairing(deviceID: \(deviceID), secret: <redacted>)" }
        var debugDescription: String { description }
    }

    nonisolated enum ParseError: Error, Equatable, Sendable, LocalizedError {
        case invalidURL
        case unsupportedSchemeOrHost
        case missingDevice
        case missingSecret
        case invalidDeviceID
        case invalidSecret

        var errorDescription: String? {
            switch self {
            case .invalidURL:
                return "配对链接格式不对"
            case .unsupportedSchemeOrHost:
                return "不是有效的 closecrab://pair 配对链接"
            case .missingDevice:
                return "配对链接缺少 device 参数"
            case .missingSecret:
                return "配对链接缺少 secret 参数"
            case .invalidDeviceID:
                return "设备 ID 格式不对（只能包含字母、数字、_ 或 -，长度 1–64）"
            case .invalidSecret:
                return "设备密钥格式不对（须为 64 位小写十六进制字符）"
            }
        }
    }

    nonisolated enum ErrorKind: Equatable, Sendable {
        case other
        case clockSkew
        case signatureMismatch
        case deviceDisabledOrUnknown
        case roomForbidden
        case legacyDisabled
        case invalidDeviceHeader
        case deviceTableUnavailable
    }

    nonisolated struct HTTPErrorInfo: Equatable, Sendable {
        let kind: ErrorKind
        let message: String
        let shouldRetry: Bool
        let requiresRepairing: Bool
    }

    static func isValidDeviceID(_ raw: String) -> Bool {
        guard !raw.isEmpty, raw.count <= 64 else { return false }
        return raw.utf8.allSatisfy { b in
            (b >= 0x30 && b <= 0x39)
                || (b >= 0x41 && b <= 0x5A)
                || (b >= 0x61 && b <= 0x7A)
                || b == 0x5F
                || b == 0x2D
        }
    }

    static func isValidDeviceSecret(_ raw: String) -> Bool {
        guard raw.utf8.count == 64 else { return false }
        return raw.utf8.allSatisfy { b in
            (b >= 0x30 && b <= 0x39) || (b >= 0x61 && b <= 0x66)
        }
    }

    static func validateManual(deviceID: String, secret: String) -> Result<Pairing, ParseError> {
        let id = deviceID.trimmingCharacters(in: .whitespacesAndNewlines)
        let sec = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isValidDeviceID(id) else { return .failure(.invalidDeviceID) }
        guard isValidDeviceSecret(sec) else { return .failure(.invalidSecret) }
        return .success(Pairing(deviceID: id, secret: sec))
    }

    static func parsePairURL(_ raw: String) -> Result<Pairing, ParseError> {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let comps = URLComponents(string: trimmed) else {
            return .failure(.invalidURL)
        }
        return parsePairComponents(comps)
    }

    static func parsePairURL(_ url: URL) -> Result<Pairing, ParseError> {
        guard let comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return .failure(.invalidURL)
        }
        return parsePairComponents(comps)
    }

    private static func parsePairComponents(_ comps: URLComponents) -> Result<Pairing, ParseError> {
        guard comps.scheme?.lowercased() == urlScheme,
              comps.host?.lowercased() == pairHost,
              comps.path.isEmpty || comps.path == "/"
        else {
            return .failure(.unsupportedSchemeOrHost)
        }
        let items = comps.queryItems ?? []
        guard let deviceRaw = items.first(where: { $0.name == "device" })?.value else {
            return .failure(.missingDevice)
        }
        guard let secretRaw = items.first(where: { $0.name == "secret" })?.value else {
            return .failure(.missingSecret)
        }
        let id = deviceRaw.trimmingCharacters(in: .whitespacesAndNewlines)
        let sec = secretRaw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isValidDeviceID(id) else { return .failure(.invalidDeviceID) }
        guard isValidDeviceSecret(sec) else { return .failure(.invalidSecret) }
        return .success(Pairing(deviceID: id, secret: sec))
    }

    /// 密钥直接按 UTF-8 字节作为 HMAC key（不做 hex 解码），签名串在按设备签发时为 `<scope>:<ts>:<deviceID>`。
    static func signHeaders(
        scope: String,
        timestamp: Int,
        deviceID: String?,
        secret: String
    ) -> [String: String] {
        guard !secret.isEmpty else { return [:] }
        let ts = String(timestamp)
        let dev = deviceID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let message = dev.isEmpty ? "\(scope):\(ts)" : "\(scope):\(ts):\(dev)"
        let mac = HMAC<SHA256>.authenticationCode(
            for: Data(message.utf8),
            using: SymmetricKey(data: Data(secret.utf8))
        )
        let sig = mac.map { String(format: "%02x", $0) }.joined()
        if dev.isEmpty {
            return ["X-CC-Ts": ts, "X-CC-Sig": sig]
        }
        return ["X-CC-Device": dev, "X-CC-Ts": ts, "X-CC-Sig": sig]
    }

    static func shouldFallbackToLegacy(statusCode: Int, body: String) -> Bool {
        statusCode == 503 && body.contains("设备表未配置")
    }

    static func classifyHTTPError(
        statusCode: Int,
        body: String,
        what: String,
        usedDeviceAuth: Bool
    ) -> HTTPErrorInfo {
        let text = body.trimmingCharacters(in: .whitespacesAndNewlines)
        let suffix = text.isEmpty ? "" : "（\(text)）"

        switch statusCode {
        case 401:
            let msg = text.contains("时钟")
                ? "\(what)认证失败：\(text)"
                : "\(what)认证失败，请检查设备时钟\(suffix)"
            return HTTPErrorInfo(kind: .clockSkew, message: msg, shouldRetry: true, requiresRepairing: false)

        case 403:
            if text.contains("设备已停用") || text.contains("设备未登记") {
                let prefix = text.contains("设备未登记") ? "这台设备未登记，请重新配对" : "这台设备已停用，请重新配对"
                return HTTPErrorInfo(
                    kind: .deviceDisabledOrUnknown,
                    message: text.contains("请重新配对") ? text : "\(prefix)\(suffix)",
                    shouldRetry: false,
                    requiresRepairing: true
                )
            }
            if text.contains("签名不匹配") {
                let msg = usedDeviceAuth ? "签名不匹配，请重新配对" : "\(what)返回 403：签名不匹配，请检查密钥或配对设备"
                return HTTPErrorInfo(
                    kind: .signatureMismatch,
                    message: msg,
                    shouldRetry: false,
                    requiresRepairing: true
                )
            }
            if text.contains("无权进入房间") {
                return HTTPErrorInfo(
                    kind: .roomForbidden,
                    message: text,
                    shouldRetry: false,
                    requiresRepairing: false
                )
            }
            if text.contains("旧的共享密钥取票已停用") {
                return HTTPErrorInfo(
                    kind: .legacyDisabled,
                    message: "旧的共享密钥取票已停用，请在设置里配对设备",
                    shouldRetry: false,
                    requiresRepairing: true
                )
            }
            return HTTPErrorInfo(
                kind: .other,
                message: "\(what)返回 403\(text.isEmpty ? "，请重新配对" : "：\(text)")",
                shouldRetry: false,
                requiresRepairing: usedDeviceAuth
            )

        case 400:
            if text.contains("X-CC-Device") {
                return HTTPErrorInfo(
                    kind: .invalidDeviceHeader,
                    message: "设备 ID 格式不对，请重新配对\(suffix)",
                    shouldRetry: false,
                    requiresRepairing: true
                )
            }
            return HTTPErrorInfo(
                kind: .other,
                message: "\(what)返回 400\(text.isEmpty ? "" : "：\(text)")",
                shouldRetry: true,
                requiresRepairing: false
            )

        case 503 where text.contains("设备表未配置"):
            return HTTPErrorInfo(
                kind: .deviceTableUnavailable,
                message: "\(what)返回 503：\(text)",
                shouldRetry: true,
                requiresRepairing: false
            )

        default:
            return HTTPErrorInfo(
                kind: .other,
                message: "\(what)返回 \(statusCode)\(text.isEmpty ? "" : "：\(text)")",
                shouldRetry: true,
                requiresRepairing: false
            )
        }
    }
}
