import Foundation

enum YouTubeResolverError: LocalizedError {
    case invalidVideoID
    case apiFailed(String)
    case noPlayableStream(String)

    var errorDescription: String? {
        switch self {
        case .invalidVideoID: return "無法從網址解析 YouTube 影片 ID"
        case .apiFailed(let msg): return "YouTube 串流解析失敗：\(msg)"
        case .noPlayableStream(let msg): return "找不到可播放的串流格式：\(msg)"
        }
    }
}

/// Resolves YouTube Live streams (HLS .m3u8) and regular VOD videos (HLS or progressive MP4)
/// directly via YouTube Innertube API using iOS / MWEB client contexts.
enum YouTubeStreamResolver {
    private static let iosUserAgent =
        "com.google.ios.youtube/19.45.4 (iPhone16,2; U; CPU iOS 18_1_1 like Mac OS X;)"

    static func resolve(
        videoID: String,
        pageURL: URL?,
        initialSeekSeconds: Double = 0,
        poToken: String? = nil,
        cookiesHeader: String?,
        fallbackUserAgent: String
    ) async throws -> StreamSource {
        guard !videoID.isEmpty else { throw YouTubeResolverError.invalidVideoID }

        var iosBody: [String: Any] = [
            "videoId": videoID,
            "contentCheckOk": true,
            "racyCheckOk": true,
            "context": [
                "client": [
                    "clientName": "IOS",
                    "clientVersion": "19.45.4",
                    "deviceMake": "Apple",
                    "deviceModel": "iPhone16,2",
                    "osName": "iPhone",
                    "osVersion": "18.1.1.22B91",
                    "hl": "zh-TW",
                    "gl": "TW",
                    "utcOffsetMinutes": 480
                ]
            ]
        ]

        var embeddedBody: [String: Any] = [
            "videoId": videoID,
            "contentCheckOk": true,
            "racyCheckOk": true,
            "context": [
                "client": [
                    "clientName": "WEB_EMBEDDED_PLAYER",
                    "clientVersion": "1.20250101.00.00",
                    "hl": "zh-TW",
                    "gl": "TW"
                ],
                "thirdParty": [
                    "embedUrl": "https://www.youtube.com/"
                ]
            ]
        ]

        var mwebBody: [String: Any] = [
            "videoId": videoID,
            "contentCheckOk": true,
            "racyCheckOk": true,
            "context": [
                "client": [
                    "clientName": "MWEB",
                    "clientVersion": "2.20250101.00.00",
                    "hl": "zh-TW",
                    "gl": "TW"
                ]
            ]
        ]

        if let pot = poToken, !pot.isEmpty {
            let integrity: [String: Any] = ["poToken": pot]
            iosBody["serviceIntegrityDimensions"] = integrity
            embeddedBody["serviceIntegrityDimensions"] = integrity
            mwebBody["serviceIntegrityDimensions"] = integrity
        }

        let clients: [(name: String, body: [String: Any], ua: String)] = [
            (name: "IOS", body: iosBody, ua: iosUserAgent),
            (name: "WEB_EMBEDDED", body: embeddedBody, ua: fallbackUserAgent),
            (name: "MWEB", body: mwebBody, ua: fallbackUserAgent)
        ]

        var lastErrorMsg = "未收到串流資料"

        for client in clients {
            do {
                if let source = try await queryInnertube(
                    videoID: videoID,
                    clientName: client.name,
                    payload: client.body,
                    userAgent: client.ua,
                    pageURL: pageURL,
                    initialSeekSeconds: initialSeekSeconds,
                    poToken: poToken,
                    cookiesHeader: cookiesHeader
                ) {
                    return source
                }
            } catch {
                lastErrorMsg = "[\(client.name)] \(error.localizedDescription)"
            }
        }

        throw YouTubeResolverError.noPlayableStream(lastErrorMsg)
    }

    private static func queryInnertube(
        videoID: String,
        clientName: String,
        payload: [String: Any],
        userAgent: String,
        pageURL: URL?,
        initialSeekSeconds: Double,
        poToken: String?,
        cookiesHeader: String?
    ) async throws -> StreamSource? {
        guard let endpoint = URL(string: "https://www.youtube.com/youtubei/v1/player?prettyPrint=false") else {
            return nil
        }

        var req = URLRequest(url: endpoint)
        req.httpMethod = "POST"
        req.timeoutInterval = 12
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("https://www.youtube.com", forHTTPHeaderField: "Origin")
        req.setValue("https://www.youtube.com/watch?v=\(videoID)", forHTTPHeaderField: "Referer")
        if let cookiesHeader, !cookiesHeader.isEmpty {
            req.setValue(cookiesHeader, forHTTPHeaderField: "Cookie")
        }
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, resp) = try await URLSession.shared.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw YouTubeResolverError.apiFailed("HTTP \(http.statusCode)")
        }

        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw YouTubeResolverError.apiFailed("回應非有效 JSON")
        }

        let playability = json["playabilityStatus"] as? [String: Any]
        let status = playability?["status"] as? String ?? ""
        if status != "OK" && !status.isEmpty {
            let reason = playability?["reason"] as? String ?? status
            throw YouTubeResolverError.apiFailed(reason)
        }

        let details = json["videoDetails"] as? [String: Any]
        let title = (details?["title"] as? String) ?? "YouTube 影片"
        let isLive = (details?["isLive"] as? Bool) ?? (details?["isLiveContent"] as? Bool ?? false)

        guard let streamingData = json["streamingData"] as? [String: Any] else {
            return nil
        }

        // 1. Prefer HLS manifest URL (live streams + Apple-native HLS VODs)
        if let hlsStr = streamingData["hlsManifestUrl"] as? String,
           let hlsURL = URL(string: hlsStr) {
            return StreamSource(
                masterURL: hlsURL,
                pageURL: pageURL ?? URL(string: "https://m.youtube.com/watch?v=\(videoID)"),
                title: title,
                kind: .hls,
                isLive: isLive,
                initialSeekSeconds: initialSeekSeconds,
                poToken: poToken,
                cookiesHeader: cookiesHeader,
                userAgent: userAgent,
                referer: "https://www.youtube.com/"
            )
        }

        // 2. Check hlsFormats array if present
        if let hlsFormats = streamingData["hlsFormats"] as? [[String: Any]],
           let bestHLS = hlsFormats.compactMap({ $0["url"] as? String }).compactMap(URL.init(string:)).last {
            return StreamSource(
                masterURL: bestHLS,
                pageURL: pageURL ?? URL(string: "https://m.youtube.com/watch?v=\(videoID)"),
                title: title,
                kind: .hls,
                isLive: isLive,
                initialSeekSeconds: initialSeekSeconds,
                poToken: poToken,
                cookiesHeader: cookiesHeader,
                userAgent: userAgent,
                referer: "https://www.youtube.com/"
            )
        }

        // 3. Fallback to progressive MP4 formats (audio + video muxed, great for regular YouTube VODs!)
        if let formats = streamingData["formats"] as? [[String: Any]] {
            let candidates: [(url: URL, height: Int)] = formats.compactMap { fmt in
                guard let urlStr = fmt["url"] as? String,
                      let url = URL(string: urlStr) else { return nil }
                let mime = (fmt["mimeType"] as? String ?? "").lowercased()
                guard mime.contains("mp4") else { return nil }
                let height = fmt["height"] as? Int ?? 360
                return (url, height)
            }
            if let best = candidates.max(by: { $0.height < $1.height }) {
                return StreamSource(
                    masterURL: best.url,
                    pageURL: pageURL ?? URL(string: "https://m.youtube.com/watch?v=\(videoID)"),
                    title: title,
                    kind: .directMedia,
                    isLive: false,
                    initialSeekSeconds: initialSeekSeconds,
                    poToken: poToken,
                    cookiesHeader: cookiesHeader,
                    userAgent: userAgent,
                    referer: "https://www.youtube.com/"
                )
            }
        }

        return nil
    }
}
