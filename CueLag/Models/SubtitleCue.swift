import Foundation

struct SubtitleCue: Identifiable, Codable, Hashable {
    let id: UUID
    var startPTS90k: UInt64
    var endPTS90k: UInt64
    var originalText: String
    var translatedText: String
    let createdAt: Date
    var elapsedSeconds: Double

    init(
        id: UUID = UUID(),
        startPTS90k: UInt64,
        endPTS90k: UInt64,
        originalText: String,
        translatedText: String,
        createdAt: Date = Date(),
        elapsedSeconds: Double = 0
    ) {
        self.id = id
        self.startPTS90k = startPTS90k
        self.endPTS90k = endPTS90k
        self.originalText = originalText
        self.translatedText = translatedText
        self.createdAt = createdAt
        self.elapsedSeconds = elapsedSeconds
    }

    var formattedElapsed: String {
        let total = max(0, Int(elapsedSeconds))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%02d:%02d:%02d", h, m, s)
        }
        return String(format: "%02d:%02d", m, s)
    }

    static func formatSRTTimestamp(_ seconds: Double) -> String {
        let clamped = max(0, seconds)
        let totalMs = Int((clamped * 1000.0).rounded())
        let h = totalMs / 3_600_000
        let m = (totalMs % 3_600_000) / 60_000
        let s = (totalMs % 60_000) / 1000
        let ms = totalMs % 1000
        return String(format: "%02d:%02d:%02d,%03d", h, m, s, ms)
    }

    static func formatVTTTimestamp(_ seconds: Double) -> String {
        let clamped = max(0, seconds)
        let totalMs = Int((clamped * 1000.0).rounded())
        let h = totalMs / 3_600_000
        let m = (totalMs % 3_600_000) / 60_000
        let s = (totalMs % 60_000) / 1000
        let ms = totalMs % 1000
        return String(format: "%02d:%02d:%02d.%03d", h, m, s, ms)
    }
}
