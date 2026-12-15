import SwiftUI

/// Minimal Settings pane: a `Form` with Shortcut, DeepSeek Model, an
/// optional API Key override field, a Debug Mode toggle, and a "Reset to
/// Defaults" button. Each text field commits on Return, loss of focus, or
/// app resign active (no Save button). Invalid shortcut input keeps its
/// red-border state and does not persist; the previously installed shortcut
/// keeps working. Model and API key changes trigger an availability re-check
/// via `AppController.reset()`. Debug mode toggles immediately without
/// re-checking availability.
///
/// The view is instantiated inside the `Settings { ... }` scene in
/// `SpeakCleanApp.body` and receives the shared `RecordingCoordinator`
/// by reference.
@MainActor
struct SettingsView: View {
    /// The app's single coordinator. Used to reinstall the hotkey
    /// monitor after a shortcut change, trigger an availability
    /// re-check after a model or API key change, and bind the
    /// Debug Mode toggle.
    let coordinator: RecordingCoordinator

    @State private var shortcutText: String = AppConfig.shortcut
    @State private var modelText: String = AppConfig.cleanupModel
    @State private var apiKeyText: String = AppConfig.apiKey
    @FocusState private var shortcutFocused: Bool
    @FocusState private var modelFocused: Bool
    @FocusState private var apiKeyFocused: Bool

    /// Parse-based validity. `nil` means the user hasn't typed a
    /// recognizable shortcut yet; we show a red border and do not
    /// persist on commit.
    private var shortcutIsValid: Bool {
        AppConfig.parse(shortcutText.trimmingCharacters(in: .whitespaces)) != nil
    }

    var body: some View {
        Form {
            TextField("Shortcut", text: $shortcutText)
                .textFieldStyle(.roundedBorder)
                .overlay(
                    RoundedRectangle(cornerRadius: 5)
                        .stroke(.red, lineWidth: shortcutIsValid ? 0 : 1)
                )
                .focused($shortcutFocused)
                .onSubmit { commitShortcut() }
                .onChange(of: shortcutFocused) { wasFocused, isFocused in
                    if wasFocused && !isFocused { commitShortcut() }
                }
            if !shortcutIsValid {
                Text("Use e.g. option+space — one or more modifiers plus a known key")
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            TextField("Model", text: $modelText)
                .textFieldStyle(.roundedBorder)
                .focused($modelFocused)
                .onSubmit { commitModel() }
                .onChange(of: modelFocused) { wasFocused, isFocused in
                    if wasFocused && !isFocused { commitModel() }
                }

            SecureField("API Key", text: $apiKeyText, prompt: Text("Optional — uses ~/.env DEEPSEEK_API_KEY"))
                .textFieldStyle(.roundedBorder)
                .focused($apiKeyFocused)
                .onSubmit { commitAPIKey() }
                .onChange(of: apiKeyFocused) { wasFocused, isFocused in
                    if wasFocused && !isFocused { commitAPIKey() }
                }

            Toggle("Debug Mode", isOn: Binding(
                get: { coordinator.debugMode },
                set: { coordinator.setDebugMode($0) }
            ))
            Text("Saves audio, raw transcript, and cleaned text locally for investigation.")
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack {
                Button("Open Debug Folder…") { coordinator.openDebugFolder() }
                Spacer()
                Button("Reset to Defaults") { resetToDefaults() }
            }
        }
        .padding(20)
        .frame(width: 440)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            commitShortcut()
            commitModel()
            commitAPIKey()
        }
    }

    private func commitShortcut() {
        let trimmed = shortcutText.trimmingCharacters(in: .whitespaces)
        guard trimmed != AppConfig.shortcut else { return }
        guard AppConfig.parse(trimmed) != nil else { return }
        AppConfig.shortcut = trimmed
        shortcutText = trimmed
        coordinator.reinstallHotkey()
    }

    private func commitModel() {
        let trimmed = modelText.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else {
            modelText = AppConfig.cleanupModel
            return
        }
        guard trimmed != AppConfig.cleanupModel else { return }
        AppConfig.cleanupModel = trimmed
        modelText = trimmed
        Task { await coordinator.reset() }
    }

    private func commitAPIKey() {
        let trimmed = apiKeyText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != AppConfig.apiKey else { return }
        AppConfig.apiKey = trimmed
        apiKeyText = trimmed
        Task { await coordinator.reset() }
    }

    private func resetToDefaults() {
        AppConfig.shortcut = AppConfig.defaultShortcut
        AppConfig.cleanupModel = AppConfig.defaultCleanupModel
        AppConfig.apiKey = ""
        shortcutText = AppConfig.defaultShortcut
        modelText = AppConfig.defaultCleanupModel
        apiKeyText = ""
        coordinator.setDebugMode(AppConfig.defaultDebugMode)
        coordinator.reinstallHotkey()
        Task { await coordinator.reset() }
    }
}
