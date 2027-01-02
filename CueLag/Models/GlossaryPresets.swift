import Foundation

enum GlossaryCategory: String, CaseIterable, Identifiable {
    case custom = "我的詞庫"
    case general = "通用"
    case girlGroups = "女團"
    case boyGroups = "男團"

    var id: String { rawValue }
}

struct GlossaryPreset: Identifiable, Hashable {
    let id: String
    let name: String
    let category: GlossaryCategory
    let entries: String
    let priorityAsrTerms: [String]
    let mappings: [String: String]

    init(
        id: String,
        name: String,
        category: GlossaryCategory,
        entries: String,
        priorityAsrTerms: [String]? = nil,
        mappings: [String: String]? = nil
    ) {
        self.id = id
        self.name = name
        self.category = category
        let orderedPairs = GlossaryPresets.parseOrderedMappings(from: entries)
        let resolvedMappings: [String: String]
        if let explicit = mappings, !explicit.isEmpty {
            resolvedMappings = explicit
        } else {
            var dict: [String: String] = [:]
            for pair in orderedPairs { dict[pair.key] = pair.value }
            resolvedMappings = dict
        }
        self.mappings = resolvedMappings
        let trimmedEntries = entries.trimmingCharacters(in: .whitespacesAndNewlines)
        self.entries = trimmedEntries.isEmpty
            ? GlossaryPresets.mappingsToEntries(resolvedMappings)
            : trimmedEntries
        if let explicitTerms = priorityAsrTerms, !explicitTerms.isEmpty {
            self.priorityAsrTerms = GlossaryPresets.deduplicateTerms(explicitTerms, limit: 100)
        } else {
            self.priorityAsrTerms = GlossaryPresets.extractPriorityAsrTerms(from: orderedPairs, maxTerms: 100)
        }
    }
}

struct CustomGlossaryPack: Identifiable, Codable, Hashable {
    var id: String
    var name: String
    var category: String
    var priorityAsrTerms: [String]
    var mappings: [String: String]

    init(
        id: String,
        name: String,
        category: String = "custom",
        priorityAsrTerms: [String] = [],
        mappings: [String: String] = [:]
    ) {
        self.id = id
        self.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        self.category = category.isEmpty ? "custom" : category
        var cleanedMappings: [String: String] = [:]
        for (k, v) in mappings {
            let ck = k.trimmingCharacters(in: .whitespacesAndNewlines)
            let cv = v.trimmingCharacters(in: .whitespacesAndNewlines)
            if !ck.isEmpty && !cv.isEmpty {
                cleanedMappings[ck] = cv
            }
        }
        self.mappings = cleanedMappings
        let termsSource = priorityAsrTerms.isEmpty
            ? GlossaryPresets.extractPriorityAsrTerms(
                from: cleanedMappings.sorted(by: { $0.key < $1.key }).map { ($0.key, $0.value) },
                maxTerms: 100
            )
            : priorityAsrTerms
        self.priorityAsrTerms = GlossaryPresets.deduplicateTerms(termsSource, limit: 100)
    }

    var entries: String {
        GlossaryPresets.mappingsToEntries(mappings)
    }

    func asPreset() -> GlossaryPreset {
        GlossaryPreset(
            id: id,
            name: name.isEmpty ? id : name,
            category: .custom,
            entries: entries,
            priorityAsrTerms: priorityAsrTerms,
            mappings: mappings
        )
    }
}

struct CombinedGlossaryPayload {
    let priorityAsrTerms: [String]
    let mappings: [String: String]
}

enum GlossaryPresets {
    static func allPacks(customPacks: [CustomGlossaryPack] = []) -> [GlossaryPreset] {
        customPacks.map { $0.asPreset() } + all
    }

    static func presets(in category: GlossaryCategory, customPacks: [CustomGlossaryPack] = []) -> [GlossaryPreset] {
        if category == .custom {
            return customPacks.map { $0.asPreset() }
        }
        return all.filter { $0.category == category }
    }

    static func preset(withID id: String, customPacks: [CustomGlossaryPack] = []) -> GlossaryPreset? {
        allPacks(customPacks: customPacks).first { $0.id == id }
    }

    static func parseOrderedMappings(from entriesText: String) -> [(key: String, value: String)] {
        var result: [(key: String, value: String)] = []
        for rawLine in entriesText.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#"),
                  let eqIdx = line.firstIndex(of: "=") else { continue }
            let key = line[..<eqIdx].trimmingCharacters(in: .whitespaces)
            let val = line[line.index(after: eqIdx)...].trimmingCharacters(in: .whitespaces)
            if !key.isEmpty && !val.isEmpty {
                result.append((key, val))
            }
        }
        return result
    }

    static func entriesToMappings(_ entriesText: String) -> [String: String] {
        var dict: [String: String] = [:]
        for pair in parseOrderedMappings(from: entriesText) {
            dict[pair.key] = pair.value
        }
        return dict
    }

    static func mappingsToEntries(_ mappings: [String: String]) -> String {
        mappings
            .filter { !$0.key.trimmingCharacters(in: .whitespaces).isEmpty && !$0.value.trimmingCharacters(in: .whitespaces).isEmpty }
            .sorted { $0.key.localizedCaseInsensitiveCompare($1.key) == .orderedAscending }
            .map { "\($0.key.trimmingCharacters(in: .whitespaces)) = \($0.value.trimmingCharacters(in: .whitespaces))" }
            .joined(separator: "\n")
    }

    static func deduplicateTerms(_ terms: [String], limit: Int = 100) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for raw in terms {
            let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty else { continue }
            let lower = clean.lowercased()
            if seen.insert(lower).inserted {
                out.append(clean)
                if out.count >= limit { break }
            }
        }
        return out
    }

    static func extractPriorityAsrTerms(from orderedMappings: [(key: String, value: String)], maxTerms: Int = 100) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for pair in orderedMappings {
            let parts = pair.key.split(separator: "/").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            for part in parts {
                let lower = part.lowercased()
                if seen.insert(lower).inserted {
                    out.append(part)
                    if out.count >= maxTerms { return out }
                }
            }
        }
        return out
    }

    /// Priority order for the 100-term ASR customVocabulary budget:
    /// 1. Live inline corrections / custom terms
    /// 2. User's custom packs
    /// 3. Selected group-specific packs (NMIXX, CORTIS, aespa, etc.)
    /// 4. General K-pop terms fill only remaining slots so they NEVER crowd out group/member names!
    static func buildCombinedGlossaryPayload(
        selectedPresetIDs: Set<String>,
        customPacks: [CustomGlossaryPack] = [],
        customTerms: String = "",
        maxAsrTerms: Int = 100
    ) -> CombinedGlossaryPayload {
        let allAvailable = allPacks(customPacks: customPacks)
        let selectedPacks = allAvailable.filter { selectedPresetIDs.contains($0.id) }
        let customSelected = selectedPacks.filter { $0.category == .custom }
        let groupSelected = selectedPacks.filter { $0.category != .custom && $0.id != "kpop-general" }
        let generalSelected = selectedPacks.filter { $0.id == "kpop-general" }

        let customOrdered = parseOrderedMappings(from: customTerms)
        var asrTerms: [String] = []
        var seen = Set<String>()

        func appendAsr(_ list: [String]) {
            for item in list {
                if asrTerms.count >= maxAsrTerms { return }
                let lower = item.lowercased()
                if seen.insert(lower).inserted {
                    asrTerms.append(item)
                }
            }
        }

        appendAsr(extractPriorityAsrTerms(from: customOrdered, maxTerms: maxAsrTerms))
        for pack in customSelected { appendAsr(pack.priorityAsrTerms) }
        for pack in groupSelected { appendAsr(pack.priorityAsrTerms) }
        for pack in generalSelected { appendAsr(pack.priorityAsrTerms) }

        var combinedMappings: [String: String] = [:]
        for pack in generalSelected {
            for (k, v) in pack.mappings { combinedMappings[k] = v }
        }
        for pack in groupSelected {
            for (k, v) in pack.mappings { combinedMappings[k] = v }
        }
        for pack in customSelected {
            for (k, v) in pack.mappings { combinedMappings[k] = v }
        }
        for pair in customOrdered {
            combinedMappings[pair.key] = pair.value
        }

        return CombinedGlossaryPayload(priorityAsrTerms: asrTerms, mappings: combinedMappings)
    }

    // MARK: - Weverse Slug & YouTube Title Auto-Detection (Guarded Against Bare "Idle" False Positives)

    private static let detectAliases: [String: [String]] = [
        "nmixx": ["nmixx", "엔믹스"],
        "aespa": ["aespa", "에스파"],
        "illit": ["illit", "아일릿"],
        "newjeans": ["newjeans", "njz", "뉴진스"],
        "itzy": ["itzy", "있지"],
        "idle": ["gidle", "(g)i-dle", "i-dle", "여자아이들", "아이들"],
        "babymonster": ["babymonster", "baby monster", "베이비몬스터", "베몬"],
        "ive": ["ive", "아이브"],
        "lesserafim": ["lesserafim", "le sserafim", "르세라핌"],
        "twice": ["twice", "트와이스"],
        "blackpink": ["blackpink", "black pink", "블랙핑크", "블핑"],
        "redvelvet": ["redvelvet", "red velvet", "레드벨벳"],
        "kissoflife": ["kissoflife", "kiss of life", "키스오브라이프", "키오프"],
        "fromis9": ["fromis9", "fromis_9", "fromis 9", "프로미스나인"],
        "stayc": ["stayc", "스테이씨"],
        "kep1er": ["kep1er", "kepler", "케플러"],
        "izna": ["izna", "이즈나"],
        "meovv": ["meovv", "미야오"],
        "hearts2hearts": ["hearts2hearts", "h2h", "하츠투하츠"],
        "enhypen": ["enhypen", "엔하이픈"],
        "seventeen": ["seventeen", "svt", "세븐틴"],
        "straykids": ["straykids", "stray kids", "스트레이키즈", "스키즈"],
        "bts": ["bts", "bangtan", "방탄소년단", "방탄"],
        "txt": ["txt", "tomorrowxtogether", "tomorrow x together", "투바투"],
        "riize": ["riize", "라이즈"],
        "cortis": ["cortis", "코르티스"],
        "zerobaseone": ["zerobaseone", "zb1", "제로베이스원", "제베원"],
        "boynextdoor": ["boynextdoor", "boy next door", "bnd", "보이넥스트도어", "보넥도"],
        "tws": ["tws", "투어스"],
        "nctwish": ["nctwish", "nct wish", "엔시티 위시", "엔시티위시"],
        "nctdream": ["nctdream", "nct dream", "엔시티 드림", "엔시티드림"],
        "ateez": ["ateez", "에이티즈"],
        "treasure": ["treasure", "트레저"],
        "monstax": ["monstax", "monsta x", "몬스타엑스"],
        "shinee": ["shinee", "샤이니"],
        "day6": ["day6", "데이식스"]
    ]

    private static func normalizeForMatch(_ text: String) -> String {
        let lower = text.lowercased()
        let allowed = lower.unicodeScalars.filter { scalar in
            let v = scalar.value
            let isAsciiAlnum = (v >= 0x30 && v <= 0x39) || (v >= 0x61 && v <= 0x7a)
            let isHangul = (v >= 0x3131 && v <= 0x318e) || (v >= 0xac00 && v <= 0xd7a3)
            let isCJK = (v >= 0x4e00 && v <= 0x9fff)
            return isAsciiAlnum || isHangul || isCJK
        }
        return String(String.UnicodeScalarView(allowed))
    }

    private static func isShortAsciiToken(_ text: String) -> Bool {
        guard text.count >= 2 && text.count <= 3 else { return false }
        return text.unicodeScalars.allSatisfy { s in
            (s.value >= 0x30 && s.value <= 0x39) || (s.value >= 0x41 && s.value <= 0x5a) || (s.value >= 0x61 && s.value <= 0x7a)
        }
    }

    private static func matchesWordBoundary(pattern: String, in lowerText: String) -> Bool {
        let escaped = NSRegularExpression.escapedPattern(for: pattern.lowercased())
        let regexStr = "(^|[^a-z0-9])\(escaped)([^a-z0-9]|$)"
        guard let regex = try? NSRegularExpression(pattern: regexStr, options: [.caseInsensitive]) else {
            return false
        }
        let range = NSRange(lowerText.startIndex..<lowerText.endIndex, in: lowerText)
        return regex.firstMatch(in: lowerText, options: [], range: range) != nil
    }

    /// Detects matching built-in or custom glossary pack IDs from a Weverse URL slug
    /// or YouTube page title. Never returns `kpop-general`.
    static func detectMatchingPresetIDs(
        urlString: String?,
        title: String?,
        customPacks: [CustomGlossaryPack] = []
    ) -> [String] {
        var matchedIDs: [String] = []
        var matchedSet = Set<String>()
        let packs = allPacks(customPacks: customPacks).filter { $0.id != "kpop-general" }

        var weverseSlug = ""
        if let rawURL = urlString, let parsed = URL(string: rawURL),
           let host = parsed.host?.lowercased(), host.hasSuffix("weverse.io") {
            let parts = parsed.pathComponents.filter { $0 != "/" && !$0.isEmpty }
            let ignored: Set<String> = ["more", "notice", "account", "search", "shop"]
            if let first = parts.first, !ignored.contains(first.lowercased()) {
                weverseSlug = normalizeForMatch(first)
            }
        }

        let cleanTitle = title ?? ""
        let titleNorm = normalizeForMatch(cleanTitle)
        let titleLower = cleanTitle.lowercased()

        for pack in packs {
            let explicitAliases = detectAliases[pack.id]
            let titleCandidates: [String]
            if let explicitAliases {
                titleCandidates = explicitAliases
            } else {
                var cands = [pack.id, pack.name]
                if pack.priorityAsrTerms.count > 0 && pack.priorityAsrTerms[0].count >= 2 {
                    cands.append(pack.priorityAsrTerms[0])
                }
                if pack.priorityAsrTerms.count > 1 && pack.priorityAsrTerms[1].count >= 2 {
                    cands.append(pack.priorityAsrTerms[1])
                }
                titleCandidates = cands
            }
            let slugCandidates = [pack.id] + titleCandidates

            var isMatch = false
            if !weverseSlug.isEmpty {
                for cand in slugCandidates {
                    let candNorm = normalizeForMatch(cand)
                    guard candNorm.count >= 2 else { continue }
                    if weverseSlug == candNorm || (weverseSlug.contains(candNorm) && candNorm.count >= 3) {
                        isMatch = true
                        break
                    }
                }
            }

            if !isMatch && !titleNorm.isEmpty {
                for cand in titleCandidates {
                    let trimmed = cand.trimmingCharacters(in: .whitespacesAndNewlines)
                    let candNorm = normalizeForMatch(trimmed)
                    guard candNorm.count >= 2 else { continue }

                    if isShortAsciiToken(trimmed) {
                        if matchesWordBoundary(pattern: trimmed, in: titleLower) {
                            isMatch = true
                            break
                        }
                    } else if trimmed.contains("-") || trimmed.contains("(") || trimmed.contains(")") {
                        if matchesWordBoundary(pattern: trimmed, in: titleLower) {
                            isMatch = true
                            break
                        }
                    } else if titleNorm.contains(candNorm) {
                        isMatch = true
                        break
                    }
                }
            }

            if isMatch && matchedSet.insert(pack.id).inserted {
                matchedIDs.append(pack.id)
            }
        }

        return matchedIDs
    }

    // MARK: - 37 Curated Rich Packs (1 General [67 terms] + 19 Girl Groups + 17 Boy Groups)

    static let all: [GlossaryPreset] = [
        // 通用 (1)
        GlossaryPreset(
            id: "kpop-general",
            name: "通用用語",
            category: .general,
            entries: """
            Weverse / 위버스 = Weverse
            Bubble / 버블 = Bubble
            Phoning / 포닝 = Phoning
            Fromm / 프롬 = Fromm
            라이브 / 라방 / 위버스 라이브 = 直播
            보이스 라이브 / 보라 = 語音直播
            소통 = 互動聊天
            본방사수 = 死守本放
            먹방 = 吃播
            눕방 = 躺播
            브이로그 / Vlog = Vlog
            언박싱 = 開箱
            겟레디윗미 / GRWM = GRWM（邊準備邊聊）
            컴백 / comeback = 回歸
            타이틀곡 = 主打歌
            수록곡 = 收錄曲
            선공개곡 = 先行曲
            티저 = 預告
            하이라이트 메들리 / 하메 = 亮點試聽
            뮤비 / MV = MV
            음방 / 음악방송 = 打歌節目
            사전녹화 / 사녹 = 預錄
            생방 / 생방송 = 現場直播
            공방 = 公開放送
            앙코르 / 앵콜 = 安可
            직캠 = 直拍
            챌린지 = 舞蹈挑戰
            안무 = 編舞
            초동 = 首週銷量
            음원 = 音源
            1위 공약 = 一位公約
            팬싸 / 팬사인회 = 簽售會
            영통팬싸 / 영통 = 視訊簽售
            팬미팅 = 見面會
            팬콘 = Fan-Con
            월드투어 / 월투 = 世界巡演
            단콘 = 專場演唱會
            사운드체크 / 사첵 = 彩排（Soundcheck）
            응원봉 = 應援棒
            응원법 / 떼창 = 應援口號／大合唱
            포카 / 포토카드 = 小卡
            굿즈 / MD = 周邊
            시즌그리팅 / 시그 = 年曆（Season's Greetings）
            리더 = 隊長
            막내 = 忙內
            맏언니 / 맏형 = 大姐／大哥
            연습실 = 練習室
            숙소 = 宿舍
            대기실 = 待機室
            스케줄 = 行程
            헤메코 = 妝造
            사복 = 私服
            화보 = 畫報
            스포 / 스포일러 = 劇透
            입덕 / 탈덕 = 入坑／脫粉
            최애 / 차애 = 本命／副命
            덕질 = 追星
            주접 = 彩虹屁
            TMI = TMI
            OOTD = OOTD
            대박 = 超讚
            킹받네 = 好氣又好笑
            레전드 = 神級
            갓벽 = 完美
            폼 미쳤다 = 狀態超神
            찢었다 = 炸翻全場
            실트 = 趨勢熱搜
            """
        ),

        // MARK: - 女團 (19)
        GlossaryPreset(
            id: "nmixx",
            name: "NMIXX",
            category: .girlGroups,
            entries: """
            NMIXX / 엔믹스 = NMIXX
            NSWER / 엔써 = NSWER（NMIXX 粉絲名，切勿誤聽成 ENGENE）
            Lily / 릴리 / 박진 / 릴황 = Lily（莉莉）
            Haewon / 해원 / 오해원 / 농담곰 = 海嫄
            Sullyoon / 설윤 / 설윤아 / 아기사슴 = 薛侖
            BAE / 배이 / 배진솔 / 진솔 = Bae（裴真率）
            Jiwoo / 지우 / 김지우 / 쭈 = 智友
            Kyujin / 규진 / 장규진 / 규지니 = 圭珍
            SQU4D / 스쿼드 = SQU4D（JYP 四本部）
            MIXXSTICK / 믹스틱 = 應援棒（MIXXSTICK）
            MIXXPOP / 믹스팝 = MIXXPOP（拼接曲風）
            MIXXTOPIA / 믹스토피아 = MIXXTOPIA（世界觀）
            PICK NMIXX / 픽엔믹스 = PICK NMIXX（團綜）
            O.O / 오오 = O.O（出道曲）
            DICE / 다이스 = DICE
            Love Me Like This / 럽미라디 = Love Me Like This
            DASH / 대시 = DASH
            See that? / 별별별 = See that?（별별별）
            KNOW ABOUT ME = KNOW ABOUT ME
            외모 체크 = 外貌檢查（海嫄代表梗）
            """
        ),
        GlossaryPreset(
            id: "aespa",
            name: "aespa",
            category: .girlGroups,
            entries: """
            aespa / 에스파 = aespa
            MY / 마이 = MY（aespa 粉絲名）
            Karina / 카리나 / 유지민 / 리나 = Karina
            Giselle / 지젤 / 김애리 / 애리 = Giselle
            Winter / 윈터 / 김민정 / 민정 = Winter
            Ningning / 닝닝 / 닝이줘 = 寧寧
            KWANGYA / 광야 = 曠野（KWANGYA）
            nævis / 나이비스 = nævis
            æ-aespa / 아이 에스파 = æ-aespa（虛擬分身）
            SYNK / 싱크 = SYNK（演唱會／世界觀）
            쇠맛 = 鐵味（aespa 代表風格）
            Black Mamba / 블랙맘바 = Black Mamba
            Next Level / 넥스트 레벨 = Next Level
            Savage / 새비지 = Savage
            Spicy / 스파이시 = Spicy
            Drama / 드라마 = Drama
            Supernova / 수퍼노바 = Supernova
            Armageddon / 아마겟돈 = Armageddon
            Whiplash / 위플래시 = Whiplash
            """
        ),
        GlossaryPreset(
            id: "illit",
            name: "ILLIT",
            category: .girlGroups,
            entries: """
            ILLIT / 아일릿 = ILLIT
            GLLIT / 글릿 = GLLIT（ILLIT 粉絲名）
            Yunah / 윤아 / 노윤아 = Yunah（玧我）
            Minju / 민주 / 박민주 = Minju（慜柱）
            Moka / 모카 / 사카이 모카 = Moka
            Wonhee / 원희 / 이원희 = Wonhee（沅禧）
            Iroha / 이로하 / 로하 = Iroha
            BELIFT LAB / 빌리프랩 = BELIFT LAB
            SUPER ILLIT / 슈퍼 아일릿 = SUPER ILLIT（團綜）
            아일릿의 밤 / The Night of ILLIT = ILLIT 之夜（團綜）
            SUPER REAL ME = SUPER REAL ME（出道迷你專）
            I'LL LIKE YOU = I'LL LIKE YOU
            Magnetic / 마그네틱 = Magnetic
            Lucky Girl Syndrome / 럭키 걸 신드롬 = Lucky Girl Syndrome
            Cherish (My Love) / 체리시 = Cherish (My Love)
            Tick-Tack / 틱택 = Tick-Tack
            Almond Chocolate / 아몬드 초콜릿 = Almond Chocolate
            """
        ),
        GlossaryPreset(
            id: "newjeans",
            name: "NewJeans",
            category: .girlGroups,
            entries: """
            NewJeans / 뉴진스 / NJZ = NewJeans
            Bunnies / 버니즈 / 토끼 = Bunnies（粉絲名）
            Minji / 민지 / 김민지 = Minji
            Hanni / 하니 / 팜하니 = Hanni
            Danielle / 다니엘 / 모지혜 / 다니 = Danielle
            Haerin / 해린 / 강해린 / 아기고양이 = Haerin
            Hyein / 혜인 / 이혜인 = Hyein
            Binky Bong / 빙키봉 = 應援棒（Binky Bong）
            Phoning / 포닝 = Phoning（專屬互動 App）
            Jeans' ZINE / 진즈진 = Jeans' ZINE（團綜）
            Light Jeans / 라이트 진스 = Light Jeans（花絮）
            Attention / 어텐션 = Attention
            Hype Boy / 하입보이 = Hype Boy
            Ditto / 디토 = Ditto
            OMG = OMG
            Super Shy / 슈퍼샤이 = Super Shy
            ETA = ETA
            How Sweet / 하우스윗 = How Sweet
            Bubble Gum / 버블검 = Bubble Gum
            Supernatural / 슈퍼내추럴 = Supernatural
            """
        ),
        GlossaryPreset(
            id: "itzy",
            name: "ITZY",
            category: .girlGroups,
            entries: """
            ITZY / 있지 = ITZY
            MIDZY / 믿지 = MIDZY（ITZY 粉絲名）
            Yeji / 예지 / 황예지 / 옞덩 = 禮志
            Lia / 리아 / 최지수 = Lia
            Ryujin / 류진 / 신류진 / 류땡 = 留眞
            Chaeryeong / 채령 / 이채령 = 彩領
            Yuna / 유나 / 신유나 / 유나찡 = 有娜
            Light Ring / 라이트링 = 應援環（Light Ring）
            TWINZY / 트윈지 = TWINZY（官方角色）
            IT'Z PLAYTIME / 있지의 플레이타임 = IT'Z PLAYTIME（團綜）
            CSI / 코드네임 시크릿 있지 = CSI（團綜）
            DALLA DALLA / 달라달라 = DALLA DALLA
            WANNABE / 워너비 = WANNABE
            Not Shy / 낫샤이 = Not Shy
            LOCO / 로꼬 = LOCO
            SNEAKERS / 스니커즈 = SNEAKERS
            CAKE / 케이크 = CAKE
            UNTOUCHABLE / 언터처블 = UNTOUCHABLE
            GOLD / 골드 = GOLD
            """
        ),
        GlossaryPreset(
            id: "idle",
            name: "i-dle",
            category: .girlGroups,
            entries: """
            i-dle / (G)I-DLE / 아이들 / 여자아이들 = i-dle
            NEVERLAND / 네버랜드 / 네버버 = NEVERLAND（粉絲名）
            Miyeon / 미연 / 조미연 / 면 = 薇娟
            Minnie / 민니 / 니차 = Minnie
            Soyeon / 소연 / 전소연 = 小娟
            Yuqi / 우기 / 송우기 = 雨琦
            Shuhua / 슈화 / 예슈화 = 舒華
            CUBE / 큐브 = CUBE 娛樂
            Neverbong / 네버봉 = 應援棒（Neverbong）
            I-TALK / 아이톡 = I-TALK（官方花絮）
            네버엔딩 네버랜드 = Never-ending Neverland（團綜）
            LATATA / 라타타 = LATATA
            TOMBOY / 톰보이 = TOMBOY
            Nxde / 누드 = Nxde
            Queencard / 퀸카 = Queencard
            Super Lady / 슈퍼레이디 = Super Lady
            나는 아픈 건 딱 질색이니까 / 아딱질 / Fate = Fate（我超討厭生病）
            Klaxon / 클락션 = Klaxon
            """
        ),
        GlossaryPreset(
            id: "babymonster",
            name: "BABYMONSTER",
            category: .girlGroups,
            entries: """
            BABYMONSTER / 베이비몬스터 / 베몬 = BABYMONSTER
            MONSTIEZ / 몬스티즈 = MONSTIEZ（粉絲名）
            Ruka / 루카 / 카와이 루카 = Ruka
            Pharita / 파리타 / 리타 = Pharita
            Asa / 아사 / 에나미 아사 = Asa
            Ahyeon / 아현 / 정아현 = Ahyeon（雅譞）
            Rami / 라미 / 신하람 / 하람 = Rami
            Rora / 로라 / 이다인 / 다인 = Rora
            Chiquita / 치키타 / 캔니 = Chiquita
            YG / 와이지 = YG 娛樂
            BAEMON TV / 베몬TV = BAEMON TV（團綜）
            BATTER UP / 배러업 = BATTER UP
            SHEESH / 쉬시 = SHEESH
            LIKE THAT / 라익댓 = LIKE THAT
            FOREVER / 포에버 = FOREVER
            DRIP / 드립 = DRIP
            CLIK CLAK / 클릭클락 = CLIK CLAK
            """
        ),
        GlossaryPreset(
            id: "ive",
            name: "IVE",
            category: .girlGroups,
            entries: """
            IVE / 아이브 = IVE
            DIVE / 다이브 = DIVE（IVE 粉絲名）
            Yujin / 안유진 / 유진 / 댕댕이 = 安俞真
            Gaeul / 가을 / 김가을 = 秋天
            Rei / 레이 / 나오이 레이 = Rei
            Wonyoung / 장원영 / 원영 = 張員瑛
            Liz / 리즈 / 김지원 = Liz
            Leeseo / 이서 / 이현서 = 李瑞
            Starship / 스타쉽 = Starship 娛樂
            1,2,3 IVE = 1,2,3 IVE（團綜）
            ELEVEN / 일레븐 = ELEVEN
            LOVE DIVE / 러브다이브 = LOVE DIVE
            After LIKE / 애프터 라이크 = After LIKE
            Kitsch / 키치 = Kitsch
            I AM / 아이엠 = I AM
            Baddie / 배디 = Baddie
            HEYA / 해야 = HEYA
            REBEL HEART / 레블하트 = REBEL HEART
            """
        ),
        GlossaryPreset(
            id: "lesserafim",
            name: "LE SSERAFIM",
            category: .girlGroups,
            entries: """
            LE SSERAFIM / 르세라핌 / 핌 = LE SSERAFIM
            FEARNOT / 피어나 = FEARNOT（粉絲名）
            Sakura / 사쿠라 / 꾸라 = 咲良
            Chaewon / 김채원 / 채원 / 쌈무 = 金采源
            Yunjin / 허윤진 / 윤진 / 제니퍼 = 許允眞
            Kazuha / 카즈하 / 즈하 = 一葉
            Eunchae / 홍은채 / 은채 / 만채 = 洪恩採
            SOURCE MUSIC / 쏘스뮤직 = SOURCE MUSIC
            LENIVERSE / 르니버스 = LENIVERSE（團綜）
            FIMLOG / 핌로그 = FIMLOG（花絮）
            FEARLESS / 피어리스 = FEARLESS
            ANTIFRAGILE / 안티프래자일 = ANTIFRAGILE
            UNFORGIVEN / 언포기븐 = UNFORGIVEN
            Perfect Night / 퍼펙트 나이트 = Perfect Night
            EASY / 이지 = EASY
            CRAZY / 크레이지 = CRAZY
            HOT / 핫 = HOT
            """
        ),
        GlossaryPreset(
            id: "twice",
            name: "TWICE",
            category: .girlGroups,
            entries: """
            TWICE / 트와이스 = TWICE
            ONCE / 원스 = ONCE（TWICE 粉絲名）
            Nayeon / 나연 / 임나연 = 娜璉
            Jeongyeon / 정연 / 유정연 = 定延
            Momo / 모모 / 히라이 모모 = Momo
            Sana / 사나 / 미나토자키 사나 = Sana
            Jihyo / 지효 / 박지효 = 志效
            Mina / 미나 / 묘이 미나 = Mina
            Dahyun / 다현 / 김다현 = 多賢
            Chaeyoung / 채영 / 손채영 = 彩瑛
            Tzuyu / 쯔위 / 저우쯔위 = 子瑜
            MISAMO / 미사모 = MISAMO（小分隊）
            Candybong / 캔디봉 = Candybong（應援棒）
            TIME TO TWICE / 티투트 = TIME TO TWICE（團綜）
            Cheer Up / 치어업 = Cheer Up
            TT / 티티 = TT
            FANCY / 팬시 = FANCY
            Feel Special = Feel Special
            Talk that Talk = Talk that Talk
            Strategy = Strategy
            """
        ),
        GlossaryPreset(
            id: "blackpink",
            name: "BLACKPINK",
            category: .girlGroups,
            entries: """
            BLACKPINK / 블랙핑크 / 블핑 = BLACKPINK
            BLINK / 블링크 = BLINK（粉絲名）
            Jisoo / 지수 / 김지수 = Jisoo
            Jennie / 제니 / 김제니 / 젠득이 = Jennie
            Rosé / Rose / 로제 / 박채영 = Rosé
            Lisa / 리사 = Lisa
            뿅봉 / Pyongbong = 應援棒（鎚子棒）
            DDU-DU DDU-DU / 뚜두뚜두 = DDU-DU DDU-DU
            Kill This Love = Kill This Love
            How You Like That = How You Like That
            Pink Venom / 핑크베놈 = Pink Venom
            Shut Down / 셧다운 = Shut Down
            APT. / 아파트 = APT.
            """
        ),
        GlossaryPreset(
            id: "redvelvet",
            name: "Red Velvet",
            category: .girlGroups,
            entries: """
            Red Velvet / 레드벨벳 / 레벨 = Red Velvet
            ReVeluv / 레베럽 / 러비 = ReVeluv（粉絲名）
            Irene / 아이린 / 배주현 / 배추 = Irene
            Seulgi / 슬기 / 강슬기 / 곰돌이 = Seulgi（瑟琪）
            Wendy / 웬디 / 손승완 = Wendy
            Joy / 조이 / 박수영 = Joy
            Yeri / 예리 / 김예림 / 림 = Yeri
            김만봉 / Kimmanbong = 應援棒
            레벨업 프로젝트 / Level Up Project = Level Up Project（團綜）
            Red Flavor / 빨간 맛 = 紅色味道（Red Flavor）
            Bad Boy = Bad Boy
            Psycho / 사이코 = Psycho
            Feel My Rhythm = Feel My Rhythm
            Cosmic / 코스믹 = Cosmic
            """
        ),
        GlossaryPreset(
            id: "kissoflife",
            name: "KISS OF LIFE",
            category: .girlGroups,
            entries: """
            KISS OF LIFE / 키스 오브 라이프 / 키오프 = KISS OF LIFE
            KISSY / 키씨 = KISSY（粉絲名）
            Julie / 쥴리 / 한줄리 = Julie
            Natty / 나띠 = Natty
            Belle / 벨 / 심혜원 = Belle
            Haneul / 하늘 / 이하늘 = Haneul（天空）
            S2 / 에스투 = S2 娛樂
            Shhh / 쉿 = Shhh
            Midas Touch = Midas Touch
            Sticky / 스티키 = Sticky
            Igloo / 이글루 = Igloo
            Get Loud = Get Loud
            """
        ),
        GlossaryPreset(
            id: "fromis9",
            name: "fromis_9",
            category: .girlGroups,
            entries: """
            fromis_9 / 프로미스나인 / 프미나 = fromis_9
            flover / 플로버 = flover（fromis_9 粉絲名）
            Song Hayoung / 하영 / 송하영 = 宋河英
            Park Jiwon / 지원 / 박지원 = 朴池原
            Lee Chaeyoung / 채영 / 이채영 = 李采映
            Lee Nagyung / 나경 / 이나경 = 李娜炅
            Baek Jiheon / 지헌 / 백지헌 = 白知憲
            ASND / 어센드 = ASND
            채널나인 / CHANNEL_9 = CHANNEL_9（團綜）
            DM / 디엠 = DM
            Stay This Way = Stay This Way
            #menow = #menow
            Supersonic / 수퍼소닉 = Supersonic
            """
        ),
        GlossaryPreset(
            id: "stayc",
            name: "STAYC",
            category: .girlGroups,
            entries: """
            STAYC / 스테이씨 = STAYC
            SWITH / 스윗 = SWITH（STAYC 粉絲名）
            Sumin / 수민 / 배수민 = 秀珉
            Sieun / 시은 / 박시은 = 蒔恩
            Isa / 아이사 / 이채영 = Isa
            Seeun / 세은 / 윤세은 = 勢銀
            Yoon / 윤 / 심자윤 = Yoon
            J / 재이 / 장예은 = J
            High Up / 하이업 = High Up 娛樂
            ASAP / 에이셉 = ASAP
            STEREOTYPE / 색안경 = STEREOTYPE（色眼鏡）
            RUN2U / 런투유 = RUN2U
            Teddy Bear / 테디베어 = Teddy Bear
            Bubble / 버블 = Bubble
            Cheeky Icy Thang = Cheeky Icy Thang
            """
        ),
        GlossaryPreset(
            id: "kep1er",
            name: "Kep1er",
            category: .girlGroups,
            entries: """
            Kep1er / 케플러 = Kep1er
            Kep1ian / 케플리안 = Kep1ian（Kep1er 粉絲名）
            Yujin / 유진 / 최유진 = 崔有眞
            Xiaoting / 샤오팅 / 션샤오팅 = 沈小婷
            Chaehyun / 채현 / 김채현 = 金采炫
            Dayeon / 다연 / 김다연 = 金多娟
            Hikaru / 히카루 / 에자키 히카루 = 江崎光
            Huening Bahiyyih / 휴닝바히에 / 바히에 / 히에 = 休寧巴伊葉
            WAKEONE / 웨이크원 = WAKEONE
            WA DA DA / 와다다 = WA DA DA
            Up! = Up!
            Giddy = Giddy
            Shooting Star = Shooting Star
            TIPI-TAP = TIPI-TAP
            """
        ),
        GlossaryPreset(
            id: "izna",
            name: "izna",
            category: .girlGroups,
            entries: """
            izna / 이즈나 = izna
            naya / 나야 = naya（izna 粉絲名）
            Mai / 마이 / 토미오카 마이 = Mai
            Bang Jeemin / 방지민 / 지민 = 方智玟
            Koko / 코코 / 나라이 코코 = Koko
            Ryu Sarang / 유사랑 / 사랑 = 劉思朗
            Choi Jungeun / 최정은 / 정은 = 崔庭銀
            Jeong Saebi / 정세비 / 세비 = Saebi
            WAKEONE / 웨이크원 = WAKEONE
            I-LAND 2 / 아이랜드2 = I-LAND 2
            IZNA / 이즈나 = IZNA（出道曲）
            TIMEBOMB = TIMEBOMB
            SIGN = SIGN
            """
        ),
        GlossaryPreset(
            id: "meovv",
            name: "MEOVV",
            category: .girlGroups,
            entries: """
            MEOVV / 미야오 = MEOVV
            PAWMPAWM / 폼폼 = PAWMPAWM（MEOVV 粉絲名）
            Sooin / 수인 / 김수인 = 秀仁（Sooin）
            Gawon / 가원 / 이가원 / 클로이 = 佳媛（Gawon）
            Anna / 안나 / 다나카 안나 = Anna（安娜）
            Narin / 나린 = 娜琳（Narin）
            Ella / 엘라 / 엘라 그로스 = Ella（艾拉）
            THEBLACKLABEL / 더블랙레이블 = THEBLACKLABEL
            MEOW / 미야오 = MEOW（出道曲）
            TOXIC / 톡식 = TOXIC
            BODY / 바디 = BODY
            HANDS UP = HANDS UP
            """
        ),
        GlossaryPreset(
            id: "hearts2hearts",
            name: "Hearts2Hearts",
            category: .girlGroups,
            entries: """
            Hearts2Hearts / 하츠투하츠 / H2H = Hearts2Hearts
            S2U / 하츄 / Hachu = S2U（하츄，Hearts2Hearts 粉絲名）
            Jiwoo / 지우 / 최지우 = 智友（Jiwoo）
            Carmen / 카르멘 = Carmen（卡門）
            Yuha / 유하 / 유하람 = Yuha（柳哈藍）
            Stella / 스텔라 = Stella
            Juun / 주은 / 김주은 = Juun（金主恩）
            A-na / 에이나 / 노유나 = A-na（盧俞娜）
            Ian / 이안 / 정이안 = Ian（鄭伊安）
            Ye-on / 예온 / 김나연 = Ye-on（金娜妍）
            SM / 에스엠 = SM 娛樂
            The Chase / 더 체이스 = The Chase（出道曲）
            Butterflies = Butterflies
            """
        ),

        // MARK: - 男團 (17)
        GlossaryPreset(
            id: "enhypen",
            name: "ENHYPEN",
            category: .boyGroups,
            entries: """
            ENHYPEN / 엔하이픈 = ENHYPEN
            ENGENE / 엔진 = ENGENE（ENHYPEN 粉絲名）
            Jungwon / 정원 / 양정원 / 양리더 = 禎元
            Heeseung / 희승 / 이희승 = 羲承
            Jay / 제이 / 박종성 / 종성 = Jay
            Jake / 제이크 / 심재윤 / 재윤 = Jake
            Sunghoon / 성훈 / 박성훈 = 成訓
            Sunoo / 선우 / 김선우 = 善禹
            Ni-ki / 니키 / 니시무라 리키 = Ni-ki
            BELIFT LAB / 빌리프랩 = BELIFT LAB
            ENGENE Bong / 엔진봉 = 應援棒（ENGENE Bong）
            EN-O'CLOCK / 엔어클락 = EN-O'CLOCK（團綜）
            EN-TER key / 엔터키 = EN-TER key（花絮）
            Given-Taken / 기븐테이큰 = Given-Taken
            Drunk-Dazed / 드렁크데이즈드 = Drunk-Dazed
            FEVER / 피버 = FEVER
            Polaroid Love / 폴라로이드 러브 = Polaroid Love
            Bite Me / 바이트미 = Bite Me
            Sweet Venom / 스윗베놈 = Sweet Venom
            XO (Only If You Say Yes) = XO
            Brought The Heat Back = Brought The Heat Back
            """
        ),
        GlossaryPreset(
            id: "seventeen",
            name: "SEVENTEEN",
            category: .boyGroups,
            entries: """
            SEVENTEEN / 세븐틴 / 셉틴 = SEVENTEEN
            CARAT / 캐럿 = 克拉（CARAT）
            S.Coups / 에스쿱스 / 최승철 / 승철 = S.Coups
            Jeonghan / 정한 / 윤정한 = 淨漢
            Joshua / 조슈아 / 홍지수 / 슈아 = Joshua
            Jun / 준 / 문준휘 / 준휘 = Jun
            Hoshi / 호시 / 권순영 / 순영 / 호랑해 = Hoshi（虎浪嘿）
            Wonwoo / 원우 / 전원우 / 워누 = 圓佑
            Woozi / 우지 / 이지훈 / 지훈 = Woozi
            The8 / 디에잇 / 서명호 / 명호 = The8
            Mingyu / 민규 / 김민규 = 珉奎
            DK / 도겸 / 이석민 / 석민 = DK
            Seungkwan / 승관 / 부승관 / 뿌 = 勝寛
            Vernon / 버논 / 최한솔 / 한솔 = Vernon
            Dino / 디노 / 이찬 / 찬 = Dino
            PLEDIS / 플레디스 = PLEDIS
            캐럿봉 / Carat Bong = 克拉棒（應援棒）
            부석순 / BSS = 夫碩順（小分隊）
            힙합팀 / 보컬팀 / 퍼포먼스팀 = 嘻哈隊／主唱隊／表演隊
            고잉 세븐틴 / 고세 / GOING SEVENTEEN = GOING SEVENTEEN（團綜）
            아낀다 / 아주 NICE / 아주나이스 = 珍惜／VERY NICE
            손오공 / Super = 孫悟空（Super）
            음악의 신 = 音樂之神
            MAESTRO / 마에스트로 = MAESTRO
            """
        ),
        GlossaryPreset(
            id: "straykids",
            name: "Stray Kids",
            category: .boyGroups,
            entries: """
            Stray Kids / 스트레이 키즈 / 스키즈 = Stray Kids
            STAY / 스테이 = STAY（粉絲名）
            Bang Chan / 방찬 / 찬 / 크리스 = 方燦
            Lee Know / 리노 / 이민호 / 민호 = Lee Know
            Changbin / 창빈 / 서창빈 / 돼끼 = 彰彬
            Hyunjin / 현진 / 황현진 = 鉉辰
            Han / 한 / 한지성 / 지성 / 쿼카 = Han
            Felix / 필릭스 / 이용복 / 용복 / 릭스 = Felix
            Seungmin / 승민 / 김승민 = 昇玟
            I.N / 아이엔 / 양정인 / 정인 / 아기빵 = I.N
            3RACHA / 쓰리라차 = 3RACHA（製作小分隊）
            SKZOO / 스키주 = SKZOO（官方動物角色）
            나침봉 / Nachimbong = 指南針應援棒（Nachimbong）
            SKZ CODE / 스키즈 코드 = SKZ CODE（團綜）
            SKZ-TALKER / 스키즈 토커 = SKZ-TALKER（花絮）
            神메뉴 / 신메뉴 / God's Menu = 神菜單
            Back Door / 백도어 = Back Door
            소리꾼 / Thunderous = 說唱人（Thunderous）
            MANIAC / 매니악 = MANIAC
            CASE 143 / 케이스 143 = CASE 143
            특 / S-Class = 特（S-Class）
            락 / LALALALA = 樂（LALALALA）
            Chk Chk Boom / 칙칙붐 = Chk Chk Boom
            """
        ),
        GlossaryPreset(
            id: "bts",
            name: "BTS",
            category: .boyGroups,
            entries: """
            BTS / 방탄소년단 / 방탄 = BTS
            ARMY / 아미 = ARMY（粉絲名）
            RM / 알엠 / 김남준 / 남준 = RM（南俊）
            Jin / 진 / 김석진 / 석진 / 월와핸 = Jin（碩珍）
            SUGA / 슈가 / 민윤기 / 윤기 / Agust D = SUGA（玧其）
            j-hope / 제이홉 / 정호석 / 호석 / 호비 = j-hope（號錫）
            Jimin / 지민 / 박지민 / 망개떡 = Jimin（智旻）
            V / 뷔 / 김태형 / 태형 = V（泰亨）
            Jungkook / 정국 / 전정국 / 황금막내 = Jungkook（柾國）
            BIGHIT MUSIC / 빅히트 = BIGHIT MUSIC
            아미밤 / ARMY Bomb = 阿米棒（應援棒）
            보라해 / I Purple You = 紫愛你
            BT21 = BT21（官方角色）
            달려라 방탄 / 달려라 석진 / Run BTS = 奔跑吧防彈（團綜）
            방탄밤 / BANGTAN BOMB = BANGTAN BOMB（花絮）
            봄날 / Spring Day = 春日（Spring Day）
            DNA = DNA
            Dynamite / 다이너마이트 = Dynamite
            Butter / 버터 = Butter
            Yet To Come = Yet To Come
            """
        ),
        GlossaryPreset(
            id: "txt",
            name: "TXT",
            category: .boyGroups,
            entries: """
            TXT / TOMORROW X TOGETHER / 투바투 / 투모로우바이투게더 = TXT
            MOA / 모아 = MOA（TXT 粉絲名）
            Soobin / 수빈 / 최수빈 = 秀彬
            Yeonjun / 연준 / 최연준 / 쭈니 = 然竣
            Beomgyu / 범규 / 최범규 / 밤규 = 杋圭
            Taehyun / 태현 / 강태현 = 太顯
            Hueningkai / 휴닝카이 / 카이 / 휴닝 = 休寧凱
            BIGHIT MUSIC / 빅히트 = BIGHIT MUSIC
            모아봉 / Moabong = MOA 棒（應援棒）
            PPULBATU / 뿔바투 = PPULBATU（官方角色）
            TO DO / 투두 = TO DO（團綜）
            T:TIME / 티타임 = T:TIME（花絮）
            어느날 머리에서 뿔이 자랐다 / CROWN = CROWN
            9와 4분의 3 승강장에서 너를 기다려 / Run Away = Run Away（9又4分之3月台）
            0X1=LOVESONG / 러브송 = 0X1=LOVESONG
            LO$ER=LO♡ER / 루저러버 = LO$ER=LO♡ER
            Sugar Rush Ride / 슈가러쉬라이드 = Sugar Rush Ride
            Deja Vu / 데자뷰 = Deja Vu
            Over The Moon = Over The Moon
            """
        ),
        GlossaryPreset(
            id: "riize",
            name: "RIIZE",
            category: .boyGroups,
            entries: """
            RIIZE / 라이즈 = RIIZE
            BRIIZE / 브리즈 = BRIIZE（RIIZE 粉絲名）
            Shotaro / 쇼타로 / 타로 = Shotaro（將太郎）
            Eunseok / 은석 / 송은석 / 돌멩이 = 銀碩
            Sungchan / 성찬 / 정성찬 / 밤비 = 成燦
            Wonbin / 원빈 / 박원빈 / 삐니 = 元彬
            Sohee / 소희 / 이소희 / 똘병 = 炤熙
            Anton / 앤톤 / 이찬영 / 찬영 = Anton（燦榮）
            WE RIIZE / 위 라이즈 = WE RIIZE（團綜）
            RISE & REALIZE / 라이즈 앤 리얼라이즈 = RISE & REALIZE（花絮）
            Get A Guitar / 겟어기타 = Get A Guitar
            Memories / 메모리즈 = Memories
            Talk Saxy / 톡색시 = Talk Saxy
            Love 119 / 러브 119 = Love 119
            Siren / 사이렌 = Siren
            Impossible / 임파서블 = Impossible
            Boom Boom Bass / 붐붐베이스 = Boom Boom Bass
            """
        ),
        GlossaryPreset(
            id: "cortis",
            name: "CORTIS",
            category: .boyGroups,
            entries: """
            CORTIS / 코르티스 = CORTIS
            COER / 코어 = COER（CORTIS 粉絲名，切勿誤聽成其他團名）
            Martin / 마틴 / 박우주 / 마틴 에드워즈 = Martin（馬丁／朴宇宙）
            James / 제임스 / 조우범 / 자오위판 = James（趙雨凡）
            Juhoon / 주훈 / 김주훈 = 主訓（金主訓）
            Seonghyeon / 성현 / 엄성현 = 成玹（嚴成玹）
            Keonho / 건호 / 안건호 = 乾鎬（安乾鎬）
            BIGHIT MUSIC / 빅히트 뮤직 = BIGHIT MUSIC
            COLOR OUTSIDE THE LINES / 컬러 아웃사이드 더 라인스 = COLOR OUTSIDE THE LINES（出道迷你專）
            What You Want / 왓 유 원트 = What You Want（出道主打歌）
            FaSHioN / 패션 = FaSHioN
            GO! / 고 = GO!
            """
        ),
        GlossaryPreset(
            id: "zerobaseone",
            name: "ZB1",
            category: .boyGroups,
            entries: """
            ZEROBASEONE / 제로베이스원 / 제베원 / ZB1 = ZEROBASEONE
            ZEROSE / 제로즈 = ZEROSE（ZB1 粉絲名）
            Sung Hanbin / 성한빈 / 한빈 = 成韓彬
            Kim Jiwoong / 김지웅 / 지웅 = 金地雄
            Zhang Hao / 장하오 / 하오 = 章昊
            Seok Matthew / 석매튜 / 매튜 = 石馬修
            Kim Taerae / 김태래 / 태래 = 金太來
            Ricky / 리키 = Ricky
            Kim Gyuvin / 김규빈 / 규빈 = 金奎彬
            Park Gunwook / 박건욱 / 건욱 = 朴乾旭
            Han Yujin / 한유진 / 유진 = 韓維辰
            WAKEONE / 웨이크원 = WAKEONE
            CAMP ZEROBASEONE = CAMP ZEROBASEONE（團綜）
            In Bloom / 인 블룸 = In Bloom
            CRUSH / 크러쉬 = CRUSH
            Feel the POP / 필더팝 = Feel the POP
            GOOD SO BAD = GOOD SO BAD
            BLUE = BLUE
            """
        ),
        GlossaryPreset(
            id: "boynextdoor",
            name: "BOYNEXTDOOR",
            category: .boyGroups,
            entries: """
            BOYNEXTDOOR / 보이넥스트도어 / 보넥도 / BND = BOYNEXTDOOR
            ONEDOOR / 원도어 = ONEDOOR（BOYNEXTDOOR 粉絲名）
            Sungho / 성호 / 박성호 = 成淏
            Riwoo / 리우 / 이상혁 = 理宇
            Jaehyun / 재현 / 명재현 = 宰鉉
            Taesan / 태산 / 한동민 = 泰山
            Leehan / 이한 / 김동현 = 李涵
            Woonhak / 운학 / 김운학 = 雲鶴
            KOZ / 케이오지 = KOZ 娛樂
            재밌어 보이넥스트도어 / WHAT? DOOR! = WHAT? DOOR!（團綜）
            But I Like You / 돌아버리겠다 = But I Like You
            One and Only = One and Only
            But Sometimes / 뭣 같아 = But Sometimes
            Earth, Wind & Fire = Earth, Wind & Fire
            Nice Guy = Nice Guy
            오늘만 I LOVE YOU / IF I SAY, I LOVE YOU = 就今天 I LOVE YOU
            """
        ),
        GlossaryPreset(
            id: "tws",
            name: "TWS",
            category: .boyGroups,
            entries: """
            TWS / 투어스 = TWS
            42 / 사이 / SAI = 42（사이，TWS 粉絲名）
            Shinyu / 신유 / 신정환 = 申惟
            Dohoon / 도훈 / 김도훈 = 道勳
            Youngjae / 영재 / 최영재 = 英宰
            Hanjin / 한진 = 韓振
            Jihoon / 지훈 / 한지훈 = 志勳
            Kyungmin / 경민 / 이경민 = 炅潣
            PLEDIS / 플레디스 = PLEDIS
            첫 만남은 계획대로 되지 않아 / plot twist = 初次見面不如計畫（plot twist）
            내가 S면 넌 나의 N이 되어줘 / If I'm S, Can You Be My N? = If I'm S, Can You Be My N?
            마지막 축제 / Last Festival = Last Festival
            """
        ),
        GlossaryPreset(
            id: "nctwish",
            name: "NCT WISH",
            category: .boyGroups,
            entries: """
            NCT WISH / 엔시티 위시 / 위시 = NCT WISH
            NCTzen / 엔시티즌 / 시즈니 / Wishzen = NCTzen（西珍妮）
            Sion / 시온 / 오시온 = Sion（是溫）
            Riku / 리쿠 / 마에다 리쿠 = Riku（陸）
            Yushi / 유시 / 토쿠노 유시 = Yushi（勇志）
            Jaehee / 재희 / 김대영 = Jaehee（栽禧）
            Ryo / 료 / 히로세 료 = Ryo（遼）
            Sakuya / 사쿠야 / 후지나가 사쿠야 = Sakuya（咲哉）
            WISH / 위시 = WISH
            Songbird / 송버드 = Songbird
            Steady / 스테디 = Steady
            Dunk Shot = Dunk Shot
            """
        ),
        GlossaryPreset(
            id: "nctdream",
            name: "NCT DREAM",
            category: .boyGroups,
            entries: """
            NCT DREAM / 엔시티 드림 / 드림 = NCT DREAM
            NCTzen / 엔시티즌 / 시즈니 / Dreamzen = NCTzen（西珍妮）
            Mark / 마크 / 이민형 = Mark（馬克）
            Renjun / 런쥔 / 황인준 = 仁俊
            Jeno / 제노 / 이제노 = Jeno（帝努）
            Haechan / 해찬 / 이동혁 = 楷燦
            Jaemin / 재민 / 나재민 = 渽民
            Chenle / 천러 / 종천러 = 辰樂
            Jisung / 지성 / 박지성 = 志晟
            7DREAM / 칠드림 = 7DREAM
            맛 / Hot Sauce = Hot Sauce
            Hello Future / 헬로 퓨처 = Hello Future
            Glitch Mode / 버퍼링 = Glitch Mode
            Candy / 캔디 = Candy
            ISTJ = ISTJ
            Smoothie / 스무디 = Smoothie
            When I'm With You = When I'm With You
            """
        ),
        GlossaryPreset(
            id: "ateez",
            name: "ATEEZ",
            category: .boyGroups,
            entries: """
            ATEEZ / 에이티즈 = ATEEZ
            ATINY / 에이티니 = ATINY（ATEEZ 粉絲名）
            Hongjoong / 홍중 / 김홍중 = 弘中
            Seonghwa / 성화 / 박성화 = 星和
            Yunho / 윤호 / 정윤호 = 潤浩
            Yeosang / 여상 / 강여상 = 呂尚
            San / 산 / 최산 = 傘（San）
            Mingi / 민기 / 송민기 = 旼琦
            Wooyoung / 우영 / 정우영 = 友榮
            Jongho / 종호 / 최종호 = 鍾浩
            KQ / 케이큐 = KQ 娛樂
            WANTEEZ / 원티즈 = WANTEEZ（團綜）
            WONDERLAND = WONDERLAND
            Guerrilla / 게릴라 = Guerrilla
            BOUNCY / 바운시 = BOUNCY
            Crazy Form / 미친 폼 = Crazy Form
            WORK = WORK
            Ice On My Teeth = Ice On My Teeth
            """
        ),
        GlossaryPreset(
            id: "treasure",
            name: "TREASURE",
            category: .boyGroups,
            entries: """
            TREASURE / 트레저 = TREASURE
            TREASURE MAKER / 트레저 메이커 / TEUME / 트메 = TEUME（TREASURE 粉絲名）
            Hyunsuk / 최현석 / 현석 = 崔玹碩
            Jihoon / 박지훈 / 지훈 = 朴志焄
            Yoshi / 요시 / 카네모토 요시노리 = Yoshi（芳典）
            Junkyu / 김준규 / 준규 = 金俊奎
            Jaehyuk / 윤재혁 / 재혁 = 尹材赫
            Asahi / 아사히 / 하마다 아사히 = Asahi（朝光）
            Doyoung / 김도영 / 도영 = 金道榮
            Haruto / 하루토 / 와타나베 하루토 = Haruto（溫斗）
            Jeongwoo / 박정우 / 정우 = 朴炡禹
            Junghwan / 소정환 / 정환 = 蘇庭煥
            TREASURE MAP / 트레저맵 = TREASURE MAP（團綜）
            JIKJIN / 직진 = JIKJIN（直進）
            DARARI / 다라리 = DARARI
            HELLO = HELLO
            BONA BONA = BONA BONA
            KING KONG = KING KONG
            """
        ),
        GlossaryPreset(
            id: "monstax",
            name: "MONSTA X",
            category: .boyGroups,
            entries: """
            MONSTA X / 몬스타엑스 / 몬엑 = MONSTA X
            MONBEBE / 몬베베 = MONBEBE（MONSTA X 粉絲名）
            Shownu / 셔누 / 손현우 = Shownu
            Minhyuk / 민혁 / 이민혁 = 民赫
            Kihyun / 기현 / 유기현 = 基賢
            Hyungwon / 형원 / 채형원 = 亨元
            Joohoney / 주헌 / 이주헌 = 周憲
            I.M / 아이엠 / 임창균 = I.M（昌均）
            몬먹어도 고 / MONMUKGO = MONMUKGO（團綜）
            DRAMARAMA = DRAMARAMA
            Shoot Out = Shoot Out
            Love Killa = Love Killa
            GAMBLER = GAMBLER
            Beautiful Liar = Beautiful Liar
            """
        ),
        GlossaryPreset(
            id: "shinee",
            name: "SHINee",
            category: .boyGroups,
            entries: """
            SHINee / 샤이니 = SHINee
            SHINee WORLD / 샤이니 월드 / SHAWOL / 샤월 = SHAWOL（SHINee 粉絲名）
            Onew / 온유 / 이진기 = 溫流
            Jonghyun / 종현 / 김종현 = 鐘鉉
            Key / 키 / 김기범 = Key（起範）
            Minho / 민호 / 최민호 = 珉豪
            Taemin / 태민 / 이태민 = 泰民
            샤팅스타 / SHATing Star = 應援棒（SHATing Star）
            Replay / 누난 너무 예뻐 = 姊姊妳太美了（Replay）
            Ring Ding Dong = Ring Ding Dong
            Lucifer = Lucifer
            Sherlock / 셜록 = Sherlock
            View = View
            Don't Call Me = Don't Call Me
            HARD = HARD
            """
        ),
        GlossaryPreset(
            id: "day6",
            name: "DAY6",
            category: .boyGroups,
            entries: """
            DAY6 / 데이식스 / 데식 = DAY6
            My Day / 마이데이 / 마데 = My Day（DAY6 粉絲名）
            Sungjin / 성진 / 박성진 = 晟鎮
            Young K / 영케이 / 강영현 = Young K（永晛）
            Wonpil / 원필 / 김원필 = 元弼
            Dowoon / 도운 / 윤도운 = 度雲
            Even of Day = Even of Day（小分隊）
            예뻤어 / You Were Beautiful = 妳好美（You Were Beautiful）
            한 페이지가 될 수 있게 / Time of Our Life = 成為一頁（Time of Our Life）
            Welcome to the Show = Welcome to the Show
            HAPPY / 해피 = HAPPY
            녹아내려요 / Melt Down = 融化了（Melt Down）
            """
        )
    ]
}
