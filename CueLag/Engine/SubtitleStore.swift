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
/// with strict start-time sorted insertion, anti-collision spacing, late-cue rescue, and RFC 8216 WebVTT export.
final class SubtitleStore {
    private let lock = NSLock()
    private var activeCues: [SubtitleCue] = []
    private var archiveCues: [SubtitleCue] = []
    private var rescuedCueIDs = Set<UUID>()
    private var segmentTimings: [Int: SegmentTiming] = [:]
    private var anchorPTS90k: UInt64?
    private var latestKnownEndPTS90k: UInt64 = 0
    private var subtitleOffsetSeconds: Double = 0.0

    func reset() {
        lock.lock()
        defer { lock.unlock() }
        activeCues.removeAll()
        archiveCues.removeAll()
        rescuedCueIDs.removeAll()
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

    /// Inserts a cue onto the playback timeline in strict `startPTS90k` order with anti-collision
    /// spacing and late-arrival rescue (preserving original spoken `elapsedSeconds` for transcript/SRT).
    func appendCue(
        startPTS90k: UInt64,
        endPTS90k: UInt64,
        originalText: String,
        translatedText: String,
        playbackPTS90k: UInt64? = nil
    ) -> SubtitleCue {
        lock.lock()
        defer { lock.unlock() }

        let cleanTranslated = translatedText.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanOriginal = originalText.trimmingCharacters(in: .whitespacesAndNewlines)

        let minDur90k: UInt64 = 144_000   // 1.6s
        let maxDur90k: UInt64 = 405_000   // 4.5s
        let gap90k: UInt64 = 4_500        // 0.05s
        let rawDur = endPTS90k > startPTS90k ? (endPTS90k - startPTS90k) : minDur90k
        var clampedDur = min(max(rawDur, minDur90k), maxDur90k)

        // Authentic spoken timestamp preserved for transcript & SRT export
        let elapsed: Double
        if let anchor = anchorPTS90k, startPTS90k >= anchor {
            elapsed = Double(startPTS90k - anchor) / 90000.0
        } else {
            elapsed = Double(startPTS90k) / 90000.0
        }

        var adjustedStart = startPTS90k
        var archiveOnly = false
        var wasRescued = false
        let offsetTicks = Int64((subtitleOffsetSeconds * 90000.0).rounded())

        if let playbackPTS90k, !cleanTranslated.isEmpty {
            let effectiveNow = Int64(playbackPTS90k) - offsetTicks
            let rawEnd = Int64(startPTS90k) + Int64(clampedDur)
            let latenessTicks = effectiveNow - rawEnd

            if latenessTicks > 1_080_000 { // > 12.0s late
                // Ancient backlog (>12s late): keep in transcript archive only, never flash stale text on video
                archiveOnly = true
            } else if rawEnd < effectiveNow + 108_000 { // < effectiveNow + 1.2s
                // Late or barely-overlapping arrival: rescue onto player so screen never goes blank!
                wasRescued = true
                let rescueCap: UInt64 = latenessTicks > 0 ? 180_000 : 216_000 // 2.0s or 2.4s
                clampedDur = max(minDur90k, min(clampedDur, rescueCap))

                // Chain only after a cue currently playing or already rescued right now (never hijack a future cue)
                var nearPrevIdx: Int?
                for i in stride(from: activeCues.count - 1, through: 0, by: -1) {
                    let c = activeCues[i]
                    let cStart = Int64(c.startPTS90k)
                    let cEnd = Int64(c.endPTS90k)
                    if (cStart <= effectiveNow + 45_000 || rescuedCueIDs.contains(c.id)) && cEnd > effectiveNow {
                        nearPrevIdx = i
                        break
                    }
                }
                if let idx = nearPrevIdx {
                    var nearPrev = activeCues[idx]
                    let nearEnd = Int64(nearPrev.endPTS90k)
                    let nearDur = nearPrev.endPTS90k > nearPrev.startPTS90k ? (nearPrev.endPTS90k - nearPrev.startPTS90k) : 0
                    if nearEnd - effectiveNow > 288_000 && nearDur > 126_000 { // >3.2s remaining & >1.4s dur
                        let trimmedEnd = UInt64(max(Int64(nearPrev.startPTS90k) + 117_000, effectiveNow + 216_000))
                        nearPrev.endPTS90k = trimmedEnd
                        activeCues[idx] = nearPrev
                    }
                    adjustedStart = activeCues[idx].endPTS90k &+ gap90k
                } else {
                    adjustedStart = UInt64(max(0, max(Int64(startPTS90k), effectiveNow)))
                }
            }
        }

        var insertIdx = activeCues.count
        if !archiveOnly {
            // Keep activeCues strictly sorted by startPTS90k so out-of-order handover drains
            // fill their true gap instead of colliding with future cues!
            while insertIdx > 0 && activeCues[insertIdx - 1].startPTS90k > adjustedStart {
                insertIdx -= 1
            }

            if insertIdx > 0 {
                var prev = activeCues[insertIdx - 1]
                if prev.endPTS90k > adjustedStart {
                    if adjustedStart > prev.startPTS90k &+ 54_000 { // Keep >= 0.6s for previous line
                        prev.endPTS90k = adjustedStart &- gap90k
                        activeCues[insertIdx - 1] = prev
                    } else {
                        adjustedStart = prev.endPTS90k &+ gap90k
                        while insertIdx < activeCues.count && activeCues[insertIdx].startPTS90k < adjustedStart {
                            insertIdx += 1
                        }
                    }
                }
            }

            if insertIdx < activeCues.count {
                let next = activeCues[insertIdx]
                if adjustedStart &+ clampedDur > (next.startPTS90k > gap90k ? next.startPTS90k - gap90k : 0) {
                    let avail = next.startPTS90k > (adjustedStart &+ gap90k)
                        ? (next.startPTS90k - gap90k - adjustedStart)
                        : 0
                    if avail >= 99_000 { // >= 1.1s available gap
                        clampedDur = avail
                    } else {
                        clampedDur = min(clampedDur, 135_000) // cap at 1.5s
                        var minNextStart = adjustedStart &+ clampedDur &+ gap90k
                        for k in insertIdx..<activeCues.count {
                            if activeCues[k].startPTS90k >= minNextStart { break }
                            activeCues[k].startPTS90k = minNextStart
                            activeCues[k].endPTS90k = max(activeCues[k].endPTS90k, minNextStart &+ 108_000)
                            minNextStart = activeCues[k].endPTS90k &+ gap90k
                        }
                    }
                }
            }
        }

        let finalEnd = adjustedStart &+ clampedDur
        let cue = SubtitleCue(
            startPTS90k: adjustedStart,
            endPTS90k: finalEnd,
            originalText: cleanOriginal,
            translatedText: cleanTranslated,
            elapsedSeconds: elapsed
        )

        if !archiveOnly {
            activeCues.insert(cue, at: insertIdx)
            if wasRescued {
                rescuedCueIDs.insert(cue.id)
            }
        }
        archiveCues.append(cue)
        return cue
    }

    func allCues() -> [SubtitleCue] {
        lock.lock()
        defer { lock.unlock() }
        return archiveCues
    }

    func findBestCue(matchingTranslatedText text: String) -> SubtitleCue? {
        lock.lock()
        defer { lock.unlock() }
        let target = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return activeCues.last { $0.translatedText == target }
            ?? archiveCues.last { $0.translatedText == target }
    }

    func activeCue(atPTS90k pts90k: UInt64) -> SubtitleCue? {
        lock.lock()
        let offsetTicks = Int64((subtitleOffsetSeconds * 90000.0).rounded())
        let snapshot = activeCues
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
        let snapshotCues = activeCues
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
