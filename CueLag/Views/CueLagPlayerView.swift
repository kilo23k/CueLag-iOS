import AVFoundation
import AVKit
import SwiftUI
import UIKit

/// Immersive theater playback screen — permanently Dark Mode per Apple HIG (`dark-mode.md › Best practices`)
/// so chrome recedes and the video + synchronized cinema subtitles stay completely in focus.
struct CueLagPlayerView: View {
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var coordinator: CueLagCoordinator
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @ScaledMetric(relativeTo: .body) private var dynamicTypeBaseline: CGFloat = 17.0

    @State private var showTranscriptPanel: Bool = true
    @State private var showDelayControls: Bool = false
    @State private var showQuickGlossarySheet: Bool = false
    @State private var autoScrollEnabled: Bool = true
    @State private var dismissedDetectKey: String = ""

    private var currentDetectKey: String {
        "\(coordinator.currentSource?.pageURL?.absoluteString ?? "")|\(coordinator.currentSource?.title ?? "")"
    }

    private var suggestedPresets: [GlossaryPreset] {
        guard dismissedDetectKey != currentDetectKey else { return [] }
        return settings.detectUnselectedPresets(
            urlString: coordinator.currentSource?.pageURL?.absoluteString,
            title: coordinator.currentSource?.title
        )
    }

    private var currentModeIsLive: Bool {
        coordinator.currentSessionIsLive
    }

    private var currentModeDelay: Double {
        settings.preferredDelay(isLive: currentModeIsLive)
    }

    private var currentModeDelayBinding: Binding<Double> {
        Binding(
            get: { settings.preferredDelay(isLive: currentModeIsLive) },
            set: { newVal in
                settings.setDelay(newVal, isLive: currentModeIsLive)
                coordinator.updateDelay(newVal)
            }
        )
    }

    private var scaledSubtitleSize: CGFloat {
        let scaleFactor = max(0.85, min(1.8, dynamicTypeBaseline / 17.0))
        return CGFloat(settings.subtitleFontSize) * scaleFactor
    }

    var body: some View {
        VStack(spacing: 0) {
            topStatusBar
            videoStage
            bilingualSubtitlePanel
            Divider()
                .overlay(Color(.separator).opacity(0.45))
            controlBar

            if !suggestedPresets.isEmpty {
                GlossaryAutoDetectBanner(
                    presets: suggestedPresets,
                    onApply: {
                        let names = suggestedPresets.map(\.name).joined(separator: "、")
                        for preset in suggestedPresets {
                            settings.selectedPresetIDs.insert(preset.id)
                        }
                        dismissedDetectKey = currentDetectKey
                        coordinator.reloadGeminiWithUpdatedGlossary(
                            settings: settings,
                            reason: "套用自動偵測詞庫：\(names)"
                        )
                    },
                    onDismiss: {
                        dismissedDetectKey = currentDetectKey
                    }
                )
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color(.systemBackground))
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
            }

            if showDelayControls {
                delayTuningPanel
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
            }

            if showTranscriptPanel {
                Divider()
                    .overlay(Color(.separator).opacity(0.35))
                liveTranscriptList
            } else {
                Spacer(minLength: 0)
            }
        }
        .background(Color(.systemBackground).ignoresSafeArea())
        .preferredColorScheme(.dark)
        .animation(reduceMotion ? .easeInOut(duration: 0.15) : .easeInOut(duration: 0.22), value: showDelayControls)
        .animation(reduceMotion ? .easeInOut(duration: 0.15) : .easeInOut(duration: 0.2), value: suggestedPresets.map(\.id))
        .sheet(isPresented: $showQuickGlossarySheet) {
            quickGlossarySheet
        }
    }

    // MARK: - Top Status Bar (44pt Accessible Targets + Non-Color-Only Status Semantics)

    private var topStatusBar: some View {
        HStack(spacing: 8) {
            Button {
                CueLagHaptics.impact(.rigid)
                coordinator.stopSession(dismissPlayer: true)
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.body)
                    Text("結束")
                        .font(.subheadline.weight(.semibold))
                }
                .foregroundColor(.primary)
                .padding(.horizontal, 6)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("結束播放與翻譯")

            Spacer(minLength: 4)

            VStack(spacing: 3) {
                HStack(spacing: 5) {
                    if coordinator.currentSource?.isLive == true {
                        Text("LIVE")
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.red.opacity(0.22))
                            .foregroundColor(.red)
                            .clipShape(Capsule())
                    }
                    Text(coordinator.currentSource?.title ?? "CueLag 延遲字幕")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.primary)
                        .lineLimit(1)
                }

                HStack(spacing: 6) {
                    HStack(spacing: 4) {
                        Image(systemName: coordinator.geminiConnected ? "waveform" : "antenna.radiowaves.left.and.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundColor(coordinator.geminiConnected ? .green : .orange)
                        Text(coordinator.geminiConnected ? "翻譯中" : "連線中")
                    }
                    Text("·")
                        .accessibilityHidden(true)
                    Text("延遲 \(Int(currentModeDelay))s")
                    Text("·")
                        .accessibilityHidden(true)
                    Text("\(coordinator.cues.count) 句")
                }
                .font(.caption2.monospacedDigit())
                .foregroundColor(.secondary)
                .lineLimit(1)
            }

            Spacer(minLength: 4)

            Button {
                CueLagHaptics.impact(.light)
                coordinator.isShowingPlayer = false
            } label: {
                Image(systemName: "chevron.down.circle.fill")
                    .font(.title3)
                    .foregroundColor(.secondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("縮小播放器")
            .accessibilityHint("返回瀏覽器或分頁，同時保留播放與字幕")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 2)
        .background(Color(.secondarySystemBackground))
    }

    // MARK: - Video Stage

    private var videoStage: some View {
        ZStack {
            if let player = coordinator.player {
                NativeAVPlayerView(player: player) { burnInActive in
                    coordinator.setPiPOrFullscreenActive(burnInActive)
                }
            } else {
                Rectangle()
                    .fill(Color.black)
            }

            switch coordinator.state {
            case .connecting(let msg):
                ZStack {
                    Color.black.opacity(0.68)
                    VStack(spacing: 12) {
                        ProgressView()
                            .tint(.accentColor)
                            .scaleEffect(1.15)
                        Text(msg)
                            .font(.subheadline)
                            .foregroundColor(.primary)
                            .multilineTextAlignment(.center)
                    }
                    .padding(20)
                }

            case .buffering(let elapsed, let target):
                ZStack {
                    Color.black.opacity(coordinator.player != nil ? 0.64 : 0.85)
                    VStack(spacing: 10) {
                        ProgressView(value: min(elapsed, target), total: max(1, target))
                            .tint(.accentColor)
                            .frame(maxWidth: 240)

                        Text("建立延遲緩衝  \(String(format: "%.1f", min(elapsed, target))) / \(Int(target)) 秒")
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                            .foregroundColor(.primary)

                        Text("超前音訊軌已送往 Gemini 即時翻譯，緩衝完成立即同步播放")
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)

                        if !coordinator.livePreviewText.isEmpty {
                            HStack(spacing: 6) {
                                Image(systemName: "waveform")
                                    .font(.caption2)
                                    .foregroundColor(.accentColor)
                                Text(coordinator.livePreviewText)
                                    .font(.caption)
                                    .foregroundColor(.primary)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(Color(.tertiarySystemBackground))
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }

                        if coordinator.player != nil && coordinator.currentSource?.kind == .directMedia {
                            Button("略過等待，立即播放") {
                                CueLagHaptics.impact(.light)
                                coordinator.skipCurrentBuffering()
                            }
                            .font(.caption.weight(.semibold))
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .padding(.top, 2)
                        }
                    }
                    .padding(16)
                }

            case .error(let errMsg):
                ZStack {
                    Color.black.opacity(0.86)
                    VStack(spacing: 12) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.largeTitle)
                            .foregroundColor(.orange)
                        Text(errMsg)
                            .font(.subheadline)
                            .foregroundColor(.primary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 20)
                        Button("返回瀏覽器") {
                            CueLagHaptics.impact(.light)
                            coordinator.stopSession(dismissPlayer: true)
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .padding()
                }

            case .idle, .playing:
                EmptyView()
            }
        }
        .aspectRatio(16.0 / 9.0, contentMode: .fit)
        .frame(maxWidth: .infinity)
        .background(Color.black)
    }

    // MARK: - Signature Element: Dedicated Cinema Bilingual Subtitle Band

    private var bilingualSubtitlePanel: some View {
        VStack(spacing: 6) {
            if !coordinator.activeTranslatedText.isEmpty {
                Text(coordinator.activeTranslatedText)
                    .font(.system(size: scaledSubtitleSize, weight: .bold))
                    .foregroundColor(.primary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .id(coordinator.activeCueID)
                    .transition(.opacity)

                if settings.showBilingualOverlay && !coordinator.activeOriginalText.isEmpty {
                    Text(coordinator.activeOriginalText)
                        .font(.system(size: max(12, scaledSubtitleSize - 4), weight: .regular))
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                HStack(spacing: 6) {
                    if coordinator.state == .playing && coordinator.cues.isEmpty {
                        Image(systemName: "waveform")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        Text("等待語音翻譯同步中…")
                            .font(.footnote)
                            .foregroundColor(.secondary)
                    } else {
                        Text(" ")
                            .font(.footnote)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: 74)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(Color(.secondarySystemBackground))
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: coordinator.activeTranslatedText)
    }

    // MARK: - Quick Controls (Restrained Color Budget + Quick Glossary Switcher)

    private var controlBar: some View {
        HStack(spacing: 6) {
            controlChip(
                title: "延遲 \(Int(currentModeDelay))s",
                systemImage: "clock.arrow.circlepath",
                isActive: showDelayControls
            ) {
                CueLagHaptics.selection()
                showDelayControls.toggle()
            }

            controlChip(
                title: settings.selectedPresetIDs.isEmpty ? "詞庫" : "詞庫 \(settings.selectedPresetIDs.count)",
                systemImage: "text.book.closed",
                isActive: !settings.selectedPresetIDs.isEmpty || !settings.streamNote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ) {
                CueLagHaptics.selection()
                showQuickGlossarySheet = true
            }

            controlChip(
                title: "雙語",
                systemImage: "character.bubble",
                isActive: settings.showBilingualOverlay
            ) {
                CueLagHaptics.selection()
                settings.showBilingualOverlay.toggle()
            }

            controlChip(
                title: "逐字稿",
                systemImage: "list.bullet.rectangle",
                isActive: showTranscriptPanel
            ) {
                CueLagHaptics.selection()
                showTranscriptPanel.toggle()
            }

            Spacer(minLength: 2)

            if !coordinator.cues.isEmpty {
                ShareLink(
                    item: coordinator.subtitleStore.exportTXT(includeOriginal: settings.showBilingualOverlay),
                    subject: Text(coordinator.currentSource?.title ?? "CueLag 逐字稿")
                ) {
                    Image(systemName: "square.and.arrow.up")
                        .font(.subheadline.weight(.medium))
                        .foregroundColor(.primary)
                        .frame(width: 36, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("分享或匯出逐字稿")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(Color(.systemBackground))
    }

    private func controlChip(
        title: String,
        systemImage: String,
        isActive: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: systemImage)
                    .font(.caption.weight(.semibold))
                Text(title)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)
            }
            .padding(.horizontal, 9)
            .frame(minHeight: 34)
            .background(
                Capsule()
                    .fill(isActive ? Color.accentColor.opacity(0.22) : Color(.tertiarySystemFill))
            )
            .overlay(
                Capsule()
                    .stroke(isActive ? Color.accentColor.opacity(0.5) : Color.clear, lineWidth: 1)
            )
            .foregroundColor(isActive ? .accentColor : .secondary)
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityValue(isActive ? "已開啟" : "已關閉")
    }

    // MARK: - Delay, Quality Lock & 0.2s Lip-Sync Fine-Tune Drawer

    private var delayTuningPanel: some View {
        VStack(spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(currentModeIsLive ? "直播延遲緩衝（自動記憶）" : "影片延遲緩衝（自動記憶）")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Text("\(Int(currentModeDelay)) 秒")
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        .foregroundColor(.primary)
                }

                Spacer()

                Button {
                    CueLagHaptics.notification(.success)
                    coordinator.updateDelay(currentModeDelay)
                    coordinator.resyncPlayerToCurrentDelay()
                } label: {
                    Label("立即重對齊", systemImage: "arrow.triangle.2.circlepath")
                        .font(.footnote.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }

            Slider(value: currentModeDelayBinding, in: 5...25, step: 1)
                .tint(.accentColor)

            if coordinator.currentSource?.kind == .hls {
                Divider()

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("直播畫質鎖定")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        Spacer()
                        Text("切換不中斷翻譯")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }

                    Picker("直播畫質", selection: $settings.preferredStreamQuality) {
                        ForEach(StreamQualityPreference.allCases) { q in
                            Text(q.shortName).tag(q.rawValue)
                        }
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: settings.preferredStreamQuality) { newRaw in
                        if let quality = StreamQualityPreference(rawValue: newRaw) {
                            CueLagHaptics.selection()
                            coordinator.updateStreamQuality(quality)
                        }
                    }
                }
            }

            Divider()

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("字幕對嘴微調（0.2s）")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Text("\(String(format: "%+.1f", settings.subtitleOffsetSeconds)) 秒")
                        .font(.subheadline.weight(.medium).monospacedDigit())
                        .foregroundColor(.primary)
                }

                if abs(settings.subtitleOffsetSeconds) >= 0.05 {
                    Button("歸零") {
                        CueLagHaptics.selection()
                        settings.subtitleOffsetSeconds = 0
                        coordinator.updateSubtitleOffset(0)
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .padding(.leading, 6)
                }

                Spacer()

                Stepper("字幕微調", value: $settings.subtitleOffsetSeconds, in: -4.0...4.0, step: 0.2)
                    .labelsHidden()
                    .onChange(of: settings.subtitleOffsetSeconds) { newOffset in
                        let rounded = (newOffset * 10).rounded() / 10.0
                        CueLagHaptics.selection()
                        coordinator.updateSubtitleOffset(rounded)
                    }
            }

            Text("提示：點播放器子母畫面或直接上滑回主畫面，PiP 與全螢幕都會自動顯示同步字幕。")
                .font(.caption2)
                .foregroundColor(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(14)
        .background(Color(.tertiarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color(.systemBackground))
    }

    // MARK: - In-Player Quick K-pop Glossary Sheet (Search + Stream Note + Live Seamless Handover)

    private var quickGlossarySheet: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("勾選團體詞庫或填寫本場直播備註，點「套用並更新」會透過雙連線無縫交接生效，不中斷播放也不漏字。")
                        .font(.footnote)
                        .foregroundColor(.secondary)

                    StreamNoteInputRow(note: $settings.streamNote)

                    GlossaryCategoryPickerView(settings: settings)
                }
                .padding(16)
            }
            .navigationTitle("快速切換詞庫與備註")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("關閉") {
                        showQuickGlossarySheet = false
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("套用並更新") {
                        CueLagHaptics.notification(.success)
                        showQuickGlossarySheet = false
                        coordinator.reloadGeminiWithUpdatedGlossary(
                            settings: settings,
                            reason: "更新詞庫／本場直播備註"
                        )
                    }
                    .fontWeight(.semibold)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    // MARK: - Live Transcript Feed (Non-Fighting Auto-Scroll + Streaming Line at Bottom)

    private var liveTranscriptList: some View {
        ScrollViewReader { proxy in
            ZStack(alignment: .bottomTrailing) {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(coordinator.cues) { cue in
                            transcriptRow(cue)
                                .id(cue.id)
                        }

                        if !coordinator.livePreviewText.isEmpty {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Label("超前", systemImage: "waveform")
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(Color.accentColor.opacity(0.2))
                                    .foregroundColor(.accentColor)
                                    .clipShape(Capsule())

                                Text(coordinator.livePreviewText)
                                    .font(.footnote)
                                    .foregroundColor(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .id("cuelag-live-tail")
                        }
                    }
                    .padding(.top, 8)
                    .padding(.bottom, 24)
                }
                .background(Color(.systemBackground))
                .simultaneousGesture(
                    DragGesture(minimumDistance: 16).onChanged { value in
                        if value.translation.height > 20 && autoScrollEnabled {
                            autoScrollEnabled = false
                        }
                    }
                )
                .onChange(of: coordinator.cues.count) { _ in
                    guard autoScrollEnabled else { return }
                    scrollToLatest(proxy: proxy)
                }

                if !autoScrollEnabled && !coordinator.cues.isEmpty {
                    Button {
                        CueLagHaptics.impact(.light)
                        autoScrollEnabled = true
                        scrollToLatest(proxy: proxy)
                    } label: {
                        Label("最新字幕", systemImage: "arrow.down")
                            .font(.footnote.weight(.semibold))
                            .foregroundColor(.primary)
                            .padding(.horizontal, 14)
                            .frame(minHeight: 40)
                            .cueLagFloatingCapsuleGlass(reduceTransparency: reduceTransparency)
                    }
                    .buttonStyle(.plain)
                    .padding(.trailing, 14)
                    .padding(.bottom, 14)
                    .transition(.opacity)
                    .accessibilityLabel("捲動並鎖定至最新字幕")
                }
            }
        }
    }

    @ViewBuilder
    private func transcriptRow(_ cue: SubtitleCue) -> some View {
        let isActive = coordinator.activeCueID == cue.id
        let canSeek = (coordinator.currentSource?.isLive == false)

        let rowBody = HStack(alignment: .top, spacing: 10) {
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(isActive ? Color.accentColor : Color.clear)
                .frame(width: 3)

            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(cue.formattedElapsed)
                        .font(.caption.monospacedDigit().weight(isActive ? .semibold : .regular))
                        .foregroundColor(isActive ? .accentColor : .secondary)
                        .frame(minWidth: 42, alignment: .leading)

                    Text(cue.translatedText)
                        .font(.subheadline.weight(isActive ? .semibold : .regular))
                        .foregroundColor(.primary)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)

                    Spacer(minLength: 0)
                }

                if settings.showBilingualOverlay && !cue.originalText.isEmpty {
                    Text(cue.originalText)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .padding(.leading, 50)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isActive ? Color.accentColor.opacity(0.16) : Color.clear)
        )
        .padding(.horizontal, 6)
        .contentShape(Rectangle())

        if canSeek {
            Button {
                CueLagHaptics.selection()
                coordinator.seekToCue(cue)
            } label: {
                rowBody
            }
            .buttonStyle(.plain)
            .accessibilityHint("點擊跳轉至 \(cue.formattedElapsed)")
        } else {
            rowBody
        }
    }

    private func scrollToLatest(proxy: ScrollViewProxy) {
        let performScroll = {
            if !coordinator.livePreviewText.isEmpty {
                proxy.scrollTo("cuelag-live-tail", anchor: .bottom)
            } else if let lastID = coordinator.cues.last?.id {
                proxy.scrollTo(lastID, anchor: .bottom)
            }
        }
        if reduceMotion {
            performScroll()
        } else {
            withAnimation(.easeOut(duration: 0.2)) {
                performScroll()
            }
        }
    }
}

// MARK: - Native AVPlayerViewController (Full PiP + Fullscreen Subtitle Burn-In Delegate)

struct NativeAVPlayerView: UIViewControllerRepresentable {
    let player: AVPlayer
    var onBurnInStateChange: (Bool) -> Void = { _ in }

    func makeCoordinator() -> PlayerViewCoordinator {
        PlayerViewCoordinator(onBurnInStateChange: onBurnInStateChange)
    }

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.player = player
        controller.delegate = context.coordinator
        controller.showsPlaybackControls = true
        controller.allowsPictureInPicturePlayback = true
        controller.canStartPictureInPictureAutomaticallyFromInline = true
        controller.entersFullScreenWhenPlaybackBegins = false
        controller.exitsFullScreenWhenPlaybackEnds = false
        return controller
    }

    func updateUIViewController(_ uiViewController: AVPlayerViewController, context: Context) {
        context.coordinator.onBurnInStateChange = onBurnInStateChange
        if uiViewController.player !== player {
            uiViewController.player = player
        }
    }

    final class PlayerViewCoordinator: NSObject, AVPlayerViewControllerDelegate {
        var onBurnInStateChange: (Bool) -> Void
        private var isInPiP = false
        private var isInFullscreen = false

        init(onBurnInStateChange: @escaping (Bool) -> Void) {
            self.onBurnInStateChange = onBurnInStateChange
        }

        private func notify() {
            onBurnInStateChange(isInPiP || isInFullscreen)
        }

        func playerViewControllerWillStartPictureInPicture(_ playerViewController: AVPlayerViewController) {
            isInPiP = true
            notify()
        }

        func playerViewControllerDidStopPictureInPicture(_ playerViewController: AVPlayerViewController) {
            isInPiP = false
            notify()
        }

        func playerViewController(
            _ playerViewController: AVPlayerViewController,
            willBeginFullScreenPresentationWithAnimationCoordinator coordinator: UIViewControllerTransitionCoordinator
        ) {
            isInFullscreen = true
            notify()
        }

        func playerViewController(
            _ playerViewController: AVPlayerViewController,
            willEndFullScreenPresentationWithAnimationCoordinator coordinator: UIViewControllerTransitionCoordinator
        ) {
            coordinator.animate(alongsideTransition: nil) { [weak self] _ in
                self?.isInFullscreen = false
                self?.notify()
            }
        }
    }
}
