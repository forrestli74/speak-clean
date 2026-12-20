@preconcurrency import AVFoundation
import Foundation

/// Minimal 16-bit PCM WAV encoder used for in-progress local transcription
/// snapshots (never written to disk).
enum PCM16WAV {
    static func encode(pcm: Data, sampleRate: UInt32 = 16_000, channels: UInt16 = 1) -> Data {
        let bits: UInt16 = 16
        let blockAlign = channels * bits / 8
        let byteRate = sampleRate * UInt32(blockAlign)
        var data = Data()
        data.reserveCapacity(44 + pcm.count)
        data.append(contentsOf: Array("RIFF".utf8))
        appendUInt32(UInt32(36 + pcm.count), to: &data)
        data.append(contentsOf: Array("WAVE".utf8))
        data.append(contentsOf: Array("fmt ".utf8))
        appendUInt32(16, to: &data)
        appendUInt16(1, to: &data) // PCM
        appendUInt16(channels, to: &data)
        appendUInt32(sampleRate, to: &data)
        appendUInt32(byteRate, to: &data)
        appendUInt16(blockAlign, to: &data)
        appendUInt16(bits, to: &data)
        data.append(contentsOf: Array("data".utf8))
        appendUInt32(UInt32(pcm.count), to: &data)
        data.append(pcm)
        return data
    }

    private static func appendUInt16(_ value: UInt16, to data: inout Data) {
        var v = value.littleEndian
        withUnsafeBytes(of: &v) { data.append(contentsOf: $0) }
    }

    private static func appendUInt32(_ value: UInt32, to data: inout Data) {
        var v = value.littleEndian
        withUnsafeBytes(of: &v) { data.append(contentsOf: $0) }
    }
}

/// Captures microphone audio as 16 kHz mono 16-bit PCM for non-Apple STT
/// backends. Optionally mirrors the converted buffers to a WAV file on disk.
///
/// The realtime tap runs through a non-isolated `TapBridge` so Swift 6's
/// actor-isolation checks don't fire on the audio thread. Each converted
/// buffer is copied to a `Data` chunk and handed to `onPCM` for streaming;
/// `AudioFileWriter` handles optional WAV persistence off the audio thread.
@MainActor
final class Microphone16kCapture {
    struct Failure: LocalizedError {
        let reason: String
        var errorDescription: String? { reason }
    }

    static let targetSampleRate: Double = 16_000

    let targetFormat: AVAudioFormat
    private let onPCM: (@Sendable (Data) -> Void)?
    private let audioWriter: AudioFileWriter?
    private let voiceActivityConfiguration: VoiceActivityConfiguration?
    private let onVoiceActivity: (@Sendable (VoiceActivityEvent) -> Void)?
    private var engine: AVAudioEngine?
    private var bridge: TapBridge?

    /// Create a capture that optionally writes a WAV file to `fileURL`.
    /// - Parameters:
    ///   - fileURL: WAV output path (debug audio, or a temporary file for
    ///     local transcription). Pass `nil` to skip disk writes (cloud
    ///     streaming with debug mode off).
    ///   - onPCM: Invoked on the audio thread with raw s16le PCM chunks
    ///     (16 kHz, mono). Must be thread-safe.
    convenience init(fileURL: URL?, onPCM: (@Sendable (Data) -> Void)? = nil) throws {
        try self.init(
            fileURL: fileURL,
            onPCM: onPCM,
            voiceActivityConfiguration: nil,
            onVoiceActivity: nil
        )
    }

    init(
        fileURL: URL?,
        onPCM: (@Sendable (Data) -> Void)? = nil,
        voiceActivityConfiguration: VoiceActivityConfiguration?,
        onVoiceActivity: (@Sendable (VoiceActivityEvent) -> Void)?
    ) throws {
        guard let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: Self.targetSampleRate,
            channels: 1,
            interleaved: true
        ) else {
            throw Failure(reason: "Could not create 16 kHz PCM audio format")
        }
        self.targetFormat = targetFormat
        self.onPCM = onPCM
        self.voiceActivityConfiguration = voiceActivityConfiguration
        self.onVoiceActivity = onVoiceActivity
        if let fileURL {
            do {
                self.audioWriter = try AudioFileWriter(url: fileURL, format: targetFormat)
            } catch {
                throw Failure(reason: "Could not open audio recorder: \(error.localizedDescription)")
            }
        } else {
            self.audioWriter = nil
        }
    }

    /// Install the audio tap and start the engine.
    func start() throws {
        guard engine == nil else {
            throw Failure(reason: "Recording already in progress")
        }

        let engine = AVAudioEngine()
        let hwFormat = engine.inputNode.outputFormat(forBus: 0)
        guard let converter = AVAudioConverter(from: hwFormat, to: targetFormat) else {
            throw Failure(reason: "Could not build audio converter \(hwFormat) → \(targetFormat)")
        }

        let activityMonitor: VoiceActivityMonitor? = voiceActivityConfiguration.flatMap { configuration in
            guard let onVoiceActivity else { return nil }
            return VoiceActivityMonitor(
                configuration: configuration,
                sampleRate: targetFormat.sampleRate,
                onEvent: onVoiceActivity
            )
        }
        let bridge = TapBridge(
            converter: converter,
            targetFormat: targetFormat,
            hwFormat: hwFormat,
            audioWriter: audioWriter,
            onPCM: onPCM,
            activityMonitor: activityMonitor
        )
        engine.inputNode.installTap(onBus: 0, bufferSize: 4096, format: hwFormat) { @Sendable buffer, _ in
            bridge.handle(buffer: buffer)
        }

        do {
            try engine.start()
        } catch {
            engine.inputNode.removeTap(onBus: 0)
            audioWriter?.finish()
            throw Failure(reason: "Audio engine failed: \(error.localizedDescription)")
        }

        self.engine = engine
        self.bridge = bridge
    }

    /// Number of 16 kHz frames captured so far.
    var capturedFrames: Int64 {
        bridge?.capturedFrames ?? 0
    }

    /// Stop the engine, flush the WAV writer, and return the captured frame count.
    @discardableResult
    func stop() -> Int64 {
        guard let engine else { return 0 }
        let frames = capturedFrames
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        audioWriter?.finish()
        self.engine = nil
        self.bridge = nil
        return frames
    }

    // MARK: - Tap bridge

    private final class TapBridge: @unchecked Sendable {
        let converter: AVAudioConverter
        let targetFormat: AVAudioFormat
        let hwFormat: AVAudioFormat
        let audioWriter: AudioFileWriter?
        let onPCM: (@Sendable (Data) -> Void)?
        let activityMonitor: VoiceActivityMonitor?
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
            audioWriter: AudioFileWriter?,
            onPCM: (@Sendable (Data) -> Void)?,
            activityMonitor: VoiceActivityMonitor?
        ) {
            self.converter = converter
            self.targetFormat = targetFormat
            self.hwFormat = hwFormat
            self.audioWriter = audioWriter
            self.onPCM = onPCM
            self.activityMonitor = activityMonitor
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
            guard err == nil, out.frameLength > 0 else { return }

            lock.lock()
            _capturedFrames += Int64(out.frameLength)
            lock.unlock()

            audioWriter?.write(out)

            if let onPCM, let channelData = out.int16ChannelData {
                let byteCount = Int(out.frameLength) * Int(out.format.channelCount) * MemoryLayout<Int16>.size
                onPCM(Data(bytes: channelData[0], count: byteCount))
            }
            activityMonitor?.enqueue(out)
        }
    }
}
