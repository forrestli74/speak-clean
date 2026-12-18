@preconcurrency import AVFoundation
import Foundation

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
    private var engine: AVAudioEngine?
    private var bridge: TapBridge?

    /// Create a capture that optionally writes a WAV file to `fileURL`.
    /// - Parameters:
    ///   - fileURL: WAV output path (debug audio, or a temporary file for
    ///     local transcription). Pass `nil` to skip disk writes (cloud
    ///     streaming with debug mode off).
    ///   - onPCM: Invoked on the audio thread with raw s16le PCM chunks
    ///     (16 kHz, mono). Must be thread-safe.
    init(fileURL: URL?, onPCM: (@Sendable (Data) -> Void)? = nil) throws {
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

        let bridge = TapBridge(
            converter: converter,
            targetFormat: targetFormat,
            hwFormat: hwFormat,
            audioWriter: audioWriter,
            onPCM: onPCM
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
            onPCM: (@Sendable (Data) -> Void)?
        ) {
            self.converter = converter
            self.targetFormat = targetFormat
            self.hwFormat = hwFormat
            self.audioWriter = audioWriter
            self.onPCM = onPCM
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
        }
    }
}
