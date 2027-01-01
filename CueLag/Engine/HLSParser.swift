import Foundation

struct HLSAudioRendition {
    let groupID: String
    let name: String
    let language: String?
    let isDefault: Bool
    let uri: URL
    let rawAttributeLine: String
}

struct HLSStreamVariant {
    let bandwidth: Int
    let resolution: String?
    let codecs: String?
    let audioGroupID: String?
    let uri: URL
    let rawStreamInfLine: String
}

struct HLSMasterPlaylist {
    let baseURL: URL
    let audioRenditions: [HLSAudioRendition]
    let variants: [HLSStreamVariant]
    let rawLines: [String]
}

struct HLSEncryptionKey: Equatable {
    let method: String   // e.g. "AES-128"
    let uri: URL         // e.g. https://video-api.weverse.io/live-aes/lives/.../aes_key
    let ivHex: String?   // optional 32-hex-char IV without "0x" prefix
}

struct HLSMediaSegment: Equatable {
    let sequence: Int
    let duration: Double
    let uri: URL
    let initMapURI: URL?
    let programDateTime: String?
    let hasDiscontinuity: Bool
    let keyLine: String?
    let encryptionKey: HLSEncryptionKey?
}

struct HLSMediaPlaylist {
    let baseURL: URL
    let version: Int
    let targetDuration: Int
    let mediaSequence: Int
    let isEnded: Bool
    let segments: [HLSMediaSegment]
}

enum HLSParser {
    static func isMasterPlaylist(_ text: String) -> Bool {
        text.contains("#EXT-X-STREAM-INF")
    }

    /// Resolves relative HLS URIs against `baseURL` and inherits same-host query auth tokens
    /// (e.g. Akamai/Weverse `__gda__` or `hdnts`) when the child URI has no query string of its own.
    private static func resolveHLSURL(_ uriString: String, relativeTo baseURL: URL) -> URL? {
        guard let resolved = URL(string: uriString, relativeTo: baseURL)?.absoluteURL else {
            return nil
        }
        guard let baseQuery = baseURL.query, !baseQuery.isEmpty,
              (resolved.query == nil || resolved.query?.isEmpty == true),
              resolved.host?.lowercased() == baseURL.host?.lowercased() else {
            return resolved
        }
        let abs = resolved.absoluteString
        return URL(string: "\(abs)?\(baseQuery)") ?? resolved
    }

    static func parseMaster(text: String, baseURL: URL) -> HLSMasterPlaylist {
        let lines = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")

        var audioRenditions: [HLSAudioRendition] = []
        var variants: [HLSStreamVariant] = []

        var i = 0
        while i < lines.count {
            let line = lines[i].trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#EXT-X-MEDIA:") {
                let attrs = parseAttributes(String(line.dropFirst("#EXT-X-MEDIA:".count)))
                if attrs["TYPE"] == "AUDIO",
                   let uriString = attrs["URI"],
                   let resolved = resolveHLSURL(uriString, relativeTo: baseURL) {
                    let rendition = HLSAudioRendition(
                        groupID: attrs["GROUP-ID"] ?? "audio",
                        name: attrs["NAME"] ?? "Audio",
                        language: attrs["LANGUAGE"],
                        isDefault: attrs["DEFAULT"] == "YES",
                        uri: resolved,
                        rawAttributeLine: line
                    )
                    audioRenditions.append(rendition)
                }
            } else if line.hasPrefix("#EXT-X-STREAM-INF:") {
                let attrs = parseAttributes(String(line.dropFirst("#EXT-X-STREAM-INF:".count)))
                var nextIdx = i + 1
                while nextIdx < lines.count {
                    let candidate = lines[nextIdx].trimmingCharacters(in: .whitespaces)
                    if !candidate.isEmpty && !candidate.hasPrefix("#") {
                        if let resolved = resolveHLSURL(candidate, relativeTo: baseURL) {
                            let variant = HLSStreamVariant(
                                bandwidth: Int(attrs["BANDWIDTH"] ?? "") ?? 0,
                                resolution: attrs["RESOLUTION"],
                                codecs: attrs["CODECS"],
                                audioGroupID: attrs["AUDIO"],
                                uri: resolved,
                                rawStreamInfLine: line
                            )
                            variants.append(variant)
                        }
                        i = nextIdx
                        break
                    }
                    nextIdx += 1
                }
            }
            i += 1
        }

        return HLSMasterPlaylist(
            baseURL: baseURL,
            audioRenditions: audioRenditions,
            variants: variants,
            rawLines: lines
        )
    }

    static func parseMedia(text: String, baseURL: URL) -> HLSMediaPlaylist {
        let lines = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")

        var version = 3
        var targetDuration = 4
        var mediaSequence = 0
        var isEnded = false
        var currentInitMap: URL?
        var currentKeyLine: String?
        var currentEncryptionKey: HLSEncryptionKey?
        var pendingDuration: Double?
        var pendingPDT: String?
        var pendingDiscontinuity = false
        var segments: [HLSMediaSegment] = []

        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }

            if line.hasPrefix("#EXT-X-VERSION:") {
                version = Int(line.dropFirst("#EXT-X-VERSION:".count)) ?? version
            } else if line.hasPrefix("#EXT-X-TARGETDURATION:") {
                targetDuration = Int(Double(line.dropFirst("#EXT-X-TARGETDURATION:".count)) ?? Double(targetDuration))
            } else if line.hasPrefix("#EXT-X-MEDIA-SEQUENCE:") {
                mediaSequence = Int(line.dropFirst("#EXT-X-MEDIA-SEQUENCE:".count)) ?? mediaSequence
            } else if line.hasPrefix("#EXT-X-MAP:") {
                let attrs = parseAttributes(String(line.dropFirst("#EXT-X-MAP:".count)))
                if let uriStr = attrs["URI"],
                   let resolved = resolveHLSURL(uriStr, relativeTo: baseURL) {
                    currentInitMap = resolved
                }
            } else if line.hasPrefix("#EXT-X-KEY:") {
                let parsedKey = parseKeyLine(line, baseURL: baseURL)
                currentKeyLine = parsedKey.resolvedLine
                currentEncryptionKey = parsedKey.key
            } else if line.hasPrefix("#EXT-X-PROGRAM-DATE-TIME:") {
                pendingPDT = String(line.dropFirst("#EXT-X-PROGRAM-DATE-TIME:".count))
            } else if line == "#EXT-X-DISCONTINUITY" {
                pendingDiscontinuity = true
            } else if line == "#EXT-X-ENDLIST" {
                isEnded = true
            } else if line.hasPrefix("#EXTINF:") {
                let body = String(line.dropFirst("#EXTINF:".count))
                let durString = body.split(separator: ",").first.map(String.init) ?? "2.0"
                pendingDuration = Double(durString) ?? 2.0
            } else if !line.hasPrefix("#") {
                if let dur = pendingDuration,
                   let resolved = resolveHLSURL(line, relativeTo: baseURL) {
                    let seq = mediaSequence + segments.count
                    segments.append(
                        HLSMediaSegment(
                            sequence: seq,
                            duration: dur,
                            uri: resolved,
                            initMapURI: currentInitMap,
                            programDateTime: pendingPDT,
                            hasDiscontinuity: pendingDiscontinuity,
                            keyLine: currentKeyLine,
                            encryptionKey: currentEncryptionKey
                        )
                    )
                }
                pendingDuration = nil
                pendingPDT = nil
                pendingDiscontinuity = false
            }
        }

        return HLSMediaPlaylist(
            baseURL: baseURL,
            version: version,
            targetDuration: max(1, targetDuration),
            mediaSequence: mediaSequence,
            isEnded: isEnded,
            segments: segments
        )
    }

    private static func parseKeyLine(_ line: String, baseURL: URL) -> (resolvedLine: String, key: HLSEncryptionKey?) {
        let attrs = parseAttributes(String(line.dropFirst("#EXT-X-KEY:".count)))
        let method = (attrs["METHOD"] ?? "NONE").uppercased()
        if method == "NONE" {
            return (line, nil)
        }
        guard let uriStr = attrs["URI"], !uriStr.isEmpty else {
            return (line, nil)
        }
        let resolvedURL: URL?
        if uriStr.lowercased().hasPrefix("http://") || uriStr.lowercased().hasPrefix("https://") {
            resolvedURL = URL(string: uriStr)
        } else {
            resolvedURL = resolveHLSURL(uriStr, relativeTo: baseURL)
        }

        var resolvedLine = line
        if let resolvedURL,
           !uriStr.lowercased().hasPrefix("http://"),
           !uriStr.lowercased().hasPrefix("https://") {
            let pattern = #"URI="[^"]*""#
            if let regex = try? NSRegularExpression(pattern: pattern) {
                let range = NSRange(line.startIndex..., in: line)
                resolvedLine = regex.stringByReplacingMatches(in: line, range: range, withTemplate: "URI=\"\(resolvedURL.absoluteString)\"")
            }
        }

        let rawIV = attrs["IV"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanIV: String? = {
            guard let rawIV, !rawIV.isEmpty else { return nil }
            if rawIV.lowercased().hasPrefix("0x") {
                return String(rawIV.dropFirst(2))
            }
            return rawIV
        }()

        let encKey = resolvedURL.map { HLSEncryptionKey(method: method, uri: $0, ivHex: cleanIV) }
        return (resolvedLine, encKey)
    }

    static func parseAttributes(_ raw: String) -> [String: String] {
        var result: [String: String] = [:]
        var key = ""
        var value = ""
        var readingValue = false
        var inQuotes = false

        for ch in raw {
            if !readingValue {
                if ch == "=" {
                    readingValue = true
                } else if ch != "," && ch != " " {
                    key.append(ch)
                }
            } else {
                if ch == "\"" {
                    inQuotes.toggle()
                } else if ch == "," && !inQuotes {
                    if !key.isEmpty {
                        result[key.trimmingCharacters(in: .whitespaces)] = value
                    }
                    key = ""
                    value = ""
                    readingValue = false
                } else {
                    value.append(ch)
                }
            }
        }
        if !key.isEmpty {
            result[key.trimmingCharacters(in: .whitespaces)] = value
        }
        return result
    }
}
