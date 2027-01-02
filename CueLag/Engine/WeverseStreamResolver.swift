import CryptoKit
import Foundation
import WebKit

enum WeverseResolverResult {
    case stream(StreamSource)
    case youtubeRedirect(videoID: String, title: String)
}

enum WeverseResolverError: LocalizedError {
    case invalidURL
    case loginRequired
    case noAccess
    case upcomingLive
    case postLiveProcessing
    case drmProtected
    case noPlayableStream(String)
    case apiFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "無法解析 Weverse 直播／影片網址"
        case .loginRequired:
            return "此 Weverse 直播需要登入帳號才能觀看，請先在內建瀏覽器登入 Weverse。"
        case .noAccess:
            return "你的 Weverse 帳號沒有此會員／付費內容的觀看權限。"
        case .upcomingLive:
            return "這場 Weverse 直播尚未開播。"
        case .postLiveProcessing:
            return "這場直播剛結束，Weverse 正在轉檔回放中，請稍後再試。"
        case .drmProtected:
            return "此 Weverse 影片受 DRM 加密保護，無法擷取音訊串流。"
        case .noPlayableStream(let detail):
            return "找不到可播放的 Weverse 串流：\(detail)"
        case .apiFailed(let detail):
            return "Weverse API 請求失敗：\(detail)"
        }
    }
}

/// Native Swift Weverse Live & VOD/Replay stream resolver aligned with Weverse Web v3.20.5
/// (`global.apis.naver.com/wev-web/wevweb` + `HMAC_ACTIVE` + persistent `WKWebsiteDataStore` / `wiw_account` auth).
enum WeverseStreamResolver {
    private static let gatewayBaseV3 = "https://global.apis.naver.com/wev-web/wevweb"
    private static let signingKeyV3 = "9451e9ee838bf9180b32fceea9bb68b0427bc6a8"
    private static let appID = "be4d79eb8fc7bd008ee82c8ec4ff6fd4"
    private static let accountAPIBase = "https://accountapi.weverse.io"
    private static let oauthAppSecret = "5419526f1c624b38b10787e5c10b2a7a"
    private static let webUserAgent =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 17_6 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.6 Mobile/15E148 Safari/604.1"

    /// Strict RFC 3986 unreserved characters so Base64 `+`, `/`, `=` in `wmd` are ALWAYS percent-encoded.
    private static let rfc3986Unreserved: CharacterSet = {
        var cs = CharacterSet.alphanumerics
        cs.insert(charactersIn: "-._~")
        return cs
    }()

    struct AuthContext {
        var accessToken: String?
        var refreshToken: String?
        var deviceID: String
    }

    private static var regionGCC: String {
        let code = Locale.current.region?.identifier.uppercased() ?? "TW"
        return code.count == 2 ? code : "TW"
    }

    private static var timezoneID: String {
        TimeZone.current.identifier
    }

    /// Reads Weverse OAuth cookies (`we2_access_token`, `we2_refresh_token`, `we2_device_id`)
    /// directly from the shared persistent `WKWebsiteDataStore.default()` cookie jar,
    /// preferring any fresher Bearer token captured from `window.wiw_account.sdk.getAccessToken()` / Axios.
    @MainActor
    static func readAuthFromDefaultWebStore(capturedBearerToken: String? = nil) async -> AuthContext {
        let cookies = await WKWebsiteDataStore.default().httpCookieStore.allCookies()
        var cookieAccess: String?
        var cookieRefresh: String?
        var cookieDevice: String?

        for cookie in cookies {
            let domain = cookie.domain.lowercased()
            guard domain.contains("weverse.io") else { continue }
            switch cookie.name {
            case "we2_access_token":
                if !cookie.value.isEmpty { cookieAccess = cookie.value }
            case "we2_refresh_token":
                if !cookie.value.isEmpty { cookieRefresh = cookie.value }
            case "we2_device_id":
                if !cookie.value.isEmpty { cookieDevice = cookie.value }
            default:
                break
            }
        }

        let cleanCaptured = capturedBearerToken?
            .replacingOccurrences(of: "Bearer ", with: "", options: [.caseInsensitive])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let bestAccess = (cleanCaptured?.isEmpty == false) ? cleanCaptured : cookieAccess

        return AuthContext(
            accessToken: bestAccess,
            refreshToken: cookieRefresh,
            deviceID: cookieDevice ?? UUID().uuidString
        )
    }

    static func resolve(
        postInfo: WeversePostInfo,
        pageURL: URL?,
        initialSeekSeconds: Double = 0,
        auth initialAuth: AuthContext
    ) async throws -> WeverseResolverResult {
        var auth = initialAuth
        let gcc = regionGCC
        let canonicalPage = pageURL ?? URL(string: postInfo.canonicalURLString)

        // 1. Fetch post metadata (authenticated first when logged in, gracefully falling back to /preview for public lives)
        let postJSON: [String: Any]
        if auth.accessToken != nil {
            do {
                postJSON = try await callWeverseAPI(
                    path: "/post/v1.0/post-\(postInfo.postID)",
                    params: ["fieldSet": "postV1", "gcc": gcc],
                    auth: &auth
                )
            } catch WeverseResolverError.loginRequired, WeverseResolverError.noAccess {
                // Token invalid or community not joined -> try public /preview endpoint before giving up
                var anonAuth = AuthContext(accessToken: nil, refreshToken: nil, deviceID: auth.deviceID)
                postJSON = try await callWeverseAPI(
                    path: "/post/v1.0/post-\(postInfo.postID)/preview",
                    params: ["fieldSet": "postV1", "gcc": gcc],
                    auth: &anonAuth
                )
                auth = anonAuth
            }
        } else {
            postJSON = try await callWeverseAPI(
                path: "/post/v1.0/post-\(postInfo.postID)/preview",
                params: ["fieldSet": "postV1", "gcc": gcc],
                auth: &auth
            )
        }

        let ext = postJSON["extension"] as? [String: Any] ?? [:]
        let mediaInfo = ext["mediaInfo"] as? [String: Any] ?? [:]
        let communityID = stringID((postJSON["community"] as? [String: Any])?["communityId"])
        let title = firstNonEmpty(
            mediaInfo["title"] as? String,
            postJSON["title"] as? String,
            (postJSON["author"] as? [String: Any])?["profileName"] as? String
        ) ?? "Weverse Live"

        // Handle Weverse /media/ posts that embed a YouTube video
        if let mediaType = (mediaInfo["mediaType"] as? String)?.lowercased(),
           mediaType == "youtube",
           let ytDict = ext["youtube"] as? [String: Any],
           let ytID = ytDict["youtubeVideoId"] as? String,
           !ytID.isEmpty {
            return .youtubeRedirect(videoID: ytID, title: title)
        }

        guard let videoDict = ext["video"] as? [String: Any] else {
            throw WeverseResolverError.noPlayableStream("此貼文沒有影片或直播資料")
        }

        let apiVideoID = stringID(videoDict["videoId"])
        let videoType = (videoDict["type"] as? String ?? "").uppercased()
        let videoStatus = (videoDict["status"] as? String ?? "").uppercased()
        let isMembershipOnly = (postJSON["membershipOnly"] as? Bool)
            ?? (videoDict["membershipOnly"] as? Bool)
            ?? false

        // Determine live status identically to Weverse 3 / yt-dlp
        let liveToVod = (videoDict["liveToVod"] as? Bool) ?? false
        let hasInfraVideo = stringID(videoDict["infraVideoId"])?.isEmpty == false
        let liveStatus: String
        if videoType == "LIVE" {
            switch videoStatus {
            case "ONAIR": liveStatus = "is_live"
            case "DONE": liveStatus = (liveToVod && hasInfraVideo) ? "vod" : "post_live"
            case "STANDBY", "DELAY": liveStatus = "is_upcoming"
            default: liveStatus = "is_live"
            }
        } else {
            liveStatus = "vod"
        }

        if liveStatus == "is_upcoming" {
            throw WeverseResolverError.upcomingLive
        }

        if liveStatus == "post_live" {
            throw WeverseResolverError.postLiveProcessing
        }

        // 2A. Real-time ON-AIR Weverse Live -> /video/v1.3/lives/{videoId}/playInfo (with communityId + gcc!)
        if liveStatus == "is_live" {
            guard let apiVideoID, !apiVideoID.isEmpty else {
                throw WeverseResolverError.noPlayableStream("缺少直播 videoId")
            }
            var liveParams: [String: String] = [
                "gcc": gcc,
                "preview.format": "json",
                "preview.version": "v2"
            ]
            if let communityID {
                liveParams["communityId"] = communityID
            }

            let playInfo = try await callWeverseAPI(
                path: "/video/v1.3/lives/\(apiVideoID)/playInfo",
                params: liveParams,
                auth: &auth
            )

            guard let hlsURL = extractLiveHLSURL(from: playInfo) else {
                throw WeverseResolverError.noPlayableStream("playInfo 未包含可用 HLS 直播串流")
            }

            let source = StreamSource(
                masterURL: hlsURL,
                pageURL: canonicalPage,
                title: title,
                kind: .hls,
                isLive: true,
                initialSeekSeconds: 0,
                poToken: nil,
                authToken: auth.accessToken,
                cookiesHeader: auth.accessToken.map { "we2_access_token=\($0)" },
                userAgent: webUserAgent,
                referer: "https://weverse.io/",
                isVerifiedMainStream: true
            )
            return .stream(source)
        }

        // 2B. Weverse Live Replay / VOD -> v1.2 (or v1.1) inKey -> Naver rmcnmv/vod/play/v2.0
        guard let apiVideoID, !apiVideoID.isEmpty,
              let infraVideoID = stringID(videoDict["infraVideoId"]), !infraVideoID.isEmpty else {
            throw WeverseResolverError.noPlayableStream("缺少回放影片識別碼")
        }

        var inKeyParams: [String: String] = ["gcc": gcc]
        if let communityID {
            inKeyParams["communityId"] = communityID
        }

        let inKeyResp: [String: Any]
        do {
            inKeyResp = try await callWeverseAPI(
                path: "/video/v1.2/vod/\(apiVideoID)/inKey",
                params: inKeyParams,
                postBody: Data("{}".utf8),
                auth: &auth
            )
        } catch {
            inKeyResp = try await callWeverseAPI(
                path: "/video/v1.1/vod/\(apiVideoID)/inKey",
                params: ["preview": "false"],
                postBody: Data("{}".utf8),
                auth: &auth
            )
        }

        guard let inKey = firstNonEmpty(
            inKeyResp["inKey"] as? String,
            inKeyResp["previewInKey"] as? String
        ) else {
            throw WeverseResolverError.noPlayableStream("無法取得回放播放金鑰 (inKey)")
        }

        let serviceID = stringID(videoDict["serviceId"]) ?? "2070"
        let vodJSON = try await fetchNaverRMCNMVPlayback(
            infraVideoID: infraVideoID,
            inKey: inKey,
            serviceID: serviceID,
            isPrivate: isMembershipOnly
        )

        // Prefer direct progressive MP4 (<= 1080p) for smooth VODAudioTapScout seeking & zero proxy overhead
        if let mp4URL = extractBestRMCNMVMP4(from: vodJSON) {
            let source = StreamSource(
                masterURL: mp4URL,
                pageURL: canonicalPage,
                title: title,
                kind: .directMedia,
                isLive: false,
                initialSeekSeconds: max(0, initialSeekSeconds),
                poToken: nil,
                cookiesHeader: nil,
                userAgent: webUserAgent,
                referer: "https://weverse.io/",
                isVerifiedMainStream: true
            )
            return .stream(source)
        }

        // Fallback to HLS manifest with signed `keys` query parameters (e.g. `__gda__=...`)
        if let hlsURL = extractRMCNMVHLS(from: vodJSON) {
            let source = StreamSource(
                masterURL: hlsURL,
                pageURL: canonicalPage,
                title: title,
                kind: .hls,
                isLive: false,
                initialSeekSeconds: max(0, initialSeekSeconds),
                poToken: nil,
                authToken: auth.accessToken,
                cookiesHeader: auth.accessToken.map { "we2_access_token=\($0)" },
                userAgent: webUserAgent,
                referer: "https://weverse.io/",
                isVerifiedMainStream: true
            )
            return .stream(source)
        }

        let providerName = (((vodJSON["meta"] as? [String: Any])?["provider"] as? [String: Any])?["name"] as? String)?.lowercased()
        if providerName == "drm" {
            throw WeverseResolverError.drmProtected
        }

        throw WeverseResolverError.noPlayableStream("回放清單無可用畫質格式")
    }

    // MARK: - Weverse Web v3.20.5 Signed API Client (HMAC-SHA1, Alphabetically Sorted Query)

    private static func callWeverseAPI(
        path: String,
        params: [String: String] = [:],
        postBody: Data? = nil,
        auth: inout AuthContext
    ) async throws -> [String: Any] {
        var merged: [String: String] = [
            "appId": appID,
            "language": "en",
            "os": "WEB",
            "platform": "WEB",
            "wpf": "pc"
        ]
        for (k, v) in params {
            merged[k] = v
        }

        let sortedQuery = merged
            .sorted { $0.key < $1.key }
            .map { "\(percentEncodeQueryValue($0.key))=\(percentEncodeQueryValue($0.value))" }
            .joined(separator: "&")
        let apiPath = "\(path)?\(sortedQuery)"

        for attempt in 0..<2 {
            let wmsgpad = Int64(Date().timeIntervalSince1970 * 1000.0)
            let wmd = computeWMD(apiPath: apiPath, wmsgpad: wmsgpad)
            let encodedWMD = percentEncodeQueryValue(wmd)
            let fullURLString = "\(gatewayBaseV3)\(apiPath)&wmd=\(encodedWMD)&wmsgpad=\(wmsgpad)"

            guard let url = URL(string: fullURLString) else {
                throw WeverseResolverError.invalidURL
            }

            var req = URLRequest(url: url)
            req.httpMethod = postBody != nil ? "POST" : "GET"
            req.timeoutInterval = 12
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            req.setValue("https://weverse.io", forHTTPHeaderField: "Origin")
            req.setValue("https://weverse.io/", forHTTPHeaderField: "Referer")
            req.setValue(webUserAgent, forHTTPHeaderField: "User-Agent")
            req.setValue(auth.deviceID, forHTTPHeaderField: "WEV-device-Id")
            req.setValue(timezoneID, forHTTPHeaderField: "WEV-timezone-id")
            if let token = auth.accessToken, !token.isEmpty {
                req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            }
            if let postBody {
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                req.httpBody = postBody
            }

            let (data, resp) = try await URLSession.shared.data(for: req)
            let status = (resp as? HTTPURLResponse)?.statusCode ?? 0

            if (200..<300).contains(status) {
                guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    throw WeverseResolverError.apiFailed("回應非有效 JSON")
                }
                return json
            }

            if status == 401 && attempt == 0, let refresh = auth.refreshToken, !refresh.isEmpty {
                if let refreshed = try? await refreshAccessToken(refreshToken: refresh, currentAccess: auth.accessToken) {
                    auth.accessToken = refreshed.accessToken
                    if let newRefresh = refreshed.refreshToken {
                        auth.refreshToken = newRefresh
                    }
                    continue
                }
                throw WeverseResolverError.loginRequired
            }

            if status == 401 {
                throw WeverseResolverError.loginRequired
            }
            if status == 403 {
                throw auth.accessToken != nil ? WeverseResolverError.noAccess : WeverseResolverError.loginRequired
            }

            let snippet = String(data: data.prefix(160), encoding: .utf8) ?? ""
            throw WeverseResolverError.apiFailed("HTTP \(status) \(snippet)")
        }

        throw WeverseResolverError.loginRequired
    }

    private static func refreshAccessToken(
        refreshToken: String,
        currentAccess: String?
    ) async throws -> (accessToken: String, refreshToken: String?) {
        guard let url = URL(string: "\(accountAPIBase)/api/v1/token/refresh") else {
            throw WeverseResolverError.loginRequired
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 10
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("https://weverse.io", forHTTPHeaderField: "Origin")
        req.setValue("https://weverse.io/", forHTTPHeaderField: "Referer")
        req.setValue(oauthAppSecret, forHTTPHeaderField: "X-ACC-APP-SECRET")
        req.setValue("weverse", forHTTPHeaderField: "X-ACC-SERVICE-ID")
        req.setValue(UUID().uuidString, forHTTPHeaderField: "X-ACC-TRACE-ID")
        if let currentAccess, !currentAccess.isEmpty {
            req.setValue("Bearer \(currentAccess)", forHTTPHeaderField: "Authorization")
        }
        req.httpBody = try JSONSerialization.data(withJSONObject: ["refreshToken": refreshToken])

        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let newAccess = json["accessToken"] as? String, !newAccess.isEmpty else {
            throw WeverseResolverError.loginRequired
        }
        return (newAccess, json["refreshToken"] as? String)
    }

    private static func fetchNaverRMCNMVPlayback(
        infraVideoID: String,
        inKey: String,
        serviceID: String,
        isPrivate: Bool
    ) async throws -> [String: Any] {
        var comps = URLComponents(string: "https://global.apis.naver.com/rmcnmv/rmcnmv/vod/play/v2.0/\(infraVideoID)")
        comps?.queryItems = [
            URLQueryItem(name: "key", value: inKey),
            URLQueryItem(name: "sid", value: serviceID),
            URLQueryItem(name: "pid", value: UUID().uuidString),
            URLQueryItem(name: "nonce", value: String(Int64(Date().timeIntervalSince1970 * 1000.0))),
            URLQueryItem(name: "devt", value: "html5_pc"),
            URLQueryItem(name: "prv", value: isPrivate ? "Y" : "N"),
            URLQueryItem(name: "aup", value: "N"),
            URLQueryItem(name: "stpb", value: "N"),
            URLQueryItem(name: "cpl", value: "en"),
            URLQueryItem(name: "env", value: "prod"),
            URLQueryItem(name: "lc", value: "en"),
            URLQueryItem(name: "adi", value: "[{\"adSystem\":\"null\"}]"),
            URLQueryItem(name: "adu", value: "/")
        ]
        guard let url = comps?.url else {
            throw WeverseResolverError.invalidURL
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 12
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("https://weverse.io", forHTTPHeaderField: "Origin")
        req.setValue("https://weverse.io/", forHTTPHeaderField: "Referer")
        req.setValue(webUserAgent, forHTTPHeaderField: "User-Agent")

        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
            throw WeverseResolverError.apiFailed("VOD 串流查詢失敗 HTTP \(status)")
        }
        return json
    }

    // MARK: - Playback JSON Extractors

    /// Extracts HLS `.m3u8` URL from Weverse live `playInfo` (`lipPlayback`, `playback`, or `previewPlayback`).
    static func extractLiveHLSURL(from playInfo: [String: Any]) -> URL? {
        let root = (playInfo["data"] as? [String: Any]) ?? playInfo
        for field in ["lipPlayback", "playback", "previewPlayback"] {
            guard let raw = root[field] else { continue }
            var playbackDict: [String: Any]?
            if let rawStr = raw as? String,
               let rawData = rawStr.data(using: .utf8),
               let parsed = try? JSONSerialization.jsonObject(with: rawData) as? [String: Any] {
                playbackDict = parsed
            } else if let nested = raw as? [String: Any] {
                playbackDict = nested
            }

            if let mediaList = playbackDict?["media"] as? [[String: Any]] {
                var standardHLS: [URL] = []
                var lowLatencyHLS: [URL] = []

                for item in mediaList {
                    let proto = (item["protocol"] as? String ?? "").uppercased()
                    let mediaID = (item["mediaId"] as? String ?? "").uppercased()
                    let latency = (item["latency"] as? String ?? "").lowercased()
                    guard let pathStr = item["path"] as? String, let url = URL(string: pathStr) else { continue }
                    if proto == "HLS" {
                        if latency == "lowlatency" || mediaID.contains("LLHLS") || pathStr.lowercased().contains("llhls") {
                            lowLatencyHLS.append(url)
                        } else {
                            standardHLS.append(url)
                        }
                    } else if proto.contains("HLS") || pathStr.lowercased().contains(".m3u8") {
                        lowLatencyHLS.append(url)
                    }
                }
                if let best = standardHLS.first ?? lowLatencyHLS.first {
                    return best
                }
            }

            if let dict = playbackDict, let found = findFirstM3U8URL(in: dict) {
                return found
            }
        }

        return findFirstM3U8URL(in: playInfo)
    }

    private static func extractBestRMCNMVMP4(from vodJSON: [String: Any]) -> URL? {
        guard let videos = vodJSON["videos"] as? [String: Any],
              let list = videos["list"] as? [[String: Any]] else { return nil }

        var candidates: [(url: URL, height: Int)] = []
        for item in list {
            guard let src = item["source"] as? String, let url = URL(string: src) else { continue }
            let enc = item["encodingOption"] as? [String: Any]
            let height = (enc?["height"] as? Int) ?? 360
            candidates.append((url, height))
        }
        guard !candidates.isEmpty else { return nil }
        let capped = candidates.filter { $0.height <= 1080 }
        let pool = capped.isEmpty ? candidates : capped
        return pool.max(by: { $0.height < $1.height })?.url
    }

    private static func extractRMCNMVHLS(from vodJSON: [String: Any]) -> URL? {
        guard let streams = vodJSON["streams"] as? [[String: Any]] else { return nil }
        for stream in streams {
            let type = (stream["type"] as? String ?? "").uppercased()
            guard type == "HLS",
                  let src = stream["source"] as? String,
                  var comps = URLComponents(string: src) else { continue }

            var items = comps.queryItems ?? []
            if let keys = stream["keys"] as? [[String: Any]] {
                for key in keys {
                    if (key["type"] as? String)?.lowercased() == "param",
                       let name = key["name"] as? String, !name.isEmpty {
                        let val = key["value"] as? String ?? ""
                        items.append(URLQueryItem(name: name, value: val))
                    }
                }
            }
            if !items.isEmpty {
                comps.queryItems = items
            }
            if let url = comps.url {
                return url
            }
        }
        return nil
    }

    private static func findFirstM3U8URL(in value: Any, depth: Int = 0) -> URL? {
        guard depth < 8 else { return nil }
        if let s = value as? String {
            let lower = s.lowercased()
            if lower.hasPrefix("http") && lower.contains(".m3u8"), let u = URL(string: s) {
                return u
            }
            if s.hasPrefix("{"), let d = s.data(using: .utf8),
               let nested = try? JSONSerialization.jsonObject(with: d) {
                return findFirstM3U8URL(in: nested, depth: depth + 1)
            }
            return nil
        }
        if let dict = value as? [String: Any] {
            for (_, v) in dict {
                if let u = findFirstM3U8URL(in: v, depth: depth + 1) { return u }
            }
        } else if let arr = value as? [Any] {
            for item in arr {
                if let u = findFirstM3U8URL(in: item, depth: depth + 1) { return u }
            }
        }
        return nil
    }

    // MARK: - Helpers

    private static func computeWMD(apiPath: String, wmsgpad: Int64) -> String {
        let prefix255 = String(apiPath.prefix(255))
        let payload = "\(prefix255)\(wmsgpad)"
        let key = SymmetricKey(data: Data(signingKeyV3.utf8))
        let mac = HMAC<Insecure.SHA1>.authenticationCode(for: Data(payload.utf8), using: key)
        return Data(mac).base64EncodedString()
    }

    private static func percentEncodeQueryValue(_ raw: String) -> String {
        raw.addingPercentEncoding(withAllowedCharacters: rfc3986Unreserved) ?? raw
    }

    private static func stringID(_ value: Any?) -> String? {
        if let s = value as? String, !s.isEmpty { return s }
        if let n = value as? Int { return String(n) }
        if let n = value as? Int64 { return String(n) }
        if let n = value as? NSNumber { return n.stringValue }
        return nil
    }

    private static func firstNonEmpty(_ values: String?...) -> String? {
        for v in values {
            if let trimmed = v?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
                return trimmed
            }
        }
        return nil
    }
}
