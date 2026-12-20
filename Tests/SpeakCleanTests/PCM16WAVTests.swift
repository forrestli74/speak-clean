import Foundation
import Testing
@testable import SpeakCleanCore

@Suite("PCM16WAV")
struct PCM16WAVTests {
    @Test func encodesValidHeaderAndPayload() {
        let pcm = Data([0, 0, 1, 0, 2, 0, 3, 0])
        let wav = PCM16WAV.encode(pcm: pcm)

        #expect(wav.count == 44 + pcm.count)
        #expect(String(data: wav[0..<4], encoding: .utf8) == "RIFF")
        #expect(String(data: wav[8..<12], encoding: .utf8) == "WAVE")
        #expect(String(data: wav[12..<16], encoding: .utf8) == "fmt ")
        #expect(String(data: wav[36..<40], encoding: .utf8) == "data")
        #expect(Array(wav[4..<8]) == [44, 0, 0, 0])
        #expect(Array(wav[24..<28]) == [0x80, 0x3E, 0, 0]) // 16000 Hz
        #expect(Array(wav[40..<44]) == [8, 0, 0, 0])
        #expect(wav[44...] == pcm)
    }
}
