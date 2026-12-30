import SwiftUI
import UIKit
import WebKit

struct YouTubeBrowserView: View {
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var coordinator: CueLagCoordinator
    var onOpenSettings: () -> Void

    @StateObject private var webController = YouTubeWebController()
    @State private var addressInput: String = "https://m.youtube.com/live"
    @State private var showingDirectM3U8Sheet: Bool = false
    @State private var directM3U8Input: String = ""

    var body: some View {
        NavigationStack {
            ZStack(alignment: .bottom) {
                VStack(spacing: 0) {
                    addressBar
                    quickLinksBar

                    YouTubeWebViewRepresentable(controller: webController)
                        .ignoresSafeArea(edges: .bottom)
                }

                if let detected = webController.detectedSource {
                    detectedLiveBanner(source: detected)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                        .padding(.horizontal, 14)
                        .padding(.bottom, 12)
                }
            }
            .animation(.spring(response: 0.35, dampingFraction: 0.82), value: webController.detectedSource)
            .navigationBarHidden(true)
            .onChange(of: webController.detectedSource) { newSource in
                if let source = newSource, settings.autoTakeoverLive, settings.hasValidAPIKey, coordinator.state == .idle {
                    launchCueLag(source: source)
                }
            }
            .sheet(isPresented: $showingDirectM3U8Sheet) {
                directM3U8Sheet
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

                TextField("貼上 YouTube 直播網址或搜尋", text: $addressInput)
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
                quickChip(title: "重新掃描直播源", icon: "antenna.radiowaves.left.and.right") {
                    webController.forceRescan()
                }
                quickChip(title: "手動輸入 .m3u8", icon: "link") {
                    showingDirectM3U8Sheet = true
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

    private func detectedLiveBanner(source: StreamSource) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("LIVE")
                    .font(.caption2.weight(.black))
                    .foregroundColor(.white)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color.red)
                    .clipShape(Capsule())

                Text(source.title)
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
                    launchCueLag(source: source)
                } label: {
                    HStack {
                        Image(systemName: "captions.bubble.fill")
                        Text("開啟 CueLag 延遲字幕（緩衝 \(Int(settings.delaySeconds)) 秒）")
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
                        Text("已偵測到直播！請先點此填入 Gemini API Key")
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

    private var directM3U8Sheet: some View {
        NavigationStack {
            Form {
                Section("直接貼上 HLS (.m3u8) 串流網址") {
                    TextField("https://.../index.m3u8", text: $directM3U8Input)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                        .keyboardType(.URL)
                }
                Section {
                    Button("直接啟動 CueLag") {
                        let trimmed = directM3U8Input.trimmingCharacters(in: .whitespacesAndNewlines)
                        if let url = URL(string: trimmed) {
                            let src = StreamSource(
                                masterURL: url,
                                pageURL: nil,
                                title: "自訂 HLS 直播",
                                cookiesHeader: nil,
                                userAgent: YouTubeWebController.mobileSafariUserAgent,
                                referer: nil,
                                detectedAt: Date()
                            )
                            showingDirectM3U8Sheet = false
                            launchCueLag(source: src)
                        }
                    }
                    .disabled(URL(string: directM3U8Input.trimmingCharacters(in: .whitespacesAndNewlines)) == nil)
                }
            }
            .navigationTitle("手動載入串流")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { showingDirectM3U8Sheet = false }
                }
            }
        }
        .presentationDetents([.medium])
    }

    private func navigateToInput(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        // If user pasted a direct .m3u8 link
        if trimmed.lowercased().contains(".m3u8"), let url = URL(string: trimmed) {
            let src = StreamSource(
                masterURL: url,
                pageURL: nil,
                title: "HLS 直播串流",
                cookiesHeader: nil,
                userAgent: YouTubeWebController.mobileSafariUserAgent,
                referer: nil,
                detectedAt: Date()
            )
            launchCueLag(source: src)
            return
        }

        // Normalize YouTube links (youtu.be, /live/, desktop youtube.com -> m.youtube.com/watch?v=...)
        if let videoID = StreamSource.extractYouTubeVideoID(from: trimmed) {
            webController.load(urlString: "https://m.youtube.com/watch?v=\(videoID)")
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

    private func launchCueLag(source: StreamSource) {
        webController.pauseAndMuteAllVideos()
        coordinator.startSession(source: source, settings: settings)
    }
}

// MARK: - WKWebView Controller & YouTube HLS Sniffer

@MainActor
final class YouTubeWebController: NSObject, ObservableObject, WKNavigationDelegate, WKScriptMessageHandler {
    static let mobileSafariUserAgent =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 17_6 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.6 Mobile/15E148 Safari/604.1"

    @Published var currentURLString: String = "https://m.youtube.com/live"
    @Published var canGoBack: Bool = false
    @Published var isLoading: Bool = false
    @Published var detectedSource: StreamSource?

    weak var webView: WKWebView?
    private var lastDetectedURLString: String?

    func load(urlString: String) {
        guard let url = URL(string: urlString) else { return }
        detectedSource = nil
        lastDetectedURLString = nil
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
        }
    }

    // MARK: - WKScriptMessageHandler

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        guard message.name == "cueLagSniffer",
              let dict = message.body as? [String: Any],
              let urlString = dict["url"] as? String else { return }

        let title = (dict["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let pageURLString = dict["pageUrl"] as? String

        Task { @MainActor [weak self] in
            await self?.handleDetectedManifest(urlString: urlString, title: title, pageURLString: pageURLString)
        }
    }

    private func handleDetectedManifest(urlString: String, title: String, pageURLString: String?) async {
        guard let manifestURL = URL(string: urlString) else { return }
        // Ignore duplicate rapid reports for the same manifest URL
        if lastDetectedURLString == urlString && detectedSource != nil {
            return
        }
        lastDetectedURLString = urlString

        let pageURL = pageURLString.flatMap(URL.init(string:)) ?? webView?.url
        var cookieHeader: String?
        if let store = webView?.configuration.websiteDataStore.httpCookieStore {
            let cookies = await store.allCookies()
            let host = manifestURL.host?.lowercased() ?? ""
            let relevant = cookies.filter { cookie in
                let domain = cookie.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
                return host.hasSuffix(domain) || domain.contains("youtube.com") || domain.contains("google.com")
            }
            if !relevant.isEmpty {
                cookieHeader = relevant.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
            }
        }

        let cleanTitle: String
        if !title.isEmpty {
            cleanTitle = title.replacingOccurrences(of: " - YouTube", with: "")
        } else if let webTitle = webView?.title, !webTitle.isEmpty {
            cleanTitle = webTitle.replacingOccurrences(of: " - YouTube", with: "")
        } else {
            cleanTitle = "YouTube 直播"
        }

        detectedSource = StreamSource(
            masterURL: manifestURL,
            pageURL: pageURL,
            title: cleanTitle,
            cookiesHeader: cookieHeader,
            userAgent: Self.mobileSafariUserAgent,
            referer: pageURL?.absoluteString ?? "https://m.youtube.com/",
            detectedAt: Date()
        )
    }

    /// Injected at document start: intercepts YouTube player JSON (`hlsManifestUrl`),
    /// `fetch`, `XMLHttpRequest`, and `<video src="...m3u8">`.
    static let snifferScript: String = """
    (function() {
        if (window.__cueLagInstalled) return;
        window.__cueLagInstalled = true;

        function report(url, title) {
            if (!url || typeof url !== 'string') return;
            var lower = url.toLowerCase();
            var isHLS = lower.indexOf('.m3u8') !== -1 || lower.indexOf('/api/manifest/hls_') !== -1;
            if (!isHLS) return;
            try {
                window.webkit.messageHandlers.cueLagSniffer.postMessage({
                    url: url,
                    title: title || document.title || '',
                    pageUrl: location.href
                });
            } catch (e) {}
        }

        function inspectPlayerJSON(obj) {
            try {
                if (!obj || typeof obj !== 'object') return;
                var hls = obj.streamingData && obj.streamingData.hlsManifestUrl;
                if (hls) {
                    var title = (obj.videoDetails && obj.videoDetails.title) || document.title || '';
                    report(hls, title);
                }
            } catch (e) {}
        }

        window.__cueLagScan = function() {
            if (window.ytInitialPlayerResponse) {
                inspectPlayerJSON(window.ytInitialPlayerResponse);
            }
            document.querySelectorAll('video, source').forEach(function(el) {
                if (el.src) report(el.src, document.title);
                if (el.currentSrc) report(el.currentSrc, document.title);
            });
        };

        // 1. Hook window.fetch
        var origFetch = window.fetch;
        if (origFetch) {
            window.fetch = function(input, init) {
                var reqUrl = (typeof input === 'string') ? input : (input && input.url ? input.url : '');
                if (reqUrl) report(reqUrl, document.title);

                var p = origFetch.apply(this, arguments);
                if (reqUrl && reqUrl.indexOf('/youtubei/v1/player') !== -1) {
                    p.then(function(resp) {
                        try {
                            resp.clone().json().then(inspectPlayerJSON).catch(function() {});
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
            report(this.__cueLagUrl, document.title);
            return origOpen.apply(this, arguments);
        };
        XMLHttpRequest.prototype.send = function() {
            if (this.__cueLagUrl && this.__cueLagUrl.indexOf('/youtubei/v1/player') !== -1) {
                this.addEventListener('load', function() {
                    try {
                        inspectPlayerJSON(JSON.parse(this.responseText));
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
                        report(val, document.title);
                        return srcDesc.set.call(this, val);
                    }
                });
            }
        } catch (e) {}

        // 4. Periodic SPA rescan for YouTube mobile navigation
        document.addEventListener('DOMContentLoaded', window.__cueLagScan);
        setInterval(window.__cueLagScan, 2500);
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
