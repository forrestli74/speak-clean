import AVFoundation
import Foundation

/// Configuration for the lightweight energy-based voice activity detector.
///
/// The detector only observes audio; it never mutates or gates the stream sent
/// to `SpeechAnalyzer`. Its events are used to decide when a paused recording
/// should refresh the live preview.
public struct VoiceActivityConfiguration: Sendable, Equatable {
    /// How long speech must stay below `speechKeepRMS` before the speech run
    /// ends and a `.paused` event fires. This single length controls both
    /// hangover and preview pause timing.
    public var pauseDuration: TimeInterval
    /// Analysis frame length. 20 ms balances responsiveness and compute.
    public var frameDuration: TimeInterval
    /// RMS threshold (normalized 0...1) that starts a speech run.
    public var speechStartRMS: Float
    /// Lower RMS threshold that keeps an active speech run alive.
    public var speechKeepRMS: Float
    public init(
        pauseDuration: TimeInterval = 0.3,
        frameDuration: TimeInterval = 0.020,
        speechStartRMS: Float = 0.012,
        speechKeepRMS: Float = 0.0072
    ) {
        let clampedFrame = max(frameDuration, 0.001)
        self.frameDuration = clampedFrame
        self.pauseDuration = max(pauseDuration, clampedFrame)
        self.speechStartRMS = max(speechStartRMS, 0)
        self.speechKeepRMS = max(min(speechKeepRMS, speechStartRMS), 0)
    }
}

/// Events emitted by the VAD. Purely advisory: recording still ends only when
/// the user presses the shortcut again.
public enum VoiceActivityEvent: Sendable, Equatable {
    case speechStarted
    case paused(duration: TimeInterval)
}

/// Streaming energy VAD with hysteresis and one configurable silence length
/// that ends a speech run and triggers a preview. Pure value type; safe to
/// unit test without a microphone.
///
/// Chosen after benchmarking against peak, mean-absolute, and RMS+ZCR
/// candidates (Apple `SpeechDetector` crashed in file mode during evaluation):
/// RMS + hysteresis costs ~6.8 µs per audio second (~0.27% of on-device STT
/// CPU time, ~0.02% of STT wall time) while giving the most robust speech/pause
/// segmentation of the lightweight candidates.
public struct VoiceActivityDetector: Sendable {
    public let configuration: VoiceActivityConfiguration
    public let sampleRate: Double

    private let frameLength: Int
    private var sumSquares: Double = 0
    private var frameSamples: Int = 0
    private var isInSpeech = false
    private var hasSpoken = false
    private var silentFrames = 0
    private var pauseEmitted = false

    public init(configuration: VoiceActivityConfiguration, sampleRate: Double) {
        self.configuration = configuration
        self.sampleRate = max(sampleRate, 1)
        self.frameLength = max(1, Int((configuration.frameDuration * sampleRate).rounded()))
    }

    private var pauseFrames: Int {
        max(1, Int((configuration.pauseDuration / configuration.frameDuration).rounded(.up)))
    }

    /// Convenience for tests and offline analysis.
    public mutating func process(_ samples: [Float]) -> [VoiceActivityEvent] {
        var events: [VoiceActivityEvent] = []
        process(samples) { events.append($0) }
        return events
    }

    /// Process a sample array without allocating an events array.
    public mutating func process(_ samples: [Float], emit: (VoiceActivityEvent) -> Void) {
        samples.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return }
            process(base: base, count: buffer.count, emit: emit)
        }
    }

    /// Process normalized mono float samples. No allocation occurs inside this
    /// loop; callers append emitted events if needed.
    public mutating func process(
        base: UnsafePointer<Float>,
        count: Int,
        emit: (VoiceActivityEvent) -> Void
    ) {
        var index = 0
        while index < count {
            let take = min(frameLength - frameSamples, count - index)
            for j in 0..<take {
                let v = Double(base[index + j])
                sumSquares += v * v
            }
            frameSamples += take
            index += take

            guard frameSamples == frameLength else { continue }
            let rms = Float(sqrt(sumSquares / Double(frameLength)))
            sumSquares = 0
            frameSamples = 0
            handleFrame(rms: rms, emit: emit)
        }
    }

    private mutating func handleFrame(rms: Float, emit: (VoiceActivityEvent) -> Void) {
        if isInSpeech {
            if rms >= configuration.speechKeepRMS {
                silentFrames = 0
            } else {
                silentFrames += 1
            }
        } else if rms >= configuration.speechStartRMS {
            isInSpeech = true
            hasSpoken = true
            silentFrames = 0
            pauseEmitted = false
            emit(.speechStarted)
            return
        } else if hasSpoken {
            silentFrames += 1
        }

        if hasSpoken && !pauseEmitted && silentFrames >= pauseFrames {
            isInSpeech = false
            pauseEmitted = true
            emit(.paused(duration: Double(silentFrames) * configuration.frameDuration))
        }
    }
}

/// Runs `VoiceActivityDetector` on copies of converted audio buffers off the
/// realtime tap callback. The STT input stream is untouched.
public final class VoiceActivityMonitor: @unchecked Sendable {
    private let queue = DispatchQueue(label: "local.speakclean.vad", qos: .utility)
    private let onEvent: @Sendable (VoiceActivityEvent) -> Void
    private var detector: VoiceActivityDetector

    public init(
        configuration: VoiceActivityConfiguration,
        sampleRate: Double,
        onEvent: @escaping @Sendable (VoiceActivityEvent) -> Void
    ) {
        self.detector = VoiceActivityDetector(configuration: configuration, sampleRate: sampleRate)
        self.onEvent = onEvent
    }

    /// Copy mono PCM from `buffer` and analyze asynchronously. Called from the
    /// audio tap thread; copy cost is a few KB per tap callback.
    public func enqueue(_ buffer: AVAudioPCMBuffer) {
        guard let samples = Self.copyMonoSamples(from: buffer) else { return }
        queue.async { [self] in
            _ = detector.process(samples) { event in onEvent(event) }
        }
    }

    /// Wait for queued work to finish. Used when tearing down a session.
    public func finish() {
        queue.sync {}
    }

    private static func copyMonoSamples(from buffer: AVAudioPCMBuffer) -> [Float]? {
        let frames = Int(buffer.frameLength)
        guard frames > 0 else { return nil }
        let format = buffer.format
        let stride = format.isInterleaved ? Int(format.channelCount) : 1
        guard stride > 0 else { return nil }

        if let channels = buffer.floatChannelData {
            let source = channels[0]
            var samples = [Float](repeating: 0, count: frames)
            for i in 0..<frames {
                samples[i] = source[i * stride]
            }
            return samples
        }
        if let channels = buffer.int16ChannelData {
            let source = channels[0]
            var samples = [Float](repeating: 0, count: frames)
            for i in 0..<frames {
                samples[i] = Float(source[i * stride]) / 32768.0
            }
            return samples
        }
        return nil
    }
}
