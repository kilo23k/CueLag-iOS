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
        case .liveTranslate: return "Gemini 4 Live Translate"
        case .liveDefault: return "Gemini Live 1（通用）"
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
    private static let customPacksDefaultsKey = "customGlossaryPacks"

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

    /// Single-line contextual note for the current stream (guests, episode topic, jokes). Persists until cleared.
    @Published var streamNote: String {
        didSet { UserDefaults.standard.set(streamNote, forKey: "streamNote") }
    }

    /// User-created / AI-generated / imported custom glossary packs (compatible with CueLagUI 1.6 JSON).
    @Published var customGlossaryPacks: [CustomGlossaryPack] {
        didSet { Self.saveCustomPacks(customGlossaryPacks) }
    }

    @Published var selectedPresetIDs: Set<String> {
        didSet { UserDefaults.standard.set(Array(selectedPresetIDs), forKey: "selectedPresetIDs") }
    }

    /// Tracks which app version's Home "What's New" card has been dismissed by the user.
    @Published var dismissedWhatsNewVersion: String {
        didSet { UserDefaults.standard.set(dismissedWhatsNewVersion, forKey: "dismissedWhatsNewVersion") }
    }

    /// Automatically checks GitHub Releases for newer CueLag-iOS versions on launch (throttled to 6h).
    @Published var autoCheckForUpdates: Bool {
        didSet { UserDefaults.standard.set(autoCheckForUpdates, forKey: "autoCheckForUpdates") }
    }

    /// Version skipped from the Home update banner (still accessible anytime in Settings -> About).
    @Published var skippedUpdateVersion: String {
        didSet { UserDefaults.standard.set(skippedUpdateVersion, forKey: "skippedUpdateVersion") }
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
        # 可直接勾選上方預設或「我的詞庫」包
        """
        self.streamNote = ud.string(forKey: "streamNote") ?? ""
        self.dismissedWhatsNewVersion = ud.string(forKey: "dismissedWhatsNewVersion") ?? ""
        self.autoCheckForUpdates = ud.object(forKey: "autoCheckForUpdates") as? Bool ?? true
        self.skippedUpdateVersion = ud.string(forKey: "skippedUpdateVersion") ?? ""

        let loadedCustom = Self.loadCustomPacks()
        self.customGlossaryPacks = loadedCustom

        let validIDs = Set(GlossaryPresets.allPacks(customPacks: loadedCustom).map(\.id))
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

    func clearAllSelectedPresets() {
        selectedPresetIDs.removeAll()
    }

    func upsertCustomPack(_ pack: CustomGlossaryPack, autoSelect: Bool = true) {
        if let idx = customGlossaryPacks.firstIndex(where: { $0.id == pack.id }) {
            customGlossaryPacks[idx] = pack
        } else {
            customGlossaryPacks.insert(pack, at: 0)
        }
        if autoSelect {
            selectedPresetIDs.insert(pack.id)
        }
    }

    func deleteCustomPack(id: String) {
        customGlossaryPacks.removeAll { $0.id == id }
        selectedPresetIDs.remove(id)
    }

    func importCustomPacks(_ packs: [CustomGlossaryPack], autoSelect: Bool = true) {
        for pack in packs {
            upsertCustomPack(pack, autoSelect: autoSelect)
        }
    }

    func selectedPresets() -> [GlossaryPreset] {
        GlossaryPresets.allPacks(customPacks: customGlossaryPacks)
            .filter { selectedPresetIDs.contains($0.id) }
    }

    func detectUnselectedPresets(urlString: String?, title: String?) -> [GlossaryPreset] {
        let matchedIDs = GlossaryPresets.detectMatchingPresetIDs(
            urlString: urlString,
            title: title,
            customPacks: customGlossaryPacks
        ).filter { !selectedPresetIDs.contains($0) }

        guard !matchedIDs.isEmpty else { return [] }
        let lookup = Dictionary(
            uniqueKeysWithValues: GlossaryPresets.allPacks(customPacks: customGlossaryPacks).map { ($0.id, $0) }
        )
        return matchedIDs.compactMap { lookup[$0] }
    }

    func buildSystemInstruction() -> String {
        let payload = GlossaryPresets.buildCombinedGlossaryPayload(
            selectedPresetIDs: selectedPresetIDs,
            customPacks: customGlossaryPacks,
            customTerms: glossaryText
        )
        let mergedEntries = GlossaryPresets.mappingsToEntries(payload.mappings)

        let langName = targetLanguage.displayName
        var instruction = """
        Translate spoken livestream speech into crisp, natural movie-style \(langName) subtitles.
        Rules:
        - Keep every sentence short and punchy (ideally 10 to 18 characters per sentence) with clear punctuation (。？！，).
        - Omit meaningless repetitive filler stutters so subtitles read smoothly.
        - Preserve fan names, member names, and proper nouns accurately.
        """

        let trimmedNote = streamNote.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedNote.isEmpty {
            instruction += "\n\nCurrent livestream context / note (use to disambiguate guests, topics, and references):\n\(trimmedNote)"
        }

        if !mergedEntries.isEmpty {
            instruction += "\n\nAlways follow this terminology & name glossary:\n\(mergedEntries)"
        }
        return instruction
    }

    // MARK: - Custom Packs Persistence

    private static func saveCustomPacks(_ packs: [CustomGlossaryPack]) {
        guard let data = try? JSONEncoder().encode(packs) else { return }
        UserDefaults.standard.set(data, forKey: customPacksDefaultsKey)
    }

    private static func loadCustomPacks() -> [CustomGlossaryPack] {
        guard let data = UserDefaults.standard.data(forKey: customPacksDefaultsKey),
              let decoded = try? JSONDecoder().decode([CustomGlossaryPack].self, from: data) else {
            return []
        }
        return decoded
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
