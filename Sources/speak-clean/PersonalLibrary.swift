import AppKit
import SpeakCleanCore

/// App-wide user configuration, split across two backing stores:
/// UserDefaults for simple preferences (shortcut, DeepSeek model, optional
/// API key override) and a plain text file in `Application Support` for
/// the custom dictionary. Caseless enum so everything is module-scoped; no
/// instances.
@MainActor
enum AppConfig {
    /// UserDefaults suite name; also doubles as the plist domain
    /// when editing preferences via `defaults write`.
    static let suiteName = "local.speakclean"

    /// Registered default for the global recording shortcut.
    /// Source of truth for both `defaults.register(...)` and the
    /// "Reset to Defaults" button in the Settings view.
    static let defaultShortcut = "option+space"

    /// Registered default for the DeepSeek cleanup model ID.
    static let defaultCleanupModel = TextCleaner.defaultModel

    /// Registered default for debug mode (off unless explicitly enabled).
    static let defaultDebugMode = false

    /// Registered default for the inline-edit preview pipeline. `true` enables
    /// pause-triggered previews during recording; `false` keeps one-shot
    /// cleanup with the original prompt (new HUD still shows raw partial text).
    static let defaultInlineEditEnabled = true

    /// Registered default for the single VAD silence length that ends a speech
    /// run and triggers a preview refresh.
    static let defaultPreviewPauseSeconds = 0.3

    /// Registered default for the speech-to-text backend.
    static let defaultSTTProvider: STTProvider = .appleNative

    /// Registered default for the DashScope OpenAI-compatible base URL.
    static let defaultDashScopeBaseURL = QwenASRClient.defaultBaseURL

    /// UserDefaults key for the DeepSeek model ID. Intentionally distinct
    /// from the legacy Ollama `"cleanupModel"` key so existing plists with
    /// `"gemma4:e2b"` don't break on upgrade.
    private static let modelKey = "deepseekModel"

    /// UserDefaults key for an optional DeepSeek API key override.
    /// When empty, `TextCleaner.resolveAPIKey` falls back to
    /// `DEEPSEEK_API_KEY` in the process environment or `~/.env`.
    private static let apiKeyKey = "deepseekApiKey"

    /// UserDefaults key for the selected speech-to-text provider (`STTProvider.rawValue`).
    private static let sttProviderKey = "sttProvider"

    /// UserDefaults key for an optional DashScope API key override.
    /// When empty, `QwenASRClient.resolveAPIKey` falls back to
    /// `DASHSCOPE_API_KEY` in the process environment or `~/.env`.
    private static let dashscopeApiKeyKey = "dashscopeApiKey"

    /// UserDefaults key for an optional DashScope base URL override.
    /// When empty, `QwenASRClient.resolveBaseURL` falls back to
    /// `DASHSCOPE_BASE_URL` in the environment / `~/.env`, then `defaultDashScopeBaseURL`.
    private static let dashscopeBaseURLKey = "dashscopeBaseURL"

    /// UserDefaults key for the ordered list of configured shortcuts.
    /// When unset, `shortcuts` falls back to parsing the legacy `"shortcut"` key.
    private static let shortcutsKey = "shortcuts"

    /// UserDefaults key for debug mode. When enabled, every recording saves
    /// audio, raw transcript, cleaned text, and metadata under `debugDir`.
    private static let debugModeKey = "debugMode"

    /// UserDefaults key toggling the inline-edit pause-preview pipeline.
    private static let inlineEditEnabledKey = "inlineEditEnabled"

    /// UserDefaults key for the configurable VAD pause threshold (seconds).
    private static let previewPauseSecondsKey = "previewPauseSeconds"

    /// The configured UserDefaults with registered defaults for any
    /// missing keys. Force-unwrapped because `suiteName` is a valid
    /// non-nil identifier.
    private static let defaults: UserDefaults = {
        let d = UserDefaults(suiteName: suiteName)!
        d.register(defaults: [
            "shortcut": defaultShortcut,
            modelKey: defaultCleanupModel,
            apiKeyKey: "",
            sttProviderKey: defaultSTTProvider.rawValue,
            dashscopeApiKeyKey: "",
            dashscopeBaseURLKey: "",
            debugModeKey: defaultDebugMode,
            inlineEditEnabledKey: defaultInlineEditEnabled,
            previewPauseSecondsKey: defaultPreviewPauseSeconds,
        ])
        return d
    }()

    /// `~/Library/Application Support/SpeakClean/` — created lazily by
    /// `openDictionary()` or `openDebugFolder()` on first use. Holds the
    /// dictionary file and debug recordings folder.
    private static let appSupportDir: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return base.appendingPathComponent("SpeakClean")
    }()

    /// Absolute path to the user's custom-dictionary text file.
    /// Read at the start of every recording via `loadDictionary()`.
    static let dictionaryURL: URL = appSupportDir.appendingPathComponent("dictionary.txt")

    /// `~/Library/Application Support/SpeakClean/Debug/` — parent directory
    /// for per-recording debug artifact folders when `debugMode` is enabled.
    static let debugDir: URL = appSupportDir.appendingPathComponent("Debug", isDirectory: true)

    /// `~/Library/Application Support/SpeakClean/history.json` — persisted
    /// transcription history for the past 7 days.
    static let historyURL: URL = appSupportDir.appendingPathComponent("history.json")

    // MARK: - Preferences

    /// Primary global keyboard shortcut string, e.g. `"option+space"` or `"fn"`.
    /// Kept in sync with `shortcuts.first` so `defaults write local.speakclean shortcut ...`
    /// remains compatible.
    static var shortcut: String {
        get { defaults.string(forKey: "shortcut")! }
        set {
            defaults.set(newValue, forKey: "shortcut")
            if let parsed = Shortcut.parse(newValue) {
                var list = shortcuts
                if list.isEmpty {
                    list = [parsed]
                } else {
                    list[0] = parsed
                }
                defaults.set(list.map(\.storageString), forKey: shortcutsKey)
            }
        }
    }

    /// All configured global shortcuts (one or more). Stored under `"shortcuts"`
    /// in UserDefaults; falls back to the legacy `"shortcut"` key if `"shortcuts"`
    /// has not been written yet (or if `"shortcut"` was edited externally).
    static var shortcuts: [Shortcut] {
        get {
            if let stored = defaults.stringArray(forKey: shortcutsKey), !stored.isEmpty {
                let parsed = stored.compactMap { Shortcut.parse($0) }
                if !parsed.isEmpty { return parsed }
            }
            if let legacy = Shortcut.parse(shortcut) {
                return [legacy]
            }
            return [.default]
        }
        set {
            let valid = newValue.isEmpty ? [.default] : newValue
            defaults.set(valid.map(\.storageString), forKey: shortcutsKey)
            defaults.set(valid[0].storageString, forKey: "shortcut")
        }
    }

    /// Reset shortcuts back to the single registered default (`option+space`).
    static func resetShortcuts() {
        defaults.removeObject(forKey: shortcutsKey)
        defaults.set(defaultShortcut, forKey: "shortcut")
    }

    /// DeepSeek model ID used for transcript cleanup, e.g. `"deepseek-flash"`.
    /// Change from Settings or with `defaults write local.speakclean deepseekModel "deepseek-flash"`.
    /// The app re-checks availability on launch and from the Reset menu item.
    static var cleanupModel: String {
        get { defaults.string(forKey: modelKey)! }
        set { defaults.set(newValue, forKey: modelKey) }
    }

    /// Optional DeepSeek API key override stored in UserDefaults.
    /// Leave empty to use `DEEPSEEK_API_KEY` from the environment or `~/.env`.
    static var apiKey: String {
        get { defaults.string(forKey: apiKeyKey) ?? "" }
        set { defaults.set(newValue, forKey: apiKeyKey) }
    }

    /// Effective DeepSeek API key (Settings override → env → `~/.env`).
    static var resolvedAPIKey: String? {
        TextCleaner.resolveAPIKey(override: apiKey)
    }

    /// Speech-to-text backend (`apple-native`, `qwen-audio-3.1-asr-flash`, or
    /// `qwen3-asr-1.7b-local`).
    static var sttProvider: STTProvider {
        get {
            guard let raw = defaults.string(forKey: sttProviderKey),
                  let parsed = STTProvider(rawValue: raw) else {
                return defaultSTTProvider
            }
            return parsed
        }
        set {
            defaults.set(newValue.rawValue, forKey: sttProviderKey)
        }
    }

    /// Optional DashScope API key override stored in UserDefaults.
    /// Leave empty to use `DASHSCOPE_API_KEY`, `~/.dashscope/api_key`, or `~/.env`.
    static var dashscopeApiKey: String {
        get { defaults.string(forKey: dashscopeApiKeyKey) ?? "" }
        set { defaults.set(newValue, forKey: dashscopeApiKeyKey) }
    }

    /// Optional DashScope OpenAI-compatible base URL override stored in UserDefaults.
    /// Leave empty to use `DASHSCOPE_BASE_URL` from the environment / `~/.env`,
    /// or the default China (Beijing) endpoint.
    static var dashscopeBaseURL: String {
        get { defaults.string(forKey: dashscopeBaseURLKey) ?? "" }
        set { defaults.set(newValue, forKey: dashscopeBaseURLKey) }
    }

    /// Effective DashScope base URL (Settings override → env → `~/.env` → default).
    static var resolvedDashScopeBaseURL: String {
        QwenASRClient.resolveBaseURL(override: dashscopeBaseURL)
    }

    /// Whether debug mode is enabled. Change from Settings or with
    /// `defaults write local.speakclean debugMode -bool true`.
    static var debugMode: Bool {
        get { defaults.bool(forKey: debugModeKey) }
        set { defaults.set(newValue, forKey: debugModeKey) }
    }

    /// Whether pause-triggered inline-edit previews are active. Read at the
    /// start of each recording, so toggling in Settings applies next time.
    static var inlineEditEnabled: Bool {
        get { defaults.bool(forKey: inlineEditEnabledKey) }
        set { defaults.set(newValue, forKey: inlineEditEnabledKey) }
    }

    /// Seconds of silence before VAD ends a speech run and requests a preview
    /// update. Clamped to the Settings slider range `0.3...3.0`.
    static var previewPauseSeconds: Double {
        get { defaults.double(forKey: previewPauseSecondsKey) }
        set { defaults.set(clampPreviewPause(newValue), forKey: previewPauseSecondsKey) }
    }

    /// Clamp helper shared by Settings and tests.
    static func clampPreviewPause(_ value: Double) -> Double {
        min(max(value, 0.3), 3.0)
    }

    /// Parse an arbitrary shortcut string like `"cmd+shift+d"`, `"fn"`,
    /// `"fn+left_option"`, or `"mouse4"` into a `Shortcut`.
    static func parse(_ s: String) -> Shortcut? {
        Shortcut.parse(s)
    }

    /// Parse `shortcut` (the stored primary preference) into a `Shortcut`.
    static var parsedShortcut: Shortcut? {
        parse(shortcut)
    }

    // MARK: - Dictionary

    /// Read the user dictionary (one entry per line) and return the
    /// non-empty, non-`#` lines with surrounding whitespace trimmed.
    /// Returns `[]` silently if the file doesn't exist yet — valid
    /// first-run state. The `from:` parameter is for test injection;
    /// production callers pass no argument.
    static func loadDictionary(from url: URL = dictionaryURL) -> [String] {
        guard let data = try? Data(contentsOf: url),
              let text = String(data: data, encoding: .utf8) else { return [] }
        return text
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }
    }

    /// Reveal the user dictionary in their default text editor, creating
    /// the file (with a comment-only bootstrap) and the enclosing
    /// Application Support directory if needed. Bound to the "Edit
    /// Dictionary…" menu item.
    static func openDictionary() {
        try? FileManager.default.createDirectory(at: appSupportDir, withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: dictionaryURL.path) {
            FileManager.default.createFile(
                atPath: dictionaryURL.path,
                contents: Data("# Custom dictionary — one entry per line\n".utf8)
            )
        }
        NSWorkspace.shared.open(dictionaryURL)
    }

    // MARK: - Debug folder

    /// Reveal the local debug recordings folder in Finder, creating it
    /// if it doesn't exist yet.
    static func openDebugFolder() {
        try? FileManager.default.createDirectory(at: debugDir, withIntermediateDirectories: true)
        NSWorkspace.shared.open(debugDir)
    }
}
