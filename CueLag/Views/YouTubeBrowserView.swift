import SwiftUI
import UIKit
import WebKit

struct YouTubeBrowserView: View {
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var coordinator: CueLagCoordinator
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    var onOpenSettings: () -> Void

    @StateObject private var webController = YouTubeWebController()
    @State private var addressInput: String = "https://m.youtube.com/live"
    @State private var showingManualURLSheet: Bool = false
    @State private var manualURLInput: String = ""
    @State private var showClipboardURLBanner: Bool = false
    @State private var lastDismissedPasteCount: Int = -1

    /// Show the floating CueLag capsule ONLY on a real YouTube watch/live/shorts page OR Weverse Live page.
    private var shouldShowFloatingPill: Bool {
        webController.isOnSupportedWatchPage && !webController.pillDismissedForCurrentVideo
    }

    var body: some View {
        NavigationStack {
            ZStack(alignment: .bottomTrailing) {
                VStack(spacing: 0) {
                    compactTopBar

                    if let autoReq = coordinator.pendingAutoLaunch {
                        autoLaunchStatusBanner(autoReq)
                            .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                    } else if showClipboardURLBanner {
                        clipboardBanner
                            .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                    }

                    if webController.isLoading && webController.estimatedProgress < 1.0 {
                        ProgressView(value: min(1.0, max(0.08, webController.estimatedProgress)))
                            .progressViewStyle(.linear)
                            .tint(.accentColor)
                            .frame(height: 2)
                            .accessibilityLabel("頁面載入進度")
                    } else {
                        Divider()
                    }

                    YouTubeWebViewRepresentable(controller: webController)
                        .ignoresSafeArea(edges: .bottom)
                }

                if shouldShowFloatingPill {
                    floatingCapsulePill
                        .transition(
                            reduceMotion
                                ? .opacity
                                : .scale(scale: 0.88, anchor: .bottomTrailing).combined(with: .opacity)
                        )
                        .padding(.trailing, 14)
                        .padding(.bottom, 14)
                }
            }
            .toolbar(webController.isTabBarHidden ? .hidden : .visible, for: .tabBar)
            .animation(
                reduceMotion ? .easeInOut(duration: 0.15) : .easeInOut(duration: 0.22),
                value: webController.isTabBarHidden
            )
            .animation(
                reduceMotion ? .easeInOut(duration: 0.15) : .spring(response: 0.32, dampingFraction: 0.84),
                value: shouldShowFloatingPill
            )
            .animation(
                reduceMotion ? .easeInOut(duration: 0.15) : .easeInOut(duration: 0.2),
                value: showClipboardURLBanner
            )
            .animation(
                reduceMotion ? .easeInOut(duration: 0.15) : .easeInOut(duration: 0.2),
                value: coordinator.pendingAutoLaunch != nil
            )
            .navigationBarHidden(true)
            .onDisappear {
                webController.isTabBarHidden = false
            }
            .onAppear {
                checkClipboardURLSafely()
                consumePendingBrowserURLIfNeeded()
            }
            .onChange(of: scenePhase) { newPhase in
                if newPhase == .active {
                    checkClipboardURLSafely()
                }
            }
            .onChange(of: coordinator.pendingBrowserURL) { _ in
                consumePendingBrowserURLIfNeeded()
            }
            .onChange(of: webController.detectedSource) { newSource in
                guard let source = newSource,
                      webController.isOnSupportedWatchPage,
                      settings.hasValidAPIKey,
                      coordinator.state == .idle,
                      !coordinator.isShowingPlayer else { return }

                if let req = coordinator.pendingAutoLaunch {
                    if Date().timeIntervalSince(req.requestedAt) > 60 {
                        coordinator.pendingAutoLaunch = nil
                    } else {
                        let sourceVid = webController.detectedWatchVideoID
                            ?? StreamSource.extractYouTubeVideoID(from: source.pageURL?.absoluteString ?? "")
                        let sourceHost = (source.pageURL?.host ?? "").lowercased()
                        let matches: Bool = {
                            if let expVid = req.expectedVideoID {
                                return sourceVid == expVid
                            }
                            if let expHost = req.expectedHost, !expHost.isEmpty {
                                return sourceHost.contains(expHost) || expHost.contains(sourceHost)
                            }
                            return true
                        }()
                        guard matches else { return }
                        coordinator.pendingAutoLaunch = nil
                        let launchSource: StreamSource
                        if !source.isLive && req.seekSeconds > 2.0 {
                            launchSource = StreamSource(
                                masterURL: source.masterURL,
                                pageURL: source.pageURL,
                                title: source.title,
                                kind: source.kind,
                                isLive: false,
                                initialSeekSeconds: req.seekSeconds,
                                poToken: source.poToken,
                                cookiesHeader: source.cookiesHeader,
                                userAgent: source.userAgent,
                                referer: source.referer
                            )
                        } else {
                            launchSource = source
                        }
                        launchDirectSource(launchSource)
                        return
                    }
                }

                if settings.autoTakeoverLive {
                    launchDirectSource(source)
                }
            }
            .onChange(of: webController.detectedWatchTitle) { newTitle in
                if webController.isOnSupportedWatchPage {
                    coordinator.updateCurrentTitleIfGeneric(newTitle, forPageURL: webController.currentURLString)
                }
            }
            .sheet(isPresented: $showingManualURLSheet) {
                manualURLSheet
            }
        }
    }

    // MARK: - Auto-Launch Stream Acquisition Banner

    private func autoLaunchStatusBanner(_ req: PendingAutoLaunch) -> some View {
        HStack(spacing: 10) {
            ProgressView()
                .controlSize(.small)
                .tint(.accentColor)

            Text("正在載入串流並自動續播（若未開始可點一下影片）")
                .font(.caption.weight(.medium))
                .foregroundColor(.primary)
                .lineLimit(1)

            Spacer(minLength: 4)

            Button {
                coordinator.pendingAutoLaunch = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.secondary)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("取消自動續播")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color.accentColor.opacity(0.12))
    }

    // MARK: - Zero-Popup Clipboard URL Banner (Uses iOS detectPatterns + Native PasteButton)

    private var clipboardBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "link.circle.fill")
                .font(.subheadline)
                .foregroundColor(.accentColor)

            Text("偵測到剪貼簿網址")
                .font(.footnote.weight(.medium))
                .foregroundColor(.primary)
                .lineLimit(1)

            Spacer(minLength: 4)

            PasteButton(payloadType: String.self) { strings in
                lastDismissedPasteCount = UIPasteboard.general.changeCount
                showClipboardURLBanner = false
                if let raw = strings.first?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
                    CueLagHaptics.impact(.medium)
                    openPastedQuickURL(raw)
                }
            }
            .buttonBorderShape(.capsule)
            .controlSize(.small)
            .tint(.accentColor)

            Button {
                lastDismissedPasteCount = UIPasteboard.general.changeCount
                showClipboardURLBanner = false
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.secondary)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("關閉剪貼簿網址提示")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color(.secondarySystemBackground))
    }

    private func checkClipboardURLSafely() {
        let changeCount = UIPasteboard.general.changeCount
        guard changeCount != lastDismissedPasteCount else { return }
        UIPasteboard.general.detectPatterns(for: [.probableWebURL]) { result in
            DispatchQueue.main.async {
                if case .success(let patterns) = result, patterns.contains(.probableWebURL) {
                    if UIPasteboard.general.changeCount != lastDismissedPasteCount {
                        showClipboardURLBanner = true
                    }
                } else {
                    showClipboardURLBanner = false
                }
            }
        }
    }

    private func openPastedQuickURL(_ raw: String) {
        let lower = raw.lowercased()
        let isYouTube = StreamSource.extractYouTubeVideoID(from: raw) != nil
        let isDirectMedia = lower.contains(".m3u8") || lower.contains("/api/manifest/hls_") || lower.contains(".mp4")

        if (isYouTube || isDirectMedia) && settings.hasValidAPIKey {
            Task {
                let cookies = await webController.currentCookieHeader(forHost: "youtube.com")
                webController.pauseAndMuteAllVideos()
                coordinator.startFromURLInput(
                    rawText: raw,
                    poToken: webController.capturedPoToken,
                    cookiesHeader: cookies,
                    userAgent: YouTubeWebController.mobileSafariUserAgent,
                    settings: settings
                )
            }
        } else {
            addressInput = raw
            navigateToInput(raw)
        }
    }

    private func consumePendingBrowserURLIfNeeded() {
        guard let target = coordinator.pendingBrowserURL, !target.isEmpty else { return }
        coordinator.pendingBrowserURL = nil
        addressInput = target
        navigateToInput(target, clearPendingAutoLaunch: false)
    }

    // MARK: - Minimalist Single Top Bar (44pt Accessible Targets)

    private var compactTopBar: some View {
        HStack(spacing: 4) {
            Button {
                CueLagHaptics.impact(.light)
                webController.goBack()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.body.weight(.semibold))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .disabled(!webController.canGoBack)
            .accessibilityLabel("上一頁")

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.footnote)
                    .foregroundColor(.secondary)
                    .accessibilityHidden(true)

                TextField("貼上 YouTube / Weverse 網址或搜尋", text: $addressInput)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
                    .keyboardType(.URL)
                    .submitLabel(.go)
                    .font(.subheadline)
                    .onSubmit {
                        navigateToInput(addressInput)
                    }

                if !addressInput.isEmpty {
                    Button {
                        addressInput = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                            .frame(minWidth: 30, minHeight: 34)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("清除網址")
                } else {
                    Button {
                        if let clip = UIPasteboard.general.string, !clip.isEmpty {
                            CueLagHaptics.impact(.light)
                            addressInput = clip
                            navigateToInput(clip)
                        }
                    } label: {
                        Image(systemName: "doc.on.clipboard")
                            .font(.subheadline)
                            .foregroundColor(.accentColor)
                            .frame(minWidth: 30, minHeight: 34)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("貼上剪貼簿網址並前往")
                }
            }
            .padding(.leading, 12)
            .padding(.trailing, 6)
            .frame(minHeight: 38)
            .background(Color(.secondarySystemBackground))
            .clipShape(Capsule())

            Menu {
                Section("平台快速切換") {
                    Button {
                        navigateToInput("https://m.youtube.com/live")
                    } label: {
                        Label("YouTube 直播首頁", systemImage: "dot.radiowaves.left.and.right")
                    }

                    Button {
                        navigateToInput("https://m.youtube.com")
                    } label: {
                        Label("YouTube 首頁", systemImage: "play.rectangle.fill")
                    }

                    Button {
                        navigateToInput("https://weverse.io")
                    } label: {
                        Label("Weverse Live", systemImage: "sparkles.tv")
                    }
                }

                Divider()

                Button {
                    if let clip = UIPasteboard.general.string, !clip.isEmpty {
                        addressInput = clip
                        navigateToInput(clip)
                    }
                } label: {
                    Label("貼上剪貼簿網址", systemImage: "doc.on.clipboard")
                }

                Button {
                    showingManualURLSheet = true
                } label: {
                    Label("手動貼網址直開", systemImage: "link")
                }

                Divider()

                Button {
                    CueLagHaptics.selection()
                    webController.forceRescan()
                } label: {
                    Label("重新掃描串流", systemImage: "antenna.radiowaves.left.and.right")
                }

                Button {
                    webController.reload()
                } label: {
                    Label(webController.isLoading ? "停止載入" : "重新整理頁面", systemImage: webController.isLoading ? "xmark" : "arrow.clockwise")
                }

                Button {
                    CueLagHaptics.selection()
                    webController.isTabBarHidden.toggle()
                } label: {
                    Label(
                        webController.isTabBarHidden ? "顯示底部導覽列" : "收起底部導覽列",
                        systemImage: webController.isTabBarHidden ? "rectangle.bottomthird.inset.filled" : "arrow.down.to.line"
                    )
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.title3)
                    .foregroundColor(.primary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("更多瀏覽器選項")
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(Color(.systemBackground))
        .onChange(of: webController.currentURLString) { updated in
            if !updated.isEmpty {
                addressInput = updated
            }
        }
    }

    // MARK: - Translucent Floating Capsule Pill (Functional Layer Only, Single Prominent CTA)

    private var floatingCapsulePill: some View {
        let source = webController.detectedSource
        let isLive = source?.isLive ?? webController.isOnWeverseLivePage
        let delayForMode = Int(settings.preferredDelay(isLive: isLive))
        let isWeverseWaitingStream = webController.isOnWeverseLivePage && source == nil
        let ctaTitle: String = {
            if !settings.hasValidAPIKey {
                return "先填 API Key"
            }
            if isWeverseWaitingStream {
                return "按播放後偵測"
            }
            return "CueLag \(delayForMode)s"
        }()

        return HStack(spacing: 4) {
            Button {
                if !settings.hasValidAPIKey {
                    CueLagHaptics.notification(.warning)
                    onOpenSettings()
                } else if let src = source {
                    CueLagHaptics.impact(.medium)
                    launchDirectSource(src)
                } else if let vid = webController.detectedWatchVideoID {
                    CueLagHaptics.impact(.medium)
                    launchByVideoID(vid, title: webController.detectedWatchTitle)
                } else if webController.isOnWeverseLivePage {
                    CueLagHaptics.selection()
                    webController.forceRescan()
                }
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: isLive ? "dot.radiowaves.left.and.right" : "captions.bubble.fill")
                        .font(.subheadline.weight(.semibold))

                    Text(ctaTitle)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)

                    if isLive && settings.hasValidAPIKey && !isWeverseWaitingStream {
                        Text("LIVE")
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(Color.white.opacity(0.22))
                            .clipShape(Capsule())
                    }
                }
                .foregroundColor(.white)
                .padding(.horizontal, 14)
                .frame(minHeight: 44)
                .background(
                    Capsule()
                        .fill(!settings.hasValidAPIKey ? Color.orange : (isWeverseWaitingStream ? Color.secondary : Color.accentColor))
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel(settings.hasValidAPIKey ? "開啟 CueLag 延遲字幕，延遲 \(delayForMode) 秒" : "前往設定填寫 Gemini API Key")

            Button {
                CueLagHaptics.impact(.light)
                webController.dismissPillForCurrentVideo()
            } label: {
                Image(systemName: "xmark")
                    .font(.footnote.weight(.semibold))
                    .foregroundColor(.secondary)
                    .frame(width: 40, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("隱藏此影片的 CueLag 提示")
        }
        .padding(4)
        .cueLagFloatingCapsuleGlass(reduceTransparency: reduceTransparency)
    }

    private var manualURLSheet: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        TextField("YouTube / Weverse / .m3u8 網址", text: $manualURLInput)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled(true)
                            .keyboardType(.URL)
                        if manualURLInput.isEmpty {
                            Button {
                                if let clip = UIPasteboard.general.string {
                                    CueLagHaptics.impact(.light)
                                    manualURLInput = clip
                                }
                            } label: {
                                Text("貼上")
                                    .font(.subheadline.weight(.medium))
                            }
                        }
                    }
                } header: {
                    Text("貼上 YouTube／Weverse 網址，或 .m3u8 / .mp4 串流")
                }

                Section {
                    Button {
                        let raw = manualURLInput.trimmingCharacters(in: .whitespacesAndNewlines)
                        showingManualURLSheet = false
                        CueLagHaptics.impact(.medium)
                        openPastedQuickURL(raw)
                    } label: {
                        HStack {
                            Spacer()
                            Label("直接啟動 CueLag", systemImage: "captions.bubble.fill")
                                .font(.body.weight(.semibold))
                            Spacer()
                        }
                    }
                    .disabled(manualURLInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .navigationTitle("貼上網址直開")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { showingManualURLSheet = false }
                }
            }
        }
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
    }

    private func navigateToInput(_ raw: String, clearPendingAutoLaunch: Bool = true) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if clearPendingAutoLaunch {
            coordinator.pendingAutoLaunch = nil
        }

        if trimmed.lowercased().contains(".m3u8"), let url = URL(string: trimmed) {
            let src = StreamSource(
                masterURL: url,
                pageURL: nil,
                title: "HLS 直播串流",
                kind: .hls,
                isLive: true,
                cookiesHeader: nil,
                userAgent: YouTubeWebController.mobileSafariUserAgent,
                referer: nil
            )
            launchDirectSource(src)
            return
        }

        if let videoID = StreamSource.extractYouTubeVideoID(from: trimmed) {
            let startSec = StreamSource.extractStartTimeSeconds(from: trimmed)
            let suffix = startSec > 0 ? "&t=\(Int(startSec))s" : ""
            webController.load(urlString: "https://m.youtube.com/watch?v=\(videoID)\(suffix)")
            return
        }

        if trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://") {
            webController.load(urlString: trimmed)
        } else if trimmed.contains(".") && !trimmed.contains(" ") {
            webController.load(urlString: "https://\(trimmed)")
        } else {
            let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? trimmed
            webController.load(urlString: "https://m.youtube.com/results?search_query=\(encoded)")
        }
    }

    private func launchDirectSource(_ source: StreamSource) {
        webController.pauseAndMuteAllVideos()
        coordinator.startSession(source: source, settings: settings)
    }

    private func launchByVideoID(_ videoID: String, title: String) {
        webController.pauseAndMuteAllVideos()
        Task {
            let currentHref = webController.currentURLString
            let startSec = StreamSource.extractStartTimeSeconds(from: currentHref)
            let cookies = await webController.currentCookieHeader(forHost: "youtube.com")
            coordinator.startFromYouTubeVideoID(
                videoID: videoID,
                fallbackTitle: title,
                pageURL: URL(string: currentHref),
                initialSeekSeconds: startSec,
                poToken: webController.capturedPoToken,
                cookiesHeader: cookies,
                userAgent: YouTubeWebController.mobileSafariUserAgent,
                settings: settings
            )
        }
    }
}

// MARK: - Weak WKScriptMessageHandler Proxy (Prevents WKUserContentController Retain Cycle)

private final class WeakScriptMessageProxy: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?

    init(target: WKScriptMessageHandler) {
        self.target = target
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(userContentController, didReceive: message)
    }
}

// MARK: - WKWebView Controller (YouTube Watch-Page Guard + Weverse Live Full Support)

@MainActor
final class YouTubeWebController: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler, UIGestureRecognizerDelegate {
    static let mobileSafariUserAgent =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 17_6 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.6 Mobile/15E148 Safari/604.1"

    @Published var currentURLString: String = "https://m.youtube.com/live"
    @Published var canGoBack: Bool = false
    @Published var isLoading: Bool = false
    @Published var estimatedProgress: Double = 0.0
    @Published var isTabBarHidden: Bool = false
    @Published var detectedSource: StreamSource?
    @Published var detectedWatchVideoID: String?
    @Published var isOnWeverseLivePage: Bool = false
    @Published var detectedWatchTitle: String = "YouTube 影片"
    @Published var capturedPoToken: String?
    @Published var pillDismissedForCurrentVideo: Bool = false

    var isOnSupportedWatchPage: Bool {
        detectedWatchVideoID != nil || isOnWeverseLivePage
    }

    weak var webView: WKWebView? {
        didSet {
            progressObservation?.invalidate()
            progressObservation = webView?.observe(\.estimatedProgress, options: [.new]) { [weak self] view, _ in
                let prog = view.estimatedProgress
                Task { @MainActor [weak self] in
                    self?.estimatedProgress = prog
                }
            }
        }
    }
    private var progressObservation: NSKeyValueObservation?
    private var lastDetectedURLString: String?
    private var lastWatchKey: String?

    func load(urlString: String) {
        guard let url = URL(string: urlString) else { return }
        resetWatchState()
        isTabBarHidden = false
        currentURLString = urlString
        webView?.load(URLRequest(url: url))
    }

    @objc func handleWebScrollPan(_ recognizer: UIPanGestureRecognizer) {
        guard recognizer.state == .changed else { return }
        let translation = recognizer.translation(in: recognizer.view)
        // Ignore horizontal swipes (back/forward navigation gestures or horizontal carousels)
        guard abs(translation.y) > abs(translation.x) * 1.35 else { return }

        if translation.y < -36 {
            // Finger moving up -> scrolling down -> tuck bottom Tab Bar away cleanly
            if !isTabBarHidden {
                isTabBarHidden = true
            }
        } else if translation.y > 36 {
            // Finger moving down -> scrolling up -> bring bottom Tab Bar back
            if isTabBarHidden {
                isTabBarHidden = false
            }
        }
    }

    nonisolated func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        true
    }

    func goBack() {
        webView?.goBack()
    }

    func reload() {
        if isLoading {
            webView?.stopLoading()
        } else {
            webView?.reload()
        }
    }

    func dismissPillForCurrentVideo() {
        pillDismissedForCurrentVideo = true
    }

    func forceRescan() {
        pillDismissedForCurrentVideo = false
        webView?.evaluateJavaScript("window.__cueLagScan && window.__cueLagScan();", completionHandler: nil)
    }

    func pauseAndMuteAllVideos() {
        let js = """
        document.querySelectorAll('video, audio').forEach(function(el) {
            try { el.pause(); el.muted = true; } catch(e) {}
        });
        """
        webView?.evaluateJavaScript(js, completionHandler: nil)
    }

    func currentCookieHeader(forHost host: String) async -> String? {
        guard let store = webView?.configuration.websiteDataStore.httpCookieStore else { return nil }
        let cookies = await store.allCookies()
        let lowerHost = host.lowercased()
        let isWeverse = lowerHost.contains("weverse") || lowerHost.contains("naver") || lowerHost.contains("pstatic")
        let relevant = cookies.filter { cookie in
            let domain = cookie.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
            if isWeverse {
                return lowerHost.hasSuffix(domain) || domain.contains("weverse") || domain.contains("naver") || domain.contains("pstatic")
            }
            return lowerHost.hasSuffix(domain) || domain.contains("youtube.com") || domain.contains("google.com")
        }
        guard !relevant.isEmpty else { return nil }
        return relevant.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
    }

    private func resetWatchState() {
        detectedSource = nil
        detectedWatchVideoID = nil
        isOnWeverseLivePage = false
        lastDetectedURLString = nil
        lastWatchKey = nil
        pillDismissedForCurrentVideo = false
    }

    private static func isWeverseHost(_ urlString: String) -> Bool {
        guard let host = URL(string: urlString)?.host?.lowercased() else { return false }
        return host.contains("weverse.io")
    }

    private static func isWeverseLiveURL(_ urlString: String) -> Bool {
        guard let url = URL(string: urlString),
              let host = url.host?.lowercased(),
              host.contains("weverse.io") else { return false }
        let path = url.path.lowercased()
        return path.contains("/live/")
    }

    // MARK: - WKUIDelegate (Supports Weverse OAuth / Login Popups Inside WKWebView)

    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if navigationAction.targetFrame == nil, let url = navigationAction.request.url {
            webView.load(URLRequest(url: url))
        }
        return nil
    }

    // MARK: - WKNavigationDelegate

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        isLoading = true
        updateNavigationState(webView)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        isLoading = false
        estimatedProgress = 1.0
        updateNavigationState(webView)
        forceRescan()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        isLoading = false
        updateNavigationState(webView)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        isLoading = false
        updateNavigationState(webView)
    }

    private func updateNavigationState(_ webView: WKWebView) {
        canGoBack = webView.canGoBack
        if let urlStr = webView.url?.absoluteString {
            currentURLString = urlStr
            updateWatchPageDetection(pageURLString: urlStr, pageTitle: webView.title ?? "")
        }
    }

    private func cleanVideoTitle(_ raw: String) -> String? {
        let stripped = raw
            .replacingOccurrences(of: " - YouTube", with: "")
            .replacingOccurrences(of: " - Weverse", with: "")
            .replacingOccurrences(of: " | Weverse", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !stripped.isEmpty,
              stripped.lowercased() != "youtube",
              stripped.lowercased() != "weverse" else { return nil }
        return stripped
    }

    private func updateWatchPageDetection(pageURLString: String, pageTitle: String) {
        if let vid = StreamSource.extractYouTubeVideoID(from: pageURLString) {
            let key = "yt:\(vid)"
            if lastWatchKey != key {
                lastWatchKey = key
                lastDetectedURLString = nil
                detectedSource = nil
                pillDismissedForCurrentVideo = false
                detectedWatchTitle = "YouTube 影片"
            }
            detectedWatchVideoID = vid
            isOnWeverseLivePage = false
            applyTitleIfBetter(pageTitle)
        } else if Self.isWeverseLiveURL(pageURLString) {
            let key = "wv:\(URL(string: pageURLString)?.path ?? pageURLString)"
            if lastWatchKey != key {
                lastWatchKey = key
                lastDetectedURLString = nil
                detectedSource = nil
                pillDismissedForCurrentVideo = false
                detectedWatchTitle = "Weverse Live"
            }
            detectedWatchVideoID = nil
            isOnWeverseLivePage = true
            applyTitleIfBetter(pageTitle)
        } else {
            if lastWatchKey != nil || detectedSource != nil {
                resetWatchState()
            }
        }
    }

    private func applyTitleIfBetter(_ rawTitle: String) {
        guard let goodTitle = cleanVideoTitle(rawTitle) else { return }
        detectedWatchTitle = goodTitle
        if let src = detectedSource,
           ["YouTube 影片", "YouTube 直播", "YouTube", "Weverse Live", "Weverse"].contains(src.title) {
            detectedSource = StreamSource(
                masterURL: src.masterURL,
                pageURL: src.pageURL,
                title: goodTitle,
                kind: src.kind,
                isLive: src.isLive,
                initialSeekSeconds: src.initialSeekSeconds,
                poToken: src.poToken,
                cookiesHeader: src.cookiesHeader,
                userAgent: src.userAgent,
                referer: src.referer
            )
        }
    }

    // MARK: - WKScriptMessageHandler

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        guard message.name == "cueLagSniffer",
              let dict = message.body as? [String: Any],
              let eventType = dict["type"] as? String else { return }

        if eventType == "potoken", let tok = dict["token"] as? String, !tok.isEmpty {
            capturedPoToken = tok
            if let existing = detectedSource, existing.poToken == nil {
                detectedSource = StreamSource(
                    masterURL: existing.masterURL,
                    pageURL: existing.pageURL,
                    title: existing.title,
                    kind: existing.kind,
                    isLive: existing.isLive,
                    initialSeekSeconds: existing.initialSeekSeconds,
                    poToken: tok,
                    cookiesHeader: existing.cookiesHeader,
                    userAgent: existing.userAgent,
                    referer: existing.referer
                )
            }
            return
        }

        if eventType == "page" {
            let href = dict["pageUrl"] as? String ?? ""
            let title = dict["title"] as? String ?? ""
            if !href.isEmpty {
                currentURLString = href
                updateWatchPageDetection(pageURLString: href, pageTitle: title)
            }
            return
        }

        if eventType == "media", let urlString = dict["url"] as? String {
            let pageURLString = dict["pageUrl"] as? String ?? webView?.url?.absoluteString ?? ""
            let isYTWatch = StreamSource.extractYouTubeVideoID(from: pageURLString) != nil
            let isWeverse = Self.isWeverseHost(pageURLString)
            guard isYTWatch || isWeverse else { return }

            if let ytVid = StreamSource.extractYouTubeVideoID(from: pageURLString), detectedWatchVideoID != ytVid {
                updateWatchPageDetection(pageURLString: pageURLString, pageTitle: dict["title"] as? String ?? "")
            } else if isWeverse && !isOnWeverseLivePage {
                isOnWeverseLivePage = true
                lastWatchKey = "wv:\(URL(string: pageURLString)?.path ?? pageURLString)"
            }

            let title = (dict["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let kindStr = dict["kind"] as? String ?? "hls"
            let isLive = (dict["isLive"] as? Bool) ?? (kindStr == "hls")
            let currentVideoSec = (dict["currentTime"] as? Double) ?? 0

            Task { @MainActor [weak self] in
                await self?.handleDetectedMedia(
                    urlString: urlString,
                    kind: kindStr == "direct" ? .directMedia : .hls,
                    isLive: isLive,
                    title: title,
                    pageURLString: pageURLString,
                    currentVideoSec: currentVideoSec
                )
            }
        }
    }

    private func handleDetectedMedia(
        urlString: String,
        kind: StreamKind,
        isLive: Bool,
        title: String,
        pageURLString: String,
        currentVideoSec: Double
    ) async {
        guard isOnSupportedWatchPage, let mediaURL = URL(string: urlString) else { return }

        let incomingHasPot = urlString.contains("pot=") || urlString.contains("/pot/")
        let existingHasPot = (detectedSource?.masterURL.absoluteString.contains("pot=") ?? false) ||
                             (detectedSource?.masterURL.absoluteString.contains("/pot/") ?? false)

        if let existing = detectedSource, existing.kind == .hls, kind == .directMedia, !(incomingHasPot && !existingHasPot) {
            return
        }
        if lastDetectedURLString == urlString && detectedSource != nil {
            return
        }
        if existingHasPot && !incomingHasPot && detectedSource?.kind == kind {
            return
        }
        lastDetectedURLString = urlString

        let pageURL = URL(string: pageURLString) ?? webView?.url
        let urlTime = StreamSource.extractStartTimeSeconds(from: pageURLString)
        let seekSec = currentVideoSec > 2.0 ? currentVideoSec : urlTime
        let cookieHost = Self.isWeverseHost(pageURLString) ? "weverse.io" : (mediaURL.host ?? "youtube.com")
        let cookieHeader = await currentCookieHeader(forHost: cookieHost)

        let fallbackTitle = Self.isWeverseHost(pageURLString)
            ? "Weverse Live"
            : (isLive ? "YouTube 直播" : "YouTube 影片")

        let bestTitle = cleanVideoTitle(title)
            ?? cleanVideoTitle(detectedWatchTitle)
            ?? cleanVideoTitle(webView?.title ?? "")
            ?? fallbackTitle

        detectedWatchTitle = bestTitle

        let referer = Self.isWeverseHost(pageURLString)
            ? "https://weverse.io/"
            : (pageURL?.absoluteString ?? "https://m.youtube.com/")

        detectedSource = StreamSource(
            masterURL: mediaURL,
            pageURL: pageURL,
            title: bestTitle,
            kind: kind,
            isLive: isLive,
            initialSeekSeconds: isLive ? 0 : seekSec,
            poToken: Self.isWeverseHost(pageURLString) ? nil : capturedPoToken,
            cookiesHeader: cookieHeader,
            userAgent: Self.mobileSafariUserAgent,
            referer: referer
        )
    }

    /// Injected at document start:
    /// - Disables ManagedMediaSource/MediaSource so YouTube & Weverse use native iOS HLS / MP4
    /// - On YouTube: strictly ignores homepage/feed muted previews (watch/live/shorts pages only)
    /// - On Weverse: captures Naver/Prism HLS (.m3u8) live & replay streams + real live title
    static let snifferScript: String = """
    (function() {
        if (window.__cueLagInstalled) return;
        window.__cueLagInstalled = true;

        try {
            Object.defineProperty(window, 'ManagedMediaSource', { value: undefined, configurable: true });
        } catch (e) {}
        try {
            Object.defineProperty(window, 'MediaSource', { value: undefined, configurable: true });
        } catch (e) {}

        var lastPageHref = '';
        var lastReportedTitle = '';

        function post(obj) {
            try {
                window.webkit.messageHandlers.cueLagSniffer.postMessage(obj);
            } catch (e) {}
        }

        function currentHost() {
            try { return (location.hostname || '').toLowerCase(); } catch (e) { return ''; }
        }

        function isYouTubeHost() {
            var h = currentHost();
            return h.indexOf('youtube.com') !== -1 || h.indexOf('youtu.be') !== -1;
        }

        function isWeverseHost() {
            return currentHost().indexOf('weverse.io') !== -1;
        }

        function isWeverseLivePath() {
            if (!isWeverseHost()) return false;
            try { return (location.pathname || '').toLowerCase().indexOf('/live/') !== -1; } catch (e) { return false; }
        }

        function currentVideoID() {
            if (!isYouTubeHost()) return null;
            try {
                var u = new URL(location.href);
                var v = u.searchParams.get('v');
                if (v && v.length === 11) return v;
                var parts = u.pathname.split('/').filter(Boolean);
                if (parts.length >= 2 && (parts[0] === 'live' || parts[0] === 'shorts' || parts[0] === 'embed') && parts[1].length === 11) {
                    return parts[1];
                }
            } catch (e) {}
            return null;
        }

        function isCaptureAllowedPage() {
            if (isYouTubeHost()) return !!currentVideoID();
            if (isWeverseHost()) return true;
            return false;
        }

        function bestPageTitle() {
            try {
                if (isYouTubeHost()) {
                    var vid = currentVideoID();
                    if (vid && window.__cueLagTitleByVid && window.__cueLagTitleByVid[vid]) {
                        return window.__cueLagTitleByVid[vid];
                    }
                    var pr = window.ytInitialPlayerResponse;
                    if (pr && pr.videoDetails && pr.videoDetails.title) {
                        if (!vid || !pr.videoDetails.videoId || pr.videoDetails.videoId === vid) {
                            return pr.videoDetails.title;
                        }
                    }
                    var el = document.querySelector('.slim-video-information-title, ytm-slim-video-information-renderer h2, ytm-slim-video-metadata-section-renderer h2, h1.title');
                    if (el && el.innerText && el.innerText.trim().length > 0) {
                        return el.innerText.trim();
                    }
                } else if (isWeverseHost()) {
                    var wvEl = document.querySelector('h1, h2[class*="title" i], [class*="LiveHeader"] [class*="title" i], [class*="TitleView"] h2, [class*="title_text"]');
                    if (wvEl && wvEl.innerText && wvEl.innerText.trim().length > 0) {
                        return wvEl.innerText.trim();
                    }
                }
                var og = document.querySelector('meta[property="og:title"], meta[name="title"]');
                if (og && og.content && og.content.trim().length > 0) {
                    return og.content.trim();
                }
            } catch (e) {}
            return document.title || '';
        }

        function reportPageIfChanged() {
            var href = location.href || '';
            var title = bestPageTitle();
            var interesting = !!(currentVideoID() || isWeverseLivePath());
            if (href !== lastPageHref || (interesting && title !== lastReportedTitle && title.toLowerCase() !== 'youtube' && title.toLowerCase() !== 'weverse')) {
                lastPageHref = href;
                lastReportedTitle = title;
                post({ type: 'page', pageUrl: href, title: title });
            }
        }

        function reportMedia(url, kind, isLive, title, currentTime) {
            if (!url || typeof url !== 'string' || url.indexOf('blob:') === 0) return;
            if (!isCaptureAllowedPage()) return;
            post({
                type: 'media',
                url: url,
                kind: kind,
                isLive: !!isLive,
                title: title || bestPageTitle(),
                pageUrl: location.href || '',
                currentTime: typeof currentTime === 'number' ? currentTime : 0
            });
        }

        function reportPoToken(tok) {
            if (!tok || typeof tok !== 'string' || tok.length < 16) return;
            if (window.__cueLagPoToken === tok) return;
            window.__cueLagPoToken = tok;
            post({ type: 'potoken', token: tok });
        }

        function extractPoTokenFromURL(url) {
            try {
                if (!url || typeof url !== 'string') return;
                var m1 = url.match(/[?&]pot=([^&]+)/);
                if (m1 && m1[1]) { reportPoToken(decodeURIComponent(m1[1])); return; }
                var m2 = url.match(new RegExp('/pot/([^/]+)'));
                if (m2 && m2[1]) { reportPoToken(decodeURIComponent(m2[1])); }
            } catch (e) {}
        }

        function extractPoTokenFromBody(body) {
            try {
                if (!body || typeof body !== 'string' || body.indexOf('poToken') === -1) return;
                var parsed = JSON.parse(body);
                var tok = parsed && parsed.serviceIntegrityDimensions && parsed.serviceIntegrityDimensions.poToken;
                if (tok) reportPoToken(tok);
            } catch (e) {}
        }

        function classifyAndReportURL(url, title, currentTime) {
            if (!url || typeof url !== 'string' || url.indexOf('blob:') === 0) return;
            extractPoTokenFromURL(url);
            if (!isCaptureAllowedPage()) return;
            var lower = url.toLowerCase();
            if (lower.indexOf('.m3u8') !== -1 || lower.indexOf('/api/manifest/hls_') !== -1) {
                var isVodHint = lower.indexOf('vod') !== -1 || lower.indexOf('replay') !== -1 || lower.indexOf('/clip/') !== -1;
                var likelyLive = !isVodHint && (lower.indexOf('live') !== -1 || lower.indexOf('hls_variant') !== -1 || isWeverseLivePath());
                reportMedia(url, 'hls', likelyLive, title, currentTime);
            } else if (lower.indexOf('googlevideo.com/videoplayback') !== -1 && lower.indexOf('mime=video') !== -1) {
                if (lower.indexOf('mime=audio') === -1) {
                    reportMedia(url, 'direct', false, title, currentTime);
                }
            }
        }

        function inspectWeverseJSON(obj) {
            try {
                if (!obj || typeof obj !== 'object') return;
                var queue = [obj];
                var seen = 0;
                while (queue.length > 0 && seen < 120) {
                    var cur = queue.shift();
                    seen++;
                    if (!cur || typeof cur !== 'object') continue;
                    for (var k in cur) {
                        if (!Object.prototype.hasOwnProperty.call(cur, k)) continue;
                        var v = cur[k];
                        if (typeof v === 'string' && v.indexOf('http') === 0 && v.toLowerCase().indexOf('.m3u8') !== -1) {
                            classifyAndReportURL(v, bestPageTitle(), 0);
                        } else if (v && typeof v === 'object') {
                            queue.push(v);
                        }
                    }
                }
            } catch (e) {}
        }

        function inspectPlayerJSON(obj) {
            try {
                if (!obj || typeof obj !== 'object') return;
                var vid = currentVideoID();
                if (!vid) return;
                var details = obj.videoDetails || {};
                if (details.videoId && details.videoId !== vid) return;
                if (details.title && vid) {
                    window.__cueLagTitleByVid = window.__cueLagTitleByVid || {};
                    window.__cueLagTitleByVid[vid] = details.title;
                    reportPageIfChanged();
                }
                var sd = obj.streamingData;
                if (!sd) return;
                var title = details.title || bestPageTitle();
                var isLive = !!(details.isLive || details.isLiveContent);

                if (sd.hlsManifestUrl) {
                    reportMedia(sd.hlsManifestUrl, 'hls', isLive, title, 0);
                    return;
                }
                if (Array.isArray(sd.hlsFormats) && sd.hlsFormats.length > 0) {
                    var bestHls = sd.hlsFormats[sd.hlsFormats.length - 1];
                    if (bestHls && bestHls.url) {
                        reportMedia(bestHls.url, 'hls', isLive, title, 0);
                        return;
                    }
                }
                if (Array.isArray(sd.formats) && sd.formats.length > 0) {
                    var bestFmt = null;
                    for (var i = 0; i < sd.formats.length; i++) {
                        var f = sd.formats[i];
                        if (f && f.url && (!f.mimeType || f.mimeType.indexOf('mp4') !== -1)) {
                            if (!bestFmt || (f.height || 0) >= (bestFmt.height || 0)) {
                                bestFmt = f;
                            }
                        }
                    }
                    if (bestFmt && bestFmt.url) {
                        reportMedia(bestFmt.url, 'direct', false, title, 0);
                    }
                }
            } catch (e) {}
        }

        window.__cueLagScan = function() {
            reportPageIfChanged();
            if (!isCaptureAllowedPage()) return;
            if (isYouTubeHost() && window.ytInitialPlayerResponse) {
                inspectPlayerJSON(window.ytInitialPlayerResponse);
            }
            document.querySelectorAll('video').forEach(function(v) {
                var ct = (typeof v.currentTime === 'number' && isFinite(v.currentTime)) ? v.currentTime : 0;
                if (v.currentSrc) classifyAndReportURL(v.currentSrc, bestPageTitle(), ct);
                if (v.src) classifyAndReportURL(v.src, bestPageTitle(), ct);
            });
            document.querySelectorAll('source').forEach(function(s) {
                if (s.src) classifyAndReportURL(s.src, bestPageTitle(), 0);
            });
        };

        var origFetch = window.fetch;
        if (origFetch) {
            window.fetch = function(input, init) {
                var reqUrl = (typeof input === 'string') ? input : (input && input.url ? input.url : '');
                if (reqUrl) classifyAndReportURL(reqUrl, bestPageTitle(), 0);
                if (init && typeof init.body === 'string') extractPoTokenFromBody(init.body);

                var p = origFetch.apply(this, arguments);
                if (reqUrl && (reqUrl.indexOf('/youtubei/v1/player') !== -1 || reqUrl.indexOf('pbj=1') !== -1)) {
                    p.then(function(resp) {
                        try {
                            resp.clone().json().then(function(j) {
                                if (Array.isArray(j)) {
                                    j.forEach(function(item) {
                                        if (item && item.playerResponse) inspectPlayerJSON(item.playerResponse);
                                    });
                                } else {
                                    inspectPlayerJSON(j);
                                }
                            }).catch(function() {});
                        } catch (e) {}
                    }).catch(function() {});
                } else if (isWeverseHost() && reqUrl && (reqUrl.indexOf('playback') !== -1 || reqUrl.indexOf('live') !== -1 || reqUrl.indexOf('video') !== -1 || reqUrl.indexOf('naver') !== -1)) {
                    p.then(function(resp) {
                        try {
                            resp.clone().json().then(function(j) {
                                inspectWeverseJSON(j);
                            }).catch(function() {});
                        } catch (e) {}
                    }).catch(function() {});
                }
                return p;
            };
        }

        var origOpen = XMLHttpRequest.prototype.open;
        var origSend = XMLHttpRequest.prototype.send;
        XMLHttpRequest.prototype.open = function(method, url) {
            this.__cueLagUrl = (typeof url === 'string') ? url : String(url || '');
            classifyAndReportURL(this.__cueLagUrl, bestPageTitle(), 0);
            return origOpen.apply(this, arguments);
        };
        XMLHttpRequest.prototype.send = function(body) {
            if (typeof body === 'string') extractPoTokenFromBody(body);
            if (this.__cueLagUrl && (this.__cueLagUrl.indexOf('/youtubei/v1/player') !== -1 || this.__cueLagUrl.indexOf('pbj=1') !== -1)) {
                this.addEventListener('load', function() {
                    try {
                        var j = JSON.parse(this.responseText);
                        if (Array.isArray(j)) {
                            j.forEach(function(item) {
                                if (item && item.playerResponse) inspectPlayerJSON(item.playerResponse);
                            });
                        } else {
                            inspectPlayerJSON(j);
                        }
                    } catch (e) {}
                });
            } else if (isWeverseHost() && this.__cueLagUrl && (this.__cueLagUrl.indexOf('playback') !== -1 || this.__cueLagUrl.indexOf('live') !== -1 || this.__cueLagUrl.indexOf('video') !== -1 || this.__cueLagUrl.indexOf('naver') !== -1)) {
                this.addEventListener('load', function() {
                    try {
                        inspectWeverseJSON(JSON.parse(this.responseText));
                    } catch (e) {}
                });
            }
            return origSend.apply(this, arguments);
        };

        try {
            var srcDesc = Object.getOwnPropertyDescriptor(HTMLMediaElement.prototype, 'src');
            if (srcDesc && srcDesc.set) {
                Object.defineProperty(HTMLMediaElement.prototype, 'src', {
                    configurable: true,
                    get: function() { return srcDesc.get.call(this); },
                    set: function(val) {
                        classifyAndReportURL(val, bestPageTitle(), 0);
                        return srcDesc.set.call(this, val);
                    }
                });
            }
        } catch (e) {}

        document.addEventListener('DOMContentLoaded', window.__cueLagScan);
        document.addEventListener('play', window.__cueLagScan, true);
        document.addEventListener('loadedmetadata', window.__cueLagScan, true);
        setInterval(window.__cueLagScan, 1200);
    })();
    """
}

struct YouTubeWebViewRepresentable: UIViewRepresentable {
    @ObservedObject var controller: YouTubeWebController

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default() // Persistent login cookies for YouTube & Weverse
        config.allowsInlineMediaPlayback = true
        config.allowsPictureInPictureMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []

        let userContent = WKUserContentController()
        let script = WKUserScript(
            source: YouTubeWebController.snifferScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false
        )
        userContent.addUserScript(script)
        userContent.add(WeakScriptMessageProxy(target: controller), name: "cueLagSniffer")
        config.userContentController = userContent

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.customUserAgent = YouTubeWebController.mobileSafariUserAgent
        webView.navigationDelegate = controller
        webView.uiDelegate = controller
        webView.allowsBackForwardNavigationGestures = true
        webView.backgroundColor = .systemBackground
        webView.scrollView.backgroundColor = .systemBackground
        webView.scrollView.alwaysBounceVertical = true

        // Passive simultaneous pan recognizer: hides bottom Tab Bar on scroll-down (even over fixed cookie modals!)
        // without touching WKWebView's internal scrollView.delegate.
        let pan = UIPanGestureRecognizer(target: controller, action: #selector(YouTubeWebController.handleWebScrollPan(_:)))
        pan.cancelsTouchesInView = false
        pan.delegate = controller
        webView.addGestureRecognizer(pan)

        controller.webView = webView
        if let initialURL = URL(string: controller.currentURLString) {
            webView.load(URLRequest(url: initialURL))
        }
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
