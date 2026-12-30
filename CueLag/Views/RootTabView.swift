import SwiftUI
import UIKit

struct RootTabView: View {
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var coordinator: CueLagCoordinator
    @State private var selectedTab: Int = 0

    var body: some View {
        ZStack(alignment: .bottom) {
            TabView(selection: $selectedTab) {
                YouTubeBrowserView(onOpenSettings: { selectedTab = 2 })
                    .tabItem {
                        Label("YouTube 直播", systemImage: "play.tv.fill")
                    }
                    .tag(0)

                TranscriptArchiveView()
                    .tabItem {
                        Label("字幕紀錄", systemImage: "text.bubble.fill")
                    }
                    .tag(1)

                SettingsView()
                    .tabItem {
                        Label("設定", systemImage: "gearshape.fill")
                    }
                    .tag(2)
            }
            .tint(Color.accentColor)

            // Floating resume bar if a live session is running in background/PiP while user checks other tabs
            if coordinator.state != .idle && !coordinator.isShowingPlayer {
                Button {
                    coordinator.isShowingPlayer = true
                } label: {
                    HStack(spacing: 10) {
                        Circle()
                            .fill(coordinator.geminiConnected ? Color.green : Color.orange)
                            .frame(width: 9, height: 9)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(coordinator.currentSource?.title ?? "CueLag 進行中")
                                .font(.caption.weight(.semibold))
                                .lineLimit(1)
                            Text(coordinator.activeTranslatedText.isEmpty ? "點擊返回延遲字幕播放器" : coordinator.activeTranslatedText)
                                .font(.caption2)
                                .foregroundColor(.white.opacity(0.8))
                                .lineLimit(1)
                        }
                        Spacer()
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.caption.weight(.bold))
                    }
                    .foregroundColor(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(Color.accentColor.opacity(0.92))
                            .shadow(color: .black.opacity(0.35), radius: 8, y: 4)
                    )
                    .padding(.horizontal, 16)
                    .padding(.bottom, 58)
                }
            }
        }
        .fullScreenCover(isPresented: $coordinator.isShowingPlayer) {
            CueLagPlayerView()
                .environmentObject(settings)
                .environmentObject(coordinator)
        }
    }
}

struct TranscriptArchiveView: View {
    @EnvironmentObject var coordinator: CueLagCoordinator
    @EnvironmentObject var settings: AppSettings
    @State private var searchText: String = ""
    @State private var copiedBanner: Bool = false

    private var filteredCues: [SubtitleCue] {
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return coordinator.cues }
        return coordinator.cues.filter {
            $0.translatedText.localizedCaseInsensitiveContains(trimmed) ||
            $0.originalText.localizedCaseInsensitiveContains(trimmed)
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if coordinator.cues.isEmpty {
                    VStack(spacing: 14) {
                        Image(systemName: "captions.bubble")
                            .font(.system(size: 46))
                            .foregroundColor(.secondary)
                        Text("尚無翻譯紀錄")
                            .font(.headline)
                        Text("在「YouTube 直播」開啟任意直播並啟動 CueLag 後，所有帶時間戳記的翻譯字幕都會自動保留在這裡。")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 32)
                    }
                } else {
                    List(filteredCues) { cue in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(cue.formattedElapsed)
                                    .font(.caption.monospacedDigit())
                                    .foregroundColor(.accentColor)
                                Spacer()
                            }
                            Text(cue.translatedText)
                                .font(.body)
                                .foregroundColor(.primary)
                            if settings.showBilingualOverlay && !cue.originalText.isEmpty {
                                Text(cue.originalText)
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    .listStyle(.plain)
                    .searchable(text: $searchText, prompt: "搜尋字幕內容")
                }
            }
            .navigationTitle("字幕紀錄")
            .toolbar {
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    if !coordinator.cues.isEmpty {
                        Button {
                            let text = coordinator.subtitleStore.exportTXT(includeOriginal: settings.showBilingualOverlay)
                            UIPasteboard.general.string = text
                            copiedBanner = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
                                copiedBanner = false
                            }
                        } label: {
                            Label(copiedBanner ? "已複製" : "複製 TXT", systemImage: copiedBanner ? "checkmark" : "doc.on.doc")
                        }

                        ShareLink(
                            item: coordinator.subtitleStore.exportSRT(includeOriginal: settings.showBilingualOverlay),
                            subject: Text(coordinator.currentSource?.title ?? "CueLag 字幕"),
                            message: Text("CueLag 匯出 SRT 字幕檔")
                        ) {
                            Label("匯出 SRT", systemImage: "square.and.arrow.up")
                        }
                    }
                }
            }
        }
    }
}
