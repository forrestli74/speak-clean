import AVFoundation
import Foundation
import Testing
@testable import SpeakCleanCore
@testable import speak_clean

@Suite("AudioFileWriter")
struct AudioFileWriterTests {

    private func withTempDir(_ body: (URL) throws -> Void) throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("speakclean-audio-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try body(dir)
    }

    @Test func writesInt16MonoBuffersToValidWav() throws {
        try withTempDir { dir in
            let url = dir.appendingPathComponent("audio.wav")
            let format = AVAudioFormat(
                commonFormat: .pcmFormatInt16,
                sampleRate: 16_000,
                channels: 1,
                interleaved: true
            )!

            let writer = try AudioFileWriter(url: url, format: format)

            let buffer1 = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 400)!
            buffer1.frameLength = 400
            for i in 0..<400 {
                buffer1.int16ChannelData![0][i] = Int16(sin(Double(i) * 0.1) * 16_000)
            }

            let buffer2 = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 600)!
            buffer2.frameLength = 600
            for i in 0..<600 {
                buffer2.int16ChannelData![0][i] = Int16(sin(Double(i + 400) * 0.1) * 16_000)
            }

            writer.write(buffer1)
            writer.write(buffer2)
            writer.finish()
            // Second finish and post-finish write must be safe no-ops.
            writer.finish()
            writer.write(buffer1)

            let reader = try AVAudioFile(forReading: url)
            #expect(reader.length == 1_000)
            #expect(reader.fileFormat.sampleRate == 16_000)
            #expect(reader.fileFormat.channelCount == 1)

            let readBack = AVAudioPCMBuffer(
                pcmFormat: reader.processingFormat,
                frameCapacity: AVAudioFrameCount(reader.length)
            )!
            try reader.read(into: readBack)
            #expect(readBack.frameLength == 1_000)
            let hasNonZero = (0..<Int(readBack.frameLength)).contains { idx in
                abs(readBack.floatChannelData![0][idx]) > 0.01
            }
            #expect(hasNonZero)
        }
    }

    @Test func writesFloat32NonInterleavedStereoToValidWav() throws {
        try withTempDir { dir in
            let url = dir.appendingPathComponent("nested/audio.wav")
            let format = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: 48_000,
                channels: 2,
                interleaved: false
            )!

            let writer = try AudioFileWriter(url: url, format: format)
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 512)!
            buffer.frameLength = 512
            for i in 0..<512 {
                buffer.floatChannelData![0][i] = Float(sin(Double(i) * 0.05) * 0.5)
                buffer.floatChannelData![1][i] = Float(cos(Double(i) * 0.05) * 0.5)
            }
            writer.write(buffer)
            writer.finish()

            let reader = try AVAudioFile(forReading: url)
            #expect(reader.length == 512)
            #expect(reader.fileFormat.sampleRate == 48_000)
            #expect(reader.fileFormat.channelCount == 2)
        }
    }
}

@Suite("DebugRecordingSession")
struct DebugRecordingSessionTests {

    private func withTempDir(_ body: (URL) throws -> Void) throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("speakclean-debug-session-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try body(dir)
    }

    @Test func createsTimestampedFolderAndSavesAllArtifacts() throws {
        try withTempDir { baseDir in
            let fixedDate = Date(timeIntervalSince1970: 1_765_763_523.456)
            let utc = TimeZone(secondsFromGMT: 0)!
            let session = try DebugRecordingSession.begin(in: baseDir, now: fixedDate, timeZone: utc)

            #expect(FileManager.default.fileExists(atPath: session.directoryURL.path))
            #expect(session.directoryURL.lastPathComponent == "2025-12-15_01-52-03.456")
            #expect(session.audioURL.lastPathComponent == "audio.wav")
            #expect(session.transcriptURL.lastPathComponent == "transcript.txt")
            #expect(session.cleanedURL.lastPathComponent == "cleaned.txt")
            #expect(session.metadataURL.lastPathComponent == "metadata.json")

            try session.saveTranscript("uh hello world")
            try session.saveCleaned("hello world")

            let metadata = DebugRecordingSession.Metadata(
                timestamp: DebugRecordingSession.formatISOTimestamp(fixedDate, timeZone: utc),
                model: "deepseek-flash",
                locale: "en_US",
                dictionary: ["Winawer", "Jiaqi"],
                transcribeMs: 120,
                cleanMs: 430,
                totalMs: 550,
                raw: "uh hello world",
                cleaned: "hello world",
                error: nil
            )
            try session.saveMetadata(metadata)

            #expect(try String(contentsOf: session.transcriptURL, encoding: .utf8) == "uh hello world")
            #expect(try String(contentsOf: session.cleanedURL, encoding: .utf8) == "hello world")

            let decoded = try JSONDecoder().decode(
                DebugRecordingSession.Metadata.self,
                from: Data(contentsOf: session.metadataURL)
            )
            #expect(decoded == metadata)
            #expect(decoded.audioFile == "audio.wav")
            #expect(decoded.error == nil)
        }
    }

    @Test func appendsSuffixOnSameMillisecondCollision() throws {
        try withTempDir { baseDir in
            let fixedDate = Date(timeIntervalSince1970: 1_765_763_523.456)
            let utc = TimeZone(secondsFromGMT: 0)!

            let first = try DebugRecordingSession.begin(in: baseDir, now: fixedDate, timeZone: utc)
            let second = try DebugRecordingSession.begin(in: baseDir, now: fixedDate, timeZone: utc)
            let third = try DebugRecordingSession.begin(in: baseDir, now: fixedDate, timeZone: utc)

            #expect(first.directoryURL.lastPathComponent == "2025-12-15_01-52-03.456")
            #expect(second.directoryURL.lastPathComponent == "2025-12-15_01-52-03.456-2")
            #expect(third.directoryURL.lastPathComponent == "2025-12-15_01-52-03.456-3")
        }
    }

    @Test func savesPartialMetadataOnCleanupFailure() throws {
        try withTempDir { baseDir in
            let session = try DebugRecordingSession.begin(in: baseDir)
            try session.saveTranscript("raw text before failure")
            let metadata = DebugRecordingSession.Metadata(
                timestamp: DebugRecordingSession.formatISOTimestamp(session.startedAt),
                model: "deepseek-flash",
                locale: "en_US",
                dictionary: [],
                transcribeMs: 85,
                cleanMs: nil,
                totalMs: 310,
                raw: "raw text before failure",
                cleaned: nil,
                error: "DeepSeek unreachable"
            )
            try session.saveMetadata(metadata)

            #expect(FileManager.default.fileExists(atPath: session.transcriptURL.path))
            #expect(!FileManager.default.fileExists(atPath: session.cleanedURL.path))

            let decoded = try JSONDecoder().decode(
                DebugRecordingSession.Metadata.self,
                from: Data(contentsOf: session.metadataURL)
            )
            #expect(decoded.raw == "raw text before failure")
            #expect(decoded.cleaned == nil)
            #expect(decoded.error == "DeepSeek unreachable")
        }
    }

    @Test func prunesExpiredFoldersOlderThanSevenDaysAndKeepsRecentAndUnrelated() throws {
        try withTempDir { baseDir in
            let utc = TimeZone(secondsFromGMT: 0)!
            let sevenDays = DebugRecordingSession.defaultRetentionInterval
            let now = Date(timeIntervalSince1970: 1_766_000_000)

            // Expired session with metadata.json
            let expiredWithMeta = try DebugRecordingSession.begin(
                in: baseDir,
                now: now.addingTimeInterval(-(sevenDays + 60)),
                timeZone: utc
            )
            try expiredWithMeta.saveMetadata(
                DebugRecordingSession.Metadata(
                    timestamp: DebugRecordingSession.formatISOTimestamp(expiredWithMeta.startedAt, timeZone: utc),
                    model: "deepseek-flash",
                    locale: "en_US",
                    dictionary: [],
                    transcribeMs: 100,
                    cleanMs: 200,
                    totalMs: 300,
                    raw: "old raw",
                    cleaned: "old cleaned"
                )
            )

            // Expired collision-suffixed session without metadata.json (falls back to folder name)
            let expiredDate = now.addingTimeInterval(-(sevenDays + 120))
            let expiredNoMeta1 = try DebugRecordingSession.begin(in: baseDir, now: expiredDate, timeZone: utc)
            let expiredNoMeta2 = try DebugRecordingSession.begin(in: baseDir, now: expiredDate, timeZone: utc)

            // Boundary session (exactly 7 days old — kept)
            let boundarySession = try DebugRecordingSession.begin(
                in: baseDir,
                now: now.addingTimeInterval(-sevenDays),
                timeZone: utc
            )

            // Recent session (kept)
            let recentSession = try DebugRecordingSession.begin(
                in: baseDir,
                now: now.addingTimeInterval(-3600),
                timeZone: utc
            )

            // Unrelated directory and file inside Debug/ must not be deleted
            let unrelatedDir = baseDir.appendingPathComponent("saved-investigation", isDirectory: true)
            try FileManager.default.createDirectory(at: unrelatedDir, withIntermediateDirectories: true)
            let unrelatedFile = baseDir.appendingPathComponent("notes.txt")
            try Data("keep".utf8).write(to: unrelatedFile)

            let removedCount = DebugRecordingSession.pruneExpired(in: baseDir, now: now, timeZone: utc)

            #expect(removedCount == 3)
            #expect(!FileManager.default.fileExists(atPath: expiredWithMeta.directoryURL.path))
            #expect(!FileManager.default.fileExists(atPath: expiredNoMeta1.directoryURL.path))
            #expect(!FileManager.default.fileExists(atPath: expiredNoMeta2.directoryURL.path))
            #expect(FileManager.default.fileExists(atPath: boundarySession.directoryURL.path))
            #expect(FileManager.default.fileExists(atPath: recentSession.directoryURL.path))
            #expect(FileManager.default.fileExists(atPath: unrelatedDir.path))
            #expect(FileManager.default.fileExists(atPath: unrelatedFile.path))
        }
    }

    @Test func pruneExpiredReturnsZeroWhenDirectoryMissing() throws {
        try withTempDir { baseDir in
            #expect(DebugRecordingSession.pruneExpired(in: baseDir) == 0)
            #expect(!FileManager.default.fileExists(atPath: baseDir.path))
        }
    }

    @Test func loadsRecentTranscriptionsFromDebugFolders() throws {
        try withTempDir { baseDir in
            let utc = TimeZone(secondsFromGMT: 0)!
            let sevenDays = DebugRecordingSession.defaultRetentionInterval
            let now = Date(timeIntervalSince1970: 1_766_000_000)

            // Expired session (excluded)
            let expired = try DebugRecordingSession.begin(
                in: baseDir,
                now: now.addingTimeInterval(-(sevenDays + 10)),
                timeZone: utc
            )
            try expired.saveCleaned("Expired text")

            // Recent session using metadata.json
            let recentMeta = try DebugRecordingSession.begin(
                in: baseDir,
                now: now.addingTimeInterval(-120),
                timeZone: utc
            )
            try recentMeta.saveMetadata(
                DebugRecordingSession.Metadata(
                    timestamp: DebugRecordingSession.formatISOTimestamp(recentMeta.startedAt, timeZone: utc),
                    model: "deepseek-flash",
                    locale: "en_US",
                    dictionary: [],
                    transcribeMs: 50,
                    cleanMs: 100,
                    totalMs: 150,
                    raw: "uh newer text",
                    cleaned: "Newer text"
                )
            )

            // Recent session with only cleaned.txt (no metadata.json)
            let recentFileOnly = try DebugRecordingSession.begin(
                in: baseDir,
                now: now.addingTimeInterval(-600),
                timeZone: utc
            )
            try recentFileOnly.saveCleaned("Older recent text")

            // Recent failed session (no cleaned text — excluded)
            let recentFailed = try DebugRecordingSession.begin(
                in: baseDir,
                now: now.addingTimeInterval(-30),
                timeZone: utc
            )
            try recentFailed.saveTranscript("raw only")

            let loaded = DebugRecordingSession.loadRecentTranscriptions(in: baseDir, now: now, timeZone: utc)
            #expect(loaded.map(\.text) == ["Newer text", "Older recent text"])
        }
    }
}

@Suite("AppConfig debug mode")
@MainActor
struct AppConfigDebugTests {

    @Test func defaultsToOffAndPointsToSpeakCleanDebugDir() {
        #expect(AppConfig.defaultDebugMode == false)
        #expect(AppConfig.debugDir.lastPathComponent == "Debug")
        #expect(AppConfig.debugDir.deletingLastPathComponent().lastPathComponent == "SpeakClean")
    }
}
