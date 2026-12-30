import Combine
import Foundation

struct RecentWatchItem: Identifiable, Codable, Equatable {
    let id: String
    var title: String
    var urlString: String
    var platform: String
    var isLive: Bool
    var lastPositionSeconds: Double
    var lastWatchedAt: Date
    // Optional cached signed stream metadata (valid ~6h on YouTube) for instant 0.1s resume
    var cachedMasterURL: String?
    var cachedKindRaw: String?
    var cachedPoToken: String?
    var cachedUserAgent: String?
    var cachedReferer: String?
    var cachedExpiresAt: Date?

    var hasFreshCachedStream: Bool {
        guard !isLive, let master = cachedMasterURL, !master.isEmpty else { return false }
        if let exp = cachedExpiresAt {
            return exp.timeIntervalSinceNow > 300
        }
        // Non-YouTube direct URL without expire param: only treat as fresh within 30 minutes
        return Date().timeIntervalSince(lastWatchedAt) < 1800
    }

    var formattedPosition: String {
        if isLive {
            return "直播"
        }
        let total = Int(max(0, lastPositionSeconds))
        if total < 5 {
            return "從頭觀看"
        }
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "看到 %d:%02d:%02d", h, m, s)
        }
        return String(format: "看到 %02d:%02d", m, s)
    }

    var formattedDateLabel: String {
        let cal = Calendar.current
        if Date().timeIntervalSince(lastWatchedAt) < 120 {
            return "剛剛"
        }
        if cal.isDateInToday(lastWatchedAt) {
            return "今天"
        }
        if cal.isDateInYesterday(lastWatchedAt) {
            return "昨天"
        }
        let f = DateFormatter()
        f.dateFormat = "M/d"
        return f.string(from: lastWatchedAt)
    }
}

/// Persists recently watched YouTube / Weverse streams & playback timestamps locally in UserDefaults.
@MainActor
final class RecentWatchStore: ObservableObject {
    private static let storageKey = "cuelag_recent_watch_v1"
    private static let maxItems = 10

    @Published private(set) var items: [RecentWatchItem] = []

    init() {
        load()
    }

    func recordStart(source: StreamSource) {
        let info = canonicalInfo(for: source)
        let now = Date()
        let expiresAt = StreamSource.extractExpireDate(from: source.masterURL)
        if let idx = items.firstIndex(where: { $0.id == info.id }) {
            var existing = items.remove(at: idx)
            if !isGenericTitle(source.title) {
                existing.title = source.title
            }
            existing.urlString = info.urlString
            existing.platform = info.platform
            existing.isLive = source.isLive
            if !source.isLive && source.initialSeekSeconds > 3 {
                existing.lastPositionSeconds = source.initialSeekSeconds
            }
            existing.lastWatchedAt = now
            existing.cachedMasterURL = source.masterURL.absoluteString
            existing.cachedKindRaw = source.kind.rawValue
            existing.cachedPoToken = source.poToken
            existing.cachedUserAgent = source.userAgent
            existing.cachedReferer = source.referer
            existing.cachedExpiresAt = expiresAt
            items.insert(existing, at: 0)
        } else {
            let item = RecentWatchItem(
                id: info.id,
                title: source.title,
                urlString: info.urlString,
                platform: info.platform,
                isLive: source.isLive,
                lastPositionSeconds: source.isLive ? 0 : max(0, source.initialSeekSeconds),
                lastWatchedAt: now,
                cachedMasterURL: source.masterURL.absoluteString,
                cachedKindRaw: source.kind.rawValue,
                cachedPoToken: source.poToken,
                cachedUserAgent: source.userAgent,
                cachedReferer: source.referer,
                cachedExpiresAt: expiresAt
            )
            items.insert(item, at: 0)
        }
        if items.count > Self.maxItems {
            items = Array(items.prefix(Self.maxItems))
        }
        save()
    }

    func updateTitle(for source: StreamSource, title: String) {
        guard !title.isEmpty, !isGenericTitle(title) else { return }
        let key = canonicalInfo(for: source).id
        guard let idx = items.firstIndex(where: { $0.id == key }) else { return }
        if items[idx].title != title {
            items[idx].title = title
            save()
        }
    }

    func updateProgress(for source: StreamSource, seconds: Double) {
        guard !source.isLive, seconds.isFinite, seconds >= 0 else { return }
        let key = canonicalInfo(for: source).id
        guard let idx = items.firstIndex(where: { $0.id == key }) else { return }
        if abs(items[idx].lastPositionSeconds - seconds) >= 2.0 {
            items[idx].lastPositionSeconds = seconds
            items[idx].lastWatchedAt = Date()
            save()
        }
    }

    func remove(id: String) {
        items.removeAll { $0.id == id }
        save()
    }

    func clearAll() {
        items.removeAll()
        save()
    }

    private func canonicalInfo(for source: StreamSource) -> (id: String, urlString: String, platform: String) {
        let pageStr = source.pageURL?.absoluteString ?? ""
        if let vid = StreamSource.extractYouTubeVideoID(from: pageStr) ?? StreamSource.extractYouTubeVideoID(from: source.masterURL.absoluteString) {
            return ("yt:\(vid)", "https://m.youtube.com/watch?v=\(vid)", "YouTube")
        }
        if let pageURL = source.pageURL, (pageURL.host ?? "").lowercased().contains("weverse.io") {
            return ("wv:\(pageURL.path)", pageURL.absoluteString, "Weverse")
        }
        return ("url:\(source.masterURL.absoluteString)", source.pageURL?.absoluteString ?? source.masterURL.absoluteString, "HLS")
    }

    private func isGenericTitle(_ title: String) -> Bool {
        let generic = ["YouTube 影片", "YouTube 直播", "YouTube", "Weverse Live", "Weverse", "自訂 HLS 串流", "自訂影片串流"]
        return generic.contains(title.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private func load() {
        guard let data = UserDefaults.standard.data(forKey: Self.storageKey),
              let decoded = try? JSONDecoder().decode([RecentWatchItem].self, from: data) else { return }
        items = decoded
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(items) else { return }
        UserDefaults.standard.set(data, forKey: Self.storageKey)
    }
}
