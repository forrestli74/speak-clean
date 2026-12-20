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

    @Test func instructionsCoverNaturalAndSpokenPunctuation() {
        let s = TextCleaner.instructions(dictionary: [])
        #expect(s.contains("Add and fix natural punctuation"))
        #expect(s.contains("question marks (\"?\")"))
        #expect(s.contains("commas (\",\")"))
        #expect(s.contains("periods (\".\")"))
        #expect(s.contains("\"new line\""))
        #expect(s.contains("\"unquote\""))
        #expect(s.contains("wrap your reply in quotation marks"))
    }
}

@Suite("Transcriber configuration")
struct TranscriberConfigTests {

    @Test func enablesAutomaticPunctuation() {
        #expect(Transcriber.transcriptionOptions.contains(.punctuation))
    }
}

@Suite("TextCleaner.inlineInstructions")
struct TextCleanerInlineInstructionsTests {

    @Test func includesPreviousResultAndTranscriptBlocks() {
        let s = TextCleaner.inlineInstructions(dictionary: [])
        #expect(s.contains("<previous_result>"))
        #expect(s.contains("</previous_result>"))
        #expect(s.contains("<transcript>"))
        #expect(s.contains("</transcript>"))
    }

    @Test func keywordIsHintNotHardSplit() {
        let s = TextCleaner.inlineInstructions(dictionary: [])
        #expect(s.contains("keyword \"edit\" usually indicates"))
        #expect(s.contains("But not always"))
        #expect(s.contains("edit team"))
        #expect(s.contains("never a hard split"))
    }

    @Test func inputMayBeContentOrEdit() {
        let s = TextCleaner.inlineInstructions(dictionary: [])
        #expect(s.contains("dictation content"))
        #expect(s.contains("edit instruction about <previous_result>"))
        #expect(s.contains("When unsure"))
    }

    @Test func dictionaryIsPreserved() {
        let s = TextCleaner.inlineInstructions(dictionary: ["SpeakClean", "DeepSeek"])
        #expect(s.contains("Preserve these spellings exactly:"))
        #expect(s.contains("- SpeakClean"))
        #expect(s.contains("- DeepSeek"))
    }

    @Test func emptyDictionaryOmitsPreserveBlock() {
        let s = TextCleaner.inlineInstructions(dictionary: [])
        #expect(!s.contains("Preserve these spellings"))
    }

    @Test func emptyTranscriptShortCircuitsWithoutAPIKey() async throws {
        let result = try await TextCleaner.inlineUpdate(
            previousResult: "previous",
            transcript: "   ",
            dictionary: [],
            apiKey: nil
        )
        #expect(result.isEmpty)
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
