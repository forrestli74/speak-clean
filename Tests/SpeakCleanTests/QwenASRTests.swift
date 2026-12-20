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

    @Test func modelsURLHandlesTrailingSlashesAndFullPaths() {
        #expect(
            QwenASRClient.modelsURL(baseURL: "https://dashscope-intl.aliyuncs.com/compatible-mode/v1/")?.absoluteString
                == "https://dashscope-intl.aliyuncs.com/compatible-mode/v1/models"
        )
        #expect(
            QwenASRClient.modelsURL(baseURL: "https://dashscope-intl.aliyuncs.com/compatible-mode/v1/chat/completions")?.absoluteString
                == "https://dashscope-intl.aliyuncs.com/compatible-mode/v1/models"
        )
    }

    @Test func streamingWebSocketURLMapsRegionsAndCustomEndpoints() {
        #expect(
            QwenASRClient.streamingWebSocketURL(baseURL: QwenASRClient.defaultBaseURL + "/")?.absoluteString
                == "wss://dashscope.aliyuncs.com/api-ws/v1/inference"
        )
        #expect(
            QwenASRClient.streamingWebSocketURL(baseURL: DashScopeEndpointPreset.internationalBaseURL)?.absoluteString
                == "wss://dashscope-intl.aliyuncs.com/api-ws/v1/inference"
        )
        #expect(
            QwenASRClient.streamingWebSocketURL(baseURL: "https://ws.cn-beijing.maas.aliyuncs.com/compatible-mode/v1")?.absoluteString
                == "wss://ws.cn-beijing.maas.aliyuncs.com/api-ws/v1/inference"
        )
        #expect(
            QwenASRClient.streamingWebSocketURL(baseURL: "wss://dashscope.aliyuncs.com/api-ws/v1/inference")?.absoluteString
                == "wss://dashscope.aliyuncs.com/api-ws/v1/inference"
        )
        #expect(QwenASRClient.streamingWebSocketURL(baseURL: "not a url") == nil)
    }

    @Test func presetDetectionMapsChinaInternationalAndCustom() {
        #expect(DashScopeEndpointPreset.from(baseURL: "") == .china)
        #expect(DashScopeEndpointPreset.from(baseURL: DashScopeEndpointPreset.chinaBaseURL + "/") == .china)
        #expect(DashScopeEndpointPreset.from(baseURL: DashScopeEndpointPreset.internationalBaseURL) == .international)
        #expect(DashScopeEndpointPreset.from(baseURL: "https://ws.cn-beijing.maas.aliyuncs.com/compatible-mode/v1") == .custom)
    }

    @Test func runTaskRequestEncodesStreamingParametersAndHotwords() throws {
        let data = try QwenASRClient.buildRunTaskRequest(
            taskID: "task-123",
            dictionary: ["Jiaqi", "  SpeakClean  ", ""]
        )
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])

        let header = try #require(json["header"] as? [String: Any])
        #expect(header["action"] as? String == "run-task")
        #expect(header["task_id"] as? String == "task-123")
        #expect(header["streaming"] as? String == "duplex")

        let payload = try #require(json["payload"] as? [String: Any])
        #expect(payload["task_group"] as? String == "audio")
        #expect(payload["task"] as? String == "asr")
        #expect(payload["function"] as? String == "recognition")
        #expect(payload["model"] as? String == "qwen-audio-3.1-asr-flash-streaming")

        let params = try #require(payload["parameters"] as? [String: Any])
        #expect(params["format"] as? String == "pcm")
        #expect(params["sample_rate"] as? Int == 16_000)
        #expect(params["vad_model"] as? String == "near_meeting_16k")
        #expect(params["max_sentence_silence"] as? Int == 500)
        let vocabulary = try #require(params["vocabulary"] as? [String: Int])
        #expect(vocabulary == ["Jiaqi": 5, "SpeakClean": 5])
    }

    @Test func runTaskRequestOmitsVocabularyWhenDictionaryIsEmpty() throws {
        let data = try QwenASRClient.buildRunTaskRequest(taskID: "task-123", dictionary: [])
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let payload = try #require(json["payload"] as? [String: Any])
        let params = try #require(payload["parameters"] as? [String: Any])
        #expect(params["vocabulary"] == nil)
        #expect(params["max_sentence_silence"] as? Int == 500)
    }

    @Test func finishTaskRequestEncodesActionAndTaskID() throws {
        let data = try QwenASRClient.buildFinishTaskRequest(taskID: "task-123")
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let header = try #require(json["header"] as? [String: Any])
        #expect(header["action"] as? String == "finish-task")
        #expect(header["task_id"] as? String == "task-123")
        #expect(header["streaming"] as? String == "duplex")
    }

    @Test func serverEventDecodingExtractsFinalSentenceAndErrors() throws {
        let finalJSON = Data("""
        {"header":{"event":"result-generated"},"payload":{"output":{"sentence":{"sentence_id":2,"text":"Hello world. ","sentence_end":true,"heartbeat":false}}}}
        """.utf8)
        let event = try JSONDecoder().decode(QwenASRServerEvent.self, from: finalJSON)
        #expect(event.header?.event == "result-generated")
        let sentence = event.payload?.output?.sentence
        #expect(sentence?.sentenceID == 2)
        #expect(sentence?.text == "Hello world. ")
        #expect(sentence?.sentenceEnd == true)
        #expect(sentence?.heartbeat == false)

        let failedJSON = Data("""
        {"header":{"event":"task-failed","error_code":"InvalidParameter","error_message":"bad model"},"payload":{}}
        """.utf8)
        let failed = try JSONDecoder().decode(QwenASRServerEvent.self, from: failedJSON)
        #expect(failed.header?.event == "task-failed")
        #expect(failed.errorDescription == "bad model")
    }

    @Test func accumulatorJoinsFinalSentencesInIDOrder() async {
        let accumulator = QwenASRTranscriptAccumulator()
        await accumulator.record(sentenceID: 2, text: "world.")
        await accumulator.record(sentenceID: 1, text: "Hello ")
        await accumulator.record(sentenceID: 1, text: "Hello ")
        let text = await accumulator.transcript()
        #expect(text == "Hello world.")
    }

    @Test func accumulatorSnapshotTracksPartialUntilFinal() async {
        let accumulator = QwenASRTranscriptAccumulator()
        await accumulator.record(sentenceID: 1, text: "Hello ")
        await accumulator.recordPartial(sentenceID: 2, text: "wor")

        let before = await accumulator.snapshot()
        #expect(before.committed == "Hello")
        #expect(before.volatile == "wor")

        await accumulator.recordPartial(sentenceID: 2, text: "world")
        let mid = await accumulator.snapshot()
        #expect(mid.committed == "Hello")
        #expect(mid.volatile == "world")

        await accumulator.record(sentenceID: 2, text: "world.")
        let after = await accumulator.snapshot()
        #expect(after.committed == "Hello world.")
        #expect(after.volatile == "")
        #expect(after.partial == "Hello world.")
    }
}

@Suite("AppConfig STT provider")
struct AppConfigSTTProviderTests {

    @Test @MainActor func defaultsToAppleNative() {
        #expect(AppConfig.defaultSTTProvider == .appleNative)
        #expect(STTProvider.qwenASRFlash.rawValue == "qwen-audio-3.1-asr-flash")
        #expect(STTProvider.qwenASRFlash.displayName == "Qwen-Audio-3.1-ASR-Flash")
        #expect(STTProvider.qwen3ASRLocal.rawValue == "qwen3-asr-1.7b-local")
        #expect(STTProvider.qwen3ASRLocal.displayName == "Qwen3-ASR 1.7B (Local)")
        #expect(STTProvider.allCases == [.appleNative, .qwenASRFlash, .qwen3ASRLocal])
    }
}
