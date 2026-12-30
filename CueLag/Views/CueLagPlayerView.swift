import AVFoundation
import AVKit
import SwiftUI
import UIKit

struct CueLagPlayerView: View {
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var coordinator: CueLagCoordinator

    @State private var showTranscriptPanel: Bool = true
    @State private var showDelayControls: Bool = false

    var body: some View {
        VStack(spacing: 0) {
            topStatusBar
            videoStage
            bilingualSubtitlePanel
            controlBar

            if showDelayControls {
                delayTuningPanel
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }

            if showTranscriptPanel {
                liveTranscriptList
            } else {
                Spacer(minLength: 0)
            }
        }
        .background(Color.black.ignoresSafeArea())
        .animation(.easeInOut(duration: 0.2), value: showDelayControls)
    }

    // MARK: - Top Bar

    private var topStatusBar: some View {
        HStack(spacing: 10) {
            Button {
                coordinator.stopSession(dismissPlayer: true)
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "xmark.circle.fill")
                    Text("結束")
                }
                .font(.subheadline.weight(.semibold))
                .foregroundColor(.white.opacity(0.9))
            }

            Spacer()

            VStack(spacing: 2) {
                Text(coordinator.currentSource?.title ?? "CueLag 延遲字幕")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.white)
                    .lineLimit(1)

                HStack(spacing: 8) {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(coordinator.geminiConnected ? Color.green : Color.orange)
                            .frame(width: 7, height: 7)
                        Text(coordinator.geminiConnected ? "Gemini 翻譯中" : "連線中")
                    }
                    Text("•")
                    Text("延遲 \(Int(settings.delaySeconds))s")
                    Text("•")
                    Text("已譯 \(coordinator.cues.count) 句")
                }
                .font(.caption2)
                .foregroundColor(.white.opacity(0.72))
            }

            Spacer()

            Button {
                // Keep playing (PiP / background) while returning to browser/tabs
                coordinator.isShowingPlayer = false
            } label: {
                Image(systemName: "chevron.down.circle.fill")
                    .font(.title3)
                    .foregroundColor(.white.opacity(0.85))
            }
            .accessibilityLabel("縮小播放器")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color(white: 0.08))
    }

    // MARK: - Video Stage

    private var videoStage: some View {
        ZStack {
            if let player = coordinator.player, coordinator.state == .playing {
                NativeAVPlayerView(player: player) { burnInActive in
                    coordinator.setPiPOrFullscreenActive(burnInActive)
                }
            } else {
                Rectangle()
                    .fill(Color(red: 0.07, green: 0.08, blue: 0.13))
            }

            switch coordinator.state {
            case .connecting(let msg):
                VStack(spacing: 12) {
                    ProgressView()
                        .tint(.accentColor)
                        .scaleEffect(1.2)
                    Text(msg)
                        .font(.subheadline)
                        .foregroundColor(.white.opacity(0.9))
                }
                .padding()

            case .buffering(let elapsed, let target):
                VStack(spacing: 12) {
                    ProgressView(value: min(elapsed, target), total: max(1, target))
                        .tint(.accentColor)
                        .frame(maxWidth: 240)

                    Text("正在建立 CueLag 延遲緩衝  \(String(format: "%.1f", min(elapsed, target))) / \(Int(target)) 秒")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.white)

                    Text("Gemini 已在超前軌即時翻譯，緩衝滿立即同步開播")
                        .font(.caption)
                        .foregroundColor(.white.opacity(0.7))

                    if !coordinator.livePreviewText.isEmpty {
                        Text("超前譯文：\(coordinator.livePreviewText)")
                            .font(.caption)
                            .foregroundColor(.accentColor)
                            .lineLimit(2)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 6)
                            .background(Color.white.opacity(0.08))
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                    }
                }
                .padding(18)

            case .error(let errMsg):
                VStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.largeTitle)
                        .foregroundColor(.orange)
                    Text(errMsg)
                        .font(.subheadline)
                        .foregroundColor(.white)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 20)
                    Button("返回瀏覽器") {
                        coordinator.stopSession(dismissPlayer: true)
                    }
                    .buttonStyle(.borderedProminent)
                }
                .padding()

            case .idle, .playing:
                EmptyView()
            }
        }
        .aspectRatio(16.0 / 9.0, contentMode: .fit)
        .frame(maxWidth: .infinity)
        .background(Color.black)
    }

    // MARK: - In-App Custom Bilingual Subtitle Box

    private var bilingualSubtitlePanel: some View {
        VStack(spacing: 5) {
            if !coordinator.activeTranslatedText.isEmpty {
                Text(coordinator.activeTranslatedText)
                    .font(.system(size: settings.subtitleFontSize, weight: .bold))
                    .foregroundColor(.white)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)

                if settings.showBilingualOverlay && !coordinator.activeOriginalText.isEmpty {
                    Text(coordinator.activeOriginalText)
                        .font(.system(size: max(12, settings.subtitleFontSize - 4), weight: .regular))
                        .foregroundColor(.white.opacity(0.72))
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Text(coordinator.state == .playing && coordinator.cues.isEmpty ? "等待語音翻譯同步中…" : " ")
                    .font(.caption)
                    .foregroundColor(.white.opacity(0.45))
            }
        }
        .frame(maxWidth: .infinity, minHeight: 68)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color(red: 0.08, green: 0.09, blue: 0.14))
    }

    // MARK: - Quick Controls

    private var controlBar: some View {
        HStack(spacing: 12) {
            Button {
                showDelayControls.toggle()
            } label: {
                Label("延遲 \(Int(settings.delaySeconds))s", systemImage: "clock.arrow.circlepath")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(showDelayControls ? Color.accentColor : Color.white.opacity(0.12))
                    .foregroundColor(.white)
                    .clipShape(Capsule())
            }

            Button {
                settings.showBilingualOverlay.toggle()
            } label: {
                Label("雙語", systemImage: "character.bubble")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(settings.showBilingualOverlay ? Color.accentColor : Color.white.opacity(0.12))
                    .foregroundColor(.white)
                    .clipShape(Capsule())
            }

            Button {
                showTranscriptPanel.toggle()
            } label: {
                Label("逐字稿", systemImage: "list.bullet.rectangle")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(showTranscriptPanel ? Color.accentColor : Color.white.opacity(0.12))
                    .foregroundColor(.white)
                    .clipShape(Capsule())
            }

            Spacer()

            if !coordinator.cues.isEmpty {
                ShareLink(
                    item: coordinator.subtitleStore.exportTXT(includeOriginal: settings.showBilingualOverlay),
                    subject: Text(coordinator.currentSource?.title ?? "CueLag 逐字稿")
                ) {
                    Image(systemName: "square.and.arrow.up")
                        .font(.subheadline)
                        .foregroundColor(.white.opacity(0.85))
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color(white: 0.1))
    }

    // MARK: - Delay & Lip-Sync Fine-Tune Drawer

    private var delayTuningPanel: some View {
        VStack(spacing: 10) {
            HStack {
                Text("影音延遲緩衝：\(Int(settings.delaySeconds)) 秒")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.white)
                Spacer()
                Button("立即重對齊") {
                    coordinator.updateDelay(settings.delaySeconds)
                    coordinator.resyncPlayerToCurrentDelay()
                }
                .font(.caption.weight(.bold))
                .buttonStyle(.borderedProminent)
                .controlSize(.mini)
            }

            Slider(value: $settings.delaySeconds, in: 5...25, step: 1)
                .tint(.accentColor)
                .onChange(of: settings.delaySeconds) { newVal in
                    coordinator.updateDelay(newVal)
                }

            HStack {
                Text("字幕微調：\(String(format: "%+.1f", settings.subtitleOffsetSeconds)) 秒")
                    .font(.caption)
                    .foregroundColor(.white.opacity(0.85))
                Spacer()
                Stepper("", value: $settings.subtitleOffsetSeconds, in: -4.0...4.0, step: 0.5)
                    .labelsHidden()
                    .onChange(of: settings.subtitleOffsetSeconds) { newOffset in
                        coordinator.updateSubtitleOffset(newOffset)
                    }
            }

            Text("提示：點播放器右上角子母畫面按鈕，或直接上滑回主畫面，系統 PiP 會自動顯示原生同步字幕。")
                .font(.caption2)
                .foregroundColor(.white.opacity(0.55))
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color(white: 0.13))
    }

    // MARK: - Live Transcript Feed

    private var liveTranscriptList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if !coordinator.livePreviewText.isEmpty {
                        HStack(alignment: .top, spacing: 8) {
                            Text("超前")
                                .font(.caption2.weight(.bold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.accentColor.opacity(0.28))
                                .foregroundColor(.accentColor)
                                .clipShape(Capsule())

                            Text(coordinator.livePreviewText)
                                .font(.caption)
                                .foregroundColor(.white.opacity(0.68))
                        }
                        .padding(.horizontal, 14)
                        .padding(.top, 8)
                    }

                    ForEach(coordinator.cues) { cue in
                        let isActive = coordinator.activeCueID == cue.id
                        let canSeek = (coordinator.currentSource?.isLive == false)
                        Button {
                            if canSeek {
                                coordinator.seekToCue(cue)
                            }
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(alignment: .firstTextBaseline, spacing: 8) {
                                    Text(cue.formattedElapsed)
                                        .font(.caption2.monospacedDigit())
                                        .foregroundColor(isActive ? .yellow : .accentColor)
                                    Text(cue.translatedText)
                                        .font(.subheadline.weight(isActive ? .semibold : .regular))
                                        .foregroundColor(isActive ? .yellow : .white)
                                        .multilineTextAlignment(.leading)
                                    Spacer(minLength: 0)
                                }
                                if settings.showBilingualOverlay && !cue.originalText.isEmpty {
                                    Text(cue.originalText)
                                        .font(.caption2)
                                        .foregroundColor(.white.opacity(0.55))
                                        .padding(.leading, 44)
                                        .multilineTextAlignment(.leading)
                                }
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 4)
                            .background(isActive ? Color.accentColor.opacity(0.18) : Color.clear)
                        }
                        .buttonStyle(.plain)
                        .id(cue.id)
                    }
                }
                .padding(.bottom, 20)
            }
            .background(Color(white: 0.06))
            .onChange(of: coordinator.cues.count) { _ in
                if let lastID = coordinator.cues.last?.id {
                    withAnimation {
                        proxy.scrollTo(lastID, anchor: .bottom)
                    }
                }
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
