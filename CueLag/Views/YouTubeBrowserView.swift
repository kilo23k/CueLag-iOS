import SwiftUI
import UIKit
import WebKit

struct YouTubeBrowserView: View {
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var coordinator: CueLagCoordinator
    var onOpenSettings: () -> Void

    @StateObject private var webController = YouTubeWebController()
    @State private var addressInput: String = "https://m.youtube.com/live"
    @State private var showingManualURLSheet: Bool = false
    @State private var manualURLInput: String = ""

    private var hasBannerToShow: Bool {
        webController.detectedSource != nil || webController.detectedWatchVideoID != nil
    }

    var body: some View {
        NavigationStack {
            ZStack(alignment: .bottom) {
                VStack(spacing: 0) {
                    addressBar
                    quickLinksBar

                    YouTubeWebViewRepresentable(controller: webController)
                        .ignoresSafeArea(edges: .bottom)
                }

                if hasBannerToShow {
                    detectedBanner
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                        .padding(.horizontal, 14)
                        .padding(.bottom, 12)
                }
            }
            .animation(.spring(response: 0.35, dampingFraction: 0.82), value: hasBannerToShow)
            .navigationBarHidden(true)
            .onChange(of: webController.detectedSource) { newSource in
                if let source = newSource,
                   settings.autoTakeoverLive,
                   settings.hasValidAPIKey,
                   coordinator.state == .idle,
                   !coordinator.isShowingPlayer {
                    launchDirectSource(source)
                }
            }
            .sheet(isPresented: $showingManualURLSheet) {
                manualURLSheet
            }
        }
    }

    private var addressBar: some View {
        HStack(spacing: 8) {
            Button {
                webController.goBack()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.body.weight(.semibold))
            }
            .disabled(!webController.canGoBack)

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.caption)
                    .foregroundColor(.secondary)

                TextField("貼上 YouTube 影片/直播網址或搜尋", text: $addressInput)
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
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(Color(.secondarySystemBackground))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

            Button {
                if let clip = UIPasteboard.general.string, !clip.isEmpty {
                    addressInput = clip
                    navigateToInput(clip)
                }
            } label: {
                Image(systemName: "doc.on.clipboard")
                    .font(.body)
            }
            .accessibilityLabel("貼上網址")

            Button {
                webController.reload()
            } label: {
                Image(systemName: webController.isLoading ? "xmark" : "arrow.clockwise")
                    .font(.body)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color(.systemBackground))
        .onChange(of: webController.currentURLString) { updated in
            if !updated.isEmpty {
                addressInput = updated
            }
        }
    }

    private var quickLinksBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                quickChip(title: "YouTube 直播", icon: "dot.radiowaves.left.and.right") {
                    navigateToInput("https://m.youtube.com/live")
                }
                quickChip(title: "YouTube 首頁", icon: "play.rectangle.fill") {
                    navigateToInput("https://m.youtube.com")
                }
                quickChip(title: "重新掃描", icon: "antenna.radiowaves.left.and.right") {
                    webController.forceRescan()
                }
                quickChip(title: "貼上網址直開", icon: "link") {
                    showingManualURLSheet = true
                }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
        }
        .background(Color(.systemBackground))
    }

    private func quickChip(title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.caption2)
                Text(title)
                    .font(.caption.weight(.medium))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color(.secondarySystemBackground))
            .foregroundColor(.primary)
            .clipShape(Capsule())
        }
    }

    private var detectedBanner: some View {
        let source = webController.detectedSource
        let badgeText: String
        let badgeColor: Color
        if let src = source {
            badgeText = src.isLive ? "LIVE" : (src.kind == .hls ? "HLS 影片" : "影片")
            badgeColor = src.isLive ? .red : .blue
        } else {
            badgeText = "YouTube"
            badgeColor = .purple
        }

        let displayTitle = source?.title ?? webController.detectedWatchTitle

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(badgeText)
                    .font(.caption2.weight(.black))
                    .foregroundColor(.white)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(badgeColor)
                    .clipShape(Capsule())

                Text(displayTitle)
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.white)
                    .lineLimit(1)

                Spacer()

                Button {
                    webController.clearDetectedSource()
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.bold))
                        .foregroundColor(.white.opacity(0.7))
                        .padding(4)
                }
            }

            if settings.hasValidAPIKey {
                Button {
                    if let src = source {
                        launchDirectSource(src)
                    } else if let vid = webController.detectedWatchVideoID {
                        launchByVideoID(vid, title: displayTitle)
                    }
                } label: {
                    HStack {
                        Image(systemName: "captions.bubble.fill")
                        Text(source != nil
                             ? "開啟 CueLag 延遲字幕（緩衝 \(Int(settings.delaySeconds)) 秒）"
                             : "解析並開啟 CueLag 延遲字幕（緩衝 \(Int(settings.delaySeconds)) 秒）")
                            .font(.subheadline.weight(.bold))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                    .background(Color.accentColor)
                    .foregroundColor(.white)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
            } else {
                Button {
                    onOpenSettings()
                } label: {
                    HStack {
                        Image(systemName: "key.fill")
                        Text("已偵測到影片！請先點此填入 Gemini API Key")
                            .font(.subheadline.weight(.semibold))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                    .background(Color.orange)
                    .foregroundColor(.black)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color(red: 0.11, green: 0.12, blue: 0.18).opacity(0.96))
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .stroke(Color.accentColor.opacity(0.5), lineWidth: 1)
                )
                .shadow(color: .black.opacity(0.45), radius: 14, y: 6)
        )
    }

    private var manualURLSheet: some View {
        NavigationStack {
            Form {
                Section("貼上 YouTube 影片／直播網址，或 .m3u8 / .mp4 串流") {
                    TextField("https://youtu.be/... 或 https://.../index.m3u8", text: $manualURLInput)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                        .keyboardType(.URL)
                }
                Section {
                    Button("直接啟動 CueLag") {
                        let raw = manualURLInput.trimmingCharacters(in: .whitespacesAndNewlines)
                        showingManualURLSheet = false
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
                    }
                    .disabled(manualURLInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .navigationTitle("貼上網址直開")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { showingManualURLSheet = false }
                }
            }
        }
        .presentationDetents([.medium])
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

// MARK: - WKWebView Controller & Dual Live+VOD Sniffer

@MainActor
final class YouTubeWebController: NSObject, ObservableObject, WKNavigationDelegate, WKScriptMessageHandler {
    static let mobileSafariUserAgent =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 17_6 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.6 Mobile/15E148 Safari/604.1"

    @Published var currentURLString: String = "https://m.youtube.com/live"
    @Published var canGoBack: Bool = false
    @Published var isLoading: Bool = false
    @Published var detectedSource: StreamSource?
    @Published var detectedWatchVideoID: String?
    @Published var detectedWatchTitle: String = "YouTube 影片"
    @Published var capturedPoToken: String?

    weak var webView: WKWebView?
    private var lastDetectedURLString: String?
    private var lastPageVideoID: String?

    func load(urlString: String) {
        guard let url = URL(string: urlString) else { return }
        detectedSource = nil
        detectedWatchVideoID = nil
        lastDetectedURLString = nil
        lastPageVideoID = nil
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

    func clearDetectedSource() {
        detectedSource = nil
        detectedWatchVideoID = nil
    }

    func forceRescan() {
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

    // MARK: - WKNavigationDelegate

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        isLoading = true
        updateNavigationState(webView)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        isLoading = false
        updateNavigationState(webView)
        forceRescan()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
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

    private func updateWatchPageDetection(pageURLString: String, pageTitle: String) {
        if let vid = StreamSource.extractYouTubeVideoID(from: pageURLString) {
            if lastPageVideoID != vid {
                // Navigated to a new video/live -> clear stale stream URL from previous video
                lastPageVideoID = vid
                lastDetectedURLString = nil
                detectedSource = nil
            }
            detectedWatchVideoID = vid
            let clean = pageTitle.replacingOccurrences(of: " - YouTube", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !clean.isEmpty {
                detectedWatchTitle = clean
            }
        } else {
            // Left watch page (back to home/search)
            if lastPageVideoID != nil {
                lastPageVideoID = nil
                detectedWatchVideoID = nil
                detectedSource = nil
                lastDetectedURLString = nil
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
            let title = (dict["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let pageURLString = dict["pageUrl"] as? String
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
        pageURLString: String?,
        currentVideoSec: Double
    ) async {
        guard let mediaURL = URL(string: urlString) else { return }

        let incomingHasPot = urlString.contains("pot=") || urlString.contains("/pot/")
        let existingHasPot = (detectedSource?.masterURL.absoluteString.contains("pot=") ?? false) ||
                             (detectedSource?.masterURL.absoluteString.contains("/pot/") ?? false)

        // Always allow upgrading from a non-pot URL to a pot-signed URL!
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

        let pageURL = pageURLString.flatMap(URL.init(string:)) ?? webView?.url
        let urlTime = pageURLString.map(StreamSource.extractStartTimeSeconds) ?? 0
        let seekSec = currentVideoSec > 2.0 ? currentVideoSec : urlTime
        let cookieHeader = await currentCookieHeader(forHost: mediaURL.host ?? "youtube.com")

        let cleanTitle: String
        if !title.isEmpty {
            cleanTitle = title.replacingOccurrences(of: " - YouTube", with: "")
        } else if let webTitle = webView?.title, !webTitle.isEmpty {
            cleanTitle = webTitle.replacingOccurrences(of: " - YouTube", with: "")
        } else {
            cleanTitle = isLive ? "YouTube 直播" : "YouTube 影片"
        }

        detectedSource = StreamSource(
            masterURL: mediaURL,
            pageURL: pageURL,
            title: cleanTitle,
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
    /// 1. Disables ManagedMediaSource & MediaSource so m.youtube.com on iOS 17.1+ falls back from `blob:`
    ///    to native HLS (.m3u8) for live streams and progressive MP4/HLS for regular VOD videos!
    /// 2. Tracks SPA navigation (`location.href`) so EVERY watch/live page immediately shows the CueLag card.
    /// 3. Intercepts ytInitialPlayerResponse, /youtubei/v1/player, fetch/XHR, and <video src>.
    static let snifferScript: String = """
    (function() {
        if (window.__cueLagInstalled) return;
        window.__cueLagInstalled = true;

        // Force m.youtube.com away from blob: ManagedMediaSource onto native iOS HLS / progressive MP4
        try {
            Object.defineProperty(window, 'ManagedMediaSource', { value: undefined, configurable: true });
        } catch (e) {}
        try {
            Object.defineProperty(window, 'MediaSource', { value: undefined, configurable: true });
        } catch (e) {}

        var lastPageHref = '';

        function post(obj) {
            try {
                window.webkit.messageHandlers.cueLagSniffer.postMessage(obj);
            } catch (e) {}
        }

        function reportPageIfChanged() {
            var href = location.href || '';
            if (href !== lastPageHref) {
                lastPageHref = href;
                post({ type: 'page', pageUrl: href, title: document.title || '' });
            }
        }

        function reportMedia(url, kind, isLive, title, currentTime) {
            if (!url || typeof url !== 'string') return;
            if (url.indexOf('blob:') === 0) return;
            post({
                type: 'media',
                url: url,
                kind: kind,
                isLive: !!isLive,
                title: title || document.title || '',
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
                if (!body || typeof body !== 'string') return;
                if (body.indexOf('poToken') === -1) return;
                var parsed = JSON.parse(body);
                var tok = parsed && parsed.serviceIntegrityDimensions && parsed.serviceIntegrityDimensions.poToken;
                if (tok) reportPoToken(tok);
            } catch (e) {}
        }

        function classifyAndReportURL(url, title, currentTime) {
            if (!url || typeof url !== 'string' || url.indexOf('blob:') === 0) return;
            extractPoTokenFromURL(url);
            var lower = url.toLowerCase();
            if (lower.indexOf('.m3u8') !== -1 || lower.indexOf('/api/manifest/hls_') !== -1) {
                var likelyLive = lower.indexOf('live') !== -1 || lower.indexOf('hls_variant') !== -1;
                reportMedia(url, 'hls', likelyLive, title, currentTime);
            } else if (lower.indexOf('googlevideo.com/videoplayback') !== -1 && lower.indexOf('mime=video') !== -1) {
                // Only capture muxed videoplayback (has itag=18/22 or no separate audio-only marker)
                if (lower.indexOf('mime=audio') === -1) {
                    reportMedia(url, 'direct', false, title, currentTime);
                }
            }
        }

        function inspectPlayerJSON(obj) {
            try {
                if (!obj || typeof obj !== 'object') return;
                var sd = obj.streamingData;
                if (!sd) return;
                var details = obj.videoDetails || {};
                var title = details.title || document.title || '';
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
            if (window.ytInitialPlayerResponse) {
                inspectPlayerJSON(window.ytInitialPlayerResponse);
            }
            document.querySelectorAll('video').forEach(function(v) {
                var ct = (typeof v.currentTime === 'number' && isFinite(v.currentTime)) ? v.currentTime : 0;
                if (v.currentSrc) classifyAndReportURL(v.currentSrc, document.title, ct);
                if (v.src) classifyAndReportURL(v.src, document.title, ct);
            });
            document.querySelectorAll('source').forEach(function(s) {
                if (s.src) classifyAndReportURL(s.src, document.title, 0);
            });
        };

        // 1. Hook window.fetch
        var origFetch = window.fetch;
        if (origFetch) {
            window.fetch = function(input, init) {
                var reqUrl = (typeof input === 'string') ? input : (input && input.url ? input.url : '');
                if (reqUrl) classifyAndReportURL(reqUrl, document.title, 0);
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

        // 2. Hook XMLHttpRequest
        var origOpen = XMLHttpRequest.prototype.open;
        var origSend = XMLHttpRequest.prototype.send;
        XMLHttpRequest.prototype.open = function(method, url) {
            this.__cueLagUrl = (typeof url === 'string') ? url : String(url || '');
            classifyAndReportURL(this.__cueLagUrl, document.title, 0);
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

        // 3. Hook HTMLMediaElement.prototype.src
        try {
            var srcDesc = Object.getOwnPropertyDescriptor(HTMLMediaElement.prototype, 'src');
            if (srcDesc && srcDesc.set) {
                Object.defineProperty(HTMLMediaElement.prototype, 'src', {
                    configurable: true,
                    get: function() { return srcDesc.get.call(this); },
                    set: function(val) {
                        classifyAndReportURL(val, document.title, 0);
                        return srcDesc.set.call(this, val);
                    }
                });
            }
        } catch (e) {}

        // 4. Hook SPA navigation + video load events
        document.addEventListener('DOMContentLoaded', window.__cueLagScan);
        document.addEventListener('play', window.__cueLagScan, true);
        document.addEventListener('loadedmetadata', window.__cueLagScan, true);
        setInterval(window.__cueLagScan, 1500);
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
        userContent.add(controller, name: "cueLagSniffer")
        config.userContentController = userContent

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.customUserAgent = YouTubeWebController.mobileSafariUserAgent
        webView.navigationDelegate = controller
        webView.allowsBackForwardNavigationGestures = true
        webView.backgroundColor = .black
        webView.scrollView.backgroundColor = .black

        controller.webView = webView
        if let initialURL = URL(string: controller.currentURLString) {
            webView.load(URLRequest(url: initialURL))
        }
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
