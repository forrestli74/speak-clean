import Foundation
import Testing
@testable import SpeakCleanCore
@testable import speak_clean

@Suite("QwenASRClient")
struct QwenASRClientTests {

    private func writingDotEnv(_ contents: String, run body: (URL) throws -> Void) throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("speakclean-dashscope-env-\(UUID().uuidString)")
        try Data(contents.utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        try body(url)
    }

    @Test func apiKeyResolutionPriority() throws {
        let keyFileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("speakclean-dashscope-keyfile-\(UUID().uuidString)")
        try Data("  sk-from-keyfile \n".utf8).write(to: keyFileURL)
        defer { try? FileManager.default.removeItem(at: keyFileURL) }

        let missingKeyFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("nonexistent-keyfile-\(UUID().uuidString)")

        try writingDotEnv("DASHSCOPE_API_KEY=from-dotenv\n") { dotEnvURL in
            let fromOverride = QwenASRClient.resolveAPIKey(
                override: "  from-override  ",
                environment: ["DASHSCOPE_API_KEY": "from-env"],
                apiKeyFileURL: keyFileURL,
                dotEnvURL: dotEnvURL
            )
            #expect(fromOverride == "from-override")

            let fromEnv = QwenASRClient.resolveAPIKey(
                override: "   ",
                environment: ["DASHSCOPE_API_KEY": "from-env"],
                apiKeyFileURL: keyFileURL,
                dotEnvURL: dotEnvURL
            )
            #expect(fromEnv == "from-env")

            let fromKeyFile = QwenASRClient.resolveAPIKey(
                override: nil,
                environment: [:],
                apiKeyFileURL: keyFileURL,
                dotEnvURL: dotEnvURL
            )
            #expect(fromKeyFile == "sk-from-keyfile")

            let fromDotEnv = QwenASRClient.resolveAPIKey(
                override: nil,
                environment: [:],
                apiKeyFileURL: missingKeyFile,
                dotEnvURL: dotEnvURL
            )
            #expect(fromDotEnv == "from-dotenv")
        }
    }

    @Test func baseURLResolutionAndNormalization() throws {
        try writingDotEnv("DASHSCOPE_BASE_URL=\"https://dashscope-intl.aliyuncs.com/compatible-mode/v1/\"\n") { url in
            let fromOverride = QwenASRClient.resolveBaseURL(
                override: "https://custom.example.com/v1///",
                environment: ["DASHSCOPE_BASE_URL": "https://env.example.com/v1"],
                dotEnvURL: url
            )
            #expect(fromOverride == "https://custom.example.com/v1")

            let fromEnv = QwenASRClient.resolveBaseURL(
                override: "",
                environment: ["DASHSCOPE_BASE_URL": "https://env.example.com/v1/"],
                dotEnvURL: url
            )
            #expect(fromEnv == "https://env.example.com/v1")

            let fromFile = QwenASRClient.resolveBaseURL(
                override: nil,
                environment: [:],
                dotEnvURL: url
            )
            #expect(fromFile == DashScopeEndpointPreset.internationalBaseURL)
        }

        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent("nonexistent-\(UUID().uuidString)")
        let fallback = QwenASRClient.resolveBaseURL(
            override: nil,
            environment: [:],
            dotEnvURL: missing
        )
        #expect(fallback == QwenASRClient.defaultBaseURL)
    }

    @Test func endpointURLBuildersHandleTrailingSlashesAndFullPaths() {
        #expect(
            QwenASRClient.chatCompletionsURL(baseURL: "https://dashscope.aliyuncs.com/compatible-mode/v1/")?.absoluteString
                == "https://dashscope.aliyuncs.com/compatible-mode/v1/chat/completions"
        )
        #expect(
            QwenASRClient.chatCompletionsURL(baseURL: "https://dashscope.aliyuncs.com/compatible-mode/v1/chat/completions")?.absoluteString
                == "https://dashscope.aliyuncs.com/compatible-mode/v1/chat/completions"
        )
        #expect(
            QwenASRClient.modelsURL(baseURL: "https://dashscope-intl.aliyuncs.com/compatible-mode/v1/")?.absoluteString
                == "https://dashscope-intl.aliyuncs.com/compatible-mode/v1/models"
        )
        #expect(
            QwenASRClient.modelsURL(baseURL: "https://dashscope-intl.aliyuncs.com/compatible-mode/v1/chat/completions")?.absoluteString
                == "https://dashscope-intl.aliyuncs.com/compatible-mode/v1/models"
        )
    }

    @Test func presetDetectionMapsChinaInternationalAndCustom() {
        #expect(DashScopeEndpointPreset.from(baseURL: "") == .china)
        #expect(DashScopeEndpointPreset.from(baseURL: DashScopeEndpointPreset.chinaBaseURL + "/") == .china)
        #expect(DashScopeEndpointPreset.from(baseURL: DashScopeEndpointPreset.internationalBaseURL) == .international)
        #expect(DashScopeEndpointPreset.from(baseURL: "https://ws.cn-beijing.maas.aliyuncs.com/compatible-mode/v1") == .custom)
    }

    @Test func requestBodyEncodesBase64WavAndDictionaryContext() throws {
        let wavBytes = Data([0x52, 0x49, 0x46, 0x46]) // "RIFF"
        let bodyData = try QwenASRClient.buildRequestBody(
            wavData: wavBytes,
            dictionary: ["Jiaqi", "  SpeakClean  ", ""],
            model: QwenASRClient.defaultModel
        )
        let json = try #require(try JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
        #expect(json["model"] as? String == "qwen-audio-3.1-asr-flash")
        #expect(json["stream"] as? Bool == false)

        let asrOptions = try #require(json["asr_options"] as? [String: Any])
        #expect(asrOptions["enable_itn"] as? Bool == true)

        let messages = try #require(json["messages"] as? [[String: Any]])
        #expect(messages.count == 2)
        #expect(messages[0]["role"] as? String == "system")
        #expect(messages[0]["content"] as? String == "Jiaqi, SpeakClean")

        #expect(messages[1]["role"] as? String == "user")
        let content = try #require(messages[1]["content"] as? [[String: Any]])
        #expect(content.count == 1)
        #expect(content[0]["type"] as? String == "input_audio")
        let inputAudio = try #require(content[0]["input_audio"] as? [String: Any])
        #expect(inputAudio["data"] as? String == "data:audio/wav;base64,\(wavBytes.base64EncodedString())")
    }

    @Test func requestBodyOmitsSystemMessageWhenDictionaryIsEmpty() throws {
        let bodyData = try QwenASRClient.buildRequestBody(
            wavData: Data([0x01, 0x02]),
            dictionary: []
        )
        let json = try #require(try JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
        let messages = try #require(json["messages"] as? [[String: Any]])
        #expect(messages.count == 1)
        #expect(messages[0]["role"] as? String == "user")
    }
}

@Suite("AppConfig STT provider")
struct AppConfigSTTProviderTests {

    @Test @MainActor func defaultsToAppleNative() {
        #expect(AppConfig.defaultSTTProvider == .appleNative)
        #expect(STTProvider.qwenASRFlash.rawValue == "qwen-audio-3.1-asr-flash")
        #expect(STTProvider.qwenASRFlash.displayName == "Qwen-Audio-3.1-ASR-Flash")
    }
}
