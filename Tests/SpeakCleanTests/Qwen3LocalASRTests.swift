import Foundation
import Testing
@testable import SpeakCleanCore

@Suite("Qwen3LocalASR")
struct Qwen3LocalASRTests {

    @Test func configurationResolvesModelDirectoryAndServer() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("speakclean-local-asr-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let model = root.appendingPathComponent(Qwen3LocalASRConfiguration.modelFileName)
        let mmproj = root.appendingPathComponent(Qwen3LocalASRConfiguration.mmprojFileName)
        let server = root.appendingPathComponent("llama-server")
        try Data([0x00]).write(to: model)
        try Data([0x00]).write(to: mmproj)
        try Data([0x00]).write(to: server)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: server.path)

        let installation = try Qwen3LocalASRConfiguration.resolve(environment: [
            "QWEN3_ASR_DIR": root.path,
            "QWEN3_ASR_SERVER": server.path,
        ])
        #expect(installation.modelDirectory.path == root.path)
        #expect(installation.model.path == model.path)
        #expect(installation.mmproj.path == mmproj.path)
        #expect(installation.executable.path == server.path)
    }

    @Test func configurationThrowsMissingModelForEmptyDirectory() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("speakclean-local-asr-empty-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        #expect(throws: Qwen3LocalASRError.self) {
            _ = try Qwen3LocalASRConfiguration.resolve(environment: [
                "QWEN3_ASR_DIR": root.path,
                "QWEN3_ASR_SERVER": "/nonexistent/llama-server",
            ])
        }
    }

    @Test func serverExecutableLookupFallsBackToHomebrewPaths() {
        let resolved = Qwen3LocalASRConfiguration.resolveServerExecutable(
            environment: ["PATH": "/nonexistent"],
            fileExists: { $0 == "/opt/homebrew/bin/llama-server" }
        )
        #expect(resolved?.path == "/opt/homebrew/bin/llama-server")

        let fromPath = Qwen3LocalASRConfiguration.resolveServerExecutable(
            environment: ["PATH": "/tmp/fake-bin:/usr/bin"],
            fileExists: { $0 == "/tmp/fake-bin/llama-server" }
        )
        #expect(fromPath?.path == "/tmp/fake-bin/llama-server")
    }

    @Test func requestBodyEncodesBase64WavAudioPart() throws {
        let wavBytes = Data([0x52, 0x49, 0x46, 0x46])
        let body = try Qwen3LocalASRClient.buildRequestBody(wavData: wavBytes)
        let json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(json["model"] as? String == "qwen3-asr")
        #expect(json["max_tokens"] as? Int == 1024)
        #expect(json["temperature"] as? Int == 0)

        let messages = try #require(json["messages"] as? [[String: Any]])
        #expect(messages.count == 1)
        let content = try #require(messages[0]["content"] as? [[String: Any]])
        #expect(content[0]["type"] as? String == "input_audio")
        let inputAudio = try #require(content[0]["input_audio"] as? [String: Any])
        #expect(inputAudio["data"] as? String == "data:audio/wav;base64,\(wavBytes.base64EncodedString())")
    }

    @Test func responseParsingStripsASRTagAndWhitespace() throws {
        #expect(Qwen3LocalASRClient.normalizeTranscript("<asr_text> Hello there. \n") == "Hello there.")
        #expect(Qwen3LocalASRClient.normalizeTranscript("Hi.<|im_end|>") == "Hi.")

        let response = Data("""
        {"choices":[{"message":{"role":"assistant","content":"<asr_text>Hello local."}}]}
        """.utf8)
        #expect(try Qwen3LocalASRClient.parseResponse(response) == "Hello local.")

        let error = Data("""
        {"error":{"message":"model failed to load"}}
        """.utf8)
        #expect(throws: Qwen3LocalASRError.self) {
            _ = try Qwen3LocalASRClient.parseResponse(error)
        }
    }
}
