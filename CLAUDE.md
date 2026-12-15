# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What is this?

speak-clean is an open-source macOS menu bar app (Apple Silicon, macOS 26+) that captures mic audio, transcribes via Apple's on-device `SpeechAnalyzer` (with `.punctuation` enabled) or Alibaba DashScope's `Qwen-Audio-3.1-ASR-Flash` (selectable in Settings), cleans filler words via DeepSeek (`deepseek-flash`, non-thinking mode), and pastes the result into the active app.

## Build & Run

```bash
# Provide your DeepSeek API key via ~/.env (DEEPSEEK_API_KEY=sk-...),
# process environment, or the Settings window (menu bar → Settings…).
# Optional model override via Settings or CLI:
# defaults write local.speakclean deepseekModel "deepseek-flash"

swift build                           # debug build
swift build -c release                # release build
swift run speak-clean                 # run as menu bar app
scripts/install.sh                    # build, sign ('SpeakClean Dev'), replace /Applications/SpeakClean.app, relaunch
swift test --skip TextCleanerIntegrationTests   # unit tests (default; skip live DeepSeek calls)
swift test --filter TextCleanerIntegrationTests # integration tests (only when explicitly requested)
swift test --filter AppControllerTests
```

Requires **Swift 6.2+**, **macOS 26.0+**, Apple Silicon, and a `DEEPSEEK_API_KEY`. Pure SPM project — no Swift package dependencies, no Xcode project file.

## Architecture

Two targets plus tests:

- **`speak-clean`** (executable): menu bar UI, hotkey, recording orchestration.
  - `SpeakCleanApp.swift` — `@main` SwiftUI app. Two scenes: `MenuBarExtra` (menu with Settings…/Edit Dictionary/Reset/Quit) and `Settings` hosting `SettingsView`. `.accessory` activation policy set in `init()` before the scene renders.
  - `SettingsView.swift` — Tabbed SwiftUI Settings window: **General** (press-to-record Dictate shortcuts with "Add another", Speech-to-Text engine picker for Apple SpeechAnalyzer vs Qwen-Audio-3.1-ASR-Flash with DashScope region/custom endpoint & optional API key, DeepSeek Cleanup Model & optional API Key `SecureField`, Debug Mode toggle, "Open Debug Folder…", and "Reset to Defaults") and **Transcriptions** (scrollable history of final transcriptions from the last 7 days with date/time, search filter, and one-click Copy). Apply-on-commit: shortcut capture triggers `coordinator.reinstallHotkey()`; provider/endpoint/model/API key triggers `coordinator.reset()`; debug mode toggles immediately.
  - `Shortcut.swift` — `ModifierKey` (Left/Right + `Fn` + legacy side-agnostic), `ShortcutKey` (keyboard keys + extra mouse buttons), `Shortcut` parsing/formatting/validation (alphanumeric-only, reserved system shortcuts, duplicates), and `ShortcutMatcher` runtime state machine (including clean tap-release detection for modifier-only shortcuts and multi-modifier chords).
  - `ShortcutRecorderView.swift` — `ShortcutCaptureSession` state machine, `KeycapPill` badges, and `ShortcutRecorderField` press-to-record control using a temporary local `NSEvent` monitor.
  - `RecordingCoordinator.swift` — `@Observable @MainActor` class. Owns the `AppController`, `RecordingPhase` (`.idle` / `.recording` / `.processing`), the global/local hotkey `NSEvent` monitors (backed by `ShortcutMatcher`), `isCapturingShortcut` pause flag, optional per-recording `DebugRecordingSession`, and the per-press record/stop/paste Task. `reinstallHotkey()` lets the Settings view apply shortcut changes without restarting the app.
  - `AppController.swift` — `@Observable @MainActor` 2-state machine (`.ready` / `.notReady(reason:)`). Owns the `Transcriber`. One public action: `reset()` re-runs availability checks.
  - `AvailabilityChecker.swift` — `runAvailabilityChecks(cleanupModel:apiKey:sttProvider:dashscopeApiKey:dashscopeBaseURL:)` free function. Checks, in order: DeepSeek API key present → `GET https://api.deepseek.com/models` reachable, key accepted, and configured model listed → (if Qwen ASR selected) DashScope API key present and `<baseURL>/models` reachable/accepted → mic permission → (if Apple native STT selected) `DictationTranscriber.supportedLocale` → `AssetInventory.assetInstallationRequest`. Any failure produces a user-facing reason string.
  - `PersonalLibrary.swift` — `AppConfig`: UserDefaults-backed `shortcut`/`shortcuts`, `sttProvider` (key `sttProvider`, default `.appleNative`), `dashscopeApiKey` (key `dashscopeApiKey`), `dashscopeBaseURL` (key `dashscopeBaseURL`), `cleanupModel` (key `deepseekModel`, default `deepseek-flash`), optional `apiKey` (key `deepseekApiKey`), and `debugMode` (key `debugMode`, default `false`), `defaultShortcut` / `defaultSTTProvider` / `defaultCleanupModel` / `defaultDebugMode` constants (source of truth for registered defaults and the Reset button), `parse(_:)` shortcut string parser, dictionary file at `~/Library/Application Support/SpeakClean/dictionary.txt`, debug directory at `~/Library/Application Support/SpeakClean/Debug/`, history file at `~/Library/Application Support/SpeakClean/history.json`, `loadDictionary()` helper.
- **`SpeakCleanCore`** (library): reusable core.
  - `Transcriber.swift` — `@MainActor` streaming session around `SpeechAnalyzer` + `DictationTranscriber` (with `transcriptionOptions: [.punctuation]`). `start(audioOutputURL:)` installs an `AVAudioEngine` tap that converts PCM buffers and yields `AnalyzerInput` into an `AsyncStream` (and optionally mirrors converted buffers to a WAV file via `AudioFileWriter` in debug mode); `stop()` finalizes and returns the accumulated text; `cancel()` aborts.
  - `QwenASRTranscriber.swift` — `STTProvider`, `DashScopeEndpointPreset`, stateless `QwenASRClient` (POSTs base64 16 kHz mono WAV data URI + optional dictionary hotwords system message to DashScope's OpenAI-compatible `/chat/completions` with `model: "qwen-audio-3.1-asr-flash"` and `asr_options.enable_itn: true`), and `@MainActor QwenASRTranscriber` (records 16 kHz mono WAV via `AVAudioEngine` + `AudioFileWriter`, uploads on `stop(...)`).
  - `DebugRecorder.swift` — `AudioFileWriter` (thread-safe serial-queue 16-bit PCM WAV writer) and `DebugRecordingSession` (creates timestamped per-recording artifact folders containing `audio.wav`, `transcript.txt`, `cleaned.txt`, and `metadata.json`, and prunes folders older than 7 days).
  - `TranscriptionHistory.swift` — `TranscriptionEntry` and `TranscriptionHistoryStore` (JSON-backed store of final transcriptions with automatic 7-day retention pruning).
  - `TextCleaner.swift` — caseless enum that POSTs to DeepSeek's OpenAI-compatible `https://api.deepseek.com/chat/completions` endpoint with `thinking: {"type": "disabled"}` and `temperature: 0`. `clean(_:dictionary:model:apiKey:url:)` defaults to `TextCleaner.defaultModel = "deepseek-flash"`. `resolveAPIKey(override:environment:dotEnvURL:)` checks Settings override → `DEEPSEEK_API_KEY` env → `~/.env`. `instructions(dictionary:)` exposes prompt-building for unit tests.

## Data flow

Press shortcut → `Transcriber.start()` starts `AVAudioEngine` and the `SpeechAnalyzer` session. Audio buffers stream into the analyzer in parallel with user speech. Press shortcut again → `Transcriber.stop()` finalizes and returns accumulated text → `TextCleaner.clean(raw, dictionary:model:apiKey:)` POSTs to DeepSeek → `pasteText(cleaned)` via `NSPasteboard` + Cmd+V.

## Failure model

**One recovery mechanism: Reset.** Any error during availability checks, recording, or cleanup transitions `AppController` to `.notReady(reason:)`. The hotkey becomes a no-op; the menu shows the reason as a disabled top item. User clicks "Reset" → `AppController.reset()` re-runs all availability checks. No per-error fallback paths, no auto-retry.

Reasons surfaced by the availability checker are actionable — e.g. `"DeepSeek API key missing. Add DEEPSEEK_API_KEY to ~/.env or Settings."` or `"DeepSeek API key rejected. Check DEEPSEEK_API_KEY in ~/.env or Settings."`.

## Key design decisions

- **Headless AppKit / SwiftUI menu bar** — `.accessory` activation policy, no dock icon.
- **Cloud DeepSeek (`deepseek-flash`, non-thinking) for cleanup** — replaced local Ollama + Gemma 4 E2B (archived at git tag `archive/ollama-local`) after benchmarking showed `deepseek-flash` with thinking disabled passes 18/18 prompt tests deterministically in ~0.5s at ~$0.00005/dictation with zero local RAM/disk/Ollama setup.
- **API key resolution order** — Settings override → `DEEPSEEK_API_KEY` env → `~/.env`, so Finder-launched `.app` bundles (which don't inherit shell dotfiles) work seamlessly with `~/.env`.
- **Streaming STT (Apple-native), not batch** — `AVAudioEngine` tap feeds `SpeechAnalyzer` live. No `AVAudioRecorder`; WAV files are written only when Debug Mode is enabled (mirroring converted PCM buffers asynchronously on a background queue).
- **Stateless single-turn cleanup request** — no conversation state carries across utterances; the shared system prompt benefits from DeepSeek's automatic prefix caching.
- **Dictionary is read at each recording** — cheap, always fresh, no file watcher.
- **`TextCleaner` is a caseless enum (no instance, not @MainActor)** — it's a stateless HTTP client; `URLSession` is thread-safe.
- **No CLI mode** — removed when we switched off whisper.cpp. If debugging is needed later, add a file-driven harness then.
- **`AnalysisContext.contextualStrings` is not wired yet** — per the design spec, the attachment point on `SpeechAnalyzer` wasn't confirmable from the docs. The dictionary is injected only into the cleanup prompt. STT-side biasing can be added later if accuracy on dictionary words turns out to be the bottleneck.

## App icon

Authored in `scripts/render-icon.swift` (SwiftUI `ImageRenderer`, 1024 px canvas, squircle + gradient + the menu-bar glyph). Regenerate with `scripts/build-icon.sh` — writes `Resources/AppIcon/icon-1024.png` and `Resources/AppIcon/AppIcon.icns`, both committed. `scripts/build-app.sh` copies the `.icns` into the bundle; it is not built at `swift build` time.

## Worktrees

Git worktrees should be created in `.worktrees/` directory.

## Files

- `idea.md` — Historical living document from early iterations.
- `docs/superpowers/specs/` — Design specs across the project's evolution (note: cleanup engine is now DeepSeek cloud-only; prior local Ollama + Gemma era is archived at tag `archive/ollama-local`).
