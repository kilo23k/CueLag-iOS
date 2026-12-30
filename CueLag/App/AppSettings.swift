import Combine
import Foundation
import Security

enum TargetLanguage: String, CaseIterable, Identifiable {
    case zhHant = "zh-Hant"
    case zhHans = "zh-Hans"
    case en = "en"
    case ja = "ja"
    case ko = "ko"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .zhHant: return "繁體中文"
        case .zhHans: return "简体中文"
        case .en: return "English"
        case .ja: return "日本語"
        case .ko: return "한국어"
        }
    }
}

enum GeminiModelPreset: String, CaseIterable, Identifiable {
    case liveTranslate = "gemini-4-live-translate"
    case liveDefault = "gemini-live-1"
    case custom = "custom"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .liveTranslate: return "Gemini 4 Live Translate（推薦：專攻即時口譯）"
        case .liveDefault: return "Gemini Live 1（通用即時對話模式）"
        case .custom: return "自訂模型 ID"
        }
    }
}

enum StreamQualityPreference: String, CaseIterable, Identifiable {
    case highest = "highest"
    case p720 = "720p"
    case p480 = "480p"
    case auto = "auto"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .highest: return "最高畫質（1080p）"
        case .p720: return "720p 平衡"
        case .p480: return "480p 省流"
        case .auto: return "自動（依網速）"
        }
    }

    var shortName: String {
        switch self {
        case .highest: return "最高"
        case .p720: return "720p"
        case .p480: return "480p"
        case .auto: return "自動"
        }
    }
}

@MainActor
final class AppSettings: ObservableObject {
    private static let keychainService = "com.cuelag.ios.secrets"
    private static let keychainAccount = "gemini_api_key"

    @Published var apiKey: String {
        didSet { Self.saveKeychain(value: apiKey) }
    }

    /// Delay buffer for live streams (HLS Live — YouTube Live / Weverse Live).
    @Published var liveDelaySeconds: Double {
        didSet { UserDefaults.standard.set(liveDelaySeconds, forKey: "liveDelaySeconds") }
    }

    /// Delay buffer for regular VOD videos / replays.
    @Published var vodDelaySeconds: Double {
        didSet { UserDefaults.standard.set(vodDelaySeconds, forKey: "vodDelaySeconds") }
    }

    @Published var preferredStreamQuality: String {
        didSet { UserDefaults.standard.set(preferredStreamQuality, forKey: "preferredStreamQuality") }
    }

    @Published var subtitleOffsetSeconds: Double {
        didSet { UserDefaults.standard.set(subtitleOffsetSeconds, forKey: "subtitleOffsetSeconds") }
    }

    @Published var targetLanguageCode: String {
        didSet { UserDefaults.standard.set(targetLanguageCode, forKey: "targetLanguageCode") }
    }

    @Published var modelPreset: String {
        didSet { UserDefaults.standard.set(modelPreset, forKey: "modelPreset") }
    }

    @Published var customModelID: String {
        didSet { UserDefaults.standard.set(customModelID, forKey: "customModelID") }
    }

    @Published var showBilingualOverlay: Bool {
        didSet { UserDefaults.standard.set(showBilingualOverlay, forKey: "showBilingualOverlay") }
    }

    @Published var subtitleFontSize: Double {
        didSet { UserDefaults.standard.set(subtitleFontSize, forKey: "subtitleFontSize") }
    }

    @Published var autoTakeoverLive: Bool {
        didSet { UserDefaults.standard.set(autoTakeoverLive, forKey: "autoTakeoverLive") }
    }

    @Published var echoTargetLanguage: Bool {
        didSet { UserDefaults.standard.set(echoTargetLanguage, forKey: "echoTargetLanguage") }
    }

    @Published var glossaryText: String {
        didSet { UserDefaults.standard.set(glossaryText, forKey: "glossaryText") }
    }

    @Published var selectedPresetIDs: Set<String> {
        didSet { UserDefaults.standard.set(Array(selectedPresetIDs), forKey: "selectedPresetIDs") }
    }

    var streamQuality: StreamQualityPreference {
        StreamQualityPreference(rawValue: preferredStreamQuality) ?? .highest
    }

    func preferredDelay(isLive: Bool) -> Double {
        isLive ? liveDelaySeconds : vodDelaySeconds
    }

    func setDelay(_ seconds: Double, isLive: Bool) {
        let clamped = max(5.0, min(25.0, seconds))
        if isLive {
            liveDelaySeconds = clamped
        } else {
            vodDelaySeconds = clamped
        }
    }

    var effectiveModelID: String {
        if modelPreset == GeminiModelPreset.custom.rawValue {
            let trimmed = customModelID.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? GeminiModelPreset.liveTranslate.rawValue : trimmed
        }
        return modelPreset
    }

    var targetLanguage: TargetLanguage {
        TargetLanguage(rawValue: targetLanguageCode) ?? .zhHant
    }

    var hasValidAPIKey: Bool {
        !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    init() {
        let ud = UserDefaults.standard
        self.apiKey = Self.loadKeychain() ?? ""

        // Migrate legacy single `delaySeconds` into `liveDelaySeconds` smoothly
        let legacyDelay = ud.object(forKey: "delaySeconds") as? Double
        self.liveDelaySeconds = ud.object(forKey: "liveDelaySeconds") as? Double ?? (legacyDelay ?? 10.0)
        self.vodDelaySeconds = ud.object(forKey: "vodDelaySeconds") as? Double ?? 6.0
        self.preferredStreamQuality = ud.string(forKey: "preferredStreamQuality") ?? StreamQualityPreference.highest.rawValue

        self.subtitleOffsetSeconds = ud.object(forKey: "subtitleOffsetSeconds") as? Double ?? 0.0
        self.targetLanguageCode = ud.string(forKey: "targetLanguageCode") ?? TargetLanguage.zhHant.rawValue
        self.modelPreset = ud.string(forKey: "modelPreset") ?? GeminiModelPreset.liveTranslate.rawValue
        self.customModelID = ud.string(forKey: "customModelID") ?? ""
        self.showBilingualOverlay = ud.object(forKey: "showBilingualOverlay") as? Bool ?? true
        self.subtitleFontSize = ud.object(forKey: "subtitleFontSize") as? Double ?? 18.0
        self.autoTakeoverLive = ud.object(forKey: "autoTakeoverLive") as? Bool ?? false
        self.echoTargetLanguage = ud.object(forKey: "echoTargetLanguage") as? Bool ?? false
        self.glossaryText = ud.string(forKey: "glossaryText") ?? """
        # 額外自訂詞庫（一行一條，例如：原文 = 譯名）
        # 可直接勾選上方 K-pop 預設詞庫包
        """
        let validIDs = Set(GlossaryPresets.all.map(\.id))
        let savedPresets = (ud.stringArray(forKey: "selectedPresetIDs") ?? ["kpop-general"]).filter { validIDs.contains($0) }
        self.selectedPresetIDs = Set(savedPresets)
    }

    func togglePreset(_ presetID: String) {
        if selectedPresetIDs.contains(presetID) {
            selectedPresetIDs.remove(presetID)
        } else {
            selectedPresetIDs.insert(presetID)
        }
    }

    func buildSystemInstruction() -> String {
        var glossaryBlocks: [String] = []

        for preset in GlossaryPresets.all where selectedPresetIDs.contains(preset.id) {
            glossaryBlocks.append(preset.entries)
        }

        let cleanedCustom = glossaryText
            .split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }
            .joined(separator: "\n")
        if !cleanedCustom.isEmpty {
            glossaryBlocks.append(cleanedCustom)
        }

        let langName = targetLanguage.displayName
        var instruction = """
        Translate spoken livestream speech into crisp, natural movie-style \(langName) subtitles.
        Rules:
        - Keep every sentence short and punchy (ideally 10 to 18 characters per sentence) with clear punctuation (。？！，).
        - Omit meaningless repetitive filler stutters so subtitles read smoothly.
        - Preserve fan names, member names, and proper nouns accurately.
        """

        if !glossaryBlocks.isEmpty {
            instruction += "\n\nAlways follow this terminology & name glossary:\n" + glossaryBlocks.joined(separator: "\n")
        }
        return instruction
    }

    // MARK: - Keychain Helpers

    private static func saveKeychain(value: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount
        ]
        SecItemDelete(query as CFDictionary)

        guard !value.isEmpty, let data = value.data(using: .utf8) else { return }
        var insertQuery = query
        insertQuery[kSecValueData as String] = data
        SecItemAdd(insertQuery as CFDictionary, nil)
    }

    private static func loadKeychain() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
