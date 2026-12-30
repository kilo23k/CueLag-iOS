import SwiftUI
import UIKit

struct SettingsView: View {
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var coordinator: CueLagCoordinator

    @State private var revealAPIKey: Bool = false
    @State private var copiedLogs: Bool = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        if revealAPIKey {
                            TextField("貼上 Gemini API Key (AIza...)", text: $settings.apiKey)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled(true)
                        } else {
                            SecureField("貼上 Gemini API Key (AIza...)", text: $settings.apiKey)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled(true)
                        }
                        Button {
                            revealAPIKey.toggle()
                        } label: {
                            Image(systemName: revealAPIKey ? "eye.slash" : "eye")
                                .foregroundColor(.secondary)
                        }
                    }

                    HStack {
                        Image(systemName: settings.hasValidAPIKey ? "checkmark.shield.fill" : "exclamationmark.triangle.fill")
                            .foregroundColor(settings.hasValidAPIKey ? .green : .orange)
                        Text(settings.hasValidAPIKey ? "API Key 已安全儲存在本機 Keychain" : "尚未設定 API Key")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }

                    Picker("Gemini Live 模型", selection: $settings.modelPreset) {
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
                    Text("Gemini Live 翻譯設定")
                } footer: {
                    Text("預設使用官方穩定版 `gemini-4-live-translate` 透過本機 WebSocket 直連 Google，不經過任何第三方伺服器。")
                }

                Section("影音延遲與字幕外觀") {
                    VStack(alignment: .leading) {
                        HStack {
                            Text("預設延遲緩衝")
                            Spacer()
                            Text("\(Int(settings.delaySeconds)) 秒")
                                .foregroundColor(.accentColor)
                                .monospacedDigit()
                        }
                        Slider(value: $settings.delaySeconds, in: 5...25, step: 1)
                    }

                    VStack(alignment: .leading) {
                        HStack {
                            Text("App 內字幕字體大小")
                            Spacer()
                            Text("\(Int(settings.subtitleFontSize)) pt")
                                .foregroundColor(.accentColor)
                                .monospacedDigit()
                        }
                        Slider(value: $settings.subtitleFontSize, in: 14...28, step: 1)
                    }

                    Toggle("App 內顯示原文＋譯文雙語字幕", isOn: $settings.showBilingualOverlay)
                    Toggle("偵測到直播自動開啟 CueLag", isOn: $settings.autoTakeoverLive)
                }

                Section {
                    TextEditor(text: $settings.glossaryText)
                        .font(.caption.monospaced())
                        .frame(minHeight: 130)
                } header: {
                    Text("自訂翻譯詞庫（人名 / 團體 / 專有名詞）")
                } footer: {
                    Text("一行一條（例如：원영 = 員瑛），井字號 # 開頭為註解。會在每次開啟直播連線時自動載入。")
                }

                Section("診斷日誌（實測除錯用）") {
                    if coordinator.diagnosticLogs.isEmpty {
                        Text("尚無執行紀錄")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    } else {
                        ScrollView {
                            Text(coordinator.diagnosticLogs.suffix(30).joined(separator: "\n"))
                                .font(.system(size: 11, design: .monospaced))
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(maxHeight: 180)

                        Button {
                            UIPasteboard.general.string = coordinator.diagnosticLogs.joined(separator: "\n")
                            copiedLogs = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
                                copiedLogs = false
                            }
                        } label: {
                            Label(copiedLogs ? "已複製診斷日誌" : "複製全部診斷日誌", systemImage: copiedLogs ? "checkmark" : "doc.on.doc")
                        }
                    }
                }
            }
            .navigationTitle("CueLag 設定")
        }
    }
}
