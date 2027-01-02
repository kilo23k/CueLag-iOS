import AVFoundation
import Combine
import CoreMedia
import Foundation
import UIKit

struct PendingAutoLaunch: Equatable {
    let expectedVideoID: String?
    let expectedHost: String?
    let title: String
    let seekSeconds: Double
    let requestedAt: Date
}

enum SessionState: Equatable {
    case idle
    case connecting(String)
    case buffering(elapsed: Double, target: Double)
    case playing
    case error(String)
}

/// Lightweight, low-frequency shell state observed by RootTabView & the iOS 26 Liquid Glass mini-player
/// so high-frequency streaming transcript/log updates NEVER rebuild TabView or cancel mini-player taps!
@MainActor
final class SessionShellState: ObservableObject {
    @Published var hasActiveSession: Bool = false
    @Published var isShowingPlayer: Bool = false
    @Published var title: String = "CueLag 進行中"
    @Published var isLive: Bool = false
    @Published var geminiConnected: Bool = false
    @Published var pendingBrowserURL: String?
}

/// Master orchestrator supporting BOTH:
/// 1. HLS Streams (YouTube Live + Weverse Live + HLS VODs) via LocalHLSProxyServer + AudioExtractor + WebVTT PiP
/// 2. Direct Progressive Media (Regular YouTube MP4 VODs) via silent ahead-of-playback VODAudioTapScout
@MainActor
final class CueLagCoordinator: NSObject, ObservableObject, AVPlayerItemLegibleOutputPushDelegate {
    let shell = SessionShellState()
    let recentStore = RecentWatchStore()
    private var lastRecentSaveDate: Date = .distantPast

    @Published var state: SessionState = .idle {
        didSet {
            let active = (state != .idle)
            if shell.hasActiveSession != active {
                shell.hasActiveSession = active
            }
        }
    }
    @Published var currentSource: StreamSource? {
        didSet {
            let newTitle = currentSource?.title ?? "CueLag 進行中"
            let newLive = currentSource?.isLive ?? false
            if shell.title != newTitle { shell.title = newTitle }
            if shell.isLive != newLive { shell.isLive = newLive }
        }
    }
    @Published var player: AVPlayer?
    @Published var activeTranslatedText: String = ""
    @Published var activeOriginalText: String = ""
    @Published var activeCueID: UUID?
    @Published var livePreviewText: String = ""
    @Published var cues: [SubtitleCue] = []
    @Published var geminiConnected: Bool = false {
        didSet {
            if shell.geminiConnected != geminiConnected {
                shell.geminiConnected = geminiConnected
            }
        }
    }
    @Published var processedSegmentsCount: Int = 0
    @Published var diagnosticLogs: [String] = []
    @Published var isShowingPlayer: Bool = false {
        didSet {
            if shell.isShowingPlayer != isShowingPlayer {
                shell.isShowingPlayer = isShowingPlayer
            }
        }
    }
    /// Used by `cuelag://open?url=...` when the target needs the logged-in built-in browser (e.g. Weverse Live).
    @Published var pendingBrowserURL: String? {
        didSet {
            if shell.pendingBrowserURL != pendingBrowserURL {
                shell.pendingBrowserURL = pendingBrowserURL
            }
        }
    }
    /// One-shot auto-launch request when routing through WKWebView to acquire fresh BotGuard / cookie-authenticated stream URLs.
    @Published var pendingAutoLaunch: PendingAutoLaunch?

    private func setActiveCue(translated: String, original: String, id: UUID?) {
        if activeTranslatedText != translated { activeTranslatedText = translated }
        if activeOriginalText != original { activeOriginalText = original }
        if activeCueID != id { activeCueID = id }
    }

    var currentSessionIsLive: Bool {
        currentSource?.isLive ?? true
    }

    private var activeSessionDelay: Double {
        activeSettings?.preferredDelay(isLive: currentSessionIsLive) ?? (currentSessionIsLive ? 10.0 : 6.0)
    }

    let subtitleStore = SubtitleStore()
    private lazy var proxyServer = LocalHLSProxyServer(subtitleStore: subtitleStore)
    private lazy var pipCompositor = PiPSubtitleCompositor(subtitleStore: subtitleStore)
    private var geminiClient: GeminiLiveClient?
    private var vodScout: VODAudioTapScout?
    private var pipelineTask: Task<Void, Never>?
    private var legibleOutput: AVPlayerItemLegibleOutput?
    private var vodTimeObserver: Any?
    private var vodScrubTask: Task<Void, Never>?
    private var isRebufferingVODScrub: Bool = false
    private var hlsWatchdogTask: Task<Void, Never>?
    private var pendingFlushTask: Task<Void, Never>?
    private var interruptionObserver: NSObjectProtocol?
    private var activeSettings: AppSettings?

    private let logDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    // Turn tracking for mapping streaming Gemini text back onto the 90kHz PTS timeline
    private var currentAudioCursorPTS90k: UInt64 = 0
    private var activeTurnStartPTS90k: UInt64?
    private var pendingInputText: String = ""
    private var pendingOutputText: String = ""
    private var recentCommittedOutputTail: String = ""
    private var recentCommittedInputTail: String = ""
    private var lastCueCommitDate: Date = Date()

    private let downloadSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 15
        return URLSession(configuration: cfg)
    }()

    private var cachedInitSegments: [URL: Data] = [:]
    private var cachedAESKeys: [URL: Data] = [:]
    private var lastFallbackVideoID: String?

    func log(_ message: String) {
        let safeMessage = activeSettings.map { GlossaryManager.redactSecret(message, apiKey: $0.apiKey) } ?? message
        let line = "[\(logDateFormatter.string(from: Date()))] \(safeMessage)"
        diagnosticLogs.append(line)
        if diagnosticLogs.count > 150 {
            diagnosticLogs.removeFirst(diagnosticLogs.count - 150)
        }
    }

    func clearDiagnosticLogs() {
        diagnosticLogs.removeAll()
    }

    /// Live-upgrades generic titles ("YouTube 影片" / "Weverse Live") once the browser DOM finishes loading.
    func updateCurrentTitleIfGeneric(_ title: String, forPageURL pageURLString: String) {
        guard let src = currentSource,
              let srcPage = src.pageURL?.absoluteString else { return }
        let sameYouTube: Bool = {
            if let v1 = StreamSource.extractYouTubeVideoID(from: srcPage),
               let v2 = StreamSource.extractYouTubeVideoID(from: pageURLString) {
                return v1 == v2
            }
            return false
        }()
        let sameWebPage = (URL(string: srcPage)?.host == URL(string: pageURLString)?.host)
            && (URL(string: srcPage)?.path == URL(string: pageURLString)?.path)
        guard sameYouTube || sameWebPage else { return }

        let generic = ["YouTube 影片", "YouTube 直播", "YouTube", "Weverse Live", "Weverse", "自訂 HLS 串流", "自訂影片串流"]
        guard generic.contains(src.title), !title.isEmpty, !generic.contains(title) else { return }
        currentSource = StreamSource(
            masterURL: src.masterURL,
            pageURL: src.pageURL,
            title: title,
            kind: src.kind,
            isLive: src.isLive,
            initialSeekSeconds: src.initialSeekSeconds,
            poToken: src.poToken,
            authToken: src.authToken,
            cookiesHeader: src.cookiesHeader,
            userAgent: src.userAgent,
            referer: src.referer,
            isVerifiedMainStream: src.isVerifiedMainStream,
            detectedAt: src.detectedAt
        )
        recentStore.updateTitle(for: src, title: title)
    }

    /// Routes a YouTube or Weverse URL through the built-in WKWebView so Safari BotGuard / login cookies
    /// mint a fresh stream URL and immediately auto-launch CueLag at `seekSeconds` with zero error-screen flash.
    func routeToBrowserWithAutoLaunch(
        urlString: String,
        title: String,
        seekSeconds: Double,
        isLive: Bool = false,
        settings: AppSettings
    ) {
        if state != .idle {
            stopSession(dismissPlayer: false)
        }
        let vid = StreamSource.extractYouTubeVideoID(from: urlString)
        var targetURL = urlString
        if let vid {
            let seekSuffix = (!isLive && seekSeconds > 3) ? "&t=\(Int(seekSeconds))s" : ""
            targetURL = "https://m.youtube.com/watch?v=\(vid)\(seekSuffix)"
        }
        let host = URL(string: targetURL)?.host?.lowercased()
        if settings.hasValidAPIKey {
            pendingAutoLaunch = PendingAutoLaunch(
                expectedVideoID: vid,
                expectedHost: vid == nil ? host : nil,
                title: title,
                seekSeconds: isLive ? 0 : max(0, seekSeconds),
                requestedAt: Date()
            )
        } else {
            pendingAutoLaunch = nil
        }
        isShowingPlayer = false
        pendingBrowserURL = targetURL
        log("透過內建瀏覽器取得最新串流並自動接管：\(title)")
    }

    /// Unified quick-launch entry for HomeView PasteButton / TextField and `cuelag://open?url=` deep links.
    func openQuickURL(_ rawText: String, settings: AppSettings) {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let lower = trimmed.lowercased()
        let isDirectMedia = lower.contains(".m3u8") || lower.contains("/api/manifest/hls_") || lower.contains(".mp4")
        if isDirectMedia && settings.hasValidAPIKey {
            startFromURLInput(
                rawText: trimmed,
                cookiesHeader: nil,
                userAgent: "Mozilla/5.0 (iPhone; CPU iPhone OS 17_6 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.6 Mobile/15E148 Safari/604.1",
                settings: settings
            )
            return
        }

        if let vid = StreamSource.extractYouTubeVideoID(from: trimmed) {
            let explicitSeek = StreamSource.extractStartTimeSeconds(from: trimmed)
            // Fast path: reuse fresh (< 6h) cached signed stream if we already watched this video recently
            if settings.hasValidAPIKey,
               let cached = recentStore.items.first(where: { $0.id == "yt:\(vid)" }),
               cached.hasFreshCachedStream,
               let masterStr = cached.cachedMasterURL,
               let masterURL = URL(string: masterStr) {
                let resumeAt = explicitSeek > 0 ? explicitSeek : max(0, cached.lastPositionSeconds)
                let kind = StreamKind(rawValue: cached.cachedKindRaw ?? "") ?? .directMedia
                let src = StreamSource(
                    masterURL: masterURL,
                    pageURL: URL(string: cached.urlString),
                    title: cached.title,
                    kind: kind,
                    isLive: false,
                    initialSeekSeconds: resumeAt,
                    poToken: cached.cachedPoToken,
                    cookiesHeader: nil,
                    userAgent: cached.cachedUserAgent ?? "Mozilla/5.0 (iPhone; CPU iPhone OS 17_6 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.6 Mobile/15E148 Safari/604.1",
                    referer: cached.cachedReferer ?? "https://m.youtube.com/"
                )
                log("命中有效快取串流秒開：\(cached.title)（從 \(Int(resumeAt))s 開始）")
                startSession(source: src, settings: settings)
                return
            }
            routeToBrowserWithAutoLaunch(
                urlString: trimmed,
                title: "YouTube 影片",
                seekSeconds: explicitSeek,
                isLive: false,
                settings: settings
            )
            return
        }

        if let weverseInfo = StreamSource.extractWeversePostInfo(from: trimmed), settings.hasValidAPIKey {
            startFromWeversePost(
                weverseInfo,
                pageURL: URL(string: trimmed),
                initialSeekSeconds: 0,
                capturedBearerToken: nil,
                settings: settings
            )
            return
        }

        if lower.contains("weverse.io") {
            routeToBrowserWithAutoLaunch(
                urlString: trimmed,
                title: "Weverse Live",
                seekSeconds: 0,
                isLive: true,
                settings: settings
            )
            return
        }

        isShowingPlayer = false
        pendingAutoLaunch = nil
        pendingBrowserURL = trimmed
    }

    /// Resumes a recently watched YouTube or Weverse item directly from the Home screen.
    func openRecentItem(_ item: RecentWatchItem, settings: AppSettings) {
        // 1. Fast path: if we still have a fresh (< 6h) cached signed stream URL, resume IMMEDIATELY at saved timestamp!
        if item.hasFreshCachedStream,
           let masterStr = item.cachedMasterURL,
           let masterURL = URL(string: masterStr),
           settings.hasValidAPIKey {
            let kind = StreamKind(rawValue: item.cachedKindRaw ?? "") ?? .directMedia
            let src = StreamSource(
                masterURL: masterURL,
                pageURL: URL(string: item.urlString),
                title: item.title,
                kind: kind,
                isLive: false,
                initialSeekSeconds: max(0, item.lastPositionSeconds),
                poToken: item.cachedPoToken,
                cookiesHeader: nil,
                userAgent: item.cachedUserAgent ?? "Mozilla/5.0 (iPhone; CPU iPhone OS 17_6 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.6 Mobile/15E148 Safari/604.1",
                referer: item.cachedReferer ?? "https://m.youtube.com/"
            )
            log("使用有效快取串流秒開續播：\(item.title)（從 \(Int(item.lastPositionSeconds))s 繼續）")
            startSession(source: src, settings: settings)
            return
        }

        // 2. Direct HLS / MP4 custom stream
        if item.platform == "HLS" && settings.hasValidAPIKey {
            startFromURLInput(
                rawText: item.urlString,
                cookiesHeader: nil,
                userAgent: "Mozilla/5.0 (iPhone; CPU iPhone OS 17_6 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.6 Mobile/15E148 Safari/604.1",
                settings: settings
            )
            return
        }

        // 2B. Weverse Live / Replay -> resolve directly via native WeverseStreamResolver (uses WKWebView cookies)
        if let weverseInfo = StreamSource.extractWeversePostInfo(from: item.urlString), settings.hasValidAPIKey {
            startFromWeversePost(
                weverseInfo,
                pageURL: URL(string: item.urlString),
                initialSeekSeconds: item.isLive ? 0 : max(0, item.lastPositionSeconds),
                capturedBearerToken: nil,
                settings: settings
            )
            return
        }

        // 3. Expired YouTube URL / legacy history item / YouTube Live / Weverse Live -> route cleanly through WKWebView
        routeToBrowserWithAutoLaunch(
            urlString: item.urlString,
            title: item.title,
            seekSeconds: item.isLive ? 0 : max(0, item.lastPositionSeconds),
            isLive: item.isLive,
            settings: settings
        )
    }

    /// Handles `cuelag://open?url=<encoded>` deep links from iOS Shortcuts / Share Sheet.
    func handleIncomingSchemeURL(_ schemeURL: URL, settings: AppSettings) {
        guard (schemeURL.scheme ?? "").lowercased() == "cuelag" else { return }
        let components = URLComponents(url: schemeURL, resolvingAgainstBaseURL: false)
        var target = components?.queryItems?.first(where: { $0.name == "url" || $0.name == "u" })?.value ?? ""
        if target.isEmpty {
            let abs = schemeURL.absoluteString
            if let range = abs.range(of: "cuelag://", options: [.caseInsensitive]) {
                let rest = String(abs[range.upperBound...])
                if rest.lowercased().hasPrefix("http://") || rest.lowercased().hasPrefix("https://") {
                    target = rest
                }
            }
        }
        target = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty else { return }
        log("收到外部快捷連結：\(target.prefix(80))")
        openQuickURL(target, settings: settings)
    }

    private func setScreenAwake(_ awake: Bool) {
        UIApplication.shared.isIdleTimerDisabled = awake
    }

    func startFromURLInput(
        rawText: String,
        poToken: String? = nil,
        cookiesHeader: String?,
        userAgent: String,
        settings: AppSettings
    ) {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        if let videoID = StreamSource.extractYouTubeVideoID(from: trimmed) {
            let startSec = StreamSource.extractStartTimeSeconds(from: trimmed)
            startFromYouTubeVideoID(
                videoID: videoID,
                fallbackTitle: "YouTube 影片",
                pageURL: URL(string: trimmed),
                initialSeekSeconds: startSec,
                poToken: poToken,
                cookiesHeader: cookiesHeader,
                userAgent: userAgent,
                settings: settings
            )
            return
        }

        guard let url = URL(string: trimmed) else {
            state = .error("網址格式無效")
            isShowingPlayer = true
            return
        }

        let isHLS = trimmed.lowercased().contains(".m3u8") || trimmed.lowercased().contains("/api/manifest/hls_")
        let src = StreamSource(
            masterURL: url,
            pageURL: nil,
            title: isHLS ? "自訂 HLS 串流" : "自訂影片串流",
            kind: isHLS ? .hls : .directMedia,
            isLive: isHLS,
            initialSeekSeconds: 0,
            cookiesHeader: cookiesHeader,
            userAgent: userAgent,
            referer: nil
        )
        startSession(source: src, settings: settings)
    }

    /// Resolves any Weverse Live (`ONAIR`), Live Replay, or Media post via `WeverseStreamResolver`
    /// using the shared persistent `WKWebsiteDataStore.default()` login cookies + optional Bearer token.
    func startFromWeversePost(
        _ postInfo: WeversePostInfo,
        pageURL: URL?,
        initialSeekSeconds: Double = 0,
        capturedBearerToken: String? = nil,
        settings: AppSettings
    ) {
        stopSession(dismissPlayer: false)

        guard settings.hasValidAPIKey else {
            state = .error("請先在「設定」分頁填入你的 Gemini API Key。")
            isShowingPlayer = true
            return
        }

        activeSettings = settings
        isShowingPlayer = true
        state = .connecting("正在向 Weverse 解析直播串流（\(postInfo.postID)）…")
        log("使用 Weverse 原生 API 解析：\(postInfo.canonicalURLString)")

        pipelineTask = Task { [weak self] in
            guard let self else { return }
            let auth = await WeverseStreamResolver.readAuthFromDefaultWebStore(capturedBearerToken: capturedBearerToken)
            do {
                let result = try await WeverseStreamResolver.resolve(
                    postInfo: postInfo,
                    pageURL: pageURL,
                    initialSeekSeconds: initialSeekSeconds,
                    auth: auth
                )
                if Task.isCancelled { return }
                switch result {
                case .stream(let resolved):
                    self.log("Weverse 解析成功：\(resolved.title)（\(resolved.isLive ? "直播 HLS" : (resolved.kind == .hls ? "回放 HLS" : "回放 MP4"))）")
                    self.startSession(source: resolved, settings: settings)
                case .youtubeRedirect(let ytID, let ytTitle):
                    self.log("Weverse 貼文內嵌 YouTube 影片（\(ytID)），自動轉接 YouTube 串流…")
                    self.routeToBrowserWithAutoLaunch(
                        urlString: "https://m.youtube.com/watch?v=\(ytID)",
                        title: ytTitle,
                        seekSeconds: max(0, initialSeekSeconds),
                        isLive: false,
                        settings: settings
                    )
                }
            } catch WeverseResolverError.loginRequired {
                if !Task.isCancelled {
                    self.log("Weverse 需要登入帳號，自動轉到內建瀏覽器登入頁…")
                    self.routeToBrowserWithAutoLaunch(
                        urlString: pageURL?.absoluteString ?? postInfo.canonicalURLString,
                        title: "Weverse Live",
                        seekSeconds: max(0, initialSeekSeconds),
                        isLive: true,
                        settings: settings
                    )
                }
            } catch {
                if !Task.isCancelled {
                    self.log("Weverse 解析失敗：\(error.localizedDescription)")
                    self.state = .error("\(error.localizedDescription)\n\n提示：若是會員限定或需登入的直播，請先在「瀏覽」分頁登入 Weverse 後再開啟。")
                }
            }
        }
    }

    func startFromYouTubeVideoID(
        videoID: String,
        fallbackTitle: String,
        pageURL: URL?,
        initialSeekSeconds: Double,
        poToken: String? = nil,
        cookiesHeader: String?,
        userAgent: String,
        settings: AppSettings
    ) {
        stopSession(dismissPlayer: false)

        guard settings.hasValidAPIKey else {
            state = .error("請先在「設定」分頁填入你的 Gemini API Key。")
            isShowingPlayer = true
            return
        }

        activeSettings = settings
        isShowingPlayer = true
        state = .connecting("正在向 YouTube 解析串流位址（\(videoID)）…")
        log("使用 Innertube 解析影片：\(videoID)（起始 \(Int(initialSeekSeconds))s，PO Token：\(poToken != nil ? "有" : "無")）")

        pipelineTask = Task { [weak self] in
            guard let self else { return }
            do {
                let resolved = try await YouTubeStreamResolver.resolve(
                    videoID: videoID,
                    pageURL: pageURL,
                    initialSeekSeconds: initialSeekSeconds,
                    poToken: poToken,
                    cookiesHeader: cookiesHeader,
                    fallbackUserAgent: userAgent
                )
                if Task.isCancelled { return }
                self.log("YouTube 解析成功：\(resolved.title)（\(resolved.kind == .hls ? "HLS" : "MP4 VOD")）")
                self.startSession(source: resolved, settings: settings)
            } catch {
                if !Task.isCancelled {
                    self.log("YouTube Innertube 需瀏覽器驗證（\(error.localizedDescription)），自動轉由內建瀏覽器取得最新串流…")
                    self.routeToBrowserWithAutoLaunch(
                        urlString: "https://m.youtube.com/watch?v=\(videoID)",
                        title: fallbackTitle,
                        seekSeconds: max(0, initialSeekSeconds),
                        isLive: false,
                        settings: settings
                    )
                }
            }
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
        recentStore.recordStart(source: source)
        lastRecentSaveDate = Date()
        isShowingPlayer = true
        setScreenAwake(true)
        let initialDelay = settings.preferredDelay(isLive: source.isLive)
        state = .connecting(source.kind == .hls ? "正在解析 HLS 清單與啟動本機代理…" : "正在啟動一般影片超前音訊擷取…")
        subtitleStore.reset()
        subtitleStore.setSubtitleOffset(settings.subtitleOffsetSeconds)
        proxyServer.setDelaySeconds(initialDelay)

        cues = []
        activeTranslatedText = ""
        activeOriginalText = ""
        activeCueID = nil
        livePreviewText = ""
        processedSegmentsCount = 0
        cachedInitSegments.removeAll()
        cachedAESKeys.removeAll()
        pipCompositor.resetCache()
        pipCompositor.setBurnInEnabled(false)
        currentAudioCursorPTS90k = 0
        activeTurnStartPTS90k = nil
        pendingInputText = ""
        pendingOutputText = ""
        recentCommittedOutputTail = ""
        recentCommittedInputTail = ""

        log("啟動 CueLag [\(source.kind == .hls ? (source.isLive ? "HLS直播" : "HLS影片") : "MP4影片")]：\(source.title)")
        let hasPotInURL = source.masterURL.absoluteString.contains("pot=") || source.masterURL.absoluteString.contains("/pot/")
        log("來源 URL：\(source.masterURL.absoluteString.prefix(95))... (urlPot=\(hasPotInURL), capturedPot=\(source.poToken != nil))")

        installAudioInterruptionObserver()

        pipelineTask = Task { [weak self] in
            guard let self else { return }
            switch source.kind {
            case .hls:
                await self.runHLSPipeline(source: source, settings: settings)
            case .directMedia:
                await self.runDirectMediaVODPipeline(source: source, settings: settings)
            }
        }
    }

    func stopSession(dismissPlayer: Bool = true) {
        if let src = currentSource, !src.isLive,
           let sec = player?.currentTime().seconds, sec.isFinite && sec > 3 {
            recentStore.updateProgress(for: src, seconds: sec)
        }

        pipelineTask?.cancel()
        pipelineTask = nil

        hlsWatchdogTask?.cancel()
        hlsWatchdogTask = nil

        vodScrubTask?.cancel()
        vodScrubTask = nil
        isRebufferingVODScrub = false

        pendingFlushTask?.cancel()
        pendingFlushTask = nil

        if let obs = interruptionObserver {
            NotificationCenter.default.removeObserver(obs)
            interruptionObserver = nil
        }

        vodScout?.stop()
        vodScout = nil

        geminiClient?.disconnect()
        geminiClient = nil

        if let obs = vodTimeObserver {
            player?.removeTimeObserver(obs)
            vodTimeObserver = nil
        }

        player?.pause()
        if let item = player?.currentItem, let output = legibleOutput {
            item.remove(output)
        }
        legibleOutput = nil
        player = nil

        proxyServer.stop()
        pipCompositor.setBurnInEnabled(false)
        pipCompositor.resetCache()
        geminiConnected = false
        activeCueID = nil
        state = .idle
        setScreenAwake(false)
        if dismissPlayer {
            isShowingPlayer = false
        }
        log("已停止工作階段")
    }

    func updateDelay(_ newDelay: Double) {
        proxyServer.setDelaySeconds(newDelay)
        log("延遲緩衝已更新為 \(Int(newDelay)) 秒（\(currentSessionIsLive ? "直播" : "影片")模式）")
    }

    /// Switches live HLS video quality immediately without interrupting Gemini translation or losing subtitles.
    func updateStreamQuality(_ quality: StreamQualityPreference) {
        proxyServer.setQualityPreference(quality)
        log("直播畫質偏好已切換為：\(quality.displayName)")
        guard currentSource?.kind == .hls, state == .playing, let baseURL = proxyServer.baseURL else { return }
        let masterURL = baseURL.appendingPathComponent("master.m3u8")
        let currentPos = (currentSource?.isLive == false) ? max(0, player?.currentTime().seconds ?? 0) : 0
        attachAndPlayHLS(localMasterURL: masterURL, initialSeekSeconds: currentPos)
    }

    /// Hot-reloads Gemini Live via dual-connection Make-Before-Break handover without stopping video or dropping subtitles.
    func reloadGeminiWithUpdatedGlossary(settings: AppSettings, reason: String = "更新詞庫／設定") {
        activeSettings = settings
        guard state != .idle || isShowingPlayer, currentSource != nil else { return }

        let newConfig = makeGeminiConfig(from: settings)
        if let client = geminiClient {
            log("套用\(reason)（已啟用 \(settings.selectedPresetIDs.count) 個詞庫包），啟動雙連線無縫交接…")
            client.prepareHandover(config: newConfig, reason: reason, graceSeconds: 45.0, immediate: false)
        } else {
            clearPendingTranscriptBuffers()
            connectGemini(settings: settings)
        }
    }

    func updateSubtitleOffset(_ newOffset: Double) {
        subtitleStore.setSubtitleOffset(newOffset)
        if currentSource?.kind == .directMedia, let sec = player?.currentTime().seconds, sec.isFinite && sec >= 0 {
            let pts90k = UInt64((sec * 90000.0).rounded())
            if let cue = subtitleStore.activeCue(atPTS90k: pts90k) {
                setActiveCue(translated: cue.translatedText, original: cue.originalText, id: cue.id)
            } else {
                setActiveCue(translated: "", original: "", id: nil)
            }
        }
    }

    func setPiPOrFullscreenActive(_ active: Bool) {
        pipCompositor.setBurnInEnabled(active)
    }

    /// Jumps playback directly to a tapped transcript cue (supported on non-live VODs).
    func seekToCue(_ cue: SubtitleCue) {
        guard let source = currentSource, !source.isLive, let viewer = player else { return }
        vodScrubTask?.cancel()
        vodScrubTask = nil
        isRebufferingVODScrub = false
        let targetSec: Double
        if source.kind == .directMedia {
            targetSec = max(0, Double(cue.startPTS90k) / 90000.0)
        } else {
            targetSec = max(0, source.initialSeekSeconds + cue.elapsedSeconds)
        }
        let cm = CMTime(seconds: targetSec, preferredTimescale: 600)
        viewer.seek(to: cm, toleranceBefore: .zero, toleranceAfter: .zero)
        activeTranslatedText = cue.translatedText
        activeOriginalText = cue.originalText
        activeCueID = cue.id
        if let scout = vodScout {
            clearPendingTranscriptBuffers()
            let lead = activeSessionDelay
            scout.seek(toSeconds: targetSec + lead)
            scout.setRate(1.0)
            scout.resume()
        }
        state = .playing
        viewer.play()
        log("已點擊逐字稿跳轉至 \(cue.formattedElapsed)")
    }

    func skipCurrentBuffering() {
        guard currentSource?.kind == .directMedia, isRebufferingVODScrub else { return }
        vodScrubTask?.cancel()
        vodScrubTask = nil
        isRebufferingVODScrub = false
        state = .playing
        vodScout?.setRate(1.15)
        player?.play()
        log("已略過等待，超前軌將以 1.15x 自動補回延遲緩衝")
    }

    private func clearPendingTranscriptBuffers() {
        pendingFlushTask?.cancel()
        pendingFlushTask = nil
        pendingInputText = ""
        pendingOutputText = ""
        activeTurnStartPTS90k = nil
        livePreviewText = ""
    }

    private func installAudioInterruptionObserver() {
        if let existing = interruptionObserver {
            NotificationCenter.default.removeObserver(existing)
        }
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let userInfo = notification.userInfo,
                  let rawType = userInfo[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: rawType) else { return }
            let rawOptions = userInfo[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let shouldResume = AVAudioSession.InterruptionOptions(rawValue: rawOptions).contains(.shouldResume)
            Task { @MainActor [weak self] in
                guard let self, self.state == .playing else { return }
                switch type {
                case .began:
                    self.vodScout?.pause()
                    self.log("偵測到系統音訊中斷，暫停超前音訊軌")
                case .ended:
                    try? AVAudioSession.sharedInstance().setActive(true)
                    if shouldResume {
                        self.player?.play()
                        self.vodScout?.resume()
                        self.log("系統音訊中斷結束，已自動恢復播放與翻譯")
                    }
                @unknown default:
                    break
                }
            }
        }
    }

    func resyncPlayerToCurrentDelay() {
        guard let source = currentSource else { return }
        if source.kind == .hls {
            guard let baseURL = proxyServer.baseURL else { return }
            proxyServer.resetPublishedEdgeForResync()
            let masterURL = baseURL.appendingPathComponent("master.m3u8")
            attachAndPlayHLS(localMasterURL: masterURL, initialSeekSeconds: 0)
            log("已重新對齊 HLS 延遲視窗")
        } else if let scout = vodScout, let viewer = player {
            let delay = activeSessionDelay
            let targetViewerSec = max(0, scout.currentPlaybackSeconds() - delay)
            let cm = CMTime(seconds: targetViewerSec, preferredTimescale: 600)
            viewer.seek(to: cm, toleranceBefore: .zero, toleranceAfter: .zero)
            log("已將影片對齊至超前軌前 \(Int(delay)) 秒（\(Int(targetViewerSec))s）")
        }
    }

    // MARK: - Mode 1: HLS Pipeline (YouTube Live + HLS VOD)

    private func runHLSPipeline(source: StreamSource, settings: AppSettings) async {
        do {
            proxyServer.onProxyLog = { [weak self] msg in
                Task { @MainActor [weak self] in
                    self?.log(msg)
                }
            }
            let localBaseURL = try await proxyServer.start()
            log("本機延遲代理已啟動：\(localBaseURL.absoluteString)")

            let upstreamText = try await fetchText(url: source.applyingPoToken(to: source.masterURL), source: source)
            guard upstreamText.contains("#EXTM3U") else {
                throw NSError(
                    domain: "CueLag",
                    code: -3,
                    userInfo: [NSLocalizedDescriptionKey: "該網址回傳的不是有效 HLS (.m3u8) 清單，請貼上 YouTube 影片網址或確認直播狀態。"]
                )
            }

            let isMaster = HLSParser.isMasterPlaylist(upstreamText)
            let audioPlaylistURL: URL
            let audioPlaylistID: Int

            let keyAuthHeaders: [String: String] = {
                if source.effectiveAuthToken != nil || (source.pageURL?.host?.lowercased().contains("weverse.io") == true) {
                    return source.headers(for: URL(string: "https://video-api.weverse.io/")!)
                }
                return source.httpHeaders
            }()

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
                    headers: source.headers(for: source.masterURL),
                    keyAuthHeaders: keyAuthHeaders,
                    poToken: source.poToken,
                    languageCode: settings.targetLanguageCode,
                    quality: settings.streamQuality
                )
            } else {
                audioPlaylistURL = source.masterURL
                audioPlaylistID = 0
                proxyServer.configure(
                    masterPlaylist: nil,
                    singleMediaURL: source.masterURL,
                    primaryAudioPlaylistID: 0,
                    headers: source.headers(for: source.masterURL),
                    keyAuthHeaders: keyAuthHeaders,
                    poToken: source.poToken,
                    languageCode: settings.targetLanguageCode,
                    quality: settings.streamQuality
                )
                log("來源為單一 Media Playlist，直接套用時間平移包裝")
            }

            connectGemini(settings: settings)

            let targetDelay = settings.preferredDelay(isLive: source.isLive)
            state = .buffering(elapsed: 0, target: targetDelay)

            var processedSequences = Set<Int>()
            var playerStarted = false
            var variantKeeperStarted = false
            var accumulatedLiveSeconds = 0.0
            let localMasterURL = localBaseURL.appendingPathComponent("master.m3u8")

            var consecutive403Count = 0

            while !Task.isCancelled {
                do {
                    let mediaText = try await fetchText(url: source.applyingPoToken(to: audioPlaylistURL), source: source)
                    let mediaPlaylist = HLSParser.parseMedia(text: mediaText, baseURL: audioPlaylistURL)

                    if mediaPlaylist.segments.isEmpty {
                        try? await Task.sleep(nanoseconds: 1_500_000_000)
                        continue
                    }

                    proxyServer.ingestSegments(playlistID: audioPlaylistID, mediaPlaylist: mediaPlaylist)
                    if !mediaPlaylist.isEnded && !variantKeeperStarted {
                        variantKeeperStarted = true
                        proxyServer.startLiveVariantKeeper(excluding: audioPlaylistID)
                    }

                    let segmentsToProcess: [HLSMediaSegment]
                    if processedSequences.isEmpty {
                        if mediaPlaylist.isEnded {
                            // HLS VOD: start at initialSeekSeconds (or beginning)
                            var acc = 0.0
                            var startIdx = 0
                            if source.initialSeekSeconds > 0 {
                                for (idx, seg) in mediaPlaylist.segments.enumerated() {
                                    if acc + seg.duration > source.initialSeekSeconds {
                                        startIdx = idx
                                        break
                                    }
                                    acc += seg.duration
                                }
                            }
                            for old in mediaPlaylist.segments.prefix(startIdx) {
                                processedSequences.insert(old.sequence)
                            }
                            segmentsToProcess = Array(mediaPlaylist.segments.dropFirst(startIdx))
                            log("偵測為 HLS 點播影片（共 \(mediaPlaylist.segments.count) 片），從第 #\(startIdx) 片開始超前翻譯")
                        } else {
                            // Live HLS: seed from tail so we stay right on the live edge
                            let initialTailCount = min(mediaPlaylist.segments.count, 2)
                            segmentsToProcess = Array(mediaPlaylist.segments.suffix(initialTailCount))
                            for old in mediaPlaylist.segments.dropLast(initialTailCount) {
                                processedSequences.insert(old.sequence)
                            }
                        }
                    } else {
                        segmentsToProcess = mediaPlaylist.segments.filter { !processedSequences.contains($0.sequence) }
                    }

                    for seg in segmentsToProcess {
                        if Task.isCancelled { break }
                        processedSequences.insert(seg.sequence)

                        // For HLS VOD, pace audio feeding so we stay ~delaySeconds + 6s ahead of AVPlayer
                        if mediaPlaylist.isEnded && playerStarted {
                            while !Task.isCancelled {
                                let viewerSec = player?.currentTime().seconds ?? 0
                                let audioSec = subtitleStore.elapsedSeconds(for: currentAudioCursorPTS90k)
                                let desiredLead = activeSessionDelay + 6.0
                                if !viewerSec.isFinite || audioSec <= viewerSec + desiredLead {
                                    break
                                }
                                try? await Task.sleep(nanoseconds: 400_000_000)
                            }
                        }

                        do {
                            let rawSegData = try await fetchSegmentWith403Recovery(url: seg.uri, source: source)
                            consecutive403Count = 0
                            var initData: Data?
                            if let initURI = seg.initMapURI {
                                if let cached = cachedInitSegments[initURI] {
                                    initData = cached
                                } else {
                                    let fetchedInit = try await fetchSegmentWith403Recovery(url: initURI, source: source)
                                    cachedInitSegments[initURI] = fetchedInit
                                    initData = fetchedInit
                                }
                            }

                            var playableSegData = rawSegData
                            if let encKey = seg.encryptionKey, encKey.method.uppercased() == "AES-128" {
                                let keyData = try await fetchAESKey(uri: encKey.uri, source: source)
                                playableSegData = try HLSAES128Decryptor.decrypt(
                                    data: rawSegData,
                                    key: keyData,
                                    ivHex: encKey.ivHex,
                                    sequence: seg.sequence
                                )
                            }

                            let decoded = try await AudioExtractor.extractPCM16kMono(
                                segmentData: playableSegData,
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

                            await streamPCMToGemini(
                                pcm: decoded.pcm16kMonoData,
                                segmentStartPTS90k: timing.startPTS90k
                            )

                            if !playerStarted {
                                let currentTarget = activeSettings?.preferredDelay(isLive: !mediaPlaylist.isEnded) ?? targetDelay
                                // Require enough translated lead AND at least 3 contiguous playable segments
                                // inside the delayed window so AVPlayer never hits an immediate buffer underrun!
                                let proxyHistorySec = proxyServer.bufferedDurationSeconds(playlistID: audioPlaylistID)
                                let delayedSegCount = proxyServer.delayedWindowSegmentCount(playlistID: audioPlaylistID)
                                let minRequiredHistory = mediaPlaylist.isEnded ? 0.0 : (currentTarget + Double(mediaPlaylist.targetDuration) * 3.0)
                                let readyToPlay = (accumulatedLiveSeconds >= currentTarget
                                    && proxyHistorySec >= minRequiredHistory
                                    && (mediaPlaylist.isEnded || delayedSegCount >= 3))
                                    || (mediaPlaylist.isEnded && seg == segmentsToProcess.last)
                                if readyToPlay {
                                    playerStarted = true
                                    state = .playing
                                    attachAndPlayHLS(
                                        localMasterURL: localMasterURL,
                                        initialSeekSeconds: mediaPlaylist.isEnded ? source.initialSeekSeconds : 0
                                    )
                                    log("延遲緩衝完成（超前 \(String(format: "%.1f", accumulatedLiveSeconds))s，清單深度 \(String(format: "%.1f", proxyHistorySec))s，可用視窗 \(delayedSegCount) 片），開始同步播放！")
                                } else {
                                    let windowProgress = mediaPlaylist.isEnded ? 1.0 : min(1.0, Double(delayedSegCount) / 3.0)
                                    let leadProgress = min(1.0, accumulatedLiveSeconds / max(1.0, currentTarget))
                                    let visualElapsed = min(currentTarget * 0.96, currentTarget * (leadProgress * 0.75 + windowProgress * 0.25))
                                    state = .buffering(elapsed: visualElapsed, target: currentTarget)
                                }
                            }
                        } catch {
                            let nsErr = error as NSError
                            if nsErr.domain == "CueLagAESAuth" {
                                throw error
                            }
                            log("切片 #\(seg.sequence) 處理略過：\(error.localizedDescription)")
                            if nsErr.code == 403 {
                                consecutive403Count += 1
                                // If Google CDN keeps rejecting the MWEB manifest with 403, auto-fallback to IOS Innertube once per video!
                                if consecutive403Count >= 3,
                                   let pageStr = source.pageURL?.absoluteString,
                                   let vid = StreamSource.extractYouTubeVideoID(from: pageStr),
                                   lastFallbackVideoID != vid {
                                    lastFallbackVideoID = vid
                                    log("連續 3 次 HTTP 403，自動改用 YouTube iOS 客戶端重新取得串流…")
                                    startFromYouTubeVideoID(
                                        videoID: vid,
                                        fallbackTitle: source.title,
                                        pageURL: source.pageURL,
                                        initialSeekSeconds: source.initialSeekSeconds,
                                        poToken: source.poToken,
                                        cookiesHeader: source.cookiesHeader,
                                        userAgent: source.userAgent,
                                        settings: settings
                                    )
                                    return
                                }
                            }
                        }
                    }

                    if mediaPlaylist.isEnded {
                        log("HLS 影片音訊已全數送譯完成")
                        break
                    }

                    let sleepSec = max(0.8, min(2.0, Double(mediaPlaylist.targetDuration) / 2.0))
                    try? await Task.sleep(nanoseconds: UInt64(sleepSec * 1_000_000_000))
                } catch {
                    if Task.isCancelled { break }
                    if (error as NSError).domain == "CueLagAESAuth" {
                        throw error
                    }
                    log("輪詢直播清單暫時失敗：\(error.localizedDescription)")
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                }
            }
        } catch {
            if !Task.isCancelled {
                log("啟動失敗：\(error.localizedDescription)")
                setScreenAwake(false)
                state = .error(error.localizedDescription)
            }
        }
    }

    // MARK: - Mode 2: Direct Progressive MP4 VOD Pipeline (Regular YouTube Videos!)

    private func runDirectMediaVODPipeline(source: StreamSource, settings: AppSettings) async {
        do {
            connectGemini(settings: settings)

            let startSec = max(0, source.initialSeekSeconds)
            let targetDelay = settings.preferredDelay(isLive: false)
            state = .buffering(elapsed: 0, target: targetDelay)

            // Seed SubtitleStore anchor at 0 so elapsed timestamps ALWAYS match the video's true playback clock (even with &t=1285s!)
            _ = subtitleStore.registerSegmentTiming(
                sequence: 0,
                startPTS90k: 0,
                duration: 1.0
            )

            let scout = VODAudioTapScout()
            self.vodScout = scout

            let resolvedURL = source.applyingPoToken(to: source.masterURL)
            log("啟動超前音訊軌道（起點 \(Int(startSec))s，靜音硬體解碼直送 Gemini）…")
            try await scout.start(
                url: resolvedURL,
                headers: source.headers(for: resolvedURL),
                startAtSeconds: startSec
            ) { [weak self] pcmChunk, playbackSeconds in
                guard let self else { return }
                let pts90k = UInt64((max(0, playbackSeconds) * 90000.0).rounded())
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.currentAudioCursorPTS90k = pts90k
                    self.geminiClient?.sendPCM16kChunk(pcmChunk)
                }
            }

            // Wait until Scout Player has led by `targetDelay` seconds before starting Viewer Player
            let waitStart = Date()
            while !Task.isCancelled {
                let scoutPos = scout.currentPlaybackSeconds()
                let lead = max(0, scoutPos - startSec)
                let fallbackWall = Date().timeIntervalSince(waitStart)
                let currentTarget = activeSettings?.preferredDelay(isLive: false) ?? targetDelay

                if lead >= currentTarget || fallbackWall >= currentTarget + 4.0 {
                    break
                }

                state = .buffering(elapsed: max(lead, min(fallbackWall, currentTarget - 0.2)), target: currentTarget)
                try? await Task.sleep(nanoseconds: 250_000_000)
            }

            if Task.isCancelled { return }

            state = .playing
            attachAndPlayDirectVOD(source: source, startAtSeconds: startSec)
            log("一般影片延遲緩衝完成（超前 \(Int(targetDelay))s），開始同步播放！")
        } catch {
            if !Task.isCancelled {
                log("一般影片音訊啟動失敗：\(error.localizedDescription)")
                setScreenAwake(false)
                state = .error("無法擷取此影片音訊：\(error.localizedDescription)")
            }
        }
    }

    private func attachAndPlayDirectVOD(source: StreamSource, startAtSeconds: Double) {
        if let obs = vodTimeObserver {
            player?.removeTimeObserver(obs)
            vodTimeObserver = nil
        }

        let resolvedURL = source.applyingPoToken(to: source.masterURL)
        let asset = AVURLAsset(url: resolvedURL, options: ["AVURLAssetHTTPHeaderFieldsKey": source.headers(for: resolvedURL)])
        let item = AVPlayerItem(asset: asset)
        // Attach real-time CoreImage subtitle compositor so system PiP & Fullscreen also render subtitles on MP4 VODs!
        item.videoComposition = pipCompositor.makeVideoComposition(for: asset)
        let newPlayer = AVPlayer(playerItem: item)
        newPlayer.automaticallyWaitsToMinimizeStalling = true
        newPlayer.audiovisualBackgroundPlaybackPolicy = .continuesIfPossible
        self.player = newPlayer

        if startAtSeconds > 0 {
            let cm = CMTime(seconds: startAtSeconds, preferredTimescale: 600)
            newPlayer.seek(to: cm, toleranceBefore: .zero, toleranceAfter: .zero)
        }

        let interval = CMTime(seconds: 0.1, preferredTimescale: 600)
        vodTimeObserver = newPlayer.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] cmTime in
            guard let self else { return }
            if let itemErr = newPlayer.currentItem?.error ?? newPlayer.error {
                self.log("一般影片播放錯誤：\(itemErr.localizedDescription)")
                self.state = .error("影片串流播放中斷：\(itemErr.localizedDescription)")
                return
            }
            let sec = cmTime.seconds
            guard sec.isFinite && sec >= 0 else { return }

            // 1. Update in-app synchronized movie subtitles (deduplicated to avoid 30Hz SwiftUI rebuilds!)
            let pts90k = UInt64((sec * 90000.0).rounded())
            if let cue = self.subtitleStore.activeCue(atPTS90k: pts90k) {
                self.setActiveCue(translated: cue.translatedText, original: cue.originalText, id: cue.id)
            } else {
                self.setActiveCue(translated: "", original: "", id: nil)
            }

            if let src = self.currentSource, Date().timeIntervalSince(self.lastRecentSaveDate) >= 5.0 {
                self.lastRecentSaveDate = Date()
                self.recentStore.updateProgress(for: src, seconds: sec)
            }

            // 2. Keep Scout Player synced with Viewer Player's play/pause, gentle drift healing & manual scrub re-buffering
            guard let scout = self.vodScout, !self.isRebufferingVODScrub else { return }
            let targetDelay = self.activeSessionDelay
            let scoutSec = scout.currentPlaybackSeconds()
            let actualLead = scoutSec - sec

            if newPlayer.rate == 0 {
                // Pause scout if viewer is paused and lead already exceeds target delay
                if actualLead >= targetDelay {
                    scout.pause()
                }
            } else {
                if actualLead < -1.5 || actualLead > targetDelay + 12.0 {
                    // User manually scrubbed or skipped -> debounce, pause viewer briefly, and rebuild full delaySeconds lead!
                    self.scheduleVODScrubResync(to: sec, viewer: newPlayer, scout: scout, targetDelay: targetDelay)
                } else if actualLead > targetDelay + 2.5 {
                    scout.pause()
                } else if actualLead < targetDelay - 1.2 {
                    // Gently self-heal minor lead drift so translated captions NEVER fall behind viewer playback!
                    scout.setRate(1.15)
                } else {
                    scout.setRate(1.0)
                }
            }
        }

        newPlayer.play()
    }

    private func scheduleVODScrubResync(
        to targetSec: Double,
        viewer: AVPlayer,
        scout: VODAudioTapScout,
        targetDelay: Double
    ) {
        isRebufferingVODScrub = true
        vodScrubTask?.cancel()
        vodScrubTask = Task { [weak self] in
            // Debounce rapid finger dragging / double-tapping +10s
            try? await Task.sleep(nanoseconds: 450_000_000)
            guard !Task.isCancelled, let self else { return }

            let settledSec = viewer.currentTime().seconds
            let anchorSec = (settledSec.isFinite && settledSec >= 0) ? settledSec : targetSec
            let desiredDelay = self.activeSessionDelay

            viewer.pause()
            self.clearPendingTranscriptBuffers()
            self.activeTranslatedText = ""
            self.activeOriginalText = ""
            self.activeCueID = nil

            // Start Scout right at anchorSec so zero sentences at the scrub destination are skipped!
            scout.seek(toSeconds: anchorSec)
            scout.setRate(1.0)
            scout.resume()
            self.log("偵測到手動拉進度條至 \(Int(anchorSec))s，正在重建 \(Int(desiredDelay)) 秒延遲緩衝…")

            let waitStart = Date()
            while !Task.isCancelled {
                let scoutPos = scout.currentPlaybackSeconds()
                let lead = max(0, scoutPos - anchorSec)
                let wall = Date().timeIntervalSince(waitStart)
                let currentTarget = self.activeSessionDelay

                if lead >= currentTarget || wall >= currentTarget + 3.5 {
                    break
                }

                self.state = .buffering(
                    elapsed: max(lead, min(wall, currentTarget - 0.2)),
                    target: currentTarget
                )
                try? await Task.sleep(nanoseconds: 200_000_000)
            }

            guard !Task.isCancelled else { return }
            self.isRebufferingVODScrub = false
            self.state = .playing
            viewer.play()
            self.log("新進度緩衝完成（起點 \(Int(anchorSec))s，超前 \(Int(desiredDelay))s），同步恢復播放！")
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

            // Gentle ~1.8x realtime burst pacing so download + decode + upload stays ahead of live!
            try? await Task.sleep(nanoseconds: 55_000_000)
        }
    }

    // MARK: - Gemini Live Connection & Transcript Timeline Mapping

    private func makeGeminiConfig(from settings: AppSettings) -> GeminiLiveConfig {
        GeminiLiveConfig(
            apiKey: settings.apiKey,
            modelID: settings.effectiveModelID,
            targetLanguageCode: settings.targetLanguageCode,
            echoTargetLanguage: settings.echoTargetLanguage,
            systemInstruction: settings.buildSystemInstruction()
        )
    }

    private func currentPlaybackPTS90kForRescue() -> UInt64? {
        guard state == .playing, let source = currentSource else { return nil }
        if source.kind == .directMedia {
            guard let sec = player?.currentTime().seconds, sec.isFinite && sec >= 0 else { return nil }
            return UInt64((sec * 90000.0).rounded())
        }
        let delayTicks = UInt64((activeSessionDelay * 90000.0).rounded())
        guard currentAudioCursorPTS90k > delayTicks else { return nil }
        return currentAudioCursorPTS90k - delayTicks
    }

    private func connectGemini(settings: AppSettings) {
        geminiClient?.disconnect()

        let config = makeGeminiConfig(from: settings)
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
        case .connected(let isHandover):
            geminiConnected = true
            if !isHandover {
                log("Gemini Live 已就緒，開始接收即時譯文")
            }

        case .inputTranscriptDelta(let rawDelta, let dedupeSeam):
            let delta = dedupeSeam
                ? GeminiLiveClient.stripOverlap(recentTail: recentCommittedInputTail, incomingText: rawDelta)
                : rawDelta
            guard !delta.isEmpty else { return }
            if activeTurnStartPTS90k == nil {
                let latencyTicks: UInt64 = 72_000
                activeTurnStartPTS90k = currentAudioCursorPTS90k > latencyTicks
                    ? currentAudioCursorPTS90k - latencyTicks
                    : currentAudioCursorPTS90k
            }
            pendingInputText += delta

        case .outputTranscriptDelta(let rawDelta, let dedupeSeam):
            let delta = dedupeSeam
                ? GeminiLiveClient.stripOverlap(recentTail: recentCommittedOutputTail, incomingText: rawDelta)
                : rawDelta
            guard !delta.isEmpty else { return }
            if activeTurnStartPTS90k == nil {
                let latencyTicks: UInt64 = 144_000 // ~1.6s model latency compensation
                activeTurnStartPTS90k = currentAudioCursorPTS90k > latencyTicks
                    ? currentAudioCursorPTS90k - latencyTicks
                    : currentAudioCursorPTS90k
            }
            pendingOutputText += delta
            livePreviewText = pendingOutputText.trimmingCharacters(in: .whitespacesAndNewlines)

            // Movie-subtitle mode: slice off complete short lines (~10–20 CJK chars) as soon as punctuation lands
            while let (readyLine, remainingTail) = SubtitleChunker.popReadyMoviePrefix(from: pendingOutputText, maxUnits: 19) {
                commitMovieLines(translatedText: readyLine, originalText: pendingInputText, keepTail: remainingTail)
                pendingInputText = ""
            }

            // Flush any trailing unpunctuated tail after a natural 2.2s pause so the final line never hangs
            schedulePendingFlushIfNeeded()

        case .turnComplete:
            commitPendingCue()

        case .log(let msg):
            log(msg)

        case .error(let msg):
            log("Gemini 錯誤：\(msg)")

        case .disconnected(let reason):
            geminiConnected = false
            log("Gemini 斷線（\(reason)），等待自動重連…")
        }
    }

    private func commitMovieLines(translatedText: String, originalText: String, keepTail: String) {
        let lines = SubtitleChunker.splitIntoMovieLines(translatedText, maxUnits: 19)
        pendingOutputText = keepTail
        lastCueCommitDate = Date()

        guard !lines.isEmpty else {
            if keepTail.isEmpty { activeTurnStartPTS90k = nil }
            return
        }

        let latencyComp: UInt64 = 90_000 // ~1.0s tail compensation
        let endPTS = currentAudioCursorPTS90k > latencyComp ? currentAudioCursorPTS90k - latencyComp : currentAudioCursorPTS90k
        let startPTS = activeTurnStartPTS90k ?? (endPTS > 180_000 ? endPTS - 180_000 : 0)

        let distributed = SubtitleChunker.distributeTimings(
            lines: lines,
            turnStartPTS90k: startPTS,
            turnEndPTS90k: max(endPTS, startPTS &+ 144_000)
        )

        let playbackPTS = currentPlaybackPTS90kForRescue()
        var lastEndPTS = endPTS
        for (idx, item) in distributed.enumerated() {
            let cue = subtitleStore.appendCue(
                startPTS90k: item.startPTS90k,
                endPTS90k: item.endPTS90k,
                originalText: idx == 0 ? originalText : "",
                translatedText: item.text,
                playbackPTS90k: playbackPTS
            )
            cues.append(cue)
            lastEndPTS = cue.endPTS90k
            recentCommittedOutputTail = String((recentCommittedOutputTail + item.text).suffix(40))
        }
        if !originalText.isEmpty {
            recentCommittedInputTail = String((recentCommittedInputTail + originalText).suffix(40))
        }

        // Only show genuinely uncommitted tail text in the "超前" preview row (never duplicate the line just committed!)
        livePreviewText = keepTail.trimmingCharacters(in: .whitespacesAndNewlines)

        if keepTail.isEmpty {
            activeTurnStartPTS90k = nil
        } else {
            activeTurnStartPTS90k = lastEndPTS
        }
    }

    private func schedulePendingFlushIfNeeded() {
        pendingFlushTask?.cancel()
        let remaining = pendingOutputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !remaining.isEmpty else {
            pendingFlushTask = nil
            return
        }
        pendingFlushTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            guard !Task.isCancelled, let self else { return }
            if !self.pendingOutputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                self.commitPendingCue()
            }
        }
    }

    private func commitPendingCue() {
        pendingFlushTask?.cancel()
        pendingFlushTask = nil
        let translated = pendingOutputText.trimmingCharacters(in: .whitespacesAndNewlines)
        let original = pendingInputText.trimmingCharacters(in: .whitespacesAndNewlines)

        pendingOutputText = ""
        pendingInputText = ""

        guard !translated.isEmpty else {
            activeTurnStartPTS90k = nil
            return
        }

        commitMovieLines(translatedText: translated, originalText: original, keepTail: "")
    }

    // MARK: - AVPlayer & Legible Output (HLS In-App + Native PiP Sync)

    private func attachAndPlayHLS(localMasterURL: URL, initialSeekSeconds: Double) {
        if let oldItem = player?.currentItem, let oldOutput = legibleOutput {
            oldItem.remove(oldOutput)
        }

        let item = AVPlayerItem(url: localMasterURL)
        let output = AVPlayerItemLegibleOutput()
        output.suppressesPlayerRendering = false
        output.setDelegate(self, queue: DispatchQueue.main)
        item.add(output)
        self.legibleOutput = output

        if let existing = player {
            existing.replaceCurrentItem(with: item)
            if initialSeekSeconds > 0 {
                existing.seek(to: CMTime(seconds: initialSeekSeconds, preferredTimescale: 600))
            }
            existing.play()
        } else {
            let newPlayer = AVPlayer(playerItem: item)
            newPlayer.automaticallyWaitsToMinimizeStalling = true
            newPlayer.audiovisualBackgroundPlaybackPolicy = .continuesIfPossible
            self.player = newPlayer
            if initialSeekSeconds > 0 {
                newPlayer.seek(to: CMTime(seconds: initialSeekSeconds, preferredTimescale: 600))
            }
            newPlayer.play()
        }

        Task {
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            if let group = (try? await item.asset.loadMediaSelectionGroup(for: .legible)) ?? nil,
               let cueLagOption = group.options.first(where: { $0.displayName.contains("CueLag") }) ?? group.options.first {
                item.select(cueLagOption, in: group)
            }
        }

        // Start a gentle live HLS playback stall watchdog so AVPlayer auto-recovers if a segment hiccups
        hlsWatchdogTask?.cancel()
        hlsWatchdogTask = Task { [weak self] in
            var stalledTicks = 0
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard let self, self.state == .playing, let p = self.player, let current = p.currentItem else { continue }

                if let err = current.error ?? p.error {
                    self.log("AVPlayer 發生錯誤：\(err.localizedDescription)，自動重建連線…")
                    self.resyncPlayerToCurrentDelay()
                    return
                }

                if p.timeControlStatus == .waitingToPlayAtSpecifiedRate {
                    stalledTicks += 1
                    if stalledTicks == 3 {
                        let reason = p.reasonForWaitingToPlay?.rawValue ?? "buffering"
                        self.log("直播播放緩衝等待中（\(reason)），嘗試自動續播…")
                        p.play()
                    } else if stalledTicks >= 6 {
                        self.log("直播停滯超過 12 秒，自動重新對齊延遲視窗…")
                        self.resyncPlayerToCurrentDelay()
                        return
                    }
                } else {
                    stalledTicks = 0
                }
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
            if joined.isEmpty {
                self.setActiveCue(translated: "", original: "", id: nil)
            } else if let matched = self.subtitleStore.findBestCue(matchingTranslatedText: joined) {
                self.setActiveCue(translated: joined, original: matched.originalText, id: matched.id)
            } else {
                self.setActiveCue(translated: joined, original: "", id: nil)
            }
        }
    }

    // MARK: - HTTP Fetch Helpers (with googlevideo 403 Recovery)

    private func fetchText(url: URL, source: StreamSource) async throws -> String {
        let data = try await fetchSegmentWith403Recovery(url: url, source: source)
        guard let text = String(data: data, encoding: .utf8) else {
            throw NSError(domain: "CueLag", code: -2, userInfo: [NSLocalizedDescriptionKey: "無法解碼 UTF-8 內容"])
        }
        return text
    }

    private func fetchAESKey(uri: URL, source: StreamSource) async throws -> Data {
        if let cached = cachedAESKeys[uri] {
            return cached
        }
        let headers = source.headers(for: uri)
        var req = URLRequest(url: uri)
        for (k, v) in headers {
            req.setValue(v, forHTTPHeaderField: k)
        }
        let (data, resp) = try await downloadSession.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            if http.statusCode == 401 || http.statusCode == 403 {
                throw NSError(
                    domain: "CueLagAESAuth",
                    code: http.statusCode,
                    userInfo: [NSLocalizedDescriptionKey: "此 Weverse 直播採用 AES-128 加密保護（HTTP \(http.statusCode)），請先在「瀏覽」分頁登入 Weverse 帳號後再開啟直播。"]
                )
            }
            throw NSError(domain: "CueLag", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: "AES 金鑰下載失敗（HTTP \(http.statusCode)）"])
        }
        guard data.count == 16 else {
            throw NSError(domain: "CueLag", code: -4, userInfo: [NSLocalizedDescriptionKey: "AES 金鑰格式異常（\(data.count) bytes）"])
        }
        cachedAESKeys[uri] = data
        proxyServer.seedDecryptionKey(uri: uri, data: data)
        log("已取得並快取 HLS AES-128 解密金鑰（16 bytes），已同步至本機代理")
        return data
    }

    private func fetchSegmentWith403Recovery(url: URL, source: StreamSource) async throws -> Data {
        let primaryURL = source.applyingPoToken(to: url)
        let cleanHeaders = source.headers(for: primaryURL)

        do {
            return try await fetchData(url: primaryURL, headers: cleanHeaders)
        } catch let err as NSError where err.code == 403 {
            // Attempt 2: Pure AppleCoreMedia style (zero cookies, zero Origin/Referer)
            let bareHeaders = ["User-Agent": "AppleCoreMedia/1.0.0.22B91 (iPhone; U; CPU OS 18_1_1 like Mac OS X; zh_tw)"]
            do {
                return try await fetchData(url: primaryURL, headers: bareHeaders)
            } catch let err2 as NSError where err2.code == 403 {
                // Attempt 3: Original URL with full cookies/headers (for non-YouTube sites like Weverse)
                return try await fetchData(url: url, headers: source.httpHeaders)
            }
        }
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
