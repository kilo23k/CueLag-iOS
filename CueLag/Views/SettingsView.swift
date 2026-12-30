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
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 112), spacing: 8)], spacing: 8) {
                        ForEach(GlossaryPresets.all) { preset in
                            let selected = settings.selectedPresetIDs.contains(preset.id)
                            Button {
                                settings.togglePreset(preset.id)
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                        .font(.caption2)
                                    Text(preset.name)
                                        .font(.caption.weight(.medium))
                                        .lineLimit(1)
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 7)
                                .background(selected ? Color.accentColor.opacity(0.24) : Color(.secondarySystemBackground))
                                .foregroundColor(selected ? .accentColor : .primary)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .stroke(selected ? Color.accentColor : Color.clear, lineWidth: 1)
                                )
                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 4)

                    TextEditor(text: $settings.glossaryText)
                        .font(.caption.monospaced())
                        .frame(minHeight: 110)
                } header: {
                    Text("K-pop / VTuber 快捷詞庫包與自訂詞庫")
                } footer: {
                    Text("點選上方團體即可一鍵載入成員名與粉絲名（例如勾選 NMIXX 可避免 NSWER 被誤聽成 ENGENE）；下方可繼續補充自訂詞彙，一行一條。")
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
