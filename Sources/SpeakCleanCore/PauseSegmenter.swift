import Foundation

/// Cuts a live 16 kHz mono s16le stream into segments at pauses, so a
/// file-based STT model can transcribe while the user is still talking.
///
/// The silence threshold follows the loudest frame heard so far, so quiet
/// microphones are not mistaken for silence.
struct PauseSegmenter {
    static let sampleRate = 16_000
    static let frameSamples = 320 // 20 ms
    private static let frameBytes = frameSamples * 2
    private static let pauseFrames = 35      // 0.7 s
    private static let minFrames = 400       // 8 s
    private static let maxFrames = 1_000     // 20 s
    private static let searchFrames = 250    // look back 5 s for a forced cut
    private static let minThreshold: Float = 0.0012
    private static let relativeThreshold: Float = 0.08

    private var buffer = Data()
    private var levels: [Float] = []
    private var peak: Float = 0
    private var quietFrames = 0
    private var hasSpeech = false
    private var emitted = false

    private var threshold: Float { max(Self.minThreshold, peak * Self.relativeThreshold) }

    /// Add PCM and return any segments that are now complete.
    mutating func append(_ pcm: Data) -> [Data] {
        buffer.append(pcm)
        var segments: [Data] = []
        while buffer.count >= (levels.count + 1) * Self.frameBytes {
            let level = rms(frame: levels.count)
            levels.append(level)
            peak = max(peak, level)
            if level >= threshold {
                hasSpeech = true
                quietFrames = 0
            } else {
                quietFrames += 1
            }

            if hasSpeech, quietFrames >= Self.pauseFrames, levels.count >= Self.minFrames {
                segments.append(cut(afterFrames: levels.count))
            } else if levels.count >= Self.maxFrames {
                segments.append(cut(afterFrames: quietestFrame()))
            }
        }
        return segments
    }

    /// The audio after the last cut. `nil` when it is only silence after an
    /// earlier segment; a recording with no cut is always returned whole.
    var pending: Data? {
        guard !buffer.isEmpty, hasSpeech || !emitted else { return nil }
        return buffer
    }

    private mutating func cut(afterFrames count: Int) -> Data {
        let bytes = count * Self.frameBytes
        let segment = Data(buffer.prefix(bytes))
        buffer = Data(buffer.dropFirst(bytes))
        levels.removeFirst(count)
        hasSpeech = levels.contains { $0 >= threshold }
        quietFrames = 0
        emitted = true
        return segment
    }

    private func quietestFrame() -> Int {
        let candidates = (levels.count - Self.searchFrames)..<(levels.count - 5)
        let best = candidates.min { window($0) < window($1) }
        return (best ?? levels.count - 1) + 1
    }

    private func window(_ center: Int) -> Float {
        levels[(center - 5)..<(center + 5)].reduce(0, +)
    }

    private func rms(frame: Int) -> Float {
        buffer.withUnsafeBytes { raw in
            var sum: Float = 0
            let offset = frame * Self.frameBytes
            for i in 0..<Self.frameSamples {
                let sample = Int16(littleEndian: raw.loadUnaligned(fromByteOffset: offset + i * 2, as: Int16.self))
                let value = Float(sample) / 32_768
                sum += value * value
            }
            return (sum / Float(Self.frameSamples)).squareRoot()
        }
    }
}
