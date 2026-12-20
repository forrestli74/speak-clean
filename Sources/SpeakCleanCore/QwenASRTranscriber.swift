@preconcurrency import AVFoundation
import Foundation

/// Selectable speech-to-text backend.
public enum STTProvider: String, CaseIterable, Codable, Sendable, Identifiable {
    /// Apple's on-device `SpeechAnalyzer` + `DictationTranscriber`.
    case appleNative = "apple-native"
    /// Alibaba Cloud Model Studio (DashScope) `qwen-audio-3.1-asr-flash-streaming`.
    /// Keeps the legacy raw value so existing saved preferences keep working.
    case qwenASRFlash = "qwen-audio-3.1-asr-flash"
    /// Local `Qwen3-ASR 1.7B` GGUF served by a warm `llama-server`.
    case qwen3ASRLocal = "qwen3-asr-1.7b-local"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .appleNative:
            return "Apple SpeechAnalyzer (On-Device)"
        case .qwenASRFlash:
            return "Qwen-Audio-3.1-ASR-Flash"
        case .qwen3ASRLocal:
            return "Qwen3-ASR 1.7B (Local)"
        }
    }
}

/// Preset DashScope OpenAI-compatible regional endpoints.
public enum DashScopeEndpointPreset: Equatable, Sendable {
    case china
    case international
    case custom

    public static let chinaBaseURL = "https://dashscope.aliyuncs.com/compatible-mode/v1"
    public static let internationalBaseURL = "https://dashscope-intl.aliyuncs.com/compatible-mode/v1"

    public var baseURL: String? {
        switch self {
        case .china: return Self.chinaBaseURL
        case .international: return Self.internationalBaseURL
        case .custom: return nil
        }
    }

    public static func from(baseURL: String) -> DashScopeEndpointPreset {
        let normalized = QwenASRClient.normalizeBaseURL(baseURL)
        if normalized.isEmpty || normalized == chinaBaseURL {
            return .china
        }
        if normalized == internationalBaseURL {
            return .international
        }
        return .custom
    }
}

/// Stateless client helpers for Alibaba Cloud DashScope's real-time
/// `qwen-audio-3.1-asr-flash-streaming` WebSocket API.
///
/// Authenticates via `DASHSCOPE_API_KEY` (resolved in order: explicit override
/// from Settings → process environment → `~/.dashscope/api_key` → `~/.env`).
public enum QwenASRClient {

    /// Default DashScope model ID for real-time short-audio speech recognition.
    public static let defaultModel = "qwen-audio-3.1-asr-flash-streaming"

    /// Default DashScope base URL (China / Beijing).
    /// International accounts use `DashScopeEndpointPreset.internationalBaseURL`.
    public static let defaultBaseURL = DashScopeEndpointPreset.chinaBaseURL

    /// Standard DashScope SDK key file (`~/.dashscope/api_key`), containing
    /// the raw API key on a single line.
    public static var defaultAPIKeyFileURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".dashscope")
            .appendingPathComponent("api_key")
    }

    /// Trim whitespace and trailing slashes from a base URL string.
    public static func normalizeBaseURL(_ raw: String) -> String {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        return trimmed
    }

    /// Resolve a DashScope API key from:
    /// 1. `override` (e.g. a non-empty key saved in Settings),
    /// 2. `environment["DASHSCOPE_API_KEY"]`,
    /// 3. `apiKeyFileURL` (default `~/.dashscope/api_key`),
    /// 4. `DASHSCOPE_API_KEY=...` in `dotEnvURL` (default `~/.env`).
    public static func resolveAPIKey(
        override: String? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        apiKeyFileURL: URL? = defaultAPIKeyFileURL,
        dotEnvURL: URL? = TextCleaner.defaultDotEnvURL
    ) -> String? {
        if let override {
            let trimmed = override.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        if let envValue = environment["DASHSCOPE_API_KEY"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !envValue.isEmpty {
            return envValue
        }
        if let apiKeyFileURL,
           let data = try? Data(contentsOf: apiKeyFileURL),
           let text = String(data: data, encoding: .utf8),
           let key = parsePlainKeyFile(text) {
            return key
        }
        if let dotEnvURL,
           let data = try? Data(contentsOf: dotEnvURL),
           let text = String(data: data, encoding: .utf8),
           let fileValue = TextCleaner.parseDotEnvValue(for: "DASHSCOPE_API_KEY", in: text) {
            return fileValue
        }
        return nil
    }

    /// Parse a plain-text API key file such as `~/.dashscope/api_key`.
    /// Reads the first non-empty, non-comment line; supports either a raw key
    /// or `DASHSCOPE_API_KEY=...` syntax, stripping optional matching quotes.
    static func parsePlainKeyFile(_ text: String) -> String? {
        if let envStyle = TextCleaner.parseDotEnvValue(for: "DASHSCOPE_API_KEY", in: text) {
            return envStyle
        }
        for rawLine in text.split(whereSeparator: \.isNewline) {
            var line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            if line.count >= 2,
               (line.hasPrefix("\"") && line.hasSuffix("\""))
                || (line.hasPrefix("'") && line.hasSuffix("'")) {
                line = String(line.dropFirst().dropLast())
            }
            if !line.isEmpty { return line }
        }
        return nil
    }

    /// Resolve the DashScope HTTP base URL from:
    /// 1. `override` (e.g. a non-empty URL saved in Settings),
    /// 2. `environment["DASHSCOPE_BASE_URL"]`,
    /// 3. `DASHSCOPE_BASE_URL=...` in `dotEnvURL` (default `~/.env`),
    /// 4. `defaultBaseURL`.
    public static func resolveBaseURL(
        override: String? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        dotEnvURL: URL? = TextCleaner.defaultDotEnvURL
    ) -> String {
        if let resolved = resolveSetting(
            key: "DASHSCOPE_BASE_URL",
            override: override,
            environment: environment,
            dotEnvURL: dotEnvURL
        ) {
            let normalized = normalizeBaseURL(resolved)
            if !normalized.isEmpty { return normalized }
        }
        return defaultBaseURL
    }

    /// Build the `/models` URL for a given base URL.
    public static func modelsURL(baseURL: String) -> URL? {
        let normalized = normalizeBaseURL(baseURL)
        guard !normalized.isEmpty else { return nil }
        if normalized.hasSuffix("/chat/completions") {
            let root = String(normalized.dropLast("/chat/completions".count))
            return URL(string: "\(root)/models")
        }
        return URL(string: "\(normalized)/models")
    }

    /// Map an HTTP OpenAI-compatible base URL (or a full `ws(s)://.../api-ws/...`
    /// endpoint) to the DashScope real-time inference WebSocket URL.
    public static func streamingWebSocketURL(baseURL: String) -> URL? {
        let normalized = normalizeBaseURL(baseURL)
        guard !normalized.isEmpty, let components = URLComponents(string: normalized) else {
            return nil
        }
        let scheme = components.scheme?.lowercased() ?? ""
        if scheme == "ws" || scheme == "wss" {
            if components.path.contains("/api-ws/") {
                return components.url
            }
            guard let host = components.host else { return nil }
            var out = URLComponents()
            out.scheme = scheme
            out.host = host
            out.port = components.port
            out.path = "/api-ws/v1/inference"
            return out.url
        }
        guard let host = components.host, scheme == "http" || scheme == "https" else {
            return nil
        }
        var out = URLComponents()
        out.scheme = scheme == "http" ? "ws" : "wss"
        out.host = host
        out.port = components.port
        out.path = "/api-ws/v1/inference"
        return out.url
    }

    /// Build the `run-task` JSON frame for a streaming recognition task.
    /// Dictionary entries become DashScope instant hotwords.
    static func buildRunTaskRequest(
        taskID: String,
        model: String = defaultModel,
        dictionary: [String]
    ) throws -> Data {
        let terms = dictionary
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let vocabulary: [String: Int]? = terms.isEmpty
            ? nil
            : Dictionary(uniqueKeysWithValues: terms.map { ($0, 5) })

        let envelope = RunTaskEnvelope(
            header: .init(action: "run-task", taskID: taskID, streaming: "duplex"),
            payload: .init(
                taskGroup: "audio",
                task: "asr",
                function: "recognition",
                model: model,
                parameters: .init(
                    format: "pcm",
                    sampleRate: 16_000,
                    vadModel: "near_meeting_16k",
                    maxSentenceSilence: 500,
                    vocabulary: vocabulary
                ),
                input: .init()
            )
        )
        return try JSONEncoder().encode(envelope)
    }

    /// Build the `finish-task` JSON frame sent after the last audio chunk.
    static func buildFinishTaskRequest(taskID: String) throws -> Data {
        let envelope = FinishTaskEnvelope(
            header: .init(action: "finish-task", taskID: taskID, streaming: "duplex"),
            payload: .init(input: .init())
        )
        return try JSONEncoder().encode(envelope)
    }

    // MARK: - Helpers

    private static func resolveSetting(
        key: String,
        override: String?,
        environment: [String: String],
        dotEnvURL: URL?
    ) -> String? {
        if let override {
            let trimmed = override.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        if let envValue = environment[key]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !envValue.isEmpty {
            return envValue
        }
        if let dotEnvURL,
           let data = try? Data(contentsOf: dotEnvURL),
           let text = String(data: data, encoding: .utf8),
           let fileValue = TextCleaner.parseDotEnvValue(for: key, in: text) {
            return fileValue
        }
        return nil
    }

    // MARK: - Wire types

    public struct ASRError: LocalizedError, Sendable {
        public let reason: String
        public var errorDescription: String? { reason }
    }

    private struct RunTaskEnvelope: Encodable {
        let header: Header
        let payload: Payload

        struct Header: Encodable {
            let action: String
            let taskID: String
            let streaming: String

            enum CodingKeys: String, CodingKey {
                case action
                case taskID = "task_id"
                case streaming
            }
        }

        struct Payload: Encodable {
            let taskGroup: String
            let task: String
            let function: String
            let model: String
            let parameters: Parameters
            let input: Input

            enum CodingKeys: String, CodingKey {
                case taskGroup = "task_group"
                case task, function, model, parameters, input
            }
        }

        struct Parameters: Encodable {
            let format: String
            let sampleRate: Int
            let vadModel: String
            let maxSentenceSilence: Int
            let vocabulary: [String: Int]?

            enum CodingKeys: String, CodingKey {
                case format
                case sampleRate = "sample_rate"
                case vadModel = "vad_model"
                case maxSentenceSilence = "max_sentence_silence"
                case vocabulary
            }
        }

        struct Input: Encodable {}
    }

    private struct FinishTaskEnvelope: Encodable {
        let header: Header
        let payload: Payload

        struct Header: Encodable {
            let action: String
            let taskID: String
            let streaming: String

            enum CodingKeys: String, CodingKey {
                case action
                case taskID = "task_id"
                case streaming
            }
        }

        struct Payload: Encodable {
            let input: Input
        }

        struct Input: Encodable {}
    }
}

// MARK: - Server events

/// Decoded DashScope streaming server event (only the fields the app uses).
struct QwenASRServerEvent: Decodable, Sendable {
    let header: Header?
    let payload: Payload?

    struct Header: Decodable, Sendable {
        let event: String?
        let errorMessage: String?
        let errorCode: String?

        enum CodingKeys: String, CodingKey {
            case event
            case errorMessage = "error_message"
            case errorCode = "error_code"
        }
    }

    struct Payload: Decodable, Sendable {
        let output: Output?
        let message: String?

        struct Output: Decodable, Sendable {
            let sentence: Sentence?
        }

        struct Sentence: Decodable, Sendable {
            let sentenceID: Int?
            let text: String?
            let sentenceEnd: Bool?
            let heartbeat: Bool?

            enum CodingKeys: String, CodingKey {
                case sentenceID = "sentence_id"
                case text
                case sentenceEnd = "sentence_end"
                case heartbeat
            }
        }
    }

    var errorDescription: String? {
        let message = header?.errorMessage ?? payload?.message
        let trimmed = message?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmed.isEmpty { return trimmed }
        return header?.errorCode
    }
}

/// Collects finalized sentence text from `result-generated` events.
actor QwenASRTranscriptAccumulator {
    private var finals: [Int: String] = [:]
    private var partials: [Int: String] = [:]
    private var anonymous: [String] = []
    private var anonymousPartial: String = ""

    func record(sentenceID: Int?, text: String) {
        if let sentenceID {
            finals[sentenceID] = text
            partials.removeValue(forKey: sentenceID)
        } else {
            anonymous.append(text)
            anonymousPartial = ""
        }
    }

    func recordPartial(sentenceID: Int?, text: String) {
        if let sentenceID {
            partials[sentenceID] = text
        } else {
            anonymousPartial = text
        }
    }

    func transcript() -> String {
        let ordered = finals.keys.sorted().map { finals[$0] ?? "" } + anonymous
        return ordered.joined().trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func snapshot() -> TranscriptUpdate {
        let committed = transcript()
        let partialIDs = Set(partials.keys).subtracting(finals.keys).sorted()
        let volatile = (partialIDs.compactMap { partials[$0] }.joined() + anonymousPartial)
            .trimmingCharacters(in: .whitespaces)
        return TranscriptUpdate(committed: committed, volatile: volatile)
    }
}

/// Microphone recorder backed by `AVAudioEngine` that streams 16 kHz mono
/// PCM chunks over DashScope's real-time WebSocket API while the user speaks.
/// Results are ready immediately after `stop()` sends `finish-task`.
@MainActor
public final class QwenASRTranscriber {
    public struct Error: LocalizedError, Sendable {
        public let reason: String
        public var errorDescription: String? { reason }
    }

    private var session: Session?

    /// Called on the main actor when streaming partial/final sentence text changes.
    public var onTranscriptUpdate: ((TranscriptUpdate) -> Void)?

    /// Called from a background queue when the VAD emits an event.
    public var onVoiceActivity: (@Sendable (VoiceActivityEvent) -> Void)?

    /// Enables the parallel timing-only VAD on the microphone capture.
    public var voiceActivityConfiguration: VoiceActivityConfiguration?

    public init() {}

    /// Begin capturing audio and open the streaming recognition task.
    ///
    /// The audio engine starts before the WebSocket handshake completes, so
    /// the first few hundred milliseconds of speech are buffered and sent as
    /// soon as the server responds with `task-started`.
    public func start(
        audioOutputURL: URL? = nil,
        dictionary: [String] = [],
        model: String = QwenASRClient.defaultModel,
        apiKey: String? = nil,
        baseURL: String? = nil
    ) async throws {
        guard session == nil else {
            throw Error(reason: "Recording already in progress")
        }

        guard let resolvedKey = QwenASRClient.resolveAPIKey(override: apiKey) else {
            throw Error(reason: "DashScope API key missing. Add ~/.dashscope/api_key, DASHSCOPE_API_KEY in ~/.env, or Settings.")
        }
        let resolvedBase = QwenASRClient.resolveBaseURL(override: baseURL)
        guard let wsURL = QwenASRClient.streamingWebSocketURL(baseURL: resolvedBase) else {
            throw Error(reason: "Invalid DashScope base URL: \(resolvedBase)")
        }

        let (chunks, continuation) = AsyncStream<Data>.makeStream()
        let capture: Microphone16kCapture
        do {
            capture = try Microphone16kCapture(
                fileURL: audioOutputURL,
                onPCM: { data in continuation.yield(data) },
                voiceActivityConfiguration: voiceActivityConfiguration,
                onVoiceActivity: onVoiceActivity
            )
            try capture.start()
        } catch {
            continuation.finish()
            throw Error(reason: error.localizedDescription)
        }

        let taskID = UUID().uuidString
        var socket: URLSessionWebSocketTask?
        do {
            var request = URLRequest(url: wsURL)
            request.setValue("Bearer \(resolvedKey)", forHTTPHeaderField: "Authorization")
            let ws = URLSession.shared.webSocketTask(with: request)
            ws.resume()
            socket = ws

            let runTaskData = try QwenASRClient.buildRunTaskRequest(
                taskID: taskID,
                model: model,
                dictionary: dictionary
            )
            try await ws.send(.string(String(decoding: runTaskData, as: UTF8.self)))

            let firstEvent = try await Self.receiveEvent(from: ws, timeoutSeconds: 15)
            guard firstEvent.header?.event == "task-started" else {
                throw Error(reason: firstEvent.errorDescription ?? "DashScope streaming task failed to start")
            }

            let accumulator = QwenASRTranscriptAccumulator()
            let updateHandler = onTranscriptUpdate
            let finishData = try QwenASRClient.buildFinishTaskRequest(taskID: taskID)
            let finishString = String(decoding: finishData, as: UTF8.self)

            let senderTask: Task<Void, any Swift.Error> = Task {
                for await chunk in chunks {
                    try Task.checkCancellation()
                    try await ws.send(.data(chunk))
                }
                try Task.checkCancellation()
                try await ws.send(.string(finishString))
            }

            let receiverTask: Task<Void, any Swift.Error> = Task {
                while true {
                    try Task.checkCancellation()
                    let event = try await Self.receiveEvent(from: ws, timeoutSeconds: nil)
                    switch event.header?.event ?? "" {
                    case "result-generated":
                        if let sentence = event.payload?.output?.sentence,
                           sentence.heartbeat != true,
                           let text = sentence.text {
                            if sentence.sentenceEnd == true {
                                await accumulator.record(sentenceID: sentence.sentenceID, text: text)
                            } else {
                                await accumulator.recordPartial(sentenceID: sentence.sentenceID, text: text)
                            }
                            let update = await accumulator.snapshot()
                            updateHandler?(update)
                        }
                    case "task-finished":
                        return
                    case "task-failed":
                        throw Error(reason: event.errorDescription ?? "DashScope streaming task failed")
                    default:
                        break
                    }
                }
            }

            session = Session(
                capture: capture,
                socket: ws,
                chunkContinuation: continuation,
                senderTask: senderTask,
                receiverTask: receiverTask,
                accumulator: accumulator
            )
        } catch {
            capture.stop()
            continuation.finish()
            socket?.cancel(with: .goingAway, reason: nil)
            if let error = error as? Error { throw error }
            throw Error(reason: error.localizedDescription)
        }
    }

    /// Stop recording, flush the audio stream with `finish-task`, and wait
    /// for the final streaming results.
    public func stop() async throws -> String {
        guard let s = session else {
            throw Error(reason: "No recording in progress")
        }
        defer { session = nil }

        s.capture.stop()
        s.chunkContinuation.finish()

        var senderError: (any Swift.Error)?
        do {
            try await s.senderTask.value
        } catch {
            senderError = error
        }
        if let senderError {
            s.socket.cancel(with: .goingAway, reason: nil)
            s.receiverTask.cancel()
            throw Error(reason: senderError.localizedDescription)
        }

        do {
            try await s.receiverTask.value
        } catch {
            s.socket.cancel(with: .goingAway, reason: nil)
            if let error = error as? Error { throw error }
            throw Error(reason: error.localizedDescription)
        }
        s.socket.cancel(with: .normalClosure, reason: nil)
        return await s.accumulator.transcript()
    }

    /// Abort the active recording without waiting for transcription.
    public func cancel() {
        guard let s = session else { return }
        session = nil
        s.capture.stop()
        s.chunkContinuation.finish()
        s.senderTask.cancel()
        s.receiverTask.cancel()
        s.socket.cancel(with: .goingAway, reason: nil)
    }

    // MARK: - Private

    private static func receiveEvent(
        from socket: URLSessionWebSocketTask,
        timeoutSeconds: Double?
    ) async throws -> QwenASRServerEvent {
        @Sendable func receiveOnce() async throws -> QwenASRServerEvent {
            let message = try await socket.receive()
            let data: Data
            switch message {
            case .string(let text):
                data = Data(text.utf8)
            case .data(let payload):
                data = payload
            @unknown default:
                throw Error(reason: "Unsupported DashScope WebSocket message")
            }
            do {
                return try JSONDecoder().decode(QwenASRServerEvent.self, from: data)
            } catch {
                throw Error(reason: "Unreadable DashScope streaming response")
            }
        }

        if let timeoutSeconds {
            return try await withThrowingTaskGroup(of: QwenASRServerEvent.self) { group in
                group.addTask { try await receiveOnce() }
                group.addTask {
                    try await Task.sleep(for: .seconds(timeoutSeconds))
                    throw Error(reason: "DashScope streaming timed out")
                }
                guard let result = try await group.next() else {
                    throw Error(reason: "DashScope streaming timed out")
                }
                group.cancelAll()
                return result
            }
        }
        return try await receiveOnce()
    }

    private struct Session {
        let capture: Microphone16kCapture
        let socket: URLSessionWebSocketTask
        let chunkContinuation: AsyncStream<Data>.Continuation
        let senderTask: Task<Void, any Swift.Error>
        let receiverTask: Task<Void, any Swift.Error>
        let accumulator: QwenASRTranscriptAccumulator
    }
}
