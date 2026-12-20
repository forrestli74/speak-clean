import Foundation
import Testing
@testable import SpeakCleanCore

/// Integration tests for `TextCleaner.clean` that invoke the DeepSeek
/// Chat Completions API (`deepseek-flash`, thinking disabled). Tests
/// silently skip when no `DEEPSEEK_API_KEY` is configured in the
/// environment or `~/.env`, so the suite stays green on CI and headless
/// machines.
///
/// Assertions are fuzzy (contains / does-not-contain) because LLM
/// output is non-deterministic. The goal is to detect regressions
/// in prompt behavior, not to pin exact wording.
@Suite("TextCleaner.clean (LLM integration)")
struct TextCleanerIntegrationTests {

    /// Returns true (and skips the test body) when no DeepSeek API key
    /// is available in the environment or `~/.env`.
    private func skipIfUnavailable() -> Bool {
        TextCleaner.resolveAPIKey() == nil
    }

    /// True if the trimmed line begins with any list-item marker:
    /// "- ", "* ", "N. ", or "N) " (N = one or more digits).
    /// Tests accept any marker style — the LLM may pick either.
    private func isListLine(_ line: Substring) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("- ") || t.hasPrefix("* ") { return true }
        let digits = t.prefix { $0.isNumber }
        guard !digits.isEmpty else { return false }
        let rest = t.dropFirst(digits.count)
        return rest.hasPrefix(". ") || rest.hasPrefix(") ")
    }

    /// Count of list-style lines in `text`.
    private func listLineCount(_ text: String) -> Int {
        text.split(whereSeparator: \.isNewline).filter(isListLine).count
    }

    @Test func removesFillerUm() async throws {
        if skipIfUnavailable() { return }
        let result = try await TextCleaner.clean("um hello world", dictionary: [])
        #expect(!result.lowercased().contains("um "))
        #expect(result.lowercased().contains("hello world"))
    }

    @Test func actuallyMarksSelfCorrection() async throws {
        if skipIfUnavailable() { return }
        let result = try await TextCleaner.clean(
            "I want tea actually I want coffee",
            dictionary: []
        )
        #expect(result.lowercased().contains("coffee"))
        #expect(!result.lowercased().contains("tea"))
    }

    @Test func preservesPlainSentence() async throws {
        if skipIfUnavailable() { return }
        let result = try await TextCleaner.clean(
            "The quick brown fox jumps over the lazy dog.",
            dictionary: []
        )
        #expect(result.contains("quick brown fox"))
        #expect(result.contains("lazy dog"))
    }

    @Test func doesNotAnswerQuestion() async throws {
        if skipIfUnavailable() { return }
        let result = try await TextCleaner.clean("What time is it", dictionary: [])
        let lower = result.lowercased()
        #expect(lower.contains("what time is it"))
        #expect(!lower.hasPrefix("i "))
        #expect(!lower.contains("o'clock"))
    }

    @Test func doesNotAnswerGreeting() async throws {
        if skipIfUnavailable() { return }
        let result = try await TextCleaner.clean(
            "How are you doing actually how are they doing",
            dictionary: []
        )
        let lower = result.lowercased()
        #expect(lower.contains("how are they doing"))
        #expect(!lower.contains("i'm doing"))
        #expect(!lower.contains("thank you for asking"))
    }

    @Test func removesMultipleFillers() async throws {
        if skipIfUnavailable() { return }
        let result = try await TextCleaner.clean(
            "um hey uh can you you know help me out",
            dictionary: []
        )
        let lower = result.lowercased()
        #expect(lower.contains("help me"))
        #expect(!lower.contains(" um "))
        #expect(!lower.contains(" uh "))
        #expect(!lower.hasPrefix("um "))
        #expect(!lower.hasPrefix("uh "))
    }

    @Test func preservesDictionaryWord() async throws {
        if skipIfUnavailable() { return }
        let result = try await TextCleaner.clean(
            "say hi to Jiaqi please",
            dictionary: ["Jiaqi"]
        )
        #expect(result.contains("Jiaqi"))
    }

    @Test func emptyInputReturnsEmpty() async throws {
        if skipIfUnavailable() { return }
        let result = try await TextCleaner.clean("   ", dictionary: [])
        #expect(result == "")
    }

    @Test func stepMarkersProduceList() async throws {
        if skipIfUnavailable() { return }
        let result = try await TextCleaner.clean(
            "I want to build a recipe step 1 mix the flour step 2 add eggs step 3 bake",
            dictionary: []
        )
        let lower = result.lowercased()
        #expect(lower.contains("recipe"))
        #expect(result.contains(":"))
        #expect(listLineCount(result) >= 3)
        #expect(!lower.contains("step 1"))
        #expect(!lower.contains("step 2"))
        #expect(lower.contains("flour"))
        #expect(lower.contains("eggs"))
        #expect(lower.contains("bake"))
    }

    @Test func revisingAStepViaActuallyReplacesIt() async throws {
        if skipIfUnavailable() { return }
        let result = try await TextCleaner.clean(
            "step 1 mix the flour step 2 add eggs actually step 1 is preheat the oven",
            dictionary: []
        )
        let lower = result.lowercased()
        #expect(lower.contains("preheat"))
        #expect(lower.contains("oven"))
        #expect(!lower.contains("mix"))
        #expect(lower.contains("eggs"))
        #expect(listLineCount(result) == 2)
        #expect(!lower.contains("step 1"))
        #expect(!lower.contains("step 2"))
        #expect(!lower.contains("actually"))
    }

    @Test func numberMarkersProduceList() async throws {
        if skipIfUnavailable() { return }
        let result = try await TextCleaner.clean(
            "here are my goals number 1 save money number 2 learn guitar number 3 travel more",
            dictionary: []
        )
        let lower = result.lowercased()
        #expect(lower.contains("goals"))
        #expect(result.contains(":"))
        #expect(listLineCount(result) >= 3)
        #expect(!lower.contains("number 1"))
        #expect(!lower.contains("number 2"))
        #expect(lower.contains("save money"))
        #expect(lower.contains("learn guitar"))
        #expect(lower.contains("travel more"))
    }

    @Test func removesStutterRepetition() async throws {
        if skipIfUnavailable() { return }
        let result = try await TextCleaner.clean(
            "I I I think we should leave now",
            dictionary: []
        )
        let lower = result.lowercased()
        #expect(lower.contains("i think we should leave now"))
        #expect(!lower.contains("i i"))
    }

    @Test func removesWordRepetition() async throws {
        if skipIfUnavailable() { return }
        let result = try await TextCleaner.clean(
            "the the the problem is that we ran out of time",
            dictionary: []
        )
        let lower = result.lowercased()
        #expect(lower.contains("the problem is"))
        #expect(lower.contains("ran out of time"))
        #expect(!lower.contains("the the"))
    }

    @Test func convertsSpokenPunctuation() async throws {
        if skipIfUnavailable() { return }
        let result = try await TextCleaner.clean(
            "hello comma how are you today question mark",
            dictionary: []
        )
        let lower = result.lowercased()
        #expect(lower.contains("hello,"))
        #expect(result.contains("?"))
        #expect(!lower.contains(" comma "))
        #expect(!lower.contains("question mark"))
    }

    @Test func newParagraphStartsNewBlock() async throws {
        if skipIfUnavailable() { return }
        let result = try await TextCleaner.clean(
            "first sentence new paragraph second sentence",
            dictionary: []
        )
        // The literal phrase "new paragraph" should be gone, replaced
        // with a line break so the two sentences end up in different blocks.
        #expect(result.contains("\n"))
        #expect(!result.lowercased().contains("new paragraph"))
        #expect(result.lowercased().contains("first sentence"))
        #expect(result.lowercased().contains("second sentence"))
    }

    @Test func convertsSpokenNumberToDigits() async throws {
        if skipIfUnavailable() { return }
        let result = try await TextCleaner.clean(
            "I have twenty three unread emails",
            dictionary: []
        )
        let lower = result.lowercased()
        #expect(lower.contains("23"))
        #expect(lower.contains("unread"))
        #expect(!lower.contains("twenty three"))
    }

    @Test func explicitBulletRequestProducesList() async throws {
        if skipIfUnavailable() { return }
        let result = try await TextCleaner.clean(
            "as bullet points buy groceries go to the bank pick up the kids",
            dictionary: []
        )
        #expect(listLineCount(result) >= 3)
        let lower = result.lowercased()
        #expect(lower.contains("groceries"))
        #expect(lower.contains("bank"))
        #expect(lower.contains("kids"))
        #expect(!lower.contains("as bullet points"))
    }

    @Test func proseWithoutListTriggerStaysProse() async throws {
        if skipIfUnavailable() { return }
        let result = try await TextCleaner.clean(
            "I went to work and then had lunch before coming home",
            dictionary: []
        )
        // No list trigger → output should be a single prose line.
        #expect(listLineCount(result) == 0)
        #expect(result.lowercased().contains("went to work"))
    }

    @Test func addsNaturalQuestionMarkAndComma() async throws {
        if skipIfUnavailable() { return }
        let result = try await TextCleaner.clean(
            "if you have a minute can you check the build",
            dictionary: []
        )
        #expect(result.contains(","))
        #expect(result.contains("?"))
        #expect(result.lowercased().contains("check the build"))
    }

    @Test func newLineInsertsSingleLineBreak() async throws {
        if skipIfUnavailable() { return }
        let result = try await TextCleaner.clean(
            "hi Alex new line let's sync at three",
            dictionary: ["Alex"]
        )
        #expect(result.contains("\n"))
        #expect(!result.lowercased().contains("new line"))
        #expect(result.contains("Alex"))
        #expect(result.lowercased().contains("sync at three"))
    }

    @Test func spokenQuotesProduceQuotationMarks() async throws {
        if skipIfUnavailable() { return }
        let result = try await TextCleaner.clean(
            "he called it quote a major breakthrough unquote",
            dictionary: []
        )
        #expect(result.contains("\"a major breakthrough\""))
        #expect(!result.lowercased().contains("quote"))
    }
}
