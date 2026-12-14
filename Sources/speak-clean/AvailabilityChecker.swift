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
/// 3. `AVCaptureDevice.requestAccess(for: .audio)` — microphone
///    permission (prompts the user on first run).
/// 4. `DictationTranscriber.supportedLocale(equivalentTo:)` — whether
///    the user's system locale has dictation assets available.
/// 5. `AssetInventory.assetInstallationRequest(supporting:)` — if the
///    STT assets aren't installed, download them (this can block on
///    the first run on a fresh OS install).
///
/// Returns `.ready` only if all checks pass. Called on launch and from
/// the "Reset" menu action. `cleanupModel` and `apiKey` are passed in so
/// this function stays off the main actor.
func runAvailabilityChecks(cleanupModel: String, apiKey: String?) async -> AppController.State {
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

    // 3. Microphone permission
    guard await AVCaptureDevice.requestAccess(for: .audio) else {
        return .notReady(reason: "Microphone permission denied. Grant it in System Settings.")
    }

    // 4. Locale support
    guard let locale = await DictationTranscriber.supportedLocale(equivalentTo: Locale.current) else {
        return .notReady(reason: "Dictation doesn't support your locale (\(Locale.current.identifier)).")
    }

    // 5. STT assets
    let transcriber = DictationTranscriber(
        locale: locale,
        contentHints: [],
        transcriptionOptions: [],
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
