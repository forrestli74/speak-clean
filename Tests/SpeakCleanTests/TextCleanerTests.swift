import Foundation
import Testing
@testable import SpeakCleanCore

@Suite("TextCleaner.instructions")
struct TextCleanerInstructionsTests {

    @Test func emptyDictionaryHasNoPreserveBlock() {
        let s = TextCleaner.instructions(dictionary: [])
        #expect(s.contains("text-transformation tool"))
        #expect(!s.contains("Preserve these spellings"))
    }

    @Test func populatedDictionaryIncludesEachWord() {
        let s = TextCleaner.instructions(dictionary: ["Winawer", "Jiaqi"])
        #expect(s.contains("Preserve these spellings exactly:"))
        #expect(s.contains("- Winawer"))
        #expect(s.contains("- Jiaqi"))
    }

    @Test func instructionsListFillerWords() {
        let s = TextCleaner.instructions(dictionary: [])
        #expect(s.contains("um"))
        #expect(s.contains("you know"))
    }
}

@Suite("TextCleaner.resolveAPIKey")
struct TextCleanerAPIKeyTests {

    private func writingDotEnv(_ contents: String, run body: (URL) throws -> Void) throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("speakclean-env-\(UUID().uuidString)")
        try Data(contents.utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        try body(url)
    }

    @Test func overrideWinsOverEnvironmentAndFile() throws {
        try writingDotEnv("DEEPSEEK_API_KEY=from-file\n") { url in
            let key = TextCleaner.resolveAPIKey(
                override: "  from-override  ",
                environment: ["DEEPSEEK_API_KEY": "from-env"],
                dotEnvURL: url
            )
            #expect(key == "from-override")
        }
    }

    @Test func environmentWinsOverFile() throws {
        try writingDotEnv("DEEPSEEK_API_KEY=from-file\n") { url in
            let key = TextCleaner.resolveAPIKey(
                override: "   ",
                environment: ["DEEPSEEK_API_KEY": "from-env"],
                dotEnvURL: url
            )
            #expect(key == "from-env")
        }
    }

    @Test func parsesDotEnvWithExportAndQuotes() throws {
        let contents = """
            # comment
            OTHER_KEY=ignore
            export DEEPSEEK_API_KEY="sk-from-dotenv"
            """
        try writingDotEnv(contents) { url in
            let key = TextCleaner.resolveAPIKey(
                override: nil,
                environment: [:],
                dotEnvURL: url
            )
            #expect(key == "sk-from-dotenv")
        }
    }

    @Test func parsesSingleQuotedDotEnvValue() throws {
        try writingDotEnv("DEEPSEEK_API_KEY='sk-single'\n") { url in
            let key = TextCleaner.resolveAPIKey(
                override: nil,
                environment: [:],
                dotEnvURL: url
            )
            #expect(key == "sk-single")
        }
    }

    @Test func returnsNilWhenNoSourceHasKey() {
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent("nonexistent-\(UUID().uuidString)")
        let key = TextCleaner.resolveAPIKey(
            override: "",
            environment: [:],
            dotEnvURL: missing
        )
        #expect(key == nil)
    }
}
