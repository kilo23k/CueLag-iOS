import SwiftUI
import UIKit

/// Native iOS 26 CueLag Home Screen:
/// 1. Quick-launch URL bar + zero-popup native PasteButton
/// 2. Platform entry cards (YouTube & Weverse Live)
/// 3. Continue Watching recent history with saved timestamps
/// 4. Current translation status strip (with quick K-pop glossary switcher)
struct HomeView: View {
    @EnvironmentObject var settings: AppSettings
    let coordinator: CueLagCoordinator
    @ObservedObject var recentStore: RecentWatchStore

    var onOpenBrowserURL: (String) -> Void
    var onOpenSettings: () -> Void

    @State private var quickURLInput: String = ""
    @State private var showGlossarySheet: Bool = false

    private var activeGlossarySummary: String {
        let names = GlossaryPresets.all
            .filter { settings.selectedPresetIDs.contains($0.id) }
            .map(\.name)
        if names.isEmpty {
            return "尚未啟用預設詞庫包"
        }
        return names.joined(separator: " · ")
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    quickLaunchSection
                    platformsSection
                    recentWatchSection
                    translationStatusSection
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 28)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("CueLag")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        CueLagHaptics.impact(.light)
                        onOpenSettings()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: settings.hasValidAPIKey ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                .font(.caption.weight(.semibold))
                            Text(settings.hasValidAPIKey ? "翻譯就緒" : "設定 Key")
                                .font(.caption.weight(.semibold))
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(
                            Capsule()
                                .fill(settings.hasValidAPIKey ? Color.green.opacity(0.16) : Color.orange.opacity(0.18))
                        )
                        .foregroundColor(settings.hasValidAPIKey ? .green : .orange)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(settings.hasValidAPIKey ? "Gemini 翻譯已就緒，點此前往設定" : "尚未設定 Gemini API Key，點此前往設定")
                }
            }
            .sheet(isPresented: $showGlossarySheet) {
                homeGlossarySheet
            }
        }
    }

    // MARK: - Section 1: Quick-Launch URL Bar + Zero-Popup Native PasteButton

    private var quickLaunchSection: some View {
        HStack(spacing: 8) {
            Image(systemName: "link")
                .font(.subheadline)
                .foregroundColor(.secondary)
                .accessibilityHidden(true)

            TextField("貼上 YouTube / Weverse 網址…", text: $quickURLInput)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled(true)
                .keyboardType(.URL)
                .submitLabel(.go)
                .font(.subheadline)
                .onSubmit {
                    launchQuickURL(quickURLInput)
                }

            if !quickURLInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Button {
                    CueLagHaptics.impact(.medium)
                    launchQuickURL(quickURLInput)
                } label: {
                    Text("開啟")
                        .font(.footnote.weight(.semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 34)
                        .background(Capsule().fill(Color.accentColor))
                }
                .buttonStyle(.plain)
            } else {
                PasteButton(payloadType: String.self) { strings in
                    if let raw = strings.first?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
                        CueLagHaptics.impact(.medium)
                        launchQuickURL(raw)
                    }
                }
                .buttonBorderShape(.capsule)
                .controlSize(.small)
                .tint(.accentColor)
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .padding(.vertical, 8)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Color(.separator).opacity(0.35), lineWidth: 0.5)
        )
    }

    // MARK: - Section 2: Platform Entry Cards (YouTube & Weverse)

    private var platformsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("開始觀看")
                .font(.footnote.weight(.semibold))
                .foregroundColor(.secondary)
                .padding(.horizontal, 4)

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                platformCard(
                    title: "YouTube",
                    subtitle: "直播與一般影片",
                    systemImage: "play.rectangle.fill",
                    tint: .red
                ) {
                    CueLagHaptics.impact(.light)
                    onOpenBrowserURL("https://m.youtube.com")
                }

                platformCard(
                    title: "Weverse",
                    subtitle: "公開與會員直播",
                    systemImage: "dot.radiowaves.left.and.right",
                    tint: .teal
                ) {
                    CueLagHaptics.impact(.light)
                    onOpenBrowserURL("https://weverse.io")
                }
            }
        }
    }

    private func platformCard(
        title: String,
        subtitle: String,
        systemImage: String,
        tint: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    ZStack {
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(tint.opacity(0.16))
                            .frame(width: 38, height: 38)
                        Image(systemName: systemImage)
                            .font(.body.weight(.semibold))
                            .foregroundColor(tint)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundColor(.secondary)
                        .accessibilityHidden(true)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.headline)
                        .foregroundColor(.primary)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, minHeight: 108, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground))
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .stroke(Color(.separator).opacity(0.3), lineWidth: 0.5)
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title)，\(subtitle)")
    }

    // MARK: - Section 3: Continue Watching (Recent Playback History)

    private var recentWatchSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("繼續觀看")
                    .font(.footnote.weight(.semibold))
                    .foregroundColor(.secondary)
                Spacer()
                if !recentStore.items.isEmpty {
                    Button("清除") {
                        CueLagHaptics.impact(.light)
                        recentStore.clearAll()
                    }
                    .font(.footnote.weight(.medium))
                    .foregroundColor(.accentColor)
                }
            }
            .padding(.horizontal, 4)

            if recentStore.items.isEmpty {
                HStack(spacing: 12) {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.title3)
                        .foregroundColor(.secondary)
                    Text("看過的 YouTube 影片或 Weverse 直播會自動記在這裡，方便下次從上次進度繼續看。")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(.secondarySystemGroupedBackground))
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .stroke(Color(.separator).opacity(0.3), lineWidth: 0.5)
                )
            } else {
                VStack(spacing: 0) {
                    let displayItems = Array(recentStore.items.prefix(5))
                    ForEach(Array(displayItems.enumerated()), id: \.element.id) { idx, item in
                        recentRow(item)
                        if idx < displayItems.count - 1 {
                            Divider()
                                .padding(.leading, 68)
                        }
                    }
                }
                .background(Color(.secondarySystemGroupedBackground))
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .stroke(Color(.separator).opacity(0.3), lineWidth: 0.5)
                )
            }
        }
    }

    private func recentRow(_ item: RecentWatchItem) -> some View {
        let accent: Color = item.platform == "Weverse" ? .teal : (item.platform == "YouTube" ? .red : .accentColor)

        return Button {
            CueLagHaptics.impact(.medium)
            coordinator.openRecentItem(item, settings: settings)
        } label: {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(accent.opacity(0.16))
                        .frame(width: 44, height: 44)
                    Image(systemName: item.isLive ? "dot.radiowaves.left.and.right" : "play.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(accent)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.primary)
                        .lineLimit(1)

                    HStack(spacing: 6) {
                        Text(item.platform)
                            .fontWeight(.medium)
                            .foregroundColor(accent)
                        Text("·")
                        Text(item.formattedPosition)
                            .monospacedDigit()
                        Text("·")
                        Text(item.formattedDateLabel)
                    }
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                }

                Spacer(minLength: 4)

                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.secondary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(role: .destructive) {
                CueLagHaptics.impact(.light)
                recentStore.remove(id: item.id)
            } label: {
                Label("從最近觀看移除", systemImage: "trash")
            }
        }
    }

    // MARK: - Section 4: Current Translation Config Strip

    private var translationStatusSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("目前翻譯配置")
                .font(.footnote.weight(.semibold))
                .foregroundColor(.secondary)
                .padding(.horizontal, 4)

            VStack(spacing: 0) {
                Button {
                    CueLagHaptics.selection()
                    showGlossarySheet = true
                } label: {
                    HStack(spacing: 12) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(Color.accentColor.opacity(0.16))
                                .frame(width: 36, height: 36)
                            Image(systemName: "text.book.closed.fill")
                                .font(.subheadline)
                                .foregroundColor(.accentColor)
                        }

                        VStack(alignment: .leading, spacing: 2) {
                            Text("啟用詞庫包")
                                .font(.subheadline.weight(.medium))
                                .foregroundColor(.primary)
                            Text(activeGlossarySummary)
                                .font(.caption)
                                .foregroundColor(.accentColor)
                                .lineLimit(1)
                        }

                        Spacer(minLength: 4)

                        Text("切換")
                            .font(.caption.weight(.semibold))
                            .foregroundColor(.primary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Capsule().fill(Color(.tertiarySystemFill)))
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Divider()
                    .padding(.leading, 62)

                Button {
                    CueLagHaptics.impact(.light)
                    onOpenSettings()
                } label: {
                    HStack {
                        Text("直播 \(Int(settings.liveDelaySeconds))s · 影片 \(Int(settings.vodDelaySeconds))s")
                        Spacer()
                        Text(settings.streamQuality.shortName)
                        Text("·")
                        Text(settings.targetLanguage.displayName)
                    }
                    .font(.caption.monospacedDigit())
                    .foregroundColor(.secondary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("目前延遲與畫質設定，點此開啟設定頁")
            }
            .background(Color(.secondarySystemGroupedBackground))
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .stroke(Color(.separator).opacity(0.3), lineWidth: 0.5)
            )
        }
    }

    // MARK: - Quick Glossary Sheet

    private var homeGlossarySheet: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("勾選接下來要看的團體詞庫，啟動直播或影片時會自動套用成員與粉絲名。")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                    GlossaryCategoryPickerView(settings: settings)
                }
                .padding(16)
            }
            .navigationTitle("快速切換詞庫包")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        CueLagHaptics.notification(.success)
                        showGlossarySheet = false
                    }
                    .fontWeight(.semibold)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    // MARK: - Quick Launch Routing

    private func launchQuickURL(_ rawText: String) {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        quickURLInput = ""

        let lower = trimmed.lowercased()
        let isYouTube = StreamSource.extractYouTubeVideoID(from: trimmed) != nil
        let isDirectMedia = lower.contains(".m3u8") || lower.contains("/api/manifest/hls_") || lower.contains(".mp4")

        if (isYouTube || isDirectMedia) && settings.hasValidAPIKey {
            coordinator.startFromURLInput(
                rawText: trimmed,
                cookiesHeader: nil,
                userAgent: YouTubeWebController.mobileSafariUserAgent,
                settings: settings
            )
        } else {
            onOpenBrowserURL(trimmed)
        }
    }
}
