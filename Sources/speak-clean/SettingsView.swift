import AppKit
import SpeakCleanCore
import SwiftUI

/// Settings window with two tabs:
/// - **General**: press-to-record Dictate shortcuts (supporting single modifiers
///   like `Fn` or `Left Cmd`, modifier chords like `Fn + Left Option`, standard
///   combos, function keys, extra mouse buttons, and multiple bindings),
///   Speech-to-Text engine selection (Apple SpeechAnalyzer, Qwen-Audio-3.1-ASR-Flash,
///   or local Qwen3-ASR 1.7B), DeepSeek Cleanup Model, optional API Key
///   overrides, Debug Mode toggle, "Open Debug Folder…", and
///   "Reset to Defaults".
/// - **Transcriptions**: scrollable history of final transcriptions from the
///   past 7 days with date/time and one-click copy.
///
/// No Save button: shortcuts and pickers apply immediately; text/key fields
/// commit on Return, loss of focus, tab switch, or app resign active; Debug Mode
/// toggles immediately without re-checking availability.
///
/// The view is instantiated inside the `Settings { ... }` scene in
/// `SpeakCleanApp.body` and receives the shared `RecordingCoordinator`
/// by reference.
@MainActor
struct SettingsView: View {
    private enum SettingsTab: Hashable {
        case general
        case transcriptions
    }

    private struct ShortcutSlot: Identifiable, Equatable {
        let id: UUID
        var shortcut: Shortcut?

        init(id: UUID = UUID(), shortcut: Shortcut?) {
            self.id = id
            self.shortcut = shortcut
        }
    }

    /// The app's single coordinator. Used to pause/reinstall hotkey monitors
    /// during shortcut capture, trigger an availability re-check after a
    /// provider/model/API key change, bind the Debug Mode toggle, and read/copy
    /// recent transcriptions.
    let coordinator: RecordingCoordinator

    @State private var selectedTab: SettingsTab = .general
    @State private var slots: [ShortcutSlot] = AppConfig.shortcuts.map { ShortcutSlot(shortcut: $0) }
    @State private var activeSlotID: UUID?
    @State private var sttProvider: STTProvider = AppConfig.sttProvider
    @State private var dashscopePreset: DashScopeEndpointPreset = DashScopeEndpointPreset.from(
        baseURL: AppConfig.resolvedDashScopeBaseURL
    )
    @State private var dashscopeBaseURLText: String = AppConfig.resolvedDashScopeBaseURL
    @State private var dashscopeKeyText: String = AppConfig.dashscopeApiKey
    @State private var modelText: String = AppConfig.cleanupModel
    @State private var apiKeyText: String = AppConfig.apiKey
    @State private var inlineEditEnabled: Bool = AppConfig.inlineEditEnabled
    @State private var previewPauseSeconds: Double = AppConfig.previewPauseSeconds
    @FocusState private var dashscopeBaseURLFocused: Bool
    @FocusState private var dashscopeKeyFocused: Bool
    @FocusState private var modelFocused: Bool
    @FocusState private var apiKeyFocused: Bool

    private var savedShortcuts: [Shortcut] {
        slots.compactMap(\.shortcut)
    }

    var body: some View {
        TabView(selection: $selectedTab) {
            Tab("General", systemImage: "gearshape", value: SettingsTab.general) {
                generalTab
            }

            Tab("Transcriptions", systemImage: "text.bubble", value: SettingsTab.transcriptions) {
                TranscriptionsHistoryView(coordinator: coordinator)
            }
        }
        .onChange(of: selectedTab) { previous, current in
            if previous == .general {
                cancelRecording()
                commitDashScopeBaseURL()
                commitDashScopeKey()
                commitModel()
                commitAPIKey()
            }
            if current == .transcriptions {
                coordinator.refreshTranscriptions()
            }
        }
        .onChange(of: activeSlotID) { _, newValue in
            coordinator.isCapturingShortcut = (newValue != nil)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            cancelRecording()
            commitDashScopeBaseURL()
            commitDashScopeKey()
            commitModel()
            commitAPIKey()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
            cancelRecording()
        }
        .onAppear {
            if activeSlotID == nil {
                slots = AppConfig.shortcuts.map { ShortcutSlot(shortcut: $0) }
            }
            coordinator.refreshTranscriptions()
        }
        .onDisappear {
            cancelRecording()
            coordinator.isCapturingShortcut = false
        }
    }

    // MARK: - General tab

    private var generalTab: some View {
        VStack(alignment: .leading, spacing: 18) {
            // MARK: Dictate shortcuts (press-to-record)
            HStack(alignment: .top, spacing: 20) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Dictate")
                        .font(.system(size: 13, weight: .semibold))
                    Text("Press to start and stop dictation.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(width: 170, alignment: .leading)
                .padding(.top, 4)

                VStack(alignment: .leading, spacing: 8) {
                    ForEach(slots) { slot in
                        let others = slots
                            .filter { $0.id != slot.id }
                            .compactMap(\.shortcut)
                        ShortcutRecorderField(
                            shortcut: slot.shortcut,
                            otherShortcuts: others,
                            isRecording: activeSlotID == slot.id,
                            canRemove: savedShortcuts.count > 1,
                            onStartRecording: {
                                startRecording(slotID: slot.id)
                            },
                            onCommit: { captured in
                                commitShortcut(captured, for: slot.id)
                            },
                            onCancel: {
                                cancelRecording()
                            },
                            onRemove: {
                                removeShortcut(slotID: slot.id)
                            }
                        )
                    }

                    if activeSlotID == nil {
                        Button("Add another") {
                            addShortcutSlot()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.regular)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            Divider()

            // MARK: Speech-to-Text settings
            Form {
                Picker("Speech-to-Text", selection: $sttProvider) {
                    ForEach(STTProvider.allCases) { provider in
                        Text(provider.displayName).tag(provider)
                    }
                }
                .onChange(of: sttProvider) { _, newProvider in
                    cancelRecording()
                    guard newProvider != AppConfig.sttProvider else { return }
                    AppConfig.sttProvider = newProvider
                    Task { await coordinator.reset() }
                }

                if sttProvider == .qwenASRFlash {
                    Picker("DashScope Region", selection: $dashscopePreset) {
                        Text("China (Beijing)").tag(DashScopeEndpointPreset.china)
                        Text("International (Singapore)").tag(DashScopeEndpointPreset.international)
                        Text("Custom…").tag(DashScopeEndpointPreset.custom)
                    }
                    .onChange(of: dashscopePreset) { _, newPreset in
                        cancelRecording()
                        if let presetURL = newPreset.baseURL {
                            dashscopeBaseURLText = presetURL
                            commitDashScopeBaseURL(presetURL)
                        } else {
                            dashscopeBaseURLFocused = true
                        }
                    }

                    if dashscopePreset == .custom {
                        TextField(
                            "DashScope URL",
                            text: $dashscopeBaseURLText,
                            prompt: Text(QwenASRClient.defaultBaseURL)
                        )
                        .textFieldStyle(.roundedBorder)
                        .focused($dashscopeBaseURLFocused)
                        .onSubmit { commitDashScopeBaseURL() }
                        .onChange(of: dashscopeBaseURLFocused) { wasFocused, isFocused in
                            if isFocused { cancelRecording() }
                            if wasFocused && !isFocused { commitDashScopeBaseURL() }
                        }
                    }

                    SecureField(
                        "DashScope Key",
                        text: $dashscopeKeyText,
                        prompt: Text("Optional — uses ~/.dashscope/api_key")
                    )
                    .textFieldStyle(.roundedBorder)
                    .focused($dashscopeKeyFocused)
                    .onSubmit { commitDashScopeKey() }
                    .onChange(of: dashscopeKeyFocused) { wasFocused, isFocused in
                        if isFocused { cancelRecording() }
                        if wasFocused && !isFocused { commitDashScopeKey() }
                    }
                }

                if sttProvider == .qwen3ASRLocal {
                    Text("Runs Qwen3-ASR 1.7B locally with a warm llama-server. Model folder: \(Qwen3LocalASRConfiguration.modelDirectory().path). Uses about 1 GB RAM while selected.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Divider()

            // MARK: Cleanup settings (DeepSeek)
            Form {
                TextField("Cleanup Model", text: $modelText)
                    .textFieldStyle(.roundedBorder)
                    .focused($modelFocused)
                    .onSubmit { commitModel() }
                    .onChange(of: modelFocused) { wasFocused, isFocused in
                        if isFocused { cancelRecording() }
                        if wasFocused && !isFocused { commitModel() }
                    }

                SecureField("DeepSeek Key", text: $apiKeyText, prompt: Text("Optional — uses ~/.env DEEPSEEK_API_KEY"))
                    .textFieldStyle(.roundedBorder)
                    .focused($apiKeyFocused)
                    .onSubmit { commitAPIKey() }
                    .onChange(of: apiKeyFocused) { wasFocused, isFocused in
                        if isFocused { cancelRecording() }
                        if wasFocused && !isFocused { commitAPIKey() }
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                Toggle("Inline Edit Preview", isOn: $inlineEditEnabled)
                    .onChange(of: inlineEditEnabled) { _, newValue in
                        AppConfig.inlineEditEnabled = newValue
                    }
                Text("On: inline edit instructions + preview refresh after pauses. Off: one-shot cleanup when you stop.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack(spacing: 10) {
                    Text("Preview pause")
                        .font(.system(size: 12))
                    Slider(value: $previewPauseSeconds, in: 0.3...3.0, step: 0.1)
                        .onChange(of: previewPauseSeconds) { _, newValue in
                            AppConfig.previewPauseSeconds = newValue
                        }
                    Text(String(format: "%.1f s", previewPauseSeconds))
                        .font(.system(size: 12))
                        .monospacedDigit()
                        .frame(width: 42, alignment: .trailing)
                }
                .disabled(!inlineEditEnabled)
                Text("Silence longer than this ends the utterance and updates the preview. Press the shortcut again to finish.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 4) {
                Toggle("Debug Mode", isOn: Binding(
                    get: { coordinator.debugMode },
                    set: { coordinator.setDebugMode($0) }
                ))
                Text("Saves audio, raw transcript, and cleaned text locally for investigation. Entries older than 7 days are automatically removed.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Button("Open Debug Folder…") { coordinator.openDebugFolder() }
                Spacer()
                Button("Reset to Defaults") { resetToDefaults() }
            }
        }
        .padding(20)
        .frame(width: 520)
        .contentShape(Rectangle())
        .onTapGesture {
            if activeSlotID != nil {
                cancelRecording()
            }
        }
    }

    // MARK: - Shortcut actions

    private func startRecording(slotID: UUID) {
        // Drop any unfinished "Add another" slot before switching focus.
        slots.removeAll { $0.shortcut == nil && $0.id != slotID }
        clearTextFocus()
        activeSlotID = slotID
    }

    private func addShortcutSlot() {
        slots.removeAll { $0.shortcut == nil }
        let newSlot = ShortcutSlot(shortcut: nil)
        slots.append(newSlot)
        clearTextFocus()
        activeSlotID = newSlot.id
    }

    private func clearTextFocus() {
        dashscopeBaseURLFocused = false
        dashscopeKeyFocused = false
        modelFocused = false
        apiKeyFocused = false
    }

    private func commitShortcut(_ captured: Shortcut, for slotID: UUID) {
        if let idx = slots.firstIndex(where: { $0.id == slotID }) {
            slots[idx].shortcut = captured
        }
        activeSlotID = nil
        persistShortcuts()
    }

    private func cancelRecording() {
        guard activeSlotID != nil else { return }
        activeSlotID = nil
        slots.removeAll { $0.shortcut == nil }
        if slots.isEmpty {
            slots = AppConfig.shortcuts.map { ShortcutSlot(shortcut: $0) }
        }
    }

    private func removeShortcut(slotID: UUID) {
        guard savedShortcuts.count > 1 else { return }
        if activeSlotID == slotID {
            activeSlotID = nil
        }
        slots.removeAll { $0.id == slotID }
        persistShortcuts()
    }

    private func persistShortcuts() {
        let valid = slots.compactMap(\.shortcut)
        guard !valid.isEmpty else { return }
        AppConfig.shortcuts = valid
        coordinator.reinstallHotkey()
    }

    // MARK: - Other settings

    private func commitDashScopeBaseURL(_ explicit: String? = nil) {
        let raw = explicit ?? dashscopeBaseURLText
        let normalized = QwenASRClient.normalizeBaseURL(raw)
        if normalized.isEmpty {
            let resolved = QwenASRClient.resolveBaseURL(override: nil)
            dashscopeBaseURLText = resolved
            dashscopePreset = DashScopeEndpointPreset.from(baseURL: resolved)
            guard !AppConfig.dashscopeBaseURL.isEmpty else { return }
            AppConfig.dashscopeBaseURL = ""
            Task { await coordinator.reset() }
            return
        }
        dashscopeBaseURLText = normalized
        guard normalized != AppConfig.dashscopeBaseURL else { return }
        AppConfig.dashscopeBaseURL = normalized
        Task { await coordinator.reset() }
    }

    private func commitDashScopeKey() {
        let trimmed = dashscopeKeyText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != AppConfig.dashscopeApiKey else { return }
        AppConfig.dashscopeApiKey = trimmed
        dashscopeKeyText = trimmed
        Task { await coordinator.reset() }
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
        cancelRecording()
        AppConfig.resetShortcuts()
        AppConfig.sttProvider = AppConfig.defaultSTTProvider
        AppConfig.dashscopeApiKey = ""
        AppConfig.dashscopeBaseURL = ""
        AppConfig.cleanupModel = AppConfig.defaultCleanupModel
        AppConfig.apiKey = ""
        slots = AppConfig.shortcuts.map { ShortcutSlot(shortcut: $0) }
        sttProvider = AppConfig.defaultSTTProvider
        dashscopeKeyText = ""
        dashscopeBaseURLText = AppConfig.resolvedDashScopeBaseURL
        dashscopePreset = DashScopeEndpointPreset.from(baseURL: AppConfig.resolvedDashScopeBaseURL)
        modelText = AppConfig.defaultCleanupModel
        apiKeyText = ""
        AppConfig.inlineEditEnabled = AppConfig.defaultInlineEditEnabled
        AppConfig.previewPauseSeconds = AppConfig.defaultPreviewPauseSeconds
        inlineEditEnabled = AppConfig.defaultInlineEditEnabled
        previewPauseSeconds = AppConfig.defaultPreviewPauseSeconds
        coordinator.setDebugMode(AppConfig.defaultDebugMode)
        coordinator.reinstallHotkey()
        Task { await coordinator.reset() }
    }
}

// MARK: - Transcriptions tab

/// Scrollable list of recent final transcriptions (kept for 7 days) with
/// date/time, selectable text, and a Copy button on each entry.
@MainActor
private struct TranscriptionsHistoryView: View {
    let coordinator: RecordingCoordinator

    @State private var searchText: String = ""
    @State private var copiedEntryID: UUID?
    @State private var copyFeedbackTask: Task<Void, Never>?

    private var filteredEntries: [TranscriptionEntry] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return coordinator.transcriptions }
        return coordinator.transcriptions.filter {
            $0.text.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(headerTitle)
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                Text("Kept for 7 days")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if !coordinator.transcriptions.isEmpty {
                TextField("Filter transcriptions…", text: $searchText)
                    .textFieldStyle(.roundedBorder)
            }

            if coordinator.transcriptions.isEmpty {
                ContentUnavailableView(
                    "No Transcriptions",
                    systemImage: "text.bubble",
                    description: Text("Completed dictations from the last 7 days will appear here.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if filteredEntries.isEmpty {
                ContentUnavailableView.search(text: searchText)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(filteredEntries) { entry in
                            TranscriptionRow(
                                entry: entry,
                                isCopied: copiedEntryID == entry.id,
                                onCopy: { copy(entry) }
                            )
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        .padding(20)
        .frame(width: 520, height: 420)
        .onAppear {
            coordinator.refreshTranscriptions()
        }
        .onDisappear {
            copyFeedbackTask?.cancel()
            copyFeedbackTask = nil
        }
    }

    private var headerTitle: String {
        let total = coordinator.transcriptions.count
        if total == 0 {
            return "Transcriptions"
        }
        if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "\(filteredEntries.count) of \(total) transcriptions"
        }
        return total == 1 ? "1 transcription" : "\(total) transcriptions"
    }

    private func copy(_ entry: TranscriptionEntry) {
        coordinator.copyTranscription(entry)
        copiedEntryID = entry.id
        copyFeedbackTask?.cancel()
        copyFeedbackTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            if copiedEntryID == entry.id {
                copiedEntryID = nil
            }
        }
    }
}

private struct TranscriptionRow: View {
    let entry: TranscriptionEntry
    let isCopied: Bool
    let onCopy: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 8) {
                Text(entry.timestamp.formatted(date: .abbreviated, time: .standard))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()

                Spacer()

                Button(action: onCopy) {
                    if isCopied {
                        Label("Copied", systemImage: "checkmark")
                            .foregroundStyle(.green)
                    } else {
                        Label("Copy", systemImage: "doc.on.doc")
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            Text(entry.text)
                .font(.body)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        .padding(12)
        .background(
            Color(nsColor: .controlBackgroundColor),
            in: RoundedRectangle(cornerRadius: 8)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 1)
        )
    }
}
