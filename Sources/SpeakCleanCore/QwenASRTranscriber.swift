@preconcurrency import AVFoundation
import Foundation

/// Selectable speech-to-text backend.
public enum STTProvider: String, CaseIterable, Codable, Sendable, Identifiable {
    /// Apple's on-device `SpeechAnalyzer` + `DictationTranscriber`.
    case appleNative = "apple-native"
    /// Alibaba Cloud Model Studio (DashScope) `qwen-audio-3.1-asr-flash`.
    case qwenASRFlash = "qwen-audio-3.1-asr-flash"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .appleNative:
            return "Apple SpeechAnalyzer (On-Device)"
        case .qwenASRFlash:
            return "Qwen-Audio-3.1-ASR-Flash"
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

/// Stateless HTTP client for Alibaba Cloud DashScope's OpenAI-compatible
/// `qwen-audio-3.1-asr-flash` speech recognition API.
///
/// Authenticates via `DASHSCOPE_API_KEY` (resolved in order: explicit override
/// from Settings → process environment → `~/.env`).
public enum QwenASRClient {

    /// Default DashScope model ID for short-audio speech recognition.
    public static let defaultModel = "qwen-audio-3.1-asr-flash"

    /// Default OpenAI-compatible DashScope base URL (China / Beijing).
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

    /// Resolve the DashScope OpenAI-compatible base URL from:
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

    /// Build the `/chat/completions` URL for a given base URL.
    public static func chatCompletionsURL(baseURL: String) -> URL? {
        let normalized = normalizeBaseURL(baseURL)
        guard !normalized.isEmpty else { return nil }
        if normalized.hasSuffix("/chat/completions") {
            return URL(string: normalized)
        }
        return URL(string: "\(normalized)/chat/completions")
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

    /// Build the JSON request body for `qwen-audio-3.1-asr-flash`.
    /// Exposed internally so unit tests can inspect exact wire payload shape.
    static func buildRequestBody(
        wavData: Data,
        dictionary: [String],
        model: String = defaultModel
    ) throws -> Data {
        let dataURI = "data:audio/wav;base64,\(wavData.base64EncodedString())"
        var messages: [ASRMessage] = []

        let contextTerms = dictionary
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if !contextTerms.isEmpty {
            messages.append(.system(contextTerms.joined(separator: ", ")))
        }
        messages.append(.userAudio(dataURI: dataURI))

        let payload = ASRRequest(
            model: model,
            messages: messages,
            stream: false,
            asrOptions: .init(enableITN: true)
        )
        return try JSONEncoder().encode(payload)
    }

    /// Transcribe 16-bit PCM WAV bytes through DashScope `qwen-audio-3.1-asr-flash`.
    public static func transcribe(
        wavData: Data,
        dictionary: [String],
        model: String = defaultModel,
        apiKey: String? = nil,
        baseURL: String? = nil,
        session: URLSession = .shared
    ) async throws -> String {
        guard !wavData.isEmpty else { return "" }

        guard let resolvedKey = resolveAPIKey(override: apiKey) else {
            throw ASRError(
                reason: "DashScope API key missing. Add ~/.dashscope/api_key, DASHSCOPE_API_KEY in ~/.env, or Settings."
            )
        }

        let effectiveBase = resolveBaseURL(override: baseURL)
        guard let url = chatCompletionsURL(baseURL: effectiveBase) else {
            throw ASRError(reason: "Invalid DashScope base URL: \(effectiveBase)")
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(resolvedKey)", forHTTPHeaderField: "Authorization")
        request.httpBody = try buildRequestBody(wavData: wavData, dictionary: dictionary, model: model)
        request.timeoutInterval = 60

        let t0 = CFAbsoluteTimeGetCurrent()
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw ASRError(
                reason: "DashScope unreachable — check your internet connection (\(error.localizedDescription))"
            )
        }
        let elapsedMs = Int(((CFAbsoluteTimeGetCurrent() - t0) * 1000).rounded())

        let statusCode = (response as? HTTPURLResponse)?.statusCode ?? -1
        let decoded = try? JSONDecoder().decode(ASRResponse.self, from: data)

        guard statusCode == 200 else {
            if statusCode == 401 || statusCode == 403 {
                throw ASRError(
                    reason: "DashScope API key rejected (HTTP \(statusCode)). Check DASHSCOPE_API_KEY and region endpoint."
                )
            }
            if let apiMsg = decoded?.error?.message, !apiMsg.isEmpty {
                throw ASRError(reason: "DashScope error (HTTP \(statusCode)): \(apiMsg)")
            }
            throw ASRError(reason: "DashScope returned HTTP \(statusCode)")
        }

        guard let decoded else {
            throw ASRError(reason: "DashScope returned unreadable response")
        }
        if let apiMsg = decoded.error?.message, !apiMsg.isEmpty {
            throw ASRError(reason: "DashScope error: \(apiMsg)")
        }

        let transcript = (decoded.choices?.first?.message.content ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let audioKB = Int((Double(wavData.count) / 1024.0).rounded())
        print("[qwen-asr] model=\(model) latency=\(elapsedMs)ms audio=\(audioKB)KB chars=\(transcript.count)")
        return transcript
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

    private struct ASRRequest: Encodable {
        let model: String
        let messages: [ASRMessage]
        let stream: Bool
        let asrOptions: ASROptions

        enum CodingKeys: String, CodingKey {
            case model
            case messages
            case stream
            case asrOptions = "asr_options"
        }

        struct ASROptions: Encodable {
            let enableITN: Bool

            enum CodingKeys: String, CodingKey {
                case enableITN = "enable_itn"
            }
        }
    }

    private enum ASRMessage: Encodable {
        case system(String)
        case userAudio(dataURI: String)

        enum CodingKeys: String, CodingKey {
            case role
            case content
        }

        struct ContentPart: Encodable {
            let type: String
            let inputAudio: InputAudio

            enum CodingKeys: String, CodingKey {
                case type
                case inputAudio = "input_audio"
            }

            struct InputAudio: Encodable {
                let data: String
            }
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            switch self {
            case .system(let text):
                try container.encode("system", forKey: .role)
                try container.encode(text, forKey: .content)
            case .userAudio(let dataURI):
                try container.encode("user", forKey: .role)
                let part = ContentPart(type: "input_audio", inputAudio: .init(data: dataURI))
                try container.encode([part], forKey: .content)
            }
        }
    }

    private struct ASRResponse: Decodable {
        let choices: [Choice]?
        let error: APIError?

        struct Choice: Decodable {
            let message: Message

            struct Message: Decodable {
                let content: String?
            }
        }

        struct APIError: Decodable {
            let message: String?
        }
    }
}

/// Microphone recorder backed by `AVAudioEngine` that writes 16 kHz mono 16-bit
/// PCM WAV audio and transcribes it on `stop(...)` via `QwenASRClient`.
@MainActor
public final class QwenASRTranscriber {
    public struct Error: LocalizedError {
        public let reason: String
        public var errorDescription: String? { reason }
    }

    private static let targetSampleRate: Double = 16_000

    private var session: Session?

    public init() {}

    /// Begin capturing microphone audio to a 16 kHz mono WAV file.
    /// When `audioOutputURL` is provided (debug mode), writes directly to that
    /// path and keeps the file after `stop(...)`; otherwise uses a temporary
    /// file that is cleaned up after transcription.
    public func start(audioOutputURL: URL? = nil) async throws {
        guard session == nil else {
            throw Error(reason: "Recording already in progress")
        }

        guard let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: Self.targetSampleRate,
            channels: 1,
            interleaved: true
        ) else {
            throw Error(reason: "Could not create 16 kHz PCM audio format")
        }

        let isTemporary: Bool
        let recordingURL: URL
        if let audioOutputURL {
            recordingURL = audioOutputURL
            isTemporary = false
        } else {
            recordingURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("speakclean-qwen-\(UUID().uuidString).wav")
            isTemporary = true
        }

        let engine = AVAudioEngine()
        let hwFormat = engine.inputNode.outputFormat(forBus: 0)
        guard let converter = AVAudioConverter(from: hwFormat, to: targetFormat) else {
            throw Error(reason: "Could not build audio converter \(hwFormat) → \(targetFormat)")
        }

        let audioWriter: AudioFileWriter
        do {
            audioWriter = try AudioFileWriter(url: recordingURL, format: targetFormat)
        } catch {
            throw Error(reason: "Could not open audio recorder: \(error.localizedDescription)")
        }

        let bridge = TapBridge(
            converter: converter,
            targetFormat: targetFormat,
            hwFormat: hwFormat,
            audioWriter: audioWriter
        )
        engine.inputNode.installTap(onBus: 0, bufferSize: 4096, format: hwFormat) { @Sendable buffer, _ in
            bridge.handle(buffer: buffer)
        }

        do {
            try engine.start()
        } catch {
            engine.inputNode.removeTap(onBus: 0)
            audioWriter.finish()
            if isTemporary {
                try? FileManager.default.removeItem(at: recordingURL)
            }
            throw Error(reason: "Audio engine failed: \(error.localizedDescription)")
        }

        session = Session(
            engine: engine,
            audioWriter: audioWriter,
            bridge: bridge,
            recordingURL: recordingURL,
            isTemporary: isTemporary
        )
    }

    /// Stop recording, flush the WAV file, and transcribe it with DashScope.
    public func stop(
        dictionary: [String],
        model: String = QwenASRClient.defaultModel,
        apiKey: String? = nil,
        baseURL: String? = nil
    ) async throws -> String {
        guard let s = session else {
            throw Error(reason: "No recording in progress")
        }
        defer {
            session = nil
            if s.isTemporary {
                try? FileManager.default.removeItem(at: s.recordingURL)
            }
        }

        s.engine.inputNode.removeTap(onBus: 0)
        s.engine.stop()
        s.audioWriter.finish()

        guard s.bridge.capturedFrames > 0 else { return "" }

        let wavData: Data
        do {
            wavData = try Data(contentsOf: s.recordingURL)
        } catch {
            throw Error(reason: "Could not read recorded audio: \(error.localizedDescription)")
        }

        // Standard WAV header is 44 bytes; skip empty files.
        guard wavData.count > 44 else { return "" }

        return try await QwenASRClient.transcribe(
            wavData: wavData,
            dictionary: dictionary,
            model: model,
            apiKey: apiKey,
            baseURL: baseURL
        )
    }

    /// Abort the active recording without uploading audio.
    public func cancel() {
        guard let s = session else { return }
        defer {
            session = nil
            if s.isTemporary {
                try? FileManager.default.removeItem(at: s.recordingURL)
            }
        }

        s.engine.inputNode.removeTap(onBus: 0)
        s.engine.stop()
        s.audioWriter.finish()
    }

    // MARK: - Private

    private final class TapBridge: @unchecked Sendable {
        let converter: AVAudioConverter
        let targetFormat: AVAudioFormat
        let hwFormat: AVAudioFormat
        let audioWriter: AudioFileWriter
        private let lock = NSLock()
        private var _capturedFrames: Int64 = 0

        var capturedFrames: Int64 {
            lock.lock()
            defer { lock.unlock() }
            return _capturedFrames
        }

        init(
            converter: AVAudioConverter,
            targetFormat: AVAudioFormat,
            hwFormat: AVAudioFormat,
            audioWriter: AudioFileWriter
        ) {
            self.converter = converter
            self.targetFormat = targetFormat
            self.hwFormat = hwFormat
            self.audioWriter = audioWriter
        }

        private final class OnceBox: @unchecked Sendable {
            var provided = false
        }

        func handle(buffer: AVAudioPCMBuffer) {
            let ratio = targetFormat.sampleRate / hwFormat.sampleRate
            let outCapacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 512
            guard let out = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: outCapacity) else {
                return
            }
            let once = OnceBox()
            var err: NSError?
            // Keep converter resampler filter state alive across tap callbacks.
            _ = converter.convert(to: out, error: &err) { _, statusPtr in
                if once.provided {
                    statusPtr.pointee = .noDataNow
                    return nil
                }
                once.provided = true
                statusPtr.pointee = .haveData
                return buffer
            }
            if err == nil && out.frameLength > 0 {
                lock.lock()
                _capturedFrames += Int64(out.frameLength)
                lock.unlock()
                audioWriter.write(out)
            }
        }
    }

    private struct Session {
        let engine: AVAudioEngine
        let audioWriter: AudioFileWriter
        let bridge: TapBridge
        let recordingURL: URL
        let isTemporary: Bool
    }
}
