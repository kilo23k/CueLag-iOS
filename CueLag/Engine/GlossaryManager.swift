import Foundation

struct WikiContext {
    let title: String
    let source: String
    let text: String
}

struct GeneratedGlossaryResult {
    let pack: CustomGlossaryPack
    let modelUsed: String
    let wikiSource: String?
}

enum GlossaryManagerError: LocalizedError {
    case missingAPIKey
    case emptyInput
    case authFailed(Int)
    case generationFailed(String)
    case invalidImportJSON(String)

    var errorDescription: String? {
        switch self {
        case .missingAPIKey:
            return "請先在「設定」填入 Gemini API Key。"
        case .emptyInput:
            return "請輸入團名、主題名稱、Wikipedia 網址，或貼上 Namuwiki / 網頁文字。"
        case .authFailed(let code):
            return "API Key 無效或無權限（HTTP \(code)）"
        case .generationFailed(let msg):
            return msg
        case .invalidImportJSON(let msg):
            return msg
        }
    }
}

/// Cross-domain AI / Wikipedia dynamic glossary builder, JSON import/export, and inline correction manager.
enum GlossaryManager {
    static let defaultGeneratorModels = [
        "gemini-3.5-flash-lite",
        "gemini-3.1-flash-lite"
    ]
    private static let maxSourceTextChars = 14_000

    static func createCustomPackID(name: String, existingIDs: Set<String>) -> String {
        let lower = name.lowercased()
        var slug = ""
        var prevDash = false
        for scalar in lower.unicodeScalars {
            let isAlnum = (scalar.value >= 0x30 && scalar.value <= 0x39) || (scalar.value >= 0x61 && scalar.value <= 0x7a)
            if isAlnum {
                slug.unicodeScalars.append(scalar)
                prevDash = false
            } else if !prevDash && !slug.isEmpty {
                slug.append("-")
                prevDash = true
            }
            if slug.count >= 28 { break }
        }
        let cleaned = slug.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        let baseSlug = cleaned.isEmpty ? "pack" : cleaned
        var candidate = "custom-\(baseSlug)"
        var counter = 2
        while existingIDs.contains(candidate) {
            candidate = "custom-\(baseSlug)-\(counter)"
            counter += 1
        }
        return candidate
    }

    static func parseWikipediaURL(_ rawText: String) -> (lang: String, title: String, apiBase: String)? {
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.lowercased().hasPrefix("http://") || text.lowercased().hasPrefix("https://"),
              let url = URL(string: text),
              let host = url.host?.lowercased(),
              host.hasSuffix(".wikipedia.org") else { return nil }

        let parts = host.split(separator: ".")
        guard let langPart = parts.first, !langPart.isEmpty else { return nil }
        let lang = String(langPart)

        var title = ""
        if url.path.hasPrefix("/wiki/") {
            let tail = String(url.path.dropFirst(6))
            title = (tail.removingPercentEncoding ?? tail)
                .replacingOccurrences(of: "_", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        } else if let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
                  let qTitle = comps.queryItems?.first(where: { $0.name == "title" })?.value {
            title = qTitle.replacingOccurrences(of: "_", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !title.isEmpty else { return nil }
        return (lang, title, "https://\(lang).wikipedia.org/w/api.php")
    }

    private static func fetchWikiSearchExtract(lang: String, query: String, maxChars: Int) async -> WikiContext? {
        var comps = URLComponents(string: "https://\(lang).wikipedia.org/w/api.php")
        comps?.queryItems = [
            URLQueryItem(name: "action", value: "query"),
            URLQueryItem(name: "generator", value: "search"),
            URLQueryItem(name: "gsrsearch", value: query),
            URLQueryItem(name: "gsrlimit", value: "1"),
            URLQueryItem(name: "prop", value: "extracts"),
            URLQueryItem(name: "explaintext", value: "1"),
            URLQueryItem(name: "format", value: "json"),
            URLQueryItem(name: "origin", value: "*")
        ]
        guard let url = comps?.url else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = 8
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let queryObj = json["query"] as? [String: Any],
              let pages = queryObj["pages"] as? [String: Any],
              let firstPage = pages.values.first as? [String: Any],
              let extract = firstPage["extract"] as? String else { return nil }

        let trimmed = extract.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let title = (firstPage["title"] as? String) ?? query
        return WikiContext(
            title: title,
            source: "\(lang).wikipedia.org",
            text: String(trimmed.prefix(maxChars))
        )
    }

    /// Fetches plain-text context from Wikipedia (direct URL or multilingual en/zh/ko search).
    static func fetchWikipediaContext(for input: String) async -> WikiContext? {
        let raw = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }

        if let wikiRef = parseWikipediaURL(raw) {
            guard raw.count <= 1024 else { return nil }
            var comps = URLComponents(string: wikiRef.apiBase)
            comps?.queryItems = [
                URLQueryItem(name: "action", value: "query"),
                URLQueryItem(name: "prop", value: "extracts"),
                URLQueryItem(name: "explaintext", value: "1"),
                URLQueryItem(name: "exlimit", value: "1"),
                URLQueryItem(name: "redirects", value: "1"),
                URLQueryItem(name: "format", value: "json"),
                URLQueryItem(name: "origin", value: "*"),
                URLQueryItem(name: "titles", value: wikiRef.title)
            ]
            guard let url = comps?.url else { return nil }
            var req = URLRequest(url: url)
            req.timeoutInterval = 8
            guard let (data, resp) = try? await URLSession.shared.data(for: req),
                  let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let queryObj = json["query"] as? [String: Any],
                  let pages = queryObj["pages"] as? [String: Any],
                  let firstPage = pages.values.first as? [String: Any],
                  let extract = firstPage["extract"] as? String else { return nil }
            let trimmed = extract.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            return WikiContext(
                title: (firstPage["title"] as? String) ?? wikiRef.title,
                source: "\(wikiRef.lang).wikipedia.org",
                text: String(trimmed.prefix(maxSourceTextChars))
            )
        }

        guard !raw.lowercased().hasPrefix("http://"),
              !raw.lowercased().hasPrefix("https://"),
              !raw.contains("\n"),
              raw.count <= 60 else { return nil }

        async let enHit = fetchWikiSearchExtract(lang: "en", query: raw, maxChars: 5500)
        async let zhHit = fetchWikiSearchExtract(lang: "zh", query: raw, maxChars: 4500)
        async let koHit = fetchWikiSearchExtract(lang: "ko", query: raw, maxChars: 4000)

        let hits = await [enHit, zhHit, koHit].compactMap { $0 }
        guard !hits.isEmpty else { return nil }

        let combinedText = hits
            .map { "[\($0.source): \($0.title)]\n\($0.text)" }
            .joined(separator: "\n\n")
        return WikiContext(
            title: hits[0].title,
            source: hits.map(\.source).joined(separator: " + "),
            text: String(combinedText.prefix(maxSourceTextChars))
        )
    }

    static func buildGeneratorPrompt(inputText: String, wikiContext: WikiContext?, targetLanguage: String) -> String {
        let trimmedInput = String(inputText.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxSourceTextChars))
        let contextBlock: String
        if let wiki = wikiContext, !wiki.text.isEmpty {
            contextBlock = "\n\nReference text from \(wiki.source) (\(wiki.title)):\n\(String(wiki.text.prefix(maxSourceTextChars)))"
        } else {
            contextBlock = ""
        }

        return """
        You are an expert livestream subtitle glossary curator.
        Automatically identify the domain of the user's input (e.g. K-pop / idol group, VTuber / streamer, variety show, game, anime, podcast, or general topic) and generate a RICH, high-signal dual-engine translation glossary JSON targeting "\(targetLanguage)".

        Aim for 20 to 35 high-value, frequently spoken entries covering ALL relevant categories:
        - If K-pop / idol group:
          1. Official group name (English, Korean, abbreviations) & agency / sub-units
          2. Official fandom name (with short anti-confusion note if commonly misheard) & lightstick / official characters
          3. All current members: English stage name / Korean stage name / Korean real name / well-known fan nicknames -> official target name
          4. Official variety shows / YouTube series names
          5. Iconic hit songs, debut/latest albums, signature catchphrases & fandom inside jokes
        - If VTuber / streamer / gaming / anime / variety show / other domain:
          1. Main streamer / cast / character names, aliases & community nicknames
          2. Fan name, agency / team / group name, recurring co-hosts
          3. Signature catchphrases, community memes, recurring segment names
          4. Frequently misheard proper nouns, game mechanics / items / places / jargon

        Return ONLY valid JSON matching this exact schema (no markdown explanation):
        {
          "name": "Short Pack Name",
          "priorityAsrTerms": ["MostImportantName1", "원어명1", "FandomOrKeyTerm", "Member1"],
          "mappings": {
            "Original / Alias1 / Alias2": "Target Translation (optional short disambiguation note)"
          }
        }
        Critical rules:
        - Put the most frequently spoken proper nouns (group/show name, fandom, member/cast names & nicknames) FIRST in priorityAsrTerms (<= 80 deduplicated original-language terms).
        - Only include verified facts and accurate names; never hallucinate unverified real names or fandom names.
        - Keep target translations natural for subtitles (Taiwan Traditional Chinese conventions if zh-Hant).

        User input (topic, group name, URL, or pasted text):
        \(trimmedInput.isEmpty ? "(use reference text below)" : trimmedInput)\(contextBlock)
        """
    }

    static func generateGlossaryPack(
        apiKey: String,
        inputText: String,
        wikiContext: WikiContext? = nil,
        targetLanguage: String = "zh-Hant",
        existingIDs: Set<String> = []
    ) async throws -> GeneratedGlossaryResult {
        let cleanKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanKey.isEmpty else { throw GlossaryManagerError.missingAPIKey }
        let trimmedInput = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedInput.isEmpty || (wikiContext?.text.isEmpty == false) else {
            throw GlossaryManagerError.emptyInput
        }

        let prompt = buildGeneratorPrompt(inputText: trimmedInput, wikiContext: wikiContext, targetLanguage: targetLanguage)
        var lastError: Error?

        for modelID in defaultGeneratorModels {
            let encodedModel = modelID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? modelID
            let encodedKey = cleanKey.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? cleanKey
            guard let endpoint = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(encodedModel):generateContent?key=\(encodedKey)") else {
                continue
            }

            var req = URLRequest(url: endpoint)
            req.httpMethod = "POST"
            req.timeoutInterval = 25
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            let bodyObj: [String: Any] = [
                "contents": [["role": "user", "parts": [["text": prompt]]]],
                "generationConfig": [
                    "temperature": 0.2,
                    "responseMimeType": "application/json"
                ]
            ]
            req.httpBody = try JSONSerialization.data(withJSONObject: bodyObj)

            do {
                let (data, resp) = try await URLSession.shared.data(for: req)
                let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
                if !(200..<300).contains(status) {
                    if status == 401 || status == 403 {
                        throw GlossaryManagerError.authFailed(status)
                    }
                    let err = GlossaryManagerError.generationFailed("模型 \(modelID) 回應 HTTP \(status)")
                    if [404, 429, 500, 503].contains(status) {
                        lastError = err
                        continue
                    }
                    throw err
                }

                guard let rootObj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let candidates = rootObj["candidates"] as? [[String: Any]],
                      let content = candidates.first?["content"] as? [String: Any],
                      let parts = content["parts"] as? [[String: Any]] else {
                    lastError = GlossaryManagerError.generationFailed("模型 \(modelID) 回傳結構無效")
                    continue
                }
                let rawText = parts.compactMap { $0["text"] as? String }.joined()
                guard let parsed = extractJSONObject(from: rawText),
                      let rawMappings = parsed["mappings"] as? [String: Any] else {
                    lastError = GlossaryManagerError.generationFailed("模型 \(modelID) 回傳格式無效，請再試一次。")
                    continue
                }

                var mappings: [String: String] = [:]
                for (k, v) in rawMappings {
                    let ks = k.trimmingCharacters(in: .whitespacesAndNewlines)
                    let vs = "\(v)".trimmingCharacters(in: .whitespacesAndNewlines)
                    if !ks.isEmpty && !vs.isEmpty {
                        mappings[ks] = vs
                    }
                }
                let rawTerms = (parsed["priorityAsrTerms"] as? [Any])?.compactMap { $0 as? String } ?? []
                let fallbackName = wikiContext?.title ?? (trimmedInput.isEmpty ? "自訂詞庫" : trimmedInput)
                let packName = String(((parsed["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty ?? fallbackName).prefix(40))
                let packID = createCustomPackID(name: packName, existingIDs: existingIDs)

                let pack = CustomGlossaryPack(
                    id: packID,
                    name: packName,
                    category: "custom",
                    priorityAsrTerms: rawTerms,
                    mappings: mappings
                )
                return GeneratedGlossaryResult(pack: pack, modelUsed: modelID, wikiSource: wikiContext?.source)
            } catch let err as GlossaryManagerError {
                if case .authFailed = err { throw err }
                lastError = err
            } catch {
                let safeMsg = redactSecret(error.localizedDescription, apiKey: cleanKey)
                lastError = GlossaryManagerError.generationFailed(safeMsg)
            }
        }

        throw lastError ?? GlossaryManagerError.generationFailed("生成詞庫失敗，請稍後再試。")
    }

    static func exportPacksJSON(_ packs: [CustomGlossaryPack]) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if packs.count == 1, let data = try? encoder.encode(packs[0]), let text = String(data: data, encoding: .utf8) {
            return text
        }
        if let data = try? encoder.encode(packs), let text = String(data: data, encoding: .utf8) {
            return text
        }
        return "[]"
    }

    static func parseImportedPacksJSON(_ jsonText: String, existingPacks: [CustomGlossaryPack] = []) throws -> [CustomGlossaryPack] {
        guard let data = jsonText.data(using: .utf8),
              let raw = try? JSONSerialization.jsonObject(with: data) else {
            throw GlossaryManagerError.invalidImportJSON("JSON 格式無效，請確認貼上的內容。")
        }

        let rawList: [[String: Any]]
        if let arr = raw as? [[String: Any]] {
            rawList = arr
        } else if let obj = raw as? [String: Any] {
            rawList = [obj]
        } else {
            throw GlossaryManagerError.invalidImportJSON("JSON 必須為詞庫物件或陣列。")
        }

        var existingIDs = Set(existingPacks.map(\.id))
        var imported: [CustomGlossaryPack] = []

        for item in rawList {
            let name = (item["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            var mappings: [String: String] = [:]
            if let mObj = item["mappings"] as? [String: Any] {
                for (k, v) in mObj {
                    let ks = k.trimmingCharacters(in: .whitespacesAndNewlines)
                    let vs = "\(v)".trimmingCharacters(in: .whitespacesAndNewlines)
                    if !ks.isEmpty && !vs.isEmpty { mappings[ks] = vs }
                }
            } else if let entriesStr = item["entries"] as? String {
                mappings = GlossaryPresets.entriesToMappings(entriesStr)
            }
            let asrTerms = (item["priorityAsrTerms"] as? [Any])?.compactMap { $0 as? String } ?? []
            guard !mappings.isEmpty || !asrTerms.isEmpty else { continue }

            let rawID = (item["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let finalName = name.isEmpty ? (rawID.isEmpty ? "匯入詞庫" : rawID) : name
            let finalID: String
            if rawID.hasPrefix("custom-") && !existingIDs.contains(rawID) {
                finalID = rawID
            } else {
                finalID = createCustomPackID(name: finalName, existingIDs: existingIDs)
            }
            existingIDs.insert(finalID)
            imported.append(CustomGlossaryPack(
                id: finalID,
                name: finalName,
                category: "custom",
                priorityAsrTerms: asrTerms,
                mappings: mappings
            ))
        }

        guard !imported.isEmpty else {
            throw GlossaryManagerError.invalidImportJSON("JSON 內找不到有效的詞庫項目（需包含 name 與 mappings）。")
        }
        return imported
    }

    static func appendCorrection(to customTerms: String, source: String, corrected: String) -> String {
        let src = source.trimmingCharacters(in: .whitespacesAndNewlines)
        let dst = corrected.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !src.isEmpty && !dst.isEmpty else { return customTerms }

        var lines = customTerms.components(separatedBy: .newlines)
        let srcLower = src.lowercased()
        var replaced = false

        for idx in lines.indices {
            let trimmed = lines[idx].trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("#"),
                  let eqIdx = trimmed.firstIndex(of: "=") else { continue }
            let key = trimmed[..<eqIdx].trimmingCharacters(in: .whitespaces).lowercased()
            if key == srcLower {
                lines[idx] = "\(src) = \(dst)"
                replaced = true
                break
            }
        }

        if !replaced {
            if lines.count == 1 && lines[0].trimmingCharacters(in: .whitespaces).isEmpty {
                return "\(src) = \(dst)"
            }
            lines.append("\(src) = \(dst)")
        }

        return lines.joined(separator: "\n").trimmingCharacters(in: .newlines)
    }

    static func extractJSONObject(from rawText: String) -> [String: Any]? {
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if let d = text.data(using: .utf8), let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
            return obj
        }
        if let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), end > start {
            let sub = String(text[start...end])
            if let d = sub.data(using: .utf8), let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
                return obj
            }
        }
        return nil
    }

    static func redactSecret(_ text: String, apiKey: String) -> String {
        let clean = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return text }
        var out = text.replacingOccurrences(of: clean, with: "[redacted]")
        if let encoded = clean.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed), encoded != clean {
            out = out.replacingOccurrences(of: encoded, with: "[redacted]")
        }
        return out
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
