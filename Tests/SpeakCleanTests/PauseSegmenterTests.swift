import Foundation
import Testing
@testable import SpeakCleanCore

@Suite("PauseSegmenter")
struct PauseSegmenterTests {
    private func pcm(seconds: Double, amplitude: Int16) -> Data {
        let count = Int(seconds * 16_000)
        let samples = (0..<count).map { $0 % 2 == 0 ? amplitude : -amplitude }
        return samples.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    @Test func cutsAtPauseAndKeepsAllSpeech() {
        var segmenter = PauseSegmenter()
        let first = pcm(seconds: 9, amplitude: 3_000) + pcm(seconds: 1, amplitude: 0)
        let second = pcm(seconds: 2, amplitude: 3_000)
        let segments = segmenter.append(first + second)
        let tail = segmenter.pending
        #expect(segments.count == 1)
        #expect((segments.first ?? Data()) + (tail ?? Data()) == first + second)
    }

    @Test func dropsSilentTailAfterACut() {
        var segmenter = PauseSegmenter()
        let segments = segmenter.append(pcm(seconds: 9, amplitude: 3_000) + pcm(seconds: 2, amplitude: 0))
        #expect(segments.count == 1)
        #expect(segmenter.pending == nil)
    }

    @Test func quietSpeechIsNotDropped() {
        var segmenter = PauseSegmenter()
        let audio = pcm(seconds: 3, amplitude: 80) // RMS 0.0024
        #expect(segmenter.append(audio).isEmpty)
        #expect(segmenter.pending == audio)
    }

    @Test func forcesCutDuringContinuousSpeech() {
        var segmenter = PauseSegmenter()
        let audio = pcm(seconds: 45, amplitude: 3_000)
        let segments = segmenter.append(audio)
        let tail = segmenter.pending ?? Data()
        #expect(segments.count >= 2)
        #expect(segments.allSatisfy { $0.count <= 20 * 32_000 })
        #expect(segments.reduce(Data(), +) + tail == audio)
    }

    @Test func joinsSegmentsByScript() {
        #expect(joinTranscripts(["Hello.", "", "World."]) == "Hello. World.")
        #expect(joinTranscripts(["你好。", "再见。"]) == "你好。再见。")
    }

    @Test func partialAndFinishReuseTranscribedSegments() async throws {
        let transcription = SegmentedTranscription { "\($0.count / 32_000)s." }
        transcription.append(pcm(seconds: 9, amplitude: 3_000) + pcm(seconds: 1, amplitude: 0))
        transcription.append(pcm(seconds: 2, amplitude: 3_000))
        let partial = try await transcription.partial()
        let final = try await transcription.finish()
        #expect(partial == final)
        #expect(final.split(separator: " ").count == 2)
    }
}
