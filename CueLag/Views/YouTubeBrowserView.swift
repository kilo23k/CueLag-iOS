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
    @State private var dismissedDetectKey: String = ""

    /// Show the floating CueLag capsule ONLY on a real YouTube watch/live/shorts page OR Weverse Live page.
    private var shouldShowFloatingPill: Bool {
        webController.isOnSupportedWatchPage && !webController.pillDismissedForCurrentVideo
    }

    private var browserDetectKey: String {
        "\(webController.currentURLString)|\(webController.detectedWatchTitle)"
    }

    private var browserSuggestedPresets: [GlossaryPreset] {
        guard webController.isOnSupportedWatchPage,
              dismissedDetectKey != browserDetectKey else { return [] }
        return settings.detectUnselectedPresets(
            urlString: webController.currentURLString,
            title: webController.detectedWatchTitle
        )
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

                if shouldShowFloatingPill || !browserSuggestedPresets.isEmpty {
                    VStack(alignment: .trailing, spacing: 8) {
                        if !browserSuggestedPresets.isEmpty {
                            GlossaryAutoDetectBanner(
                                presets: browserSuggestedPresets,
                                compact: true,
                                onApply: {
                                    for preset in browserSuggestedPresets {
                                        settings.selectedPresetIDs.insert(preset.id)
                                    }
                                    dismissedDetectKey = browserDetectKey
                                },
                                onDismiss: {
                                    dismissedDetectKey = browserDetectKey
                                }
                            )
                            .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
                            .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                        }

                        if shouldShowFloatingPill {
                            floatingCapsulePill
                                .transition(
                                    reduceMotion
                                        ? .opacity
                                        : .scale(scale: 0.88, anchor: .bottomTrailing).combined(with: .opacity)
                                )
                        }
                    }
                    .padding(.leading, 14)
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
                value: browserSuggestedPresets.map(\.id)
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
                webController.onDiagnosticLog = { [weak coordinator] msg in
                    coordinator?.log(msg)
                }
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
                                authToken: source.authToken,
                                cookiesHeader: source.cookiesHeader,
                                userAgent: source.userAgent,
                                referer: source.referer,
                                isVerifiedMainStream: source.isVerifiedMainStream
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

        if let wvInfo = StreamSource.extractWeversePostInfo(from: raw), settings.hasValidAPIKey {
            webController.pauseAndMuteAllVideos()
            coordinator.startFromWeversePost(
                wvInfo,
                pageURL: URL(string: raw),
                initialSeekSeconds: 0,
                capturedBearerToken: webController.capturedWeverseBearer,
                settings: settings
            )
            return
        }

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
        let isLive = source?.isLive ?? (webController.detectedWeversePost?.section == "live")
        let delayForMode = Int(settings.preferredDelay(isLive: isLive))
        let isResolvingMainStream = source == nil && (webController.isResolvingWeverse || webController.isAdPlayingOnPage)
        let ctaTitle: String = {
            if !settings.hasValidAPIKey {
                return "先填 API Key"
            }
            if isResolvingMainStream {
                return "解析正片中…"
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
                } else if isResolvingMainStream {
                    CueLagHaptics.selection()
                    webController.forceRescan()
                } else if let vid = webController.detectedWatchVideoID {
                    CueLagHaptics.impact(.medium)
                    launchByVideoID(vid, title: webController.detectedWatchTitle)
                } else if let wvPost = webController.detectedWeversePost
                    ?? StreamSource.extractWeversePostInfo(from: webController.webView?.url?.absoluteString ?? webController.currentURLString) {
                    CueLagHaptics.impact(.medium)
                    webController.pauseAndMuteAllVideos()
                    Task {
                        let bearer = await webController.fetchLiveWeverseBearerFromJS()
                        coordinator.startFromWeversePost(
                            wvPost,
                            pageURL: webController.webView?.url ?? URL(string: webController.currentURLString),
                            initialSeekSeconds: 0,
                            capturedBearerToken: bearer,
                            settings: settings
                        )
                    }
                } else if webController.isOnWeverseLivePage {
                    CueLagHaptics.impact(.medium)
                    Task {
                        let jsHref = await webController.fetchCurrentLocationHrefViaJS()
                        let bearer = await webController.fetchLiveWeverseBearerFromJS()
                        if let parsed = StreamSource.extractWeversePostInfo(from: jsHref) {
                            webController.pauseAndMuteAllVideos()
                            coordinator.startFromWeversePost(
                                parsed,
                                pageURL: URL(string: jsHref),
                                initialSeekSeconds: 0,
                                capturedBearerToken: bearer,
                                settings: settings
                            )
                        } else {
                            coordinator.log("點擊 Weverse 按鈕但目前網址非直播貼文頁（\(jsHref)），執行重新掃描")
                            webController.forceRescan()
                        }
                    }
                }
            } label: {
                HStack(spacing: 7) {
                    if isResolvingMainStream {
                        ProgressView()
                            .controlSize(.mini)
                            .tint(.white)
                    } else {
                        Image(systemName: isLive ? "dot.radiowaves.left.and.right" : "captions.bubble.fill")
                            .font(.subheadline.weight(.semibold))
                    }

                    Text(ctaTitle)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)

                    if isLive && settings.hasValidAPIKey && !isResolvingMainStream {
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
                        .fill(!settings.hasValidAPIKey ? Color.orange : Color.accentColor)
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
    @Published var detectedWeversePost: WeversePostInfo?
    @Published var isOnWeverseLivePage: Bool = false
    @Published var isResolvingWeverse: Bool = false
    @Published var isAdPlayingOnPage: Bool = false
    @Published var detectedWatchTitle: String = "YouTube 影片"
    @Published var capturedPoToken: String?
    @Published var capturedWeverseBearer: String?
    @Published var pillDismissedForCurrentVideo: Bool = false

    var isOnSupportedWatchPage: Bool {
        detectedWatchVideoID != nil || detectedWeversePost != nil || isOnWeverseLivePage
    }

    weak var webView: WKWebView? {
        didSet {
            progressObservation?.invalidate()
            urlObservation?.invalidate()
            progressObservation = webView?.observe(\.estimatedProgress, options: [.new]) { [weak self] view, _ in
                let prog = view.estimatedProgress
                Task { @MainActor [weak self] in
                    self?.estimatedProgress = prog
                }
            }
            // Native main-frame URL KVO: catches React Router / SPA pushState transitions immediately
            // without any interference from hidden sub-iframes (e.g. Weverse account/consent SDK iframes).
            urlObservation = webView?.observe(\.url, options: [.new]) { [weak self] view, _ in
                let href = view.url?.absoluteString ?? ""
                let title = view.title ?? ""
                guard !href.isEmpty else { return }
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.currentURLString = href
                    self.updateWatchPageDetection(pageURLString: href, pageTitle: title)
                }
            }
        }
    }
    var onDiagnosticLog: ((String) -> Void)?
    private var progressObservation: NSKeyValueObservation?
    private var urlObservation: NSKeyValueObservation?
    private var weverseResolveTask: Task<Void, Never>?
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
        if let post = detectedWeversePost, detectedSource == nil {
            triggerBackgroundWeverseResolve(postInfo: post, pageURLString: currentURLString)
        }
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
        weverseResolveTask?.cancel()
        weverseResolveTask = nil
        isResolvingWeverse = false
        isAdPlayingOnPage = false
        detectedSource = nil
        detectedWatchVideoID = nil
        detectedWeversePost = nil
        isOnWeverseLivePage = false
        lastDetectedURLString = nil
        lastWatchKey = nil
        pillDismissedForCurrentVideo = false
    }

    private static func isWeverseHost(_ urlString: String) -> Bool {
        guard let host = URL(string: urlString)?.host?.lowercased() else { return false }
        return host == "weverse.io" || host.hasSuffix(".weverse.io")
    }

    /// Actively queries Weverse 3's in-memory `window.wiw_account.sdk.getAccessToken()` via WKWebView async JS
    /// so we always have the freshest OAuth Bearer token even before periodic scans or cookie writes occur.
    func fetchLiveWeverseBearerFromJS() async -> String? {
        if let existing = capturedWeverseBearer, !existing.isEmpty {
            return existing
        }
        guard let webView else { return nil }
        let js = """
        try {
            var sdk = window.wiw_account && window.wiw_account.sdk;
            if (sdk && typeof sdk.getAccessToken === 'function') {
                var tok = await sdk.getAccessToken();
                if (typeof tok === 'string' && tok.length > 20) return tok;
            }
        } catch (e) {}
        return '';
        """
        if let raw = try? await webView.callAsyncJavaScript(js, arguments: [:], in: nil, contentWorld: .page) as? String {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.count > 20 {
                capturedWeverseBearer = trimmed
                onDiagnosticLog?("已從 Weverse Account SDK 取得登入 Token")
                return trimmed
            }
        }
        return capturedWeverseBearer
    }

    func fetchCurrentLocationHrefViaJS() async -> String {
        guard let webView else { return currentURLString }
        if let href = try? await webView.evaluateJavaScript("location.href") as? String, !href.isEmpty {
            return href
        }
        return webView.url?.absoluteString ?? currentURLString
    }

    private func triggerBackgroundWeverseResolve(postInfo: WeversePostInfo, pageURLString: String) {
        weverseResolveTask?.cancel()
        isResolvingWeverse = true
        onDiagnosticLog?("偵測到 Weverse 頁面（\(postInfo.section)/\(postInfo.postID)），背景解析串流中…")
        weverseResolveTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.detectedWeversePost == postInfo {
                    self.isResolvingWeverse = false
                }
            }
            let bearer = await self.fetchLiveWeverseBearerFromJS()
            let auth = await WeverseStreamResolver.readAuthFromDefaultWebStore(capturedBearerToken: bearer)
            do {
                let result = try await WeverseStreamResolver.resolve(
                    postInfo: postInfo,
                    pageURL: URL(string: pageURLString),
                    initialSeekSeconds: 0,
                    auth: auth
                )
                guard !Task.isCancelled, self.detectedWeversePost == postInfo else { return }
                switch result {
                case .stream(let resolved):
                    self.onDiagnosticLog?("Weverse 背景偵測成功：\(resolved.title)（\(resolved.isLive ? "直播 HLS" : (resolved.kind == .hls ? "回放 HLS" : "回放 MP4"))）")
                    self.detectedWatchTitle = resolved.title
                    self.lastDetectedURLString = resolved.masterURL.absoluteString
                    self.detectedSource = resolved
                case .youtubeRedirect(let ytID, let ytTitle):
                    self.onDiagnosticLog?("Weverse 貼文內嵌 YouTube：\(ytID)")
                    self.detectedWatchVideoID = ytID
                    self.detectedWatchTitle = ytTitle
                }
            } catch {
                self.onDiagnosticLog?("Weverse 背景解析暫未取得串流（token=\(auth.accessToken != nil ? "有" : "無")）：\(error.localizedDescription)")
                // Keep pill clickable & let JS sniffer continue listening in parallel
            }
        }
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

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        // Prevent Weverse / YouTube from bouncing out to external custom app schemes (`weverse://`, `youtube://`, `itms-apps://`)
        if let scheme = navigationAction.request.url?.scheme?.lowercased(),
           !["http", "https", "about", "blob", "data"].contains(scheme) {
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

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
                weverseResolveTask?.cancel()
                weverseResolveTask = nil
                isResolvingWeverse = false
                isAdPlayingOnPage = false
                lastWatchKey = key
                lastDetectedURLString = nil
                detectedSource = nil
                detectedWeversePost = nil
                pillDismissedForCurrentVideo = false
                detectedWatchTitle = "YouTube 影片"
            }
            detectedWatchVideoID = vid
            isOnWeverseLivePage = false
            applyTitleIfBetter(pageTitle)
        } else if let wvPost = StreamSource.extractWeversePostInfo(from: pageURLString) {
            let key = "wv:\(wvPost.artist):\(wvPost.section):\(wvPost.postID)"
            let isNewPost = (lastWatchKey != key)
            if isNewPost {
                isAdPlayingOnPage = false
                lastWatchKey = key
                lastDetectedURLString = nil
                detectedSource = nil
                pillDismissedForCurrentVideo = false
                detectedWatchTitle = "Weverse Live"
            }
            detectedWatchVideoID = nil
            detectedWeversePost = wvPost
            isOnWeverseLivePage = true
            applyTitleIfBetter(pageTitle)
            if isNewPost {
                triggerBackgroundWeverseResolve(postInfo: wvPost, pageURLString: pageURLString)
            }
        } else {
            if lastWatchKey != nil || detectedSource != nil || detectedWeversePost != nil {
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
                authToken: src.authToken,
                cookiesHeader: src.cookiesHeader,
                userAgent: src.userAgent,
                referer: src.referer,
                isVerifiedMainStream: src.isVerifiedMainStream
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

        if eventType == "weverseAuth", let tok = dict["token"] as? String, !tok.isEmpty {
            let changed = (capturedWeverseBearer != tok)
            capturedWeverseBearer = tok
            if let existing = detectedSource, existing.authToken == nil, isOnWeverseLivePage {
                detectedSource = StreamSource(
                    masterURL: existing.masterURL,
                    pageURL: existing.pageURL,
                    title: existing.title,
                    kind: existing.kind,
                    isLive: existing.isLive,
                    initialSeekSeconds: existing.initialSeekSeconds,
                    poToken: existing.poToken,
                    authToken: tok,
                    cookiesHeader: existing.cookiesHeader,
                    userAgent: existing.userAgent,
                    referer: existing.referer,
                    isVerifiedMainStream: existing.isVerifiedMainStream
                )
            }
            if changed, let post = detectedWeversePost, detectedSource == nil {
                triggerBackgroundWeverseResolve(postInfo: post, pageURLString: currentURLString)
            }
            return
        }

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
                    authToken: existing.authToken,
                    cookiesHeader: existing.cookiesHeader,
                    userAgent: existing.userAgent,
                    referer: existing.referer,
                    isVerifiedMainStream: existing.isVerifiedMainStream
                )
            }
            return
        }

        if eventType == "page" {
            // CRITICAL: Only accept page-change notifications from the MAIN frame!
            // Hidden sub-iframes (Weverse account SDK, consent manager, ads, about:blank) otherwise
            // overwrite currentURLString and falsely invoke resetWatchState(), cancelling live detection!
            guard message.frameInfo.isMainFrame else { return }
            let href = dict["pageUrl"] as? String ?? ""
            let title = dict["title"] as? String ?? ""
            if !href.isEmpty {
                currentURLString = href
                updateWatchPageDetection(pageURLString: href, pageTitle: title)
            }
            return
        }

        if eventType == "adState" {
            let active = (dict["active"] as? Bool) ?? false
            if isAdPlayingOnPage != active {
                isAdPlayingOnPage = active
                if active {
                    onDiagnosticLog?("偵測到片頭廣告播放中，嚴格封鎖廣告串流並等待正片…")
                }
            }
            return
        }

        if eventType == "media", let urlString = dict["url"] as? String {
            // Always prefer main-frame webView URL when media event originates from a sub-iframe
            let mainFrameURL = webView?.url?.absoluteString ?? ""
            let rawPageURL = dict["pageUrl"] as? String ?? ""
            let pageURLString = message.frameInfo.isMainFrame ? (rawPageURL.isEmpty ? mainFrameURL : rawPageURL) : (mainFrameURL.isEmpty ? rawPageURL : mainFrameURL)
            let isYTWatch = StreamSource.extractYouTubeVideoID(from: pageURLString) != nil
            let isWeverse = Self.isWeverseHost(pageURLString)
            guard isYTWatch || isWeverse else { return }

            if let ytVid = StreamSource.extractYouTubeVideoID(from: pageURLString), detectedWatchVideoID != ytVid {
                updateWatchPageDetection(pageURLString: pageURLString, pageTitle: dict["title"] as? String ?? "")
            } else if let wvPost = StreamSource.extractWeversePostInfo(from: pageURLString), detectedWeversePost != wvPost {
                updateWatchPageDetection(pageURLString: pageURLString, pageTitle: dict["title"] as? String ?? "")
            } else if isWeverse && !isOnWeverseLivePage {
                isOnWeverseLivePage = true
                lastWatchKey = "wv:\(URL(string: pageURLString)?.path ?? pageURLString)"
            }

            let title = (dict["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let kindStr = dict["kind"] as? String ?? "hls"
            let isLive = (dict["isLive"] as? Bool) ?? (kindStr == "hls")
            let currentVideoSec = (dict["currentTime"] as? Double) ?? 0
            let isVerified = (dict["verified"] as? Bool) ?? false

            Task { @MainActor [weak self] in
                await self?.handleDetectedMedia(
                    urlString: urlString,
                    kind: kindStr == "direct" ? .directMedia : .hls,
                    isLive: isLive,
                    title: title,
                    pageURLString: pageURLString,
                    currentVideoSec: currentVideoSec,
                    isVerified: isVerified
                )
            }
        }
    }

    private static func isLikelyAdURL(_ urlString: String) -> Bool {
        let lower = urlString.lowercased()
        let adMarkers = [
            "doubleclick.net", "googlesyndication.com", "googleadservices.com",
            "imasdk.googleapis.com", "dai.google.com", "pagead", "adservice",
            "adsrvr.org", "adnxs.com", "pubmatic.com", "openx.net",
            "rubiconproject.com", "smartadserver.com",
            "/ad/", "/ads/", "preroll", "pre-roll", "midroll", "postroll",
            "ad_break", "adbreak", "weverse-ad", "ad-video", "intro_ad",
            "promo_ad", "commercial", "vast", "vmap", "omid",
            "source=yt_ad", "ad_type=", "&oad=", "?oad=", "&adformat=", "?adformat=",
            "&ctier=l", "?ctier=l"
        ]
        return adMarkers.contains { lower.contains($0) }
    }

    private func handleDetectedMedia(
        urlString: String,
        kind: StreamKind,
        isLive: Bool,
        title: String,
        pageURLString: String,
        currentVideoSec: Double,
        isVerified: Bool
    ) async {
        guard isOnSupportedWatchPage, let mediaURL = URL(string: urlString) else { return }

        // Strictly reject ad URLs on both Weverse and YouTube
        if Self.isLikelyAdURL(urlString) {
            onDiagnosticLog?("已略過廣告串流網址：\(urlString.prefix(80))")
            return
        }

        let isWeverse = Self.isWeverseHost(pageURLString)

        // Strict trust-tier protection: an unverified DOM/fetch/XHR hit may NEVER hijack a verified main stream
        // (prevents Weverse pre-roll ad .m3u8 from overwriting a verified MP4 replay, and YouTube ads from hijacking playerResponse!)
        if let existing = detectedSource, existing.isVerifiedMainStream, !isVerified {
            return
        }

        // On Weverse, never accept unverified generic hits while native resolver is running or while an ad is active,
        // and never let an unverified HLS overwrite an existing MP4 replay.
        if isWeverse && !isVerified {
            if isResolvingWeverse || isAdPlayingOnPage {
                return
            }
            if let existing = detectedSource, existing.kind == .directMedia && kind == .hls {
                return
            }
            let host = (mediaURL.host ?? "").lowercased()
            let trustedWeverseCDN = host.contains("weverse-live")
                || host.contains("wevpstatic.net")
                || host.contains("pstatic.net")
                || host.contains("akamaized.net")
                || host.contains("naver.net")
            guard trustedWeverseCDN else { return }
        }

        // On YouTube, never accept unverified generic hits while a pre-roll/mid-roll ad is playing
        if !isWeverse && !isVerified && isAdPlayingOnPage {
            return
        }

        let incomingHasPot = urlString.contains("pot=") || urlString.contains("/pot/")
        let existingHasPot = (detectedSource?.masterURL.absoluteString.contains("pot=") ?? false) ||
                             (detectedSource?.masterURL.absoluteString.contains("/pot/") ?? false)

        if let existing = detectedSource,
           existing.isVerifiedMainStream == isVerified,
           existing.kind == .hls, kind == .directMedia,
           !(incomingHasPot && !existingHasPot) {
            return
        }
        if lastDetectedURLString == urlString && detectedSource != nil {
            return
        }
        if let existing = detectedSource,
           existing.isVerifiedMainStream == isVerified,
           existingHasPot && !incomingHasPot && existing.kind == kind {
            return
        }
        lastDetectedURLString = urlString

        let pageURL = URL(string: pageURLString) ?? webView?.url
        let urlTime = StreamSource.extractStartTimeSeconds(from: pageURLString)
        let seekSec = currentVideoSec > 2.0 ? currentVideoSec : urlTime
        let cookieHost = isWeverse ? "weverse.io" : (mediaURL.host ?? "youtube.com")
        let cookieHeader = await currentCookieHeader(forHost: cookieHost)

        let fallbackTitle = isWeverse
            ? "Weverse Live"
            : (isLive ? "YouTube 直播" : "YouTube 影片")

        let bestTitle = cleanVideoTitle(title)
            ?? cleanVideoTitle(detectedWatchTitle)
            ?? cleanVideoTitle(webView?.title ?? "")
            ?? fallbackTitle

        detectedWatchTitle = bestTitle

        let referer = isWeverse
            ? "https://weverse.io/"
            : (pageURL?.absoluteString ?? "https://m.youtube.com/")

        let weverseToken: String? = isWeverse
            ? await fetchLiveWeverseBearerFromJS()
            : nil

        if isWeverse {
            onDiagnosticLog?("Weverse 網頁嗅探成功（\(isVerified ? "已驗證正片" : "通用") \(isLive ? "直播" : "回放") \(kind == .hls ? "HLS" : "MP4")，token=\(weverseToken != nil ? "有" : "無")）：\(bestTitle)")
        }

        detectedSource = StreamSource(
            masterURL: mediaURL,
            pageURL: pageURL,
            title: bestTitle,
            kind: kind,
            isLive: isLive,
            initialSeekSeconds: isLive ? 0 : seekSec,
            poToken: isWeverse ? nil : capturedPoToken,
            authToken: weverseToken,
            cookiesHeader: cookieHeader,
            userAgent: Self.mobileSafariUserAgent,
            referer: referer,
            isVerifiedMainStream: isVerified
        )
    }

    /// Injected at document start:
    /// - Disables ManagedMediaSource/MediaSource ONLY on YouTube so native HLS/MP4 is served (leaves Weverse untouched)
    /// - On YouTube: strictly ignores homepage/feed muted previews (watch/live/shorts pages only)
    /// - On Weverse: hooks SPA history, parses JSON-encoded `lipPlayback` live manifests + `rmcnmv` VOD keys + Bearer auth + Resource Timing
    static let snifferScript: String = """
    (function() {
        if (window.__cueLagInstalled) return;
        window.__cueLagInstalled = true;

        function currentHost() {
            try { return (location.hostname || '').toLowerCase(); } catch (e) { return ''; }
        }

        function isYouTubeHost() {
            var h = currentHost();
            return h.indexOf('youtube.com') !== -1 || h.indexOf('youtu.be') !== -1;
        }

        function isWeverseHost() {
            var h = currentHost();
            return h === 'weverse.io' || h.indexOf('.weverse.io') !== -1;
        }

        // Only disable MSE on YouTube (Weverse Prism/Naver player relies on native/MSE logic as-is)
        if (isYouTubeHost()) {
            try {
                Object.defineProperty(window, 'ManagedMediaSource', { value: undefined, configurable: true });
            } catch (e) {}
            try {
                Object.defineProperty(window, 'MediaSource', { value: undefined, configurable: true });
            } catch (e) {}
        }

        var lastPageHref = '';
        var lastReportedTitle = '';
        var lastReportedAdState = null;

        function post(obj) {
            try {
                window.webkit.messageHandlers.cueLagSniffer.postMessage(obj);
            } catch (e) {}
        }

        function isLikelyAdURL(url) {
            if (!url || typeof url !== 'string') return false;
            var lower = url.toLowerCase();
            var markers = [
                'doubleclick.net', 'googlesyndication.com', 'googleadservices.com',
                'imasdk.googleapis.com', 'dai.google.com', 'pagead', 'adservice',
                'adsrvr.org', 'adnxs.com', 'pubmatic.com', 'openx.net',
                'rubiconproject.com', 'smartadserver.com',
                '/ad/', '/ads/', 'preroll', 'pre-roll', 'midroll', 'postroll',
                'ad_break', 'adbreak', 'weverse-ad', 'ad-video', 'intro_ad',
                'promo_ad', 'commercial', 'vast', 'vmap', 'omid',
                'source=yt_ad', 'ad_type=', '&oad=', '?oad=', '&adformat=', '?adformat=',
                '&ctier=l', '?ctier=l'
            ];
            for (var i = 0; i < markers.length; i++) {
                if (lower.indexOf(markers[i]) !== -1) return true;
            }
            return false;
        }

        function isYouTubeAdShowing() {
            if (!isYouTubeHost()) return false;
            try {
                if (document.querySelector('.ad-showing, .ad-interrupting')) return true;
                var adOverlay = document.querySelector('.ytp-ad-player-overlay, .ytp-ad-skip-button-container, .ytp-ad-module .ytp-ad-text, .ad-created.ad-showing');
                if (adOverlay && adOverlay.offsetParent !== null) return true;
            } catch (e) {}
            return false;
        }

        function isWeverseAdShowing() {
            if (!isWeverseHost()) return false;
            try {
                var adNode = document.querySelector('[class*="AdPlayer"], [class*="ad_player"], [class*="AdOverlay"], [class*="ad-overlay"], [class*="PreRoll"], [class*="preroll"]');
                if (adNode && adNode.offsetParent !== null) return true;
                // Detect Weverse short promo pre-roll clips (3-45s finite video on a /live/ page)
                if (isWeverseLivePath()) {
                    var vids = document.querySelectorAll('video');
                    for (var i = 0; i < vids.length; i++) {
                        var v = vids[i];
                        var d = v.duration;
                        if (typeof d === 'number' && isFinite(d) && d > 3 && d <= 45) {
                            return true;
                        }
                    }
                }
            } catch (e) {}
            return false;
        }

        function reportAdStateIfChanged() {
            try { if (window !== window.top) return; } catch (e) { return; }
            if (!isCaptureAllowedPage()) return;
            var active = isYouTubeAdShowing() || isWeverseAdShowing();
            if (active !== lastReportedAdState) {
                lastReportedAdState = active;
                post({ type: 'adState', active: active });
            }
        }

        function isWeversePostPath() {
            if (!isWeverseHost()) return false;
            try {
                var parts = (location.pathname || '').split('/').filter(Boolean);
                var secIdx = -1;
                for (var i = 0; i < parts.length; i++) {
                    var s = parts[i].toLowerCase();
                    if (s === 'live' || s === 'media') { secIdx = i; break; }
                }
                if (secIdx === -1 || secIdx + 1 >= parts.length) return false;
                var idIdx = secIdx + 1;
                if (parts[secIdx].toLowerCase() === 'media' && parts[idIdx].toLowerCase() === 'recommend' && idIdx + 1 < parts.length) {
                    idIdx += 1;
                }
                var pid = parts[idIdx].toLowerCase();
                var ignored = ['all', 'new', 'recent', 'popular', 'notice', 'replay', 'category', 'cont', 'membership', 'jpmembership', 'jpmembershipblog', 'rehearsal'];
                return pid.length >= 3 && ignored.indexOf(pid) === -1;
            } catch (e) { return false; }
        }

        function isWeverseLivePath() {
            if (!isWeversePostPath()) return false;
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
            if (isWeverseHost()) return isWeversePostPath();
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
            // Never report sub-iframe URLs as top-level page transitions
            try { if (window !== window.top) return; } catch (e) { return; }
            var href = location.href || '';
            var title = bestPageTitle();
            var interesting = !!(currentVideoID() || isWeversePostPath());
            if (href !== lastPageHref || (interesting && title !== lastReportedTitle && title.toLowerCase() !== 'youtube' && title.toLowerCase() !== 'weverse')) {
                lastPageHref = href;
                lastReportedTitle = title;
                post({ type: 'page', pageUrl: href, title: title });
            }
        }

        function reportMedia(url, kind, isLive, title, currentTime, verified) {
            if (!url || typeof url !== 'string' || url.indexOf('blob:') === 0) return;
            if (!isCaptureAllowedPage()) return;
            if (isLikelyAdURL(url)) return;
            post({
                type: 'media',
                url: url,
                kind: kind,
                isLive: !!isLive,
                title: title || bestPageTitle(),
                pageUrl: location.href || '',
                currentTime: typeof currentTime === 'number' ? currentTime : 0,
                verified: !!verified
            });
        }

        function reportWeverseBearer(headerVal) {
            try {
                if (!headerVal || typeof headerVal !== 'string') return;
                var cleaned = headerVal.trim();
                if (cleaned.toLowerCase().indexOf('bearer ') === 0) {
                    cleaned = cleaned.slice(7).trim();
                }
                if (cleaned.length > 20 && window.__cueLagWvBearer !== cleaned) {
                    window.__cueLagWvBearer = cleaned;
                    post({ type: 'weverseAuth', token: cleaned });
                }
            } catch (e) {}
        }

        function probeWeverseAccountSdkToken() {
            if (!isWeverseHost()) return;
            try {
                var sdk = window.wiw_account && window.wiw_account.sdk;
                if (sdk && typeof sdk.getAccessToken === 'function') {
                    var res = sdk.getAccessToken();
                    if (typeof res === 'string') {
                        reportWeverseBearer(res);
                    } else if (res && typeof res.then === 'function') {
                        res.then(function(tok) { if (typeof tok === 'string') reportWeverseBearer(tok); }).catch(function() {});
                    }
                }
            } catch (e) {}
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

        function classifyAndReportURL(url, title, currentTime, mediaDuration) {
            if (!url || typeof url !== 'string' || url.indexOf('blob:') === 0) return;
            if (isLikelyAdURL(url)) return;
            if (isYouTubeHost() && isYouTubeAdShowing()) return;
            if (isWeverseHost() && isWeverseAdShowing()) return;
            extractPoTokenFromURL(url);
            if (!isCaptureAllowedPage()) return;
            var lower = url.toLowerCase();
            if (lower.indexOf('.m3u8') !== -1 || lower.indexOf('/api/manifest/hls_') !== -1) {
                // On Weverse, never trust unverified .m3u8 from fetch/XHR/short <video> (catches self-hosted promo pre-rolls):
                // only accept unverified Weverse <video> when duration is explicitly Infinity (live) or > 60s (long replay).
                if (isWeverseHost()) {
                    var isLiveInf = (mediaDuration === Infinity);
                    var isLongReplay = (typeof mediaDuration === 'number' && isFinite(mediaDuration) && mediaDuration > 60);
                    if (!isLiveInf && !isLongReplay) return;
                }
                var isVodHint = lower.indexOf('vod') !== -1 || lower.indexOf('replay') !== -1 || lower.indexOf('/clip/') !== -1 || lower.indexOf('weverse-rmcnmv') !== -1;
                var likelyLive = !isVodHint && (lower.indexOf('live') !== -1 || lower.indexOf('hls_variant') !== -1 || (isWeverseLivePath() && mediaDuration === Infinity));
                reportMedia(url, 'hls', likelyLive, title, currentTime, false);
            } else if (lower.indexOf('googlevideo.com/videoplayback') !== -1 && lower.indexOf('mime=video') !== -1) {
                if (lower.indexOf('mime=audio') === -1) {
                    reportMedia(url, 'direct', false, title, currentTime, false);
                }
            }
        }

        function inspectWeverseJSON(obj) {
            try {
                if (!obj || typeof obj !== 'object') return;
                // 1. Direct Weverse Live `playInfo` -> `lipPlayback` / `playback` / `previewPlayback` -> media[protocol=HLS].path
                var lpFields = [obj.lipPlayback, obj.playback, obj.previewPlayback];
                for (var fi = 0; fi < lpFields.length; fi++) {
                    var lpRaw = lpFields[fi];
                    if (!lpRaw) continue;
                    var lp = null;
                    if (typeof lpRaw === 'string') {
                        try { lp = JSON.parse(lpRaw); } catch (e) { lp = null; }
                    } else if (typeof lpRaw === 'object') {
                        lp = lpRaw;
                    }
                    if (lp && Array.isArray(lp.media)) {
                        var chosen = null;
                        for (var mi = 0; mi < lp.media.length; mi++) {
                            var m = lp.media[mi];
                            if (m && typeof m.path === 'string' && m.path.indexOf('http') === 0) {
                                var proto = String(m.protocol || '').toUpperCase();
                                var mid = String(m.mediaId || '').toUpperCase();
                                var lat = String(m.latency || '').toLowerCase();
                                if (proto === 'HLS' && lat !== 'lowlatency' && mid.indexOf('LLHLS') === -1 && m.path.toLowerCase().indexOf('llhls') === -1) {
                                    chosen = m.path;
                                    break;
                                } else if (!chosen && (proto.indexOf('HLS') !== -1 || m.path.toLowerCase().indexOf('.m3u8') !== -1)) {
                                    chosen = m.path;
                                }
                            }
                        }
                        if (chosen) {
                            reportMedia(chosen, 'hls', true, bestPageTitle(), 0, true);
                            return;
                        }
                    }
                }

                // 2. Naver rmcnmv VOD / Replay -> videos.list (MP4) or streams (HLS + keys query params)
                if (obj.videos && Array.isArray(obj.videos.list) && obj.videos.list.length > 0) {
                    var bestMp4 = null;
                    var bestH = -1;
                    for (var vi = 0; vi < obj.videos.list.length; vi++) {
                        var vitem = obj.videos.list[vi];
                        if (vitem && typeof vitem.source === 'string' && vitem.source.indexOf('http') === 0) {
                            var vh = (vitem.encodingOption && vitem.encodingOption.height) ? vitem.encodingOption.height : 360;
                            if (vh <= 1080 && vh >= bestH) {
                                bestH = vh;
                                bestMp4 = vitem.source;
                            }
                        }
                    }
                    if (bestMp4) {
                        reportMedia(bestMp4, 'direct', false, bestPageTitle(), 0, true);
                        return;
                    }
                }
                if (Array.isArray(obj.streams)) {
                    for (var si = 0; si < obj.streams.length; si++) {
                        var st = obj.streams[si];
                        if (st && String(st.type || '').toUpperCase() === 'HLS' && typeof st.source === 'string' && st.source.indexOf('http') === 0) {
                            var hlsUrl = st.source;
                            if (Array.isArray(st.keys) && st.keys.length > 0) {
                                var pairs = [];
                                for (var ki = 0; ki < st.keys.length; ki++) {
                                    var kv = st.keys[ki];
                                    if (kv && kv.type === 'param' && kv.name) {
                                        pairs.push(encodeURIComponent(kv.name) + '=' + encodeURIComponent(kv.value || ''));
                                    }
                                }
                                if (pairs.length > 0) {
                                    hlsUrl += (hlsUrl.indexOf('?') === -1 ? '?' : '&') + pairs.join('&');
                                }
                            }
                            reportMedia(hlsUrl, 'hls', false, bestPageTitle(), 0, true);
                            return;
                        }
                    }
                }

                // 3. Generic deep BFS (skipping ad/promo branches) up to 1500 nodes
                var queue = [obj];
                var seen = 0;
                while (queue.length > 0 && seen < 1500) {
                    var cur = queue.shift();
                    seen++;
                    if (!cur || typeof cur !== 'object') continue;
                    for (var k in cur) {
                        if (!Object.prototype.hasOwnProperty.call(cur, k)) continue;
                        var kl = String(k).toLowerCase();
                        if (kl.indexOf('ad') === 0 || kl.indexOf('promo') !== -1 || kl.indexOf('banner') !== -1 || kl.indexOf('advert') !== -1 || kl.indexOf('preroll') !== -1) {
                            continue;
                        }
                        var v = cur[k];
                        if (typeof v === 'string') {
                            if (v.indexOf('http') === 0 && v.toLowerCase().indexOf('.m3u8') !== -1 && !isLikelyAdURL(v)) {
                                classifyAndReportURL(v, bestPageTitle(), 0, 0);
                            } else if (v.length > 20 && v.charAt(0) === '{' && (v.indexOf('.m3u8') !== -1 || v.indexOf('HLS') !== -1)) {
                                try { queue.push(JSON.parse(v)); } catch (e) {}
                            }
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
                    reportMedia(sd.hlsManifestUrl, 'hls', isLive, title, 0, true);
                    return;
                }
                if (Array.isArray(sd.hlsFormats) && sd.hlsFormats.length > 0) {
                    var bestHls = sd.hlsFormats[sd.hlsFormats.length - 1];
                    if (bestHls && bestHls.url) {
                        reportMedia(bestHls.url, 'hls', isLive, title, 0, true);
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
                        reportMedia(bestFmt.url, 'direct', false, title, 0, true);
                    }
                }
            } catch (e) {}
        }

        window.__cueLagScan = function() {
            reportPageIfChanged();
            if (isWeverseHost()) probeWeverseAccountSdkToken();
            if (!isCaptureAllowedPage()) return;
            reportAdStateIfChanged();
            if (isYouTubeHost() && window.ytInitialPlayerResponse) {
                inspectPlayerJSON(window.ytInitialPlayerResponse);
            }
            if (isYouTubeAdShowing() || isWeverseAdShowing()) return;
            document.querySelectorAll('video').forEach(function(v) {
                var ct = (typeof v.currentTime === 'number' && isFinite(v.currentTime)) ? v.currentTime : 0;
                var dur = (typeof v.duration === 'number') ? v.duration : 0;
                if (v.currentSrc) classifyAndReportURL(v.currentSrc, bestPageTitle(), ct, dur);
                if (v.src) classifyAndReportURL(v.src, bestPageTitle(), ct, dur);
            });
            document.querySelectorAll('source').forEach(function(s) {
                if (s.src) classifyAndReportURL(s.src, bestPageTitle(), 0, 0);
            });
        };

        // Hook SPA history transitions so Weverse & YouTube navigation updates instantly
        try {
            var origPush = history.pushState;
            var origReplace = history.replaceState;
            if (origPush) {
                history.pushState = function() {
                    var r = origPush.apply(this, arguments);
                    setTimeout(reportPageIfChanged, 50);
                    return r;
                };
            }
            if (origReplace) {
                history.replaceState = function() {
                    var r = origReplace.apply(this, arguments);
                    setTimeout(reportPageIfChanged, 50);
                    return r;
                };
            }
            window.addEventListener('popstate', function() { setTimeout(reportPageIfChanged, 50); });
        } catch (e) {}

        var origFetch = window.fetch;
        if (origFetch) {
            window.fetch = function(input, init) {
                var reqUrl = (typeof input === 'string') ? input : (input && input.url ? input.url : '');
                if (reqUrl) classifyAndReportURL(reqUrl, bestPageTitle(), 0);
                if (init && typeof init.body === 'string') extractPoTokenFromBody(init.body);
                if (isWeverseHost() && init && init.headers) {
                    try {
                        if (typeof init.headers.get === 'function') {
                            reportWeverseBearer(init.headers.get('Authorization') || init.headers.get('authorization'));
                        } else if (typeof init.headers === 'object') {
                            reportWeverseBearer(init.headers.Authorization || init.headers.authorization);
                        }
                    } catch (e) {}
                }

                var p = origFetch.apply(this, arguments);
                var lowerReq = (reqUrl || '').toLowerCase();
                if (lowerReq && (lowerReq.indexOf('/youtubei/v1/player') !== -1 || lowerReq.indexOf('pbj=1') !== -1)) {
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
                } else if (isWeverseHost() && lowerReq && (lowerReq.indexOf('playinfo') !== -1 || lowerReq.indexOf('playback') !== -1 || lowerReq.indexOf('rmcnmv') !== -1 || lowerReq.indexOf('live') !== -1 || lowerReq.indexOf('video') !== -1 || lowerReq.indexOf('naver') !== -1)) {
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
        var origSetHeader = XMLHttpRequest.prototype.setRequestHeader;
        XMLHttpRequest.prototype.open = function(method, url) {
            this.__cueLagUrl = (typeof url === 'string') ? url : String(url || '');
            classifyAndReportURL(this.__cueLagUrl, bestPageTitle(), 0);
            return origOpen.apply(this, arguments);
        };
        XMLHttpRequest.prototype.setRequestHeader = function(name, value) {
            if (isWeverseHost() && name && String(name).toLowerCase() === 'authorization') {
                reportWeverseBearer(value);
            }
            return origSetHeader.apply(this, arguments);
        };
        XMLHttpRequest.prototype.send = function(body) {
            if (typeof body === 'string') extractPoTokenFromBody(body);
            var lowerXhr = (this.__cueLagUrl || '').toLowerCase();
            if (lowerXhr && (lowerXhr.indexOf('/youtubei/v1/player') !== -1 || lowerXhr.indexOf('pbj=1') !== -1)) {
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
            } else if (isWeverseHost() && lowerXhr && (lowerXhr.indexOf('playinfo') !== -1 || lowerXhr.indexOf('playback') !== -1 || lowerXhr.indexOf('rmcnmv') !== -1 || lowerXhr.indexOf('live') !== -1 || lowerXhr.indexOf('video') !== -1 || lowerXhr.indexOf('naver') !== -1)) {
                this.addEventListener('load', function() {
                    try {
                        var parsed = null;
                        if (this.responseType === 'json' || (this.response && typeof this.response === 'object')) {
                            parsed = this.response;
                        } else if (typeof this.responseText === 'string' && this.responseText.length > 0) {
                            try {
                                parsed = JSON.parse(this.responseText);
                            } catch (je) {
                                var m3u8Match = this.responseText.match(/https?:[^"'<>\\s]+\\.m3u8[^"'<>\\s]*/i);
                                if (m3u8Match && m3u8Match[0]) {
                                    classifyAndReportURL(m3u8Match[0], bestPageTitle(), 0);
                                }
                            }
                        }
                        if (parsed && typeof parsed === 'object') {
                            inspectWeverseJSON(parsed);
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
