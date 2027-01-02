import Foundation

struct DistributedSubtitleLine {
    let text: String
    let startPTS90k: UInt64
    let endPTS90k: UInt64
}

/// Movie-style subtitle slicer: turns raw AI speech translations into crisp, short
/// single-thought lines (~12–20 CJK chars) and distributes timestamps proportionally
/// across the spoken turn so long monologues never dump as a giant late wall of text.
enum SubtitleChunker {
    private static let sentenceEnders = Set<Character>("。？！!?…\n")
    private static let clauseBreakers = Set<Character>("，、,;；：:")

    /// Splits a translated text block into clean, short movie-style subtitle lines.
    static func splitIntoMovieLines(_ rawText: String, maxUnits: Int = 20) -> [String] {
        let normalized = normalizeText(rawText)
        guard !normalized.isEmpty else { return [] }

        // Step 1: Split along major sentence terminators while keeping punctuation attached
        let majorClauses = splitKeepingDelimiters(normalized, delimiters: sentenceEnders)

        // Step 2: Further split any clause longer than `maxUnits` along commas/clauses, then hard wrap
        var rawLines: [String] = []
        for clause in majorClauses {
            if visualLength(clause) <= maxUnits {
                rawLines.append(clause)
            } else {
                let subClauses = splitKeepingDelimiters(clause, delimiters: clauseBreakers)
                var current = ""
                for sub in subClauses {
                    if current.isEmpty {
                        if visualLength(sub) <= maxUnits {
                            current = sub
                        } else {
                            rawLines.append(contentsOf: hardWrap(sub, maxUnits: maxUnits))
                        }
                    } else if visualLength(current) + visualLength(sub) <= maxUnits {
                        current += sub
                    } else {
                        rawLines.append(current)
                        if visualLength(sub) <= maxUnits {
                            current = sub
                        } else {
                            rawLines.append(contentsOf: hardWrap(sub, maxUnits: maxUnits))
                            current = ""
                        }
                    }
                }
                if !current.isEmpty {
                    rawLines.append(current)
                }
            }
        }

        // Step 3: Merge tiny orphan fragments (<= 4 visual units) into neighbor line when it still fits
        var merged: [String] = []
        for piece in rawLines {
            let clean = piece.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty else { continue }

            if let last = merged.last,
               visualLength(clean) <= 5,
               visualLength(last) + visualLength(clean) <= maxUnits + 3 {
                merged[merged.count - 1] = last + clean
            } else if let last = merged.last,
                      visualLength(last) <= 4,
                      visualLength(last) + visualLength(clean) <= maxUnits + 2 {
                merged[merged.count - 1] = last + clean
            } else {
                merged.append(clean)
            }
        }

        return merged
    }

    /// Proportionally allocates `[startPTS, endPTS]` across lines by character weight
    /// so multi-line turns roll cleanly like cinema subtitles instead of flashing all at once.
    static func distributeTimings(
        lines: [String],
        turnStartPTS90k: UInt64,
        turnEndPTS90k: UInt64
    ) -> [DistributedSubtitleLine] {
        guard !lines.isEmpty else { return [] }

        let minLineDurSec = 1.6
        let maxLineDurSec = 4.2
        let rawSpanSec = turnEndPTS90k > turnStartPTS90k
            ? Double(turnEndPTS90k - turnStartPTS90k) / 90000.0
            : Double(lines.count) * 2.2

        let totalMinSec = Double(lines.count) * minLineDurSec
        let totalMaxSec = Double(lines.count) * maxLineDurSec
        let effectiveSpanSec = min(max(rawSpanSec, totalMinSec), totalMaxSec)

        // If a long interim held turnStartPTS90k far behind turnEndPTS90k, anchor the cue near turnEndPTS90k
        // so short translations don't get stranded 5+ seconds in the past.
        let effectiveSpan90k = UInt64((effectiveSpanSec * 90000.0).rounded())
        let baseStartPTS90k: UInt64
        if turnEndPTS90k > turnStartPTS90k && rawSpanSec > effectiveSpanSec {
            let shifted = turnEndPTS90k > effectiveSpan90k ? (turnEndPTS90k - effectiveSpan90k) : 0
            baseStartPTS90k = max(turnStartPTS90k, shifted)
        } else {
            baseStartPTS90k = turnStartPTS90k
        }

        let weights = lines.map { max(4.0, Double(visualLength($0))) }
        let weightSum = weights.reduce(0.0, +)

        var results: [DistributedSubtitleLine] = []
        var cursorSec = 0.0

        for (idx, line) in lines.enumerated() {
            let share = effectiveSpanSec * (weights[idx] / weightSum)
            let dur = min(max(share, minLineDurSec), maxLineDurSec)
            let lineStart = baseStartPTS90k &+ UInt64((cursorSec * 90000.0).rounded())
            let lineEnd = lineStart &+ UInt64((dur * 90000.0).rounded())
            results.append(DistributedSubtitleLine(text: line, startPTS90k: lineStart, endPTS90k: lineEnd))
            cursorSec += dur
        }

        return results
    }

    /// Extracts one complete ready-to-commit prefix from a streaming buffer when a clean movie
    /// break is reached, returning `(readyPrefix, remainingTail)` or `nil` if still accumulating.
    static func popReadyMoviePrefix(from buffer: String, maxUnits: Int = 20) -> (String, String)? {
        let trimmed = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
        let units = visualLength(trimmed)
        guard units >= 8 else { return nil }

        // 1. Clean sentence terminator with >= 8 units -> commit immediately!
        if let cutIdx = lastIndex(in: trimmed, matching: sentenceEnders, minUnitsBeforeCut: 8) {
            let nextIdx = trimmed.index(after: cutIdx)
            let head = String(trimmed[..<nextIdx]).trimmingCharacters(in: .whitespacesAndNewlines)
            let tail = String(trimmed[nextIdx...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !head.isEmpty {
                return (head, tail)
            }
        }

        // 2. Clean comma/clause break once buffer reaches >= 14 units
        if units >= 14, let cutIdx = lastIndex(in: trimmed, matching: clauseBreakers, minUnitsBeforeCut: 10) {
            let nextIdx = trimmed.index(after: cutIdx)
            let head = String(trimmed[..<nextIdx]).trimmingCharacters(in: .whitespacesAndNewlines)
            let tail = String(trimmed[nextIdx...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !head.isEmpty {
                return (head, tail)
            }
        }

        // 3. Hard ceiling so a non-stop speaker never blocks > ~24 units without showing a subtitle
        if units >= maxUnits + 4 {
            let wrapped = hardWrap(trimmed, maxUnits: maxUnits)
            if wrapped.count >= 2 {
                let head = wrapped[0]
                let tail = joinPreservingLanguageSpacing(Array(wrapped.dropFirst()))
                return (head, tail)
            }
        }

        return nil
    }

    // MARK: - Helpers

    private static func normalizeText(_ text: String) -> String {
        text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Counts CJK characters as 1 unit and ASCII/Latin letters as 0.5 unit.
    static func visualLength(_ text: String) -> Int {
        var score = 0.0
        for scalar in text.unicodeScalars {
            if scalar.isASCII {
                score += 0.5
            } else {
                score += 1.0
            }
        }
        return Int(score.rounded(.up))
    }

    private static func splitKeepingDelimiters(_ text: String, delimiters: Set<Character>) -> [String] {
        var out: [String] = []
        var buf = ""
        for ch in text {
            buf.append(ch)
            if delimiters.contains(ch) {
                let cleaned = buf.trimmingCharacters(in: .whitespacesAndNewlines)
                if !cleaned.isEmpty {
                    out.append(cleaned)
                }
                buf = ""
            }
        }
        let rem = buf.trimmingCharacters(in: .whitespacesAndNewlines)
        if !rem.isEmpty {
            out.append(rem)
        }
        return out
    }

    private static func lastIndex(
        in text: String,
        matching delimiters: Set<Character>,
        minUnitsBeforeCut: Int
    ) -> String.Index? {
        var best: String.Index?
        var units = 0.0
        var idx = text.startIndex
        while idx < text.endIndex {
            let ch = text[idx]
            units += ch.isASCII ? 0.5 : 1.0
            if delimiters.contains(ch) && Int(units.rounded(.up)) >= minUnitsBeforeCut {
                best = idx
            }
            idx = text.index(after: idx)
        }
        return best
    }

    private static func hardWrap(_ text: String, maxUnits: Int) -> [String] {
        let chars = Array(text)
        var lines: [String] = []
        var buf: [Character] = []
        var units = 0.0

        for ch in chars {
            let w = ch.isASCII ? 0.5 : 1.0
            if units + w > Double(maxUnits) && !buf.isEmpty {
                // Avoid chopping ASCII/English words in half when a nearby space exists
                if ch.isASCII && (ch.isLetter || ch.isNumber),
                   let lastChar = buf.last, lastChar.isASCII && (lastChar.isLetter || lastChar.isNumber),
                   let spaceIdx = buf.lastIndex(of: " "),
                   buf.count - spaceIdx <= 12, spaceIdx > 2 {
                    let head = String(buf[..<spaceIdx]).trimmingCharacters(in: .whitespacesAndNewlines)
                    let carry = Array(buf[(spaceIdx + 1)...])
                    if !head.isEmpty {
                        lines.append(head)
                    }
                    buf = carry
                    units = carry.reduce(0.0) { $0 + ($1.isASCII ? 0.5 : 1.0) }
                } else {
                    let line = String(buf).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !line.isEmpty {
                        lines.append(line)
                    }
                    buf.removeAll(keepingCapacity: true)
                    units = 0
                }
            }
            buf.append(ch)
            units += w
        }
        let rem = String(buf).trimmingCharacters(in: .whitespacesAndNewlines)
        if !rem.isEmpty {
            lines.append(rem)
        }
        return lines
    }

    private static func joinPreservingLanguageSpacing(_ parts: [String]) -> String {
        var result = ""
        for part in parts {
            guard !part.isEmpty else { continue }
            if let last = result.last, let first = part.first,
               last.isASCII && first.isASCII && !last.isWhitespace && !first.isWhitespace {
                result += " " + part
            } else {
                result += part
            }
        }
        return result
    }
}
