import Foundation
import Network

/// Loopback-only (`127.0.0.1`) HTTP server that serves time-shifted HLS playlists
/// and synchronized live WebVTT subtitle tracks directly to AVPlayer without video transcoding.
final class LocalHLSProxyServer {
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "com.cuelag.localproxy", qos: .userInitiated, attributes: .concurrent)

    private let stateLock = NSLock()
    private var port: UInt16 = 0
    private var masterPlaylistContent: String = ""
    private var upstreamPlaylists: [Int: URL] = [:]
    private var upstreamHeaders: [String: String] = [:]
    private var keyAuthHeaders: [String: String] = [:]
    private var keyProxyIDs: [URL: String] = [:]
    private var keyProxyURLs: [String: URL] = [:]
    private var cachedKeyBytes: [String: Data] = [:]
    private var loggedServedKeys: Set<String> = []
    private var segmentHistory: [Int: [HLSMediaSegment]] = [:]
    private var targetDurations: [Int: Int] = [:]
    private var playlistVersions: [Int: Int] = [:]
    private var endedPlaylists: Set<Int> = []
    private var primaryTimelinePlaylistID: Int = 0
    private var delaySeconds: Double = 10.0
    private var storedMasterPlaylist: HLSMasterPlaylist?
    private var storedSingleMediaURL: URL?
    private var storedLanguageCode: String = "zh-Hant"
    private var qualityPreference: StreamQualityPreference = .highest
    /// Monotonic delayed live edge sequence shared across ALL video variants and subtitles.m3u8
    /// so AVPlayer NEVER sees the live edge regress or stall on duplicate final segments!
    private var publishedEndSeq: Int?
    private var poToken: String?
    var onProxyLog: ((String) -> Void)?

    private let subtitleStore: SubtitleStore
    private let urlSession: URLSession

    init(subtitleStore: SubtitleStore) {
        self.subtitleStore = subtitleStore
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 10
        cfg.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        self.urlSession = URLSession(configuration: cfg)
    }

    var baseURL: URL? {
        stateLock.lock()
        let currentPort = port
        stateLock.unlock()
        guard currentPort > 0 else { return nil }
        return URL(string: "http://127.0.0.1:\(currentPort)")
    }

    func setDelaySeconds(_ seconds: Double) {
        stateLock.lock()
        delaySeconds = max(2.0, min(40.0, seconds))
        stateLock.unlock()
    }

    private final class OnceGate: @unchecked Sendable {
        private let lock = NSLock()
        private var claimed = false

        func tryClaim() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if claimed { return false }
            claimed = true
            return true
        }
    }

    private var lastRefreshDate: [Int: Date] = [:]
    private var backgroundPollerTask: Task<Void, Never>?
    private var loggedFirstServePlaylists: Set<Int> = []

    func start() async throws -> URL {
        stop()

        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)

        let newListener = try NWListener(using: params)
        self.listener = newListener

        return try await withCheckedThrowingContinuation { continuation in
            let gate = OnceGate()

            newListener.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    if let assignedPort = newListener.port?.rawValue {
                        self.stateLock.lock()
                        self.port = assignedPort
                        self.stateLock.unlock()
                        if gate.tryClaim() {
                            continuation.resume(returning: URL(string: "http://127.0.0.1:\(assignedPort)")!)
                        }
                    }
                case .failed(let err):
                    if gate.tryClaim() {
                        continuation.resume(throwing: err)
                    }
                default:
                    break
                }
            }

            newListener.newConnectionHandler = { [weak self] connection in
                self?.accept(connection)
            }

            newListener.start(queue: queue)
        }
    }

    func stop() {
        backgroundPollerTask?.cancel()
        backgroundPollerTask = nil
        listener?.cancel()
        listener = nil
        stateLock.lock()
        port = 0
        masterPlaylistContent = ""
        storedMasterPlaylist = nil
        storedSingleMediaURL = nil
        upstreamPlaylists.removeAll()
        keyAuthHeaders.removeAll()
        keyProxyIDs.removeAll()
        keyProxyURLs.removeAll()
        cachedKeyBytes.removeAll()
        loggedServedKeys.removeAll()
        segmentHistory.removeAll()
        targetDurations.removeAll()
        playlistVersions.removeAll()
        endedPlaylists.removeAll()
        lastRefreshDate.removeAll()
        loggedFirstServePlaylists.removeAll()
        publishedEndSeq = nil
        poToken = nil
        stateLock.unlock()
    }

    /// Configures the proxy with either a parsed multivariant master playlist or a single media playlist.
    func configure(
        masterPlaylist: HLSMasterPlaylist?,
        singleMediaURL: URL?,
        primaryAudioPlaylistID: Int,
        headers: [String: String],
        keyAuthHeaders: [String: String] = [:],
        poToken: String? = nil,
        languageCode: String,
        quality: StreamQualityPreference = .highest
    ) {
        stateLock.lock()
        defer { stateLock.unlock() }

        upstreamHeaders = headers
        self.keyAuthHeaders = keyAuthHeaders
        self.poToken = poToken
        storedMasterPlaylist = masterPlaylist
        storedSingleMediaURL = singleMediaURL
        storedLanguageCode = languageCode
        qualityPreference = quality

        upstreamPlaylists.removeAll()
        keyProxyIDs.removeAll()
        keyProxyURLs.removeAll()
        cachedKeyBytes.removeAll()
        loggedServedKeys.removeAll()
        segmentHistory.removeAll()
        targetDurations.removeAll()
        playlistVersions.removeAll()
        endedPlaylists.removeAll()
        lastRefreshDate.removeAll()
        loggedFirstServePlaylists.removeAll()
        publishedEndSeq = nil
        primaryTimelinePlaylistID = primaryAudioPlaylistID

        var nextID = 0
        if let master = masterPlaylist {
            for audio in master.audioRenditions {
                upstreamPlaylists[nextID] = audio.uri
                nextID += 1
            }
            for variant in master.variants {
                upstreamPlaylists[nextID] = variant.uri
                nextID += 1
            }
        } else if let mediaURL = singleMediaURL {
            upstreamPlaylists[0] = mediaURL
            primaryTimelinePlaylistID = 0
        }

        rebuildMasterPlaylistContentLocked()
    }

    /// Pre-seeds an authenticated 16-byte AES-128 key fetched by the ahead-of-playback pipeline
    /// so AVPlayer receives it immediately from local loopback cache with zero extra auth latency.
    func seedDecryptionKey(uri: URL, data: Data) {
        stateLock.lock()
        let id = proxyKeyIDLocked(for: uri)
        cachedKeyBytes[id] = data
        stateLock.unlock()
    }

    private func proxyKeyIDLocked(for uri: URL) -> String {
        if let existing = keyProxyIDs[uri] {
            return existing
        }
        let id = "key_\(keyProxyIDs.count)"
        keyProxyIDs[uri] = id
        keyProxyURLs[id] = uri
        return id
    }

    private func resolveDecryptionKey(keyID: String) async -> Data? {
        stateLock.lock()
        if let cached = cachedKeyBytes[keyID] {
            let firstServe = !loggedServedKeys.contains(keyID)
            if firstServe { loggedServedKeys.insert(keyID) }
            stateLock.unlock()
            if firstServe {
                onProxyLog?("本機代理已交付 AES-128 金鑰（/\(keyID)，16 bytes）給 AVPlayer")
            }
            return cached
        }
        let upstreamURL = keyProxyURLs[keyID]
        let authHdrs = keyAuthHeaders.isEmpty ? upstreamHeaders : keyAuthHeaders
        stateLock.unlock()

        guard let upstreamURL else { return nil }
        var req = URLRequest(url: upstreamURL)
        for (k, v) in authHdrs {
            req.setValue(v, forHTTPHeaderField: k)
        }
        do {
            let (data, resp) = try await urlSession.data(for: req)
            guard let http = resp as? HTTPURLResponse else { return nil }
            guard (200..<300).contains(http.statusCode), data.count == 16 else {
                onProxyLog?("本機代理取得 AES 金鑰失敗（HTTP \(http.statusCode)，\(data.count) bytes）")
                return nil
            }
            stateLock.lock()
            cachedKeyBytes[keyID] = data
            let firstServe = !loggedServedKeys.contains(keyID)
            if firstServe { loggedServedKeys.insert(keyID) }
            stateLock.unlock()
            if firstServe {
                onProxyLog?("本機代理已驗證並快取 AES-128 金鑰（/\(keyID)，16 bytes）")
            }
            return data
        } catch {
            onProxyLog?("本機代理取得 AES 金鑰例外：\(error.localizedDescription)")
            return nil
        }
    }

    func setQualityPreference(_ quality: StreamQualityPreference) {
        stateLock.lock()
        qualityPreference = quality
        loggedFirstServePlaylists.removeAll()
        rebuildMasterPlaylistContentLocked()
        stateLock.unlock()
    }

    private func variantShortSideHeight(_ resolution: String?) -> Int? {
        guard let resolution else { return nil }
        let parts = resolution.lowercased().split(separator: "x")
        guard parts.count == 2, let w = Int(parts[0]), let h = Int(parts[1]), w > 0, h > 0 else {
            return nil
        }
        return min(w, h)
    }

    private func selectVariants(from variants: [HLSStreamVariant], preference: StreamQualityPreference) -> [(index: Int, variant: HLSStreamVariant)] {
        let indexed = variants.enumerated().map { (index: $0.offset, variant: $0.element) }
        guard indexed.count > 1, preference != .auto else { return indexed }

        switch preference {
        case .auto:
            return indexed
        case .highest:
            if let best = indexed.max(by: { a, b in
                let ha = variantShortSideHeight(a.variant.resolution) ?? 0
                let hb = variantShortSideHeight(b.variant.resolution) ?? 0
                if ha != hb { return ha < hb }
                return a.variant.bandwidth < b.variant.bandwidth
            }) {
                return [best]
            }
            return indexed
        case .p720:
            let cap = 720
            let within = indexed.filter { (variantShortSideHeight($0.variant.resolution) ?? 0) <= cap }
            let pool = within.isEmpty ? indexed : within
            if let best = pool.max(by: { a, b in
                let ha = variantShortSideHeight(a.variant.resolution) ?? 0
                let hb = variantShortSideHeight(b.variant.resolution) ?? 0
                if ha != hb { return ha < hb }
                return a.variant.bandwidth < b.variant.bandwidth
            }) {
                return [best]
            }
            return indexed
        case .p480:
            let cap = 480
            let within = indexed.filter { (variantShortSideHeight($0.variant.resolution) ?? 0) <= cap }
            let pool = within.isEmpty ? indexed : within
            if let best = pool.max(by: { a, b in
                let ha = variantShortSideHeight(a.variant.resolution) ?? 0
                let hb = variantShortSideHeight(b.variant.resolution) ?? 0
                if ha != hb { return ha < hb }
                return a.variant.bandwidth < b.variant.bandwidth
            }) {
                return [best]
            }
            return indexed
        }
    }

    private func rebuildMasterPlaylistContentLocked() {
        var outLines: [String] = []
        outLines.append("#EXTM3U")
        outLines.append("#EXT-X-VERSION:6")
        outLines.append("#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID=\"cuelag-subs\",NAME=\"CueLag 字幕\",DEFAULT=YES,AUTOSELECT=YES,FORCED=NO,LANGUAGE=\"\(storedLanguageCode)\",URI=\"/subtitles.m3u8\"")

        if let master = storedMasterPlaylist {
            // 1. Keep all audio renditions at their stable IDs (0 ..< audioRenditions.count)
            for (idx, audio) in master.audioRenditions.enumerated() {
                let rewritten = replaceURI(in: audio.rawAttributeLine, with: "/playlist/\(idx).m3u8")
                outLines.append(rewritten)
            }

            // 2. Emit selected video variants at their stable IDs (audioRenditions.count + variantIndex)
            let chosen = selectVariants(from: master.variants, preference: qualityPreference)
            for item in chosen {
                let id = master.audioRenditions.count + item.index
                var infLine = item.variant.rawStreamInfLine
                if infLine.contains("SUBTITLES=") {
                    infLine = replaceAttribute(in: infLine, key: "SUBTITLES", newValue: "\"cuelag-subs\"")
                } else {
                    infLine += ",SUBTITLES=\"cuelag-subs\""
                }
                outLines.append(infLine)
                outLines.append("/playlist/\(id).m3u8")
            }
        } else if storedSingleMediaURL != nil {
            outLines.append("#EXT-X-STREAM-INF:BANDWIDTH=2500000,SUBTITLES=\"cuelag-subs\"")
            outLines.append("/playlist/0.m3u8")
        }

        masterPlaylistContent = outLines.joined(separator: "\n") + "\n"
    }

    /// Feeds newly discovered upstream segments for a tracked playlist into the 120s rolling history.
    func ingestSegments(playlistID: Int, mediaPlaylist: HLSMediaPlaylist) {
        stateLock.lock()
        defer { stateLock.unlock() }

        targetDurations[playlistID] = mediaPlaylist.targetDuration
        playlistVersions[playlistID] = mediaPlaylist.version
        if mediaPlaylist.isEnded {
            endedPlaylists.insert(playlistID)
        }

        var existing = segmentHistory[playlistID] ?? []
        var bySeq: [Int: HLSMediaSegment] = Dictionary(uniqueKeysWithValues: existing.map { ($0.sequence, $0) })
        for seg in mediaPlaylist.segments {
            bySeq[seg.sequence] = seg
        }
        existing = bySeq.values.sorted { $0.sequence < $1.sequence }

        // For live streams, retain ~150 seconds of rolling segment references; for VOD, keep all segments
        if !mediaPlaylist.isEnded {
            while existing.count > 80 {
                let totalDur = existing.reduce(0.0) { $0 + $1.duration }
                if totalDur <= 150.0 { break }
                existing.removeFirst()
            }
        }
        segmentHistory[playlistID] = existing

        // Advance the shared monotonic delayed edge whenever ANY live playlist refreshes
        // so video playback NEVER stalls even if the audio translator loop slows down!
        if !mediaPlaylist.isEnded, !existing.isEmpty {
            let computedEnd = computeDelayedEndSeq(from: existing, delay: delaySeconds)
            if let prev = publishedEndSeq {
                publishedEndSeq = max(prev, computedEnd)
            } else {
                publishedEndSeq = computedEnd
            }
        }
    }

    func resetPublishedEdgeForResync() {
        stateLock.lock()
        publishedEndSeq = nil
        loggedFirstServePlaylists.removeAll()
        stateLock.unlock()
    }

    func bufferedDurationSeconds(playlistID: Int) -> Double {
        stateLock.lock()
        defer { stateLock.unlock() }
        let list = segmentHistory[playlistID] ?? []
        return list.reduce(0.0) { $0 + $1.duration }
    }

    /// Returns how many contiguous playable segments are currently ready in the delayed window.
    /// AVPlayer needs at least 3 contiguous segments on initial live startup to avoid immediate stall.
    func delayedWindowSegmentCount(playlistID: Int) -> Int {
        stateLock.lock()
        let history = segmentHistory[playlistID] ?? []
        let delay = delaySeconds
        let isVOD = endedPlaylists.contains(playlistID)
        let sharedEnd = publishedEndSeq
        stateLock.unlock()
        if isVOD { return history.count }
        return selectDelayedWindow(from: history, delay: delay, sharedEndSeq: sharedEnd).count
    }

    /// Keeps ALL video variant playlists continuously refreshed in the background (~1KB .m3u8 text only)
    /// so ABR switches between 480p / 720p / 1080p NEVER hit a sequence gap in segmentHistory!
    func startLiveVariantKeeper(excluding audioPlaylistID: Int) {
        backgroundPollerTask?.cancel()
        backgroundPollerTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.prefetchVideoPlaylists(excluding: audioPlaylistID)
                try? await Task.sleep(nanoseconds: 2_500_000_000)
            }
        }
    }

    func stopLiveVariantKeeper() {
        backgroundPollerTask?.cancel()
        backgroundPollerTask = nil
    }

    /// Pre-warms video variant playlists (lightweight ~1KB .m3u8 text only) during initial live buffering
    /// so every video quality has the exact same delayed segment history when AVPlayer starts!
    func prefetchVideoPlaylists(excluding audioPlaylistID: Int) async {
        stateLock.lock()
        let ids = upstreamPlaylists.keys.filter { $0 != audioPlaylistID }.sorted()
        stateLock.unlock()

        await withTaskGroup(of: Void.self) { group in
            for id in ids {
                group.addTask { [weak self] in
                    await self?.refreshUpstreamPlaylistIfNeeded(playlistID: id, force: true)
                }
            }
        }
    }

    // MARK: - HTTP Connection Handling

    private func accept(_ connection: NWConnection) {
        connection.start(queue: queue)
        receiveHTTPRequest(on: connection, buffer: Data())
    }

    private func receiveHTTPRequest(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, isComplete, error in
            guard let self else {
                connection.cancel()
                return
            }
            if error != nil {
                connection.cancel()
                return
            }

            var accumulated = buffer
            if let data {
                accumulated.append(data)
            }

            if let headerEnd = accumulated.range(of: Data("\r\n\r\n".utf8)) {
                let headerData = accumulated.subdata(in: 0..<headerEnd.lowerBound)
                let requestText = String(data: headerData, encoding: .utf8) ?? ""
                Task {
                    await self.routeHTTPRequest(requestText, on: connection)
                }
            } else if isComplete || accumulated.count > 65536 {
                connection.cancel()
            } else {
                self.receiveHTTPRequest(on: connection, buffer: accumulated)
            }
        }
    }

    private func snapshotMasterPlaylist() -> String {
        stateLock.lock()
        defer { stateLock.unlock() }
        return masterPlaylistContent
    }

    private func snapshotUpstream(playlistID: Int) -> (URL?, [String: String], String?) {
        stateLock.lock()
        defer { stateLock.unlock() }
        return (upstreamPlaylists[playlistID], upstreamHeaders, poToken)
    }

    private func routeHTTPRequest(_ requestText: String, on connection: NWConnection) async {
        let firstLine = requestText.components(separatedBy: "\r\n").first ?? ""
        let parts = firstLine.split(separator: " ")
        guard parts.count >= 2 else {
            sendResponse(connection: connection, status: "400 Bad Request", contentType: "text/plain", body: Data("Bad Request".utf8))
            return
        }

        let method = String(parts[0])
        let rawPath = String(parts[1])
        let pathOnly = rawPath.split(separator: "?").first.map(String.init) ?? rawPath

        if pathOnly == "/health" {
            sendResponse(connection: connection, status: "200 OK", contentType: "text/plain", body: Data("OK".utf8), headOnly: method == "HEAD")
            return
        }

        if pathOnly == "/master.m3u8" {
            let content = snapshotMasterPlaylist()
            sendResponse(
                connection: connection,
                status: "200 OK",
                contentType: "application/vnd.apple.mpegurl",
                body: Data(content.utf8),
                headOnly: method == "HEAD"
            )
            return
        }

        if pathOnly == "/subtitles.m3u8" {
            let vttPlaylist = buildSubtitlePlaylist()
            sendResponse(
                connection: connection,
                status: "200 OK",
                contentType: "application/vnd.apple.mpegurl",
                body: Data(vttPlaylist.utf8),
                headOnly: method == "HEAD"
            )
            return
        }

        if pathOnly.hasPrefix("/subtitles/seg_") && pathOnly.hasSuffix(".vtt") {
            let stripped = pathOnly
                .replacingOccurrences(of: "/subtitles/seg_", with: "")
                .replacingOccurrences(of: ".vtt", with: "")
            if let seq = Int(stripped) {
                let fallbackDur = segmentDuration(forSequence: seq)
                let vtt = subtitleStore.renderWebVTT(forSequence: seq, fallbackDuration: fallbackDur)
                sendResponse(
                    connection: connection,
                    status: "200 OK",
                    contentType: "text/vtt; charset=utf-8",
                    body: Data(vtt.utf8),
                    headOnly: method == "HEAD"
                )
                return
            }
        }

        if pathOnly.hasPrefix("/key/") {
            let keyID = String(pathOnly.dropFirst("/key/".count))
            if let keyData = await resolveDecryptionKey(keyID: keyID) {
                sendResponse(
                    connection: connection,
                    status: "200 OK",
                    contentType: "application/octet-stream",
                    body: keyData,
                    headOnly: method == "HEAD"
                )
                return
            }
            sendResponse(connection: connection, status: "502 Bad Gateway", contentType: "text/plain", body: Data("Key Fetch Failed".utf8))
            return
        }

        if pathOnly.hasPrefix("/playlist/") && pathOnly.hasSuffix(".m3u8") {
            let stripped = pathOnly
                .replacingOccurrences(of: "/playlist/", with: "")
                .replacingOccurrences(of: ".m3u8", with: "")
            if let id = Int(stripped) {
                await refreshUpstreamPlaylistIfNeeded(playlistID: id)
                if let shifted = buildDelayedMediaPlaylist(playlistID: id) {
                    sendResponse(
                        connection: connection,
                        status: "200 OK",
                        contentType: "application/vnd.apple.mpegurl",
                        body: Data(shifted.utf8),
                        headOnly: method == "HEAD"
                    )
                    return
                }
            }
        }

        sendResponse(connection: connection, status: "404 Not Found", contentType: "text/plain", body: Data("Not Found".utf8))
    }

    private func refreshUpstreamPlaylistIfNeeded(playlistID: Int, force: Bool = false) async {
        stateLock.lock()
        let isAlreadyVOD = endedPlaylists.contains(playlistID)
        let recent = lastRefreshDate[playlistID]
        if isAlreadyVOD && !(segmentHistory[playlistID]?.isEmpty ?? true) {
            stateLock.unlock()
            return
        }
        if !force, let recent, Date().timeIntervalSince(recent) < 0.6 {
            stateLock.unlock()
            return
        }
        lastRefreshDate[playlistID] = Date()
        stateLock.unlock()

        let (upstreamURL, headers, token) = snapshotUpstream(playlistID: playlistID)
        guard let upstreamURL else { return }

        let targetURL: URL
        if let token, !token.isEmpty,
           (upstreamURL.host ?? "").lowercased().contains("googlevideo.com"),
           !upstreamURL.absoluteString.contains("pot=") && !upstreamURL.absoluteString.contains("/pot/") {
            let encoded = token.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? token
            let sep = upstreamURL.absoluteString.contains("?") ? "&" : "?"
            targetURL = URL(string: "\(upstreamURL.absoluteString)\(sep)pot=\(encoded)") ?? upstreamURL
        } else {
            targetURL = upstreamURL
        }

        let attemptHeaderSets: [[String: String]] = [
            headers,
            ["User-Agent": "AppleCoreMedia/1.0.0.22B91 (iPhone; U; CPU OS 18_1_1 like Mac OS X; zh_tw)"]
        ]

        for hdrs in attemptHeaderSets {
            var req = URLRequest(url: targetURL)
            for (k, v) in hdrs {
                req.setValue(v, forHTTPHeaderField: k)
            }

            if let (data, resp) = try? await urlSession.data(for: req),
               let http = resp as? HTTPURLResponse {
                if (200..<300).contains(http.statusCode),
                   let text = String(data: data, encoding: .utf8) {
                    let parsed = HLSParser.parseMedia(text: text, baseURL: upstreamURL)
                    if !parsed.segments.isEmpty {
                        ingestSegments(playlistID: playlistID, mediaPlaylist: parsed)
                        return
                    }
                } else if http.statusCode != 403 {
                    onProxyLog?("代理刷新畫質軌 #\(playlistID) HTTP \(http.statusCode)")
                    return
                }
            }
        }
    }

    private func computeDelayedEndSeq(from segments: [HLSMediaSegment], delay: Double) -> Int {
        guard !segments.isEmpty else { return 0 }
        var skipped = 0.0
        var idx = segments.count - 1
        while idx > 0 && skipped < delay {
            skipped += segments[idx].duration
            idx -= 1
        }
        return segments[idx].sequence
    }

    private func selectDelayedWindow(from segments: [HLSMediaSegment], delay: Double, sharedEndSeq: Int?) -> [HLSMediaSegment] {
        guard !segments.isEmpty else { return [] }

        let targetEndSeq: Int
        if let shared = sharedEndSeq {
            // Clamp shared edge into this playlist's available range
            let minAvail = segments.first!.sequence
            let maxAvail = segments.last!.sequence
            targetEndSeq = min(max(shared, minAvail), maxAvail)
        } else {
            targetEndSeq = computeDelayedEndSeq(from: segments, delay: delay)
        }

        // Find index of segment <= targetEndSeq
        let endIdx = segments.lastIndex(where: { $0.sequence <= targetEndSeq }) ?? (segments.count - 1)

        // Walk backward up to 6 segments ONLY across strictly contiguous sequence numbers (RFC 8216!)
        // A non-contiguous gap inside #EXT-X-MEDIA-SEQUENCE corrupts AVPlayer's segment clock and stalls playback.
        let maxWindowCount = 6
        var startIdx = endIdx
        while startIdx > 0 && (endIdx - startIdx + 1) < maxWindowCount {
            if segments[startIdx].sequence == segments[startIdx - 1].sequence + 1 {
                startIdx -= 1
            } else {
                break
            }
        }
        return Array(segments[startIdx...endIdx])
    }

    private func applyingPoTokenIfNeeded(to url: URL, token: String?) -> URL {
        guard let token, !token.isEmpty,
              (url.host ?? "").lowercased().contains("googlevideo.com"),
              !url.absoluteString.contains("pot=") && !url.absoluteString.contains("/pot/") else {
            return url
        }
        let encoded = token.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? token
        let sep = url.absoluteString.contains("?") ? "&" : "?"
        return URL(string: "\(url.absoluteString)\(sep)pot=\(encoded)") ?? url
    }

    private func buildDelayedMediaPlaylist(playlistID: Int) -> String? {
        stateLock.lock()
        let history = segmentHistory[playlistID] ?? []
        let targetDur = targetDurations[playlistID] ?? 4
        let version = max(6, playlistVersions[playlistID] ?? 6)
        let delay = delaySeconds
        let token = poToken
        let isVOD = endedPlaylists.contains(playlistID)
        if !isVOD && publishedEndSeq == nil && !history.isEmpty {
            publishedEndSeq = computeDelayedEndSeq(from: history, delay: delay)
        }
        let sharedEnd = publishedEndSeq
        let shouldLogFirst = !loggedFirstServePlaylists.contains(playlistID)
        if shouldLogFirst && !history.isEmpty {
            loggedFirstServePlaylists.insert(playlistID)
        }
        stateLock.unlock()

        let window = isVOD ? history : selectDelayedWindow(from: history, delay: delay, sharedEndSeq: sharedEnd)
        guard let first = window.first else { return nil }

        if shouldLogFirst, let last = window.last {
            onProxyLog?("代理輸出畫質軌 #\(playlistID)：視窗 #\(first.sequence)...#\(last.sequence)（共 \(window.count) 片，歷史 \(history.count) 片）")
        }

        var lines: [String] = []
        lines.append("#EXTM3U")
        lines.append("#EXT-X-VERSION:\(version)")
        lines.append("#EXT-X-TARGETDURATION:\(max(1, targetDur))")
        lines.append("#EXT-X-MEDIA-SEQUENCE:\(first.sequence)")
        if isVOD {
            lines.append("#EXT-X-PLAYLIST-TYPE:VOD")
        }

        var lastMapURI: URL?
        var lastKeyLine: String?

        for seg in window {
            if seg.hasDiscontinuity {
                lines.append("#EXT-X-DISCONTINUITY")
            }
            if let rawKey = seg.keyLine {
                let effectiveKeyLine: String
                if let encKey = seg.encryptionKey, encKey.method.uppercased() == "AES-128" {
                    stateLock.lock()
                    let keyID = proxyKeyIDLocked(for: encKey.uri)
                    stateLock.unlock()
                    effectiveKeyLine = replaceURI(in: rawKey, with: "/key/\(keyID)")
                } else {
                    effectiveKeyLine = rawKey
                }
                if effectiveKeyLine != lastKeyLine {
                    lines.append(effectiveKeyLine)
                    lastKeyLine = effectiveKeyLine
                }
            }
            if let mapURI = seg.initMapURI, mapURI != lastMapURI {
                let resolvedMap = applyingPoTokenIfNeeded(to: mapURI, token: token)
                lines.append("#EXT-X-MAP:URI=\"\(resolvedMap.absoluteString)\"")
                lastMapURI = mapURI
            }
            if let pdt = seg.programDateTime {
                lines.append("#EXT-X-PROGRAM-DATE-TIME:\(pdt)")
            }
            lines.append(String(format: "#EXTINF:%.3f,", seg.duration))
            let resolvedSegURI = applyingPoTokenIfNeeded(to: seg.uri, token: token)
            lines.append(resolvedSegURI.absoluteString)
        }

        if isVOD {
            lines.append("#EXT-X-ENDLIST")
        }

        return lines.joined(separator: "\n") + "\n"
    }

    private func buildSubtitlePlaylist() -> String {
        stateLock.lock()
        let primaryID = primaryTimelinePlaylistID
        // Always track the freshest sequence history across ALL variants so /subtitles.m3u8
        // stays 100% lock-stepped with video even if audio transcription momentarily slows down!
        let freshestHistory = segmentHistory.values.max { ($0.last?.sequence ?? -1) < ($1.last?.sequence ?? -1) }
        let history = freshestHistory ?? segmentHistory[primaryID] ?? []
        let targetDur = targetDurations[primaryID] ?? targetDurations.values.first ?? 4
        let delay = delaySeconds
        let isVOD = endedPlaylists.contains(primaryID)
        let sharedEnd = publishedEndSeq
        stateLock.unlock()

        let window = isVOD ? history : selectDelayedWindow(from: history, delay: delay, sharedEndSeq: sharedEnd)
        guard let first = window.first else {
            return """
            #EXTM3U
            #EXT-X-VERSION:6
            #EXT-X-TARGETDURATION:4
            #EXT-X-MEDIA-SEQUENCE:0
            #EXTINF:4.000,
            /subtitles/seg_0.vtt

            """
        }

        var lines: [String] = []
        lines.append("#EXTM3U")
        lines.append("#EXT-X-VERSION:6")
        lines.append("#EXT-X-TARGETDURATION:\(max(1, targetDur))")
        lines.append("#EXT-X-MEDIA-SEQUENCE:\(first.sequence)")
        if isVOD {
            lines.append("#EXT-X-PLAYLIST-TYPE:VOD")
        }

        for seg in window {
            if seg.hasDiscontinuity {
                lines.append("#EXT-X-DISCONTINUITY")
            }
            lines.append(String(format: "#EXTINF:%.3f,", seg.duration))
            lines.append("/subtitles/seg_\(seg.sequence).vtt")
        }

        if isVOD {
            lines.append("#EXT-X-ENDLIST")
        }

        return lines.joined(separator: "\n") + "\n"
    }

    private func segmentDuration(forSequence seq: Int) -> Double {
        stateLock.lock()
        defer { stateLock.unlock() }
        let primaryID = primaryTimelinePlaylistID
        if let match = segmentHistory[primaryID]?.first(where: { $0.sequence == seq }) {
            return match.duration
        }
        return 2.0
    }

    private func sendResponse(
        connection: NWConnection,
        status: String,
        contentType: String,
        body: Data,
        headOnly: Bool = false
    ) {
        let header =
            "HTTP/1.1 \(status)\r\n" +
            "Content-Type: \(contentType)\r\n" +
            "Content-Length: \(body.count)\r\n" +
            "Cache-Control: no-store, no-cache, must-revalidate\r\n" +
            "Access-Control-Allow-Origin: *\r\n" +
            "Connection: close\r\n\r\n"

        var payload = Data(header.utf8)
        if !headOnly {
            payload.append(body)
        }

        connection.send(content: payload, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    private func replaceURI(in line: String, with newURI: String) -> String {
        replaceAttribute(in: line, key: "URI", newValue: "\"\(newURI)\"")
    }

    private func replaceAttribute(in line: String, key: String, newValue: String) -> String {
        let pattern = "\(key)=\"[^\"]*\""
        if let regex = try? NSRegularExpression(pattern: pattern) {
            let range = NSRange(line.startIndex..., in: line)
            let replaced = regex.stringByReplacingMatches(in: line, range: range, withTemplate: "\(key)=\(newValue)")
            return replaced
        }
        return line
    }
}
