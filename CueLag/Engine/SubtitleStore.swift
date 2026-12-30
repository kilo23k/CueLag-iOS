import Foundation

struct SegmentTiming {
    let sequence: Int
    let startPTS90k: UInt64
    let duration: Double

    var endPTS90k: UInt64 {
        startPTS90k &+ UInt64((duration * 90000.0).rounded())
    }
}

/// Thread-safe timeline store mapping live-translated captions onto the stream's 90kHz PTS clock,
/// generating RFC 8216 WebVTT segments with exact `X-TIMESTAMP-MAP=MPEGTS` headers for AVPlayer & PiP.
final class SubtitleStore {
    private let lock = NSLock()
    private var cues: [SubtitleCue] = []
    private var segmentTimings: [Int: SegmentTiming] = [:]
    private var anchorPTS90k: UInt64?
    private var latestKnownEndPTS90k: UInt64 = 0
    private var subtitleOffsetSeconds: Double = 0.0

    func reset() {
        lock.lock()
        defer { lock.unlock() }
        cues.removeAll()
        segmentTimings.removeAll()
        anchorPTS90k = nil
        latestKnownEndPTS90k = 0
    }

    func setSubtitleOffset(_ seconds: Double) {
        lock.lock()
        subtitleOffsetSeconds = seconds
        lock.unlock()
    }

    @discardableResult
    func registerSegmentTiming(sequence: Int, startPTS90k: UInt64?, duration: Double) -> SegmentTiming {
        lock.lock()
        defer { lock.unlock() }

        let resolvedStart: UInt64
        if let pts = startPTS90k {
            resolvedStart = pts
        } else if let prev = segmentTimings[sequence - 1] {
            resolvedStart = prev.endPTS90k
        } else {
            resolvedStart = latestKnownEndPTS90k
        }

        if anchorPTS90k == nil {
            anchorPTS90k = resolvedStart
        }

        let timing = SegmentTiming(sequence: sequence, startPTS90k: resolvedStart, duration: max(0.5, duration))
        segmentTimings[sequence] = timing
        latestKnownEndPTS90k = max(latestKnownEndPTS90k, timing.endPTS90k)

        // Prune very old timing metadata (keep latest 500 segments ~15-30 min)
        if segmentTimings.count > 500 {
            let cutoff = sequence - 500
            segmentTimings = segmentTimings.filter { $0.key >= cutoff }
        }
        return timing
    }

    func timing(for sequence: Int) -> SegmentTiming? {
        lock.lock()
        defer { lock.unlock() }
        return segmentTimings[sequence]
    }

    func elapsedSeconds(for pts90k: UInt64) -> Double {
        lock.lock()
        defer { lock.unlock() }
        guard let anchor = anchorPTS90k, pts90k >= anchor else { return 0 }
        return Double(pts90k - anchor) / 90000.0
    }

    func appendCue(startPTS90k: UInt64, endPTS90k: UInt64, originalText: String, translatedText: String) -> SubtitleCue {
        lock.lock()
        defer { lock.unlock() }

        let cleanTranslated = translatedText.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanOriginal = originalText.trimmingCharacters(in: .whitespacesAndNewlines)

        // Guarantee comfortable movie-subtitle duration (1.6s min, 4.5s max)
        let minDur90k: UInt64 = 144_000 // 1.6s
        let maxDur90k: UInt64 = 405_000 // 4.5s
        let rawDur = endPTS90k > startPTS90k ? (endPTS90k - startPTS90k) : minDur90k
        let clampedDur = min(max(rawDur, minDur90k), maxDur90k)

        // Prevent hard overlap with previous cue so movie lines swap cleanly one-by-one
        var adjustedStart = startPTS90k
        if var prev = cues.last, prev.endPTS90k > adjustedStart {
            if adjustedStart > prev.startPTS90k &+ 54_000 { // Keep at least 0.6s for previous line
                prev.endPTS90k = adjustedStart &- 4_500
                cues[cues.count - 1] = prev
            } else {
                adjustedStart = prev.endPTS90k &+ 4_500
            }
        }

        let finalEnd = adjustedStart &+ clampedDur

        let elapsed: Double
        if let anchor = anchorPTS90k, adjustedStart >= anchor {
            elapsed = Double(adjustedStart - anchor) / 90000.0
        } else {
            elapsed = Double(adjustedStart) / 90000.0
        }

        let cue = SubtitleCue(
            startPTS90k: adjustedStart,
            endPTS90k: finalEnd,
            originalText: cleanOriginal,
            translatedText: cleanTranslated,
            elapsedSeconds: elapsed
        )
        cues.append(cue)
        return cue
    }

    func allCues() -> [SubtitleCue] {
        lock.lock()
        defer { lock.unlock() }
        return cues
    }

    func findBestCue(matchingTranslatedText text: String) -> SubtitleCue? {
        lock.lock()
        defer { lock.unlock() }
        let target = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return cues.last { $0.translatedText == target }
    }

    func activeCue(atPTS90k pts90k: UInt64) -> SubtitleCue? {
        lock.lock()
        let offsetTicks = Int64((subtitleOffsetSeconds * 90000.0).rounded())
        let snapshot = cues
        lock.unlock()

        let now = Int64(pts90k)
        // 1. Exact overlap match
        if let exact = snapshot.last(where: { cue in
            let start = Int64(cue.startPTS90k) + offsetTicks
            let end = Int64(cue.endPTS90k) + offsetTicks
            return now >= start && now <= end
        }) {
            return exact
        }

        // 2. Comfortable 1.6s trailing grace window prevents blank flickers between consecutive lines
        //    (switches immediately as soon as the next cue's startPTS is reached above!)
        let graceTicks: Int64 = 144_000 // 1.6s
        return snapshot.last(where: { cue in
            let end = Int64(cue.endPTS90k) + offsetTicks
            return now > end && now <= end + graceTicks
        })
    }

    /// Generates an RFC 8216 compliant WebVTT segment aligned to the media segment's 90kHz PTS.
    /// Extrapolates continuously from the nearest known segment PTS so AVPlayer NEVER sees a jarring MPEGTS:0 jump!
    func renderWebVTT(forSequence sequence: Int, fallbackDuration: Double) -> String {
        lock.lock()
        let exactTiming = segmentTimings[sequence]
        let nearestRef: SegmentTiming? = exactTiming ?? segmentTimings.values.min(by: { abs($0.sequence - sequence) < abs($1.sequence - sequence) })
        let offsetTicks = Int64((subtitleOffsetSeconds * 90000.0).rounded())
        let snapshotCues = cues
        lock.unlock()

        let resolvedStartPTS: UInt64
        let segDur: Double
        if let exact = exactTiming {
            resolvedStartPTS = exact.startPTS90k
            segDur = max(0.5, exact.duration > 0 ? exact.duration : fallbackDuration)
        } else if let ref = nearestRef {
            let refDur = max(0.5, ref.duration > 0 ? ref.duration : fallbackDuration)
            let deltaSegs = Int64(sequence - ref.sequence)
            let est = Int64(ref.startPTS90k) + deltaSegs * Int64((refDur * 90000.0).rounded())
            resolvedStartPTS = UInt64(max(0, est))
            segDur = max(0.5, fallbackDuration)
        } else {
            let est = max(0, sequence) * Int((max(1.0, fallbackDuration) * 90000.0).rounded())
            return "WEBVTT\nX-TIMESTAMP-MAP=MPEGTS:\(est),LOCAL:00:00:00.000\n\n"
        }

        let segStart = Int64(resolvedStartPTS)
        let segEnd = segStart + Int64((segDur * 90000.0).rounded())

        var out = "WEBVTT\n"
        out += "X-TIMESTAMP-MAP=MPEGTS:\(resolvedStartPTS),LOCAL:00:00:00.000\n\n"

        for cue in snapshotCues {
            guard !cue.translatedText.isEmpty else { continue }
            let cueStart = Int64(cue.startPTS90k) + offsetTicks
            let cueEnd = Int64(cue.endPTS90k) + offsetTicks

            // Overlap test with segment window
            if cueEnd <= segStart || cueStart >= segEnd {
                continue
            }

            let localStartSec = max(0.0, Double(cueStart - segStart) / 90000.0)
            let localEndSec = min(segDur, Double(cueEnd - segStart) / 90000.0)
            guard localEndSec - localStartSec >= 0.05 else { continue }

            out += "\(SubtitleCue.formatVTTTimestamp(localStartSec)) --> \(SubtitleCue.formatVTTTimestamp(localEndSec))\n"
            out += "\(cue.translatedText)\n\n"
        }

        return out
    }

    func exportTXT(includeOriginal: Bool) -> String {
        let list = allCues()
        return list.map { cue in
            if includeOriginal && !cue.originalText.isEmpty {
                return "[\(cue.formattedElapsed)] \(cue.translatedText)\n    (\(cue.originalText))"
            } else {
                return "[\(cue.formattedElapsed)] \(cue.translatedText)"
            }
        }.joined(separator: "\n")
    }

    func exportSRT(includeOriginal: Bool) -> String {
        let list = allCues()
        var lines: [String] = []
        for (idx, cue) in list.enumerated() {
            let startSec = cue.elapsedSeconds
            let durSec = max(1.5, Double(cue.endPTS90k &- cue.startPTS90k) / 90000.0)
            let endSec = startSec + durSec
            lines.append("\(idx + 1)")
            lines.append("\(SubtitleCue.formatSRTTimestamp(startSec)) --> \(SubtitleCue.formatSRTTimestamp(endSec))")
            if includeOriginal && !cue.originalText.isEmpty {
                lines.append(cue.translatedText)
                lines.append(cue.originalText)
            } else {
                lines.append(cue.translatedText)
            }
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }
}
