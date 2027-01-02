import Foundation

/// 链接文字冒充域名的纯逻辑判定与 `ccwarn://` 改写（从 `CCSidebarRules` 下沉，供 `CCChatType` 与侧栏共用）。
nonisolated enum CCLinkSafetyRules {
    /// 「example.com」「a.b.co/path?x」「localhost:8080」「192.168.1.2」这种看着像主机名的。
    static func looksLikeHost(_ s: String) -> Bool {
        let hostPart = s.split(whereSeparator: { "/?#".contains($0) }).first.map(String.init) ?? s
        guard !hostPart.isEmpty, !hostPart.contains("@") else { return false }
        var host = hostPart
        if let colon = host.lastIndex(of: ":") {
            let port = host[host.index(after: colon)...]
            guard !port.isEmpty, port.allSatisfy(\.isNumber) else { return false }
            host = String(host[..<colon])
        }
        let h = host.lowercased()
        if h == "localhost" { return true }
        let labels = h.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2, labels.allSatisfy({ !$0.isEmpty }) else { return false }
        if labels.count == 4, labels.allSatisfy({ $0.allSatisfy(\.isNumber) && (Int($0) ?? 999) <= 255 }) { return true }
        let ok = labels.allSatisfy { l in l.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" } }
        guard ok, let tld = labels.last, tld.count >= 2, tld.allSatisfy(\.isLetter) else { return false }
        return true
    }

    /// markdown 链接的显示文字**看起来是一个域名、实际却指向另一个域名**（`[google.com](https://evil.example)`）⇒
    /// 返回实际要去的主机名（打开前弹一次确认，§6 ③）；不像域名 / 是同一个域名（含它的子域名、www）⇒ nil。
    static func deceptiveLink(text: String, url: URL) -> String? {
        guard let real = url.host?.lowercased(), !real.isEmpty else { return nil }
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        for p in ["https://", "http://"] where t.hasPrefix(p) { t.removeFirst(p.count) }
        guard !t.contains(" "), looksLikeHost(t) else { return nil }
        var shown = t.split(whereSeparator: { "/?#".contains($0) }).first.map(String.init) ?? t
        if let c = shown.lastIndex(of: ":") { shown = String(shown[..<c]) }
        func bare(_ h: String) -> String { h.hasPrefix("www.") ? String(h.dropFirst(4)) : h }
        let a = bare(shown), b = bare(real)
        if a == b || b.hasSuffix("." + a) { return nil }
        return real
    }

    /// 冒充域名的链接在渲染时改写成这个（`ccwarn://open?u=<原网址>&h=<实际主机>`），点了先弹确认，确认后才按原网址走。
    static let warnScheme = "ccwarn"

    static func warnURL(_ url: URL, realHost: String) -> URL? {
        var c = URLComponents()
        c.scheme = warnScheme
        c.host = "open"
        c.queryItems = [URLQueryItem(name: "u", value: url.absoluteString), URLQueryItem(name: "h", value: realHost)]
        return c.url
    }

    /// 认出改写过的链接，取回原网址和实际主机。不是 / 坏的 ⇒ nil。
    static func parseWarnURL(_ url: URL) -> (url: URL, host: String)? {
        guard url.scheme?.lowercased() == warnScheme,
              let c = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let u = c.queryItems?.first(where: { $0.name == "u" })?.value.flatMap(URL.init(string:)),
              let h = c.queryItems?.first(where: { $0.name == "h" })?.value, !h.isEmpty else { return nil }
        return (u, h)
    }
}
