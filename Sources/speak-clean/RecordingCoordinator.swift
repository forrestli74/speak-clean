import AppKit

// MARK: - Phase and icon

/// Three-state pipeline phase owned by `RecordingCoordinator`. Mutually
/// exclusive by construction, so the menu-bar icon can be derived from
/// `(phase, availability)` without ever showing two "live" states at once.
enum RecordingPhase: Equatable {
    /// No mic active, no pipeline running.
    case idle
    /// Mic live.
    case recording
    /// stop→clean→paste pipeline in flight.
    case processing
}

/// Which menu-bar icon to show. Exposed at file scope (non-`@MainActor`)
/// so the flicker-regression property can be unit-tested as a pure function.
enum StatusIcon: Equatable {
    case idle
    case recording
    case processing
}

extension StatusIcon {
    /// Derive the icon from coordinator + controller state. Live phases
    /// (`.recording`, `.processing`) outrank availability; `.idle` defers
    /// to availability state.
    /// - Parameters:
    ///   - phase: The coordinator's current `RecordingPhase`.
    ///   - state: The `AppController` state at read time.
    static func from(phase: RecordingPhase, state: AppController.State) -> StatusIcon {
        switch phase {
        case .recording:  return .recording
        case .processing: return .processing
        case .idle:
            switch state {
            case .ready:    return .idle
            case .notReady: return .processing
            }
        }
    }
}

import SpeakCleanCore

/// Top-level IO coordinator for the SwiftUI shell. Owns the `AppController`,
/// the global/local hotkey monitors, and the per-press record/stop/paste
/// `Task`. SwiftUI observes its `@Observable` properties to drive the
/// menu-bar label.
///
/// Lifecycle: constructed as `@State` inside `SpeakCleanApp`. The
/// `bootstrap()` method is called from the scene's `.task` modifier and is
/// idempotent (guarded by `bootstrapped`). `deinit` removes the `NSEvent`
/// monitors — important because we cannot assume SwiftUI will keep `@State`
/// for the process lifetime.
@Observable
@MainActor
final class RecordingCoordinator {
    /// Shared state owner. Read by views for `.state`; used by the
    /// coordinator to drive recording guards and error transitions.
    let controller: AppController

    /// Current pipeline phase. Drives the menu-bar icon (via `statusImage`)
    /// and gates hotkey re-entry. Mutated only on the main actor.
    private(set) var phase: RecordingPhase = .idle

    /// Mirrors `AppConfig.debugMode` so Settings re-renders immediately
    /// when debug mode is toggled.
    private(set) var debugMode: Bool = AppConfig.debugMode

    /// Recent final transcriptions (last 7 days, newest first) shown in
    /// the Settings Transcriptions tab.
    private(set) var transcriptions: [TranscriptionEntry] = []

    /// Persistent store backing `transcriptions`.
    @ObservationIgnored private let historyStore = TranscriptionHistoryStore(fileURL: AppConfig.historyURL)

    /// Pending post-recording Task (stop → clean → paste). Gates
    /// `startRecording` so a second hotkey press cannot race a still-
    /// running stop task whose `Transcriber.session` hasn't been cleared.
    @ObservationIgnored private var inFlight: Task<Void, Never>?

    /// Active debug artifact folder for the recording currently in progress,
    /// or `nil` when debug mode is off.
    @ObservationIgnored private var activeDebugSession: DebugRecordingSession?

    /// Floating HUD showing live raw partial + preview result.
    @ObservationIgnored private let previewHUD = PreviewHUDController()

    /// Latest volatile+committed raw transcript snapshot shown in the HUD.
    @ObservationIgnored private var latestPartial = ""

    /// Whether the VAD has reported a pause in the current recording.
    @ObservationIgnored private var isSpeechPaused = false

    /// Snapshot of toggle/config for the current recording.
    @ObservationIgnored private var inlineEditEnabled = false
    @ObservationIgnored private var sessionDictionary: [String] = []
    @ObservationIgnored private var sessionModel = ""
    @ObservationIgnored private var sessionAPIKey = ""

    /// Last preview result shown to the user, passed back as `<previous_result>`.
    @ObservationIgnored private var lastShownPreview = ""
    @ObservationIgnored private var lastPreviewTranscript: String?
    @ObservationIgnored private var lastPreviewResult: String?

    /// Preview request lifecycle. Generation guards against stale responses.
    @ObservationIgnored private var previewTask: Task<Void, Never>?
    @ObservationIgnored private var previewDebounceTask: Task<Void, Never>?
    @ObservationIgnored private var localPartialTask: Task<Void, Never>?
    @ObservationIgnored private var previewGeneration = 0
    @ObservationIgnored private var hudStatus = ""

    /// Speech-to-text backend captured when `startRecording()` begins so
    /// changing Settings mid-recording never mixes providers between start/stop.
    @ObservationIgnored private var activeSTTProvider: STTProvider = .appleNative

    /// `NSEvent.addGlobalMonitorForEvents` / `addLocalMonitorForEvents`
    /// handles. Stored so `deinit` can remove them.
    @ObservationIgnored private var globalMonitor: Any?
    @ObservationIgnored private var localMonitor: Any?

    /// Runtime matcher for all configured shortcuts (keyboard combos,
    /// modifier-only taps/chords, function keys, and extra mouse buttons).
    @ObservationIgnored private var shortcutMatcher = ShortcutMatcher(shortcuts: [])

    /// Temporarily suspends hotkey triggering while the user is recording a
    /// new shortcut in Settings so pressing the current shortcut doesn't
    /// start dictation mid-capture.
    @ObservationIgnored var isCapturingShortcut = false {
        didSet {
            shortcutMatcher.reset()
        }
    }

    /// Idempotency flag for `bootstrap()`.
    @ObservationIgnored private var bootstrapped = false

    init() {
        self.controller = AppController(check: {
            // Read the user-configured model and optional API key on the main
            // actor at each check time, so Settings or `defaults write` changes
            // take effect on the next Reset.
            let (model, apiKey, sttProvider, dashscopeApiKey, dashscopeBaseURL) = await MainActor.run {
                (
                    AppConfig.cleanupModel,
                    AppConfig.apiKey,
                    AppConfig.sttProvider,
                    AppConfig.dashscopeApiKey,
                    AppConfig.dashscopeBaseURL
                )
            }
            return await runAvailabilityChecks(
                cleanupModel: model,
                apiKey: apiKey,
                sttProvider: sttProvider,
                dashscopeApiKey: dashscopeApiKey,
                dashscopeBaseURL: dashscopeBaseURL
            )
        })
        // Self-bootstrap. `SwiftUI Scene` has no `.task` modifier, and
        // `MenuBarExtra`'s content closure only renders when the menu is
        // open — neither is a correct place to run the first availability
        // check and install the hotkey. Spawning from `init` is fine
        // because `bootstrap()` is idempotent (guarded by `bootstrapped`).
        Task { [weak self] in
            await self?.bootstrap()
        }
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { _ in
            Qwen3LocalASRService.shared.stopImmediately()
        }
    }

    @MainActor deinit {
        removeHotkey()
    }

    // MARK: - Derived (for the view)

    /// Icon to show in the menu bar. Priority lives in `StatusIcon.from`
    /// so the flicker-regression property is unit-testable.
    var statusImage: NSImage {
        switch StatusIcon.from(phase: phase, state: controller.state) {
        case .idle: return MenuBarIcon.idle()
        case .recording: return MenuBarIcon.recording()
        case .processing: return MenuBarIcon.processing()
        }
    }

    // MARK: - Lifecycle

    /// Idempotent. Install the hotkey monitors and kick off the first
    /// availability check. Called from the scene's `.task` modifier.
    func bootstrap() async {
        guard !bootstrapped else { return }
        bootstrapped = true
        pruneAndLoadHistory()
        installHotkey()
        await controller.reset()
    }

    /// Manual-recovery action (Reset menu item). Re-runs availability
    /// checks via `AppController.reset()`.
    func reset() async {
        cancelPreviewTasks()
        resetTranscriberCallbacks()
        previewHUD.hide()
        activeDebugSession = nil
        if AppConfig.sttProvider != .qwen3ASRLocal {
            await Qwen3LocalASRService.shared.stop()
        }
        await controller.reset()
    }

    /// Opens `dictionary.txt` in the user's default editor.
    func editDictionary() {
        AppConfig.openDictionary()
    }

    /// Opens the local debug recordings folder in Finder, pruning any
    /// expired (>7 days old) debug sessions first.
    func openDebugFolder() {
        DebugRecordingSession.pruneExpired(in: AppConfig.debugDir)
        AppConfig.openDebugFolder()
    }

    /// Prune expired entries (>7 days old) from both transcription history
    /// and debug recordings, and refresh `transcriptions`.
    func refreshTranscriptions() {
        DebugRecordingSession.pruneExpired(in: AppConfig.debugDir)
        transcriptions = historyStore.load()
    }

    /// Copy a past transcription onto the general pasteboard without
    /// restoring the previous clipboard contents.
    func copyTranscription(_ entry: TranscriptionEntry) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(entry.text, forType: .string)
    }

    /// Run startup retention cleanup for debug folders and transcription
    /// history, seeding `history.json` once from recent debug folders if
    /// no history file exists yet.
    private func pruneAndLoadHistory() {
        DebugRecordingSession.pruneExpired(in: AppConfig.debugDir)
        if !FileManager.default.fileExists(atPath: historyStore.fileURL.path) {
            let seeded = DebugRecordingSession.loadRecentTranscriptions(in: AppConfig.debugDir)
            if !seeded.isEmpty {
                do {
                    transcriptions = try historyStore.save(seeded)
                    return
                } catch {
                    print("[history] failed to migrate recent debug transcriptions: \(error.localizedDescription)")
                    transcriptions = seeded
                    return
                }
            }
        }
        transcriptions = historyStore.load()
    }

    /// Persist and publish a debug-mode toggle change.
    func setDebugMode(_ enabled: Bool) {
        AppConfig.debugMode = enabled
        debugMode = enabled
    }

    // MARK: - Hotkey

    /// Tear down any installed global/local `NSEvent` monitors.
    /// Safe to call multiple times; idempotent because the handles are
    /// nil'd after removal.
    private func removeHotkey() {
        if let m = globalMonitor { NSEvent.removeMonitor(m); globalMonitor = nil }
        if let m = localMonitor  { NSEvent.removeMonitor(m);  localMonitor  = nil }
    }

    /// Tear down and reinstall the hotkey monitors. Called from the
    /// Settings view after the user commits a new `AppConfig.shortcut`,
    /// and from the "Reset to Defaults" path.
    func reinstallHotkey() {
        removeHotkey()
        installHotkey()
    }

    /// Install global + local `NSEvent` monitors for all configured
    /// shortcuts. The global monitor catches presses when other apps are
    /// frontmost; the local one catches presses when this app's menu or
    /// Settings window is open.
    private func installHotkey() {
        let shortcuts = AppConfig.shortcuts
        guard !shortcuts.isEmpty else {
            print("No valid shortcuts configured")
            return
        }
        shortcutMatcher = ShortcutMatcher(shortcuts: shortcuts)

        let mask: NSEvent.EventTypeMask = [
            .keyDown,
            .flagsChanged,
            .otherMouseDown,
            .leftMouseDown,
            .rightMouseDown,
        ]

        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] e in
            guard let self, !self.isCapturingShortcut else { return }
            if self.processHotkeyEvent(e) {
                self.toggleRecording()
            }
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] e in
            guard let self, !self.isCapturingShortcut else { return e }
            if self.processHotkeyEvent(e) {
                self.toggleRecording()
                if e.type == .keyDown || e.type == .otherMouseDown {
                    return nil
                }
            }
            return e
        }
    }

    private func processHotkeyEvent(_ event: NSEvent) -> Bool {
        switch event.type {
        case .keyDown:
            return shortcutMatcher.handleKeyDown(
                keyCode: event.keyCode,
                modifierFlags: event.modifierFlags,
                isRepeat: event.isARepeat
            )
        case .flagsChanged:
            return shortcutMatcher.handleFlagsChanged(modifierFlags: event.modifierFlags)
        case .otherMouseDown:
            return shortcutMatcher.handleOtherMouseDown(
                buttonNumber: event.buttonNumber,
                modifierFlags: event.modifierFlags
            )
        case .leftMouseDown, .rightMouseDown:
            shortcutMatcher.handlePrimaryOrSecondaryMouseDown(modifierFlags: event.modifierFlags)
            return false
        default:
            return false
        }
    }

    // MARK: - Recording flow

    /// Hotkey dispatch. Single shortcut: `.idle` starts, `.recording`
    /// stops, `.processing` is a no-op (pipeline still running from the
    /// previous press).
    private func toggleRecording() {
        switch phase {
        case .idle:       startRecording()
        case .recording:  stopRecording()
        case .processing: break
        }
    }

    /// Begin recording if `.ready`, idle, and no outstanding stop task.
    /// On start-time failure, revert `phase` to `.idle` and flip the
    /// controller to `.notReady`.
    ///
    /// Sets `phase = .recording` synchronously before awaiting `start()`
    /// so two rapidly-fired hotkey events in the same main-actor tick
    /// can't both enter the body and then both call `transcriber.start()`.
    private func startRecording() {
        guard case .ready = controller.state, inFlight == nil, phase == .idle else { return }
        phase = .recording

        let sttProvider = AppConfig.sttProvider
        activeSTTProvider = sttProvider

        let debugSession: DebugRecordingSession?
        if AppConfig.debugMode {
            DebugRecordingSession.pruneExpired(in: AppConfig.debugDir)
            do {
                debugSession = try DebugRecordingSession.begin(in: AppConfig.debugDir)
            } catch {
                print("[debug] could not create debug session folder: \(error.localizedDescription)")
                debugSession = nil
            }
        } else {
            debugSession = nil
        }
        activeDebugSession = debugSession

        inlineEditEnabled = AppConfig.inlineEditEnabled
        sessionDictionary = AppConfig.loadDictionary()
        sessionModel = AppConfig.cleanupModel
        sessionAPIKey = AppConfig.apiKey
        latestPartial = ""
        isSpeechPaused = false
        lastShownPreview = ""
        lastPreviewTranscript = nil
        lastPreviewResult = nil
        cancelPreviewTasks()

        let cleanupKey = sessionAPIKey
        Task { await TextCleaner.warmConnection(apiKey: cleanupKey) }

        let dictionary = sessionDictionary
        let dashscopeApiKey = AppConfig.dashscopeApiKey
        let dashscopeBaseURL = AppConfig.dashscopeBaseURL
        configureVoiceCallbacks(for: sttProvider)

        hudStatus = "Listening…"
        previewHUD.show(raw: "", preview: nil, status: hudStatus)
        Task { @MainActor in
            do {
                switch sttProvider {
                case .appleNative:
                    try await controller.transcriber.start(audioOutputURL: debugSession?.audioURL)
                case .qwenASRFlash:
                    try await controller.qwenTranscriber.start(
                        audioOutputURL: debugSession?.audioURL,
                        dictionary: dictionary,
                        model: QwenASRClient.defaultModel,
                        apiKey: dashscopeApiKey,
                        baseURL: dashscopeBaseURL
                    )
                case .qwen3ASRLocal:
                    try await controller.qwenLocalTranscriber.start(audioOutputURL: debugSession?.audioURL)
                }
            } catch {
                print("[recording] start failed: \(error)")
                resetTranscriberCallbacks()
                previewHUD.hide()
                if let debugSession {
                    Self.writeDebugMetadata(
                        to: debugSession,
                        model: AppConfig.cleanupModel,
                        sttProvider: sttProvider.rawValue,
                        dictionary: AppConfig.loadDictionary(),
                        transcribeMs: nil,
                        cleanMs: nil,
                        totalMs: nil,
                        raw: nil,
                        cleaned: nil,
                        error: "Recording start failed: \(error.localizedDescription)"
                    )
                }
                if activeDebugSession?.directoryURL == debugSession?.directoryURL {
                    activeDebugSession = nil
                }
                phase = .idle
                controller.setState(.notReady(reason: "Recording start failed: \(error.localizedDescription)"))
            }
        }
    }

    /// End recording, run the LLM cleanup pass, and paste the result.
    /// All async work lives in `inFlight` so a subsequent hotkey press can
    /// see `.processing` and no-op.
    ///
    /// Transitions `phase` from `.recording` to `.processing` synchronously,
    /// then back to `.idle` in the task's `defer` (runs on both success and
    /// error paths).
    private func stopRecording() {
        guard phase == .recording else { return }
        phase = .processing
        cancelPreviewTasks()
        isSpeechPaused = false
        hudStatus = "Finalizing…"
        updateHUD()

        let controller = self.controller
        let sttProvider = self.activeSTTProvider
        let debugSession = self.activeDebugSession
        self.activeDebugSession = nil
        let inlineEnabled = self.inlineEditEnabled
        let dictionary = self.sessionDictionary
        let model = self.sessionModel
        let apiKey = self.sessionAPIKey
        let previousPreview = self.lastShownPreview
        let previewTranscript = self.lastPreviewTranscript
        let previewResult = self.lastPreviewResult

        inFlight = Task { @MainActor [weak self] in
            defer {
                self?.inFlight = nil
                self?.phase = .idle
                self?.resetTranscriberCallbacks()
                self?.previewHUD.hide()
                self?.isSpeechPaused = false
            }
            let t0 = CFAbsoluteTimeGetCurrent()
            var raw: String?
            var transcribeMs: Int?
            do {
                let rawTranscript: String
                switch sttProvider {
                case .appleNative:
                    rawTranscript = try await controller.transcriber.stop()
                case .qwenASRFlash:
                    rawTranscript = try await controller.qwenTranscriber.stop()
                case .qwen3ASRLocal:
                    rawTranscript = try await controller.qwenLocalTranscriber.stop()
                }
                let t1 = CFAbsoluteTimeGetCurrent()
                let rawElapsedMs = Self.msInt(t1 - t0)
                raw = rawTranscript
                transcribeMs = rawElapsedMs
                print("[raw] \(rawTranscript.isEmpty ? "(empty)" : rawTranscript) — stt=\(sttProvider.rawValue) transcribe=\(rawElapsedMs)ms")

                if let debugSession {
                    do {
                        try debugSession.saveTranscript(rawTranscript)
                    } catch {
                        print("[debug] failed to write transcript.txt: \(error.localizedDescription)")
                    }
                }

                let cleaned: String
                if inlineEnabled {
                    let trimmedRaw = rawTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
                    if let previewResult, let previewTranscript, previewTranscript == trimmedRaw {
                        cleaned = previewResult
                    } else {
                        cleaned = try await TextCleaner.inlineUpdate(
                            previousResult: previousPreview,
                            transcript: rawTranscript,
                            dictionary: dictionary,
                            model: model,
                            apiKey: apiKey
                        )
                    }
                } else {
                    cleaned = try await TextCleaner.clean(
                        rawTranscript,
                        dictionary: dictionary,
                        model: model,
                        apiKey: apiKey
                    )
                }
                let t2 = CFAbsoluteTimeGetCurrent()
                let cleanElapsedMs = Self.msInt(t2 - t1)
                let totalElapsedMs = Self.msInt(t2 - t0)
                print("[cleaned] \(cleaned.isEmpty ? "(empty)" : cleaned) — clean=\(cleanElapsedMs)ms total=\(totalElapsedMs)ms")

                if let debugSession {
                    do {
                        try debugSession.saveCleaned(cleaned)
                    } catch {
                        print("[debug] failed to write cleaned.txt: \(error.localizedDescription)")
                    }
                    Self.writeDebugMetadata(
                        to: debugSession,
                        model: model,
                        sttProvider: sttProvider.rawValue,
                        dictionary: dictionary,
                        transcribeMs: rawElapsedMs,
                        cleanMs: cleanElapsedMs,
                        totalMs: totalElapsedMs,
                        raw: rawTranscript,
                        cleaned: cleaned,
                        error: nil
                    )
                    print("[debug] saved session to \(debugSession.directoryURL.path)")
                }

                if cleaned.isEmpty && !rawTranscript.isEmpty {
                    print("[cleaned] LLM returned empty for non-empty transcript")
                }
                if !cleaned.isEmpty {
                    self?.recordTranscription(cleaned)
                    self?.pasteText(cleaned)
                }
            } catch {
                let totalElapsedMs = Self.msInt(CFAbsoluteTimeGetCurrent() - t0)
                if let debugSession {
                    Self.writeDebugMetadata(
                        to: debugSession,
                        model: model,
                        sttProvider: sttProvider.rawValue,
                        dictionary: dictionary,
                        transcribeMs: transcribeMs,
                        cleanMs: nil,
                        totalMs: totalElapsedMs,
                        raw: raw,
                        cleaned: nil,
                        error: error.localizedDescription
                    )
                    print("[debug] saved partial session (with error) to \(debugSession.directoryURL.path)")
                }
                print("[transcription failed] \(error)")
                controller.setState(.notReady(reason: "Transcription failed: \(error.localizedDescription)"))
            }
        }
    }

    /// Append a completed transcription to history and publish the updated list.
    private func recordTranscription(_ text: String) {
        do {
            transcriptions = try historyStore.append(text)
        } catch {
            print("[history] failed to save transcription: \(error.localizedDescription)")
            transcriptions = TranscriptionHistoryStore.prune(
                [TranscriptionEntry(text: text)] + transcriptions
            )
        }
    }

    /// Inject `text` into the currently focused app by writing to the
    /// general pasteboard, synthesizing a Cmd+V keystroke, then restoring
    /// the previous clipboard contents ~100 ms later.
    private func pasteText(_ text: String) {
        let pb = NSPasteboard.general
        let previous = pb.string(forType: .string)
        pb.clearContents()
        pb.setString(text, forType: .string)

        let src = CGEventSource(stateID: .hidSystemState)
        let kd = CGEvent(keyboardEventSource: src, virtualKey: 0x09, keyDown: true)
        let ku = CGEvent(keyboardEventSource: src, virtualKey: 0x09, keyDown: false)
        kd?.flags = .maskCommand
        ku?.flags = .maskCommand
        kd?.post(tap: .cghidEventTap)
        ku?.post(tap: .cghidEventTap)

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            if let p = previous {
                pb.clearContents()
                pb.setString(p, forType: .string)
            }
        }
    }

    // MARK: - Live preview

    /// Handle a volatile or final STT snapshot. Raw text updates the HUD
    /// immediately; LLM previews only run while the VAD reports a pause.
    private func handleTranscriptUpdate(_ update: TranscriptUpdate) {
        guard phase == .recording || phase == .processing else { return }
        let raw = update.partial.trimmingCharacters(in: .whitespacesAndNewlines)
        latestPartial = raw
        updateHUD()
        guard phase == .recording, inlineEditEnabled, isSpeechPaused, !raw.isEmpty else { return }
        guard raw != lastPreviewTranscript else { return }
        schedulePreview()
    }

    /// VAD events are timing only. They never end the recording.
    private func handleVoiceActivity(_ event: VoiceActivityEvent) {
        guard phase == .recording, inlineEditEnabled else { return }
        switch event {
        case .speechStarted:
            isSpeechPaused = false
            cancelPreviewTasks()
            hudStatus = "Listening…"
            updateHUD()
        case .paused:
            isSpeechPaused = true
            switch activeSTTProvider {
            case .appleNative, .qwenASRFlash:
                schedulePreview()
            case .qwen3ASRLocal:
                startLocalPartialTranscription()
            }
        }
    }

    /// Configure transcript + VAD callbacks on whichever backend is active.
    /// Callbacks are cleared on stop/reset via `resetTranscriberCallbacks()`.
    private func configureVoiceCallbacks(for provider: STTProvider) {
        let vadConfig: VoiceActivityConfiguration? = inlineEditEnabled
            ? VoiceActivityConfiguration(pauseDuration: AppConfig.previewPauseSeconds)
            : nil
        let updateHandler: (TranscriptUpdate) -> Void = { [weak self] update in
            self?.handleTranscriptUpdate(update)
        }
        let voiceHandler: @Sendable (VoiceActivityEvent) -> Void = { [weak self] event in
            Task { @MainActor [weak self] in
                self?.handleVoiceActivity(event)
            }
        }

        switch provider {
        case .appleNative:
            let transcriber = controller.transcriber
            transcriber.onTranscriptUpdate = updateHandler
            transcriber.onVoiceActivity = voiceHandler
            transcriber.voiceActivityConfiguration = vadConfig
        case .qwenASRFlash:
            let transcriber = controller.qwenTranscriber
            transcriber.onTranscriptUpdate = updateHandler
            transcriber.onVoiceActivity = voiceHandler
            transcriber.voiceActivityConfiguration = vadConfig
        case .qwen3ASRLocal:
            let transcriber = controller.qwenLocalTranscriber
            transcriber.onVoiceActivity = voiceHandler
            transcriber.voiceActivityConfiguration = vadConfig
        }
    }

    /// Local Qwen3-ASR is batch inference, so at each VAD pause we transcribe
    /// the audio captured so far with the warm server, then feed that raw text
    /// through the same preview pipeline.
    private func startLocalPartialTranscription() {
        guard phase == .recording, inlineEditEnabled else { return }
        localPartialTask?.cancel()
        previewGeneration &+= 1
        let generation = previewGeneration
        hudStatus = "Transcribing…"
        updateHUD()

        localPartialTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let text = try await self.controller.qwenLocalTranscriber.partialTranscript()
                guard !Task.isCancelled,
                      self.previewGeneration == generation,
                      self.phase == .recording,
                      self.isSpeechPaused else { return }
                let raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
                self.latestPartial = raw
                self.localPartialTask = nil
                self.hudStatus = "Listening…"
                self.updateHUD()
                if !raw.isEmpty && raw != self.lastPreviewTranscript {
                    self.schedulePreview()
                }
            } catch is CancellationError {
                // Superseded by resumed speech or stop.
            } catch {
                guard self.previewGeneration == generation else { return }
                print("[preview] partial transcription failed: \(error.localizedDescription)")
                self.localPartialTask = nil
                self.hudStatus = "Listening…"
                self.updateHUD()
            }
        }
    }

    /// Wait a short settle window after the pause so the volatile transcript
    /// can finish its last revision, then request a preview.
    private func schedulePreview() {
        previewDebounceTask?.cancel()
        previewDebounceTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: 150_000_000)
            } catch {
                return
            }
            guard !Task.isCancelled, let self,
                  self.phase == .recording,
                  self.inlineEditEnabled,
                  self.isSpeechPaused else { return }
            self.startPreview()
        }
    }

    private func startPreview() {
        let snapshot = latestPartial.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !snapshot.isEmpty else { return }
        if snapshot == lastPreviewTranscript, let lastPreviewResult {
            if lastShownPreview != lastPreviewResult {
                lastShownPreview = lastPreviewResult
                updateHUD()
            }
            return
        }

        previewTask?.cancel()
        previewGeneration &+= 1
        let generation = previewGeneration
        let previous = lastShownPreview
        let dictionary = sessionDictionary
        let model = sessionModel
        let apiKey = sessionAPIKey

        hudStatus = "Updating preview…"
        updateHUD()

        previewTask = Task { @MainActor [weak self] in
            do {
                let result = try await TextCleaner.inlineUpdate(
                    previousResult: previous,
                    transcript: snapshot,
                    dictionary: dictionary,
                    model: model,
                    apiKey: apiKey
                )
                guard let self, !Task.isCancelled,
                      self.previewGeneration == generation,
                      self.phase == .recording,
                      self.isSpeechPaused else { return }
                guard self.latestPartial.trimmingCharacters(in: .whitespacesAndNewlines) == snapshot else {
                    self.previewTask = nil
                    return
                }
                if !result.isEmpty {
                    self.lastShownPreview = result
                    self.lastPreviewTranscript = snapshot
                    self.lastPreviewResult = result
                }
                self.hudStatus = "Listening…"
                self.previewTask = nil
                self.updateHUD()
            } catch is CancellationError {
                // Superseded by a newer preview, resumed speech, or stop.
            } catch {
                guard let self, self.previewGeneration == generation else { return }
                print("[preview] failed: \(error.localizedDescription)")
                self.hudStatus = "Listening…"
                self.previewTask = nil
                self.updateHUD()
            }
        }
    }

    private func cancelPreviewTasks() {
        localPartialTask?.cancel()
        localPartialTask = nil
        previewDebounceTask?.cancel()
        previewDebounceTask = nil
        previewTask?.cancel()
        previewTask = nil
        previewGeneration &+= 1
    }

    private func resetTranscriberCallbacks() {
        let transcriber = controller.transcriber
        transcriber.onTranscriptUpdate = nil
        transcriber.onVoiceActivity = nil
        transcriber.voiceActivityConfiguration = nil

        let qwen = controller.qwenTranscriber
        qwen.onTranscriptUpdate = nil
        qwen.onVoiceActivity = nil
        qwen.voiceActivityConfiguration = nil

        let local = controller.qwenLocalTranscriber
        local.onVoiceActivity = nil
        local.voiceActivityConfiguration = nil
    }

    private func updateHUD() {
        previewHUD.update(
            raw: latestPartial,
            preview: lastShownPreview.isEmpty ? nil : lastShownPreview,
            status: hudStatus
        )
    }

    /// Seconds → whole milliseconds, for log formatting and debug metadata.
    private static func msInt(_ seconds: CFAbsoluteTime) -> Int {
        Int((seconds * 1000).rounded())
    }

    /// Best-effort write of `metadata.json` for a debug session; logs any
    /// disk error without disrupting the dictation pipeline.
    private static func writeDebugMetadata(
        to session: DebugRecordingSession,
        model: String,
        sttProvider: String,
        dictionary: [String],
        transcribeMs: Int?,
        cleanMs: Int?,
        totalMs: Int?,
        raw: String?,
        cleaned: String?,
        error: String?
    ) {
        let audioFile = FileManager.default.fileExists(atPath: session.audioURL.path)
            ? session.audioURL.lastPathComponent
            : nil
        let metadata = DebugRecordingSession.Metadata(
            timestamp: DebugRecordingSession.formatISOTimestamp(session.startedAt),
            model: model,
            locale: Locale.current.identifier,
            dictionary: dictionary,
            transcribeMs: transcribeMs,
            cleanMs: cleanMs,
            totalMs: totalMs,
            raw: raw,
            cleaned: cleaned,
            audioFile: audioFile,
            error: error,
            sttProvider: sttProvider
        )
        do {
            try session.saveMetadata(metadata)
        } catch {
            print("[debug] failed to write metadata.json: \(error.localizedDescription)")
        }
    }
}
