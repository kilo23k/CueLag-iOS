import SwiftUI
import UIKit

struct SettingsView: View {
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var coordinator: CueLagCoordinator

    @State private var revealAPIKey: Bool = false
    @State private var pastedKeyFeedback: Bool = false

    private var appVersionText: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.4.0"
        return "版本 \(version)"
    }

    var body: some View {
        NavigationStack {
            Form {
                geminiSection
                playbackAppearanceSection
                glossarySection
                diagnosticsAndAboutSection
            }
            .navigationTitle("設定")
        }
    }

    // MARK: - Section 1: Gemini Live API

    private var geminiSection: some View {
        Section {
            HStack(spacing: 8) {
                if revealAPIKey {
                    TextField("貼上 Gemini API Key (AIza...)", text: $settings.apiKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                } else {
                    SecureField("貼上 Gemini API Key (AIza...)", text: $settings.apiKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                }

                if settings.apiKey.isEmpty {
                    Button {
                        if let clip = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines),
                           !clip.isEmpty {
                            settings.apiKey = clip
                            CueLagHaptics.notification(.success)
                            pastedKeyFeedback = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                                pastedKeyFeedback = false
                            }
                        }
                    } label: {
                        Text(pastedKeyFeedback ? "已貼上" : "貼上")
                            .font(.subheadline.weight(.medium))
                            .frame(minHeight: 36)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("從剪貼簿貼上 API Key")
                }

                Button {
                    CueLagHaptics.selection()
                    revealAPIKey.toggle()
                } label: {
                    Image(systemName: revealAPIKey ? "eye.slash" : "eye")
                        .foregroundColor(.secondary)
                        .frame(width: 44, height: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(revealAPIKey ? "隱藏 API Key" : "顯示 API Key")
            }

            HStack(spacing: 8) {
                Image(systemName: settings.hasValidAPIKey ? "checkmark.shield.fill" : "exclamationmark.triangle.fill")
                    .foregroundColor(settings.hasValidAPIKey ? .green : .orange)
                Text(settings.hasValidAPIKey ? "API Key 已加密儲存在本機 Keychain" : "尚未設定 Gemini API Key")
                    .font(.footnote)
                    .foregroundColor(.secondary)
                Spacer()
                if !settings.hasValidAPIKey, let studioURL = URL(string: "https://aistudio.google.com/apikey") {
                    Link("取得 Key", destination: studioURL)
                        .font(.footnote.weight(.medium))
                }
            }

            Picker("翻譯模型", selection: $settings.modelPreset) {
                ForEach(GeminiModelPreset.allCases) { preset in
                    Text(preset.displayName).tag(preset.rawValue)
                }
            }

            if settings.modelPreset == GeminiModelPreset.custom.rawValue {
                TextField("自訂模型 ID（例如 gemini-4-live-translate）", text: $settings.customModelID)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
            }

            Picker("目標翻譯語言", selection: $settings.targetLanguageCode) {
                ForEach(TargetLanguage.allCases) { lang in
                    Text(lang.displayName).tag(lang.rawValue)
                }
            }

            Toggle("原音已是目標語言時仍輸出字幕", isOn: $settings.echoTargetLanguage)
        } header: {
            Text("Gemini Live 翻譯")
        } footer: {
            Text("推薦使用官方 gemini-4-live-translate（專攻即時口譯），由本機透過 WebSocket 直連 Google，不經過任何第三方伺服器。")
        }
    }

    // MARK: - Section 2: Separate Live/VOD Delays, Quality Lock & Subtitle Appearance

    private var playbackAppearanceSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("直播預設延遲緩衝")
                    Spacer()
                    Text("\(Int(settings.liveDelaySeconds)) 秒")
                        .foregroundColor(.accentColor)
                        .monospacedDigit()
                }
                Slider(value: $settings.liveDelaySeconds, in: 5...25, step: 1)
                    .tint(.accentColor)
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("一般影片預設延遲緩衝")
                    Spacer()
                    Text("\(Int(settings.vodDelaySeconds)) 秒")
                        .foregroundColor(.accentColor)
                        .monospacedDigit()
                }
                Slider(value: $settings.vodDelaySeconds, in: 5...25, step: 1)
                    .tint(.accentColor)
            }

            Picker("直播畫質偏好", selection: $settings.preferredStreamQuality) {
                ForEach(StreamQualityPreference.allCases) { quality in
                    Text(quality.displayName).tag(quality.rawValue)
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("字幕字體大小")
                    Spacer()
                    Text("\(Int(settings.subtitleFontSize)) pt")
                        .foregroundColor(.accentColor)
                        .monospacedDigit()
                }
                Slider(value: $settings.subtitleFontSize, in: 14...28, step: 1)
                    .tint(.accentColor)

                Text("預覽：謝謝大家今天來看直播！")
                    .font(.system(size: CGFloat(settings.subtitleFontSize), weight: .bold))
                    .foregroundColor(.primary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(Color(.tertiarySystemFill))
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            Toggle("顯示原文與譯文雙語字幕", isOn: $settings.showBilingualOverlay)
            Toggle("進入直播頁面自動開啟 CueLag", isOn: $settings.autoTakeoverLive)
        } header: {
            Text("延遲、畫質與字幕外觀")
        } footer: {
            Text("直播與一般影片會分開記住延遲秒數（在播放器內調整也會自動記憶）；建議直播設 8–12 秒、一般影片設 5–8 秒。")
        }
    }

    // MARK: - Section 3: Gender-Separated K-pop Glossary Packs

    private var glossarySection: some View {
        Section {
            GlossaryCategoryPickerView(settings: settings)
                .padding(.vertical, 4)

            TextEditor(text: $settings.glossaryText)
                .font(.footnote.monospaced())
                .frame(minHeight: 100)
                .accessibilityLabel("自訂詞庫內容")
        } header: {
            HStack {
                Text("K-pop 快捷詞庫包與自訂詞庫")
                Spacer()
                if !settings.selectedPresetIDs.isEmpty {
                    Text("已啟用 \(settings.selectedPresetIDs.count) 個")
                        .font(.caption)
                        .foregroundColor(.accentColor)
                }
            }
        } footer: {
            Text("勾選團體即可自動套用成員名與粉絲名（看直播時也能直接在播放器裡快速切換）；下方可補充額外專有名詞，一行一條。")
        }
    }

    // MARK: - Section 4: Shortcut Guide, Diagnostics & About

    private var diagnosticsAndAboutSection: some View {
        Section("快捷方式、診斷與關於") {
            NavigationLink {
                ShortcutGuideView()
            } label: {
                Label("從 YouTube／Weverse 分享直開教學", systemImage: "square.and.arrow.up.on.square")
            }

            NavigationLink {
                DiagnosticsLogView()
            } label: {
                HStack {
                    Label("執行診斷日誌", systemImage: "doc.text.magnifyingglass")
                    Spacer()
                    Text("\(coordinator.diagnosticLogs.count) 筆")
                        .font(.footnote.monospacedDigit())
                        .foregroundColor(.secondary)
                }
            }

            HStack {
                Label("CueLag for iOS", systemImage: "captions.bubble.fill")
                Spacer()
                Text(appVersionText)
                    .font(.footnote.monospacedDigit())
                    .foregroundColor(.secondary)
            }
        }
    }
}

// MARK: - Reusable Gender-Separated K-pop Glossary Grid (Shared by Settings & Player Sheet)

struct GlossaryCategoryPickerView: View {
    @ObservedObject var settings: AppSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(GlossaryCategory.allCases) { category in
                let items = GlossaryPresets.presets(in: category)
                if !items.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 6) {
                            Text(category.rawValue)
                                .font(.caption.weight(.semibold))
                                .foregroundColor(.secondary)
                            let activeInCat = items.filter { settings.selectedPresetIDs.contains($0.id) }.count
                            if activeInCat > 0 {
                                Text("\(activeInCat)")
                                    .font(.caption2.weight(.bold).monospacedDigit())
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1)
                                    .background(Color.accentColor.opacity(0.18))
                                    .foregroundColor(.accentColor)
                                    .clipShape(Capsule())
                            }
                        }

                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 118), spacing: 8)], spacing: 8) {
                            ForEach(items) { preset in
                                let selected = settings.selectedPresetIDs.contains(preset.id)
                                Button {
                                    CueLagHaptics.selection()
                                    settings.togglePreset(preset.id)
                                } label: {
                                    HStack(spacing: 6) {
                                        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                            .font(.footnote)
                                        Text(preset.name)
                                            .font(.footnote.weight(.medium))
                                            .lineLimit(1)
                                            .minimumScaleFactor(0.82)
                                    }
                                    .frame(maxWidth: .infinity, minHeight: 40)
                                    .padding(.horizontal, 10)
                                    .background(selected ? Color.accentColor.opacity(0.18) : Color(.tertiarySystemFill))
                                    .foregroundColor(selected ? .accentColor : .primary)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .stroke(selected ? Color.accentColor.opacity(0.6) : Color.clear, lineWidth: 1)
                                    )
                                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                }
                                .buttonStyle(.plain)
                                .accessibilityValue(selected ? "已選取" : "未選取")
                            }
                        }
                    }
                }
            }
        }
    }
}

// MARK: - iOS Share Sheet Shortcut Setup Guide

private struct ShortcutGuideView: View {
    @State private var copiedScheme: Bool = false

    var body: some View {
        List {
            Section {
                Text("除了複製網址切回 CueLag 點頂部「貼上」條以外，你也可以花 30 秒在蘋果內建的「捷徑」App 加一顆按鈕，以後在原生 YouTube 或 Weverse App 按「分享 → 用 CueLag 開啟」就會直接跳過來播放！")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .padding(.vertical, 4)
            }

            Section("3 步驟設定蘋果「捷徑」") {
                stepRow(number: "1", title: "新增捷徑並打開分享選單", detail: "打開 iPhone 內建「捷徑」App → 右上角「+」→ 點底部「i」→ 開啟「在分享表單中顯示」，輸入類型選「URL」。")
                stepRow(number: "2", title: "加上「編碼 URL」與「打開 URL」", detail: "依序加入動作：①「URL 編碼」（輸入選「捷徑輸入」）→ ②「打開 URL」，網址欄填入下方前綴並緊接插入剛才的「編碼後的 URL」。")
                stepRow(number: "3", title: "命名為「用 CueLag 開啟」", detail: "完成後，在 YouTube 或 Weverse 點「分享」往下滑就能一鍵直開 CueLag！")
            }

            Section("URL 前綴（點擊複製）") {
                HStack {
                    Text("cuelag://open?url=")
                        .font(.footnote.monospaced())
                        .textSelection(.enabled)
                    Spacer()
                    Button {
                        UIPasteboard.general.string = "cuelag://open?url="
                        CueLagHaptics.notification(.success)
                        copiedScheme = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
                            copiedScheme = false
                        }
                    } label: {
                        Label(copiedScheme ? "已複製" : "複製", systemImage: copiedScheme ? "checkmark" : "doc.on.doc")
                            .font(.footnote.weight(.semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }

                if let shortcutsURL = URL(string: "shortcuts://") {
                    Link(destination: shortcutsURL) {
                        Label("直接打開蘋果「捷徑」App", systemImage: "arrow.up.forward.app")
                    }
                }
            }
        }
        .navigationTitle("分享直開捷徑教學")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func stepRow(number: String, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(number)
                .font(.caption.weight(.bold).monospacedDigit())
                .foregroundColor(.white)
                .frame(width: 24, height: 24)
                .background(Circle().fill(Color.accentColor))
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text(detail)
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }
        }
        .padding(.vertical, 4)
    }
}

// MARK: - Dedicated Diagnostics Sub-Screen

private struct DiagnosticsLogView: View {
    @EnvironmentObject var coordinator: CueLagCoordinator
    @State private var copiedLogs: Bool = false

    var body: some View {
        Group {
            if coordinator.diagnosticLogs.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "doc.text")
                        .font(.largeTitle)
                        .foregroundColor(.secondary)
                    Text("尚無診斷紀錄")
                        .font(.headline)
                    Text("啟動任一次直播或影片翻譯後，連線與緩衝事件會記錄在此。")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(.systemGroupedBackground))
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(coordinator.diagnosticLogs.enumerated()), id: \.offset) { _, line in
                            Text(line)
                                .font(.caption.monospaced())
                                .foregroundColor(.primary)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(14)
                }
                .background(Color(.systemGroupedBackground))
            }
        }
        .navigationTitle("診斷日誌")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                if !coordinator.diagnosticLogs.isEmpty {
                    Button {
                        UIPasteboard.general.string = coordinator.diagnosticLogs.joined(separator: "\n")
                        CueLagHaptics.notification(.success)
                        copiedLogs = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
                            copiedLogs = false
                        }
                    } label: {
                        Label(copiedLogs ? "已複製" : "複製", systemImage: copiedLogs ? "checkmark" : "doc.on.doc")
                    }

                    Button(role: .destructive) {
                        CueLagHaptics.impact(.light)
                        coordinator.clearDiagnosticLogs()
                    } label: {
                        Label("清除", systemImage: "trash")
                    }
                }
            }
        }
    }
}
