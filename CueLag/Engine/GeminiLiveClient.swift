import Foundation

struct GeminiLiveConfig: Equatable {
    let apiKey: String
    let modelID: String
    let targetLanguageCode: String
    let echoTargetLanguage: Bool
    let systemInstruction: String
}

enum GeminiLiveEvent {
    case connected(isHandover: Bool)
    case inputTranscriptDelta(String, dedupeSeam: Bool)
    case outputTranscriptDelta(String, dedupeSeam: Bool)
    case turnComplete(fromRetiring: Bool)
    case log(String)
    case error(String)
    case disconnected(String)
}

/// Direct Swift dual-socket Make-Before-Break WebSocket client for Gemini Live BidiGenerateContent (v1beta).
/// Supports seamless 57-minute GoAway handover, quiet-pause glossary/config hot-swapping,
/// 1.5s forced dual-send with overlap deduplication, 5s retiring drain, and 45s silent PCM keepalive.
final class GeminiLiveClient: NSObject, URLSessionWebSocketDelegate {
    private enum SlotRole {
        case active
        case standby
        case retiring
    }

    private final class SocketSlot {
        let id: Int
        var role: SlotRole
        let config: GeminiLiveConfig
        var ws: URLSessionWebSocketTask?
        var ready: Bool = false
        var everConnected: Bool = false
        var closed: Bool = false
        var inDualSend: Bool = false
        var draining: Bool = false
        var handshakeTimer: DispatchWorkItem?
        var drainTimer: DispatchWorkItem?

        init(id: Int, role: SlotRole, config: GeminiLiveConfig) {
            self.id = id
            self.role = role
            self.config = config
        }
    }

    private static let endpoint =
        "wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent"
    private static let keepaliveCheckSeconds: TimeInterval = 15.0
    private static let keepaliveIdleSeconds: TimeInterval = 45.0
    private static let handshakeTimeoutSeconds: TimeInterval = 15.0
    private static let defaultGraceSeconds: TimeInterval = 45.0
    private static let drainSeconds: TimeInterval = 5.0
    private static let dualSendSeconds: TimeInterval = 1.5
    private static let retryDelaySeconds: TimeInterval = 2.5
    private static let nearDeadlineMarginSeconds: TimeInterval = 10.0
    private static let quietRMSThreshold: Double = 0.008
    private static let quietMsRequired: Double = 550.0
    private static let zeroPCM100msBase64 = Data(count: 3200).base64EncodedString()

    private let queue = DispatchQueue(label: "com.cuelag.gemini.handover", qos: .userInitiated)
    private let eventHandler: (GeminiLiveEvent) -> Void

    private var session: URLSession?
    private var currentConfig: GeminiLiveConfig
    private var isClosed: Bool = false
    private var nextSocketID: Int = 0
    private var activeSlot: SocketSlot?
    private var standbySlot: SocketSlot?
    private var retiringSlots: [SocketSlot] = []
    private var slotsByTaskID: [ObjectIdentifier: SocketSlot] = [:]

    private var handoverDeadline: Date = .distantPast
    private var handoverReason: String = ""
    private var handoverImmediate: Bool = false
    private var dualSendActiveUntil: Date = .distantPast
    private var pendingOutputDedup: Bool = false
    private var pendingInputDedup: Bool = false

    private var lastAudioSentAt: Date = Date()
    private var quietDurationMs: Double = 0.0
    private var keepaliveTimer: DispatchSourceTimer?
    private var retryWorkItem: DispatchWorkItem?
    private var standbyRetryWorkItem: DispatchWorkItem?

    private let readyLock = NSLock()
    private var _isReadySnapshot: Bool = false

    init(config: GeminiLiveConfig, onEvent: @escaping (GeminiLiveEvent) -> Void) {
        self.currentConfig = config
        self.eventHandler = onEvent
        super.init()
    }

    var isReady: Bool {
        readyLock.lock()
        defer { readyLock.unlock() }
        return _isReadySnapshot
    }

    func connect() {
        queue.async { [weak self] in
            guard let self else { return }
            self.isClosed = false
            self.ensureSession()
            self.openActive(config: self.currentConfig)
            self.startKeepaliveTimer()
        }
    }

    func disconnect() {
        queue.async { [weak self] in
            guard let self else { return }
            self.isClosed = true
            self.updateReadySnapshot(false)
            self.clearGlobalTimers()

            if let standby = self.standbySlot {
                self.destroySlot(standby, code: .normalClosure, reason: "stopped")
                self.standbySlot = nil
            }
            if let active = self.activeSlot {
                self.destroySlot(active, code: .normalClosure, reason: "stopped")
                self.activeSlot = nil
            }
            for old in self.retiringSlots {
                self.destroySlot(old, code: .normalClosure, reason: "stopped")
            }
            self.retiringSlots.removeAll()
            self.slotsByTaskID.removeAll()

            self.dualSendActiveUntil = .distantPast
            self.pendingOutputDedup = false
            self.pendingInputDedup = false

            self.session?.invalidateAndCancel()
            self.session = nil
        }
    }

    /// Initiates a Make-Before-Break handover to a new config/connection without dropping audio or subtitles.
    func prepareHandover(
        config: GeminiLiveConfig,
        reason: String = "無縫交接",
        graceSeconds: TimeInterval = 45.0,
        immediate: Bool = false
    ) {
        queue.async { [weak self] in
            guard let self, !self.isClosed else { return }
            self.currentConfig = config
            self.ensureSession()

            guard let active = self.activeSlot, !active.closed else {
                self.retryWorkItem?.cancel()
                self.retryWorkItem = nil
                self.openActive(config: config)
                return
            }

            let clampedGrace = max(8.0, graceSeconds)

            if let existingStandby = self.standbySlot {
                if existingStandby.config == config {
                    self.handoverImmediate = self.handoverImmediate || immediate
                    if self.handoverImmediate && existingStandby.ready {
                        self.promoteStandby(reason: "立即切換", forced: false, dualSend: false)
                    }
                    return
                }
                self.destroySlot(existingStandby, code: .normalClosure, reason: "superseded")
                self.standbySlot = nil
            }

            self.standbyRetryWorkItem?.cancel()
            self.standbyRetryWorkItem = nil
            self.handoverReason = reason
            self.handoverDeadline = Date().addingTimeInterval(clampedGrace)
            self.handoverImmediate = immediate

            self.emitLog("啟動雙連線交接（\(reason)，模型 \(config.modelID)，寬限 \(Int(clampedGrace.rounded()))s）…")

            let slot = self.createSlot(role: .standby, config: config)
            self.standbySlot = slot
            self.connectSlot(slot)
        }
    }

    /// Streams raw 16kHz 16-bit Little-Endian Mono PCM bytes through the handover state machine.
    func sendPCM16kChunk(_ pcmData: Data) {
        guard !pcmData.isEmpty else { return }
        queue.async { [weak self] in
            guard let self, !self.isClosed else { return }
            let now = Date()

            // Track 550ms quiet pauses for clean Make-Before-Break promotion
            let frameMs = (Double(pcmData.count) / 2.0 / 16000.0) * 1000.0
            let rms = Self.computePCM16kRMS(pcmData)
            self.quietDurationMs = rms < Self.quietRMSThreshold ? (self.quietDurationMs + frameMs) : 0.0
            let isQuietPause = self.quietDurationMs >= Self.quietMsRequired

            if let standby = self.standbySlot, standby.ready {
                let nearDeadline = now >= self.handoverDeadline.addingTimeInterval(-Self.nearDeadlineMarginSeconds)
                if self.handoverImmediate {
                    self.promoteStandby(reason: self.handoverReason, forced: false, dualSend: false)
                } else if isQuietPause {
                    self.promoteStandby(reason: "\(self.handoverReason) · 停頓縫隙切換", forced: false, dualSend: false)
                } else if nearDeadline {
                    self.promoteStandby(
                        reason: "\(self.handoverReason) · 逼近上限強制雙送切換",
                        forced: true,
                        dualSend: true
                    )
                }
            }

            let base64 = pcmData.base64EncodedString()
            let jsonText = "{\"realtimeInput\":{\"audio\":{\"data\":\"\(base64)\",\"mimeType\":\"audio/pcm;rate=16000\"}}}"

            if let active = self.activeSlot, active.ready, !active.closed, let ws = active.ws {
                self.lastAudioSentAt = now
                ws.send(.string(jsonText)) { [weak self] error in
                    guard let self, let error else { return }
                    self.queue.async {
                        guard !self.isClosed, !active.closed else { return }
                        self.emitError("音訊送出失敗：\(self.redact(error.localizedDescription))")
                    }
                }
            }

            // During forced 1.5s overlap, keep feeding retiring sockets briefly so tail words finish cleanly
            if self.dualSendActiveUntil > now {
                for old in self.retiringSlots where old.inDualSend && !old.closed {
                    old.ws?.send(.string(jsonText)) { _ in }
                }
            } else if self.dualSendActiveUntil != .distantPast {
                self.dualSendActiveUntil = .distantPast
                for old in self.retiringSlots where old.inDualSend {
                    old.inDualSend = false
                    self.beginDrain(old)
                }
            }
        }
    }

    // MARK: - Overlap Deduplication & Audio Helpers

    /// Removes duplicated seam text when a forced dual-send handover causes
    /// the new socket's opening output to repeat the end of the retiring socket's output.
    static func stripOverlap(
        recentTail: String,
        incomingText: String,
        minChars: Int = 2,
        maxChars: Int = 28
    ) -> String {
        let tail = recentTail.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !tail.isEmpty, !incomingText.isEmpty else { return incomingText }

        var leadingEnd = incomingText.startIndex
        while leadingEnd < incomingText.endIndex && incomingText[leadingEnd].isWhitespace {
            leadingEnd = incomingText.index(after: leadingEnd)
        }
        let trimmedNext = String(incomingText[leadingEnd...])
        guard !trimmedNext.isEmpty else { return incomingText }

        let tailChars = Array(tail)
        let nextChars = Array(trimmedNext)
        let maxLen = min(tailChars.count, nextChars.count, maxChars)
        guard maxLen >= minChars else { return incomingText }

        for len in stride(from: maxLen, through: minChars, by: -1) {
            if tailChars[(tailChars.count - len)...].elementsEqual(nextChars[..<len]) {
                return String(nextChars[len...])
            }
        }
        return incomingText
    }

    static func parseDurationSeconds(_ raw: String?, fallback: TimeInterval = defaultGraceSeconds) -> TimeInterval {
        guard let raw else { return fallback }
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !text.isEmpty else { return fallback }

        let pattern = #"^(\d+(?:\.\d+)?)\s*(ms|s|m|h)?$"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..<text.endIndex, in: text)),
              let valRange = Range(match.range(at: 1), in: text),
              let val = Double(text[valRange]),
              val.isFinite && val > 0 else {
            return fallback
        }

        let unit: String
        if match.range(at: 2).location != NSNotFound, let unitRange = Range(match.range(at: 2), in: text) {
            unit = String(text[unitRange])
        } else {
            unit = "s"
        }

        switch unit {
        case "ms": return val / 1000.0
        case "m": return val * 60.0
        case "h": return val * 3600.0
        default: return val
        }
    }

    static func computePCM16kRMS(_ data: Data) -> Double {
        let sampleCount = data.count / 2
        guard sampleCount > 0 else { return 0 }
        var sumSq: Double = 0
        data.withUnsafeBytes { rawBuf in
            let bytes = rawBuf.bindMemory(to: UInt8.self)
            for i in 0..<sampleCount {
                let lo = UInt16(bytes[i * 2])
                let hi = UInt16(bytes[i * 2 + 1]) << 8
                let sample = Int16(bitPattern: lo | hi)
                let norm = Double(sample) / 32768.0
                sumSq += norm * norm
            }
        }
        return sqrt(sumSq / Double(sampleCount))
    }

    // MARK: - URLSessionWebSocketDelegate

    func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didOpenWithProtocol protocol: String?
    ) {
        queue.async { [weak self] in
            guard let self, !self.isClosed,
                  let slot = self.slotsByTaskID[ObjectIdentifier(webSocketTask)],
                  !slot.closed else { return }
            self.sendSetupMessage(for: slot)
        }
    }

    func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didCloseWith closeCode: URLSessionWebSocketTask.CloseCode,
        reason: Data?
    ) {
        let reasonStr = reason.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        queue.async { [weak self] in
            guard let self,
                  let slot = self.slotsByTaskID[ObjectIdentifier(webSocketTask)] else { return }
            self.handleSlotClosed(slot, code: closeCode.rawValue, rawReason: reasonStr)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        queue.async { [weak self] in
            guard let self,
                  let slot = self.slotsByTaskID[ObjectIdentifier(task)] else { return }
            self.handleSlotClosed(slot, code: 1006, rawReason: error.localizedDescription)
        }
    }

    // MARK: - Internal Slot Lifecycle

    private func ensureSession() {
        if session != nil { return }
        let urlConfig = URLSessionConfiguration.default
        urlConfig.waitsForConnectivity = true
        urlConfig.timeoutIntervalForRequest = 30
        let delegateQueue = OperationQueue()
        delegateQueue.maxConcurrentOperationCount = 1
        delegateQueue.underlyingQueue = queue
        session = URLSession(configuration: urlConfig, delegate: self, delegateQueue: delegateQueue)
    }

    private func openActive(config: GeminiLiveConfig) {
        if let existing = activeSlot {
            destroySlot(existing, code: .normalClosure, reason: "replace-active")
            activeSlot = nil
        }
        updateReadySnapshot(false)
        let slot = createSlot(role: .active, config: config)
        activeSlot = slot
        connectSlot(slot)
    }

    private func createSlot(role: SlotRole, config: GeminiLiveConfig) -> SocketSlot {
        nextSocketID += 1
        return SocketSlot(id: nextSocketID, role: role, config: config)
    }

    private func connectSlot(_ slot: SocketSlot) {
        guard !isClosed, !slot.closed else { return }
        ensureSession()

        let cleanKey = slot.config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let encodedKey = cleanKey.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? cleanKey
        guard let url = URL(string: "\(Self.endpoint)?key=\(encodedKey)"), let session else {
            emitError("無效的 Gemini API Key 或 WebSocket URL")
            return
        }

        let task = session.webSocketTask(with: url)
        slot.ws = task
        slotsByTaskID[ObjectIdentifier(task)] = slot

        let label = slot.role == .standby ? "備援連線" : "主連線"
        emitLog("\(label) #\(slot.id) 建立中（\(slot.config.modelID) → \(slot.config.targetLanguageCode)）…")

        let timeoutItem = DispatchWorkItem { [weak self, weak slot] in
            guard let self, let slot, !self.isClosed, !slot.closed, !slot.ready else { return }
            self.emitLog("\(label) #\(slot.id) 握手逾時（\(Int(Self.handshakeTimeoutSeconds))s）")
            self.handleSlotClosed(slot, code: 1000, rawReason: "handshake-timeout")
        }
        slot.handshakeTimer = timeoutItem
        queue.asyncAfter(deadline: .now() + Self.handshakeTimeoutSeconds, execute: timeoutItem)

        task.resume()
        receiveNextMessage(for: slot, task: task)
    }

    private func sendSetupMessage(for slot: SocketSlot) {
        guard !isClosed, !slot.closed, let ws = slot.ws else { return }

        let normalizedModel = slot.config.modelID.hasPrefix("models/")
            ? slot.config.modelID
            : "models/\(slot.config.modelID)"
        let isTranslateModel = slot.config.modelID.lowercased().contains("translate")

        var generationConfig: [String: Any] = [
            "responseModalities": ["AUDIO"]
        ]
        if isTranslateModel {
            generationConfig["translationConfig"] = [
                "targetLanguageCode": slot.config.targetLanguageCode,
                "echoTargetLanguage": slot.config.echoTargetLanguage
            ]
        }

        var setupDict: [String: Any] = [
            "model": normalizedModel,
            "inputAudioTranscription": [String: Any](),
            "outputAudioTranscription": [String: Any](),
            "generationConfig": generationConfig
        ]

        let trimmedInstruction = slot.config.systemInstruction.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedInstruction.isEmpty {
            let finalPrompt: String
            if isTranslateModel {
                finalPrompt = trimmedInstruction
            } else {
                finalPrompt = """
                You are a silent real-time live stream subtitle translator.
                Listen continuously to the audio stream and IMMEDIATELY translate every spoken sentence into \(slot.config.targetLanguageCode).
                Output ONLY the translated meaning concisely without conversational filler, greetings, or explanations.
                \(trimmedInstruction)
                """
            }
            setupDict["systemInstruction"] = [
                "parts": [["text": finalPrompt]]
            ]
        }

        let setupMessage: [String: Any] = ["setup": setupDict]
        guard let jsonData = try? JSONSerialization.data(withJSONObject: setupMessage),
              let jsonText = String(data: jsonData, encoding: .utf8) else {
            emitError("無法序列化 setup JSON")
            return
        }

        ws.send(.string(jsonText)) { [weak self, weak slot] error in
            guard let self, let error else { return }
            self.queue.async {
                guard !self.isClosed, let slot, !slot.closed else { return }
                self.emitError("傳送 setup 失敗：\(self.redact(error.localizedDescription))")
            }
        }
    }

    private func receiveNextMessage(for slot: SocketSlot, task: URLSessionWebSocketTask) {
        task.receive { [weak self, weak slot] result in
            guard let self else { return }
            self.queue.async {
                guard !self.isClosed, let slot, !slot.closed, slot.ws === task else { return }

                switch result {
                case .success(let message):
                    switch message {
                    case .string(let text):
                        if let data = text.data(using: .utf8) {
                            self.handleServerJSON(data, for: slot)
                        }
                    case .data(let data):
                        self.handleServerJSON(data, for: slot)
                    @unknown default:
                        break
                    }
                    if !self.isClosed && !slot.closed && slot.ws === task {
                        self.receiveNextMessage(for: slot, task: task)
                    }

                case .failure(let error):
                    self.handleSlotClosed(slot, code: 1006, rawReason: "接收失敗：\(error.localizedDescription)")
                }
            }
        }
    }

    private func handleServerJSON(_ data: Data, for slot: SocketSlot) {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return
        }

        if obj["setupComplete"] != nil {
            slot.handshakeTimer?.cancel()
            slot.handshakeTimer = nil
            slot.ready = true
            slot.everConnected = true

            if slot.role == .active {
                lastAudioSentAt = Date()
                updateReadySnapshot(true)
                emitLog("Gemini Live 已就緒（#\(slot.id) · \(slot.config.modelID) → \(slot.config.targetLanguageCode)）")
                eventHandler(.connected(isHandover: false))
            } else if slot.role == .standby {
                emitLog("備援連線 #\(slot.id) 握手完成，等待\(handoverImmediate ? "立即切換" : "停頓縫隙切換")…")
                if handoverImmediate || activeSlot == nil || activeSlot?.closed == true {
                    promoteStandby(reason: handoverReason.isEmpty ? "立即切換" : handoverReason, forced: false, dualSend: false)
                }
            }
            return
        }

        if let goAway = obj["goAway"] as? [String: Any] {
            if slot.role == .active && standbySlot == nil {
                let timeLeftRaw = (goAway["timeLeft"] as? String) ?? "50s"
                let timeLeftSec = Self.parseDurationSeconds(timeLeftRaw, fallback: Self.defaultGraceSeconds)
                let graceSec = max(12.0, timeLeftSec - 3.0)
                emitLog("收到 Gemini GoAway（剩餘 \(timeLeftRaw)），啟動 Make-Before-Break 雙連線交接…")
                let cfg = currentConfig
                prepareHandover(
                    config: cfg,
                    reason: "GoAway（剩餘 \(timeLeftRaw)）",
                    graceSeconds: graceSec,
                    immediate: false
                )
            }
            return
        }

        if let errObj = obj["error"] as? [String: Any] {
            let msg = redact((errObj["message"] as? String) ?? "Gemini API 錯誤")
            emitLog("Gemini 錯誤（#\(slot.id)）：\(msg)")
            if slot.role == .active {
                emitError(msg)
            }
            return
        }

        // Forward content from active OR draining retiring sockets (never drop trailing words!)
        guard slot.role == .active || slot.role == .retiring else { return }
        guard let serverContent = obj["serverContent"] as? [String: Any] else { return }

        if let inputTrans = serverContent["inputTranscription"] as? [String: Any],
           let text = inputTrans["text"] as? String,
           !text.isEmpty {
            let shouldDedupe = (slot.role == .active) && pendingInputDedup
            if shouldDedupe { pendingInputDedup = false }
            eventHandler(.inputTranscriptDelta(text, dedupeSeam: shouldDedupe))
        }

        if let outputTrans = serverContent["outputTranscription"] as? [String: Any],
           let text = outputTrans["text"] as? String,
           !text.isEmpty {
            let shouldDedupe = (slot.role == .active) && pendingOutputDedup
            if shouldDedupe { pendingOutputDedup = false }
            eventHandler(.outputTranscriptDelta(text, dedupeSeam: shouldDedupe))
        }

        let isTurnDone = (serverContent["turnComplete"] as? Bool) == true ||
                         (serverContent["generationComplete"] as? Bool) == true
        if isTurnDone {
            eventHandler(.turnComplete(fromRetiring: slot.role == .retiring))
            if slot.role == .retiring && slot.draining {
                destroySlot(slot, code: .normalClosure, reason: "drained")
                retiringSlots.removeAll { $0 === slot }
            }
        }
    }

    private func promoteStandby(reason: String, forced: Bool, dualSend: Bool) {
        guard let nextSlot = standbySlot, nextSlot.ready else { return }
        standbySlot = nil
        standbyRetryWorkItem?.cancel()
        standbyRetryWorkItem = nil
        handoverImmediate = false
        handoverDeadline = .distantPast

        let oldSlot = activeSlot
        nextSlot.role = .active
        activeSlot = nextSlot
        lastAudioSentAt = Date()
        updateReadySnapshot(true)

        if forced && dualSend {
            pendingOutputDedup = true
            pendingInputDedup = true
        }

        let oldLabel = oldSlot.map { "#\($0.id)" } ?? "-"
        emitLog("雙連線交接完成（\(reason)）：\(oldLabel) → #\(nextSlot.id)")
        eventHandler(.connected(isHandover: true))

        if let oldSlot, !oldSlot.closed {
            oldSlot.role = .retiring
            retiringSlots.append(oldSlot)
            if dualSend {
                oldSlot.inDualSend = true
                dualSendActiveUntil = Date().addingTimeInterval(Self.dualSendSeconds)
            } else {
                beginDrain(oldSlot)
            }
        }
    }

    private func beginDrain(_ slot: SocketSlot) {
        guard !slot.closed, !slot.draining else { return }
        slot.draining = true
        if let ws = slot.ws {
            ws.send(.string("{\"realtimeInput\":{\"audioStreamEnd\":true}}")) { _ in }
        }
        slot.drainTimer?.cancel()
        let drainItem = DispatchWorkItem { [weak self, weak slot] in
            guard let self, let slot, !slot.closed else { return }
            self.destroySlot(slot, code: .normalClosure, reason: "drain-timeout")
            self.retiringSlots.removeAll { $0 === slot }
        }
        slot.drainTimer = drainItem
        queue.asyncAfter(deadline: .now() + Self.drainSeconds, execute: drainItem)
    }

    private func handleSlotClosed(_ slot: SocketSlot, code: Int, rawReason: String) {
        slot.handshakeTimer?.cancel()
        slot.handshakeTimer = nil
        slot.drainTimer?.cancel()
        slot.drainTimer = nil

        if slot.closed { return }
        slot.closed = true
        slot.ready = false
        if let ws = slot.ws {
            slotsByTaskID.removeValue(forKey: ObjectIdentifier(ws))
            ws.cancel(with: .normalClosure, reason: nil)
            slot.ws = nil
        }

        let reason = redact(rawReason)

        if slot.role == .retiring {
            retiringSlots.removeAll { $0 === slot }
            emitLog("舊連線 #\(slot.id) 已優雅關閉（code \(code)）")
            return
        }

        if slot.role == .standby {
            if standbySlot === slot { standbySlot = nil }
            if !isClosed && activeSlot == nil && standbySlot == nil {
                emitLog("備援連線 #\(slot.id) 失敗（主線已斷線），排程自動重連…")
                scheduleActiveReconnect()
                return
            }
            let detail = reason.isEmpty ? "" : "：\(reason)"
            emitLog("備援連線 #\(slot.id) 失敗或關閉（code \(code)\(detail)），主連線繼續運作")
            if !isClosed, let active = activeSlot, !active.closed,
               Date() < handoverDeadline.addingTimeInterval(-3.0) {
                standbyRetryWorkItem?.cancel()
                let retryItem = DispatchWorkItem { [weak self] in
                    guard let self, !self.isClosed, self.activeSlot != nil, self.standbySlot == nil,
                          Date() < self.handoverDeadline.addingTimeInterval(-3.0) else { return }
                    let retrySlot = self.createSlot(role: .standby, config: self.currentConfig)
                    self.standbySlot = retrySlot
                    self.connectSlot(retrySlot)
                }
                standbyRetryWorkItem = retryItem
                queue.asyncAfter(deadline: .now() + 1.8, execute: retryItem)
            }
            return
        }

        // Active socket closed unexpectedly
        if activeSlot === slot { activeSlot = nil }
        updateReadySnapshot(false)
        let detail = reason.isEmpty ? "code \(code)" : "code \(code)：\(reason)"
        emitLog("主連線 #\(slot.id) 斷線（\(detail)）")

        // If standby is already warm and ready, promote it immediately!
        if let standby = standbySlot, standby.ready {
            promoteStandby(reason: "主線意外斷線即時接管", forced: false, dualSend: false)
            return
        }

        eventHandler(.disconnected(detail))

        if !isClosed && standbySlot == nil {
            scheduleActiveReconnect()
        }
    }

    private func scheduleActiveReconnect() {
        retryWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self, !self.isClosed, self.activeSlot == nil, self.standbySlot == nil else { return }
            self.openActive(config: self.currentConfig)
        }
        retryWorkItem = item
        queue.asyncAfter(deadline: .now() + Self.retryDelaySeconds, execute: item)
    }

    private func startKeepaliveTimer() {
        keepaliveTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(
            deadline: .now() + Self.keepaliveCheckSeconds,
            repeating: Self.keepaliveCheckSeconds
        )
        timer.setEventHandler { [weak self] in
            guard let self, !self.isClosed,
                  let active = self.activeSlot, active.ready, !active.closed,
                  let ws = active.ws else { return }
            if Date().timeIntervalSince(self.lastAudioSentAt) >= Self.keepaliveIdleSeconds {
                self.lastAudioSentAt = Date()
                let payload = "{\"realtimeInput\":{\"audio\":{\"data\":\"\(Self.zeroPCM100msBase64)\",\"mimeType\":\"audio/pcm;rate=16000\"}}}"
                ws.send(.string(payload)) { _ in }
                self.emitLog("已送出靜音心跳保活（防 120s 閒置斷線）")
            }
        }
        timer.resume()
        keepaliveTimer = timer
    }

    private func destroySlot(_ slot: SocketSlot, code: URLSessionWebSocketTask.CloseCode, reason: String) {
        slot.handshakeTimer?.cancel()
        slot.handshakeTimer = nil
        slot.drainTimer?.cancel()
        slot.drainTimer = nil
        guard !slot.closed else { return }
        slot.closed = true
        slot.ready = false
        if let ws = slot.ws {
            slotsByTaskID.removeValue(forKey: ObjectIdentifier(ws))
            slot.ws = nil
            ws.cancel(with: code, reason: reason.data(using: .utf8))
        }
    }

    private func clearGlobalTimers() {
        keepaliveTimer?.cancel()
        keepaliveTimer = nil
        retryWorkItem?.cancel()
        retryWorkItem = nil
        standbyRetryWorkItem?.cancel()
        standbyRetryWorkItem = nil
    }

    private func updateReadySnapshot(_ value: Bool) {
        readyLock.lock()
        _isReadySnapshot = value
        readyLock.unlock()
    }

    private func redact(_ text: String) -> String {
        GlossaryManager.redactSecret(text, apiKey: currentConfig.apiKey)
    }

    private func emitLog(_ message: String) {
        eventHandler(.log(redact(message)))
    }

    private func emitError(_ message: String) {
        eventHandler(.error(redact(message)))
    }
}
