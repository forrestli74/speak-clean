import Testing
@testable import SpeakCleanCore

@Suite("VoiceActivityDetector")
struct VoiceActivityDetectorTests {
    private let sampleRate = 16_000.0

    private func speech(seconds: Double, amplitude: Float = 0.05) -> [Float] {
        let count = Int(sampleRate * seconds)
        return (0..<count).map { $0.isMultiple(of: 2) ? amplitude : -amplitude }
    }

    private func silence(seconds: Double) -> [Float] {
        [Float](repeating: 0, count: Int(sampleRate * seconds))
    }

    private func detector(pause: Double) -> VoiceActivityDetector {
        VoiceActivityDetector(
            configuration: VoiceActivityConfiguration(pauseDuration: pause),
            sampleRate: sampleRate
        )
    }

    @Test func defaultSilenceLengthIs300Milliseconds() {
        #expect(VoiceActivityConfiguration().pauseDuration == 0.3)
    }

    @Test func emitsSpeechStartedThenPausedAfterConfiguredSilence() {
        var vad = detector(pause: 1.2)
        var events = vad.process(speech(seconds: 0.5))
        events += vad.process(silence(seconds: 1.0))
        #expect(events == [.speechStarted])

        events += vad.process(silence(seconds: 0.2))
        #expect(events.count == 2)
        guard case .paused(let duration) = events.last else {
            Issue.record("Expected paused event, got \(events)")
            return
        }
        #expect(abs(duration - 1.2) < 0.001)
    }

    @Test func pauseLengthIsConfigurable() {
        var shortPause = detector(pause: 0.5)
        var events = shortPause.process(speech(seconds: 0.3))
        events += shortPause.process(silence(seconds: 0.6))
        #expect(events.count == 2)

        var longPause = detector(pause: 2.0)
        var longEvents = longPause.process(speech(seconds: 0.3))
        longEvents += longPause.process(silence(seconds: 1.5))
        #expect(longEvents == [.speechStarted])
        longEvents += longPause.process(silence(seconds: 0.6))
        #expect(longEvents.count == 2)
    }

    @Test func emitsPausedOnlyOncePerSilencePeriod() {
        var vad = detector(pause: 0.6)
        var events = vad.process(speech(seconds: 0.3))
        events += vad.process(silence(seconds: 3.0))
        #expect(events.count == 2)

        // Speaking again re-arms pause detection.
        events += vad.process(speech(seconds: 0.3))
        events += vad.process(silence(seconds: 0.7))
        #expect(events.count == 4)
        #expect(events[2] == .speechStarted)
        if case .paused = events[3] {} else {
            Issue.record("Expected second paused event, got \(events)")
        }
    }

    @Test func noPauseEventBeforeAnySpeech() {
        var vad = detector(pause: 0.5)
        #expect(vad.process(silence(seconds: 2.0)).isEmpty)
    }

    @Test func hysteresisKeepsSpeechActiveThroughQuietGap() {
        var vad = detector(pause: 0.5)
        var events = vad.process(speech(seconds: 0.3))
        // Below start threshold (0.012) but above keep threshold (0.0072):
        // should not emit speechStarted again or paused while still hanging over.
        events += vad.process(speech(seconds: 0.1, amplitude: 0.010))
        #expect(events == [.speechStarted])
        events += vad.process(silence(seconds: 0.6))
        #expect(events.count == 2)
    }

    @Test func quietAudioBelowStartThresholdDoesNotStartSpeech() {
        var vad = detector(pause: 0.5)
        var events = vad.process(speech(seconds: 0.5, amplitude: 0.010))
        events += vad.process(silence(seconds: 1.0))
        #expect(events.isEmpty)
    }

    @Test func chunkBoundariesDoNotChangeEvents() {
        var chunked = detector(pause: 0.8)
        let stream = speech(seconds: 0.4) + silence(seconds: 1.0)
        var chunkedEvents: [VoiceActivityEvent] = []
        var index = 0
        var chunkSize = 137
        while index < stream.count {
            let end = min(index + chunkSize, stream.count)
            chunkedEvents += chunked.process(Array(stream[index..<end]))
            index = end
            chunkSize = chunkSize == 137 ? 511 : 137
        }

        var whole = detector(pause: 0.8)
        let wholeEvents = whole.process(stream)
        #expect(chunkedEvents == wholeEvents)
        #expect(wholeEvents.count == 2)
    }
}
