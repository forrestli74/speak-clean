@preconcurrency import AVFoundation
import Darwin
import Foundation

// MARK: - Errors

/// User-facing errors for the local Qwen3-ASR backend.
public enum Qwen3LocalASRError: LocalizedError, Sendable, Equatable {
    case missingModel(directory: String)
    case missingServer
    case launchFailed(String)
    case requestFailed(String)

    public var errorDescription: String? {
        switch self {
        case .missingModel(let directory):
            return "Local Qwen3-ASR model not found in \(directory). Expected Qwen3-ASR-1.7B-Q8_0.gguf and mmproj-Qwen3-ASR-1.7B-Q8_0.gguf."
        case .missingServer:
            return "llama-server not found. Install llama.cpp (brew install llama.cpp) or set QWEN3_ASR_SERVER."
        case .launchFailed(let reason):
            return "Local Qwen3-ASR server failed to start: \(reason)"
        case .requestFailed(let reason):
            return "Local Qwen3-ASR failed: \(reason)"
        }
    }
}

// MARK: - Installation / paths

public struct Qwen3LocalASRInstallation: Sendable, Equatable {
    public let executable: URL
    public let model: URL
    public let mmproj: URL
    public let modelDirectory: URL

    public init(executable: URL, model: URL, mmproj: URL, modelDirectory: URL) {
        self.executable = executable
        self.model = model
        self.mmproj = mmproj
        self.modelDirectory = modelDirectory
    }
}

/// Resolves the local Qwen3-ASR GGUF model directory and `llama-server`
/// binary. Mirrors the video-link skill's locations so the existing
/// `~/asr-models/qwen3-asr-1.7b` download works unchanged.
public enum Qwen3LocalASRConfiguration {
    public static let modelFileName = "Qwen3-ASR-1.7B-Q8_0.gguf"
    public static let mmprojFileName = "mmproj-Qwen3-ASR-1.7B-Q8_0.gguf"
    public static let defaultModelDirectoryName = "qwen3-asr-1.7b"

    public static var defaultModelDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("asr-models", isDirectory: true)
            .appendingPathComponent(defaultModelDirectoryName, isDirectory: true)
    }

    /// Model directory: `QWEN3_ASR_DIR` env override, else
    /// `~/asr-models/qwen3-asr-1.7b`.
    public static func modelDirectory(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        if let override = environment["QWEN3_ASR_DIR"]?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !override.isEmpty {
            return URL(fileURLWithPath: NSString(string: override).expandingTildeInPath, isDirectory: true)
        }
        return defaultModelDirectory
    }

    /// Find `llama-server` from `QWEN3_ASR_SERVER`, `PATH`, or common
    /// Homebrew locations. Finder-launched `.app` bundles usually have a
    /// minimal `PATH`, so the absolute candidates matter.
    public static func resolveServerExecutable(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        fileExists: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }
    ) -> URL? {
        if let explicit = environment["QWEN3_ASR_SERVER"]?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !explicit.isEmpty {
            let path = NSString(string: explicit).expandingTildeInPath
            return fileExists(path) ? URL(fileURLWithPath: path) : nil
        }

        var candidates: [String] = []
        if let path = environment["PATH"] {
            for dir in path.split(separator: ":") {
                candidates.append(URL(fileURLWithPath: String(dir)).appendingPathComponent("llama-server").path)
            }
        }
        candidates.append("/opt/homebrew/bin/llama-server")
        candidates.append("/usr/local/bin/llama-server")
        candidates.append("/opt/local/bin/llama-server")

        for path in candidates where fileExists(path) {
            return URL(fileURLWithPath: path)
        }
        return nil
    }

    public static func resolve(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) throws -> Qwen3LocalASRInstallation {
        let directory = modelDirectory(environment: environment)
        let model = directory.appendingPathComponent(modelFileName)
        let mmproj = directory.appendingPathComponent(mmprojFileName)
        let fm = FileManager.default
        guard fm.fileExists(atPath: model.path), fm.fileExists(atPath: mmproj.path) else {
            throw Qwen3LocalASRError.missingModel(directory: directory.path)
        }
        guard let executable = resolveServerExecutable(environment: environment) else {
            throw Qwen3LocalASRError.missingServer
        }
        return Qwen3LocalASRInstallation(
            executable: executable,
            model: model,
            mmproj: mmproj,
            modelDirectory: directory
        )
    }
}

// MARK: - HTTP client

/// Wire helpers for llama-server's OpenAI-compatible speech endpoint.
public enum Qwen3LocalASRClient {
    public static let defaultModel = "qwen3-asr"

    /// Build the `/v1/chat/completions` request body carrying a base64 WAV
    /// data URI. Exposed internally for unit tests.
    static func buildRequestBody(
        wavData: Data,
        model: String = defaultModel,
        maxTokens: Int = 1024
    ) throws -> Data {
        let dataURI = "data:audio/wav;base64,\(wavData.base64EncodedString())"
        let payload = Request(
            model: model,
            messages: [
                .init(role: "user", content: [
                    .init(type: "input_audio", inputAudio: .init(data: dataURI)),
                ]),
            ],
            maxTokens: maxTokens,
            temperature: 0
        )
        return try JSONEncoder().encode(payload)
    }

    /// Extract the transcript from llama-server's chat completion response.
    /// Qwen3-ASR may prefix text with `<asr_text>`; strip it if present.
    static func parseResponse(_ data: Data) throws -> String {
        let decoded: Response
        do {
            decoded = try JSONDecoder().decode(Response.self, from: data)
        } catch {
            throw Qwen3LocalASRError.requestFailed("unreadable response (\(error.localizedDescription))")
        }
        if let message = decoded.error?.message, !message.isEmpty {
            throw Qwen3LocalASRError.requestFailed(message)
        }
        return normalizeTranscript(decoded.choices?.first?.message.content ?? "")
    }

    static func normalizeTranscript(_ raw: String) -> String {
        var text = raw
        if let range = text.range(of: "<asr_text>") {
            text = String(text[range.upperBound...])
        }
        if let range = text.range(of: "<|im_end|>") {
            text = String(text[..<range.lowerBound])
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Wire types

    private struct Request: Encodable {
        let model: String
        let messages: [Message]
        let maxTokens: Int
        let temperature: Double

        enum CodingKeys: String, CodingKey {
            case model, messages, temperature
            case maxTokens = "max_tokens"
        }

        struct Message: Encodable {
            let role: String
            let content: [ContentPart]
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
    }

    private struct Response: Decodable {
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

// MARK: - Warm server service

/// Thread-safe holder for the child `llama-server` process so app shutdown
/// can terminate it synchronously without hopping actors.
private final class LocalServerProcessBox: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var port: UInt16?

    func alivePort() -> UInt16? {
        lock.lock()
        defer { lock.unlock() }
        guard let process, process.isRunning, let port else {
            self.process = nil
            self.port = nil
            return nil
        }
        return port
    }

    func set(_ process: Process, port: UInt16) {
        lock.lock()
        let old = self.process
        self.process = process
        self.port = port
        lock.unlock()
        if let old, old.isRunning {
            old.terminate()
        }
    }

    func clear(matching process: Process? = nil) {
        lock.lock()
        if let process, self.process !== process {
            lock.unlock()
            return
        }
        let old = self.process
        self.process = nil
        self.port = nil
        lock.unlock()
        if let old, old.isRunning {
            old.terminate()
        }
    }

    func stopImmediately() {
        lock.lock()
        let old = self.process
        self.process = nil
        self.port = nil
        lock.unlock()
        if let old, old.isRunning {
            old.terminate()
        }
    }
}

/// Keeps a warm `llama-server` process alive for the local Qwen3-ASR option,
/// so each dictation pays only inference (~0.3–0.8 s) instead of a ~7 s
/// model load.
public actor Qwen3LocalASRService {
    public static let shared = Qwen3LocalASRService()

    private nonisolated let box = LocalServerProcessBox()
    private var prepareTask: Task<UInt16, Error>?

    private init() {}

    /// Validate installation files (no process launch).
    public static func validateInstallation(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) throws {
        _ = try Qwen3LocalASRConfiguration.resolve(environment: environment)
    }

    /// Start (or reuse) the warm local server and return its port.
    /// Concurrent callers share one startup task.
    public func prepare() async throws -> UInt16 {
        let installation = try Qwen3LocalASRConfiguration.resolve()

        if let port = box.alivePort(), await isHealthy(port: port) {
            return port
        }

        if let task = prepareTask {
            return try await task.value
        }

        box.stopImmediately()
        let task = Task { try await self.launchServer(installation: installation) }
        prepareTask = task
        do {
            let port = try await task.value
            prepareTask = nil
            return port
        } catch {
            prepareTask = nil
            throw error
        }
    }

    /// Transcribe a 16 kHz mono WAV payload using the warm local server.
    public func transcribe(wavData: Data) async throws -> String {
        guard !wavData.isEmpty else { return "" }
        let port = try await prepare()
        guard let url = URL(string: "http://127.0.0.1:\(port)/v1/chat/completions") else {
            throw Qwen3LocalASRError.requestFailed("invalid local server URL")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 60
        request.httpBody = try Qwen3LocalASRClient.buildRequestBody(wavData: wavData)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            throw Qwen3LocalASRError.requestFailed(error.localizedDescription)
        }
        let statusCode = (response as? HTTPURLResponse)?.statusCode ?? -1
        guard statusCode == 200 else {
            if let message = Self.serverErrorMessage(data) {
                throw Qwen3LocalASRError.requestFailed(message)
            }
            throw Qwen3LocalASRError.requestFailed("HTTP \(statusCode)")
        }
        return try Qwen3LocalASRClient.parseResponse(data)
    }

    /// Terminate the warm server (e.g. switching away from the local
    /// provider or switching providers).
    public func stop() {
        prepareTask?.cancel()
        prepareTask = nil
        box.stopImmediately()
    }

    /// Synchronous, actor-independent termination for app quit.
    public nonisolated func stopImmediately() {
        box.stopImmediately()
    }

    // MARK: - Startup

    private func launchServer(installation: Qwen3LocalASRInstallation) async throws -> UInt16 {
        let port = try Self.findFreePort()
        let process = Process()
        process.executableURL = installation.executable
        process.arguments = [
            "-m", installation.model.path,
            "--mmproj", installation.mmproj.path,
            "--host", "127.0.0.1",
            "--port", "\(port)",
            "--ctx-size", "4096",
            "--parallel", "1",
            "--no-ui",
        ]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            throw Qwen3LocalASRError.launchFailed(error.localizedDescription)
        }
        box.set(process, port: port)

        let deadline = ContinuousClock.now + .seconds(40)
        while ContinuousClock.now < deadline {
            if !process.isRunning {
                box.clear(matching: process)
                throw Qwen3LocalASRError.launchFailed("llama-server exited during startup (status \(process.terminationStatus))")
            }
            if await isHealthy(port: port) {
                return port
            }
            try? await Task.sleep(for: .milliseconds(120))
            if Task.isCancelled {
                box.clear(matching: process)
                throw CancellationError()
            }
        }
        box.clear(matching: process)
        throw Qwen3LocalASRError.launchFailed("timed out waiting for llama-server health check")
    }

    private func isHealthy(port: UInt16) async -> Bool {
        guard let url = URL(string: "http://127.0.0.1:\(port)/health") else { return false }
        var request = URLRequest(url: url)
        request.timeoutInterval = 1
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            return (response as? HTTPURLResponse)?.statusCode == 200
        } catch {
            return false
        }
    }

    private static func serverErrorMessage(_ data: Data) -> String? {
        struct ErrBody: Decodable {
            let error: Err?
            struct Err: Decodable { let message: String? }
        }
        guard let body = try? JSONDecoder().decode(ErrBody.self, from: data) else { return nil }
        let message = body.error?.message?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (message?.isEmpty ?? true) ? nil : message
    }

    private static func findFreePort() throws -> UInt16 {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw Qwen3LocalASRError.launchFailed("could not create socket")
        }
        defer { close(fd) }

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")

        let bindResult = withUnsafePointer(to: &addr) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                bind(fd, sockaddrPointer, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else {
            throw Qwen3LocalASRError.launchFailed("could not bind localhost port")
        }

        var bound = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameResult = withUnsafeMutablePointer(to: &bound) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                getsockname(fd, sockaddrPointer, &length)
            }
        }
        guard nameResult == 0 else {
            throw Qwen3LocalASRError.launchFailed("could not read bound port")
        }
        return UInt16(bigEndian: bound.sin_port)
    }
}

// MARK: - Transcriber

/// Microphone recorder for the local Qwen3-ASR model. Captures 16 kHz mono
/// WAV locally, then sends it to the warm `llama-server` on stop.
@MainActor
public final class Qwen3LocalASRTranscriber {
    private var session: Session?

    /// Called from a background queue when the VAD emits an event.
    public var onVoiceActivity: (@Sendable (VoiceActivityEvent) -> Void)?

    /// Enables the parallel timing-only VAD on the microphone capture.
    public var voiceActivityConfiguration: VoiceActivityConfiguration?

    public init() {}

    /// Begin capturing microphone audio. When `audioOutputURL` is provided
    /// (debug mode), writes directly there; otherwise uses a temporary WAV
    /// that is removed after transcription.
    public func start(audioOutputURL: URL? = nil) async throws {
        guard session == nil else {
            throw Qwen3LocalASRTranscriber.Error(reason: "Recording already in progress")
        }

        let isTemporary: Bool
        let recordingURL: URL
        if let audioOutputURL {
            recordingURL = audioOutputURL
            isTemporary = false
        } else {
            recordingURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("speakclean-local-qwen-\(UUID().uuidString).wav")
            isTemporary = true
        }

        let pcmAccumulator = PCMAccumulator()
        let capture: Microphone16kCapture
        do {
            capture = try Microphone16kCapture(
                fileURL: recordingURL,
                onPCM: { data in pcmAccumulator.append(data) },
                voiceActivityConfiguration: voiceActivityConfiguration,
                onVoiceActivity: onVoiceActivity
            )
            try capture.start()
        } catch {
            if isTemporary {
                try? FileManager.default.removeItem(at: recordingURL)
            }
            throw Qwen3LocalASRTranscriber.Error(reason: error.localizedDescription)
        }

        session = Session(
            capture: capture,
            recordingURL: recordingURL,
            isTemporary: isTemporary,
            pcmAccumulator: pcmAccumulator
        )
    }

    /// Transcribe the audio captured so far using the warm local server.
    /// Used by the VAD-pause preview pipeline; the final `stop()` still
    /// transcribes the complete WAV file.
    public func partialTranscript() async throws -> String {
        guard let s = session else { return "" }
        let pcm = s.pcmAccumulator.snapshot()
        guard !pcm.isEmpty else { return "" }
        let wavData = PCM16WAV.encode(pcm: pcm)
        return try await Qwen3LocalASRService.shared.transcribe(wavData: wavData)
    }

    /// Stop recording, flush the WAV file, and send it to the warm local
    /// `llama-server`.
    public func stop() async throws -> String {
        guard let s = session else {
            throw Qwen3LocalASRTranscriber.Error(reason: "No recording in progress")
        }
        defer {
            session = nil
            if s.isTemporary {
                try? FileManager.default.removeItem(at: s.recordingURL)
            }
        }

        let frames = s.capture.stop()
        guard frames > 0 else { return "" }

        let wavData: Data
        do {
            wavData = try Data(contentsOf: s.recordingURL)
        } catch {
            throw Qwen3LocalASRTranscriber.Error(reason: "Could not read recorded audio: \(error.localizedDescription)")
        }
        guard wavData.count > 44 else { return "" }

        return try await Qwen3LocalASRService.shared.transcribe(wavData: wavData)
    }

    /// Abort the active recording without transcribing.
    public func cancel() {
        guard let s = session else { return }
        defer {
            session = nil
            if s.isTemporary {
                try? FileManager.default.removeItem(at: s.recordingURL)
            }
        }
        s.capture.stop()
    }

    public struct Error: LocalizedError, Sendable {
        public let reason: String
        public var errorDescription: String? { reason }
    }

    private struct Session {
        let capture: Microphone16kCapture
        let recordingURL: URL
        let isTemporary: Bool
        let pcmAccumulator: PCMAccumulator
    }

    private final class PCMAccumulator: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()

        func append(_ chunk: Data) {
            lock.lock()
            data.append(chunk)
            lock.unlock()
        }

        func snapshot() -> Data {
            lock.lock()
            defer { lock.unlock() }
            return data
        }
    }
}
