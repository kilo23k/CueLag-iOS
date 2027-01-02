import Foundation

struct GitHubReleaseInfo: Equatable {
    let version: String
    let tagName: String
    let title: String
    let notes: String
    let releasePageURL: URL
    let ipaDownloadURL: URL?
}

/// Checks GitHub Releases (`kilo23k/CueLag-iOS`) for newer versions on launch (throttled every 6h)
/// and on demand from Settings, exposing direct IPA download and Release page links.
@MainActor
final class AppUpdateChecker: ObservableObject {
    private static let latestReleaseAPI = URL(string: "https://api.github.com/repos/kilo23k/CueLag-iOS/releases/latest")!
    private static let lastCheckKey = "appUpdateLastCheckTimestamp"
    private static let autoCheckCooldownSeconds: TimeInterval = 6 * 3600

    @Published var availableUpdate: GitHubReleaseInfo?
    @Published var isChecking: Bool = false
    @Published var statusMessage: String?
    @Published var lastCheckedAt: Date?

    var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.6.0"
    }

    init() {
        let ts = UserDefaults.standard.double(forKey: Self.lastCheckKey)
        if ts > 0 {
            self.lastCheckedAt = Date(timeIntervalSince1970: ts)
        }
    }

    /// Silent background check triggered on app launch / foreground if cooldown has elapsed.
    func checkIfNeeded(autoEnabled: Bool) async {
        guard autoEnabled, !isChecking else { return }
        if let last = lastCheckedAt, Date().timeIntervalSince(last) < Self.autoCheckCooldownSeconds {
            return
        }
        await checkNow(manual: false)
    }

    func checkNow(manual: Bool) async {
        guard !isChecking else { return }
        isChecking = true
        if manual {
            statusMessage = "正在檢查最新版本…"
        }
        defer { isChecking = false }

        var req = URLRequest(url: Self.latestReleaseAPI)
        req.timeoutInterval = 10
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("CueLag-iOS/\(currentVersion)", forHTTPHeaderField: "User-Agent")

        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(status) else {
                if manual {
                    statusMessage = status == 403
                        ? "GitHub API 次數暫達上限，請稍後再試"
                        : "檢查失敗（HTTP \(status)）"
                }
                return
            }

            let now = Date()
            lastCheckedAt = now
            UserDefaults.standard.set(now.timeIntervalSince1970, forKey: Self.lastCheckKey)

            guard let release = Self.parseGitHubReleaseJSON(data) else {
                if manual { statusMessage = "無法解析版本資訊" }
                return
            }

            if Self.isVersion(release.version, newerThan: currentVersion) {
                availableUpdate = release
                statusMessage = "發現新版本 v\(release.version)"
            } else {
                availableUpdate = nil
                if manual {
                    statusMessage = "目前已是最新版本（v\(currentVersion)）"
                }
            }
        } catch {
            if manual {
                statusMessage = "無法連線至 GitHub：\(error.localizedDescription)"
            }
        }
    }

    // MARK: - Pure Helpers (Testable Without Network)

    nonisolated static func normalizedVersionString(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("v") || s.hasPrefix("V") {
            s.removeFirst()
        }
        return s
    }

    /// Numeric semver comparison (`1.10.0` > `1.6.0`, `1.6.1` > `1.6.0`, stable > prerelease).
    nonisolated static func isVersion(_ candidate: String, newerThan current: String) -> Bool {
        let candParts = splitVersion(candidate)
        let currParts = splitVersion(current)
        let count = max(candParts.numbers.count, currParts.numbers.count)
        guard count > 0 else { return false }

        for i in 0..<count {
            let a = i < candParts.numbers.count ? candParts.numbers[i] : 0
            let b = i < currParts.numbers.count ? currParts.numbers[i] : 0
            if a != b {
                return a > b
            }
        }
        // Equal numeric core: stable beats prerelease (e.g. 1.6.0 > 1.6.0-beta1)
        if candParts.prerelease.isEmpty != currParts.prerelease.isEmpty {
            return candParts.prerelease.isEmpty
        }
        return candParts.prerelease.localizedStandardCompare(currParts.prerelease) == .orderedDescending
    }

    nonisolated private static func splitVersion(_ raw: String) -> (numbers: [Int], prerelease: String) {
        let clean = normalizedVersionString(raw)
        let buildStripped = clean.split(separator: "+", maxSplits: 1).first.map(String.init) ?? clean
        let hyphenParts = buildStripped.split(separator: "-", maxSplits: 1)
        let core = String(hyphenParts.first ?? "")
        let prerelease = hyphenParts.count > 1 ? String(hyphenParts[1]) : ""
        let nums = core.split(separator: ".").map { Int($0) ?? 0 }
        return (nums, prerelease)
    }

    nonisolated static func parseGitHubReleaseJSON(_ data: Data) -> GitHubReleaseInfo? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        if (obj["draft"] as? Bool) == true || (obj["prerelease"] as? Bool) == true {
            return nil
        }
        guard let tagName = obj["tag_name"] as? String,
              !tagName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let htmlStr = obj["html_url"] as? String,
              let htmlURL = URL(string: htmlStr) else {
            return nil
        }

        let version = normalizedVersionString(tagName)
        let rawTitle = (obj["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let title = rawTitle.isEmpty ? "CueLag for iOS v\(version)" : rawTitle
        let notes = ((obj["body"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        var ipaURL: URL?
        if let assets = obj["assets"] as? [[String: Any]] {
            for asset in assets {
                let name = (asset["name"] as? String ?? "").lowercased()
                if name.hasSuffix(".ipa"),
                   let dlStr = asset["browser_download_url"] as? String,
                   let url = URL(string: dlStr) {
                    ipaURL = url
                    break
                }
            }
        }

        return GitHubReleaseInfo(
            version: version,
            tagName: tagName,
            title: title,
            notes: notes,
            releasePageURL: htmlURL,
            ipaDownloadURL: ipaURL
        )
    }
}
