import AVFoundation
import Combine
import CoreMedia
import Foundation

enum SessionState: Equatable {
    case idle
    case connecting(String)
    case buffering(elapsed: Double, target: Double)
    case playing
    case error(String)
}

/// Master orchestrator linking the YouTube HLS stream, live-edge audio extraction,
/// Gemini Live translation, loopback delayed HLS proxy, and native AVPlayer + PiP.
@MainActor
final class CueLagCoordinator: NSObject, ObservableObject, AVPlayerItemLegibleOutputPushDelegate {
    @Published var state: SessionState = .idle
    @Published var currentSource: StreamSource?
    @Published var player: AVPlayer?
    @Published var activeTranslatedText: String = ""
    @Published var activeOriginalText: String = ""
    @Published var livePreviewText: String = ""
    @Published var cues: [SubtitleCue] = []
    @Published var geminiConnected: Bool = false
    @Published var processedSegmentsCount: Int = 0
    @Published var diagnosticLogs: [String] = []
    @Published var isShowingPlayer: Bool = false

    let subtitleStore = SubtitleStore()
    private lazy var proxyServer = LocalHLSProxyServer(subtitleStore: subtitleStore)
    private var geminiClient: GeminiLiveClient?
    private var pipelineTask: Task<Void, Never>?
    private var legibleOutput: AVPlayerItemLegibleOutput?
    private var activeSettings: AppSettings?

    // Turn tracking for mapping streaming Gemini text back onto the 90kHz PTS timeline
    private var currentAudioCursorPTS90k: UInt64 = 0
    private var activeTurnStartPTS90k: UInt64?
    private var pendingInputText: String = ""
    private var pendingOutputText: String = ""
    private var lastCueCommitDate: Date = Date()

    private let downloadSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 15
        return URLSession(configuration: cfg)
    }()

    private var cachedInitSegments: [URL: Data] = [:]

    func log(_ message: String) {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        let line = "[\(formatter.string(from: Date()))] \(message)"
        diagnosticLogs.append(line)
        if diagnosticLogs.count > 120 {
            diagnosticLogs.removeFirst(diagnosticLogs.count - 120)
        }
    }

    func startSession(source: StreamSource, settings: AppSettings) {
        stopSession(dismissPlayer: false)

        guard settings.hasValidAPIKey else {
            state = .error("請先在「設定」分頁填入你的 Gemini API Key。")
            isShowingPlayer = true
            return
        }

        activeSettings = settings
        currentSource = source
        isShowingPlayer = true
        state = .connecting("正在解析直播清單與啟動本機代理…")
        subtitleStore.reset()
        subtitleStore.setSubtitleOffset(settings.subtitleOffsetSeconds)
        proxyServer.setDelaySeconds(settings.delaySeconds)

        cues = []
        activeTranslatedText = ""
        activeOriginalText = ""
        livePreviewText = ""
        processedSegmentsCount = 0
        cachedInitSegments.removeAll()
        currentAudioCursorPTS90k = 0
        activeTurnStartPTS90k = nil
        pendingInputText = ""
        pendingOutputText = ""

        log("啟動 CueLag：\(source.title)")
        log("來源 URL：\(source.masterURL.absoluteString.prefix(90))...")

        pipelineTask = Task { [weak self] in
            await self?.runSessionPipeline(source: source, settings: settings)
        }
    }

    func stopSession(dismissPlayer: Bool = true) {
        pipelineTask?.cancel()
        pipelineTask = nil

        geminiClient?.disconnect()
        geminiClient = nil

        player?.pause()
        if let item = player?.currentItem, let output = legibleOutput {
            item.remove(output)
        }
        legibleOutput = nil
        player = nil

        proxyServer.stop()
        geminiConnected = false
        state = .idle
        if dismissPlayer {
            isShowingPlayer = false
        }
        log("已停止直播工作階段")
    }

    func updateDelay(_ newDelay: Double) {
        proxyServer.setDelaySeconds(newDelay)
        log("延遲緩衝已更新為 \(Int(newDelay)) 秒")
    }

    func updateSubtitleOffset(_ newOffset: Double) {
        subtitleStore.setSubtitleOffset(newOffset)
    }

    func resyncPlayerToCurrentDelay() {
        guard let baseURL = proxyServer.baseURL else { return }
        let masterURL = baseURL.appendingPathComponent("master.m3u8")
        attachAndPlay(localMasterURL: masterURL)
        log("已重新對齊延遲視窗")
    }

    // MARK: - Core Pipeline

    private func runSessionPipeline(source: StreamSource, settings: AppSettings) async {
        do {
            // 1. Start local 127.0.0.1 HLS proxy server
            let localBaseURL = try await proxyServer.start()
            log("本機延遲代理已啟動：\(localBaseURL.absoluteString)")

            // 2. Fetch upstream master or media playlist
            let upstreamText = try await fetchText(url: source.masterURL, headers: source.httpHeaders)
            let isMaster = HLSParser.isMasterPlaylist(upstreamText)

            let audioPlaylistURL: URL
            let audioPlaylistID: Int

            if isMaster {
                let master = HLSParser.parseMaster(text: upstreamText, baseURL: source.masterURL)
                log("解析 Master 清單：\(master.audioRenditions.count) 音訊軌、\(master.variants.count) 畫質軌")

                if let defaultAudioIndex = master.audioRenditions.firstIndex(where: { $0.isDefault }) ?? master.audioRenditions.indices.first {
                    audioPlaylistURL = master.audioRenditions[defaultAudioIndex].uri
                    audioPlaylistID = defaultAudioIndex
                    log("超前音訊軌選用獨立音訊：#\(audioPlaylistID)")
                } else if let lowestVariant = master.variants.enumerated().min(by: { $0.element.bandwidth < $1.element.bandwidth }) {
                    audioPlaylistURL = lowestVariant.element.uri
                    audioPlaylistID = master.audioRenditions.count + lowestVariant.offset
                    log("超前音訊軌選用最低頻寬混流軌：#\(audioPlaylistID) (\(lowestVariant.element.resolution ?? "muxed"))")
                } else {
                    throw NSError(domain: "CueLag", code: -1, userInfo: [NSLocalizedDescriptionKey: "直播清單內找不到可用的串流軌道"])
                }

                proxyServer.configure(
                    masterPlaylist: master,
                    singleMediaURL: nil,
                    primaryAudioPlaylistID: audioPlaylistID,
                    headers: source.httpHeaders,
                    languageCode: settings.targetLanguageCode
                )
            } else {
                audioPlaylistURL = source.masterURL
                audioPlaylistID = 0
                proxyServer.configure(
                    masterPlaylist: nil,
                    singleMediaURL: source.masterURL,
                    primaryAudioPlaylistID: 0,
                    headers: source.httpHeaders,
                    languageCode: settings.targetLanguageCode
                )
                log("來源為單一 Media Playlist，直接套用時間平移包裝")
            }

            // 3. Connect to Gemini Live WebSocket
            connectGemini(settings: settings)

            // 4. Begin live-edge polling & audio translation loop
            let targetDelay = settings.delaySeconds
            state = .buffering(elapsed: 0, target: targetDelay)

            var processedSequences = Set<Int>()
            var playerStarted = false
            var accumulatedLiveSeconds = 0.0
            let localMasterURL = localBaseURL.appendingPathComponent("master.m3u8")

            while !Task.isCancelled {
                do {
                    let mediaText = try await fetchText(url: audioPlaylistURL, headers: source.httpHeaders)
                    let mediaPlaylist = HLSParser.parseMedia(text: mediaText, baseURL: audioPlaylistURL)

                    if mediaPlaylist.segments.isEmpty {
                        try? await Task.sleep(nanoseconds: 1_500_000_000)
                        continue
                    }

                    proxyServer.ingestSegments(playlistID: audioPlaylistID, mediaPlaylist: mediaPlaylist)

                    // First poll: seed from the tail so we stay right on the live edge
                    let segmentsToProcess: [HLSMediaSegment]
                    if processedSequences.isEmpty {
                        let initialTailCount = min(mediaPlaylist.segments.count, 2)
                        segmentsToProcess = Array(mediaPlaylist.segments.suffix(initialTailCount))
                        // Mark older segments as already skipped so we don't translate stale DVR history
                        for old in mediaPlaylist.segments.dropLast(initialTailCount) {
                            processedSequences.insert(old.sequence)
                        }
                    } else {
                        segmentsToProcess = mediaPlaylist.segments.filter { !processedSequences.contains($0.sequence) }
                    }

                    for seg in segmentsToProcess {
                        if Task.isCancelled { break }
                        processedSequences.insert(seg.sequence)

                        do {
                            let segData = try await fetchData(url: seg.uri, headers: source.httpHeaders)
                            var initData: Data?
                            if let initURI = seg.initMapURI {
                                if let cached = cachedInitSegments[initURI] {
                                    initData = cached
                                } else {
                                    let fetchedInit = try await fetchData(url: initURI, headers: source.httpHeaders)
                                    cachedInitSegments[initURI] = fetchedInit
                                    initData = fetchedInit
                                }
                            }

                            let decoded = try await AudioExtractor.extractPCM16kMono(
                                segmentData: segData,
                                initSegmentData: initData,
                                fallbackDuration: seg.duration
                            )

                            let timing = subtitleStore.registerSegmentTiming(
                                sequence: seg.sequence,
                                startPTS90k: decoded.startPTS90k,
                                duration: decoded.durationSeconds
                            )

                            processedSegmentsCount += 1
                            accumulatedLiveSeconds += decoded.durationSeconds

                            // Stream PCM in 100ms chunks (3,200 bytes) into Gemini Live
                            await streamPCMToGemini(
                                pcm: decoded.pcm16kMonoData,
                                segmentStartPTS90k: timing.startPTS90k
                            )

                            if !playerStarted {
                                let effectiveBuffered = max(
                                    accumulatedLiveSeconds,
                                    min(proxyServer.bufferedDurationSeconds(playlistID: audioPlaylistID), accumulatedLiveSeconds)
                                )
                                let currentTarget = activeSettings?.delaySeconds ?? targetDelay
                                if accumulatedLiveSeconds >= currentTarget {
                                    playerStarted = true
                                    state = .playing
                                    attachAndPlay(localMasterURL: localMasterURL)
                                    log("延遲緩衝完成（\(String(format: "%.1f", accumulatedLiveSeconds))s），開始同步播放！")
                                } else {
                                    state = .buffering(elapsed: effectiveBuffered, target: currentTarget)
                                }
                            }
                        } catch {
                            log("切片 #\(seg.sequence) 處理略過：\(error.localizedDescription)")
                        }
                    }

                    let sleepSec = max(0.8, min(2.0, Double(mediaPlaylist.targetDuration) / 2.0))
                    try? await Task.sleep(nanoseconds: UInt64(sleepSec * 1_000_000_000))
                } catch {
                    if Task.isCancelled { break }
                    log("輪詢直播清單暫時失敗：\(error.localizedDescription)")
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                }
            }
        } catch {
            if !Task.isCancelled {
                log("啟動失敗：\(error.localizedDescription)")
                state = .error(error.localizedDescription)
            }
        }
    }

    private func streamPCMToGemini(pcm: Data, segmentStartPTS90k: UInt64) async {
        let chunkSize = 3200 // 100ms of 16kHz 16-bit mono PCM
        var offset = 0
        let total = pcm.count

        while offset < total && !Task.isCancelled {
            let end = min(offset + chunkSize, total)
            let chunk = pcm.subdata(in: offset..<end)
            let elapsedSecInSeg = Double(offset) / 32000.0
            currentAudioCursorPTS90k = segmentStartPTS90k &+ UInt64((elapsedSecInSeg * 90000.0).rounded())

            geminiClient?.sendPCM16kChunk(chunk)
            offset = end

            // Pace slightly faster than real-time (85ms per 100ms audio) so live queue never falls behind
            try? await Task.sleep(nanoseconds: 85_000_000)
        }
    }

    // MARK: - Gemini Live Connection & Transcript Timeline Mapping

    private func connectGemini(settings: AppSettings) {
        geminiClient?.disconnect()

        let config = GeminiLiveConfig(
            apiKey: settings.apiKey,
            modelID: settings.effectiveModelID,
            targetLanguageCode: settings.targetLanguageCode,
            echoTargetLanguage: settings.echoTargetLanguage,
            systemInstruction: settings.buildSystemInstruction()
        )

        log("正在連線 Gemini Live（\(config.modelID) → \(config.targetLanguageCode)）…")

        let client = GeminiLiveClient(config: config) { [weak self] event in
            Task { @MainActor [weak self] in
                self?.handleGeminiEvent(event)
            }
        }
        geminiClient = client
        client.connect()
    }

    private func handleGeminiEvent(_ event: GeminiLiveEvent) {
        switch event {
        case .connected:
            geminiConnected = true
            log("Gemini Live 已就緒，開始接收即時譯文")

        case .inputTranscriptDelta(let delta):
            if activeTurnStartPTS90k == nil {
                // Input transcription typically lags spoken audio by ~0.8s
                let latencyTicks: UInt64 = 72_000
                activeTurnStartPTS90k = currentAudioCursorPTS90k > latencyTicks
                    ? currentAudioCursorPTS90k - latencyTicks
                    : currentAudioCursorPTS90k
            }
            pendingInputText += delta

        case .outputTranscriptDelta(let delta):
            if activeTurnStartPTS90k == nil {
                // Translated audio transcript lags spoken audio by ~1.8s
                let latencyTicks: UInt64 = 162_000
                activeTurnStartPTS90k = currentAudioCursorPTS90k > latencyTicks
                    ? currentAudioCursorPTS90k - latencyTicks
                    : currentAudioCursorPTS90k
            }
            pendingOutputText += delta
            livePreviewText = pendingOutputText.trimmingCharacters(in: .whitespacesAndNewlines)

            // If streamer talks non-stop, split gracefully at sentence endings so captions stay crisp
            if shouldCommitIntermediateChunk(pendingOutputText) {
                commitPendingCue()
            }

        case .turnComplete:
            commitPendingCue()

        case .goAway(let timeLeft):
            log("收到 Gemini GoAway（剩餘 \(timeLeft ?? "短時間")），自動無縫重連…")
            if let settings = activeSettings {
                connectGemini(settings: settings)
            }

        case .error(let msg):
            log("Gemini 錯誤：\(msg)")

        case .disconnected(let reason):
            geminiConnected = false
            log("Gemini 斷線：\(reason)")
            // Auto-reconnect if session is still active
            if state != .idle, let settings = activeSettings {
                Task { [weak self] in
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    guard let self, self.state != .idle else { return }
                    self.connectGemini(settings: settings)
                }
            }
        }
    }

    private func shouldCommitIntermediateChunk(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 16 else { return false }
        let elapsedSinceLast = Date().timeIntervalSince(lastCueCommitDate)
        if elapsedSinceLast >= 3.0, let lastChar = trimmed.last, "。？！!?…\n".contains(lastChar) {
            return true
        }
        return trimmed.count >= 42
    }

    private func commitPendingCue() {
        let translated = pendingOutputText.trimmingCharacters(in: .whitespacesAndNewlines)
        let original = pendingInputText.trimmingCharacters(in: .whitespacesAndNewlines)

        pendingOutputText = ""
        pendingInputText = ""
        lastCueCommitDate = Date()

        guard !translated.isEmpty else {
            activeTurnStartPTS90k = nil
            return
        }

        let endPTS = currentAudioCursorPTS90k > 90_000 ? currentAudioCursorPTS90k - 90_000 : currentAudioCursorPTS90k
        let startPTS = activeTurnStartPTS90k ?? (endPTS > 180_000 ? endPTS - 180_000 : 0)
        activeTurnStartPTS90k = nil

        let cue = subtitleStore.appendCue(
            startPTS90k: startPTS,
            endPTS90k: max(endPTS, startPTS &+ 180_000),
            originalText: original,
            translatedText: translated
        )
        cues.append(cue)
        livePreviewText = translated
    }

    // MARK: - AVPlayer & Legible Output (In-App + PiP Sync)

    private func attachAndPlay(localMasterURL: URL) {
        if let oldItem = player?.currentItem, let oldOutput = legibleOutput {
            oldItem.remove(oldOutput)
        }

        let item = AVPlayerItem(url: localMasterURL)
        let output = AVPlayerItemLegibleOutput()
        output.suppressesPlayerRendering = false // Keep native WebVTT rendering active for system PiP!
        output.setDelegate(self, queue: DispatchQueue.main)
        item.add(output)
        self.legibleOutput = output

        if let existing = player {
            existing.replaceCurrentItem(with: item)
            existing.play()
        } else {
            let newPlayer = AVPlayer(playerItem: item)
            newPlayer.automaticallyWaitsToMinimizeStalling = true
            newPlayer.audiovisualBackgroundPlaybackPolicy = .continuesIfPossible
            self.player = newPlayer
            newPlayer.play()
        }

        // Automatically select our injected CueLag subtitle track once media options load
        Task {
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            if let group = (try? await item.asset.loadMediaSelectionGroup(for: .legible)) ?? nil,
               let cueLagOption = group.options.first(where: { $0.displayName.contains("CueLag") }) ?? group.options.first {
                item.select(cueLagOption, in: group)
            }
        }
    }

    nonisolated func legibleOutput(
        _ output: AVPlayerItemLegibleOutput,
        didOutputAttributedStrings strings: [NSAttributedString],
        nativeSampleBuffers nativeSamples: [Any],
        forItemTime itemTime: CMTime
    ) {
        let joined = strings.map(\.string).joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.activeTranslatedText = joined
            if joined.isEmpty {
                self.activeOriginalText = ""
            } else if let matched = self.subtitleStore.findBestCue(matchingTranslatedText: joined) {
                self.activeOriginalText = matched.originalText
            }
        }
    }

    // MARK: - HTTP Fetch Helpers

    private func fetchText(url: URL, headers: [String: String]) async throws -> String {
        let data = try await fetchData(url: url, headers: headers)
        guard let text = String(data: data, encoding: .utf8) else {
            throw NSError(domain: "CueLag", code: -2, userInfo: [NSLocalizedDescriptionKey: "無法解碼 UTF-8 內容"])
        }
        return text
    }

    private func fetchData(url: URL, headers: [String: String]) async throws -> Data {
        var req = URLRequest(url: url)
        for (k, v) in headers {
            req.setValue(v, forHTTPHeaderField: k)
        }
        let (data, resp) = try await downloadSession.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw NSError(domain: "CueLag", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: "HTTP \(http.statusCode)"])
        }
        return data
    }
}
