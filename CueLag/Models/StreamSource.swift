import Foundation

struct WeversePostInfo: Equatable {
    let artist: String
    let section: String   // "live" or "media"
    let postID: String    // e.g. "0-107323480", "4-181521628"

    var canonicalURLString: String {
        "https://weverse.io/\(artist)/\(section)/\(postID)"
    }
}

enum StreamKind: String, Equatable {
    case hls
    case directMedia
}

struct StreamSource: Equatable, Identifiable {
    let id = UUID()
    let masterURL: URL
    let pageURL: URL?
    let title: String
    let kind: StreamKind
    let isLive: Bool
    let initialSeekSeconds: Double
    let poToken: String?
    let authToken: String?
    let cookiesHeader: String?
    let userAgent: String
    let referer: String?
    let isVerifiedMainStream: Bool
    let detectedAt: Date

    init(
        masterURL: URL,
        pageURL: URL?,
        title: String,
        kind: StreamKind = .hls,
        isLive: Bool = true,
        initialSeekSeconds: Double = 0,
        poToken: String? = nil,
        authToken: String? = nil,
        cookiesHeader: String?,
        userAgent: String,
        referer: String?,
        isVerifiedMainStream: Bool = false,
        detectedAt: Date = Date()
    ) {
        self.masterURL = masterURL
        self.pageURL = pageURL
        self.title = title
        self.kind = kind
        self.isLive = isLive
        self.initialSeekSeconds = initialSeekSeconds
        self.poToken = poToken
        self.authToken = authToken
        self.cookiesHeader = cookiesHeader
        self.userAgent = userAgent
        self.referer = referer
        self.isVerifiedMainStream = isVerifiedMainStream
        self.detectedAt = detectedAt
    }

    /// Returns explicit Bearer token, or falls back to `we2_access_token` inside `cookiesHeader` for Weverse.
    var effectiveAuthToken: String? {
        if let authToken, !authToken.isEmpty { return authToken }
        guard let cookiesHeader, !cookiesHeader.isEmpty else { return nil }
        for part in cookiesHeader.split(separator: ";") {
            let trimmed = part.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("we2_access_token=") {
                let val = String(trimmed.dropFirst("we2_access_token=".count)).trimmingCharacters(in: .whitespaces)
                if !val.isEmpty { return val }
            }
        }
        return nil
    }

    var httpHeaders: [String: String] {
        var headers: [String: String] = [
            "User-Agent": userAgent
        ]
        if let tok = effectiveAuthToken {
            headers["Authorization"] = "Bearer \(tok)"
        }
        if let cookiesHeader, !cookiesHeader.isEmpty {
            headers["Cookie"] = cookiesHeader
        } else if let tok = effectiveAuthToken {
            headers["Cookie"] = "we2_access_token=\(tok)"
        }
        if let referer, !referer.isEmpty {
            headers["Referer"] = referer
        }
        return headers
    }

    /// CDN hosts (googlevideo, Akamai, Naver pstatic) reject or shouldn't receive mismatched site auth cookies,
    /// while Weverse's own API hosts (`video-api.weverse.io` for AES-128 live keys) require Bearer + Cookie auth.
    func headers(for targetURL: URL) -> [String: String] {
        let host = (targetURL.host ?? "").lowercased()
        if host.contains("googlevideo.com") {
            return [
                "User-Agent": userAgent,
                "Origin": "https://m.youtube.com",
                "Referer": "https://m.youtube.com/"
            ]
        }
        if host.contains("akamaized.net") || host.contains("pstatic.net") || host.contains("wevpstatic.net") || host.contains("weverse-live") {
            return [
                "User-Agent": userAgent,
                "Origin": "https://weverse.io",
                "Referer": "https://weverse.io/"
            ]
        }
        if host == "weverse.io" || host.hasSuffix(".weverse.io") {
            var h: [String: String] = [
                "User-Agent": userAgent,
                "Origin": "https://weverse.io",
                "Referer": "https://weverse.io/"
            ]
            if let tok = effectiveAuthToken {
                h["Authorization"] = "Bearer \(tok)"
            }
            if let cookiesHeader, !cookiesHeader.isEmpty {
                h["Cookie"] = cookiesHeader
            } else if let tok = effectiveAuthToken {
                h["Cookie"] = "we2_access_token=\(tok)"
            }
            return h
        }
        return httpHeaders
    }

    /// Appends the captured BotGuard PO Token (`pot`) to googlevideo URLs when missing.
    func applyingPoToken(to targetURL: URL) -> URL {
        guard let pot = poToken, !pot.isEmpty else { return targetURL }
        let abs = targetURL.absoluteString
        let host = (targetURL.host ?? "").lowercased()
        guard host.contains("googlevideo.com") else { return targetURL }
        if abs.contains("pot=") || abs.contains("/pot/") {
            return targetURL
        }
        let encoded = pot.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? pot
        if abs.contains("?") {
            return URL(string: "\(abs)&pot=\(encoded)") ?? targetURL
        } else {
            return URL(string: "\(abs)?pot=\(encoded)") ?? targetURL
        }
    }

    static func extractYouTubeVideoID(from rawText: String) -> String? {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if trimmed.count == 11,
           trimmed.range(of: #"^[A-Za-z0-9_-]{11}$"#, options: .regularExpression) != nil {
            return trimmed
        }

        guard let url = URL(string: trimmed) ?? URL(string: "https://\(trimmed)"),
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return nil
        }

        let host = (components.host ?? "").lowercased()
        let pathParts = components.path.split(separator: "/").map(String.init)

        if host.contains("youtu.be"), let first = pathParts.first, first.count == 11 {
            return first
        }

        if host.contains("youtube.com") {
            if let v = components.queryItems?.first(where: { $0.name == "v" })?.value, v.count == 11 {
                return v
            }
            if pathParts.count >= 2,
               ["live", "embed", "shorts", "v"].contains(pathParts[0]),
               pathParts[1].count == 11 {
                return pathParts[1]
            }
        }
        return nil
    }

    static func extractStartTimeSeconds(from rawText: String) -> Double {
        guard let url = URL(string: rawText),
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let tVal = components.queryItems?.first(where: { $0.name == "t" || $0.name == "start" })?.value else {
            return 0
        }
        let cleaned = tVal.lowercased().trimmingCharacters(in: .whitespaces)
        if let plain = Double(cleaned.replacingOccurrences(of: "s", with: "")) {
            return max(0, plain)
        }
        // Handle formats like 1h2m30s
        var total = 0.0
        var numberBuf = ""
        for ch in cleaned {
            if ch.isNumber {
                numberBuf.append(ch)
            } else if let num = Double(numberBuf) {
                switch ch {
                case "h": total += num * 3600
                case "m": total += num * 60
                case "s": total += num
                default: break
                }
                numberBuf = ""
            }
        }
        if let num = Double(numberBuf) {
            total += num
        }
        return max(0, total)
    }

    /// Extracts artist, section (`live` / `media`), and post ID from a Weverse URL
    /// such as `https://weverse.io/lesserafim/live/4-181521628`, `/zh-tw/lesserafim/live/4-181521628`,
    /// or `/lesserafim/media/recommend/4-181521628` (ignores tab listing pages like `/live/`).
    static func extractWeversePostInfo(from rawText: String) -> WeversePostInfo? {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let url = URL(string: trimmed) ?? URL(string: "https://\(trimmed)"),
              let host = url.host?.lowercased(),
              host == "weverse.io" || host.hasSuffix(".weverse.io") else {
            return nil
        }

        let parts = url.path.split(separator: "/").map(String.init)
        guard let secIdx = parts.firstIndex(where: {
            let s = $0.lowercased()
            return s == "live" || s == "media"
        }) else {
            return nil
        }

        let section = parts[secIdx].lowercased()
        var idIdx = secIdx + 1
        guard idIdx < parts.count else { return nil }
        if section == "media" && parts[idIdx].lowercased() == "recommend" && idIdx + 1 < parts.count {
            idIdx += 1
        }
        let postID = parts[idIdx]
        let artist = secIdx > 0 ? parts[secIdx - 1] : "weverse"

        let ignored = ["all", "new", "recent", "popular", "notice", "replay", "category", "cont", "membership", "jpmembership", "jpmembershipblog", "rehearsal"]
        guard !postID.isEmpty,
              !ignored.contains(postID.lowercased()),
              postID.range(of: #"^[A-Za-z0-9_-]{3,}$"#, options: .regularExpression) != nil else {
            return nil
        }

        return WeversePostInfo(artist: artist, section: section, postID: postID)
    }

    /// Parses YouTube CDN `expire` Unix timestamp from either `?expire=179...` or `/expire/179...`.
    static func extractExpireDate(from url: URL) -> Date? {
        if let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
           let expStr = comps.queryItems?.first(where: { $0.name == "expire" })?.value,
           let ts = TimeInterval(expStr), ts > 1_000_000_000 {
            return Date(timeIntervalSince1970: ts)
        }
        let parts = url.pathComponents
        if let idx = parts.firstIndex(of: "expire"), idx + 1 < parts.count,
           let ts = TimeInterval(parts[idx + 1]), ts > 1_000_000_000 {
            return Date(timeIntervalSince1970: ts)
        }
        return nil
    }
}
