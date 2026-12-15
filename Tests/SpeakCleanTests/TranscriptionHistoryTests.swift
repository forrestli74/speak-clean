import Foundation
import Testing
@testable import SpeakCleanCore
@testable import speak_clean

@Suite("TranscriptionHistoryStore")
struct TranscriptionHistoryStoreTests {

    private func withTempDir(_ body: (URL) throws -> Void) throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("speakclean-history-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try body(dir)
    }

    @Test func appendsAndReturnsNewestFirst() throws {
        try withTempDir { dir in
            let url = dir.appendingPathComponent("history.json")
            let store = TranscriptionHistoryStore(fileURL: url)
            let t1 = Date(timeIntervalSince1970: 1_765_700_000.100)
            let t2 = Date(timeIntervalSince1970: 1_765_700_000.500)
            let t3 = Date(timeIntervalSince1970: 1_765_703_600.000)

            try store.append("First note", timestamp: t1, now: t3)
            try store.append("Second note", timestamp: t2, now: t3)
            let entries = try store.append("Third note", timestamp: t3, now: t3)

            #expect(entries.map(\.text) == ["Third note", "Second note", "First note"])
            #expect(store.load(now: t3).map(\.text) == ["Third note", "Second note", "First note"])
        }
    }

    @Test func prunesEntriesStrictlyOlderThanSevenDays() throws {
        try withTempDir { dir in
            let url = dir.appendingPathComponent("history.json")
            let store = TranscriptionHistoryStore(fileURL: url)
            let sevenDays = TranscriptionHistoryStore.defaultRetentionInterval
            let now = Date(timeIntervalSince1970: 1_766_000_000)

            let expired = TranscriptionEntry(
                timestamp: now.addingTimeInterval(-(sevenDays + 1)),
                text: "Too old"
            )
            let exactBoundary = TranscriptionEntry(
                timestamp: now.addingTimeInterval(-sevenDays),
                text: "Exactly seven days"
            )
            let recent = TranscriptionEntry(
                timestamp: now.addingTimeInterval(-3600),
                text: "Recent"
            )

            // Persist all three as of an earlier clock so the oldest is valid when saved.
            try store.save([expired, exactBoundary, recent], now: expired.timestamp)
            #expect(store.load(now: expired.timestamp).count == 3)

            // Loading at `now` prunes the expired entry and rewrites the file on disk.
            let loaded = store.load(now: now)
            #expect(loaded.map(\.text) == ["Recent", "Exactly seven days"])

            // Verify disk was actually rewritten without the expired entry.
            let rawText = try String(contentsOf: url, encoding: .utf8)
            #expect(!rawText.contains("Too old"))
            #expect(rawText.contains("Exactly seven days"))
            #expect(rawText.contains("Recent"))
        }
    }

    @Test func ignoresEmptyOrWhitespaceOnlyTranscriptions() throws {
        try withTempDir { dir in
            let url = dir.appendingPathComponent("history.json")
            let store = TranscriptionHistoryStore(fileURL: url)
            let now = Date(timeIntervalSince1970: 1_766_000_000)

            let afterEmpty = try store.append("   \n\t ", timestamp: now, now: now)
            #expect(afterEmpty.isEmpty)
            #expect(!FileManager.default.fileExists(atPath: url.path))

            let afterValid = try store.append("Keep this", timestamp: now, now: now)
            #expect(afterValid.map(\.text) == ["Keep this"])
        }
    }

    @Test func missingOrCorruptFileReturnsEmpty() throws {
        try withTempDir { dir in
            let missingURL = dir.appendingPathComponent("missing.json")
            #expect(TranscriptionHistoryStore(fileURL: missingURL).load().isEmpty)

            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let corruptURL = dir.appendingPathComponent("corrupt.json")
            try Data("{ not valid json".utf8).write(to: corruptURL)
            #expect(TranscriptionHistoryStore(fileURL: corruptURL).load().isEmpty)
        }
    }

    @Test @MainActor func appConfigHistoryURLPointsToSpeakCleanHistoryJson() {
        #expect(AppConfig.historyURL.lastPathComponent == "history.json")
        #expect(AppConfig.historyURL.deletingLastPathComponent().lastPathComponent == "SpeakClean")
    }
}
