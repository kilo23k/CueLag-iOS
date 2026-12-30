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
    private var segmentHistory: [Int: [HLSMediaSegment]] = [:]
    private var targetDurations: [Int: Int] = [:]
    private var playlistVersions: [Int: Int] = [:]
    private var endedPlaylists: Set<Int> = []
    private var primaryTimelinePlaylistID: Int = 0
    private var delaySeconds: Double = 10.0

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

    func start() async throws -> URL {
        stop()

        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)

        let newListener = try NWListener(using: params)
        self.listener = newListener

        return try await withCheckedThrowingContinuation { continuation in
            var resumed = false
            let resumeLock = NSLock()

            newListener.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    if let assignedPort = newListener.port?.rawValue {
                        self.stateLock.lock()
                        self.port = assignedPort
                        self.stateLock.unlock()
                        resumeLock.lock()
                        if !resumed {
                            resumed = true
                            resumeLock.unlock()
                            continuation.resume(returning: URL(string: "http://127.0.0.1:\(assignedPort)")!)
                        } else {
                            resumeLock.unlock()
                        }
                    }
                case .failed(let err):
                    resumeLock.lock()
                    if !resumed {
                        resumed = true
                        resumeLock.unlock()
                        continuation.resume(throwing: err)
                    } else {
                        resumeLock.unlock()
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
        listener?.cancel()
        listener = nil
        stateLock.lock()
        port = 0
        masterPlaylistContent = ""
        upstreamPlaylists.removeAll()
        segmentHistory.removeAll()
        targetDurations.removeAll()
        playlistVersions.removeAll()
        endedPlaylists.removeAll()
        stateLock.unlock()
    }

    /// Configures the proxy with either a parsed multivariant master playlist or a single media playlist.
    func configure(
        masterPlaylist: HLSMasterPlaylist?,
        singleMediaURL: URL?,
        primaryAudioPlaylistID: Int,
        headers: [String: String],
        languageCode: String
    ) {
        stateLock.lock()
        defer { stateLock.unlock() }

        upstreamHeaders = headers
        upstreamPlaylists.removeAll()
        segmentHistory.removeAll()
        targetDurations.removeAll()
        playlistVersions.removeAll()
        endedPlaylists.removeAll()
        primaryTimelinePlaylistID = primaryAudioPlaylistID

        var nextID = 0
        var outLines: [String] = []
        outLines.append("#EXTM3U")
        outLines.append("#EXT-X-VERSION:6")
        outLines.append("#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID=\"cuelag-subs\",NAME=\"CueLag 字幕\",DEFAULT=YES,AUTOSELECT=YES,FORCED=NO,LANGUAGE=\"\(languageCode)\",URI=\"/subtitles.m3u8\"")

        if let master = masterPlaylist {
            // 1. Register audio renditions first so IDs match primaryAudioPlaylistID cleanly
            for audio in master.audioRenditions {
                let id = nextID
                nextID += 1
                upstreamPlaylists[id] = audio.uri
                let rewritten = replaceURI(in: audio.rawAttributeLine, with: "/playlist/\(id).m3u8")
                outLines.append(rewritten)
            }

            // 2. Register video/muxed stream variants and attach SUBTITLES="cuelag-subs"
            for variant in master.variants {
                let id = nextID
                nextID += 1
                upstreamPlaylists[id] = variant.uri

                var infLine = variant.rawStreamInfLine
                if infLine.contains("SUBTITLES=") {
                    infLine = replaceAttribute(in: infLine, key: "SUBTITLES", newValue: "\"cuelag-subs\"")
                } else {
                    infLine += ",SUBTITLES=\"cuelag-subs\""
                }
                outLines.append(infLine)
                outLines.append("/playlist/\(id).m3u8")
            }
        } else if let mediaURL = singleMediaURL {
            upstreamPlaylists[0] = mediaURL
            primaryTimelinePlaylistID = 0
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
    }

    func bufferedDurationSeconds(playlistID: Int) -> Double {
        stateLock.lock()
        defer { stateLock.unlock() }
        let list = segmentHistory[playlistID] ?? []
        return list.reduce(0.0) { $0 + $1.duration }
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

    private func snapshotUpstream(playlistID: Int) -> (URL?, [String: String]) {
        stateLock.lock()
        defer { stateLock.unlock() }
        return (upstreamPlaylists[playlistID], upstreamHeaders)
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

    private func refreshUpstreamPlaylistIfNeeded(playlistID: Int) async {
        let (upstreamURL, headers) = snapshotUpstream(playlistID: playlistID)
        guard let upstreamURL else { return }

        var req = URLRequest(url: upstreamURL)
        for (k, v) in headers {
            req.setValue(v, forHTTPHeaderField: k)
        }

        if let (data, resp) = try? await urlSession.data(for: req),
           let http = resp as? HTTPURLResponse,
           (200..<300).contains(http.statusCode),
           let text = String(data: data, encoding: .utf8) {
            let parsed = HLSParser.parseMedia(text: text, baseURL: upstreamURL)
            if !parsed.segments.isEmpty {
                ingestSegments(playlistID: playlistID, mediaPlaylist: parsed)
            }
        }
    }

    private func selectDelayedWindow(from segments: [HLSMediaSegment], delay: Double) -> [HLSMediaSegment] {
        guard !segments.isEmpty else { return [] }

        // Walk backwards from the live edge skipping `delay` seconds
        var skipped = 0.0
        var endIndex = segments.count - 1
        while endIndex > 0 && skipped < delay {
            skipped += segments[endIndex].duration
            endIndex -= 1
        }

        // Guarantee at least 3 segments in the HLS sliding window (Apple spec minimum)
        let windowCount = 5
        let clampedEnd = max(min(segments.count - 1, endIndex), min(segments.count - 1, 2))
        let startIndex = max(0, clampedEnd - (windowCount - 1))
        return Array(segments[startIndex...clampedEnd])
    }

    private func buildDelayedMediaPlaylist(playlistID: Int) -> String? {
        stateLock.lock()
        let history = segmentHistory[playlistID] ?? []
        let targetDur = targetDurations[playlistID] ?? 4
        let version = max(6, playlistVersions[playlistID] ?? 6)
        let delay = delaySeconds
        let isVOD = endedPlaylists.contains(playlistID)
        stateLock.unlock()

        let window = isVOD ? history : selectDelayedWindow(from: history, delay: delay)
        guard let first = window.first else { return nil }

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
            if let key = seg.keyLine, key != lastKeyLine {
                lines.append(key)
                lastKeyLine = key
            }
            if let mapURI = seg.initMapURI, mapURI != lastMapURI {
                lines.append("#EXT-X-MAP:URI=\"\(mapURI.absoluteString)\"")
                lastMapURI = mapURI
            }
            if let pdt = seg.programDateTime {
                lines.append("#EXT-X-PROGRAM-DATE-TIME:\(pdt)")
            }
            lines.append(String(format: "#EXTINF:%.3f,", seg.duration))
            lines.append(seg.uri.absoluteString)
        }

        if isVOD {
            lines.append("#EXT-X-ENDLIST")
        }

        return lines.joined(separator: "\n") + "\n"
    }

    private func buildSubtitlePlaylist() -> String {
        stateLock.lock()
        let primaryID = primaryTimelinePlaylistID
        let history = segmentHistory[primaryID] ?? segmentHistory.values.first ?? []
        let targetDur = targetDurations[primaryID] ?? 4
        let delay = delaySeconds
        let isVOD = endedPlaylists.contains(primaryID)
        stateLock.unlock()

        let window = isVOD ? history : selectDelayedWindow(from: history, delay: delay)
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
