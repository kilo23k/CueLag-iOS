import Foundation

struct StreamSource: Equatable, Identifiable {
    let id = UUID()
    let masterURL: URL
    let pageURL: URL?
    let title: String
    let cookiesHeader: String?
    let userAgent: String
    let referer: String?
    let detectedAt: Date

    var httpHeaders: [String: String] {
        var headers: [String: String] = [
            "User-Agent": userAgent
        ]
        if let cookiesHeader, !cookiesHeader.isEmpty {
            headers["Cookie"] = cookiesHeader
        }
        if let referer, !referer.isEmpty {
            headers["Referer"] = referer
        }
        return headers
    }

    static func extractYouTubeVideoID(from rawText: String) -> String? {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // Direct 11-char ID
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
}
