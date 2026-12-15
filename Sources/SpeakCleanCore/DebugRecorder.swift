@preconcurrency import AVFoundation
import Foundation

/// Thread-safe WAV writer for capturing audio buffers during a recording
/// session without blocking the realtime audio tap callback.
///
/// Buffers passed to `write(_:)` are copied synchronously (a few KB per tap
/// callback) and appended to an `AVAudioFile` on a private serial queue.
/// Call `finish()` after stopping the audio engine to flush pending writes
/// and finalize the WAV header deterministically.
public final class AudioFileWriter: @unchecked Sendable {
    private let queue = DispatchQueue(label: "local.speakclean.debug-audio-writer", qos: .utility)
    private var file: AVAudioFile?
    private var closed = false

    /// Create a WAV file at `url` accepting PCM buffers in `format`.
    /// Audio is written on disk as standard 16-bit signed linear PCM WAV so
    /// the resulting file plays cleanly in Quick Look, QuickTime, and CLI tools.
    public init(url: URL, format: AVAudioFormat) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: format.sampleRate,
            AVNumberOfChannelsKey: Int(format.channelCount),
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        self.file = try AVAudioFile(
            forWriting: url,
            settings: settings,
            commonFormat: format.commonFormat,
            interleaved: format.isInterleaved
        )
    }

    deinit {
        finish()
    }

    /// Copy `buffer` and enqueue it for writing to disk. Safe to call from
    /// an audio tap thread; no-op once `finish()` has been called.
    public func write(_ buffer: AVAudioPCMBuffer) {
        guard let copy = Self.copyBuffer(buffer) else { return }
        let box = UncheckedSendableBox(copy)
        queue.async { [self] in
            guard !closed, let file else { return }
            do {
                try file.write(from: box.value)
            } catch {
                print("[debug] audio write failed: \(error.localizedDescription)")
            }
        }
    }

    /// Drain all queued writes and close the underlying audio file so its
    /// WAV header reflects the final frame count. Idempotent.
    public func finish() {
        queue.sync {
            guard !closed else { return }
            closed = true
            file = nil
        }
    }

    /// Deep-copy a PCM buffer so the caller (e.g. `SpeechAnalyzer`) retains
    /// exclusive ownership of the original buffer.
    private static func copyBuffer(_ source: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        let frameLength = source.frameLength
        guard frameLength > 0,
              let copy = AVAudioPCMBuffer(pcmFormat: source.format, frameCapacity: frameLength) else {
            return nil
        }
        copy.frameLength = frameLength
        let srcList = UnsafeMutableAudioBufferListPointer(source.mutableAudioBufferList)
        let dstList = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
        guard srcList.count == dstList.count else { return nil }
        for index in 0..<srcList.count {
            guard let srcData = srcList[index].mData, let dstData = dstList[index].mData else {
                continue
            }
            let byteCount = min(Int(srcList[index].mDataByteSize), Int(dstList[index].mDataByteSize))
            memcpy(dstData, srcData, byteCount)
            dstList[index].mDataByteSize = UInt32(byteCount)
        }
        return copy
    }

    private struct UncheckedSendableBox<Value>: @unchecked Sendable {
        let value: Value
        init(_ value: Value) { self.value = value }
    }
}

/// Manages the local artifact folder for a single debug recording session:
///
/// ```
/// <baseDirectory>/<yyyy-MM-dd_HH-mm-ss.SSS>/
///   ├── audio.wav       # PCM audio fed to SpeechAnalyzer
///   ├── transcript.txt  # Raw STT output from SpeechAnalyzer
///   ├── cleaned.txt     # Cleaned output from DeepSeek
///   └── metadata.json   # Timings, model, dictionary, raw/cleaned text, error
/// ```
public struct DebugRecordingSession: Sendable {
    public struct Metadata: Codable, Equatable, Sendable {
        public let timestamp: String
        public let model: String
        public let locale: String
        public let dictionary: [String]
        public let transcribeMs: Int?
        public let cleanMs: Int?
        public let totalMs: Int?
        public let raw: String?
        public let cleaned: String?
        public let audioFile: String?
        public let error: String?

        public init(
            timestamp: String,
            model: String,
            locale: String,
            dictionary: [String],
            transcribeMs: Int?,
            cleanMs: Int?,
            totalMs: Int?,
            raw: String?,
            cleaned: String?,
            audioFile: String? = "audio.wav",
            error: String? = nil
        ) {
            self.timestamp = timestamp
            self.model = model
            self.locale = locale
            self.dictionary = dictionary
            self.transcribeMs = transcribeMs
            self.cleanMs = cleanMs
            self.totalMs = totalMs
            self.raw = raw
            self.cleaned = cleaned
            self.audioFile = audioFile
            self.error = error
        }
    }

    public let directoryURL: URL
    public let startedAt: Date

    public var audioURL: URL { directoryURL.appendingPathComponent("audio.wav") }
    public var transcriptURL: URL { directoryURL.appendingPathComponent("transcript.txt") }
    public var cleanedURL: URL { directoryURL.appendingPathComponent("cleaned.txt") }
    public var metadataURL: URL { directoryURL.appendingPathComponent("metadata.json") }

    /// Create a fresh timestamped folder inside `baseDirectory`.
    /// Appends `-2`, `-3`, … if a folder for the same millisecond already exists.
    public static func begin(
        in baseDirectory: URL,
        now: Date = Date(),
        timeZone: TimeZone = .current
    ) throws -> DebugRecordingSession {
        let fm = FileManager.default
        try fm.createDirectory(at: baseDirectory, withIntermediateDirectories: true)

        let baseName = formatFolderTimestamp(now, timeZone: timeZone)
        var candidate = baseDirectory.appendingPathComponent(baseName, isDirectory: true)
        var suffix = 2
        while fm.fileExists(atPath: candidate.path) {
            candidate = baseDirectory.appendingPathComponent("\(baseName)-\(suffix)", isDirectory: true)
            suffix += 1
        }
        try fm.createDirectory(at: candidate, withIntermediateDirectories: true)
        return DebugRecordingSession(directoryURL: candidate, startedAt: now)
    }

    /// Write raw STT transcript to `transcript.txt`.
    public func saveTranscript(_ raw: String) throws {
        try Data(raw.utf8).write(to: transcriptURL, options: .atomic)
    }

    /// Write cleaned text to `cleaned.txt`.
    public func saveCleaned(_ cleaned: String) throws {
        try Data(cleaned.utf8).write(to: cleanedURL, options: .atomic)
    }

    /// Write structured session metadata to `metadata.json`.
    public func saveMetadata(_ metadata: Metadata) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(metadata)
        try data.write(to: metadataURL, options: .atomic)
    }

    /// Format a Date as ISO-8601 with fractional seconds in `timeZone` for `metadata.json`.
    public static func formatISOTimestamp(_ date: Date, timeZone: TimeZone = .current) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = timeZone
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }

    /// Format a Date as a Finder-friendly, lexicographically sortable folder name
    /// (`yyyy-MM-dd_HH-mm-ss.SSS`).
    static func formatFolderTimestamp(_ date: Date, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss.SSS"
        return formatter.string(from: date)
    }
}
