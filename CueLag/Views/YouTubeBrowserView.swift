import SwiftUI
import UIKit
import WebKit

struct YouTubeBrowserView: View {
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var coordinator: CueLagCoordinator
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var onOpenSettings: () -> Void

    @StateObject private var webController = YouTubeWebController()
    @State private var addressInput: String = "https://m.youtube.com/live"
    @State private var showingManualURLSheet: Bool = false
    @State private var manualURLInput: String = ""

    /// Strictly show the floating CueLag capsule ONLY when genuinely on a watch/live/shorts page.
    private var shouldShowFloatingPill: Bool {
        webController.isOnWatchPage && !webController.pillDismissedForCurrentVideo
    }

    var body: some View {
        NavigationStack {
            ZStack(alignment: .bottomTrailing) {
                VStack(spacing: 0) {
                    compactTopBar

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
            .animation(
                reduceMotion ? .easeInOut(duration: 0.15) : .spring(response: 0.32, dampingFraction: 0.84),
                value: shouldShowFloatingPill
            )
            .navigationBarHidden(true)
            .onChange(of: webController.detectedSource) { newSource in
                if let source = newSource,
                   webController.isOnWatchPage,
                   settings.autoTakeoverLive,
                   settings.hasValidAPIKey,
                   coordinator.state == .idle,
                   !coordinator.isShowingPlayer {
                    launchDirectSource(source)
                }
            }
            .onChange(of: webController.detectedWatchTitle) { newTitle in
                if let vid = webController.detectedWatchVideoID {
                    coordinator.updateCurrentTitleIfGeneric(newTitle, forVideoID: vid)
                }
            }
            .sheet(isPresented: $showingManualURLSheet) {
                manualURLSheet
            }
        }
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

                TextField("貼上 YouTube 網址或搜尋", text: $addressInput)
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
        let isLive = source?.isLive ?? false
        let ctaTitle: String = {
            if !settings.hasValidAPIKey {
                return "先填 API Key"
            }
            return "CueLag \(Int(settings.delaySeconds))s"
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
                }
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: isLive ? "dot.radiowaves.left.and.right" : "captions.bubble.fill")
                        .font(.subheadline.weight(.semibold))

                    Text(ctaTitle)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)

                    if isLive && settings.hasValidAPIKey {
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
                        .fill(settings.hasValidAPIKey ? Color.accentColor : Color.orange)
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel(settings.hasValidAPIKey ? "開啟 CueLag 延遲字幕，延遲 \(Int(settings.delaySeconds)) 秒" : "前往設定填寫 Gemini API Key")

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
                        TextField("https://youtu.be/... 或 https://.../index.m3u8", text: $manualURLInput)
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
                    Text("貼上 YouTube 影片／直播網址，或 .m3u8 / .mp4 串流")
                }

                Section {
                    Button {
                        let raw = manualURLInput.trimmingCharacters(in: .whitespacesAndNewlines)
                        showingManualURLSheet = false
                        CueLagHaptics.impact(.medium)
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

    private func navigateToInput(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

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

// MARK: - WKWebView Controller & Watch-Page-Only Live+VOD Sniffer

@MainActor
final class YouTubeWebController: NSObject, ObservableObject, WKNavigationDelegate, WKScriptMessageHandler {
    static let mobileSafariUserAgent =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 17_6 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.6 Mobile/15E148 Safari/604.1"

    @Published var currentURLString: String = "https://m.youtube.com/live"
    @Published var canGoBack: Bool = false
    @Published var isLoading: Bool = false
    @Published var estimatedProgress: Double = 0.0
    @Published var detectedSource: StreamSource?
    @Published var detectedWatchVideoID: String?
    @Published var detectedWatchTitle: String = "YouTube 影片"
    @Published var capturedPoToken: String?
    @Published var pillDismissedForCurrentVideo: Bool = false

    var isOnWatchPage: Bool {
        detectedWatchVideoID != nil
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
    private var lastPageVideoID: String?

    func load(urlString: String) {
        guard let url = URL(string: urlString) else { return }
        resetWatchState()
        webView?.load(URLRequest(url: url))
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
        let relevant = cookies.filter { cookie in
            let domain = cookie.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
            return lowerHost.hasSuffix(domain) || domain.contains("youtube.com") || domain.contains("google.com")
        }
        guard !relevant.isEmpty else { return nil }
        return relevant.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
    }

    private func resetWatchState() {
        detectedSource = nil
        detectedWatchVideoID = nil
        lastDetectedURLString = nil
        lastPageVideoID = nil
        pillDismissedForCurrentVideo = false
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
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !stripped.isEmpty, stripped.lowercased() != "youtube" else { return nil }
        return stripped
    }

    private func updateWatchPageDetection(pageURLString: String, pageTitle: String) {
        if let vid = StreamSource.extractYouTubeVideoID(from: pageURLString) {
            if lastPageVideoID != vid {
                lastPageVideoID = vid
                lastDetectedURLString = nil
                detectedSource = nil
                pillDismissedForCurrentVideo = false
                detectedWatchTitle = "YouTube 影片"
            }
            detectedWatchVideoID = vid
            if let goodTitle = cleanVideoTitle(pageTitle) {
                detectedWatchTitle = goodTitle
                if let src = detectedSource,
                   (src.title == "YouTube 影片" || src.title == "YouTube 直播" || src.title == "YouTube") {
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
        } else {
            if lastPageVideoID != nil || detectedSource != nil {
                resetWatchState()
            }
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
            guard StreamSource.extractYouTubeVideoID(from: pageURLString) != nil else {
                return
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
        guard isOnWatchPage, let mediaURL = URL(string: urlString) else { return }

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
        let cookieHeader = await currentCookieHeader(forHost: mediaURL.host ?? "youtube.com")

        let bestTitle = cleanVideoTitle(title)
            ?? cleanVideoTitle(detectedWatchTitle)
            ?? cleanVideoTitle(webView?.title ?? "")
            ?? (isLive ? "YouTube 直播" : "YouTube 影片")

        detectedWatchTitle = bestTitle

        detectedSource = StreamSource(
            masterURL: mediaURL,
            pageURL: pageURL,
            title: bestTitle,
            kind: kind,
            isLive: isLive,
            initialSeekSeconds: isLive ? 0 : seekSec,
            poToken: capturedPoToken,
            cookiesHeader: cookieHeader,
            userAgent: Self.mobileSafariUserAgent,
            referer: pageURL?.absoluteString ?? "https://m.youtube.com/"
        )
    }

    /// Injected at document start:
    /// - Disables ManagedMediaSource/MediaSource so m.youtube.com uses native HLS / MP4
    /// - Strictly ignores homepage/feed inline muted previews (only captures on watch/live/shorts pages!)
    /// - Extracts the real video title from DOM & player JSON (never generic "YouTube")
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

        function currentVideoID() {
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

        function bestPageTitle() {
            try {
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
            if (href !== lastPageHref || (currentVideoID() && title !== lastReportedTitle && title.toLowerCase() !== 'youtube')) {
                lastPageHref = href;
                lastReportedTitle = title;
                post({ type: 'page', pageUrl: href, title: title });
            }
        }

        function reportMedia(url, kind, isLive, title, currentTime) {
            if (!url || typeof url !== 'string' || url.indexOf('blob:') === 0) return;
            if (!currentVideoID()) return;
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
            if (!currentVideoID()) return;
            var lower = url.toLowerCase();
            if (lower.indexOf('.m3u8') !== -1 || lower.indexOf('/api/manifest/hls_') !== -1) {
                var likelyLive = lower.indexOf('live') !== -1 || lower.indexOf('hls_variant') !== -1;
                reportMedia(url, 'hls', likelyLive, title, currentTime);
            } else if (lower.indexOf('googlevideo.com/videoplayback') !== -1 && lower.indexOf('mime=video') !== -1) {
                if (lower.indexOf('mime=audio') === -1) {
                    reportMedia(url, 'direct', false, title, currentTime);
                }
            }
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
            if (!currentVideoID()) return;
            if (window.ytInitialPlayerResponse) {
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
        webView.allowsBackForwardNavigationGestures = true
        webView.backgroundColor = .systemBackground
        webView.scrollView.backgroundColor = .systemBackground

        controller.webView = webView
        if let initialURL = URL(string: controller.currentURLString) {
            webView.load(URLRequest(url: initialURL))
        }
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
