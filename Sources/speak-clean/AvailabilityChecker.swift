import Foundation
import AVFoundation
import Speech
import SpeakCleanCore

/// Production availability checker for `AppController`.
///
/// Runs checks in fixed order; the first one that fails short-circuits
/// with a user-facing `reason`:
///
/// 1. DeepSeek API key available (Settings override, `DEEPSEEK_API_KEY` env, or `~/.env`).
/// 2. DeepSeek API reachable, key accepted, and configured model present in `/models`.
/// 3. If `sttProvider == .qwenASRFlash`: DashScope API key present, endpoint URL
///    valid, and DashScope reachable with accepted credentials.
/// 4. If `sttProvider == .qwen3ASRLocal`: local Qwen3-ASR model + `llama-server`
///    installed, and the warm server started successfully.
/// 5. `AVCaptureDevice.requestAccess(for: .audio)` — microphone
///    permission (prompts the user on first run).
/// 6. If `sttProvider == .appleNative`: `DictationTranscriber.supportedLocale(equivalentTo:)`
///    and `AssetInventory.assetInstallationRequest(supporting:)`.
///
/// Returns `.ready` only if all checks pass. Called on launch and from
/// the "Reset" menu action. All settings values are passed in so this
/// function stays off the main actor.
func runAvailabilityChecks(
    cleanupModel: String,
    apiKey: String?,
    sttProvider: STTProvider = .appleNative,
    dashscopeApiKey: String? = nil,
    dashscopeBaseURL: String? = nil
) async -> AppController.State {
    // 1. + 2. DeepSeek credentials + connectivity + model
    switch await deepSeekStatus(model: cleanupModel, apiKey: apiKey) {
    case .ok:
        break
    case .missingKey:
        return .notReady(reason: "DeepSeek API key missing. Add DEEPSEEK_API_KEY to ~/.env or Settings.")
    case .unauthorized:
        return .notReady(reason: "DeepSeek API key rejected. Check DEEPSEEK_API_KEY in ~/.env or Settings.")
    case .unreachable:
        return .notReady(reason: "DeepSeek API unreachable. Check your internet connection.")
    case .missingModel(let available):
        let hint = available.isEmpty ? "" : " Available: \(available.joined(separator: ", "))"
        return .notReady(reason: "DeepSeek model '\(cleanupModel)' not found.\(hint)")
    case .error(let reason):
        return .notReady(reason: "DeepSeek check failed: \(reason)")
    }

    // 3. DashScope credentials + reachability (when Qwen-Audio-3.1-ASR-Flash is selected)
    if sttProvider == .qwenASRFlash {
        switch await dashScopeStatus(apiKey: dashscopeApiKey, baseURL: dashscopeBaseURL) {
        case .ok:
            break
        case .missingKey:
            return .notReady(reason: "DashScope API key missing. Add ~/.dashscope/api_key, DASHSCOPE_API_KEY in ~/.env, or Settings.")
        case .invalidBaseURL(let url):
            return .notReady(reason: "Invalid DashScope endpoint URL: \(url)")
        case .unauthorized:
            return .notReady(reason: "DashScope API key rejected. Check DASHSCOPE_API_KEY or endpoint region in Settings.")
        case .unreachable:
            return .notReady(reason: "DashScope API unreachable. Check your internet connection or endpoint URL.")
        case .error(let reason):
            return .notReady(reason: "DashScope check failed: \(reason)")
        }
    }

    // 4. Local Qwen3-ASR installation + warm server (when selected)
    if sttProvider == .qwen3ASRLocal {
        do {
            try Qwen3LocalASRService.validateInstallation()
            _ = try await Qwen3LocalASRService.shared.prepare()
        } catch {
            return .notReady(reason: error.localizedDescription)
        }
    }

    // 5. Microphone permission
    guard await AVCaptureDevice.requestAccess(for: .audio) else {
        return .notReady(reason: "Microphone permission denied. Grant it in System Settings.")
    }

    // 6. Apple on-device STT locale & assets (only needed for Apple native STT)
    if sttProvider == .appleNative {
        guard let locale = await DictationTranscriber.supportedLocale(equivalentTo: Locale.current) else {
            return .notReady(reason: "Dictation doesn't support your locale (\(Locale.current.identifier)).")
        }

        let transcriber = DictationTranscriber(
            locale: locale,
            contentHints: [],
            transcriptionOptions: Transcriber.transcriptionOptions,
            reportingOptions: [],
            attributeOptions: []
        )
        do {
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                try await request.downloadAndInstall()
            }
        } catch {
            return .notReady(reason: "Could not install dictation assets: \(error.localizedDescription).")
        }
    }

    return .ready
}

// MARK: - DeepSeek probe

/// Outcome of probing DeepSeek's `/models` endpoint.
enum DeepSeekStatus {
    /// API responded, credentials were accepted, and the configured model exists.
    case ok
    /// No API key found in Settings, environment, or `~/.env`.
    case missingKey
    /// API rejected the key (HTTP 401/403).
    case unauthorized
    /// Network-layer error (offline, DNS failure, timeout).
    case unreachable
    /// API responded with models, but the configured model ID wasn't listed.
    case missingModel(available: [String])
    /// API returned an unexpected HTTP status or unparseable body.
    case error(reason: String)
}

/// Hits DeepSeek's `/models` endpoint to verify credentials, reachability,
/// and that the configured model ID is available. Used only by
/// `runAvailabilityChecks`.
func deepSeekStatus(
    model: String,
    apiKey: String?,
    endpoint: URL = TextCleaner.modelsEndpoint
) async -> DeepSeekStatus {
    guard let key = TextCleaner.resolveAPIKey(override: apiKey) else {
        return .missingKey
    }

    var request = URLRequest(url: endpoint)
    request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
    request.timeoutInterval = 10

    let data: Data
    let response: URLResponse
    do {
        (data, response) = try await URLSession.shared.data(for: request)
    } catch {
        return .unreachable
    }

    let statusCode = (response as? HTTPURLResponse)?.statusCode ?? -1
    if statusCode == 401 || statusCode == 403 {
        return .unauthorized
    }
    guard statusCode == 200 else {
        return .error(reason: "HTTP \(statusCode)")
    }

    struct ModelsResponse: Decodable {
        let data: [Entry]
        struct Entry: Decodable { let id: String }
    }
    do {
        let listed = try JSONDecoder().decode(ModelsResponse.self, from: data)
        let ids = listed.data.map(\.id)
        if ids.contains(model) {
            return .ok
        }
        return .missingModel(available: ids)
    } catch {
        return .error(reason: error.localizedDescription)
    }
}

// MARK: - DashScope probe

/// Outcome of probing DashScope's `/models` endpoint for credentials and reachability.
enum DashScopeStatus: Equatable {
    case ok
    case missingKey
    case invalidBaseURL(String)
    case unauthorized
    case unreachable
    case error(reason: String)
}

/// Hits DashScope's `/models` endpoint to verify API key acceptance and reachability.
/// Does not require `qwen-audio-3.1-asr-flash` to appear in `/models`, since DashScope's
/// OpenAI-compatible listing does not always enumerate specialized ASR models.
func dashScopeStatus(
    apiKey: String?,
    baseURL: String?,
    session: URLSession = .shared
) async -> DashScopeStatus {
    guard let key = QwenASRClient.resolveAPIKey(override: apiKey) else {
        return .missingKey
    }

    let resolvedBase = QwenASRClient.resolveBaseURL(override: baseURL)
    guard let endpoint = QwenASRClient.modelsURL(baseURL: resolvedBase),
          let scheme = endpoint.scheme?.lowercased(),
          scheme == "https" || scheme == "http",
          endpoint.host != nil else {
        return .invalidBaseURL(resolvedBase)
    }

    var request = URLRequest(url: endpoint)
    request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
    request.timeoutInterval = 10

    let response: URLResponse
    do {
        (_, response) = try await session.data(for: request)
    } catch {
        return .unreachable
    }

    let statusCode = (response as? HTTPURLResponse)?.statusCode ?? -1
    if statusCode == 401 || statusCode == 403 {
        return .unauthorized
    }
    guard statusCode == 200 else {
        return .error(reason: "HTTP \(statusCode)")
    }
    return .ok
}
