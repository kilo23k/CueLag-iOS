import Foundation

struct GeminiLiveConfig {
    let apiKey: String
    let modelID: String
    let targetLanguageCode: String
    let echoTargetLanguage: Bool
    let systemInstruction: String
}

enum GeminiLiveEvent {
    case connected
    case inputTranscriptDelta(String)
    case outputTranscriptDelta(String)
    case turnComplete
    case goAway(timeLeft: String?)
    case error(String)
    case disconnected(String)
}

/// Direct Swift WebSocket client for Gemini Live BidiGenerateContent (v1beta).
/// Supports both `gemini-4-live-translate` (translationConfig) and `gemini-live-1`.
final class GeminiLiveClient: NSObject, URLSessionWebSocketDelegate {
    private let config: GeminiLiveConfig
    private var session: URLSession?
    private var webSocketTask: URLSessionWebSocketTask?
    private let eventHandler: (GeminiLiveEvent) -> Void

    private let stateLock = NSLock()
    private var isSetupComplete = false
    private var isClosed = false
    private var lastAudioSendDate = Date()
    private var keepaliveTask: Task<Void, Never>?

    init(config: GeminiLiveConfig, onEvent: @escaping (GeminiLiveEvent) -> Void) {
        self.config = config
        self.eventHandler = onEvent
        super.init()
    }

    func connect() {
        stateLock.lock()
        isClosed = false
        isSetupComplete = false
        stateLock.unlock()

        let encodedKey = config.apiKey
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? config.apiKey

        let urlString = "wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent?key=\(encodedKey)"
        guard let url = URL(string: urlString) else {
            eventHandler(.error("無效的 Gemini API Key 或 WebSocket URL"))
            return
        }

        let urlConfig = URLSessionConfiguration.default
        urlConfig.waitsForConnectivity = true
        urlConfig.timeoutIntervalForRequest = 30
        let urlSession = URLSession(configuration: urlConfig, delegate: self, delegateQueue: nil)
        self.session = urlSession

        let task = urlSession.webSocketTask(with: url)
        self.webSocketTask = task
        task.resume()
        receiveNextMessage()
        startKeepaliveLoop()
    }

    func disconnect() {
        stateLock.lock()
        isClosed = true
        isSetupComplete = false
        stateLock.unlock()

        keepaliveTask?.cancel()
        keepaliveTask = nil

        webSocketTask?.cancel(with: .normalClosure, reason: nil)
        webSocketTask = nil
        session?.invalidateAndCancel()
        session = nil
    }

    var isReady: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return isSetupComplete && !isClosed
    }

    /// Streams raw 16kHz 16-bit Little-Endian Mono PCM bytes.
    func sendPCM16kChunk(_ pcmData: Data) {
        guard isReady, let task = webSocketTask, !pcmData.isEmpty else { return }

        stateLock.lock()
        lastAudioSendDate = Date()
        stateLock.unlock()

        let payload: [String: Any] = [
            "realtimeInput": [
                "audio": [
                    "data": pcmData.base64EncodedString(),
                    "mimeType": "audio/pcm;rate=16000"
                ]
            ]
        ]

        guard let jsonData = try? JSONSerialization.data(withJSONObject: payload),
              let jsonText = String(data: jsonData, encoding: .utf8) else { return }

        task.send(.string(jsonText)) { [weak self] error in
            guard let self, let error else { return }
            self.stateLock.lock()
            let closed = self.isClosed
            self.stateLock.unlock()
            if !closed {
                self.eventHandler(.error("音訊送出失敗：\(error.localizedDescription)"))
            }
        }
    }

    // MARK: - URLSessionWebSocketDelegate

    func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didOpenWithProtocol protocol: String?
    ) {
        sendSetupMessage()
    }

    func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didCloseWith closeCode: URLSessionWebSocketTask.CloseCode,
        reason: Data?
    ) {
        let reasonStr = reason.flatMap { String(data: $0, encoding: .utf8) } ?? "code \(closeCode.rawValue)"
        stateLock.lock()
        let closed = isClosed
        isSetupComplete = false
        stateLock.unlock()
        if !closed {
            eventHandler(.disconnected("WebSocket 已關閉（\(reasonStr)）"))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        stateLock.lock()
        let closed = isClosed
        isSetupComplete = false
        stateLock.unlock()
        if !closed {
            eventHandler(.disconnected("連線中斷：\(error.localizedDescription)"))
        }
    }

    // MARK: - Protocol Handshake & Receive Loop

    private func sendSetupMessage() {
        let normalizedModel = config.modelID.hasPrefix("models/")
            ? config.modelID
            : "models/\(config.modelID)"

        let isTranslateModel = config.modelID.lowercased().contains("translate")

        var generationConfig: [String: Any] = [
            "responseModalities": ["AUDIO"]
        ]

        if isTranslateModel {
            generationConfig["translationConfig"] = [
                "targetLanguageCode": config.targetLanguageCode,
                "echoTargetLanguage": config.echoTargetLanguage
            ]
        }

        var setupDict: [String: Any] = [
            "model": normalizedModel,
            "inputAudioTranscription": [String: Any](),
            "outputAudioTranscription": [String: Any](),
            "generationConfig": generationConfig
        ]

        let trimmedInstruction = config.systemInstruction.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedInstruction.isEmpty {
            let finalPrompt: String
            if isTranslateModel {
                finalPrompt = trimmedInstruction
            } else {
                finalPrompt = """
                You are a silent real-time live stream subtitle translator.
                Listen continuously to the audio stream and IMMEDIATELY translate every spoken sentence into \(config.targetLanguageCode).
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
            eventHandler(.error("無法序列化 setup JSON"))
            return
        }

        webSocketTask?.send(.string(jsonText)) { [weak self] error in
            if let error {
                self?.eventHandler(.error("傳送 setup 失敗：\(error.localizedDescription)"))
            }
        }
    }

    private func receiveNextMessage() {
        webSocketTask?.receive { [weak self] result in
            guard let self else { return }
            self.stateLock.lock()
            let closed = self.isClosed
            self.stateLock.unlock()
            if closed { return }

            switch result {
            case .success(let message):
                switch message {
                case .string(let text):
                    if let data = text.data(using: .utf8) {
                        self.handleServerJSON(data)
                    }
                case .data(let data):
                    self.handleServerJSON(data)
                @unknown default:
                    break
                }
                self.receiveNextMessage()

            case .failure(let error):
                self.stateLock.lock()
                let wasClosed = self.isClosed
                self.isSetupComplete = false
                self.stateLock.unlock()
                if !wasClosed {
                    self.eventHandler(.disconnected("接收失敗：\(error.localizedDescription)"))
                }
            }
        }
    }

    private func handleServerJSON(_ data: Data) {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return
        }

        if obj["setupComplete"] != nil {
            stateLock.lock()
            isSetupComplete = true
            stateLock.unlock()
            eventHandler(.connected)
            return
        }

        if let goAway = obj["goAway"] as? [String: Any] {
            let timeLeft = goAway["timeLeft"] as? String
            eventHandler(.goAway(timeLeft: timeLeft))
            return
        }

        if let errObj = obj["error"] as? [String: Any] {
            let msg = errObj["message"] as? String ?? "Gemini API 錯誤"
            eventHandler(.error(msg))
            return
        }

        if let serverContent = obj["serverContent"] as? [String: Any] {
            if let inputTrans = serverContent["inputTranscription"] as? [String: Any],
               let text = inputTrans["text"] as? String,
               !text.isEmpty {
                eventHandler(.inputTranscriptDelta(text))
            }

            if let outputTrans = serverContent["outputTranscription"] as? [String: Any],
               let text = outputTrans["text"] as? String,
               !text.isEmpty {
                eventHandler(.outputTranscriptDelta(text))
            }

            if (serverContent["turnComplete"] as? Bool) == true ||
               (serverContent["generationComplete"] as? Bool) == true {
                eventHandler(.turnComplete)
            }
        }
    }

    private func idleSecondsSinceLastAudio() -> TimeInterval {
        stateLock.lock()
        defer { stateLock.unlock() }
        return Date().timeIntervalSince(lastAudioSendDate)
    }

    /// Prevents the 120-second BidiGenerateContent inactivity timeout during long silences.
    private func startKeepaliveLoop() {
        keepaliveTask?.cancel()
        keepaliveTask = Task { [weak self] in
            let zeroChunk = Data(count: 3200) // 100ms silence at 16kHz 16-bit mono
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 30_000_000_000)
                guard let self, self.isReady else { continue }
                if self.idleSecondsSinceLastAudio() >= 45.0 {
                    self.sendPCM16kChunk(zeroChunk)
                }
            }
        }
    }
}
