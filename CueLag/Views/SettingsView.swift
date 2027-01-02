import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct SettingsView: View {
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var coordinator: CueLagCoordinator
    @EnvironmentObject var updateChecker: AppUpdateChecker

    @State private var revealAPIKey: Bool = false
    @State private var pastedKeyFeedback: Bool = false
    @State private var showGlossaryBuilder: Bool = false
    @State private var editingCustomPack: CustomGlossaryPack?
    @State private var showJSONImportSheet: Bool = false
    @State private var showJSONExporter: Bool = false
    @State private var exportDocument = GlossaryJSONDocument(text: "[]")
    @State private var glossaryFeedbackText: String?
    @State private var showWhatsNewSheet: Bool = false
    @State private var showUpdateSheet: Bool = false

    private var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.6.0"
    }

    private var appVersionText: String {
        "版本 \(appVersion)"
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
            .sheet(isPresented: $showGlossaryBuilder, onDismiss: { editingCustomPack = nil }) {
                CustomGlossaryBuilderSheet(settings: settings, editingPack: editingCustomPack) { pack in
                    showFeedback("已儲存並啟用「\(pack.name)」")
                    coordinator.reloadGeminiWithUpdatedGlossary(settings: settings, reason: "更新自訂詞庫：\(pack.name)")
                }
            }
            .sheet(isPresented: $showJSONImportSheet) {
                GlossaryJSONImportSheet(settings: settings) { imported in
                    showFeedback("已匯入 \(imported.count) 組詞庫並自動啟用")
                    coordinator.reloadGeminiWithUpdatedGlossary(settings: settings, reason: "匯入詞庫 JSON")
                }
            }
            .sheet(isPresented: $showWhatsNewSheet) {
                WhatsNewSheetView(version: appVersion, showDismissForever: false, onDismissForever: nil)
            }
            .sheet(isPresented: $showUpdateSheet) {
                if let update = updateChecker.availableUpdate {
                    AppUpdateSheetView(
                        currentVersion: appVersion,
                        release: update,
                        onSkipVersion: {
                            settings.skippedUpdateVersion = update.version
                        }
                    )
                }
            }
            .fileExporter(
                isPresented: $showJSONExporter,
                document: exportDocument,
                contentType: .json,
                defaultFilename: "cuelag-glossaries"
            ) { result in
                if case .success = result {
                    CueLagHaptics.notification(.success)
                    showFeedback("已匯出 .json 詞庫檔")
                }
            }
        }
    }

    private func showFeedback(_ message: String) {
        glossaryFeedbackText = message
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.4) {
            if glossaryFeedbackText == message {
                glossaryFeedbackText = nil
            }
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
            .onChange(of: settings.modelPreset) { _ in
                coordinator.reloadGeminiWithUpdatedGlossary(settings: settings, reason: "切換翻譯模型")
            }

            if settings.modelPreset == GeminiModelPreset.custom.rawValue {
                TextField("自訂模型 ID（例如 gemini-4-live-translate）", text: $settings.customModelID)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
                    .onSubmit {
                        coordinator.reloadGeminiWithUpdatedGlossary(settings: settings, reason: "更新自訂模型 ID")
                    }
            }

            Picker("目標翻譯語言", selection: $settings.targetLanguageCode) {
                ForEach(TargetLanguage.allCases) { lang in
                    Text(lang.displayName).tag(lang.rawValue)
                }
            }
            .onChange(of: settings.targetLanguageCode) { _ in
                coordinator.reloadGeminiWithUpdatedGlossary(settings: settings, reason: "切換目標語言")
            }

            Toggle("原音已是目標語言時仍輸出字幕", isOn: $settings.echoTargetLanguage)
                .onChange(of: settings.echoTargetLanguage) { _ in
                    coordinator.reloadGeminiWithUpdatedGlossary(settings: settings, reason: "切換原音回顯")
                }
        } header: {
            Text("Gemini Live 翻譯")
        } footer: {
            Text("推薦使用官方 gemini-4-live-translate（57 分鐘長連線＋雙連線無縫交接），由本機透過 WebSocket 直連 Google，不經過任何第三方伺服器。")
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

    // MARK: - Section 3: 37 Rich Glossary Packs, Stream Note, AI/Wiki Generator & JSON Import/Export

    private var glossarySection: some View {
        Section {
            StreamNoteInputRow(note: $settings.streamNote) {
                coordinator.reloadGeminiWithUpdatedGlossary(settings: settings, reason: "更新本場直播備註")
            }
            .padding(.vertical, 2)

            GlossaryCategoryPickerView(
                settings: settings,
                collapsedCategoriesByDefault: [.general, .girlGroups, .boyGroups],
                onEditCustomPack: { pack in
                    editingCustomPack = pack
                    showGlossaryBuilder = true
                },
                onCreateCustomPack: {
                    editingCustomPack = nil
                    showGlossaryBuilder = true
                }
            )
            .padding(.vertical, 4)

            HStack(spacing: 8) {
                Button {
                    CueLagHaptics.impact(.light)
                    editingCustomPack = nil
                    showGlossaryBuilder = true
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "sparkles")
                            .font(.footnote.weight(.semibold))
                        Text("AI／Wiki 新增")
                            .font(.footnote.weight(.semibold))
                            .lineLimit(1)
                    }
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity, minHeight: 36)
                    .padding(.horizontal, 10)
                    .background(Capsule().fill(Color.accentColor))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)

                Button {
                    CueLagHaptics.impact(.light)
                    showJSONImportSheet = true
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "square.and.arrow.down")
                            .font(.footnote.weight(.medium))
                        Text("匯入 JSON")
                            .font(.footnote.weight(.semibold))
                            .lineLimit(1)
                    }
                    .foregroundColor(.accentColor)
                    .frame(minHeight: 36)
                    .padding(.horizontal, 12)
                    .background(Capsule().fill(Color.accentColor.opacity(0.16)))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)

                if !settings.customGlossaryPacks.isEmpty {
                    Menu {
                        Button {
                            exportDocument = GlossaryJSONDocument(
                                text: GlossaryManager.exportPacksJSON(settings.customGlossaryPacks)
                            )
                            showJSONExporter = true
                        } label: {
                            Label("儲存為 .json 檔案", systemImage: "folder")
                        }

                        Button {
                            UIPasteboard.general.string = GlossaryManager.exportPacksJSON(settings.customGlossaryPacks)
                            CueLagHaptics.notification(.success)
                            showFeedback("已複製 \(settings.customGlossaryPacks.count) 組詞庫 JSON")
                        } label: {
                            Label("複製全部 JSON", systemImage: "doc.on.doc")
                        }

                        ShareLink(
                            item: GlossaryManager.exportPacksJSON(settings.customGlossaryPacks),
                            subject: Text("CueLag 我的詞庫 JSON")
                        ) {
                            Label("分享 JSON 文字", systemImage: "square.and.arrow.up")
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "square.and.arrow.up")
                                .font(.footnote.weight(.medium))
                            Text("匯出")
                                .font(.footnote.weight(.semibold))
                                .lineLimit(1)
                        }
                        .foregroundColor(.accentColor)
                        .frame(minHeight: 36)
                        .padding(.horizontal, 12)
                        .background(Capsule().fill(Color.accentColor.opacity(0.16)))
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 4)

            if let feedback = glossaryFeedbackText {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.caption)
                    Text(feedback)
                        .font(.caption.weight(.medium))
                }
                .foregroundColor(.green)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("額外單行自訂詞彙（一行一條：原文 = 譯名）")
                    .font(.caption)
                    .foregroundColor(.secondary)

                TextEditor(text: $settings.glossaryText)
                    .font(.footnote.monospaced())
                    .frame(minHeight: 88)
                    .accessibilityLabel("額外自訂詞彙內容")
            }
            .padding(.vertical, 2)
        } header: {
            HStack {
                Text("詞庫包（37 組＋我的詞庫）與本場備註")
                Spacer()
                if !settings.selectedPresetIDs.isEmpty {
                    Text("已啟用 \(settings.selectedPresetIDs.count) 個")
                        .font(.caption)
                        .foregroundColor(.accentColor)
                }
            }
        } footer: {
            Text("支援搜尋團體／成員／粉絲名、AI／Wikipedia 自動生成專屬詞庫及與 Chrome 1.6 互通的 JSON 匯出入；本場直播備註會跨場次保留直到手動清除。")
        }
    }

    // MARK: - Section 4: Shortcut Guide, Diagnostics, What's New & Developer Links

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

            Toggle("啟動時自動檢查更新", isOn: $settings.autoCheckForUpdates)

            Button {
                CueLagHaptics.impact(.light)
                if updateChecker.availableUpdate != nil {
                    showUpdateSheet = true
                } else {
                    Task {
                        await updateChecker.checkNow(manual: true)
                        if updateChecker.availableUpdate != nil {
                            CueLagHaptics.notification(.success)
                            showUpdateSheet = true
                        }
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    Label("檢查更新", systemImage: "arrow.triangle.2.circlepath")
                        .foregroundColor(.primary)
                    Spacer()
                    if updateChecker.isChecking {
                        ProgressView()
                            .controlSize(.small)
                    } else if let update = updateChecker.availableUpdate {
                        Text("有新版 v\(update.version)")
                            .font(.caption.weight(.semibold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(Color.green))
                    } else if let status = updateChecker.statusMessage {
                        Text(status)
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    } else {
                        Text(appVersionText)
                            .font(.footnote.monospacedDigit())
                            .foregroundColor(.secondary)
                    }
                }
            }
            .disabled(updateChecker.isChecking)

            Button {
                CueLagHaptics.impact(.light)
                showWhatsNewSheet = true
            } label: {
                HStack {
                    Label("v\(appVersion) 更新內容", systemImage: "sparkles.rectangle.stack")
                        .foregroundColor(.primary)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundColor(.secondary)
                }
            }

            if let url = URL(string: "https://github.com/kilo23k/CueLag-iOS") {
                Link(destination: url) {
                    Label("GitHub · CueLag-iOS", systemImage: "chevron.left.forwardslash.chevron.right")
                }
            }

            if let url = URL(string: "https://github.com/kilo23k/CueLag") {
                Link(destination: url) {
                    Label("GitHub · CueLag（Chrome 版）", systemImage: "globe")
                }
            }

            if let url = URL(string: "https://www.threads.com/@kilo23k_9800x3d?hl=zh-tw") {
                Link(destination: url) {
                    Label("Threads（@kilo23k_9800x3d）", systemImage: "at")
                }
            }

            if let url = URL(string: "https://kilo23k.bobaboba.me") {
                Link(destination: url) {
                    Label("支持開發（bobaboba）", systemImage: "cup.and.saucer.fill")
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

// MARK: - Shared What's New Sheet (Used by Both Home One-Time Card & Settings -> About)

struct WhatsNewSheetView: View {
    let version: String
    let showDismissForever: Bool
    let onDismissForever: (() -> Void)?

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("v\(version) 更新亮點") {
                    featureRow(
                        icon: "arrow.triangle.branch",
                        tint: .blue,
                        title: "雙連線無縫交接與時間軸防撞",
                        detail: "57 分鐘 GoAway 與播放中切換詞庫／備註／語言時先建備援連線，於 550ms 停頓縫隙切換（逼近上限 1.5s 雙送去重＋5s 排空）；晚到字幕自動補位救場，診斷日誌自動遮罩 API Key。"
                    )
                    featureRow(
                        icon: "text.book.closed.fill",
                        tint: .purple,
                        title: "37 組豐富詞庫＋搜尋＋自動偵測＋本場備註",
                        detail: "內建通用 67 條＋19 女團＋17 男團（新增 CORTIS、BOYNEXTDOOR、TWS、NCT WISH/DREAM、ATEEZ、SHINee、DAY6、fromis_9 等），支援即時搜尋、已選膠囊、Weverse／YouTube 自動偵測提示條與單行本場直播備註。"
                    )
                    featureRow(
                        icon: "sparkles",
                        tint: .indigo,
                        title: "AI／Wikipedia 動態詞庫與 JSON 匯出入",
                        detail: "輸入團名、VTuber、遊戲、節目名或 Wikipedia 網址，自動抓取條目並用 Flash-Lite 生成專屬詞庫；支援 .json 檔案與剪貼簿匯出入，與 Chrome CueLagUI 1.6 互通。"
                    )
                    featureRow(
                        icon: "shield.checkered",
                        tint: .green,
                        title: "Weverse＋YouTube 防卡片頭廣告修復",
                        detail: "區分已驗證正片與通用嗅探權重並嚴格過濾廣告串流，徹底修復免費帳號看 Weverse 回放或 YouTube 影片被片頭廣告綁架鎖死的問題。"
                    )
                    featureRow(
                        icon: "paintbrush.pointed.fill",
                        tint: .orange,
                        title: "iOS 26 介面打磨、自動檢查更新與開發者連結",
                        detail: "修正首頁右上角「翻譯就緒」工具列按鈕在 iOS 26 Liquid Glass 下雙層膠囊重疊問題，新增 GitHub Releases 自動檢查更新（含一鍵下載最新 IPA）、更新內容與 GitHub／Threads／bobaboba 連結。"
                    )
                }

                Section("開發者與專案連結") {
                    if let url = URL(string: "https://github.com/kilo23k/CueLag-iOS") {
                        Link(destination: url) {
                            Label("GitHub · CueLag-iOS", systemImage: "chevron.left.forwardslash.chevron.right")
                        }
                    }
                    if let url = URL(string: "https://github.com/kilo23k/CueLag") {
                        Link(destination: url) {
                            Label("GitHub · CueLag（Chrome 版）", systemImage: "globe")
                        }
                    }
                    if let url = URL(string: "https://www.threads.com/@kilo23k_9800x3d?hl=zh-tw") {
                        Link(destination: url) {
                            Label("Threads（@kilo23k_9800x3d）", systemImage: "at")
                        }
                    }
                    if let url = URL(string: "https://kilo23k.bobaboba.me") {
                        Link(destination: url) {
                            Label("支持開發（bobaboba）", systemImage: "cup.and.saucer.fill")
                        }
                    }
                }

                if showDismissForever {
                    Section {
                        Button {
                            CueLagHaptics.notification(.success)
                            onDismissForever?()
                            dismiss()
                        } label: {
                            HStack {
                                Spacer()
                                Text("知道了，不再於首頁提示此版本")
                                    .font(.subheadline.weight(.semibold))
                                Spacer()
                            }
                        }
                    }
                }
            }
            .navigationTitle("更新內容 v\(version)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("關閉") { dismiss() }
                }
            }
        }
    }

    private func featureRow(icon: String, tint: Color, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.body.weight(.semibold))
                .foregroundColor(tint)
                .frame(width: 26, height: 26)
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text(detail)
                    .font(.footnote)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 4)
    }
}

// MARK: - App Update Sheet (GitHub Releases Auto-Check + Direct IPA Download)

struct AppUpdateSheetView: View {
    let currentVersion: String
    let release: GitHubReleaseInfo
    let onSkipVersion: (() -> Void)?

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 12) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(Color.green.opacity(0.16))
                                .frame(width: 44, height: 44)
                            Image(systemName: "arrow.down.app.fill")
                                .font(.title3.weight(.semibold))
                                .foregroundColor(.green)
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            Text(release.title)
                                .font(.headline)
                            Text("目前版本 v\(currentVersion) → 最新版本 v\(release.version)")
                                .font(.footnote.monospacedDigit())
                                .foregroundColor(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }

                if !release.notes.isEmpty {
                    Section("版本更新說明") {
                        Text(release.notes)
                            .font(.footnote)
                            .foregroundColor(.primary)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.vertical, 4)
                    }
                }

                Section("下載與安裝") {
                    if let ipaURL = release.ipaDownloadURL {
                        Link(destination: ipaURL) {
                            Label("直接下載最新 IPA（v\(release.version)）", systemImage: "arrow.down.circle.fill")
                                .font(.subheadline.weight(.semibold))
                        }
                    }

                    Link(destination: release.releasePageURL) {
                        Label("前往 GitHub Release 頁面", systemImage: "safari")
                    }
                }

                if let onSkipVersion {
                    Section {
                        Button(role: .destructive) {
                            CueLagHaptics.impact(.light)
                            onSkipVersion()
                            dismiss()
                        } label: {
                            HStack {
                                Spacer()
                                Text("暫時略過 v\(release.version)")
                                Spacer()
                            }
                        }
                    }
                }
            }
            .navigationTitle("發現新版本")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("稍後") { dismiss() }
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
