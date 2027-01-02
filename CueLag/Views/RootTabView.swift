import SwiftUI
import UIKit

struct RootTabView: View {
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var updateChecker: AppUpdateChecker
    @Environment(\.scenePhase) private var scenePhase
    let coordinator: CueLagCoordinator
    @ObservedObject var shell: SessionShellState
    @State private var selectedTab: Int = 0

    private var playerCoverBinding: Binding<Bool> {
        Binding(
            get: { shell.isShowingPlayer },
            set: { coordinator.isShowingPlayer = $0 }
        )
    }

    var body: some View {
        rootTabContainer
            .tint(Color.accentColor)
            .onChange(of: shell.pendingBrowserURL) { newURL in
                if let newURL, !newURL.isEmpty {
                    selectedTab = 1
                }
            }
            .fullScreenCover(isPresented: playerCoverBinding) {
                CueLagPlayerView()
                    .environmentObject(settings)
                    .environmentObject(coordinator)
            }
            .task {
                await updateChecker.checkIfNeeded(autoEnabled: settings.autoCheckForUpdates)
            }
            .onChange(of: scenePhase) { newPhase in
                if newPhase == .active {
                    Task {
                        await updateChecker.checkIfNeeded(autoEnabled: settings.autoCheckForUpdates)
                    }
                }
            }
    }

    private func openInBrowserTab(_ urlString: String) {
        coordinator.pendingBrowserURL = urlString
        selectedTab = 1
    }

    @ViewBuilder
    private var rootTabContainer: some View {
        if #available(iOS 26.1, *) {
            // Native iOS 26 Liquid Glass floating 4-tab bar + official Apple Music-style Bottom Accessory mini-player.
            // Observes ONLY low-frequency `shell` so streaming captions never interrupt accessory touch gestures!
            TabView(selection: $selectedTab) {
                Tab("首頁", systemImage: "house.fill", value: 0) {
                    HomeView(
                        coordinator: coordinator,
                        recentStore: coordinator.recentStore,
                        onOpenBrowserURL: { openInBrowserTab($0) },
                        onOpenSettings: { selectedTab = 3 }
                    )
                }
                Tab("瀏覽", systemImage: "play.tv.fill", value: 1) {
                    YouTubeBrowserView(onOpenSettings: { selectedTab = 3 })
                }
                Tab("紀錄", systemImage: "captions.bubble.fill", value: 2) {
                    TranscriptArchiveView(onOpenBrowser: { selectedTab = 1 })
                }
                Tab("設定", systemImage: "gearshape.fill", value: 3) {
                    SettingsView()
                }
            }
            .tabBarMinimizeBehavior(.onScrollDown)
            .tabViewBottomAccessory(isEnabled: shell.hasActiveSession) {
                NativeGlassMiniPlayerAccessory(
                    shell: shell,
                    coordinator: coordinator,
                    onOpenPlayer: {
                        CueLagHaptics.impact(.light)
                        coordinator.isShowingPlayer = true
                    },
                    onStopSession: {
                        CueLagHaptics.impact(.rigid)
                        coordinator.stopSession(dismissPlayer: true)
                    }
                )
            }
        } else if #available(iOS 26.0, *) {
            // Native iOS 26.0 Liquid Glass floating 4-tab bar + Liquid Glass mini-player inset
            TabView(selection: $selectedTab) {
                Tab("首頁", systemImage: "house.fill", value: 0) {
                    HomeView(
                        coordinator: coordinator,
                        recentStore: coordinator.recentStore,
                        onOpenBrowserURL: { openInBrowserTab($0) },
                        onOpenSettings: { selectedTab = 3 }
                    )
                    .cueLagMiniPlayerInset()
                }
                Tab("瀏覽", systemImage: "play.tv.fill", value: 1) {
                    YouTubeBrowserView(onOpenSettings: { selectedTab = 3 })
                        .cueLagMiniPlayerInset()
                }
                Tab("紀錄", systemImage: "captions.bubble.fill", value: 2) {
                    TranscriptArchiveView(onOpenBrowser: { selectedTab = 1 })
                        .cueLagMiniPlayerInset()
                }
                Tab("設定", systemImage: "gearshape.fill", value: 3) {
                    SettingsView()
                        .cueLagMiniPlayerInset()
                }
            }
            .tabBarMinimizeBehavior(.onScrollDown)
        } else {
            // iOS 16–18 fallback with standard translucent material
            TabView(selection: $selectedTab) {
                HomeView(
                    coordinator: coordinator,
                    recentStore: coordinator.recentStore,
                    onOpenBrowserURL: { openInBrowserTab($0) },
                    onOpenSettings: { selectedTab = 3 }
                )
                .cueLagMiniPlayerInset()
                .tabItem {
                    Label("首頁", systemImage: "house.fill")
                }
                .tag(0)

                YouTubeBrowserView(onOpenSettings: { selectedTab = 3 })
                    .cueLagMiniPlayerInset()
                    .tabItem {
                        Label("瀏覽", systemImage: "play.tv.fill")
                    }
                    .tag(1)

                TranscriptArchiveView(onOpenBrowser: { selectedTab = 1 })
                    .cueLagMiniPlayerInset()
                    .tabItem {
                        Label("紀錄", systemImage: "captions.bubble.fill")
                    }
                    .tag(2)

                SettingsView()
                    .cueLagMiniPlayerInset()
                    .tabItem {
                        Label("設定", systemImage: "gearshape.fill")
                    }
                    .tag(3)
            }
        }
    }
}

// MARK: - iOS 26.1+ Official Liquid Glass Tab Bar Bottom Accessory Mini-Player (WWDC25 Apple Music Pattern)

@available(iOS 26.1, *)
private struct NativeGlassMiniPlayerAccessory: View {
    @ObservedObject var shell: SessionShellState
    let coordinator: CueLagCoordinator
    let onOpenPlayer: () -> Void
    let onStopSession: () -> Void
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: shell.geminiConnected ? "waveform" : "antenna.radiowaves.left.and.right")
                .font(.subheadline.weight(.semibold))
                .foregroundColor(.accentColor)
                .frame(width: 28, height: 28)

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Text(shell.title)
                        .font(.footnote.weight(.semibold))
                        .foregroundColor(.primary)
                        .lineLimit(1)

                    if placement != .inline && shell.isLive {
                        Text("LIVE")
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.red.opacity(0.18))
                            .foregroundColor(.red)
                            .clipShape(Capsule())
                    }
                }

                if placement != .inline {
                    MiniPlayerSubtitleLeaf(coordinator: coordinator, geminiConnected: shell.geminiConnected)
                }
            }

            Spacer(minLength: 4)

            Button(action: onStopSession) {
                Image(systemName: "xmark")
                    .font(.footnote.weight(.semibold))
                    .foregroundColor(.secondary)
                    .frame(width: 36, height: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("結束播放與翻譯")
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .onTapGesture {
            onOpenPlayer()
        }
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("返回 CueLag 播放器")
    }
}

/// Isolated leaf view so live caption text updates never re-render the outer mini-player gesture container.
private struct MiniPlayerSubtitleLeaf: View {
    @ObservedObject var coordinator: CueLagCoordinator
    let geminiConnected: Bool

    var body: some View {
        Text(
            coordinator.activeTranslatedText.isEmpty
                ? (geminiConnected ? "點擊返回延遲字幕播放器" : "正在重新連線 Gemini…")
                : coordinator.activeTranslatedText
        )
        .font(.caption2)
        .foregroundColor(.secondary)
        .lineLimit(1)
    }
}

// MARK: - Translucent Floating Mini-Player (Respects Tab Bar Safe Area, Reduce Transparency & Reduce Motion)

private struct CueLagMiniPlayerInset: ViewModifier {
    @EnvironmentObject var coordinator: CueLagCoordinator
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isVisible: Bool {
        coordinator.state != .idle && !coordinator.isShowingPlayer
    }

    func body(content: Content) -> some View {
        content
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if isVisible {
                    miniPlayerBar
                        .padding(.horizontal, 12)
                        .padding(.top, 6)
                        .padding(.bottom, 8)
                        .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(reduceMotion ? .easeInOut(duration: 0.15) : .spring(response: 0.3, dampingFraction: 0.85), value: isVisible)
    }

    private var miniPlayerBar: some View {
        HStack(spacing: 10) {
            Button {
                CueLagHaptics.impact(.light)
                coordinator.isShowingPlayer = true
            } label: {
                HStack(spacing: 10) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color.accentColor.opacity(0.16))
                            .frame(width: 36, height: 36)
                        Image(systemName: coordinator.geminiConnected ? "waveform" : "antenna.radiowaves.left.and.right")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.accentColor)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(coordinator.currentSource?.title ?? "CueLag 進行中")
                                .font(.subheadline.weight(.semibold))
                                .foregroundColor(.primary)
                                .lineLimit(1)

                            if coordinator.currentSource?.isLive == true {
                                Text("LIVE")
                                    .font(.caption2.weight(.bold))
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(Color.red.opacity(0.18))
                                    .foregroundColor(.red)
                                    .clipShape(Capsule())
                            }
                        }

                        Text(
                            coordinator.activeTranslatedText.isEmpty
                                ? (coordinator.geminiConnected ? "點擊返回延遲字幕播放器" : "正在重新連線 Gemini…")
                                : coordinator.activeTranslatedText
                        )
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                    }

                    Spacer(minLength: 4)

                    Image(systemName: "chevron.up")
                        .font(.caption.weight(.semibold))
                        .foregroundColor(.secondary)
                }
                .contentShape(Rectangle())
                .frame(minHeight: 44)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("返回 CueLag 播放器")
            .accessibilityHint("繼續觀看「\(coordinator.currentSource?.title ?? "目前影片")」的同步字幕")

            Divider()
                .frame(height: 24)

            Button {
                CueLagHaptics.impact(.rigid)
                coordinator.stopSession(dismissPlayer: true)
            } label: {
                Image(systemName: "xmark")
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.secondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("結束播放與翻譯")
        }
        .padding(.leading, 10)
        .padding(.trailing, 4)
        .padding(.vertical, 4)
        .cueLagFloatingGlass(cornerRadius: 16, reduceTransparency: reduceTransparency)
    }
}

extension View {
    func cueLagMiniPlayerInset() -> some View {
        modifier(CueLagMiniPlayerInset())
    }

    @ViewBuilder
    func cueLagFloatingGlass(cornerRadius: CGFloat, reduceTransparency: Bool) -> some View {
        if reduceTransparency {
            self
                .background(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(Color(.secondarySystemBackground))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .stroke(Color(.separator).opacity(0.5), lineWidth: 0.5)
                )
                .shadow(color: Color.black.opacity(0.14), radius: 10, y: 4)
        } else if #available(iOS 26.0, *) {
            self.glassEffect(
                Glass.regular.interactive(),
                in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            )
        } else {
            self
                .background(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(.regularMaterial)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .stroke(Color(.separator).opacity(0.5), lineWidth: 0.5)
                )
                .shadow(color: Color.black.opacity(0.14), radius: 10, y: 4)
        }
    }

    @ViewBuilder
    func cueLagFloatingCapsuleGlass(reduceTransparency: Bool) -> some View {
        if reduceTransparency {
            self
                .background(Capsule().fill(Color(.secondarySystemBackground)))
                .overlay(Capsule().stroke(Color(.separator).opacity(0.45), lineWidth: 0.5))
                .shadow(color: Color.black.opacity(0.22), radius: 10, y: 4)
        } else if #available(iOS 26.0, *) {
            self.glassEffect(Glass.regular.interactive(), in: Capsule())
        } else {
            self
                .background(Capsule().fill(.regularMaterial))
                .overlay(Capsule().stroke(Color(.separator).opacity(0.45), lineWidth: 0.5))
                .shadow(color: Color.black.opacity(0.22), radius: 10, y: 4)
        }
    }
}

// MARK: - Transcript Archive View

struct TranscriptArchiveView: View {
    @EnvironmentObject var coordinator: CueLagCoordinator
    @EnvironmentObject var settings: AppSettings
    var onOpenBrowser: () -> Void

    @State private var searchText: String = ""
    @State private var copiedStatusText: String?

    private var filteredCues: [SubtitleCue] {
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return coordinator.cues }
        return coordinator.cues.filter {
            $0.translatedText.localizedCaseInsensitiveContains(trimmed) ||
            $0.originalText.localizedCaseInsensitiveContains(trimmed)
        }
    }

    private var canSeekFromArchive: Bool {
        coordinator.state == .playing && coordinator.currentSource?.isLive == false
    }

    var body: some View {
        NavigationStack {
            Group {
                if coordinator.cues.isEmpty {
                    emptyStateView
                } else if filteredCues.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "magnifyingglass")
                            .font(.largeTitle)
                            .foregroundColor(.secondary)
                        Text("找不到符合「\(searchText)」的字幕")
                            .font(.headline)
                        Text("試試其他關鍵字，或清除搜尋條件檢視全部 \(coordinator.cues.count) 句翻譯。")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 32)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        if let title = coordinator.currentSource?.title {
                            Section {
                                HStack(spacing: 8) {
                                    Image(systemName: coordinator.currentSource?.isLive == true ? "dot.radiowaves.left.and.right" : "film")
                                        .foregroundColor(.accentColor)
                                    Text(title)
                                        .font(.subheadline.weight(.medium))
                                        .lineLimit(2)
                                    Spacer()
                                    Text("\(coordinator.cues.count) 句")
                                        .font(.caption.monospacedDigit())
                                        .foregroundColor(.secondary)
                                }
                            }
                        }

                        Section {
                            ForEach(filteredCues) { cue in
                                cueRow(cue)
                                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                        Button {
                                            copySingleCue(cue)
                                        } label: {
                                            Label("複製", systemImage: "doc.on.doc")
                                        }
                                        .tint(.accentColor)
                                    }
                            }
                        } footer: {
                            Text(canSeekFromArchive ? "向左滑動可複製單句，點擊任一句可跳轉影片並返回播放器。" : "向左滑動任一句即可快速複製。")
                        }
                    }
                    .listStyle(.insetGrouped)
                    .searchable(text: $searchText, prompt: "搜尋譯文或原文")
                }
            }
            .navigationTitle("字幕紀錄")
            .overlay(alignment: .top) {
                if let banner = copiedStatusText {
                    Label(banner, systemImage: "checkmark.circle.fill")
                        .font(.footnote.weight(.semibold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.regularMaterial, in: Capsule())
                        .overlay(Capsule().stroke(Color(.separator).opacity(0.4), lineWidth: 0.5))
                        .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
                        .padding(.top, 8)
                        .transition(.opacity)
                }
            }
            .toolbar {
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    if !coordinator.cues.isEmpty {
                        Menu {
                            Button {
                                copyAll(asSRT: false)
                            } label: {
                                Label("複製全部逐字稿 (TXT)", systemImage: "doc.on.doc")
                            }

                            Button {
                                copyAll(asSRT: true)
                            } label: {
                                Label("複製字幕檔內容 (SRT)", systemImage: "captions.bubble")
                            }
                        } label: {
                            Label("複製", systemImage: "doc.on.doc")
                        }
                        .accessibilityLabel("複製字幕紀錄")

                        ShareLink(
                            item: coordinator.subtitleStore.exportSRT(includeOriginal: settings.showBilingualOverlay),
                            subject: Text(coordinator.currentSource?.title ?? "CueLag 字幕"),
                            message: Text("CueLag 匯出 SRT 字幕檔")
                        ) {
                            Label("匯出 SRT", systemImage: "square.and.arrow.up")
                        }
                        .accessibilityLabel("分享或匯出 SRT 字幕檔")
                    }
                }
            }
        }
    }

    private var emptyStateView: some View {
        VStack(spacing: 16) {
            Image(systemName: "captions.bubble")
                .font(.system(size: 48, weight: .light))
                .foregroundColor(.accentColor.opacity(0.85))
                .accessibilityHidden(true)

            VStack(spacing: 6) {
                Text("尚無翻譯紀錄")
                    .font(.title3.weight(.semibold))
                Text("前往「瀏覽」開啟任一支 YouTube 直播或影片並啟動 CueLag，帶時間戳記的同步譯文會即時收錄在這裡。")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 36)
            }

            Button {
                CueLagHaptics.impact(.light)
                onOpenBrowser()
            } label: {
                Label("前往瀏覽直播", systemImage: "play.tv.fill")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.regular)
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemGroupedBackground))
    }

    @ViewBuilder
    private func cueRow(_ cue: SubtitleCue) -> some View {
        let content = VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(cue.formattedElapsed)
                    .font(.caption.monospacedDigit().weight(.medium))
                    .foregroundColor(.accentColor)

                Spacer()

                if canSeekFromArchive {
                    Image(systemName: "arrow.uturn.right")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .accessibilityHidden(true)
                }
            }

            Text(cue.translatedText)
                .font(.body)
                .foregroundColor(.primary)
                .fixedSize(horizontal: false, vertical: true)

            if settings.showBilingualOverlay && !cue.originalText.isEmpty {
                Text(cue.originalText)
                    .font(.footnote)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 4)

        if canSeekFromArchive {
            Button {
                CueLagHaptics.selection()
                coordinator.seekToCue(cue)
                coordinator.isShowingPlayer = true
            } label: {
                content
            }
            .buttonStyle(.plain)
            .accessibilityHint("點擊跳轉影片至此時間點")
        } else {
            content
        }
    }

    private func copySingleCue(_ cue: SubtitleCue) {
        let text = settings.showBilingualOverlay && !cue.originalText.isEmpty
            ? "[\(cue.formattedElapsed)] \(cue.translatedText)\n\(cue.originalText)"
            : "[\(cue.formattedElapsed)] \(cue.translatedText)"
        UIPasteboard.general.string = text
        CueLagHaptics.notification(.success)
        showBanner("已複製單句字幕")
    }

    private func copyAll(asSRT: Bool) {
        let text = asSRT
            ? coordinator.subtitleStore.exportSRT(includeOriginal: settings.showBilingualOverlay)
            : coordinator.subtitleStore.exportTXT(includeOriginal: settings.showBilingualOverlay)
        UIPasteboard.general.string = text
        CueLagHaptics.notification(.success)
        showBanner(asSRT ? "已複製全部 SRT" : "已複製全部 TXT")
    }

    private func showBanner(_ message: String) {
        withAnimation(.easeInOut(duration: 0.2)) {
            copiedStatusText = message
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
            withAnimation(.easeInOut(duration: 0.2)) {
                if copiedStatusText == message {
                    copiedStatusText = nil
                }
            }
        }
    }
}
