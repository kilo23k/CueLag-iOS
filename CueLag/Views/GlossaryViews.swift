import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - FileDocument for Native iOS .json Export

struct GlossaryJSONDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json, .plainText] }

    var text: String

    init(text: String) {
        self.text = text
    }

    init(configuration: ReadConfiguration) throws {
        if let data = configuration.file.regularFileContents,
           let str = String(data: data, encoding: .utf8) {
            self.text = str
        } else {
            self.text = "[]"
        }
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}

// MARK: - Reusable Glossary Picker (Search + Selected Capsule Strip + 37 Packs + Custom Packs)

struct GlossaryCategoryPickerView: View {
    @ObservedObject var settings: AppSettings
    var collapsedCategoriesByDefault: Set<GlossaryCategory> = []
    var onEditCustomPack: ((CustomGlossaryPack) -> Void)? = nil
    var onCreateCustomPack: (() -> Void)? = nil

    @State private var searchQuery: String = ""
    @State private var expandedCategories: Set<GlossaryCategory> = Set(GlossaryCategory.allCases)
    @State private var didInitializeCollapse: Bool = false

    private var trimmedQuery: String {
        searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func isCategoryExpanded(_ category: GlossaryCategory) -> Bool {
        if !trimmedQuery.isEmpty { return true }
        return expandedCategories.contains(category)
    }

    private func toggleCategory(_ category: GlossaryCategory) {
        CueLagHaptics.selection()
        withAnimation(.easeInOut(duration: 0.2)) {
            if expandedCategories.contains(category) {
                expandedCategories.remove(category)
            } else {
                expandedCategories.insert(category)
            }
        }
    }

    private func filteredPresets(in category: GlossaryCategory) -> [GlossaryPreset] {
        let allInCat = GlossaryPresets.presets(in: category, customPacks: settings.customGlossaryPacks)
        guard !trimmedQuery.isEmpty else { return allInCat }
        return allInCat.filter { preset in
            preset.name.localizedCaseInsensitiveContains(trimmedQuery) ||
            preset.id.localizedCaseInsensitiveContains(trimmedQuery) ||
            preset.entries.localizedCaseInsensitiveContains(trimmedQuery)
        }
    }

    private var hasAnyVisibleMatch: Bool {
        GlossaryCategory.allCases.contains { !filteredPresets(in: $0).isEmpty }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Search input
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.footnote)
                    .foregroundColor(.secondary)

                TextField("搜尋 37 組團體、成員名或粉絲名…", text: $searchQuery)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
                    .font(.subheadline)

                if !searchQuery.isEmpty {
                    Button {
                        searchQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("清除搜尋")
                }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 8)
            .background(Color(.tertiarySystemFill))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

            // Selected capsule strip
            let activeList = settings.selectedPresets()
            if !activeList.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(activeList) { preset in
                            Button {
                                CueLagHaptics.selection()
                                settings.togglePreset(preset.id)
                            } label: {
                                HStack(spacing: 4) {
                                    Text(preset.name)
                                        .font(.caption.weight(.semibold))
                                        .lineLimit(1)
                                    Image(systemName: "xmark")
                                        .font(.system(size: 9, weight: .bold))
                                }
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                                .background(Capsule().fill(Color.accentColor.opacity(0.18)))
                                .foregroundColor(.accentColor)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("取消選取 \(preset.name)")
                        }

                        if activeList.count >= 2 {
                            Button {
                                CueLagHaptics.impact(.light)
                                settings.clearAllSelectedPresets()
                            } label: {
                                Text("全部清除")
                                    .font(.caption.weight(.medium))
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 5)
                                    .background(Capsule().fill(Color(.tertiarySystemFill)))
                                    .foregroundColor(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 1)
                }
            }

            // Category grids
            if !hasAnyVisibleMatch && !trimmedQuery.isEmpty {
                VStack(spacing: 8) {
                    Text("找不到符合「\(trimmedQuery)」的詞庫")
                        .font(.footnote.weight(.medium))
                        .foregroundColor(.secondary)
                    if let onCreateCustomPack {
                        Button {
                            CueLagHaptics.impact(.light)
                            onCreateCustomPack()
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "sparkles")
                                    .font(.footnote.weight(.semibold))
                                Text("用 AI / Wikipedia 立即生成專屬詞庫")
                                    .font(.footnote.weight(.semibold))
                            }
                            .foregroundColor(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(Capsule().fill(Color.accentColor))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
            } else {
                ForEach(GlossaryCategory.allCases) { category in
                    let items = filteredPresets(in: category)
                    if !items.isEmpty {
                        let expanded = isCategoryExpanded(category)
                        VStack(alignment: .leading, spacing: 8) {
                            Button {
                                toggleCategory(category)
                            } label: {
                                HStack(spacing: 6) {
                                    Text(category.rawValue)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundColor(.primary)

                                    let activeInCat = items.filter { settings.selectedPresetIDs.contains($0.id) }.count
                                    if activeInCat > 0 {
                                        Text("已選 \(activeInCat)")
                                            .font(.caption2.weight(.bold).monospacedDigit())
                                            .padding(.horizontal, 7)
                                            .padding(.vertical, 2)
                                            .background(Color.accentColor.opacity(0.18))
                                            .foregroundColor(.accentColor)
                                            .clipShape(Capsule())
                                    }

                                    Spacer(minLength: 4)

                                    Text("\(items.count) 組")
                                        .font(.caption.monospacedDigit())
                                        .foregroundColor(.secondary)

                                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                                        .font(.caption.weight(.semibold))
                                        .foregroundColor(.secondary)
                                        .frame(width: 14)
                                }
                                .padding(.horizontal, 11)
                                .padding(.vertical, 9)
                                .background(Color(.tertiarySystemFill).opacity(0.75))
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            if expanded {
                                LazyVGrid(columns: [GridItem(.adaptive(minimum: 118), spacing: 8)], spacing: 8) {
                                    ForEach(items) { preset in
                                        presetCell(preset)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        .onAppear {
            if !didInitializeCollapse {
                didInitializeCollapse = true
                expandedCategories = Set(GlossaryCategory.allCases).subtracting(collapsedCategoriesByDefault)
            }
        }
    }

    @ViewBuilder
    private func presetCell(_ preset: GlossaryPreset) -> some View {
        let selected = settings.selectedPresetIDs.contains(preset.id)
        let customPack = preset.category == .custom
            ? settings.customGlossaryPacks.first { $0.id == preset.id }
            : nil

        HStack(spacing: 0) {
            Button {
                CueLagHaptics.selection()
                settings.togglePreset(preset.id)
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.footnote)
                    Text(preset.name)
                        .font(.footnote.weight(.medium))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
                .padding(.leading, 10)
                .padding(.trailing, customPack != nil && onEditCustomPack != nil ? 4 : 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if let customPack, let onEditCustomPack {
                Button {
                    CueLagHaptics.impact(.light)
                    onEditCustomPack(customPack)
                } label: {
                    Image(systemName: "pencil")
                        .font(.caption2.weight(.semibold))
                        .foregroundColor(selected ? .accentColor : .secondary)
                        .frame(width: 28, height: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("編輯 \(customPack.name)")
            }
        }
        .background(selected ? Color.accentColor.opacity(0.18) : Color(.tertiarySystemFill))
        .foregroundColor(selected ? .accentColor : .primary)
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(selected ? Color.accentColor.opacity(0.6) : Color.clear, lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .accessibilityValue(selected ? "已選取" : "未選取")
        .contextMenu {
            if let customPack {
                if let onEditCustomPack {
                    Button {
                        onEditCustomPack(customPack)
                    } label: {
                        Label("編輯詞庫", systemImage: "pencil")
                    }
                }
                Button {
                    UIPasteboard.general.string = GlossaryManager.exportPacksJSON([customPack])
                    CueLagHaptics.notification(.success)
                } label: {
                    Label("複製詞庫 JSON", systemImage: "doc.on.doc")
                }
                Button(role: .destructive) {
                    CueLagHaptics.impact(.medium)
                    settings.deleteCustomPack(id: customPack.id)
                } label: {
                    Label("刪除詞庫", systemImage: "trash")
                }
            }
        }
    }
}

// MARK: - Single-Line Stream Note Field (Shared by Settings, Home Sheet & Player Sheet)

struct StreamNoteInputRow: View {
    @Binding var note: String
    var onCommit: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "note.text")
                .font(.footnote)
                .foregroundColor(note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .secondary : .accentColor)

            TextField("本場直播備註（例：來賓、活動主題、內梗）", text: $note)
                .font(.subheadline)
                .submitLabel(.done)
                .onSubmit {
                    onCommit?()
                }

            if !note.isEmpty {
                Button {
                    CueLagHaptics.selection()
                    note = ""
                    onCommit?()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清除本場直播備註")
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .background(Color(.tertiarySystemFill))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

// MARK: - Reusable Auto-Detected Group Glossary Suggestion Banner

struct GlossaryAutoDetectBanner: View {
    let presets: [GlossaryPreset]
    var compact: Bool = false
    let onApply: () -> Void
    let onDismiss: () -> Void

    private var namesText: String {
        presets.map(\.name).joined(separator: "、")
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "sparkles")
                .font(.caption.weight(.semibold))
                .foregroundColor(.accentColor)

            Text("偵測到「\(namesText)」詞庫")
                .font(.caption.weight(.semibold))
                .foregroundColor(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)

            if !compact {
                Spacer(minLength: 4)
            }

            Button {
                CueLagHaptics.notification(.success)
                onApply()
            } label: {
                Text("一鍵勾選")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(Color.accentColor))
            }
            .buttonStyle(.plain)

            Button {
                CueLagHaptics.impact(.light)
                onDismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.semibold))
                    .foregroundColor(.secondary)
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("略過自動偵測詞庫建議")
        }
        .padding(.leading, 12)
        .padding(.trailing, 6)
        .padding(.vertical, 6)
        .background(Color.accentColor.opacity(0.14))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.accentColor.opacity(0.35), lineWidth: 0.75)
        )
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

// MARK: - AI / Wikipedia Dynamic Glossary Generator & Custom Pack Editor Sheet

struct CustomGlossaryBuilderSheet: View {
    @ObservedObject var settings: AppSettings
    let editingPack: CustomGlossaryPack?
    var onSaved: ((CustomGlossaryPack) -> Void)? = nil

    @Environment(\.dismiss) private var dismiss

    @State private var sourceInput: String = ""
    @State private var isGenerating: Bool = false
    @State private var statusText: String = ""
    @State private var errorText: String?

    @State private var packName: String = ""
    @State private var mappingsText: String = ""
    @State private var asrTermsText: String = ""
    @State private var showDeleteConfirm: Bool = false

    private var canSave: Bool {
        let hasName = !packName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasEntries = !GlossaryPresets.entriesToMappings(mappingsText).isEmpty
        let hasAsr = !parsedAsrTerms().isEmpty
        return hasName && (hasEntries || hasAsr)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        TextEditor(text: $sourceInput)
                            .font(.subheadline)
                            .frame(minHeight: 74)
                            .overlay(alignment: .topLeading) {
                                if sourceInput.isEmpty {
                                    Text("輸入團名、VTuber、遊戲、節目名、Wikipedia 網址，或直接貼上 Namuwiki 文字…")
                                        .font(.subheadline)
                                        .foregroundColor(Color(.placeholderText))
                                        .padding(.top, 8)
                                        .padding(.leading, 4)
                                        .allowsHitTesting(false)
                                }
                            }

                        HStack(spacing: 8) {
                            Button {
                                runAIGenerate()
                            } label: {
                                HStack(spacing: 6) {
                                    if isGenerating {
                                        ProgressView()
                                            .controlSize(.small)
                                    } else {
                                        Image(systemName: "sparkles")
                                    }
                                    Text(isGenerating ? "生成中…" : "AI＋Wikipedia 自動生成")
                                        .font(.subheadline.weight(.semibold))
                                }
                                .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(isGenerating || sourceInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                            if sourceInput.isEmpty {
                                Button {
                                    if let clip = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines),
                                       !clip.isEmpty {
                                        sourceInput = clip
                                        CueLagHaptics.impact(.light)
                                    }
                                } label: {
                                    Image(systemName: "doc.on.clipboard")
                                        .frame(minWidth: 36, minHeight: 34)
                                }
                                .buttonStyle(.bordered)
                                .accessibilityLabel("從剪貼簿貼上")
                            }
                        }

                        if !statusText.isEmpty {
                            Text(statusText)
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }

                        if let errorText {
                            HStack(alignment: .top, spacing: 6) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .font(.caption)
                                Text(errorText)
                                    .font(.caption)
                            }
                            .foregroundColor(.orange)
                        }
                    }
                    .padding(.vertical, 4)
                } header: {
                    Text("AI / Wikipedia 動態詞庫產生器")
                } footer: {
                    Text("會自動抓取多語系 Wikipedia 條目，並以你的 Gemini API Key 呼叫 Flash-Lite 生成詞庫；也可略過此區直接於下方手動建立。")
                }

                Section("預覽與編輯詞庫") {
                    TextField("詞庫名稱（例如：PLAVE、hololive JP）", text: $packName)

                    VStack(alignment: .leading, spacing: 4) {
                        Text("詞彙對照表（一行一條：原文 / 別名 = 譯名）")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        TextEditor(text: $mappingsText)
                            .font(.footnote.monospaced())
                            .frame(minHeight: 160)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text("核心識別原音詞（選填，逗號分隔，供 Chrome 1.6 JSON 互通）")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        TextField("例：PLAVE, 플레이브, Yejun, 예준", text: $asrTermsText, axis: .vertical)
                            .font(.footnote)
                            .lineLimit(2...4)
                    }
                }

                if let existing = editingPack {
                    Section {
                        Button(role: .destructive) {
                            showDeleteConfirm = true
                        } label: {
                            HStack {
                                Spacer()
                                Label("刪除「\(existing.name)」詞庫", systemImage: "trash")
                                Spacer()
                            }
                        }
                    }
                }
            }
            .navigationTitle(editingPack == nil ? "新增專屬詞庫" : "編輯我的詞庫")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("儲存") {
                        savePack()
                    }
                    .fontWeight(.semibold)
                    .disabled(!canSave)
                }
            }
            .confirmationDialog("確定要刪除此詞庫嗎？", isPresented: $showDeleteConfirm, titleVisibility: .visible) {
                Button("刪除詞庫", role: .destructive) {
                    if let existing = editingPack {
                        settings.deleteCustomPack(id: existing.id)
                        CueLagHaptics.notification(.success)
                        dismiss()
                    }
                }
                Button("取消", role: .cancel) {}
            }
            .onAppear {
                if let existing = editingPack {
                    packName = existing.name
                    mappingsText = existing.entries
                    asrTermsText = existing.priorityAsrTerms.joined(separator: ", ")
                }
            }
        }
    }

    private func parsedAsrTerms() -> [String] {
        asrTermsText
            .components(separatedBy: CharacterSet(charactersIn: ",，\n"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private func runAIGenerate() {
        let trimmed = sourceInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard settings.hasValidAPIKey else {
            errorText = GlossaryManagerError.missingAPIKey.localizedDescription
            return
        }

        isGenerating = true
        errorText = nil
        statusText = "正在抓取 Wikipedia 參考資料…"

        Task {
            let wiki = await GlossaryManager.fetchWikipediaContext(for: trimmed)
            await MainActor.run {
                if let wiki {
                    statusText = "已抓到 \(wiki.source)（\(wiki.title)），正在由 Flash-Lite 生成詞庫…"
                } else {
                    statusText = "正在由 Flash-Lite 生成專屬詞庫…"
                }
            }

            do {
                let existingIDs = Set(settings.customGlossaryPacks.map(\.id))
                let result = try await GlossaryManager.generateGlossaryPack(
                    apiKey: settings.apiKey,
                    inputText: trimmed,
                    wikiContext: wiki,
                    targetLanguage: settings.targetLanguageCode,
                    existingIDs: existingIDs
                )
                await MainActor.run {
                    packName = result.pack.name
                    mappingsText = result.pack.entries
                    asrTermsText = result.pack.priorityAsrTerms.joined(separator: ", ")
                    let srcNote = result.wikiSource.map { " · \($0)" } ?? ""
                    statusText = "已生成 \(result.pack.mappings.count) 條詞彙（\(result.modelUsed)\(srcNote)），可微調後按「儲存」。"
                    isGenerating = false
                    CueLagHaptics.notification(.success)
                }
            } catch {
                await MainActor.run {
                    errorText = error.localizedDescription
                    statusText = ""
                    isGenerating = false
                    CueLagHaptics.notification(.error)
                }
            }
        }
    }

    private func savePack() {
        let cleanName = packName.trimmingCharacters(in: .whitespacesAndNewlines)
        let mappings = GlossaryPresets.entriesToMappings(mappingsText)
        let asrTerms = parsedAsrTerms()
        let existingIDs = Set(settings.customGlossaryPacks.map(\.id))
        let finalID = editingPack?.id ?? GlossaryManager.createCustomPackID(name: cleanName, existingIDs: existingIDs)

        let pack = CustomGlossaryPack(
            id: finalID,
            name: cleanName,
            category: "custom",
            priorityAsrTerms: asrTerms,
            mappings: mappings
        )
        settings.upsertCustomPack(pack, autoSelect: true)
        CueLagHaptics.notification(.success)
        onSaved?(pack)
        dismiss()
    }
}

// MARK: - JSON Import Sheet (Supports Both .json File Picker & Clipboard Paste)

struct GlossaryJSONImportSheet: View {
    @ObservedObject var settings: AppSettings
    var onImported: (([CustomGlossaryPack]) -> Void)? = nil

    @Environment(\.dismiss) private var dismiss

    @State private var jsonText: String = ""
    @State private var showFileImporter: Bool = false
    @State private var errorText: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 10) {
                        Button {
                            showFileImporter = true
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "folder")
                                    .font(.subheadline.weight(.medium))
                                Text("選擇 .json 檔")
                                    .font(.subheadline.weight(.semibold))
                                    .lineLimit(1)
                            }
                            .foregroundColor(.white)
                            .frame(maxWidth: .infinity, minHeight: 38)
                            .background(Capsule().fill(Color.accentColor))
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)

                        Button {
                            if let clip = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines),
                               !clip.isEmpty {
                                jsonText = clip
                                errorText = nil
                                CueLagHaptics.impact(.light)
                            } else {
                                errorText = "剪貼簿中沒有文字內容。"
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "doc.on.clipboard")
                                    .font(.subheadline.weight(.medium))
                                Text("貼上剪貼簿")
                                    .font(.subheadline.weight(.semibold))
                                    .lineLimit(1)
                            }
                            .foregroundColor(.accentColor)
                            .frame(maxWidth: .infinity, minHeight: 38)
                            .background(Capsule().fill(Color.accentColor.opacity(0.16)))
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.vertical, 4)
                } header: {
                    Text("匯入來源（與 Chrome CueLagUI 1.6 完全互通）")
                }

                Section("JSON 內容預覽") {
                    TextEditor(text: $jsonText)
                        .font(.caption.monospaced())
                        .frame(minHeight: 190)

                    if let errorText {
                        HStack(alignment: .top, spacing: 6) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.caption)
                            Text(errorText)
                                .font(.caption)
                        }
                        .foregroundColor(.orange)
                    }
                }
            }
            .navigationTitle("匯入詞庫 JSON")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("匯入") {
                        performImport()
                    }
                    .fontWeight(.semibold)
                    .disabled(jsonText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .fileImporter(
                isPresented: $showFileImporter,
                allowedContentTypes: [.json, .plainText],
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    guard let url = urls.first else { return }
                    let accessed = url.startAccessingSecurityScopedResource()
                    defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                    if let data = try? Data(contentsOf: url),
                       let content = String(data: data, encoding: .utf8) {
                        jsonText = content
                        errorText = nil
                        CueLagHaptics.notification(.success)
                    } else {
                        errorText = "無法讀取所選檔案，請確認為 UTF-8 編碼的 JSON。"
                    }
                case .failure(let err):
                    errorText = "選取檔案失敗：\(err.localizedDescription)"
                }
            }
        }
    }

    private func performImport() {
        do {
            let parsed = try GlossaryManager.parseImportedPacksJSON(
                jsonText,
                existingPacks: settings.customGlossaryPacks
            )
            settings.importCustomPacks(parsed, autoSelect: true)
            CueLagHaptics.notification(.success)
            onImported?(parsed)
            dismiss()
        } catch {
            errorText = error.localizedDescription
            CueLagHaptics.notification(.error)
        }
    }
}
