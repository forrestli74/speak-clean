import Foundation

/// A single completed dictation recorded in local transcription history.
public struct TranscriptionEntry: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let timestamp: Date
    public let text: String

    public init(id: UUID = UUID(), timestamp: Date = Date(), text: String) {
        self.id = id
        self.timestamp = timestamp
        self.text = text
    }
}

/// Persistent JSON-backed store for recent final transcriptions with automatic
/// time-based retention (default: 7 days).
///
/// Stored at `~/Library/Application Support/SpeakClean/history.json` in
/// production; tests inject a temporary file URL.
public struct TranscriptionHistoryStore: Sendable {
    /// Entries older than 7 days are automatically pruned.
    public static let defaultRetentionInterval: TimeInterval = 7 * 24 * 60 * 60

    public let fileURL: URL
    public let retentionInterval: TimeInterval

    public init(fileURL: URL, retentionInterval: TimeInterval = defaultRetentionInterval) {
        self.fileURL = fileURL
        self.retentionInterval = retentionInterval
    }

    /// Filter out entries older than `maxAge` relative to `now` and sort
    /// newest-first.
    public static func prune(
        _ entries: [TranscriptionEntry],
        olderThan maxAge: TimeInterval = defaultRetentionInterval,
        now: Date = Date()
    ) -> [TranscriptionEntry] {
        entries
            .filter { now.timeIntervalSince($0.timestamp) <= maxAge }
            .sorted { lhs, rhs in
                if lhs.timestamp != rhs.timestamp {
                    return lhs.timestamp > rhs.timestamp
                }
                return lhs.id.uuidString < rhs.id.uuidString
            }
    }

    /// Load active (non-expired) entries sorted newest-first.
    /// If expired entries were found on disk, rewrites the file so old entries
    /// are removed from disk as well.
    public func load(now: Date = Date()) -> [TranscriptionEntry] {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return []
        }
        guard let data = try? Data(contentsOf: fileURL) else {
            return []
        }
        let decoded: [TranscriptionEntry]
        do {
            decoded = try Self.makeDecoder().decode([TranscriptionEntry].self, from: data)
        } catch {
            print("[history] failed to decode \(fileURL.path): \(error.localizedDescription)")
            return []
        }

        let active = Self.prune(decoded, olderThan: retentionInterval, now: now)
        if active.count != decoded.count {
            try? writeEntries(active)
        }
        return active
    }

    /// Append a completed transcription, prune any expired entries, persist to
    /// disk, and return the resulting newest-first list.
    @discardableResult
    public func append(
        _ text: String,
        timestamp: Date = Date(),
        now: Date? = nil
    ) throws -> [TranscriptionEntry] {
        let referenceNow = now ?? timestamp
        var entries = load(now: referenceNow)
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return entries
        }
        entries.append(TranscriptionEntry(timestamp: timestamp, text: text))
        let pruned = Self.prune(entries, olderThan: retentionInterval, now: referenceNow)
        try writeEntries(pruned)
        return pruned
    }

    /// Prune, sort, and persist a full list of entries (e.g., when migrating
    /// recent entries from existing debug folders on first launch).
    @discardableResult
    public func save(
        _ entries: [TranscriptionEntry],
        now: Date = Date()
    ) throws -> [TranscriptionEntry] {
        let pruned = Self.prune(entries, olderThan: retentionInterval, now: now)
        try writeEntries(pruned)
        return pruned
    }

    private func writeEntries(_ entries: [TranscriptionEntry]) throws {
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let data = try Self.makeEncoder().encode(entries)
        try data.write(to: fileURL, options: .atomic)
    }

    private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            let formatter = ISO8601DateFormatter()
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            try container.encode(formatter.string(from: date))
        }
        return encoder
    }

    private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let string = try container.decode(String.self)

            let fractional = ISO8601DateFormatter()
            fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = fractional.date(from: string) {
                return date
            }

            let standard = ISO8601DateFormatter()
            standard.formatOptions = [.withInternetDateTime]
            if let date = standard.date(from: string) {
                return date
            }

            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Invalid ISO-8601 timestamp: \(string)"
            )
        }
        return decoder
    }
}
